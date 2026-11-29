/** 验证 MobileSidebarRpc 多主机路由、权限吊销、生命周期清理与 multi-host mobile.summary 汇聚裁剪。 */
import {
  HOST_LOCAL_ID,
  MOBILE_HOSTS_PROXY_FEATURE,
  mobileComputerSummaryResultSchema,
  mobileHostsMethods,
  mobileSummaryMaxItems,
  mobileSummaryMethods,
} from "@pigcode/contracts"
import { describe, expect, it, vi } from "vitest"
import { LocalHostMobileProxyBridge } from "./local-host-proxy-router"
import {
  buildCatalogSync,
  createFakeBridgePortPair,
  createSidebarHostFixture,
  makeRemoteHost,
  makeStatusHost,
  makeSummaryResult,
  seedThreadRun,
} from "./local-host-proxy-router.test-helpers"
import { pairedDeviceId } from "./paired-devices"

describe("MobileSidebarRpc multi-host RPC & summary aggregation", () => {
  it("routes hosts.list/subscribe/snapshot/host.rpc, enforces revocation, and closes proxy on stop", async () => {
    const fixture = await createSidebarHostFixture()
    const bridge = new LocalHostMobileProxyBridge({
      localHostName: () => "Local Mac A",
      onRemoteReminder: () => {},
    })
    const pair = createFakeBridgePortPair()
    bridge.attachPort(pair.hostPort)

    try {
      const project = fixture.ctx.projects.add("/tmp/local-rpc-proj", "本地项目")
      pair.sendFromMain(buildCatalogSync([makeRemoteHost("remote-1", { name: "远程 B" })]))

      let forwardNote: (msg: unknown) => void = () => {}
      const peerProxy = bridge.createPeerSession({
        deviceId: pairedDeviceId(fixture.deviceKey),
        deviceName: "iPhone 17 Pro",
        features: ["sidebar.read", "computer.summary", MOBILE_HOSTS_PROXY_FEATURE],
        sendNotification: (msg) => forwardNote(msg),
      })
      const phone = fixture.openPhone({
        features: ["sidebar.read", "computer.summary", MOBILE_HOSTS_PROXY_FEATURE],
        hostProxy: peerProxy,
      })
      forwardNote = (msg) => phone.wire.host.send(msg)

      // hosts.subscribe + catalog.sync -> hosts.changed 推送
      expect((await phone.call(mobileHostsMethods.subscribe)).result).toEqual({})
      pair.sendFromMain(buildCatalogSync([makeRemoteHost("remote-1", { name: "远程 B-新" })]))
      await expect
        .poll(() =>
          phone.notifications.some(
            (n) => (n as { method?: string }).method === mobileHostsMethods.changed,
          ),
        )
        .toBe(true)

      // hosts.snapshot 转发与本地拒绝
      expect(
        (await phone.call(mobileHostsMethods.snapshot, { hostId: HOST_LOCAL_ID })).error,
      ).toMatchObject({ code: "HOST_NOT_FOUND", retryable: false })
      const snapPromise = phone.call(mobileHostsMethods.snapshot, { hostId: "remote-1" })
      await expect.poll(() => pair.mainReceived.length).toBeGreaterThan(0)
      const snapReq = pair.mainReceived[0] as { requestId: string }
      pair.sendFromMain({
        type: "snapshot.reply",
        requestId: snapReq.requestId,
        snapshot: { hostId: "remote-1", projects: [], threads: [], syncedAt: 1_800_000_000_000 },
      })
      expect((await snapPromise).result).toMatchObject({ hostId: "remote-1", projects: [] })

      // host.rpc(local) 本地派发 + 递归阻断
      expect(
        (
          await phone.call(mobileHostsMethods.rpc, {
            hostId: HOST_LOCAL_ID,
            method: "project.list",
            params: {},
          })
        ).result,
      ).toEqual([{ id: project.id, name: "本地项目" }])
      expect(
        (
          await phone.call(mobileHostsMethods.rpc, {
            hostId: HOST_LOCAL_ID,
            method: mobileHostsMethods.rpc,
            params: { hostId: HOST_LOCAL_ID, method: "project.list", params: {} },
          })
        ).error?.code,
      ).toBe("METHOD_NOT_AVAILABLE")
      expect(
        (
          await phone.call(mobileHostsMethods.rpc, {
            hostId: HOST_LOCAL_ID,
            method: "hosts.unknown",
            params: {},
          })
        ).error?.code,
      ).toBe("METHOD_NOT_AVAILABLE")

      // host.rpc(remote) + host.event 通知 + stop() 自动发送 proxy.close
      const remoteCall = phone.call(mobileHostsMethods.rpc, {
        hostId: "remote-1",
        method: "project.list",
        params: {},
      })
      await expect
        .poll(() => pair.mainReceived.some((m) => (m as { type?: string }).type === "proxy.open"))
        .toBe(true)
      const openMsg = pair.mainReceived.find(
        (m) => (m as { type?: string }).type === "proxy.open",
      ) as { proxyId: string }
      pair.sendFromMain({
        type: "proxy.opened",
        proxyId: openMsg.proxyId,
        features: ["sidebar.read"],
      })
      const frame = pair.mainReceived.find(
        (m) => (m as { type?: string }).type === "proxy.frame",
      ) as { message: { id: string } }
      pair.sendFromMain({
        type: "proxy.frame",
        proxyId: openMsg.proxyId,
        message: { jsonrpc: "2.0", id: frame.message.id, result: [{ id: "rp1", name: "远端仓" }] },
      })
      expect((await remoteCall).result).toEqual([{ id: "rp1", name: "远端仓" }])

      pair.sendFromMain({
        type: "proxy.frame",
        proxyId: openMsg.proxyId,
        message: { jsonrpc: "2.0", method: "sidebar.changed", params: {} },
      })
      await expect
        .poll(() =>
          phone.notifications.some(
            (n) => (n as { method?: string }).method === mobileHostsMethods.event,
          ),
        )
        .toBe(true)

      // 撤销配对设备后拒绝 hosts.list
      fixture.devices.remove(fixture.devices.find(fixture.deviceKey)!)
      expect((await phone.call(mobileHostsMethods.list)).error?.code).toBe("DEVICE_REVOKED")

      // stop() 释放 hostProxy 并发送 proxy.close
      phone.rpc.stop()
      expect(
        pair.mainReceived.some(
          (m) =>
            (m as { type?: string; proxyId?: string }).type === "proxy.close" &&
            (m as { proxyId?: string }).proxyId === openMsg.proxyId,
        ),
      ).toBe(true)
    } finally {
      bridge.dispose()
      await fixture.dispose()
    }
  })

  it("merges local + online remote summaries, skips offline/slow hosts, enforces 50-item/48KiB caps, and keeps legacy shape intact", async () => {
    const fixture = await createSidebarHostFixture()
    const bridge = new LocalHostMobileProxyBridge({
      localHostName: () => "Local Mac A",
      onRemoteReminder: () => {},
    })
    const pair = createFakeBridgePortPair()
    bridge.attachPort(pair.hostPort)

    try {
      const project = fixture.ctx.projects.add("/tmp/local-sum-proj", "本地项目")
      const localUnread = fixture.ctx.threads.create(project.id, "本地未读", "fake")
      seedThreadRun(fixture.ctx, localUnread.id, "run_l1", "completed", "2026-11-29T10:00:00.000Z")

      pair.sendFromMain(
        buildCatalogSync(
          [
            makeRemoteHost("remote-ok", { name: "远程 Mac B", badgeColor: "green" }),
            makeStatusHost("remote-off", "offline"),
            makeRemoteHost("remote-old", { proxySupported: false }),
            makeRemoteHost("remote-slow", { name: "慢主机", badgeColor: "amber" }),
          ],
          { localBadgeColor: "blue" },
        ),
      )

      const phoneWithProxy = fixture.openPhone({
        features: ["sidebar.read", "computer.summary", MOBILE_HOSTS_PROXY_FEATURE],
        hostProxy: bridge.createPeerSession({
          deviceId: pairedDeviceId(fixture.deviceKey),
          deviceName: "iPhone 17 Pro",
          features: ["sidebar.read", "computer.summary", MOBILE_HOSTS_PROXY_FEATURE],
          sendNotification: () => {},
        }),
      })
      const legacyPhone = fixture.openPhone({
        features: ["sidebar.read", "computer.summary"],
      })

      // 未协商 hosts.proxy 时不附带 hostId/hostName/badgeColor
      const legacySummary = mobileComputerSummaryResultSchema.parse(
        (await legacyPhone.call(mobileSummaryMethods.summary)).result,
      )
      expect(legacySummary.counts).toEqual({
        attention: 0,
        error: 0,
        unread: 1,
        working: 0,
        total: 1,
      })
      expect(legacySummary.items[0]).not.toHaveProperty("hostId")
      expect(legacySummary.items[0]).not.toHaveProperty("hostName")
      expect(legacySummary.items[0]).not.toHaveProperty("badgeColor")

      // 构造 50 条远程待审批项，验证合并后条数上限 50 且 truncated = true，且超时主机不拖垮摘要
      const remoteItems = Array.from({ length: 50 }, (_, idx) => ({
        threadId: `th_r_${String(idx).padStart(2, "0")}`,
        projectId: "pr_remote",
        projectName: "远程项目",
        title: `远程审批 ${idx}`,
        updatedAt: `2026-11-29T09:${String(idx).padStart(2, "0")}:00.000Z`,
        status: "waiting-approval" as const,
        pendingKind: "approval" as const,
        unread: true,
        pinned: false,
      }))

      vi.useFakeTimers()
      const summaryPromise = phoneWithProxy.call(mobileSummaryMethods.summary)
      await vi.advanceTimersByTimeAsync(10)

      const opens = pair.mainReceived.filter(
        (m) => (m as { type?: string }).type === "proxy.open",
      ) as Array<{ proxyId: string; hostId: string }>
      expect(opens.map((o) => o.hostId).sort()).toEqual(["remote-ok", "remote-slow"])

      const okOpen = opens.find((o) => o.hostId === "remote-ok")!
      pair.sendFromMain({
        type: "proxy.opened",
        proxyId: okOpen.proxyId,
        features: ["computer.summary"],
      })
      const okFrame = pair.mainReceived.find(
        (m) =>
          (m as { type?: string; proxyId?: string }).type === "proxy.frame" &&
          (m as { proxyId?: string }).proxyId === okOpen.proxyId,
      ) as { message: { id: string } }
      pair.sendFromMain({
        type: "proxy.frame",
        proxyId: okOpen.proxyId,
        message: {
          jsonrpc: "2.0",
          id: okFrame.message.id,
          result: makeSummaryResult({
            counts: { attention: 50, error: 0, unread: 0, working: 2, total: 52 },
            items: remoteItems,
          }),
        },
      })

      await vi.advanceTimersByTimeAsync(2_050)
      vi.useRealTimers()

      const merged = mobileComputerSummaryResultSchema.parse((await summaryPromise).result)
      expect(merged.counts).toEqual({ attention: 50, error: 0, unread: 1, working: 2, total: 53 })
      expect(merged.items).toHaveLength(mobileSummaryMaxItems)
      expect(merged.truncated).toBe(true)
      expect(merged.items[0]).toMatchObject({
        threadId: "th_r_49",
        hostId: "remote-ok",
        hostName: "远程 Mac B",
        badgeColor: "green",
      })
      expect(
        Buffer.byteLength(JSON.stringify({ jsonrpc: "2.0", id: "check", result: merged }), "utf8"),
      ).toBeLessThanOrEqual(48 * 1024)

      // 当远程主机返回仅 1 条待审批时，本机未读项同样带有 hostId/hostName/badgeColor 且排在待审批之后
      pair.sendFromMain(
        buildCatalogSync(
          [makeRemoteHost("remote-ok", { name: "远程 Mac B", badgeColor: "green" })],
          {
            localBadgeColor: "blue",
          },
        ),
      )
      const secondPromise = phoneWithProxy.call(mobileSummaryMethods.summary)
      await expect
        .poll(
          () =>
            pair.mainReceived.filter(
              (m) =>
                (m as { type?: string; proxyId?: string }).type === "proxy.frame" &&
                (m as { proxyId?: string }).proxyId === okOpen.proxyId,
            ).length,
        )
        .toBe(2)
      const secondFrame = pair.mainReceived
        .filter(
          (m) =>
            (m as { type?: string; proxyId?: string }).type === "proxy.frame" &&
            (m as { proxyId?: string }).proxyId === okOpen.proxyId,
        )
        .at(-1) as { message: { id: string } }
      pair.sendFromMain({
        type: "proxy.frame",
        proxyId: okOpen.proxyId,
        message: {
          jsonrpc: "2.0",
          id: secondFrame.message.id,
          result: makeSummaryResult({
            counts: { attention: 1, total: 1 },
            items: [remoteItems[0]!],
          }),
        },
      })
      const combined = mobileComputerSummaryResultSchema.parse((await secondPromise).result)
      expect(combined.truncated).toBe(false)
      expect(combined.items.map((item) => [item.hostId, item.badgeColor, item.threadId])).toEqual([
        ["remote-ok", "green", "th_r_00"],
        [HOST_LOCAL_ID, "blue", localUnread.id],
      ])

      phoneWithProxy.rpc.stop()
      legacyPhone.rpc.stop()
    } finally {
      vi.useRealTimers()
      bridge.dispose()
      await fixture.dispose()
    }
  })
})
