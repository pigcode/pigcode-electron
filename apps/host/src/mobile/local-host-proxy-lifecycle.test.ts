/** 验证多主机摘要 48 KiB 字节裁剪、远程异常隔离、本地单机 summary、UTF-8 提醒上限与桥接热切换/释放生命周期。 */
import { randomUUID } from "node:crypto"
import {
  HOST_LOCAL_ID,
  MOBILE_HOSTS_PROXY_FEATURE,
  mobileComputerSummaryResultSchema,
  mobileFeatures,
  mobileHostsMethods,
  mobileSummaryMaxItems,
  mobileSummaryMethods,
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
  makeRemoteHost,
  makeSummaryResult,
  seedThreadRun,
} from "./local-host-proxy-router.test-helpers"
import { pairedDeviceId } from "./paired-devices"
import { MobilePushReminders } from "./push-reminders"

describe("multi-host summary edge cases & local-only host.rpc", () => {
  it("keeps 0-remote fast path and host.rpc(local, mobile.summary) strictly single-host, orders failed rank 1, isolates remote errors/invalid payloads, and enforces 48 KiB byte cap", async () => {
    const fixture = await createSidebarHostFixture()
    const bridge = new LocalHostMobileProxyBridge({
      localHostName: () => "Local Mac A",
      onRemoteReminder: () => {},
    })
    const pair = createFakeBridgePortPair()
    bridge.attachPort(pair.hostPort)

    try {
      const project = fixture.ctx.projects.add("/tmp/edge-sum-proj", "本地仓库")
      const localUnread = fixture.ctx.threads.create(project.id, "本地未读", "fake")
      seedThreadRun(fixture.ctx, localUnread.id, "run_lu", "completed", "2026-11-29T12:00:00.000Z")

      const peerProxy = bridge.createPeerSession({
        deviceId: pairedDeviceId(fixture.deviceKey),
        deviceName: "iPhone",
        features: ["sidebar.read", "computer.summary", MOBILE_HOSTS_PROXY_FEATURE],
        sendNotification: () => {},
      })
      const phone = fixture.openPhone({
        features: ["sidebar.read", "computer.summary", MOBILE_HOSTS_PROXY_FEATURE],
        hostProxy: peerProxy,
      })

      // 1) 无远程主机快路径：不打 hostId/hostName/badgeColor，也不发 proxy.open
      const zeroRemote = mobileComputerSummaryResultSchema.parse(
        (await phone.call(mobileSummaryMethods.summary)).result,
      )
      expect(zeroRemote.items).toHaveLength(1)
      expect(zeroRemote.items[0]).not.toHaveProperty("hostId")
      expect(pair.mainReceived).toEqual([])

      // 2) 配置 3 台在线远程主机（好主机 / 报错主机 / 畸形响应主机），验证 host.rpc(local, mobile.summary) 仅查本机不扇出
      pair.sendFromMain(
        buildCatalogSync(
          [
            makeRemoteHost("remote-good", { name: "主机 B", badgeColor: "green" }),
            makeRemoteHost("remote-err", { name: "报错主机", badgeColor: "rose" }),
            makeRemoteHost("remote-bad", { name: "畸形主机", badgeColor: "amber" }),
          ],
          { localBadgeColor: "blue" },
        ),
      )

      const localOnlySummary = mobileComputerSummaryResultSchema.parse(
        (
          await phone.call(mobileHostsMethods.rpc, {
            hostId: HOST_LOCAL_ID,
            method: mobileSummaryMethods.summary,
            params: {},
          })
        ).result,
      )
      expect(localOnlySummary.counts.total).toBe(1)
      expect(localOnlySummary.items[0]).not.toHaveProperty("hostId")
      expect(pair.mainReceived).toEqual([])

      // 3) 顶层 mobile.summary 合并：remote-err 返回错误、remote-bad 返回畸形数据均被隔离；
      //    remote-good 返回 waiting-approval(rank 0) + failed(rank 1)，验证 0 < 1 < 2 排序
      const firstMergedPromise = phone.call(mobileSummaryMethods.summary)
      await expect
        .poll(
          () =>
            pair.mainReceived.filter((m) => (m as { type?: string }).type === "proxy.open").length,
        )
        .toBe(3)

      const opens = pair.mainReceived.filter(
        (m) => (m as { type?: string }).type === "proxy.open",
      ) as Array<{ proxyId: string; hostId: string }>
      for (const op of opens) {
        pair.sendFromMain({
          type: "proxy.opened",
          proxyId: op.proxyId,
          features: ["computer.summary"],
        })
      }
      const frameFor = (hostId: string) => {
        const proxyId = opens.find((o) => o.hostId === hostId)!.proxyId
        const frame = pair.mainReceived
          .filter(
            (m) =>
              (m as { type?: string; proxyId?: string }).type === "proxy.frame" &&
              (m as { proxyId?: string }).proxyId === proxyId,
          )
          .at(-1) as { message: { id: string } }
        return { proxyId, id: frame.message.id }
      }

      const errF = frameFor("remote-err")
      pair.sendFromMain({
        type: "proxy.frame",
        proxyId: errF.proxyId,
        message: {
          jsonrpc: "2.0",
          id: errF.id,
          error: { code: "COMMAND_FAILED", message: "boom", retryable: true },
        },
      })
      const badF = frameFor("remote-bad")
      pair.sendFromMain({
        type: "proxy.frame",
        proxyId: badF.proxyId,
        message: { jsonrpc: "2.0", id: badF.id, result: { invalid: true } },
      })
      const goodF = frameFor("remote-good")
      pair.sendFromMain({
        type: "proxy.frame",
        proxyId: goodF.proxyId,
        message: {
          jsonrpc: "2.0",
          id: goodF.id,
          result: makeSummaryResult({
            counts: { attention: 1, error: 1, unread: 0, working: 0, total: 2 },
            items: [
              {
                threadId: "th_r_failed",
                projectId: "pr_r",
                projectName: "远端",
                title: "远程出错",
                updatedAt: "2026-11-29T13:00:00.000Z",
                status: "failed",
                unread: true,
                pinned: false,
              },
              {
                threadId: "th_r_attn",
                projectId: "pr_r",
                projectName: "远端",
                title: "远程审批",
                updatedAt: "2026-11-29T08:00:00.000Z",
                status: "waiting-approval",
                pendingKind: "approval",
                unread: true,
                pinned: false,
              },
            ],
          }),
        },
      })

      const merged = mobileComputerSummaryResultSchema.parse((await firstMergedPromise).result)
      expect(merged.counts).toEqual({ attention: 1, error: 1, unread: 1, working: 0, total: 3 })
      expect(merged.items.map((item) => [item.status, item.threadId, item.hostId])).toEqual([
        ["waiting-approval", "th_r_attn", "remote-good"],
        ["failed", "th_r_failed", "remote-good"],
        ["completed", localUnread.id, HOST_LOCAL_ID],
      ])

      // 4) 48 KiB JSON 字节预算裁剪分支：仅 40 条（< 50 上限）带长中文标题/预览，触发字节预算截断
      pair.sendFromMain(
        buildCatalogSync([makeRemoteHost("remote-good", { name: "主机 B", badgeColor: "green" })], {
          localBadgeColor: "blue",
        }),
      )
      const byteCapPromise = phone.call(mobileSummaryMethods.summary)
      const goodProxyId = opens.find((o) => o.hostId === "remote-good")!.proxyId
      await expect
        .poll(
          () =>
            pair.mainReceived.filter(
              (m) =>
                (m as { type?: string; proxyId?: string }).type === "proxy.frame" &&
                (m as { proxyId?: string }).proxyId === goodProxyId,
            ).length,
        )
        .toBe(2)
      const secondGoodF = frameFor("remote-good")
      const bulkyItems = Array.from({ length: 40 }, (_, i) => ({
        threadId: `th_big_${String(i).padStart(2, "0")}`,
        projectId: "pr_big",
        projectName: "长".repeat(200),
        title: "标".repeat(500),
        updatedAt: `2026-11-29T10:${String(i).padStart(2, "0")}:00.000Z`,
        status: "waiting-approval" as const,
        pendingKind: "approval" as const,
        pendingPreview: "预".repeat(120),
        unread: true,
        pinned: false,
      }))
      pair.sendFromMain({
        type: "proxy.frame",
        proxyId: secondGoodF.proxyId,
        message: {
          jsonrpc: "2.0",
          id: secondGoodF.id,
          result: makeSummaryResult({
            counts: { attention: 40, total: 40 },
            items: bulkyItems,
          }),
        },
      })

      const capped = mobileComputerSummaryResultSchema.parse((await byteCapPromise).result)
      expect(capped.truncated).toBe(true)
      expect(capped.items.length).toBeGreaterThan(0)
      expect(capped.items.length).toBeLessThan(mobileSummaryMaxItems)
      expect(
        Buffer.byteLength(JSON.stringify({ jsonrpc: "2.0", id: "cap", result: capped }), "utf8"),
      ).toBeLessThanOrEqual(48 * 1024)

      phone.rpc.stop()
    } finally {
      bridge.dispose()
      await fixture.dispose()
    }
  })
})

describe("MobilePushReminders UTF-8 byte cap & invalid hostId guards", () => {
  it("drops multi-byte UTF-8 threadId/eventId overflows and invalid hostIds while delivering valid ones", async () => {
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
        apns: { token: "bb".repeat(32), environment: "sandbox", observationId: randomUUID() },
      })

      // 45 个汉字：JS 长度 52 <= 128 通过 Zod，但 UTF-8 字节 7 + 135 = 142 > 128，必须丢弃
      push.forwardRemoteReminder("b", {
        version: 1,
        eventId: "evt-ok",
        threadId: "测".repeat(45),
        kind: "approval",
      })
      // 85 个汉字：JS 长度 92 <= 256 通过 Zod，但 UTF-8 字节 7 + 255 = 262 > 256，必须丢弃
      push.forwardRemoteReminder("b", {
        version: 1,
        eventId: "事".repeat(85),
        threadId: "th-ok",
        kind: "approval",
      })
      for (const badHostId of ["", "   ", HOST_LOCAL_ID, "a:b"]) {
        push.forwardRemoteReminder(badHostId, {
          version: 1,
          eventId: "evt-bad-host",
          threadId: "th-bad-host",
          kind: "completed",
        })
      }
      // 合法提醒应正常投递
      push.forwardRemoteReminder("b", {
        version: 1,
        eventId: "evt-valid",
        threadId: "th-valid",
        kind: "failed",
      })

      await expect.poll(() => delivered).toHaveLength(1)
      expect(delivered[0]?.reminder).toEqual({
        version: 1,
        eventId: "host:b:evt-valid",
        threadId: "host:b:th-valid",
        kind: "failed",
      })
    } finally {
      await fixture.dispose()
    }
  })
})

describe("LocalHostMobileProxyBridge lifecycle, hot-swap, per-call timeout, and label safety", () => {
  it("handles attachPort hot-replacement, dispose without proxy.close, per-call timeoutMs cleanup, and surrogate-safe labels", async () => {
    const danglingLabel = `${"a".repeat(79)}😀`
    const bridge = new LocalHostMobileProxyBridge({
      localHostName: () => danglingLabel,
      onRemoteReminder: () => {},
      callTimeoutMs: 30_000,
    })
    const portA = createFakeBridgePortPair()
    bridge.attachPort(portA.hostPort)
    portA.sendFromMain(buildCatalogSync([makeRemoteHost("remote-1")]))

    const peer = bridge.createPeerSession({
      deviceId: TEST_DEVICE_ID,
      deviceName: danglingLabel,
      features: ["sidebar.read", MOBILE_HOSTS_PROXY_FEATURE],
      sendNotification: () => {},
    })

    // 截断含 emoji 的 80 字符标签时绝不残留孤立高代理码元
    const localName = peer.listHosts().hosts[0]!.name
    expect(localName.length).toBeLessThanOrEqual(80)
    expect(/[\uD800-\uDBFF]$/.test(localName)).toBe(false)

    // 单次调用 timeoutMs（35ms << 默认 30s）：超时后立即拒绝、关闭卡死的 opening 通道并发送 proxy.close
    const quickTimeout = peer.callRemote("remote-1", "mobile.summary", {}, { timeoutMs: 35 })
    const stuckOpen = portA.mainReceived[0] as { type: string; proxyId: string }
    expect(stuckOpen.type).toBe("proxy.open")
    await expect(quickTimeout).rejects.toMatchObject({ code: "HOST_OFFLINE", retryable: true })
    expect(portA.mainReceived).toContainEqual({ type: "proxy.close", proxyId: stuckOpen.proxyId })

    // 后续请求会重新打开新 proxyId 且不会收到旧超时帧污染
    const freshCall = peer.callRemote("remote-1", "project.list", {})
    const freshOpen = portA.mainReceived
      .filter((m) => (m as { type?: string }).type === "proxy.open")
      .at(-1) as { proxyId: string }
    expect(freshOpen.proxyId).not.toBe(stuckOpen.proxyId)

    // attachPort 热替换：旧端口在途 callRemote 与 getSnapshot 均以 HOST_OFFLINE 拒绝，旧端口关闭
    const snapOnOld = peer.getSnapshot("remote-1")
    const portB = createFakeBridgePortPair()
    bridge.attachPort(portB.hostPort)
    expect(portA.isClosed()).toBe(true)
    await expect(freshCall).rejects.toMatchObject({ code: "HOST_OFFLINE", retryable: true })
    await expect(snapOnOld).rejects.toMatchObject({ code: "HOST_OFFLINE", retryable: true })

    // 新端口正常工作后调用 dispose()：拒绝所有在途请求且不向 Main 发送 proxy.close，关闭端口
    portB.sendFromMain(buildCatalogSync([makeRemoteHost("remote-1")]))
    const callBeforeDispose = peer.callRemote("remote-1", "project.list", {})
    const snapBeforeDispose = peer.getSnapshot("remote-1")
    bridge.dispose()

    expect(bridge.attached).toBe(false)
    expect(portB.isClosed()).toBe(true)
    await expect(callBeforeDispose).rejects.toMatchObject({ code: "HOST_OFFLINE", retryable: true })
    await expect(snapBeforeDispose).rejects.toMatchObject({ code: "HOST_OFFLINE", retryable: true })
    expect(portB.mainReceived.some((m) => (m as { type?: string }).type === "proxy.close")).toBe(
      false,
    )
  })

  it("broadcasts hosts.changed immediately when MobileConnections.setHostName updates local host name", async () => {
    const fixture = await createConnectionsFixture()
    try {
      const pair = createFakeBridgePortPair()
      fixture.connections.attachRemoteHostsBridge(pair.hostPort)
      pair.sendFromMain(buildCatalogSync([makeRemoteHost("nas-1", { name: "Home NAS" })]))

      const subscribedPhone = await connectMobileOverLan({
        lanUrl: fixture.lanUrl,
        hostPub: fixture.hostPub,
        phoneKey: fixture.phoneKey,
        features: mobileFeatures,
      })
      const unsubscribedPhone = await connectMobileOverLan({
        lanUrl: fixture.lanUrl,
        hostPub: fixture.hostPub,
        phoneKey: fixture.phoneKey,
        features: mobileFeatures,
      })
      expect((await subscribedPhone.call(mobileHostsMethods.subscribe)).error).toBeUndefined()

      fixture.connections.setHostName("Studio MacBook")
      const changed = await Promise.race([
        subscribedPhone.nextMessage(),
        new Promise<null>((resolve) => setTimeout(() => resolve(null), 500)),
      ])
      expect(changed).toMatchObject({
        jsonrpc: "2.0",
        method: mobileHostsMethods.changed,
        params: {
          defaultTargetHostId: HOST_LOCAL_ID,
          hosts: [
            expect.objectContaining({
              id: HOST_LOCAL_ID,
              name: "Studio MacBook",
              kind: "local",
            }),
            expect.objectContaining({ id: "nas-1", name: "Home NAS" }),
          ],
        },
      })

      // 相同名称重复设置不重复广播，未订阅端也不应收到 hosts.changed
      fixture.connections.setHostName("Studio MacBook")
      const duplicate = await Promise.race([
        subscribedPhone.nextMessage(),
        new Promise<null>((resolve) => setTimeout(() => resolve(null), 80)),
      ])
      const unsubMsg = await Promise.race([
        unsubscribedPhone.nextMessage(),
        new Promise<null>((resolve) => setTimeout(() => resolve(null), 80)),
      ])
      expect(duplicate).toBeNull()
      expect(unsubMsg).toBeNull()

      subscribedPhone.close()
      unsubscribedPhone.close()
    } finally {
      await fixture.dispose()
    }
  })
})
