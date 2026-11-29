import { randomUUID } from "node:crypto"
import { mkdir, mkdtemp, rm } from "node:fs/promises"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { mobileDraftReceipt, mobileProjectWorktreeMethods } from "@pigcode/contracts"
import { expect, it } from "vitest"
import { FakeAgentDriver } from "../agents/fake"
import { hasDartClientEnv } from "./dart-env"
import {
  exec,
  initGitRepo,
  setupWorkbenchWriteHost,
  startDartWorkbenchDriver,
} from "./workbench-write-test-helper"

it.skipIf(!hasDartClientEnv())(
  "routes mobile worktree management and resumed runs to the selected project's checkout",
  async () => {
    const temp = await mkdtemp(join(tmpdir(), "pigcode-mobile-project-worktrees-"))
    const localRoot = join(temp, "local", "shared")
    const remoteRoot = join(temp, "remote", "shared")
    await Promise.all([localRoot, remoteRoot].map((root) => mkdir(root, { recursive: true })))
    await Promise.all([localRoot, remoteRoot].map(initGitRepo))
    await exec("git", ["branch", "-m", "remote-main"], { cwd: remoteRoot })
    const local = await setupWorkbenchWriteHost()
    const remote = await setupWorkbenchWriteHost({ agent: new FakeAgentDriver() })
    const features = ["draft.write", "run.write", "workbench.write", "projects.worktrees"]
    const localProject = local.ctx.projects.add(localRoot, "共享项目")
    const remoteProject = remote.ctx.projects.add(remoteRoot, "共享项目")
    const instanceId = remote.ctx.agents.createInstance("fake", "远端实例").instanceId
    const phone = remote.connectDevice("测试手机", 71, features)
    const connectDart = (peer: typeof phone) =>
      startDartWorkbenchDriver(peer, "test/workbench_write_e2e_driver.dart")
    const dart = connectDart(phone)
    try {
      const legacy = remote.connectDevice("旧版手机", 72, ["draft.write"])
      expect(
        await legacy.call(mobileProjectWorktreeMethods.options, { projectId: remoteProject.id }),
      ).toMatchObject({ error: { code: "METHOD_NOT_AVAILABLE" } })
      expect(
        await dart.cmd("projectWorktreeOptions", { projectId: localProject.id }),
      ).toMatchObject({ ok: false, code: "RESOURCE_NOT_AVAILABLE" })
      expect(
        await dart.cmd("projectWorktreeOptions", { projectId: remoteProject.id }),
      ).toMatchObject({
        ok: true,
        data: {
          displayPath: "shared",
          currentBranch: "remote-main",
          isGitRepo: true,
          worktrees: [],
        },
      })
      const made = await dart.cmd("createProjectWorktree", {
        projectId: remoteProject.id,
        start: { baseRef: "refs/heads/remote-main", branch: "feature/from-phone" },
      })
      expect(made).toMatchObject({
        ok: true,
        data: { name: "feature/from-phone", external: false },
      })
      const [worktree] = await remote.ctx.worktrees.listProject(remoteProject.id)
      expect(made.data?.id).toBe(worktree!.id)
      expect(await local.ctx.worktrees.listProject(localProject.id)).toEqual([])

      const draft = {
        commandId: randomUUID(),
        projectId: remoteProject.id,
        instanceId,
        worktreeId: worktree!.id,
        permissionMode: "approval-required",
        text: "在远端工作区继续",
      }
      expect(await legacy.call("thread.create", draft)).toMatchObject({
        error: { code: "INVALID_PARAMS" },
      })
      const [first, duplicate] = await Promise.all([
        dart.cmd("createDraft", draft),
        dart.cmd("createDraft", draft),
      ])
      expect(first.ok, first.error).toBe(true)
      expect(duplicate).toEqual(first)
      const receipt = mobileDraftReceipt.parse(first.data)
      expect(remote.ctx.threads.list(remoteProject.id)).toMatchObject([{ id: receipt.threadId }])
      expect(remote.ctx.workspace.root(receipt.threadId)).toBe(worktree!.path)
      const other = mobileDraftReceipt.parse(
        (
          await dart.cmd("createDraft", {
            ...draft,
            commandId: randomUUID(),
            text: "复用同一个工作区",
          })
        ).data,
      )
      expect(
        await phone.call("mobile.worktree.list", { threadId: receipt.threadId }),
      ).toMatchObject({ result: { mainActive: false, canRemoveActive: false } })
      await expect.poll(() => remote.ctx.agents.getRunStatus(other.runId)).toBe("completed")
      expect(
        await dart.cmd("removeProjectWorktree", {
          projectId: remoteProject.id,
          worktreeId: worktree!.id,
        }),
      ).toMatchObject({ ok: false, code: "WORKTREE_REMOVE_FAILED" })
      await expect.poll(() => remote.ctx.agents.getRunStatus(receipt.runId)).toBe("completed")

      dart.close()
      phone.stop()
      const resumed = connectDart(remote.connectDevice("测试手机", 71, features))
      try {
        expect(await resumed.cmd("lookupDraft", { commandId: draft.commandId })).toEqual(first)
        const next = await resumed.cmd("startRun", {
          commandId: randomUUID(),
          threadId: receipt.threadId,
          text: "重连后继续",
        })
        expect(next.ok, next.error).toBe(true)
        const nextRunId = next.data?.runId
        expect(typeof nextRunId).toBe("string")
        await expect.poll(() => remote.ctx.agents.getRunStatus(String(nextRunId))).toBe("completed")
        expect(remote.ctx.agents.listSessions(receipt.threadId)).toEqual(
          expect.arrayContaining([expect.objectContaining({ instanceId, cwd: worktree!.path })]),
        )
        expect(remote.ctx.workspace.root(receipt.threadId)).toBe(worktree!.path)
        expect(await local.ctx.worktrees.listProject(localProject.id)).toEqual([])
        for (const threadId of [receipt.threadId, other.threadId]) {
          expect(await resumed.cmd("useProjectDirectory", { threadId })).toMatchObject({ ok: true })
          expect(remote.ctx.workspace.root(threadId)).toBe(remoteRoot)
        }
        expect(
          await resumed.cmd("removeProjectWorktree", {
            projectId: remoteProject.id,
            worktreeId: worktree!.id,
          }),
        ).toMatchObject({ ok: true })
        expect(await remote.ctx.worktrees.listProject(remoteProject.id)).toEqual([])
      } finally {
        resumed.close()
      }
    } finally {
      dart.close()
      await Promise.all([local.dispose(), remote.dispose()])
      await rm(temp, { recursive: true, force: true })
    }
  },
  30_000,
)

it("rolls back a new mobile draft checkout when its receipt cannot commit", async () => {
  const temp = await mkdtemp(join(tmpdir(), "pigcode-mobile-worktree-receipt-"))
  const root = join(temp, "project")
  await mkdir(root)
  await initGitRepo(root)
  const host = await setupWorkbenchWriteHost({ agent: new FakeAgentDriver() })
  const project = host.ctx.projects.add(root, "首发")
  const phone = host.connectDevice("测试手机", 73, ["draft.write", "projects.worktrees"])
  const command = {
    commandId: randomUUID(),
    projectId: project.id,
    instanceId: "fake",
    worktree: { baseRef: "HEAD", branch: "feature/first-message" },
    permissionMode: "approval-required",
    text: "创建工作区后发送",
  }
  try {
    host.ctx.storage.db.exec(`
      CREATE TRIGGER fail_worktree_receipt BEFORE INSERT ON command_receipts
      BEGIN SELECT RAISE(ABORT, 'fixture receipt write failed'); END
    `)
    expect(await phone.call("thread.create", command)).toMatchObject({
      error: { code: "COMMAND_FAILED" },
    })
    expect(host.ctx.threads.list(project.id)).toEqual([])
    expect(await host.ctx.worktrees.listProject(project.id)).toEqual([])
    expect(
      (await exec("git", ["branch", "--list", "feature/first-message"], { cwd: root })).stdout,
    ).toBe("")
    host.ctx.storage.db.exec("DROP TRIGGER fail_worktree_receipt")
    const [first, duplicate] = await Promise.all([
      phone.call("thread.create", command),
      phone.call("thread.create", command),
    ])
    const receipt = mobileDraftReceipt.parse(first.result)
    expect(duplicate.result).toEqual(receipt)
    const [worktree] = await host.ctx.worktrees.listProject(project.id)
    expect(worktree).toMatchObject({ branch: "feature/first-message", threadCount: 1 })
    expect(host.ctx.workspace.root(receipt.threadId)).toBe(worktree!.path)
    await expect.poll(() => host.ctx.agents.getRunStatus(receipt.runId)).toBe("completed")
  } finally {
    await host.dispose()
    await rm(temp, { recursive: true, force: true })
  }
}, 20_000)
