/** DesktopMobileProxyHost 单测与端到端 LAN Noise 集成测试共享夹具。 */
import { randomUUID } from "node:crypto"
import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import {
  DESKTOP_RPC_MAX_BYTES,
  desktopPairingViewSchema,
  desktopProtocolVersion,
  desktopWelcomeSchema,
  parseDesktopPairingInput,
  rpcSuccessSchema,
} from "@pigcode/contracts"
import { Context } from "cordis"
import { expect } from "vitest"
import { apply as agents } from "../agents/registry"
import { startMobileHost } from "../rpc/mobile-test-fixture"
import { ThreadFeed } from "../rpc/thread-feed"
import { apply as attachments } from "../services/attachments"
import { apply as projects } from "../services/projects"
import { apply as sessions } from "../services/sessions"
import { apply as settings } from "../services/settings"
import { apply as storage } from "../services/storage"
import { apply as threads } from "../services/threads"
import { DesktopMobileProxyHost } from "./desktop-mobile-proxy"
import { FrameAssembler, mobileFrames } from "./mobile-frames"
import { beginNoise, noiseKeyPair } from "./noise"
import { PairedDevices } from "./paired-devices"

export const MOBILE_DEVICE_ID = "a".repeat(64)

/** 构造合法最小 PNG 字节用于测试手机端代理分片上传与撤销落盘清理。 */
export function makeTestPng(totalBytes = 128): Buffer {
  const buf = Buffer.alloc(Math.max(33, totalBytes))
  Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]).copy(buf, 0)
  buf.writeUInt32BE(13, 8)
  buf.write("IHDR", 12, "ascii")
  buf.writeUInt32BE(64, 16)
  buf.writeUInt32BE(64, 20)
  return buf
}

export async function createProxyHostFixture() {
  const dir = mkdtempSync(join(tmpdir(), "pigcode-desktop-proxy-"))
  const ctx = new Context()
  await ctx.plugin(storage, { path: ":memory:" })
  await ctx.plugin(settings, { path: join(dir, "settings.json") })
  await ctx.plugin(attachments, { attachmentsDir: join(dir, "attachments") })
  await ctx.plugin(projects)
  await ctx.plugin(threads)
  await ctx.plugin(sessions)
  await ctx.plugin(agents)

  const project = ctx.projects.add(dir, "远程项目 B")
  const thread = ctx.threads.create(project.id, "远程线程 B", "fake")
  const feed = new ThreadFeed(ctx)
  const devices = new PairedDevices(ctx.settings)
  const desktopPublicKey = noiseKeyPair().publicKey.toString("base64url")
  devices.save({
    role: "desktop",
    publicKey: desktopPublicKey,
    name: "MacBook Pro A",
    platform: "macos",
    lastConnectedAt: Date.now(),
  })

  const sent: Array<Record<string, unknown>> = []
  let currentName = "远程主机 B"
  const host = new DesktopMobileProxyHost({
    ctx,
    feed,
    devices,
    computerKey: Buffer.alloc(32, 7),
    computerName: () => currentName,
    desktopPublicKey,
    send: (message) => {
      sent.push(message as Record<string, unknown>)
    },
  })

  const flushMicrotasks = async () => {
    await new Promise<void>((resolve) => setTimeout(resolve, 10))
  }

  const callProxyRpc = async (
    proxyId: string,
    method: string,
    params: Record<string, unknown> = {},
  ) => {
    const id = randomUUID()
    expect(
      host.handleMessage({
        type: "desktop.mobileProxy.frame",
        proxyId,
        message: { jsonrpc: "2.0", id, method, params },
      }),
    ).toBe(true)
    await flushMicrotasks()
    const match = sent.find(
      (item) =>
        item.type === "desktop.mobileProxy.frame" &&
        item.proxyId === proxyId &&
        typeof item.message === "object" &&
        item.message !== null &&
        (item.message as { id?: unknown }).id === id,
    )
    expect(match).toBeDefined()
    return match!.message as { result?: unknown; error?: { code: string; retryable: boolean } }
  }

  return {
    ctx,
    feed,
    devices,
    project,
    thread,
    desktopPublicKey,
    host,
    sent,
    setHostName: (name: string) => {
      currentName = name
    },
    flushMicrotasks,
    callProxyRpc,
    dispose: async () => {
      host.closeAll()
      await ctx.fiber.dispose()
      rmSync(dir, { recursive: true, force: true })
    },
  }
}

interface WsMessageSession {
  ws: WebSocket
  nextBuffer: () => Promise<Buffer>
  close: () => void
}

async function openRawWs(url: string): Promise<WsMessageSession> {
  const ws = new WebSocket(url)
  ws.binaryType = "arraybuffer"
  const queue: Buffer[] = []
  const waiters: Array<(buf: Buffer) => void> = []
  let closed = false

  ws.addEventListener("message", (event) => {
    const buf = Buffer.from(event.data as ArrayBuffer)
    const waiter = waiters.shift()
    if (waiter) waiter(buf)
    else queue.push(buf)
  })
  ws.addEventListener("close", () => {
    closed = true
    for (const waiter of waiters.splice(0)) waiter(Buffer.alloc(0))
  })

  await new Promise<void>((resolve, reject) => {
    ws.addEventListener("open", () => resolve(), { once: true })
    ws.addEventListener("error", () => reject(new Error("ws open failed")), { once: true })
  })

  return {
    ws,
    nextBuffer: () => {
      const immediate = queue.shift()
      if (immediate) return Promise.resolve(immediate)
      if (closed) return Promise.resolve(Buffer.alloc(0))
      return new Promise((resolve) => waiters.push(resolve))
    },
    close: () => ws.close(),
  }
}

async function nextDecryptedMessage(
  session: WsMessageSession,
  decrypt: (buf: Buffer) => Buffer,
  assembler: FrameAssembler,
): Promise<Record<string, unknown>> {
  while (true) {
    const raw = await session.nextBuffer()
    if (raw.length === 0) throw new Error("socket closed before complete message")
    const res = assembler.push(decrypt(raw))
    if (res.complete) return res.message as Record<string, unknown>
  }
}

/** 启动真实 Host 并完成 LAN Noise IK 桌面端配对与 `desktop.hello` 握手，附带订阅计数追踪。 */
export async function createPairedDesktopPeerFixture() {
  const workspace = mkdtempSync(join(tmpdir(), "pigcode-desktop-proxy-e2e-"))
  let host: Awaited<ReturnType<typeof startMobileHost>> | undefined
  let conn: WsMessageSession | undefined

  try {
    host = await startMobileHost()
    const startedHost = host
    const callHost = async (method: string, params: Record<string, unknown> = {}) =>
      rpcSuccessSchema.parse(await startedHost.call(method, params)).result

    let activeGlobalSessionSubs = 0
    const origSubscribeAll = startedHost.ctx.sessions.subscribeAll.bind(startedHost.ctx.sessions)
    startedHost.ctx.sessions.subscribeAll = (listener) => {
      activeGlobalSessionSubs += 1
      let released = false
      const unsub = origSubscribeAll(listener)
      return () => {
        if (released) return
        released = true
        activeGlobalSessionSubs -= 1
        unsub()
      }
    }

    let activeProjectSubs = 0
    const origProjectsSub = startedHost.ctx.projects.subscribe.bind(startedHost.ctx.projects)
    startedHost.ctx.projects.subscribe = (listener) => {
      activeProjectSubs += 1
      let released = false
      const unsub = origProjectsSub(listener)
      return () => {
        if (released) return
        released = true
        activeProjectSubs -= 1
        unsub()
      }
    }

    const started = desktopPairingViewSchema.parse(await callHost("desktop.pairing.start"))
    const parsedLink = parseDesktopPairingInput(started.attempt!.link!)
    if (!parsedLink.ok) throw new Error("expected valid desktop pairing link")

    const lanUrl = parsedLink.payload.lanAddresses![0]!
    const hostPub = Buffer.from(parsedLink.payload.hostKey, "base64url")
    const clientKey = noiseKeyPair()
    conn = await openRawWs(lanUrl)
    const activeConn = conn

    const handshake = beginNoise(
      clientKey,
      hostPub,
      Buffer.from(
        JSON.stringify({
          type: "device.pair",
          role: "desktop",
          secret: parsedLink.payload.secret,
          name: "Desktop A",
          platform: "macos",
        }),
      ),
    )
    activeConn.ws.send(handshake.message)
    const { session: noise } = handshake.finish(await activeConn.nextBuffer())
    const assembler = new FrameAssembler(DESKTOP_RPC_MAX_BYTES)
    const sendNoise = (msg: unknown) => {
      for (const frame of mobileFrames(msg, DESKTOP_RPC_MAX_BYTES)) {
        activeConn.ws.send(noise.encrypt(frame))
      }
    }

    sendNoise({ type: "device.confirm" })
    expect(await nextDecryptedMessage(activeConn, noise.decrypt, assembler)).toEqual({
      type: "device.check",
    })
    const verifyView = desktopPairingViewSchema.parse(await callHost("desktop.pairing"))
    const pairedView = desktopPairingViewSchema.parse(
      await callHost("desktop.pairing.confirm", {
        id: verifyView.attempt!.id,
        confirmation: verifyView.attempt!.candidate!.confirmation,
      }),
    )
    expect(await nextDecryptedMessage(activeConn, noise.decrypt, assembler)).toMatchObject({
      type: "device.approved",
    })

    const baselineGlobalSubs = activeGlobalSessionSubs
    const baselineProjectSubs = activeProjectSubs
    sendNoise({ type: "desktop.hello", minVersion: 1, maxVersion: desktopProtocolVersion })
    const welcome = desktopWelcomeSchema.parse(
      await nextDecryptedMessage(activeConn, noise.decrypt, assembler),
    )

    const nextMatching = async (predicate: (msg: Record<string, unknown>) => boolean) => {
      while (true) {
        const msg = await nextDecryptedMessage(activeConn, noise.decrypt, assembler)
        if (predicate(msg)) return msg
      }
    }

    const callProxy = async (
      proxyId: string,
      method: string,
      params: Record<string, unknown> = {},
    ) => {
      const id = randomUUID()
      sendNoise({
        type: "desktop.mobileProxy.frame",
        proxyId,
        message: { jsonrpc: "2.0", id, method, params },
      })
      const reply = await nextMatching(
        (m) =>
          m.type === "desktop.mobileProxy.frame" &&
          m.proxyId === proxyId &&
          (m.message as { id?: unknown })?.id === id,
      )
      return reply.message as { result?: unknown; error?: { code: string } }
    }

    return {
      workspace,
      host: startedHost,
      welcome,
      desktopDeviceId: pairedView.clients[0]!.id,
      baselineGlobalSubs,
      baselineProjectSubs,
      getGlobalSessionSubs: () => activeGlobalSessionSubs,
      getProjectSubs: () => activeProjectSubs,
      callHost,
      callProxy,
      sendNoise,
      nextMatching,
      dispose: async () => {
        activeConn.close()
        await startedHost.stop()
        rmSync(workspace, { recursive: true, force: true })
      },
    }
  } catch (error) {
    conn?.close()
    if (host) await host.stop()
    rmSync(workspace, { recursive: true, force: true })
    throw error
  }
}
