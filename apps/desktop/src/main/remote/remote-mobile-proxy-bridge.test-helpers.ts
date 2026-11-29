/** RemoteMobileProxyBridge 单元测试共享夹具：模拟端口、模拟 Noise 会话与实体构造器。 */
import { mkdtempSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import {
  DESKTOP_MOBILE_PROXY_FEATURE,
  HOST_LOCAL_ID,
  type MobileHostDescriptor,
  type Project,
  type Thread,
} from "@pigcode/contracts"
import type { RemoteNoiseSession } from "./remote-noise-client"
import type { PortLike } from "./remote-port-bridge"
import { RemoteMobileProxyBridge } from "./remote-mobile-proxy-bridge"

export const TEST_DEVICE_ID = "a".repeat(64)

const cleanupDirs: string[] = []

export function cleanupTempDirs(): void {
  while (cleanupDirs.length > 0) rmSync(cleanupDirs.pop()!, { recursive: true, force: true })
}

export function makeProfileDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "pigcode-mobile-proxy-bridge-"))
  cleanupDirs.push(dir)
  return dir
}

export function createMockPort(mode: "node" | "web" = "node") {
  const sent: unknown[] = []
  const state = { closed: false, started: false }
  const listeners = new Set<(ev: unknown) => void>()
  const add = (_e: "message", fn: (ev: unknown) => void) => void listeners.add(fn)
  const remove = (_e: "message", fn: (ev: unknown) => void) => void listeners.delete(fn)
  const base = {
    postMessage(msg: unknown) {
      if (state.closed) throw new Error("port closed")
      sent.push(msg)
    },
    start: () => void (state.started = true),
    close: () => {
      state.closed = true
      listeners.clear()
    },
  }
  const port = (mode === "node"
    ? { ...base, on: add, off: remove }
    : { ...base, addEventListener: add, removeEventListener: remove }) as unknown as PortLike
  return {
    port,
    sent,
    state,
    listenerCount: () => listeners.size,
    emit(payload: unknown, wrapped = true) {
      const ev = wrapped ? { data: payload } : payload
      for (const fn of [...listeners]) fn(ev)
    },
  }
}

export function createMockSession(
  options: {
    features?: readonly string[]
    onSend?: (msg: unknown, emitIncoming: (incoming: unknown) => void) => void
  } = {},
) {
  const sent: unknown[] = []
  const listeners = new Set<(msg: unknown) => void>()
  const emitIncoming = (msg: unknown) => {
    for (const fn of [...listeners]) fn(msg)
  }
  const session: RemoteNoiseSession = {
    channel: "lan",
    latencyMs: 5,
    hostKey: "H".repeat(43),
    hostName: "Remote B",
    runtime: "headless",
    lanAddresses: ["ws://127.0.0.1:39000/ws"],
    features: [...(options.features ?? [DESKTOP_MOBILE_PROXY_FEATURE])],
    send(msg) {
      sent.push(msg)
      options.onSend?.(msg, emitIncoming)
    },
    onMessage(fn) {
      listeners.add(fn)
      return () => listeners.delete(fn)
    },
    onClose: () => () => undefined,
    close: () => listeners.clear(),
  }
  return { session, sent, emitIncoming, listenerCount: () => listeners.size }
}

export const makeProject = (id: string, name: string): Project => ({
  id,
  rootPath: `/repo/${id}`,
  name,
  createdAt: "2026-11-29T09:00:00.000Z",
})

const BASE_THREAD: Omit<Thread, "id" | "projectId" | "title"> = {
  defaultAgentId: "claude",
  defaultInstanceId: null,
  lastAgentId: "claude",
  lastInstanceId: null,
  lastModelId: "claude-sonnet",
  permissionMode: "default",
  createdAt: "2026-11-29T09:00:00.000Z",
  updatedAt: "2026-11-29T10:00:00.000Z",
  archivedAt: null,
  lastRunId: null,
  parentThreadId: null,
}

export const makeThread = (id: string, projectId: string, title: string): Thread => ({
  ...BASE_THREAD,
  id,
  projectId,
  title,
})

export const makeDescriptor = (
  id: string,
  overrides: Partial<MobileHostDescriptor> = {},
): MobileHostDescriptor => ({
  id,
  name: `Host ${id}`,
  kind: "headless",
  badgeColor: "green",
  status: "connected",
  proxySupported: true,
  lastConnectedAt: 1_700_000_000_000,
  ...overrides,
})

export const openMsg = (proxyId: string, hostId: string, deviceName = "iPhone") => ({
  type: "proxy.open" as const,
  proxyId,
  hostId,
  deviceId: TEST_DEVICE_ID,
  deviceName,
  features: ["sidebar.v1"],
})

export function setupSingleHostBridge(options: {
  session: RemoteNoiseSession
  hostId?: string
  snapshotDebounceMs?: number
  snapshotRpcTimeoutMs?: number
}) {
  const dir = makeProfileDir()
  const hostId = options.hostId ?? "host-b"
  const bridge = new RemoteMobileProxyBridge({
    profileDir: dir,
    getCatalog: () => ({
      defaultTargetHostId: HOST_LOCAL_ID,
      localBadgeColor: "blue",
      remoteHosts: [
        makeDescriptor(hostId, {
          proxySupported: options.session.features.includes(DESKTOP_MOBILE_PROXY_FEATURE),
        }),
      ],
    }),
    getLiveSession: (id) => (id === hostId ? options.session : undefined),
    getHostStatus: (id) => (id === hostId ? "connected" : undefined),
    snapshotDebounceMs: options.snapshotDebounceMs,
    snapshotRpcTimeoutMs: options.snapshotRpcTimeoutMs,
  })
  const hostPort = createMockPort("node")
  bridge.attachLocalHostBridge(hostPort.port)
  const stop = bridge.attachRemoteSession(hostId, options.session)
  return { dir, bridge, hostPort, stop }
}
