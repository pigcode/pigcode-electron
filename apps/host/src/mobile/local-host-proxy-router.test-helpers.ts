/** LocalHostMobileProxyBridge 单元测试与端到端 Noise 集成测试共享夹具。 */
import { randomUUID } from "node:crypto"
import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import {
  HOST_LOCAL_ID,
  mobileFeatures,
  mobileProtocolVersion,
  type HostBadgeColor,
  type HostConnectionStatus,
  type HostReminder,
  type MobileComputerSummaryResult,
  type MobileHostDescriptor,
} from "@pigcode/contracts"
import { Context } from "cordis"
import { apply as agents } from "../agents/registry"
import { MemoryTransport } from "../rpc/memory-transport"
import { mobileTestCipher } from "../rpc/mobile-test-fixture"
import { ThreadFeed } from "../rpc/thread-feed"
import { apply as projects } from "../services/projects"
import { RelaySettings } from "../services/relay-settings"
import { apply as sessions } from "../services/sessions"
import { apply as settings } from "../services/settings"
import { apply as storage } from "../services/storage"
import { apply as threads } from "../services/threads"
import { MobileConnections } from "./connections"
import type { BridgePortLike, PeerMobileProxySession } from "./local-host-proxy-router"
import { FrameAssembler, MOBILE_MAX_MESSAGE_BYTES, mobileFrames } from "./mobile-frames"
import { beginNoise, noiseKeyPair } from "./noise"
import { PairedDevices } from "./paired-devices"
import type { RelayHost, RelayReminderTarget } from "./relay-host"
import { MobileSidebarRpc } from "./sidebar-rpc"

export const TEST_DEVICE_ID = "b".repeat(64)

export function makeRemoteHost(
  id: string,
  overrides: Partial<MobileHostDescriptor> = {},
): MobileHostDescriptor {
  return {
    id,
    name: `远程主机 ${id}`,
    kind: "headless",
    badgeColor: "green",
    status: "connected",
    proxySupported: true,
    lastConnectedAt: 1_800_000_000_000,
    ...overrides,
  }
}

export function makeSummaryResult(opts: {
  computerId?: string
  computerName?: string
  counts?: Partial<MobileComputerSummaryResult["counts"]>
  items?: MobileComputerSummaryResult["items"]
  truncated?: boolean
}): MobileComputerSummaryResult {
  return {
    computerId: opts.computerId ?? "c".repeat(64),
    computerName: opts.computerName ?? "Remote Box",
    syncedAt: "2026-11-29T18:00:00.000Z",
    counts: {
      attention: 0,
      error: 0,
      unread: 0,
      working: 0,
      total: 0,
      ...opts.counts,
    },
    items: opts.items ?? [],
    truncated: opts.truncated ?? false,
  }
}

/** 模拟基于 `.on("message")` 的内存端口对，支持原始值、`{ data, ports }` 与仅含 `{ data }` 包装。 */
export function createFakeBridgePortPair(wrap: boolean | "data-only" = false) {
  const hostListeners = new Set<(value: unknown) => void>()
  const mainReceived: unknown[] = []
  let closed = false

  const hostPort: BridgePortLike = {
    on(event, listener) {
      if (event === "message") hostListeners.add(listener)
    },
    off(event, listener) {
      if (event === "message") hostListeners.delete(listener)
    },
    start() {},
    postMessage(message) {
      if (closed) throw new Error("port closed")
      mainReceived.push(message)
    },
    close() {
      closed = true
      hostListeners.clear()
    },
  }

  return {
    hostPort,
    mainReceived,
    isClosed: () => closed,
    sendFromMain(message: unknown) {
      const payload =
        wrap === "data-only" ? { data: message } : wrap ? { data: message, ports: [] } : message
      for (const listener of [...hostListeners]) listener(payload)
    },
  }
}

/** 模拟纯 Web MessagePort（仅实现 `addEventListener`/`removeEventListener`，不含 `.on`）。 */
export function createWebOnlyBridgePortPair() {
  const listeners = new Set<(event: unknown) => void>()
  const mainReceived: unknown[] = []
  let closed = false
  let started = false

  const hostPort: BridgePortLike = {
    addEventListener(event, listener) {
      if (event === "message") listeners.add(listener)
    },
    removeEventListener(event, listener) {
      if (event === "message") listeners.delete(listener)
    },
    start() {
      started = true
    },
    postMessage(message) {
      if (closed) throw new Error("port closed")
      mainReceived.push(message)
    },
    close() {
      closed = true
      listeners.clear()
    },
  }

  return {
    hostPort,
    mainReceived,
    isStarted: () => started,
    isClosed: () => closed,
    sendFromMain(message: unknown) {
      for (const listener of [...listeners]) listener({ data: message })
    },
  }
}

export function seedThreadRun(
  ctx: Context,
  threadId: string,
  runId: string,
  status: "running" | "waiting-approval" | "completed" | "failed",
  updatedAt: string,
  read = false,
): void {
  const completedAt = status === "completed" || status === "failed" ? updatedAt : null
  ctx.storage.db
    .prepare(
      `INSERT INTO runs (id, thread_id, agent_session_id, status, started_at, completed_at)
       VALUES (?, ?, ?, ?, ?, ?)`,
    )
    .run(runId, threadId, `sess_${runId}`, status, updatedAt, completedAt)
  ctx.storage.db
    .prepare(`UPDATE threads SET updated_at = ?, last_run_id = ?, read_run_id = ? WHERE id = ?`)
    .run(updatedAt, runId, read ? runId : null, threadId)
}

export async function createSidebarHostFixture() {
  const dir = mkdtempSync(join(tmpdir(), "pigcode-local-proxy-"))
  const ctx = new Context()
  await ctx.plugin(storage, { path: ":memory:" })
  await ctx.plugin(settings, { path: join(dir, "settings.json") })
  await ctx.plugin(projects)
  await ctx.plugin(threads)
  await ctx.plugin(sessions)
  await ctx.plugin(agents)

  const feed = new ThreadFeed(ctx)
  const devices = new PairedDevices(ctx.settings)
  const deviceKey = Buffer.alloc(32, 11).toString("base64url")
  devices.save({
    role: "mobile",
    publicKey: deviceKey,
    name: "iPhone 17 Pro",
    platform: "ios",
    lastConnectedAt: Date.now(),
  })

  const openPhone = (opts: { features: readonly string[]; hostProxy?: PeerMobileProxySession }) => {
    const wire = new MemoryTransport({ skip: ["sidebar.changed", "hosts.changed", "host.event"] })
    const notifications: unknown[] = []
    wire.client.onMessage((msg) => {
      if (typeof msg === "object" && msg !== null && "method" in msg && !("id" in msg)) {
        notifications.push(msg)
      }
    })
    const rpc = new MobileSidebarRpc(ctx, feed, wire.host, devices, {
      computerKey: Buffer.alloc(32, 5),
      computerName: "Local Mac A",
      deviceKey,
      features: opts.features,
      ...(opts.hostProxy ? { hostProxy: opts.hostProxy } : {}),
      relayRevision: () => undefined,
    })
    rpc.start()
    const call = async (method: string, params: Record<string, unknown> = {}) => {
      const id = randomUUID()
      wire.client.send({ jsonrpc: "2.0", id, method, params })
      const reply = (await wire.client.next()) as {
        id: string
        result?: unknown
        error?: { code: string; message: string; retryable?: boolean }
      }
      return reply
    }
    return { wire, rpc, notifications, call }
  }

  return {
    ctx,
    feed,
    devices,
    deviceKey,
    openPhone,
    dispose: async () => {
      await ctx.fiber.dispose()
      rmSync(dir, { recursive: true, force: true })
    },
  }
}

export async function connectMobileOverLan(opts: {
  lanUrl: string
  hostPub: Buffer
  phoneKey: ReturnType<typeof noiseKeyPair>
  features?: readonly string[]
}) {
  const ws = new WebSocket(opts.lanUrl)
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

  const nextBuffer = (): Promise<Buffer> => {
    const immediate = queue.shift()
    if (immediate) return Promise.resolve(immediate)
    if (closed) return Promise.resolve(Buffer.alloc(0))
    return new Promise((resolve) => waiters.push(resolve))
  }

  const handshake = beginNoise(
    opts.phoneKey,
    opts.hostPub,
    Buffer.from(JSON.stringify({ type: "device.connect", revocationNotice: true })),
  )
  ws.send(handshake.message)
  const { session: noise } = handshake.finish(await nextBuffer())
  const assembler = new FrameAssembler(MOBILE_MAX_MESSAGE_BYTES)

  const send = (msg: unknown) => {
    for (const frame of mobileFrames(msg, MOBILE_MAX_MESSAGE_BYTES)) {
      ws.send(noise.encrypt(frame))
    }
  }
  const nextMessage = async (): Promise<Record<string, unknown>> => {
    while (true) {
      const raw = await nextBuffer()
      if (raw.length === 0) throw new Error("socket closed")
      const res = assembler.push(noise.decrypt(raw))
      if (res.complete) return res.message as Record<string, unknown>
    }
  }

  send({
    type: "mobile.hello",
    minVersion: 1,
    maxVersion: mobileProtocolVersion,
    features: [...(opts.features ?? mobileFeatures)],
  })
  const welcome = await nextMessage()

  const call = async (method: string, params: Record<string, unknown> = {}) => {
    const id = randomUUID()
    send({ jsonrpc: "2.0", id, method, params })
    while (true) {
      const msg = await nextMessage()
      if (msg.id === id) {
        return msg as {
          result?: unknown
          error?: { code: string; message: string; retryable?: boolean }
        }
      }
    }
  }

  return { welcome, call, send, nextMessage, close: () => ws.close() }
}

export async function createConnectionsFixture() {
  const dir = mkdtempSync(join(tmpdir(), "pigcode-conn-proxy-"))
  const ctx = new Context()
  await ctx.plugin(storage, { path: ":memory:" })
  await ctx.plugin(settings, { path: join(dir, "settings.json") })
  await ctx.plugin(projects)
  await ctx.plugin(threads)
  await ctx.plugin(sessions)
  await ctx.plugin(agents)

  const relay = new RelaySettings(ctx.settings, mobileTestCipher)
  const feed = new ThreadFeed(ctx)
  const connections = new MobileConnections(ctx, relay, mobileTestCipher, feed, { lanPort: 0 })
  const phoneKey = noiseKeyPair()
  connections.devices.save({
    role: "mobile",
    publicKey: phoneKey.publicKey.toString("base64url"),
    name: "测试 iPhone",
    platform: "ios",
    lastConnectedAt: null,
  })
  const identity = await connections.hostIdentity()
  const lanAddresses = await connections.readyLanAddresses()
  return {
    ctx,
    connections,
    phoneKey,
    hostPub: Buffer.from(identity.hostKey, "base64url"),
    lanUrl: lanAddresses[0]!,
    dispose: async () => {
      connections.dispose()
      await ctx.fiber.dispose()
      rmSync(dir, { recursive: true, force: true })
    },
  }
}

export function buildCatalogSync(
  remoteHosts: MobileHostDescriptor[],
  opts: { defaultTargetHostId?: string; localBadgeColor?: HostBadgeColor } = {},
) {
  return {
    type: "catalog.sync" as const,
    defaultTargetHostId: opts.defaultTargetHostId ?? HOST_LOCAL_ID,
    localBadgeColor: opts.localBadgeColor ?? ("blue" as const),
    remoteHosts,
  }
}

export function makeStatusHost(id: string, status: HostConnectionStatus): MobileHostDescriptor {
  return makeRemoteHost(id, { status })
}

export function createFakePushRelay() {
  const delivered: Array<{ target: RelayReminderTarget; reminder: HostReminder }> = []
  const relay: RelayHost = {
    send() {},
    closeSession() {},
    announce() {},
    supportsPush: (env) => env === "sandbox",
    sendReminder: (target, reminder) => delivered.push({ target, reminder }),
    close() {},
  }
  return { relay, delivered }
}
