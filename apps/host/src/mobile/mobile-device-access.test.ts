import { randomUUID } from "node:crypto"
import {
  mobileDraftMethods,
  mobileReminderMethods,
  mobileRequestMethods,
  mobileSidebarMethods,
  mobileSummaryMethods,
  queueMethods,
} from "@pigcode/contracts"
import { describe, expect, it } from "vitest"
import { FAKE_APPROVAL_TEXT } from "../agents/fake"
import { apply as agents } from "../agents/registry"
import { MemoryTransport } from "../rpc/memory-transport"
import { ThreadFeed } from "../rpc/thread-feed"
import { apply as projects } from "../services/projects"
import { apply as sessions } from "../services/sessions"
import { apply as storage } from "../services/storage"
import { apply as threads } from "../services/threads"
import { PendingRequestStore } from "../storage/pending-request-store"
import {
  createDirectMobileDeviceAccess,
  createProxiedMobileDeviceAccess,
} from "./mobile-device-access"
import {
  createProxiedRpcFixture,
  savePeer,
  withPairedDevices,
} from "./mobile-device-access.test-helpers"
import { noiseKeyPair } from "./noise"
import { pairedDeviceId, queueSourceAuthorized } from "./paired-devices"
import { mobileErrorMessages, MobileRequestError, type MobileErrorCode } from "./request-error"
import { MobileSidebarRpc } from "./sidebar-rpc"

describe("MobileDeviceAccess", () => {
  it("delegates proxied authorization and queueSource to the owning desktop peer", () =>
    withPairedDevices((ctx, devices) => {
      const desktopKey = noiseKeyPair().publicKey.toString("base64url")
      savePeer(devices, "desktop", desktopKey)

      const mobileDeviceId = "a".repeat(64)
      let proxyClosed = false
      const access = createProxiedMobileDeviceAccess(devices, {
        desktopPublicKey: desktopKey,
        mobileDeviceId,
        isClosed: () => proxyClosed,
      })

      expect(access.isAuthorized()).toBe(true)
      expect(access.actorId).toBe(`device:${mobileDeviceId}`)
      expect(access.receiptOwnerKey).toBe(`proxy:${pairedDeviceId(desktopKey)}:${mobileDeviceId}`)

      const source = access.queueSource()
      expect(source?.deviceKey).toBe(desktopKey)
      expect(queueSourceAuthorized(ctx.settings, source!)).toBe(true)

      const permit = access.runAuthorization()
      expect(permit()).toBe(true)

      // 关闭代理子会话后即刻失权，且已关闭状态下新获取的 permit 直接固定返回 false
      proxyClosed = true
      expect(access.isAuthorized()).toBe(false)
      expect(permit()).toBe(false)
      expect(access.queueSource()).toBeUndefined()
      const closedPermit = access.runAuthorization()
      expect(closedPermit()).toBe(false)

      // 重新打开后若宿主撤销桌面端，queueSource 与 permit 同步失效
      proxyClosed = false
      expect(closedPermit()).toBe(false)
      devices.remove(devices.find(desktopKey)!)
      expect(access.isAuthorized()).toBe(false)
      expect(permit()).toBe(false)
      expect(access.queueSource()).toBeUndefined()
      expect(queueSourceAuthorized(ctx.settings, source!)).toBe(false)
    }))

  it("preserves exact direct device behavior", () =>
    withPairedDevices((ctx, devices) => {
      const phoneKey = noiseKeyPair().publicKey.toString("base64url")
      savePeer(devices, "mobile", phoneKey)

      const access = createDirectMobileDeviceAccess(devices, phoneKey)
      expect(access.receiptOwnerKey).toBe(phoneKey)
      expect(access.actorId).toBe(`device:${pairedDeviceId(phoneKey)}`)
      expect(access.isAuthorized()).toBe(true)
      const permit = access.runAuthorization()
      expect(permit()).toBe(true)
      const source = access.queueSource()
      expect(source?.deviceKey).toBe(phoneKey)
      expect(queueSourceAuthorized(ctx.settings, source!)).toBe(true)

      devices.remove(devices.find(phoneKey)!)
      expect(access.isAuthorized()).toBe(false)
      expect(permit()).toBe(false)
      expect(access.queueSource()).toBeUndefined()
      expect(queueSourceAuthorized(ctx.settings, source!)).toBe(false)
    }))

  it("exposes proxy error codes and honors explicit retryable flags in MobileSidebarRpc", async () => {
    const expected: Record<
      Extract<
        MobileErrorCode,
        "HOST_NOT_FOUND" | "HOST_OFFLINE" | "HOST_UPDATE_REQUIRED" | "HOST_BUSY"
      >,
      string
    > = {
      HOST_NOT_FOUND: "这台电脑未配置目标远程主机。",
      HOST_OFFLINE: "目标远程主机当前离线，请确认主机在线后重试。",
      HOST_UPDATE_REQUIRED: "目标远程主机版本过旧，请先更新该主机上的 Pigcode。",
      HOST_BUSY: "目标远程主机的手机连接已满，请稍后重试。",
    }
    for (const [code, message] of Object.entries(expected)) {
      expect(mobileErrorMessages[code as MobileErrorCode]).toBe(message)
      const err = new MobileRequestError(code as MobileErrorCode, "   ", true)
      expect(err.message).toBe(message)
      expect(err.retryable).toBe(true)
    }

    await withPairedDevices(async (ctx, devices) => {
      await ctx.plugin(storage, { path: ":memory:" })
      await ctx.plugin(projects)
      await ctx.plugin(threads)
      await ctx.plugin(sessions)
      await ctx.plugin(agents)
      const phoneKey = noiseKeyPair().publicKey.toString("base64url")
      savePeer(devices, "mobile", phoneKey)

      let nextError: Error = new MobileRequestError("HOST_OFFLINE", undefined, true)
      const wire = new MemoryTransport()
      const rpc = new MobileSidebarRpc(ctx, new ThreadFeed(ctx), wire.host, devices, {
        computerKey: Buffer.alloc(32, 1),
        computerName: "主控电脑",
        deviceKey: phoneKey,
        features: ["reminders.apns"],
        relayRevision: () => undefined,
        configureReminders: async () => {
          throw nextError
        },
      })
      rpc.start()
      try {
        const invoke = async (id: string, err: Error) => {
          nextError = err
          wire.client.send({
            jsonrpc: "2.0",
            id,
            method: mobileReminderMethods.configure,
            params: { enabled: true, permission: "granted" },
          })
          return wire.client.next()
        }
        expect(
          await invoke("1", new MobileRequestError("HOST_OFFLINE", undefined, true)),
        ).toMatchObject({
          id: "1",
          error: { code: "HOST_OFFLINE", message: expected.HOST_OFFLINE, retryable: true },
        })
        expect(
          await invoke("2", new MobileRequestError("COMMAND_FAILED", "自定义失败", false)),
        ).toMatchObject({
          id: "2",
          error: { code: "COMMAND_FAILED", message: "自定义失败", retryable: false },
        })
        expect(await invoke("3", new MobileRequestError("HOST_NOT_FOUND"))).toMatchObject({
          id: "3",
          error: { code: "HOST_NOT_FOUND", message: expected.HOST_NOT_FOUND, retryable: false },
        })
        expect(await invoke("4", new MobileRequestError("COMMAND_FAILED"))).toMatchObject({
          id: "4",
          error: { code: "COMMAND_FAILED", retryable: true },
        })
      } finally {
        rpc.stop()
      }
    })
  })

  it("authorizes proxied status, drafts, approvals, and revokes immediately", async () => {
    const f = await createProxiedRpcFixture()
    try {
      expect(f.devices.find(f.access.receiptOwnerKey)).toBeUndefined()
      expect(await f.call("project.list")).toMatchObject({
        result: [{ id: f.project.id, name: "远程项目" }],
      })
      expect(await f.call(mobileSidebarMethods.status)).toMatchObject({
        result: { computerName: "远程主机 B", deviceId: f.mobileDeviceId },
      })
      expect(await f.call(mobileSummaryMethods.summary)).toMatchObject({
        result: { computerName: "远程主机 B" },
      })
      expect(
        await f.call("thread.setPinned", { threadId: f.thread.id, pinned: true }),
      ).toMatchObject({ result: {} })

      // 端到端验证重构后的 MobileDraftCommands（选项查询 + 带附件建草稿 + 回执）
      const optionsReply = (await f.call(mobileDraftMethods.options)) as {
        result: { instances: Array<{ instanceId: string; defaultPermissionMode: string }> }
      }
      const instance = optionsReply.result.instances[0]!
      const draftAttachmentId = await f.uploadPng("draft.png")
      const draftCommandId = randomUUID()
      const draftReply = await f.call(mobileDraftMethods.create, {
        commandId: draftCommandId,
        projectId: f.project.id,
        instanceId: instance.instanceId,
        permissionMode: instance.defaultPermissionMode,
        text: "代理手机新建会话",
        attachmentIds: [draftAttachmentId],
      })
      expect(draftReply).toMatchObject({
        result: {
          method: mobileDraftMethods.create,
          commandId: draftCommandId,
          projectId: f.project.id,
          threadId: expect.any(String),
          runId: expect.any(String),
        },
      })
      expect(await f.call("command.receipt", { commandId: draftCommandId })).toMatchObject({
        result: { receipt: draftReply.result },
      })
      await expect
        .poll(() =>
          f.receivedInputs.some(
            (item) => item.text === "代理手机新建会话" && item.attachmentsCount === 1,
          ),
        )
        .toBe(true)

      // 代理手机审批时使用 mobileDeviceId 作为 actorId
      const approvalThread = f.ctx.threads.create(f.project.id, "审批测试", "fake")
      const approvalRun = await f.ctx.agents.startRun(approvalThread.id, FAKE_APPROVAL_TEXT)
      await expect.poll(() => f.ctx.agents.listPendingRequests(approvalThread.id).length).toBe(1)
      const pending = f.ctx.agents.listPendingRequests(approvalThread.id)[0]!
      expect(
        await f.call(mobileRequestMethods.approve, {
          commandId: randomUUID(),
          threadId: approvalThread.id,
          runId: approvalRun.runId,
          requestId: pending.id,
          decision: "allow-once",
        }),
      ).toMatchObject({ result: { outcome: { state: "applied", decision: "allow-once" } } })
      expect(new PendingRequestStore(f.ctx.storage.db).get(pending.id)?.resolution?.source).toBe(
        `device:${f.mobileDeviceId}`,
      )
      await approvalRun.done

      // 代理子会话关闭或宿主机撤销桌面端后，立即返回 DEVICE_REVOKED
      const revoked = { error: { code: "DEVICE_REVOKED", retryable: false } }
      f.setClosed(true)
      expect(
        await f.call("thread.setPinned", { threadId: f.thread.id, pinned: false }),
      ).toMatchObject(revoked)
      expect(await f.call(mobileSummaryMethods.summary)).toMatchObject(revoked)
      expect(await f.call(mobileDraftMethods.options)).toMatchObject(revoked)

      f.setClosed(false)
      f.devices.remove(f.devices.find(f.desktopKey)!)
      expect(
        await f.call("thread.setPinned", { threadId: f.thread.id, pinned: false }),
      ).toMatchObject(revoked)
      expect(
        await f.call("run.start", {
          commandId: randomUUID(),
          threadId: f.thread.id,
          text: "撤销后不应发送",
        }),
      ).toMatchObject(revoked)
    } finally {
      await f.dispose()
    }
  })

  it("routes proxied queue commands via desktop queueSource and cancels queued runs on revocation", async () => {
    const f = await createProxiedRpcFixture("c".repeat(64))
    try {
      // 1) 代理手机带附件排队并通过 queue.stopAndSend 走 access.queueSource() 调度执行
      const attachmentId = await f.uploadPng("queued.png")
      const releaseFirst = f.blockText("阻塞第一轮")
      const firstRun = await f.ctx.agents.startRun(f.thread.id, "阻塞第一轮")
      const queuedCmdId = randomUUID()
      const queuedReply = (await f.call("run.start", {
        commandId: queuedCmdId,
        threadId: f.thread.id,
        text: "代理手机带图排队消息",
        attachmentIds: [attachmentId],
      })) as { result: { queuedMessageId: string } }
      expect(queuedReply).toMatchObject({
        result: { commandId: queuedCmdId, queuedMessageId: expect.any(String) },
      })
      expect(
        await f.call(queueMethods.stopAndSend, {
          commandId: randomUUID(),
          threadId: f.thread.id,
          runId: firstRun.runId,
          messageId: queuedReply.result.queuedMessageId,
        }),
      ).toMatchObject({
        result: {
          method: queueMethods.stopAndSend,
          effect: "scheduled",
          messageId: queuedReply.result.queuedMessageId,
          stoppedRunId: firstRun.runId,
        },
      })
      releaseFirst()
      await firstRun.done
      await expect
        .poll(() =>
          f.receivedInputs.some(
            (item) => item.text === "代理手机带图排队消息" && item.attachmentsCount === 1,
          ),
        )
        .toBe(true)

      // 2) 撤销桌面端 + messageQueue.revoke(desktopKey) 立即清理代理排队消息且不执行
      const releaseSecond = f.blockText("阻塞第二轮")
      const secondRun = await f.ctx.agents.startRun(f.thread.id, "阻塞第二轮")
      expect(
        await f.call("run.start", {
          commandId: randomUUID(),
          threadId: f.thread.id,
          text: "撤销后应被清理的排队消息",
        }),
      ).toMatchObject({ result: { queuedMessageId: expect.any(String) } })
      f.devices.remove(f.devices.find(f.desktopKey)!)
      f.ctx.messageQueue.revoke(f.desktopKey)
      expect(f.ctx.messageQueue.snapshot(f.thread.id).messages).toEqual([])
      releaseSecond()
      await secondRun.done
      await new Promise((resolve) => setTimeout(resolve, 30))
      expect(f.receivedInputs.some((item) => item.text === "撤销后应被清理的排队消息")).toBe(false)

      // 3) 仅移除桌面配对（未显式 revoke）时，drain 凭 queueDeviceKey 拒绝执行并清理
      f.pairDesktop()
      const releaseThird = f.blockText("阻塞第三轮")
      const thirdRun = await f.ctx.agents.startRun(f.thread.id, "阻塞第三轮")
      expect(
        await f.call("run.start", {
          commandId: randomUUID(),
          threadId: f.thread.id,
          text: "drain 阶段应拒绝的排队消息",
        }),
      ).toMatchObject({ result: { queuedMessageId: expect.any(String) } })
      f.devices.remove(f.devices.find(f.desktopKey)!)
      releaseThird()
      await thirdRun.done
      await expect.poll(() => f.ctx.messageQueue.snapshot(f.thread.id).messages.length).toBe(0)
      expect(f.receivedInputs.some((item) => item.text === "drain 阶段应拒绝的排队消息")).toBe(
        false,
      )
    } finally {
      await f.dispose()
    }
  })
})
