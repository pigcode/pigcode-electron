/** 验证远程主机 B 的 DesktopMobileProxyHost、desktop.welcome.features 与 desktop.reminder 端到端行为。 */
import { createHash, randomUUID } from "node:crypto"
import { existsSync } from "node:fs"
import {
  DESKTOP_MOBILE_PROXY_FEATURE,
  DESKTOP_MOBILE_PROXY_MAX_SESSIONS,
  MOBILE_HOSTS_PROXY_FEATURE,
  desktopMobileProxyMessageSchema,
  desktopRevokeResultSchema,
  mobileAttachmentMethods,
  mobileFeatures,
} from "@pigcode/contracts"
import { describe, expect, it } from "vitest"
import { FAKE_FAIL_TEXT } from "../agents/fake"
import { MOBILE_MAX_MESSAGE_BYTES } from "./mobile-frames"
import {
  MOBILE_DEVICE_ID,
  createPairedDesktopPeerFixture,
  createProxyHostFixture,
  makeTestPng,
} from "./desktop-mobile-proxy.test-helpers"

describe("DesktopMobileProxyHost", () => {
  it("strips forbidden features, serves mobile sidebar RPC + live sidebar.changed, and ignores non-proxy frames", async () => {
    const fx = await createProxyHostFixture()
    try {
      expect(fx.host.handleMessage(null)).toBe(false)
      expect(fx.host.handleMessage("plain")).toBe(false)
      expect(
        fx.host.handleMessage({ jsonrpc: "2.0", id: "rpc-1", method: "project.list", params: {} }),
      ).toBe(false)
      expect(fx.host.handleMessage({ type: "desktop.mobileProxy.open", proxyId: "" })).toBe(true)
      expect(fx.host.handleMessage({ type: "desktop.mobileProxy.unknown", proxyId: "p1" })).toBe(
        true,
      )
      expect(fx.sent).toEqual([])
      expect(fx.host.activeCount).toBe(0)

      expect(
        fx.host.handleMessage({
          type: "desktop.mobileProxy.open",
          proxyId: "proxy-1",
          deviceId: MOBILE_DEVICE_ID,
          deviceName: "iPhone 16",
          features: [...mobileFeatures],
        }),
      ).toBe(true)

      expect(fx.host.activeCount).toBe(1)
      const opened = desktopMobileProxyMessageSchema.parse(fx.sent[0])
      expect(opened).toMatchObject({ type: "desktop.mobileProxy.opened", proxyId: "proxy-1" })
      if (opened.type !== "desktop.mobileProxy.opened") throw new Error("expected opened")
      expect(opened.features).not.toContain(MOBILE_HOSTS_PROXY_FEATURE)
      expect(opened.features).not.toContain("reminders.status")
      expect(opened.features).not.toContain("reminders.apns")
      expect(opened.features).not.toContain("relay.saveReceipt")
      expect(opened.features).toContain("sidebar.read")
      expect(opened.features).toContain("sidebar.write")
      expect(opened.features).toContain("connection.status")
      expect(opened.features).toContain("timeline.read")

      const statusRes = await fx.callProxyRpc("proxy-1", "mobile.status")
      expect(statusRes.result).toMatchObject({
        computerName: "远程主机 B",
        deviceId: MOBILE_DEVICE_ID,
      })

      const projectList = await fx.callProxyRpc("proxy-1", "project.list")
      expect(projectList.result).toEqual([{ id: fx.project.id, name: "远程项目 B" }])

      const threadList = await fx.callProxyRpc("proxy-1", "thread.list")
      expect(threadList.result).toMatchObject([{ id: fx.thread.id, title: "远程线程 B" }])

      const subRes = await fx.callProxyRpc("proxy-1", "sidebar.subscribe")
      expect(subRes.result).toEqual({})

      fx.sent.length = 0
      const created = fx.ctx.threads.create(fx.project.id, "新增线程", "fake")
      fx.feed.changed(created.id)
      await fx.flushMicrotasks()
      expect(fx.sent).toContainEqual({
        type: "desktop.mobileProxy.frame",
        proxyId: "proxy-1",
        message: { jsonrpc: "2.0", method: "sidebar.changed", params: {} },
      })

      // 剥离的 reminders / hosts 特性不得生效
      const hostsRes = await fx.callProxyRpc("proxy-1", "hosts.list")
      expect(hostsRes.error?.code).toBe("METHOD_NOT_AVAILABLE")
      const remCfgRes = await fx.callProxyRpc("proxy-1", "reminders.configure", {
        enabled: true,
        permission: "granted",
      })
      expect(remCfgRes.error?.code).toBe("METHOD_NOT_AVAILABLE")

      // 同 proxyId 重复 open 会静默替换旧会话（不发 closed，释放旧订阅，刷新主机名）
      fx.sent.length = 0
      fx.setHostName("远程主机 B-新名称")
      fx.host.handleMessage({
        type: "desktop.mobileProxy.open",
        proxyId: "proxy-1",
        deviceId: MOBILE_DEVICE_ID,
        deviceName: "iPhone 16",
        features: ["sidebar.read", "connection.status"],
      })
      expect(fx.host.activeCount).toBe(1)
      expect(fx.sent).toEqual([
        {
          type: "desktop.mobileProxy.opened",
          proxyId: "proxy-1",
          features: ["connection.status", "sidebar.read"],
        },
      ])
      fx.sent.length = 0
      fx.feed.changed(created.id)
      await fx.flushMicrotasks()
      expect(fx.sent).toEqual([])

      const updatedStatus = await fx.callProxyRpc("proxy-1", "mobile.status")
      expect(updatedStatus.result).toMatchObject({
        computerName: "远程主机 B-新名称",
        deviceId: MOBILE_DEVICE_ID,
      })

      // 主动 close 不发送 closed 通知
      fx.sent.length = 0
      fx.host.handleMessage({ type: "desktop.mobileProxy.close", proxyId: "proxy-1" })
      expect(fx.host.activeCount).toBe(0)
      expect(fx.sent).toEqual([])
    } finally {
      await fx.dispose()
    }
  })

  it("enforces mobile allowlist security boundary and rejects unauthorized desktop peers", async () => {
    const fx = await createProxyHostFixture()
    try {
      fx.host.handleMessage({
        type: "desktop.mobileProxy.open",
        proxyId: "sec-1",
        deviceId: MOBILE_DEVICE_ID,
        deviceName: "iPhone",
        features: [...mobileFeatures],
      })

      for (const method of ["host.browseDirs", "mobile.pairing.start", "desktop.pairing.start"]) {
        const res = await fx.callProxyRpc("sec-1", method)
        expect(res.error?.code).toBe("METHOD_NOT_AVAILABLE")
      }

      // 吊销桌面端公钥后，再次 open 必须返回 unauthorized
      const desktopDevice = fx.devices.find(fx.desktopPublicKey)!
      fx.devices.remove(desktopDevice)
      fx.sent.length = 0
      fx.host.handleMessage({
        type: "desktop.mobileProxy.open",
        proxyId: "sec-2",
        deviceId: MOBILE_DEVICE_ID,
        deviceName: "iPhone",
        features: ["sidebar.read"],
      })
      expect(fx.sent).toEqual([
        {
          type: "desktop.mobileProxy.closed",
          proxyId: "sec-2",
          reason: "unauthorized",
        },
      ])
      expect(fx.host.activeCount).toBe(1)

      // 已打开的代理会话收到只读帧（如 project.list）也必须立即拒绝并关闭，不得投递 RPC
      fx.sent.length = 0
      fx.host.handleMessage({
        type: "desktop.mobileProxy.frame",
        proxyId: "sec-1",
        message: { jsonrpc: "2.0", id: "read-after-revoke", method: "project.list", params: {} },
      })
      await fx.flushMicrotasks()
      expect(fx.host.activeCount).toBe(0)
      expect(fx.sent).toEqual([
        {
          type: "desktop.mobileProxy.closed",
          proxyId: "sec-1",
          reason: "unauthorized",
        },
      ])
    } finally {
      await fx.dispose()
    }
  })

  it("closes a proxy session cleanly when an inbound frame exceeds MOBILE_MAX_MESSAGE_BYTES", async () => {
    const fx = await createProxyHostFixture()
    try {
      fx.host.handleMessage({
        type: "desktop.mobileProxy.open",
        proxyId: "big-1",
        deviceId: MOBILE_DEVICE_ID,
        deviceName: "iPhone",
        features: ["sidebar.read"],
      })
      await fx.callProxyRpc("big-1", "sidebar.subscribe")
      fx.sent.length = 0

      fx.host.handleMessage({
        type: "desktop.mobileProxy.frame",
        proxyId: "big-1",
        message: {
          jsonrpc: "2.0",
          id: "oversize-1",
          method: "project.list",
          params: { payload: "x".repeat(MOBILE_MAX_MESSAGE_BYTES) },
        },
      })

      expect(fx.host.activeCount).toBe(0)
      expect(fx.sent).toEqual([
        {
          type: "desktop.mobileProxy.closed",
          proxyId: "big-1",
          reason: "closed",
        },
      ])

      fx.sent.length = 0
      fx.feed.changed(fx.thread.id)
      await fx.flushMicrotasks()
      expect(fx.sent).toEqual([])
    } finally {
      await fx.dispose()
    }
  })

  it("enforces DESKTOP_MOBILE_PROXY_MAX_SESSIONS cap and tears down all sessions atomically on closeAll", async () => {
    const fx = await createProxyHostFixture()
    try {
      for (let i = 0; i < DESKTOP_MOBILE_PROXY_MAX_SESSIONS; i += 1) {
        fx.host.handleMessage({
          type: "desktop.mobileProxy.open",
          proxyId: `cap-${i}`,
          deviceId: MOBILE_DEVICE_ID,
          deviceName: "iPhone",
          features: ["sidebar.read"],
        })
        await fx.callProxyRpc(`cap-${i}`, "sidebar.subscribe")
      }
      expect(fx.host.activeCount).toBe(DESKTOP_MOBILE_PROXY_MAX_SESSIONS)

      // 第 17 个会话被 limit-exceeded 拒绝
      fx.sent.length = 0
      fx.host.handleMessage({
        type: "desktop.mobileProxy.open",
        proxyId: "cap-overflow",
        deviceId: MOBILE_DEVICE_ID,
        deviceName: "iPhone",
        features: ["sidebar.read"],
      })
      expect(fx.host.activeCount).toBe(DESKTOP_MOBILE_PROXY_MAX_SESSIONS)
      expect(fx.sent).toEqual([
        {
          type: "desktop.mobileProxy.closed",
          proxyId: "cap-overflow",
          reason: "limit-exceeded",
        },
      ])

      // 满配额时重开已有 proxyId 应静默替换而不触发 limit-exceeded
      fx.sent.length = 0
      fx.host.handleMessage({
        type: "desktop.mobileProxy.open",
        proxyId: "cap-0",
        deviceId: MOBILE_DEVICE_ID,
        deviceName: "iPhone",
        features: ["sidebar.read"],
      })
      expect(fx.host.activeCount).toBe(DESKTOP_MOBILE_PROXY_MAX_SESSIONS)
      expect(fx.sent).toEqual([
        {
          type: "desktop.mobileProxy.opened",
          proxyId: "cap-0",
          features: ["sidebar.read"],
        },
      ])

      // closeAll 原子释放所有会话及 sidebar 订阅
      fx.sent.length = 0
      fx.host.closeAll()
      expect(fx.host.activeCount).toBe(0)

      fx.feed.changed(fx.thread.id)
      await fx.flushMicrotasks()
      expect(fx.sent).toEqual([])

      // closeAll 后收到的控制帧静默消费且不再建新会话
      expect(
        fx.host.handleMessage({
          type: "desktop.mobileProxy.open",
          proxyId: "after-close",
          deviceId: MOBILE_DEVICE_ID,
          deviceName: "iPhone",
          features: ["sidebar.read"],
        }),
      ).toBe(true)
      expect(fx.host.activeCount).toBe(0)
      expect(fx.sent).toEqual([])
    } finally {
      await fx.dispose()
    }
  })
})

describe("desktop peer integration: features, proxy multiplexing, desktop.reminder, and revocation", () => {
  it("advertises mobile.proxy, multiplexes RpcServer + mobile proxy, emits desktop.reminder, and unsubscribes cleanly on revoke", async () => {
    const fx = await createPairedDesktopPeerFixture()
    try {
      expect(fx.welcome.features).toEqual([DESKTOP_MOBILE_PROXY_FEATURE])
      expect(fx.getGlobalSessionSubs()).toBe(fx.baselineGlobalSubs + 1)
      expect(fx.getProjectSubs()).toBe(fx.baselineProjectSubs + 1)

      // 桌面原生 JSON-RPC 与代理控制帧共存
      const addId = randomUUID()
      fx.sendNoise({
        jsonrpc: "2.0",
        id: addId,
        method: "project.add",
        params: { rootPath: fx.workspace, name: "coexist-repo" },
      })
      const addedProject = await fx.nextMatching((m) => m.id === addId)
      const projectId = (addedProject.result as { id: string }).id
      const thread = fx.host.ctx.threads.create(projectId, "共存会话", "fake")

      fx.sendNoise({
        type: "desktop.mobileProxy.open",
        proxyId: "e2e-proxy-1",
        deviceId: MOBILE_DEVICE_ID,
        deviceName: "iPhone Pro",
        features: [
          "sidebar.read",
          "connection.status",
          MOBILE_HOSTS_PROXY_FEATURE,
          "reminders.apns",
        ],
      })
      const opened = desktopMobileProxyMessageSchema.parse(
        await fx.nextMatching((m) => m.type === "desktop.mobileProxy.opened"),
      )
      expect(opened).toEqual({
        type: "desktop.mobileProxy.opened",
        proxyId: "e2e-proxy-1",
        features: ["connection.status", "sidebar.read"],
      })

      // 代理子会话执行 project.list / sidebar.subscribe 与拒绝桌面专用方法
      const mobileListReply = await fx.callProxy("e2e-proxy-1", "project.list")
      expect(mobileListReply.result).toEqual([{ id: projectId, name: "coexist-repo" }])

      await fx.callProxy("e2e-proxy-1", "sidebar.subscribe")
      expect(fx.getProjectSubs()).toBe(fx.baselineProjectSubs + 2)

      const forbiddenReply = await fx.callProxy("e2e-proxy-1", "host.browseDirs")
      expect(forbiddenReply.error?.code).toBe("METHOD_NOT_AVAILABLE")

      // 桌面原生 JSON-RPC 仍完全正常
      const desktopListId = randomUUID()
      fx.sendNoise({ jsonrpc: "2.0", id: desktopListId, method: "project.list", params: {} })
      const desktopListReply = await fx.nextMatching((m) => m.id === desktopListId)
      expect(desktopListReply.result).toMatchObject([{ id: projectId, name: "coexist-repo" }])

      // 实时 HostReminder 推送 desktop.reminder
      const run = await fx.host.ctx.agents.startRun(thread.id, FAKE_FAIL_TEXT)
      await run.done
      const reminderMsg = desktopMobileProxyMessageSchema.parse(
        await fx.nextMatching((m) => m.type === "desktop.reminder"),
      )
      expect(reminderMsg).toEqual({
        type: "desktop.reminder",
        reminder: {
          version: 1,
          eventId: `result:${run.runId}`,
          threadId: thread.id,
          kind: "failed",
        },
      })

      // 吊销桌面端：立刻下发 device.revoked、断连、释放提醒订阅与全部代理子会话订阅
      const revokeRes = desktopRevokeResultSchema.parse(
        await fx.callHost("desktop.devices.revoke", { deviceId: fx.desktopDeviceId }),
      )
      expect(revokeRes.status).toBe("revoked")
      expect(await fx.nextMatching((m) => m.type === "device.revoked")).toEqual({
        type: "device.revoked",
      })
      expect(fx.getGlobalSessionSubs()).toBe(fx.baselineGlobalSubs)
      expect(fx.getProjectSubs()).toBe(fx.baselineProjectSubs)

      // 吊销后触发的新 run 不会向已断开的桌面连接泄漏提醒
      const afterRevoke = await fx.host.ctx.agents.startRun(thread.id, FAKE_FAIL_TEXT)
      await afterRevoke.done
      expect(fx.getGlobalSessionSubs()).toBe(fx.baselineGlobalSubs)
    } finally {
      await fx.dispose()
    }
  })

  it("deletes proxied staging attachments from SQLite and disk immediately on desktop.devices.revoke", async () => {
    const fx = await createPairedDesktopPeerFixture()
    try {
      fx.sendNoise({
        type: "desktop.mobileProxy.open",
        proxyId: "att-proxy-1",
        deviceId: MOBILE_DEVICE_ID,
        deviceName: "iPhone Pro",
        features: ["composer.attachments"],
      })
      await fx.nextMatching((m) => m.type === "desktop.mobileProxy.opened")

      const png = makeTestPng()
      const uploadId = randomUUID()
      const sha256 = createHash("sha256").update(png).digest("hex")
      expect(
        await fx.callProxy("att-proxy-1", mobileAttachmentMethods.uploadStart, {
          uploadId,
          mimeType: "image/png",
          fileName: "proxied.png",
          totalBytes: png.length,
          sha256,
        }),
      ).toMatchObject({ result: { uploadId } })
      expect(
        await fx.callProxy("att-proxy-1", mobileAttachmentMethods.uploadChunk, {
          uploadId,
          offset: 0,
          dataBase64: png.toString("base64"),
        }),
      ).toMatchObject({ result: { uploadId, receivedBytes: png.length } })
      const finishRes = await fx.callProxy("att-proxy-1", mobileAttachmentMethods.uploadFinish, {
        uploadId,
      })
      const attachmentId = (finishRes.result as { attachment: { id: string } }).attachment.id
      const filePath = fx.host.ctx.attachments.getPath(attachmentId)
      expect(filePath).toBeTruthy()
      expect(existsSync(filePath!)).toBe(true)

      // 另一无关设备的 staging 附件不应被误删
      const unrelated = fx.host.ctx.attachments.saveStaging({
        buffer: makeTestPng(140),
        fileName: "other.png",
        ownerDeviceKey: `proxy:${"f".repeat(64)}:${MOBILE_DEVICE_ID}`,
      })
      const unrelatedPath = fx.host.ctx.attachments.getPath(unrelated.id)!
      expect(existsSync(unrelatedPath)).toBe(true)

      const rowBefore = fx.host.ctx.storage.db
        .prepare(`SELECT id, owner_device_key FROM attachments WHERE id = ?`)
        .get(attachmentId) as { id: string; owner_device_key: string } | undefined
      expect(rowBefore?.owner_device_key).toMatch(/^proxy:[0-9a-f]{64}:/)

      const revokeRes = desktopRevokeResultSchema.parse(
        await fx.callHost("desktop.devices.revoke", { deviceId: fx.desktopDeviceId }),
      )
      expect(revokeRes.status).toBe("revoked")
      expect(await fx.nextMatching((m) => m.type === "device.revoked")).toEqual({
        type: "device.revoked",
      })

      const rowAfter = fx.host.ctx.storage.db
        .prepare(`SELECT id FROM attachments WHERE id = ?`)
        .get(attachmentId)
      expect(rowAfter).toBeUndefined()
      expect(existsSync(filePath!)).toBe(false)
      expect(existsSync(unrelatedPath)).toBe(true)
    } finally {
      await fx.dispose()
    }
  })
})
