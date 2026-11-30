/** 验证 LocalHostMobileProxyBridge、MobilePushReminders 远程转发与 MobileConnections 特性门控。 */
import { randomUUID } from "node:crypto"
import { MessageChannel as WorkerMessageChannel } from "node:worker_threads"
import {
  HOST_LOCAL_ID,
  MOBILE_HOSTS_PROXY_FEATURE,
  mobileFeatures,
  mobileHostsMethods,
  type HostReminder,
} from "@pigcode/contracts"
import { describe, expect, it } from "vitest"
import { mobileTestCipher } from "../rpc/mobile-test-fixture"
import { LocalHostMobileProxyBridge } from "./local-host-proxy-router"
import {
  TEST_DEVICE_ID,
  buildCatalogSync,
  connectMobileOverLan,
  createConnectionsFixture,
  createFakeBridgePortPair,
  createFakePushRelay,
  createSidebarHostFixture,
  createWebOnlyBridgePortPair,
  makeRemoteHost,
  makeStatusHost,
} from "./local-host-proxy-router.test-helpers"
import { pairedDeviceId } from "./paired-devices"
import { MobilePushReminders } from "./push-reminders"
import { MobileRequestError } from "./request-error"

describe("LocalHostMobileProxyBridge", () => {
  it("tracks attached state, syncs catalog with 64-host cap, pushes hosts.changed, and supports Node/Web ports", async () => {
    const reminders: Array<{ hostId: string; reminder: HostReminder }> = []
    const bridge = new LocalHostMobileProxyBridge({
      localHostName: () => "MacBook Pro A",
      onRemoteReminder: (hostId, reminder) => reminders.push({ hostId, reminder }),
    })
    expect(bridge.attached).toBe(false)

    const pair = createFakeBridgePortPair(true)
    bridge.attachPort(pair.hostPort)
    expect(bridge.attached).toBe(true)

    const subNotifications: unknown[] = []
    const unsubNotifications: unknown[] = []
    const peerSub = bridge.createPeerSession({
      deviceId: TEST_DEVICE_ID,
      deviceName: "iPhone A",
      features: ["sidebar.read", MOBILE_HOSTS_PROXY_FEATURE],
      sendNotification: (msg) => subNotifications.push(msg),
    })
    const peerUnsub = bridge.createPeerSession({
      deviceId: "c".repeat(64),
      deviceName: "iPhone B",
      features: ["sidebar.read", MOBILE_HOSTS_PROXY_FEATURE],
      sendNotification: (msg) => unsubNotifications.push(msg),
    })
    peerSub.subscribeHosts()

    // 先对 remote-tail 建立活跃通道，再发送 64 台新主机将其挤出前 63 上限，验证通道自动以 HOST_NOT_FOUND 关闭
    pair.sendFromMain(buildCatalogSync([makeRemoteHost("remote-tail")]))
    const pushedOutCall = peerSub.callRemote("remote-tail", "project.list", {})
    const manyRemotes = [
      ...Array.from({ length: 63 }, (_, i) => makeRemoteHost(`remote-${i}`)),
      makeRemoteHost("remote-tail"),
    ]
    pair.sendFromMain(
      buildCatalogSync(manyRemotes, {
        defaultTargetHostId: "remote-tail",
        localBadgeColor: "violet",
      }),
    )
    await expect(pushedOutCall).rejects.toMatchObject({ code: "HOST_NOT_FOUND", retryable: false })

    const list = peerSub.listHosts()
    expect(list.defaultTargetHostId).toBe(HOST_LOCAL_ID)
    expect(list.hosts).toHaveLength(64)
    expect(list.hosts[0]).toEqual({
      id: HOST_LOCAL_ID,
      name: "MacBook Pro A",
      kind: "local",
      badgeColor: "violet",
      status: "connected",
      proxySupported: true,
      lastConnectedAt: null,
    })
    expect(list.hosts[63]?.id).toBe("remote-62")
    await expect(peerSub.getSnapshot("remote-tail")).rejects.toMatchObject({
      code: "HOST_NOT_FOUND",
      retryable: false,
    })
    await expect(peerSub.callRemote("remote-tail", "project.list", {})).rejects.toMatchObject({
      code: "HOST_NOT_FOUND",
      retryable: false,
    })
    expect(subNotifications.at(-1)).toEqual({
      jsonrpc: "2.0",
      method: mobileHostsMethods.changed,
      params: list,
    })
    expect(unsubNotifications).toEqual([])

    // `.on("message")` 端口仅带 `{ data }`（无 `ports` 字段）同样正确解包
    const dataOnlyPair = createFakeBridgePortPair("data-only")
    bridge.attachPort(dataOnlyPair.hostPort)
    expect(pair.isClosed()).toBe(true)
    dataOnlyPair.sendFromMain({
      type: "host.reminder",
      hostId: "remote-1",
      reminder: { version: 1, eventId: "evt-data-only", threadId: "th-1", kind: "approval" },
    })
    expect(reminders).toHaveLength(1)

    // 纯 addEventListener（无 `.on`）的 Web MessagePort 与真实 worker_threads.MessageChannel 均兼容
    const webOnly = createWebOnlyBridgePortPair()
    bridge.attachPort(webOnly.hostPort)
    expect(webOnly.isStarted()).toBe(true)
    webOnly.sendFromMain(
      buildCatalogSync([makeRemoteHost("remote-web")], {
        defaultTargetHostId: "remote-web",
        localBadgeColor: "amber",
      }),
    )
    expect(peerSub.listHosts().defaultTargetHostId).toBe("remote-web")

    const workerChan = new WorkerMessageChannel()
    bridge.attachPort(workerChan.port1)
    workerChan.port2.postMessage({
      type: "host.reminder",
      hostId: "remote-1",
      reminder: { version: 1, eventId: "evt-worker", threadId: "th-1", kind: "completed" },
    })
    await expect.poll(() => reminders).toHaveLength(2)

    bridge.dispose()
    expect(bridge.attached).toBe(false)
    workerChan.port2.close()
    peerUnsub.close()
  })

  it("handles hosts.snapshot round-trip, rejects local/unknown with HOST_NOT_FOUND, and times out cleanly", async () => {
    const bridge = new LocalHostMobileProxyBridge({
      localHostName: () => "Mac A",
      onRemoteReminder: () => {},
      snapshotTimeoutMs: 40,
    })
    const pair = createFakeBridgePortPair()
    bridge.attachPort(pair.hostPort)
    pair.sendFromMain(buildCatalogSync([makeStatusHost("remote-offline", "offline")]))

    const peer = bridge.createPeerSession({
      deviceId: TEST_DEVICE_ID,
      deviceName: "iPhone",
      features: [MOBILE_HOSTS_PROXY_FEATURE],
      sendNotification: () => {},
    })

    await expect(peer.getSnapshot(HOST_LOCAL_ID)).rejects.toMatchObject({
      code: "HOST_NOT_FOUND",
      retryable: false,
    })
    await expect(peer.getSnapshot("missing-host")).rejects.toMatchObject({
      code: "HOST_NOT_FOUND",
      retryable: false,
    })

    const snapPromise = peer.getSnapshot("remote-offline")
    const req = pair.mainReceived[0] as { type: string; requestId: string; hostId: string }
    expect(req).toMatchObject({ type: "snapshot.get", hostId: "remote-offline" })

    const expectedSnapshot = {
      hostId: "remote-offline",
      projects: [{ id: "pr_1", name: "Repo B" }],
      threads: [],
      syncedAt: 1_800_000_000_000,
    }
    pair.sendFromMain({
      type: "snapshot.reply",
      requestId: req.requestId,
      snapshot: expectedSnapshot,
    })
    await expect(snapPromise).resolves.toEqual(expectedSnapshot)

    await expect(peer.getSnapshot("remote-offline")).rejects.toMatchObject({
      code: "HOST_OFFLINE",
      retryable: true,
    })
    bridge.dispose()
  })

  it("enforces host.rpc error codes, proxy.closed mappings, and single-hop recursion guards", async () => {
    const bridge = new LocalHostMobileProxyBridge({
      localHostName: () => "Mac A",
      onRemoteReminder: () => {},
      callTimeoutMs: 40,
    })
    const pair = createFakeBridgePortPair()
    bridge.attachPort(pair.hostPort)
    pair.sendFromMain(
      buildCatalogSync([
        makeStatusHost("h-offline", "offline"),
        makeStatusHost("h-connecting", "connecting"),
        makeStatusHost("h-revoked", "revoked"),
        makeStatusHost("h-auth", "auth-failed"),
        makeStatusHost("h-incompat", "incompatible"),
        makeRemoteHost("h-old", { status: "connected", proxySupported: false }),
        makeRemoteHost("h-ok", { status: "connected", proxySupported: true }),
      ]),
    )
    const peer = bridge.createPeerSession({
      deviceId: TEST_DEVICE_ID,
      deviceName: "iPhone",
      features: ["sidebar.read", MOBILE_HOSTS_PROXY_FEATURE],
      sendNotification: () => {},
    })

    await expect(peer.callRemote("h-missing", "project.list", {})).rejects.toMatchObject({
      code: "HOST_NOT_FOUND",
      retryable: false,
    })
    for (const [id, retryable] of [
      ["h-offline", true],
      ["h-connecting", true],
      ["h-revoked", false],
      ["h-auth", false],
      ["h-incompat", false],
    ] as const) {
      await expect(peer.callRemote(id, "project.list", {})).rejects.toMatchObject({
        code: "HOST_OFFLINE",
        retryable,
      })
    }
    await expect(peer.callRemote("h-old", "project.list", {})).rejects.toMatchObject({
      code: "HOST_UPDATE_REQUIRED",
      retryable: false,
    })
    const forbiddenMethods = [
      ...Object.values(mobileHostsMethods),
      "hosts.unknown",
      "host.identity",
      "host.setName",
      "reminders.status",
      "reminders.configure",
      "mobile.reminders.configure",
      "relay.saveReceipt",
    ]
    for (const m of forbiddenMethods) {
      await expect(peer.callRemote("h-ok", m, {})).rejects.toMatchObject({
        code: "METHOD_NOT_AVAILABLE",
      })
    }
    expect(pair.mainReceived).toEqual([])

    // 校验所有 proxy.closed 关闭码映射
    const cases = [
      ["HOST_BUSY", "HOST_BUSY", true],
      ["HOST_NOT_FOUND", "HOST_NOT_FOUND", false],
      ["HOST_OFFLINE", "HOST_OFFLINE", true],
      ["HOST_UPDATE_REQUIRED", "HOST_UPDATE_REQUIRED", false],
      ["CLOSED", "HOST_OFFLINE", true],
    ] as const
    for (const [closeCode, expectedCode, expectedRetryable] of cases) {
      const pending = peer.callRemote("h-ok", "project.list", {})
      const opened = pair.mainReceived.at(-1) as { type: string; proxyId: string }
      expect(opened.type).toBe("proxy.open")
      pair.sendFromMain({ type: "proxy.closed", proxyId: opened.proxyId, code: closeCode })
      await expect(pending).rejects.toMatchObject({
        code: expectedCode,
        retryable: expectedRetryable,
      })
    }

    // opening 阶段超时后会拒绝并关闭卡死通道
    await expect(peer.callRemote("h-ok", "project.list", {})).rejects.toMatchObject({
      code: "HOST_OFFLINE",
      retryable: true,
    })
    bridge.dispose()
  })

  it("multiplexes concurrent calls on one proxy.open, flushes FIFO, routes replies/events, and closes cleanly", async () => {
    const bridge = new LocalHostMobileProxyBridge({
      localHostName: () => "Mac A",
      onRemoteReminder: () => {},
    })
    const pair = createFakeBridgePortPair()
    bridge.attachPort(pair.hostPort)
    pair.sendFromMain(buildCatalogSync([makeRemoteHost("remote-1"), makeRemoteHost("remote-2")]))

    const notifications: unknown[] = []
    const peer = bridge.createPeerSession({
      deviceId: TEST_DEVICE_ID,
      deviceName: "My iPhone",
      features: [
        "sidebar.read",
        "timeline.read",
        MOBILE_HOSTS_PROXY_FEATURE,
        "reminders.status",
        "reminders.apns",
        "relay.saveReceipt",
      ],
      sendNotification: (msg) => notifications.push(msg),
    })

    const first = peer.callRemote("remote-1", "project.list", { offset: 0 })
    const second = peer.callRemote("remote-1", "thread.list", { limit: 10 })
    const third = peer.callRemote("remote-1", "custom.op", {})
    expect(pair.mainReceived).toHaveLength(1)
    const openMsg = pair.mainReceived[0] as { type: string; proxyId: string; features: string[] }
    expect(openMsg).toEqual({
      type: "proxy.open",
      proxyId: expect.any(String),
      hostId: "remote-1",
      deviceId: TEST_DEVICE_ID,
      deviceName: "My iPhone",
      features: ["sidebar.read", "timeline.read"],
    })

    pair.sendFromMain({
      type: "proxy.opened",
      proxyId: openMsg.proxyId,
      features: ["sidebar.read", "timeline.read"],
    })
    expect(pair.mainReceived).toHaveLength(4)
    const f1 = pair.mainReceived[1] as { message: { id: string; method: string } }
    const f2 = pair.mainReceived[2] as { message: { id: string; method: string } }
    const f3 = pair.mainReceived[3] as { message: { id: string; method: string } }
    expect([f1.message.method, f2.message.method, f3.message.method]).toEqual([
      "project.list",
      "thread.list",
      "custom.op",
    ])

    pair.sendFromMain({
      type: "proxy.frame",
      proxyId: openMsg.proxyId,
      message: {
        jsonrpc: "2.0",
        id: f2.message.id,
        error: { code: "RESOURCE_NOT_AVAILABLE", message: "missing", retryable: false },
      },
    })
    pair.sendFromMain({
      type: "proxy.frame",
      proxyId: openMsg.proxyId,
      message: {
        jsonrpc: "2.0",
        id: f3.message.id,
        error: { code: "FUTURE_UNKNOWN_CODE", message: "boom", retryable: true },
      },
    })
    pair.sendFromMain({
      type: "proxy.frame",
      proxyId: openMsg.proxyId,
      message: { jsonrpc: "2.0", id: f1.message.id, result: [{ id: "p1", name: "Repo" }] },
    })

    await expect(first).resolves.toEqual([{ id: "p1", name: "Repo" }])
    await expect(second).rejects.toSatisfy(
      (err: unknown) =>
        err instanceof MobileRequestError &&
        err.code === "RESOURCE_NOT_AVAILABLE" &&
        err.retryable === false,
    )
    await expect(third).rejects.toSatisfy(
      (err: unknown) =>
        err instanceof MobileRequestError &&
        err.code === "COMMAND_FAILED" &&
        err.retryable === true,
    )

    pair.sendFromMain({
      type: "proxy.frame",
      proxyId: openMsg.proxyId,
      message: { jsonrpc: "2.0", method: "sidebar.changed", params: { reason: "thread" } },
    })
    expect(notifications).toEqual([
      {
        jsonrpc: "2.0",
        method: mobileHostsMethods.event,
        params: { hostId: "remote-1", method: "sidebar.changed", params: { reason: "thread" } },
      },
    ])

    const pending2 = peer.callRemote("remote-2", "project.list", {})
    const openMsg2 = pair.mainReceived[4] as { type: string; proxyId: string }
    peer.close()
    await expect(pending2).rejects.toMatchObject({ code: "HOST_OFFLINE", retryable: true })
    const closedIds = pair.mainReceived
      .filter((m) => (m as { type?: string }).type === "proxy.close")
      .map((m) => (m as { proxyId: string }).proxyId)
      .sort()
    expect(closedIds).toEqual([openMsg.proxyId, openMsg2.proxyId].sort())

    // catalog.sync 标记离线 -> HOST_OFFLINE；彻底移除 -> HOST_NOT_FOUND
    const peer2 = bridge.createPeerSession({
      deviceId: TEST_DEVICE_ID,
      deviceName: "iPhone 2",
      features: ["sidebar.read", MOBILE_HOSTS_PROXY_FEATURE],
      sendNotification: () => {},
    })
    const inflightOffline = peer2.callRemote("remote-1", "project.list", {})
    const inflightRemoved = peer2.callRemote("remote-2", "project.list", {})
    pair.sendFromMain(buildCatalogSync([makeStatusHost("remote-1", "offline")]))
    await expect(inflightOffline).rejects.toMatchObject({ code: "HOST_OFFLINE", retryable: true })
    await expect(inflightRemoved).rejects.toMatchObject({
      code: "HOST_NOT_FOUND",
      retryable: false,
    })

    bridge.dispose()
  })
})

describe("MobilePushReminders & MobileConnections negotiation", () => {
  it("encodes remote host reminders as host:<hostId>:<id>, drops invalid raw reminders, and delivers via relay", async () => {
    const fixture = await createSidebarHostFixture()
    try {
      const { relay, delivered } = createFakePushRelay()
      const push = new MobilePushReminders(
        fixture.ctx,
        fixture.devices,
        mobileTestCipher,
        () => relay,
      )
      await push.report(fixture.deviceKey, {
        enabled: true,
        permission: "granted",
        apns: { token: "aa".repeat(32), environment: "sandbox", observationId: randomUUID() },
      })

      push.forwardRemoteReminder("remote-b", {
        version: 1,
        eventId: "request:req-1",
        threadId: "th-42",
        kind: "approval",
      })
      for (const invalid of [
        { version: 1, eventId: "evt-empty-thread", threadId: "", kind: "approval" as const },
        { version: 1, eventId: "", threadId: "th-empty-evt", kind: "approval" as const },
        { version: 1, eventId: "evt-long", threadId: "t".repeat(125), kind: "completed" as const },
      ]) {
        push.forwardRemoteReminder("remote-b", invalid)
      }

      await expect.poll(() => delivered).toHaveLength(1)
      expect(delivered[0]?.reminder).toEqual({
        version: 1,
        eventId: "host:remote-b:request:req-1",
        threadId: "host:remote-b:th-42",
        kind: "approval",
      })
      expect(delivered[0]?.target.deviceId).toBe(pairedDeviceId(fixture.deviceKey))
    } finally {
      await fixture.dispose()
    }
  })

  it("negotiates hosts.proxy only after attachRemoteHostsBridge is called on MobileConnections", async () => {
    const fixture = await createConnectionsFixture()
    try {
      const headlessPhone = await connectMobileOverLan({
        lanUrl: fixture.lanUrl,
        hostPub: fixture.hostPub,
        phoneKey: fixture.phoneKey,
        features: mobileFeatures,
      })
      expect(headlessPhone.welcome.features).not.toContain(MOBILE_HOSTS_PROXY_FEATURE)
      expect((await headlessPhone.call(mobileHostsMethods.list)).error?.code).toBe(
        "METHOD_NOT_AVAILABLE",
      )
      headlessPhone.close()

      const pair = createFakeBridgePortPair()
      fixture.connections.attachRemoteHostsBridge(pair.hostPort)
      pair.sendFromMain(buildCatalogSync([makeRemoteHost("nas-1", { name: "Home NAS" })]))

      const desktopPhone = await connectMobileOverLan({
        lanUrl: fixture.lanUrl,
        hostPub: fixture.hostPub,
        phoneKey: fixture.phoneKey,
        features: mobileFeatures,
      })
      expect(desktopPhone.welcome.features).toContain(MOBILE_HOSTS_PROXY_FEATURE)
      expect((await desktopPhone.call(mobileHostsMethods.list)).result).toMatchObject({
        defaultTargetHostId: HOST_LOCAL_ID,
        hosts: [
          expect.objectContaining({ id: HOST_LOCAL_ID, kind: "local" }),
          expect.objectContaining({ id: "nas-1", name: "Home NAS", kind: "headless" }),
        ],
      })
      desktopPhone.close()
    } finally {
      await fixture.dispose()
    }
  })
})
