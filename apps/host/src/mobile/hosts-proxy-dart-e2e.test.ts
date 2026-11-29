/** Node ↔ Dart 真链路跨主机代理 E2E 验证：覆盖目录与实时推送、双主机侧栏/工作台/时间线隔离、多主机摘要、老主机降级与撤销级联。 */
import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { MessageChannel } from "node:worker_threads"
import {
  DESKTOP_MOBILE_PROXY_FEATURE,
  HOST_LOCAL_ID,
  MOBILE_HOSTS_PROXY_FEATURE,
  rpcSuccessSchema,
  type MobileHostSnapshotResult,
  type RunStatus,
} from "@pigcode/contracts"
import type { Context } from "cordis"
import { describe, expect, it } from "vitest"
import { startMobileHost } from "../rpc/mobile-test-fixture"
import { apply as workspacePlugin } from "../services/workspace"
import { PendingRequestStore } from "../storage/pending-request-store"
import { hasDartClientEnv } from "./dart-env"
import {
  attachMainBridge,
  openDesktopNoiseLink,
  startDartProxyDriver,
} from "./hosts-proxy-dart-e2e.test-helpers"
import type { BridgePortLike } from "./local-host-proxy-protocol"
import { noiseKeyPair } from "./noise"
import { pairedDeviceId } from "./paired-devices"

const HOST_B_ID = "host-remote-b"
const HOST_C_ID = "host-legacy-c"
const REMOTE_README_TEXT = "# Remote Host B\n你好，跨主机工作台！\n"
const FINISHED_STATUSES = new Set<RunStatus>(["completed", "failed", "interrupted"])

function seedRun(
  ctx: Context,
  threadId: string,
  opts: { runId: string; status: RunStatus; updatedAt: string; read?: boolean },
): void {
  const completedAt = FINISHED_STATUSES.has(opts.status) ? opts.updatedAt : null
  ctx.storage.db
    .prepare(
      `INSERT INTO runs (id, thread_id, agent_session_id, status, started_at, completed_at)
       VALUES (?, ?, ?, ?, ?, ?)`,
    )
    .run(opts.runId, threadId, `sess_${opts.runId}`, opts.status, opts.updatedAt, completedAt)
  ctx.storage.db
    .prepare(`UPDATE threads SET updated_at = ?, last_run_id = ?, read_run_id = ? WHERE id = ?`)
    .run(opts.updatedAt, opts.runId, opts.read ? opts.runId : null, threadId)
}

describe.skipIf(!hasDartClientEnv())(
  "Node <-> Dart multi-host mobile proxy end-to-end",
  { timeout: 45_000 },
  () => {
    it("runs all 5 cross-host proxy scenarios across real Dart client, Host A, MessageChannel bridge, Host B, and legacy Host C", async () => {
      const cleanups: Array<() => Promise<void> | void> = []

      try {
        const root = await mkdtemp(join(tmpdir(), "pigcode-hosts-proxy-dart-e2e-"))
        cleanups.push(() => rm(root, { recursive: true, force: true }))

        const repoA = join(root, "repo-a")
        const repoB = join(root, "repo-b")
        await mkdir(repoA, { recursive: true })
        await mkdir(join(repoB, "src"), { recursive: true })
        await writeFile(join(repoA, "local.txt"), "only-on-host-a\n", "utf8")
        await writeFile(join(repoB, "README.md"), REMOTE_README_TEXT, "utf8")
        await writeFile(join(repoB, "src", "hello.ts"), "export const host = 'host-b'\n", "utf8")

        const hostA = await startMobileHost({ settingsPath: join(root, "host-a-settings.json") })
        cleanups.push(() => hostA.stop())
        const hostB = await startMobileHost({ settingsPath: join(root, "host-b-settings.json") })
        cleanups.push(() => hostB.stop())
        await hostA.ctx.plugin(workspacePlugin)
        await hostB.ctx.plugin(workspacePlugin)
        hostA.ctx.mobileConnections.setHostName("本地主机 A")
        hostB.ctx.mobileConnections.setHostName("远程主机 B")

        const projA = hostA.ctx.projects.add(repoA, "本地项目 A")
        const threadA = hostA.ctx.threads.create(projA.id, "本地未读会话 A", "fake", undefined, {
          id: "th_local_a",
        })
        seedRun(hostA.ctx, threadA.id, {
          runId: "run_a_1",
          status: "completed",
          updatedAt: "2026-11-30T09:00:00.000Z",
          read: false,
        })

        const projB = hostB.ctx.projects.add(repoB, "远程项目 B")
        const threadB = hostB.ctx.threads.create(projB.id, "远程会话 B", "fake", undefined, {
          id: "th_remote_b",
        })
        hostB.ctx.sessions.append({
          threadId: threadB.id,
          runId: "run_b_1",
          type: "run.started",
          payload: { text: "检查远程构建状态" },
          schemaVersion: 1,
          createdAt: "2026-11-30T10:00:00.000Z",
        })
        hostB.ctx.sessions.append({
          threadId: threadB.id,
          runId: "run_b_1",
          type: "message.completed",
          payload: { role: "assistant", text: "来自远程主机 B 的时间线回复" },
          schemaVersion: 1,
          createdAt: "2026-11-30T10:01:00.000Z",
        })
        seedRun(hostB.ctx, threadB.id, {
          runId: "run_b_1",
          status: "waiting-approval",
          updatedAt: "2026-11-30T10:05:00.000Z",
        })
        new PendingRequestStore(hostB.ctx.storage.db).create({
          id: "req_b_1",
          threadId: threadB.id,
          runId: "run_b_1",
          kind: "approval",
          agentRequestId: null,
          payload: {
            toolName: "Bash",
            title: "执行远端部署",
            input: { command: "SECRET_KEY=top-secret ./deploy.sh" },
          },
          createdAt: "2026-11-30T10:05:00.000Z",
        })

        await Promise.all([
          hostA.ctx.mobileConnections.readyLanAddresses(),
          hostB.ctx.mobileConnections.readyLanAddresses(),
        ])
        const hostAIdentity = await hostA.ctx.mobileConnections.hostIdentity()
        const hostBIdentity = await hostB.ctx.mobileConnections.hostIdentity()
        const hostALanUrl = `ws://127.0.0.1:${hostA.ctx.mobileConnections.lanServer!.port}/ws`
        const hostBLanUrl = `ws://127.0.0.1:${hostB.ctx.mobileConnections.lanServer!.port}/ws`

        const desktopKey = noiseKeyPair()
        const desktopPub = desktopKey.publicKey.toString("base64url")
        hostB.ctx.mobileConnections.devices.save({
          role: "desktop",
          publicKey: desktopPub,
          name: "Desktop A",
          platform: "macos",
          lastConnectedAt: Date.now(),
        })
        const desktopDeviceId = pairedDeviceId(desktopPub)
        const desktopLink = await openDesktopNoiseLink(
          hostBLanUrl,
          Buffer.from(hostBIdentity.hostKey, "base64url"),
          desktopKey,
        )
        cleanups.push(() => desktopLink.close())
        expect(desktopLink.welcome.features).toContain(DESKTOP_MOBILE_PROXY_FEATURE)

        const legacySnapshot: MobileHostSnapshotResult = {
          hostId: HOST_C_ID,
          projects: [{ id: "pr_legacy_c", name: "老主机只读仓库 C" }],
          threads: [
            {
              id: "th_legacy_c",
              projectId: "pr_legacy_c",
              title: "老主机缓存会话 C",
              updatedAt: "2026-11-29T18:00:00.000Z",
              archived: false,
              pinned: true,
              status: "completed",
              unread: false,
            },
          ],
          syncedAt: 1_760_000_123_000,
        }

        const bridgeCh = new MessageChannel()
        cleanups.push(() => {
          bridgeCh.port1.close()
          bridgeCh.port2.close()
        })
        hostA.ctx.mobileConnections.attachRemoteHostsBridge(
          bridgeCh.port2 as unknown as BridgePortLike,
        )
        const mainBridge = attachMainBridge({
          port: bridgeCh.port1,
          hostBId: HOST_B_ID,
          hostCId: HOST_C_ID,
          desktopLink,
          legacySnapshot,
        })
        cleanups.push(() => mainBridge.dispose())
        mainBridge.syncCatalog()

        const driver = startDartProxyDriver()
        cleanups.push(() => driver.close())

        const phonePubKey = await driver.ready
        hostA.ctx.mobileConnections.devices.save({
          role: "mobile",
          publicKey: phonePubKey,
          name: "Dart E2E Phone",
          platform: "ios",
          lastConnectedAt: null,
        })

        // 建立真实 Dart MobileConnection <-> Host A LAN Noise IK 连接，确认 hosts.proxy 协商成功
        const connected = await driver.cmd("connect", {
          lanUrl: hostALanUrl,
          computerKey: hostAIdentity.hostKey,
        })
        expect(connected.ok, driver.getStderr() || connected.error).toBe(true)
        expect(connected.data).toMatchObject({
          isDirect: true,
          supportsHostProxy: true,
          computerName: "本地主机 A",
        })
        expect(connected.data!.features as string[]).toContain(MOBILE_HOSTS_PROXY_FEATURE)

        // Scenario 1: hosts.list + hosts.subscribe + 实时 hosts.changed 推送
        const catalogRes = await driver.cmd("hosts.listAndSubscribe")
        expect(catalogRes.ok, driver.getStderr() || catalogRes.error).toBe(true)
        expect(catalogRes.data!.catalog).toEqual({
          defaultTargetHostId: HOST_LOCAL_ID,
          hosts: [
            expect.objectContaining({
              id: HOST_LOCAL_ID,
              name: "本地主机 A",
              kind: "local",
              badgeColor: "blue",
              status: "connected",
              proxySupported: true,
            }),
            expect.objectContaining({
              id: HOST_B_ID,
              name: "远程主机 B (初始)",
              kind: "headless",
              badgeColor: "green",
              status: "connected",
              proxySupported: true,
            }),
            expect.objectContaining({
              id: HOST_C_ID,
              name: "老版本主机 C",
              kind: "desktop",
              badgeColor: "amber",
              status: "connected",
              proxySupported: false,
            }),
          ],
        })

        mainBridge.renameHostB("远程主机 B")
        const renamedCatalog = await driver.cmd("hosts.waitUpdate", {
          hostId: HOST_B_ID,
          expectedName: "远程主机 B",
        })
        expect(renamedCatalog.ok, driver.getStderr() || renamedCatalog.error).toBe(true)
        expect(renamedCatalog.data!.latestMatches).toBe(true)
        expect(
          (
            renamedCatalog.data!.catalog as { hosts: Array<{ id: string; name: string }> }
          ).hosts.find((h) => h.id === HOST_B_ID)?.name,
        ).toBe("远程主机 B")

        // Scenario 2: 并发打开 local & hostB 侧边栏、验证严格隔离、实时推送、SQLite 置顶、工作台读取与时间线
        const sidebars = await driver.cmd("sidebar.openConcurrent", {
          hostIds: [HOST_LOCAL_ID, HOST_B_ID],
        })
        expect(sidebars.ok, driver.getStderr() || sidebars.error).toBe(true)
        const snapshots = sidebars.data!.snapshots as Record<
          string,
          { projects: Array<{ id: string; name: string }>; threads: Array<{ id: string }> }
        >
        expect(snapshots[HOST_LOCAL_ID]!.projects).toEqual([{ id: projA.id, name: "本地项目 A" }])
        expect(snapshots[HOST_LOCAL_ID]!.threads.map((t) => t.id)).toEqual([threadA.id])
        expect(snapshots[HOST_B_ID]!.projects).toEqual([{ id: projB.id, name: "远程项目 B" }])
        expect(snapshots[HOST_B_ID]!.threads.map((t) => t.id)).toEqual([threadB.id])

        // 在 Host B 上新建会话 -> 仅 hostB 侧栏收到实时更新，local 侧栏零污染
        const createdB = rpcSuccessSchema.parse(
          await hostB.call("thread.create", {
            projectId: projB.id,
            title: "远程实时新会话 B2",
            agentId: "fake",
          }),
        ).result as { id: string }
        const liveUpdate = await driver.cmd("sidebar.waitUpdate", {
          hostId: HOST_B_ID,
          expectedThreadId: createdB.id,
        })
        expect(liveUpdate.ok, driver.getStderr() || liveUpdate.error).toBe(true)
        const updatedThreadsB = (liveUpdate.data!.snapshot as { threads: Array<{ id: string }> })
          .threads
        expect(updatedThreadsB.map((t) => t.id)).toContain(createdB.id)
        expect(updatedThreadsB.map((t) => t.id)).toContain(threadB.id)
        expect((liveUpdate.data!.updateCounts as Record<string, number>)[HOST_LOCAL_ID]).toBe(0)
        expect(liveUpdate.data!.localThreadIds).toEqual([threadA.id])

        // 置顶 Host B 会话 -> 仅落盘到 Host B SQLite，不影响 Host A
        const pinRes = await driver.cmd("sidebar.setPinned", {
          hostId: HOST_B_ID,
          threadId: threadB.id,
          pinned: true,
        })
        expect(pinRes.ok, driver.getStderr() || pinRes.error).toBe(true)
        expect(hostB.ctx.threads.get(threadB.id)?.pinned).toBe(true)
        expect(hostA.ctx.threads.get(threadA.id)?.pinned).toBe(false)
        expect(hostA.ctx.threads.get(threadB.id)).toBeUndefined()

        // 跨主机工作台目录与文件读取（来自 Host B 工作目录，非 Host A）
        const wbRes = await driver.cmd("workbench.inspect", {
          hostId: HOST_B_ID,
          threadId: threadB.id,
          filePath: "README.md",
        })
        expect(wbRes.ok, driver.getStderr() || wbRes.error).toBe(true)
        const wbEntries = (wbRes.data!.listing as { entries: Array<{ name: string }> }).entries
        expect(wbEntries.map((e) => e.name)).toEqual(["src", "README.md"])
        expect(wbEntries.some((e) => e.name === "local.txt")).toBe(false)
        expect(wbRes.data!.file).toMatchObject({
          path: "README.md",
          mode: "text",
          text: REMOTE_README_TEXT,
          truncated: false,
        })

        // 跨主机时间线读取
        const timelineRes = await driver.cmd("timeline.open", {
          hostId: HOST_B_ID,
          threadId: threadB.id,
        })
        expect(timelineRes.ok, driver.getStderr() || timelineRes.error).toBe(true)
        expect(timelineRes.data!.threadId).toBe(threadB.id)
        expect(timelineRes.data!.events).toEqual([
          expect.objectContaining({ kind: "run.started", text: "检查远程构建状态" }),
          expect.objectContaining({
            kind: "message.assistant",
            text: "来自远程主机 B 的时间线回复",
          }),
        ])

        // Scenario 3: 多主机聚合 mobile.summary（含精确 hostId / hostName / badgeColor 与脱敏校验）
        const summaryRes = await driver.cmd("summary.fetch")
        expect(summaryRes.ok, driver.getStderr() || summaryRes.error).toBe(true)
        expect(summaryRes.data).toMatchObject({
          computerName: "本地主机 A",
          truncated: false,
          counts: { attention: 1, error: 0, unread: 1, working: 0, total: 3 },
        })
        const summaryItems = summaryRes.data!.items as Array<Record<string, unknown>>
        expect(summaryItems).toEqual([
          expect.objectContaining({
            threadId: threadB.id,
            projectName: "远程项目 B",
            title: "远程会话 B",
            status: "waiting-approval",
            pendingKind: "approval",
            pendingPreview: "执行远端部署",
            pinned: true,
            hostId: HOST_B_ID,
            hostName: "远程主机 B",
            badgeColor: "green",
          }),
          expect.objectContaining({
            threadId: threadA.id,
            projectName: "本地项目 A",
            title: "本地未读会话 A",
            status: "completed",
            unread: true,
            hostId: HOST_LOCAL_ID,
            hostName: "本地主机 A",
            badgeColor: "blue",
          }),
        ])
        expect(JSON.stringify(summaryRes.data)).not.toContain("SECRET_KEY")

        // Scenario 4: 老版本主机 C 降级（HOST_UPDATE_REQUIRED 非重试 + hosts.snapshot 只读缓存）
        const legacyOpen = await driver.cmd("sidebar.openOne", { hostId: HOST_C_ID })
        expect(legacyOpen.ok).toBe(false)
        expect(legacyOpen.code).toBe("HOST_UPDATE_REQUIRED")
        expect(legacyOpen.retryable).toBe(false)

        const legacySnapRes = await driver.cmd("hosts.snapshot", { hostId: HOST_C_ID })
        expect(legacySnapRes.ok, driver.getStderr() || legacySnapRes.error).toBe(true)
        expect(legacySnapRes.data!.snapshot).toEqual(legacySnapshot)
        expect(legacySnapRes.data!.sidebarSnapshot).toEqual({
          projects: legacySnapshot.projects,
          threads: legacySnapshot.threads,
          syncedAt: new Date(legacySnapshot.syncedAt!).toISOString(),
        })

        // Scenario 5: Host B 撤销 Desktop A -> 级联关闭代理通道、推送 revoked 状态并拒绝后续远端调用
        const revoked = hostB.ctx.mobileConnections.revokeDesktop(desktopDeviceId)
        expect(revoked.status).toBe("revoked")
        expect(hostB.ctx.mobileConnections.devices.find(desktopPub)).toBeUndefined()

        const revokedCatalog = await driver.cmd("hosts.waitUpdate", {
          hostId: HOST_B_ID,
          expectedStatus: "revoked",
        })
        expect(revokedCatalog.ok, driver.getStderr() || revokedCatalog.error).toBe(true)
        expect(revokedCatalog.data!.latestMatches).toBe(true)
        expect(mainBridge.wasRevokedNoticeSeen()).toBe(true)
        expect(mainBridge.closedProxyCount()).toBeGreaterThanOrEqual(1)
        expect(
          (
            revokedCatalog.data!.catalog as { hosts: Array<{ id: string; status: string }> }
          ).hosts.find((h) => h.id === HOST_B_ID)?.status,
        ).toBe("revoked")

        const afterRevokeWb = await driver.cmd("workbench.listDirectory", {
          hostId: HOST_B_ID,
          threadId: threadB.id,
        })
        expect(afterRevokeWb.ok).toBe(false)
        expect(afterRevokeWb.code).toBe("HOST_OFFLINE")
        expect(afterRevokeWb.retryable).toBe(false)

        const afterRevokeSidebar = await driver.cmd("sidebar.openOne", {
          hostId: HOST_B_ID,
          disposeFirst: true,
        })
        expect(afterRevokeSidebar.ok).toBe(false)
        expect(afterRevokeSidebar.code).toBe("HOST_OFFLINE")
        expect(afterRevokeSidebar.retryable).toBe(false)

        // 本地主机 A 在远程主机 B 被撤销后仍保持可用
        const localStillOk = await driver.cmd("workbench.listDirectory", {
          hostId: HOST_LOCAL_ID,
          threadId: threadA.id,
        })
        expect(localStillOk.ok, driver.getStderr() || localStillOk.error).toBe(true)
        expect(
          (localStillOk.data!.listing as { entries: Array<{ name: string }> }).entries.map(
            (e) => e.name,
          ),
        ).toEqual(["local.txt"])
        expect(desktopLink.getErrors()).toEqual([])
      } finally {
        const cleanupErrors: unknown[] = []
        while (cleanups.length > 0) {
          try {
            await cleanups.pop()!()
          } catch (error) {
            cleanupErrors.push(error)
          }
        }
        if (cleanupErrors.length > 0) {
          console.error("[hosts-proxy-dart-e2e] cleanup errors:", cleanupErrors)
        }
      }
    })
  },
)
