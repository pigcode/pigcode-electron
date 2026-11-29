/** Node ↔ Dart 多主机代理 E2E 传输夹具：真实 LAN Noise IK 桌面链路、MessageChannel 主桥接器与 Dart 子进程驱动。 */
import { spawn } from "node:child_process"
import { randomUUID } from "node:crypto"
import { createInterface } from "node:readline"
import { fileURLToPath } from "node:url"
import type { MessageChannel } from "node:worker_threads"
import {
  DESKTOP_RPC_MAX_BYTES,
  HOST_LOCAL_ID,
  desktopMobileProxyMessageSchema,
  desktopProtocolVersion,
  desktopWelcomeSchema,
  hostToMainBridgeMessageSchema,
  mainToHostBridgeMessageSchema,
  type MainToHostBridgeMessage,
  type MobileHostDescriptor,
  type MobileHostSnapshotResult,
  type MobileProxyCloseCode,
} from "@pigcode/contracts"
import { FrameAssembler, mobileFrames } from "./mobile-frames"
import { beginNoise, type noiseKeyPair } from "./noise"

const DESKTOP_HANDSHAKE_TIMEOUT_MS = 10_000
const DART_COMMAND_TIMEOUT_MS = 15_000

export interface DartReply {
  ok: boolean
  data?: Record<string, unknown>
  code?: string
  retryable?: boolean
  error?: string
}

function withTimeout<T>(promise: Promise<T>, ms: number, label: string): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(`${label} timed out after ${ms}ms`)), ms)
    timer.unref()
    promise.then(
      (value) => {
        clearTimeout(timer)
        resolve(value)
      },
      (error: unknown) => {
        clearTimeout(timer)
        reject(error)
      },
    )
  })
}

/** 以已配对桌面端身份经由真实 LAN WebSocket + Noise IK 接入远程主机 B，并完成 `desktop.hello` 协商。 */
export async function openDesktopNoiseLink(
  lanUrl: string,
  hostPub: Buffer,
  clientKey: ReturnType<typeof noiseKeyPair>,
) {
  const ws = new WebSocket(lanUrl)
  ws.binaryType = "arraybuffer"
  const queue: Buffer[] = []
  const waiters: Array<(buf: Buffer) => void> = []
  const messageListeners = new Set<(msg: Record<string, unknown>) => void>()
  const closeListeners = new Set<() => void>()
  const protocolErrors: Error[] = []
  const live: { decrypt?: (buf: Buffer) => Buffer; assembler?: FrameAssembler } = {}
  let closed = false

  const safeCloseWs = () => {
    try {
      if (!closed) ws.close()
    } catch {
      // 忽略关闭阶段重复关闭
    }
  }

  const emitDecrypted = (buf: Buffer) => {
    if (!live.decrypt || !live.assembler) return
    let msg: Record<string, unknown> | undefined
    try {
      const res = live.assembler.push(live.decrypt(buf))
      if (res.complete && typeof res.message === "object" && res.message !== null) {
        msg = res.message as Record<string, unknown>
      }
    } catch (error) {
      const err = error instanceof Error ? error : new Error(String(error))
      protocolErrors.push(err)
      safeCloseWs()
      throw err
    }
    if (msg) {
      for (const listener of [...messageListeners]) listener(msg)
    }
  }

  ws.addEventListener("message", (event) => {
    const buf = Buffer.from(event.data as ArrayBuffer)
    if (live.decrypt && live.assembler) {
      emitDecrypted(buf)
      return
    }
    const waiter = waiters.shift()
    if (waiter) waiter(buf)
    else queue.push(buf)
  })
  ws.addEventListener("close", () => {
    closed = true
    for (const waiter of waiters.splice(0)) waiter(Buffer.alloc(0))
    for (const listener of [...closeListeners]) listener()
  })

  const nextBuffer = (): Promise<Buffer> => {
    const immediate = queue.shift()
    if (immediate) return Promise.resolve(immediate)
    if (closed) return Promise.resolve(Buffer.alloc(0))
    return new Promise((resolve) => waiters.push(resolve))
  }

  try {
    await withTimeout(
      new Promise<void>((resolve, reject) => {
        ws.addEventListener("open", () => resolve(), { once: true })
        ws.addEventListener("error", () => reject(new Error("Host B LAN WebSocket failed")), {
          once: true,
        })
      }),
      DESKTOP_HANDSHAKE_TIMEOUT_MS,
      "Host B LAN WebSocket open",
    )

    const handshake = beginNoise(
      clientKey,
      hostPub,
      Buffer.from(JSON.stringify({ type: "device.connect", revocationNotice: true })),
    )
    ws.send(handshake.message)
    const replyBuf = await withTimeout(
      nextBuffer(),
      DESKTOP_HANDSHAKE_TIMEOUT_MS,
      "Host B Noise IK reply",
    )
    if (replyBuf.length === 0) throw new Error("Host B closed during Noise IK handshake")
    const { session: noise } = handshake.finish(replyBuf)
    const assembler = new FrameAssembler(DESKTOP_RPC_MAX_BYTES)

    const send = (msg: unknown) => {
      if (closed) throw new Error("Host B desktop link closed")
      for (const frame of mobileFrames(msg, DESKTOP_RPC_MAX_BYTES)) {
        ws.send(noise.encrypt(frame))
      }
    }

    send({ type: "desktop.hello", minVersion: 1, maxVersion: desktopProtocolVersion })
    const welcomeMsg = await withTimeout(
      (async () => {
        while (true) {
          const raw = await nextBuffer()
          if (raw.length === 0) throw new Error("Host B closed before desktop.welcome")
          const res = assembler.push(noise.decrypt(raw))
          if (res.complete) return res.message as Record<string, unknown>
        }
      })(),
      DESKTOP_HANDSHAKE_TIMEOUT_MS,
      "Host B desktop.welcome",
    )
    const welcome = desktopWelcomeSchema.parse(welcomeMsg)

    live.decrypt = noise.decrypt
    live.assembler = assembler
    for (const buffered of queue.splice(0)) emitDecrypted(buffered)

    return {
      welcome,
      send,
      getErrors: () => [...protocolErrors],
      onMessage: (listener: (msg: Record<string, unknown>) => void) => {
        messageListeners.add(listener)
        return () => messageListeners.delete(listener)
      },
      onClose: (listener: () => void) => {
        closeListeners.add(listener)
        return () => closeListeners.delete(listener)
      },
      close: safeCloseWs,
    }
  } catch (error) {
    safeCloseWs()
    throw error
  }
}

/** 启动真实 Dart `pigcode_client` 联调子进程，返回其公钥与结构化命令句柄。 */
export function startDartProxyDriver() {
  const clientPkgDir = fileURLToPath(
    new URL("../../../mobile/packages/pigcode_client", import.meta.url),
  )
  const dart = spawn("dart", ["run", "test/hosts_proxy_e2e_driver.dart"], {
    cwd: clientPkgDir,
    stdio: ["pipe", "pipe", "pipe"],
  })
  dart.stdin.on("error", () => {})
  let stderr = ""
  dart.stderr.setEncoding("utf8").on("data", (chunk: string) => {
    stderr += chunk
  })

  interface PendingWaiter {
    resolve: (res: DartReply) => void
    reject: (error: Error) => void
    timer: ReturnType<typeof setTimeout>
  }
  const pending = new Map<string, PendingWaiter>()
  let exited = false
  let exitReason = ""
  let resolveReady: ((publicKey: string) => void) | undefined
  let rejectReady: ((error: Error) => void) | undefined
  const ready = withTimeout(
    new Promise<string>((resolve, reject) => {
      resolveReady = resolve
      rejectReady = reject
    }),
    DART_COMMAND_TIMEOUT_MS,
    "Dart driver startup",
  )

  const failAll = (err: Error) => {
    rejectReady?.(err)
    resolveReady = undefined
    rejectReady = undefined
    for (const waiter of pending.values()) {
      clearTimeout(waiter.timer)
      waiter.reject(err)
    }
    pending.clear()
  }

  const rl = createInterface({ input: dart.stdout })
  rl.on("line", (line) => {
    if (!line.trim()) return
    let msg: {
      dir: string
      publicKey?: string
      cmdId?: string
      ok?: boolean
      data?: Record<string, unknown>
      code?: string
      retryable?: boolean
      error?: string
    }
    try {
      msg = JSON.parse(line) as typeof msg
    } catch (error) {
      failAll(
        new Error(
          `Invalid JSON from Dart driver (${error instanceof Error ? error.message : String(error)}): ${line}\n${stderr}`,
        ),
      )
      return
    }
    if (msg.dir === "ready" && msg.publicKey) {
      resolveReady?.(msg.publicKey)
      resolveReady = undefined
      rejectReady = undefined
      return
    }
    if (msg.dir === "cmd_res" && msg.cmdId) {
      const waiter = pending.get(msg.cmdId)
      if (!waiter) return
      pending.delete(msg.cmdId)
      clearTimeout(waiter.timer)
      waiter.resolve({
        ok: msg.ok === true,
        ...(msg.data !== undefined ? { data: msg.data } : {}),
        ...(msg.code !== undefined ? { code: msg.code } : {}),
        ...(msg.retryable !== undefined ? { retryable: msg.retryable } : {}),
        ...(msg.error !== undefined ? { error: msg.error } : {}),
      })
    }
  })

  dart.once("error", (error) => {
    exited = true
    exitReason = error.message
    failAll(new Error(`Dart hosts_proxy driver spawn error: ${error.message}\n${stderr}`))
  })

  dart.once("close", (code, signal) => {
    exited = true
    exitReason = signal ? `signal ${signal}` : `code ${code}`
    failAll(new Error(`Dart hosts_proxy driver closed early (${exitReason}): ${stderr}`))
  })

  function cmd(
    action: string,
    args: Record<string, unknown> = {},
    timeoutMs = DART_COMMAND_TIMEOUT_MS,
  ): Promise<DartReply> {
    const cmdId = randomUUID()
    return new Promise<DartReply>((resolve, reject) => {
      if (exited) {
        reject(new Error(`Dart driver already closed (${exitReason}): ${stderr}`))
        return
      }
      const timer = setTimeout(() => {
        if (pending.delete(cmdId)) {
          reject(
            new Error(
              `Dart command "${action}" timed out after ${timeoutMs}ms.\nstderr: ${stderr}`,
            ),
          )
        }
      }, timeoutMs)
      timer.unref()
      pending.set(cmdId, { resolve, reject, timer })
      dart.stdin.write(`${JSON.stringify({ dir: "cmd", cmdId, action, args })}\n`)
    })
  }

  async function close(): Promise<void> {
    if (!dart.stdin.destroyed && !exited) {
      dart.stdin.write(`${JSON.stringify({ dir: "shutdown" })}\n`)
      dart.stdin.end()
    }
    if (!exited) {
      await new Promise<void>((resolve) => {
        const timer = setTimeout(() => {
          dart.kill("SIGKILL")
          resolve()
        }, 2_000)
        timer.unref()
        dart.once("close", () => {
          clearTimeout(timer)
          resolve()
        })
      })
    }
    rl.close()
  }

  return { ready, cmd, close, getStderr: () => stderr }
}

/** 模拟 Electron Main 侧桥接器：在 MessageChannel 与远程 Host B 桌面 Noise 链路之间按契约路由帧并维护目录与只读快照。 */
export function attachMainBridge(opts: {
  port: MessageChannel["port1"]
  hostBId: string
  hostCId: string
  desktopLink: Awaited<ReturnType<typeof openDesktopNoiseLink>>
  legacySnapshot: MobileHostSnapshotResult
}) {
  const activeProxyIds = new Set<string>()
  let revokedNoticeSeen = false
  let closedProxyCount = 0
  let hostB: MobileHostDescriptor = {
    id: opts.hostBId,
    name: "远程主机 B (初始)",
    kind: "headless",
    badgeColor: "green",
    status: "connected",
    proxySupported: true,
    lastConnectedAt: 1_760_000_000_000,
  }
  const hostC: MobileHostDescriptor = {
    id: opts.hostCId,
    name: "老版本主机 C",
    kind: "desktop",
    badgeColor: "amber",
    status: "connected",
    proxySupported: false,
    lastConnectedAt: 1_750_000_000_000,
  }

  const sendToHostA = (message: MainToHostBridgeMessage) => {
    opts.port.postMessage(mainToHostBridgeMessageSchema.parse(message))
  }

  const syncCatalog = () => {
    sendToHostA({
      type: "catalog.sync",
      defaultTargetHostId: HOST_LOCAL_ID,
      localBadgeColor: "blue",
      remoteHosts: [hostB, hostC],
    })
  }

  const teardownHostB = (nextStatus: "revoked" | "offline") => {
    if (hostB.status === nextStatus) return
    hostB = { ...hostB, status: nextStatus }
    for (const proxyId of [...activeProxyIds]) {
      activeProxyIds.delete(proxyId)
      closedProxyCount += 1
      sendToHostA({ type: "proxy.closed", proxyId, code: "HOST_OFFLINE" })
    }
    syncCatalog()
  }

  const sendToHostB = (msg: Parameters<typeof desktopMobileProxyMessageSchema.parse>[0]) => {
    opts.desktopLink.send(desktopMobileProxyMessageSchema.parse(msg))
  }

  opts.port.on("message", (raw: unknown) => {
    const msg = hostToMainBridgeMessageSchema.parse(raw)
    if (msg.type === "snapshot.get") {
      const snapshot: MobileHostSnapshotResult =
        msg.hostId === opts.hostCId
          ? opts.legacySnapshot
          : { hostId: msg.hostId, projects: [], threads: [], syncedAt: null }
      sendToHostA({ type: "snapshot.reply", requestId: msg.requestId, snapshot })
      return
    }
    if (msg.type === "proxy.open") {
      const rejectCode: MobileProxyCloseCode | null =
        msg.hostId === opts.hostCId
          ? "HOST_UPDATE_REQUIRED"
          : msg.hostId !== opts.hostBId
            ? "HOST_NOT_FOUND"
            : hostB.status !== "connected"
              ? "HOST_OFFLINE"
              : null
      if (rejectCode) {
        sendToHostA({ type: "proxy.closed", proxyId: msg.proxyId, code: rejectCode })
        return
      }
      activeProxyIds.add(msg.proxyId)
      sendToHostB({
        type: "desktop.mobileProxy.open",
        proxyId: msg.proxyId,
        deviceId: msg.deviceId,
        deviceName: msg.deviceName,
        features: msg.features,
      })
      return
    }
    if (msg.type === "proxy.frame") {
      if (!activeProxyIds.has(msg.proxyId) || hostB.status !== "connected") {
        activeProxyIds.delete(msg.proxyId)
        sendToHostA({ type: "proxy.closed", proxyId: msg.proxyId, code: "HOST_OFFLINE" })
        return
      }
      sendToHostB({
        type: "desktop.mobileProxy.frame",
        proxyId: msg.proxyId,
        message: msg.message,
      })
      return
    }
    if (activeProxyIds.delete(msg.proxyId) && hostB.status === "connected") {
      sendToHostB({ type: "desktop.mobileProxy.close", proxyId: msg.proxyId })
    }
  })
  opts.port.start()

  const offMsg = opts.desktopLink.onMessage((msg) => {
    if (msg.type === "device.revoked") {
      revokedNoticeSeen = true
      teardownHostB("revoked")
      return
    }
    if (typeof msg.type !== "string" || !msg.type.startsWith("desktop.mobileProxy.")) return
    const parsed = desktopMobileProxyMessageSchema.parse(msg)
    if (parsed.type === "desktop.mobileProxy.opened") {
      sendToHostA({ type: "proxy.opened", proxyId: parsed.proxyId, features: parsed.features })
    } else if (parsed.type === "desktop.mobileProxy.frame") {
      sendToHostA({ type: "proxy.frame", proxyId: parsed.proxyId, message: parsed.message })
    } else if (parsed.type === "desktop.mobileProxy.closed") {
      activeProxyIds.delete(parsed.proxyId)
      const code: MobileProxyCloseCode =
        parsed.reason === "limit-exceeded"
          ? "HOST_BUSY"
          : parsed.reason === "unauthorized"
            ? "HOST_OFFLINE"
            : "CLOSED"
      sendToHostA({ type: "proxy.closed", proxyId: parsed.proxyId, code })
    }
  })

  const offClose = opts.desktopLink.onClose(() => {
    if (hostB.status === "connected") teardownHostB("offline")
  })

  return {
    syncCatalog,
    renameHostB: (name: string) => {
      hostB = { ...hostB, name }
      syncCatalog()
    },
    wasRevokedNoticeSeen: () => revokedNoticeSeen,
    closedProxyCount: () => closedProxyCount,
    dispose: () => {
      offMsg()
      offClose()
      opts.port.close()
    },
  }
}
