/** 验证 RemoteMobileProxyBridge：目录同步、三段代理路由、本地热重启清理、远端提醒与离线快照刷新。 */
import {
  HOST_LOCAL_ID,
  type HostBadgeColor,
  type HostConnectionStatus,
  type HostReminder,
  type Project,
  type Thread,
} from "@pigcode/contracts"
import { afterEach, describe, expect, it, vi } from "vitest"
import type { StoredRemoteHost } from "./remote-host-store"
import { RemoteHostSnapshotStore } from "./remote-host-snapshot-store"
import { RemoteMobileProxyBridge, buildRemoteHostDescriptors } from "./remote-mobile-proxy-bridge"
import type { RemoteNoiseSession } from "./remote-noise-client"
import { MAIN_SNAPSHOT_ID_PREFIX, bindRemoteSessionPort } from "./remote-port-bridge"
import {
  TEST_DEVICE_ID,
  cleanupTempDirs,
  createMockPort,
  createMockSession,
  makeDescriptor,
  makeProfileDir,
  makeProject,
  makeThread,
  openMsg,
  setupSingleHostBridge,
} from "./remote-mobile-proxy-bridge.test-helpers"

afterEach(() => {
  vi.useRealTimers()
  cleanupTempDirs()
})

describe("RemoteMobileProxyBridge", () => {
  it("pushes catalog.sync on attach and routes proxy open/frame/close, spoofing guards, and error codes", () => {
    const dir = makeProfileDir()
    let throwOnSend = false
    const remoteB = createMockSession({
      onSend(msg) {
        if (throwOnSend && (msg as { type?: string }).type?.startsWith("desktop.mobileProxy.")) {
          throw new Error("socket write failed")
        }
      },
    })
    const remoteLegacy = createMockSession({ features: [] })
    const sessions = new Map<string, RemoteNoiseSession>([
      ["host-b", remoteB.session],
      ["host-legacy", remoteLegacy.session],
    ])
    const statuses = new Map<string, HostConnectionStatus>([
      ["host-b", "connected"],
      ["host-offline", "offline"],
      ["host-legacy", "connected"],
    ])
    let localBadgeColor: HostBadgeColor = "blue"
    const catalog = () => ({
      defaultTargetHostId: HOST_LOCAL_ID,
      localBadgeColor,
      remoteHosts: [
        makeDescriptor("host-b"),
        makeDescriptor("host-offline", { status: "offline", proxySupported: false }),
        makeDescriptor("host-legacy", { proxySupported: false }),
      ],
    })

    const bridge = new RemoteMobileProxyBridge({
      profileDir: dir,
      getCatalog: catalog,
      getLiveSession: (id) => sessions.get(id),
      getHostStatus: (id) => statuses.get(id),
    })

    const stopB = bridge.attachRemoteSession("host-b", remoteB.session)
    const stopLegacy = bridge.attachRemoteSession("host-legacy", remoteLegacy.session)
    const portA = createMockPort("web")
    bridge.attachLocalHostBridge(portA.port)

    expect(portA.state.started).toBe(true)
    expect(portA.sent[0]).toEqual({ type: "catalog.sync", ...catalog() })

    portA.emit(openMsg("p-missing", "host-missing"))
    portA.emit(openMsg("p-offline", "host-offline"))
    portA.emit(openMsg("p-legacy", "host-legacy"))
    expect(portA.sent.slice(1, 4)).toEqual([
      { type: "proxy.closed", proxyId: "p-missing", code: "HOST_NOT_FOUND" },
      { type: "proxy.closed", proxyId: "p-offline", code: "HOST_OFFLINE" },
      { type: "proxy.closed", proxyId: "p-legacy", code: "HOST_UPDATE_REQUIRED" },
    ])

    remoteB.sent.length = 0
    portA.sent.length = 0
    portA.emit(openMsg("p-1", "host-b", "iPhone 16"))
    expect(remoteB.sent[0]).toEqual({
      type: "desktop.mobileProxy.open",
      proxyId: "p-1",
      deviceId: TEST_DEVICE_ID,
      deviceName: "iPhone 16",
      features: ["sidebar.v1"],
    })

    // Cross-host spoofing for another host's proxyId must be ignored.
    remoteLegacy.emitIncoming({
      type: "desktop.mobileProxy.opened",
      proxyId: "p-1",
      features: ["spoofed"],
    })
    expect(portA.sent).toEqual([])

    const rpcReq = { jsonrpc: "2.0", id: "px-1", method: "project.list", params: {} }
    const rpcRes = { jsonrpc: "2.0", id: "px-1", result: [] }
    remoteB.emitIncoming({
      type: "desktop.mobileProxy.opened",
      proxyId: "p-1",
      features: ["sidebar.v1"],
    })
    portA.emit({ type: "proxy.frame", proxyId: "p-1", message: rpcReq })
    remoteB.emitIncoming({ type: "desktop.mobileProxy.frame", proxyId: "p-1", message: rpcRes })
    portA.emit({ type: "proxy.close", proxyId: "p-1" })
    expect(remoteB.sent.slice(1, 3)).toEqual([
      { type: "desktop.mobileProxy.frame", proxyId: "p-1", message: rpcReq },
      { type: "desktop.mobileProxy.close", proxyId: "p-1" },
    ])
    expect(portA.sent).toEqual([
      { type: "proxy.opened", proxyId: "p-1", features: ["sidebar.v1"] },
      { type: "proxy.frame", proxyId: "p-1", message: rpcRes },
    ])

    portA.sent.length = 0
    portA.emit({ type: "proxy.frame", proxyId: "p-1", message: rpcReq })
    expect(portA.sent[0]).toEqual({ type: "proxy.closed", proxyId: "p-1", code: "HOST_OFFLINE" })

    // Re-opening same proxyId on same host when validation fails clears the stale route.
    portA.sent.length = 0
    portA.emit(openMsg("p-stale-same", "host-b"))
    statuses.set("host-b", "offline")
    portA.emit(openMsg("p-stale-same", "host-b"))
    expect(portA.sent).toEqual([
      { type: "proxy.closed", proxyId: "p-stale-same", code: "HOST_OFFLINE" },
    ])
    statuses.set("host-b", "connected")
    portA.sent.length = 0
    remoteB.emitIncoming({
      type: "desktop.mobileProxy.frame",
      proxyId: "p-stale-same",
      message: rpcRes,
    })
    expect(portA.sent).toEqual([])

    portA.sent.length = 0
    throwOnSend = true
    portA.emit(openMsg("p-throw", "host-b"))
    expect(portA.sent).toEqual([{ type: "proxy.closed", proxyId: "p-throw", code: "HOST_OFFLINE" }])
    throwOnSend = false

    for (const [proxyId, reason, code] of [
      ["p-busy", "limit-exceeded", "HOST_BUSY"],
      ["p-unauth", "unauthorized", "HOST_OFFLINE"],
      ["p-closed", "closed", "CLOSED"],
    ] as const) {
      portA.sent.length = 0
      portA.emit(openMsg(proxyId, "host-b"))
      remoteB.emitIncoming({ type: "desktop.mobileProxy.closed", proxyId, reason })
      expect(portA.sent).toEqual([{ type: "proxy.closed", proxyId, code }])
    }

    portA.sent.length = 0
    localBadgeColor = "rose"
    bridge.syncCatalog()
    expect(portA.sent[0]).toMatchObject({ type: "catalog.sync", localBadgeColor: "rose" })

    stopB()
    stopLegacy()
    bridge.dispose()
  })

  it("closes stale remote proxy routes and re-pushes catalog.sync on Local Host bridge restart", () => {
    const remoteB = createMockSession()
    const { bridge, hostPort: oldPort, stop } = setupSingleHostBridge({ session: remoteB.session })

    oldPort.emit(openMsg("stale-1", "host-b"), false)
    oldPort.emit(openMsg("stale-2", "host-b", "iPad"), false)
    remoteB.sent.length = 0

    const newPort = createMockPort("node")
    bridge.attachLocalHostBridge(newPort.port)

    expect(oldPort.state.closed).toBe(true)
    expect(oldPort.listenerCount()).toBe(0)
    expect(remoteB.sent).toEqual([
      { type: "desktop.mobileProxy.close", proxyId: "stale-1" },
      { type: "desktop.mobileProxy.close", proxyId: "stale-2" },
    ])
    expect(newPort.sent[0]).toMatchObject({ type: "catalog.sync", localBadgeColor: "blue" })

    newPort.sent.length = 0
    remoteB.emitIncoming({
      type: "desktop.mobileProxy.frame",
      proxyId: "stale-1",
      message: { jsonrpc: "2.0", id: "1", result: {} },
    })
    expect(newPort.sent).toEqual([])

    stop()
    bridge.dispose()
  })

  it("forwards desktop.reminder to Local Host and isolates internal frames from Renderer port", () => {
    const remoteB = createMockSession()
    const rendererPort1 = createMockPort("web")
    const rendererPort2 = createMockPort("web")
    const binding = bindRemoteSessionPort(
      () => ({ port1: rendererPort1.port, port2: rendererPort2.port }),
      remoteB.session,
    )
    const { bridge, hostPort, stop } = setupSingleHostBridge({ session: remoteB.session })
    hostPort.sent.length = 0

    const reminder: HostReminder = {
      version: 1,
      eventId: "result:run-42",
      threadId: "th-1",
      kind: "completed",
    }
    remoteB.emitIncoming({ type: "desktop.reminder", reminder })
    expect(hostPort.sent).toEqual([{ type: "host.reminder", hostId: "host-b", reminder }])

    remoteB.emitIncoming({ jsonrpc: "2.0", id: `${MAIN_SNAPSHOT_ID_PREFIX}999`, result: [] })
    remoteB.emitIncoming({
      type: "desktop.mobileProxy.frame",
      proxyId: "p-1",
      message: { jsonrpc: "2.0", id: "1", result: {} },
    })
    expect(rendererPort1.sent).toEqual([])

    binding.close()
    stop()
    bridge.dispose()
  })

  it("refreshes snapshot on connect & allowlisted sidebar changes, ignores thread.delta/event, serves offline, and deletes on remove", async () => {
    vi.useFakeTimers()
    let projects: Project[] = [makeProject("p1", "Repo One")]
    let threads: Thread[] = [makeThread("t1", "p1", "Initial Thread")]
    let projectListCalls = 0
    const remoteLegacy = createMockSession({
      features: [],
      onSend(msg, emitIncoming) {
        const req = msg as { jsonrpc?: string; id?: string; method?: string }
        if (req.jsonrpc !== "2.0" || typeof req.id !== "string") return
        if (req.method === "project.list") {
          projectListCalls += 1
          emitIncoming({ jsonrpc: "2.0", id: req.id, result: projects })
        } else if (req.method === "thread.list") {
          emitIncoming({ jsonrpc: "2.0", id: req.id, result: threads })
        }
      },
    })

    const { dir, bridge, hostPort, stop } = setupSingleHostBridge({
      session: remoteLegacy.session,
      hostId: "host-legacy",
      snapshotDebounceMs: 1_500,
    })

    await vi.advanceTimersByTimeAsync(0)
    expect(projectListCalls).toBe(1)
    for (const sentMsg of remoteLegacy.sent) {
      expect((sentMsg as { id: string }).id.startsWith(MAIN_SNAPSHOT_ID_PREFIX)).toBe(true)
    }

    // High-frequency streaming notifications must never trigger refreshes on their own.
    remoteLegacy.emitIncoming({ jsonrpc: "2.0", method: "thread.delta", params: {} })
    remoteLegacy.emitIncoming({ jsonrpc: "2.0", method: "thread.event", params: {} })
    await vi.advanceTimersByTimeAsync(3_000)
    expect(projectListCalls).toBe(1)

    // Streaming notifications must NOT reset/starve an active thread.changed debounce timer!
    projects = [makeProject("p1", "Repo One"), makeProject("p2", "Repo Two")]
    threads = [makeThread("t1", "p1", "Initial Thread"), makeThread("t2", "p2", "Updated Thread")]
    remoteLegacy.emitIncoming({ jsonrpc: "2.0", method: "thread.changed", params: {} })
    await vi.advanceTimersByTimeAsync(1_000)
    remoteLegacy.emitIncoming({ jsonrpc: "2.0", method: "thread.delta", params: {} })
    remoteLegacy.emitIncoming({ jsonrpc: "2.0", method: "thread.event", params: {} })
    await vi.advanceTimersByTimeAsync(500)
    expect(projectListCalls).toBe(2)

    bridge.handleHostDisconnected("host-legacy")
    hostPort.sent.length = 0
    hostPort.emit({ type: "snapshot.get", requestId: "req-1", hostId: "host-legacy" })
    expect(hostPort.sent[0]).toMatchObject({
      type: "snapshot.reply",
      requestId: "req-1",
      snapshot: {
        hostId: "host-legacy",
        projects: [
          { id: "p1", name: "Repo One" },
          { id: "p2", name: "Repo Two" },
        ],
        threads: expect.arrayContaining([
          expect.objectContaining({ id: "t1", title: "Initial Thread" }),
          expect.objectContaining({ id: "t2", title: "Updated Thread" }),
        ]),
      },
    })
    expect(new RemoteHostSnapshotStore(dir).get("host-legacy").projects).toHaveLength(2)

    bridge.handleHostRemoved("host-legacy")
    hostPort.sent.length = 0
    hostPort.emit({ type: "snapshot.get", requestId: "req-2", hostId: "host-legacy" })
    expect(hostPort.sent[0]).toEqual({
      type: "snapshot.reply",
      requestId: "req-2",
      snapshot: { hostId: "host-legacy", projects: [], threads: [], syncedAt: null },
    })

    stop()
    bridge.dispose()
  })

  it("triggers one trailing follow-up refresh when thread.changed arrives during an in-flight refresh", async () => {
    const pendingReplies: Array<() => void> = []
    let projects: Project[] = [makeProject("p1", "V1")]
    let projectListCalls = 0
    const remoteB = createMockSession({
      onSend(msg, emitIncoming) {
        const req = msg as { jsonrpc?: string; id?: string; method?: string }
        if (req.jsonrpc !== "2.0" || typeof req.id !== "string") return
        if (req.method === "project.list") {
          projectListCalls += 1
          const snapshot = [...projects]
          pendingReplies.push(() => emitIncoming({ jsonrpc: "2.0", id: req.id, result: snapshot }))
        } else if (req.method === "thread.list") {
          pendingReplies.push(() => emitIncoming({ jsonrpc: "2.0", id: req.id, result: [] }))
        }
      },
    })

    const { dir, bridge, stop } = setupSingleHostBridge({
      session: remoteB.session,
      snapshotDebounceMs: 1_500,
    })

    // Initial refresh is in flight; direct concurrent refresh deduplicates without extra RPCs.
    const inflight = bridge.refreshSnapshot("host-b", remoteB.session)
    expect(projectListCalls).toBe(1)

    // Multiple change notifications during flight collapse into one trailing follow-up refresh.
    projects = [makeProject("p1", "V1"), makeProject("p2", "V2")]
    remoteB.emitIncoming({ jsonrpc: "2.0", method: "thread.changed", params: {} })
    remoteB.emitIncoming({ jsonrpc: "2.0", method: "project.changed", params: {} })
    expect(projectListCalls).toBe(1)

    // Complete refresh #1 -> triggers trailing refresh #2 automatically.
    while (pendingReplies.length > 0) pendingReplies.shift()!()
    await inflight
    expect(projectListCalls).toBe(2)

    // Complete refresh #2 -> persists V2 and does NOT trigger a 3rd refresh.
    while (pendingReplies.length > 0) pendingReplies.shift()!()
    await Promise.resolve()
    await Promise.resolve()
    expect(projectListCalls).toBe(2)
    expect(new RemoteHostSnapshotStore(dir).get("host-b").projects).toEqual([
      { id: "p1", name: "V1" },
      { id: "p2", name: "V2" },
    ])

    stop()
    bridge.dispose()
  })

  it("does not resurrect snapshot when handleHostRemoved runs after RPC replies before microtask saves", async () => {
    const replies: Array<() => void> = []
    const remoteB = createMockSession({
      onSend(msg, emitIncoming) {
        const req = msg as { jsonrpc?: string; id?: string; method?: string }
        if (req.jsonrpc !== "2.0" || typeof req.id !== "string") return
        const result =
          req.method === "project.list"
            ? [makeProject("p1", "Ghost Repo")]
            : [makeThread("t1", "p1", "Ghost")]
        replies.push(() => emitIncoming({ jsonrpc: "2.0", id: req.id, result }))
      },
    })

    const { dir, bridge, hostPort, stop } = setupSingleHostBridge({ session: remoteB.session })
    const refreshPromise = bridge.refreshSnapshot("host-b", remoteB.session)
    expect(replies).toHaveLength(2)

    // Deliver both replies synchronously, then remove host BEFORE Promise.all microtask runs.
    while (replies.length > 0) replies.shift()!()
    bridge.handleHostRemoved("host-b")
    await refreshPromise

    expect(new RemoteHostSnapshotStore(dir).get("host-b")).toEqual({
      hostId: "host-b",
      projects: [],
      threads: [],
      syncedAt: null,
    })
    hostPort.sent.length = 0
    hostPort.emit({ type: "snapshot.get", requestId: "req-ghost", hostId: "host-b" })
    expect(hostPort.sent[0]).toEqual({
      type: "snapshot.reply",
      requestId: "req-ghost",
      snapshot: { hostId: "host-b", projects: [], threads: [], syncedAt: null },
    })

    stop()
    bridge.dispose()
  })

  it("swallows snapshot timeouts, caps catalog at 63 remote hosts, and cleans routes on disconnect/remove/dispose", async () => {
    vi.useFakeTimers()
    const remoteB = createMockSession()
    const { bridge, hostPort, stop } = setupSingleHostBridge({
      session: remoteB.session,
      snapshotRpcTimeoutMs: 500,
    })

    const timedOut = bridge.refreshSnapshot("host-b", remoteB.session)
    await vi.advanceTimersByTimeAsync(500)
    await expect(timedOut).resolves.toBeUndefined()

    hostPort.sent.length = 0
    hostPort.emit(openMsg("r-1", "host-b"))
    hostPort.emit(openMsg("r-2", "host-b", "iPad"))
    bridge.handleHostDisconnected("host-b")
    expect(hostPort.sent).toEqual([
      { type: "proxy.closed", proxyId: "r-1", code: "HOST_OFFLINE" },
      { type: "proxy.closed", proxyId: "r-2", code: "HOST_OFFLINE" },
    ])

    hostPort.sent.length = 0
    hostPort.emit(openMsg("r-3", "host-b"))
    bridge.handleHostRemoved("host-b")
    expect(hostPort.sent).toEqual([
      { type: "proxy.closed", proxyId: "r-3", code: "HOST_NOT_FOUND" },
    ])

    hostPort.emit(openMsg("r-4", "host-b"))
    remoteB.sent.length = 0
    bridge.dispose()
    expect(remoteB.sent).toEqual([{ type: "desktop.mobileProxy.close", proxyId: "r-4" }])
    expect(hostPort.state.closed).toBe(true)

    // attachRemoteSession after dispose must be a safe no-op without subscribing.
    const lateSession = createMockSession()
    const lateStop = bridge.attachRemoteSession("host-c", lateSession.session)
    expect(lateSession.listenerCount()).toBe(0)
    lateStop()

    // buildRemoteHostDescriptors caps remote hosts at 63 (+ local host = 64 schema cap).
    const manyHosts: StoredRemoteHost[] = Array.from({ length: 70 }, (_, i) => ({
      id: `h-${i}`,
      name: `Host ${i}`,
      hostKey: "K".repeat(43),
      kind: "headless",
      badgeColor: "green",
      relayAddress: null,
      relayTokenSealed: null,
      lanAddresses: [],
      lastConnectedAt: null,
    }))
    expect(
      buildRemoteHostDescriptors(
        manyHosts,
        () => undefined,
        () => "offline",
      ),
    ).toHaveLength(63)

    stop()
  })
})
