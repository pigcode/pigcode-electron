/** 多主机全链路 Electron E2E 验收：真实启动第二台 headless Host、配对核对码、Orca 混排/分主机、远程目录与对话、定时任务、Paseo 分域设置与远端撤销。 */
import { execFileSync, spawn } from "node:child_process"
import { existsSync, mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { DatabaseSync } from "node:sqlite"
import { fileURLToPath } from "node:url"
import { _electron as electron, expect, test } from "@playwright/test"
import { buildHeadlessHost } from "../../../scripts/build-headless-host"
import { callAdminSocket } from "../../host/src/kernel/admin-socket"
import {
  addProject,
  backFromSettings,
  closeThreadDetails,
  launchArgs,
  launchEnv,
  openThreadDetails,
  pickNextMenuItem,
} from "./projects"

const HEADLESS_CLI = fileURLToPath(
  new URL("../../host/out/headless/bin/pigcode.mjs", import.meta.url),
)

interface StartedHostHandle {
  socketPath: string
  lanPort: number
  stop: () => Promise<void>
}

async function startHeadlessHostProcess(profileDir: string, port = 0): Promise<StartedHostHandle> {
  if (!existsSync(HEADLESS_CLI)) {
    await buildHeadlessHost()
  }
  const child = spawn(
    process.execPath,
    [
      HEADLESS_CLI,
      "--profile-dir",
      profileDir,
      "start",
      "--lan-port",
      String(port),
      "--no-shell-env",
      "--json",
    ],
    {
      env: launchEnv({
        PIGCODE_PROFILE_DIR: profileDir,
        PIGCODE_DB_PATH: join(profileDir, "headless.db"),
      }),
      stdio: ["ignore", "pipe", "pipe"],
    },
  )

  const started = await new Promise<{ socketPath: string; lanPort: number }>((resolve, reject) => {
    let buffer = ""
    let stderr = ""
    const timer = setTimeout(() => {
      reject(new Error(`headless pigcode start timed out; stderr=${stderr}`))
    }, 20_000)

    child.stderr.on("data", (chunk: Buffer) => {
      stderr += chunk.toString("utf8")
    })
    child.stdout.on("data", (chunk: Buffer) => {
      buffer += chunk.toString("utf8")
      const lines = buffer.split("\n")
      buffer = lines.pop() ?? ""
      for (const line of lines) {
        if (!line.trim()) continue
        try {
          const parsed = JSON.parse(line) as {
            event?: string
            socketPath?: string
            lanAddresses?: string[]
            message?: string
          }
          if (parsed.event === "started" && parsed.socketPath) {
            clearTimeout(timer)
            const address = parsed.lanAddresses?.[0]
            if (address)
              resolve({ socketPath: parsed.socketPath, lanPort: Number(new URL(address).port) })
            else reject(new Error("Test host started without a LAN address"))
            return
          }
          if (parsed.event === "error") {
            clearTimeout(timer)
            reject(new Error(parsed.message || "headless host failed to start"))
            return
          }
        } catch {
          // ignore non-json log line
        }
      }
    })
    child.once("exit", (code) => {
      clearTimeout(timer)
      reject(new Error(`headless host exited early (${code}); stderr=${stderr}`))
    })
  })

  return {
    ...started,
    stop: async () => {
      if (child.exitCode !== null || child.signalCode !== null) return
      child.kill("SIGTERM")
      await new Promise<void>((resolve) => {
        const killTimer = setTimeout(() => {
          child.kill("SIGKILL")
          resolve()
        }, 5_000)
        child.once("exit", () => {
          clearTimeout(killTimer)
          resolve()
        })
      })
    },
  }
}

function initProject(root: string, branch: string) {
  mkdirSync(join(root, "src"), { recursive: true })
  writeFileSync(join(root, "README.md"), `# ${branch}\n`)
  writeFileSync(join(root, "src/main.ts"), "export const shared = true\n")
  const git = (...args: string[]) =>
    execFileSync("git", args, { cwd: root, encoding: "utf8" }).trim()
  git("init", "-qb", branch)
  git("add", ".")
  const commitArgs = ["-c", "user.name=Pigcode E2E", "-c", "user.email=e2e@example.invalid"]
  git(...commitArgs, "-c", "commit.gpgsign=false", "commit", "-qm", "init")
  return git
}

function writeTestProfile(profile: string, instanceId: string, label: string) {
  mkdirSync(profile, { recursive: true })
  writeFileSync(
    join(profile, "settings.json"),
    JSON.stringify({
      defaultAgent: "fake",
      defaultInstance: instanceId,
      agentInstances: { [instanceId]: { agentId: "fake", label, enabled: true, values: {} } },
    }),
  )
}

function runPlacements(databasePath: string) {
  const db = new DatabaseSync(databasePath, { readOnly: true })
  try {
    return db
      .prepare(
        `SELECT t.id AS threadId, t.default_instance_id AS defaultInstanceId,
              s.instance_id AS instanceId, s.cwd, p.root_path AS projectPath
       FROM runs r
       JOIN agent_sessions s ON s.id = r.agent_session_id
       JOIN threads t ON t.id = r.thread_id
       JOIN projects p ON p.id = t.project_id
       WHERE r.status = 'completed'
       ORDER BY r.rowid`,
      )
      .all()
  } finally {
    db.close()
  }
}

test("connects desktop to real headless host end-to-end across Orca workspace and Paseo scoped settings", async () => {
  test.setTimeout(120_000)
  const root = realpathSync(mkdtempSync(join(tmpdir(), "pigcode-e2e-multihost-")))
  const desktopProfile = join(root, "desktop-profile")
  const remoteProfile = join(root, "remote-profile")
  const localDb = join(desktopProfile, "desktop.db")
  const remoteDb = join(remoteProfile, "headless.db")
  const projectName = "shared-project"
  const localRepo = join(root, "local", projectName)
  const remoteRepo = join(root, "remote", projectName)
  writeTestProfile(desktopProfile, "local-fake", "Local Test Agent")
  writeTestProfile(remoteProfile, "remote-fake", "Remote Test Agent")
  const localGit = initProject(localRepo, "local-main")
  const git = initProject(remoteRepo, "main")
  localGit("worktree", "add", "-qb", "feature/local-only", join(root, "local", "local-only"))
  const localWorktrees = localGit("worktree", "list", "--porcelain")
  git("branch", "worktree-base")

  let headless = await startHeadlessHostProcess(remoteProfile)
  const app = await electron.launch({
    args: launchArgs(),
    env: launchEnv({
      PIGCODE_PROFILE_DIR: desktopProfile,
      PIGCODE_DB_PATH: localDb,
    }),
  })

  try {
    const page = await app.firstWindow()

    // 1. 工作区侧栏仅含「新会话 + 定时任务」（无顶栏「插件」）。
    const sideActions = page.locator(".side-actions")
    await expect(sideActions.getByRole("button", { name: "新会话" })).toBeVisible()
    await expect(sideActions.getByRole("button", { name: "定时任务", exact: true })).toBeVisible()
    await expect(sideActions.getByRole("button", { name: "插件", exact: true })).toHaveCount(0)

    // 2. 打开「设置 → 远程主机」：顶部为「共享当前本机」，生成本机共享链接。
    await page.getByRole("button", { name: "设置", exact: true }).click()
    await page.locator(".sidebar").getByRole("button", { name: "远程主机", exact: true }).click()
    await expect(page.getByText("共享当前本机", { exact: true })).toBeVisible()
    await page.getByRole("button", { name: "生成共享链接", exact: true }).click()
    await expect(page.locator(".host-link-code")).toContainText("pigcode://pair?")
    await page.getByRole("button", { name: "取消共享", exact: true }).click()

    // 3. 在真实 headless Host 侧发起 desktop 配对链接，并在本机弹窗接入 + 核对 6 位验证码确认。
    const started = await callAdminSocket(headless.socketPath, "desktop.pairing.start", {})
    expect(started.attempt?.link).toContain("pigcode://pair?")

    await page.getByRole("button", { name: "添加远程主机", exact: true }).click()
    const addDialog = page.getByRole("dialog", { name: "添加远程主机" })
    await addDialog.getByLabel("桌面端共享链接（pigcode://pair?...）").fill(started.attempt!.link!)
    await addDialog.getByLabel("自定义名称（可选）").fill("Studio Linux")
    await addDialog.getByRole("radio", { name: "琥珀" }).click()
    await addDialog.getByRole("button", { name: "连接并校验", exact: true }).click()

    const digits = addDialog.locator(".host-verify-digits")
    await expect(digits).toBeVisible()
    const desktopCode = (await digits.textContent())?.trim()

    let candidateConfirmation = ""
    let remoteCode = ""
    await expect
      .poll(async () => {
        const view = await callAdminSocket(headless.socketPath, "desktop.pairing.view", {})
        if (view.status === "verify" && view.attempt?.candidate) {
          candidateConfirmation = view.attempt.candidate.confirmation
          remoteCode = view.attempt.candidate.code
          return true
        }
        return false
      })
      .toBe(true)
    expect(remoteCode).toBe(desktopCode)

    await callAdminSocket(headless.socketPath, "desktop.pairing.confirm", {
      id: started.attempt!.id,
      confirmation: candidateConfirmation,
    })
    await expect(addDialog).toBeHidden()
    await expect(page.getByText("Studio Linux", { exact: true }).first()).toBeVisible()
    await expect(page.getByText(/无头主机.*在线.*局域网直连/)).toBeVisible()

    // 4. 两台主机用不同的路径绑定同一个项目。
    await backFromSettings(page)
    await expect(page.locator(".side-foot-cluster")).toContainText("主机 · 2/2")
    await addProject(app, page, localRepo)
    await expect(page.getByRole("dialog", { name: "添加项目" })).toBeHidden()
    await page.getByRole("button", { name: "添加项目" }).first().click()
    const projDialog = page.getByRole("dialog", { name: "添加项目" })
    await projDialog.getByRole("button", { name: "运行主机" }).click()
    await page.getByRole("menuitemradio", { name: /Studio Linux/ }).click()
    const remotePath = projDialog.getByPlaceholder("/path/to/project")
    await remotePath.fill(remoteRepo)
    await remotePath.press("Enter")
    await expect(projDialog.locator(".remote-dir-item").filter({ hasText: "src" })).toBeVisible()
    await projDialog.getByRole("button", { name: "添加", exact: true }).click()
    await expect(projDialog).toBeHidden()

    const sidebar = page.locator(".sidebar")
    const projBlock = sidebar.locator(".proj-block").filter({ hasText: projectName })
    await expect(projBlock).toHaveCount(1)
    await expect(projBlock.locator(".proj-row .host-chip")).toHaveCount(0)
    await expect(projBlock.locator(".proj-row .host-dot-stack")).toHaveCount(0)
    await expect(sidebar.getByRole("button", { name: "按主机", exact: true })).toHaveCount(0)

    // 5. 草稿切换主机时，目录、分支、worktree 和 Agent 都随绑定变化。
    await projBlock.locator(".proj-add").click()
    await expect(page.locator(".tiptap")).toHaveAttribute("contenteditable", "true")
    const draft = page.locator(".new-thread-view .tiptap")
    const workspace = page.getByRole("button", { name: /^工作区 ·/ })
    const host = page.locator(".new-thread-view").getByRole("button", { name: "运行主机" })
    const draftBranch = page.getByRole("button", { name: /^切换 Git 分支/ })
    const draftAgent = page
      .locator(".new-thread-view")
      .getByRole("button", { name: /Agent 和模型/ })
    await expect(draftBranch).toHaveText("local-main")
    await expect(draftAgent).toHaveAccessibleName(/Local Test Agent/)
    const details = await openThreadDetails(page)
    await expect(
      details.getByRole("region", { name: "工作区" }).locator(".details-row").first(),
    ).toHaveAttribute("title", localRepo)
    await closeThreadDetails(page)
    await draft.fill("hello multi-host")
    await workspace.click()
    await page.getByRole("menuitemradio", { name: /feature\/local-only/ }).click()
    await host.click()
    await expect(page.getByRole("menuitemradio").filter({ hasText: localRepo })).toBeVisible()
    await page.getByRole("menuitemradio").filter({ hasText: remoteRepo }).click()
    await expect(host).toContainText("Studio Linux")
    await expect(draft).toHaveText("hello multi-host")
    await expect(draftBranch).toHaveText("main")
    await expect(draftAgent).toHaveAccessibleName(/Remote Test Agent/)
    await expect(workspace).toHaveText("项目文件夹")
    const selectedRemote = await openThreadDetails(page)
    await expect(
      selectedRemote.getByRole("region", { name: "工作区" }).locator(".details-row").first(),
    ).toHaveAttribute("title", remoteRepo)
    await closeThreadDetails(page)
    await workspace.click()
    const workspaceMenu = page.getByRole("menu")
    const projectDirectory = workspaceMenu.getByRole("menuitemradio", {
      name: "项目文件夹",
      exact: true,
    })
    await expect(projectDirectory).toBeVisible()
    await expect(
      workspaceMenu.getByRole("menuitemradio", { name: /feature\/local-only/ }),
    ).toHaveCount(0)
    await projectDirectory.press("Escape")
    await expect(workspaceMenu).toBeHidden()
    await host.click()
    await page.getByRole("menuitemradio").filter({ hasText: localRepo }).click()
    await expect(draftBranch).toHaveText("local-main")
    await expect(draftAgent).toHaveAccessibleName(/Local Test Agent/)
    await host.click()
    await page.getByRole("menuitemradio").filter({ hasText: remoteRepo }).click()
    await expect(draftAgent).toHaveAccessibleName(/Remote Test Agent/)

    // 6. 在所选主机准备工作树，两个会话复用这一个目录。
    await workspace.click()
    await page.getByRole("menuitem", { name: "管理 worktree" }).click()
    const manager = page.getByRole("dialog", { name: "管理 worktree" })
    const startingPoint = manager.getByRole("combobox", { name: /worktree 从哪个分支开始/ })
    await expect(startingPoint).toHaveCSS("height", "28px")
    await startingPoint.press("Enter")
    const startingPointList = page.getByRole("listbox")
    await expect(startingPointList).toBeVisible()
    await expect(startingPointList.getByRole("option", { selected: true })).toBeFocused()
    await page.keyboard.press("End")
    await expect(startingPointList.getByRole("option", { name: "worktree-base" })).toBeFocused()
    await page.keyboard.press("Enter")
    await expect(startingPoint).toHaveText("worktree-base")
    const branchName = manager.getByRole("textbox", { name: "新分支名（可选）" })
    const createWorktree = manager.getByRole("button", { name: "新建 worktree", exact: true })
    await expect(createWorktree).toHaveCSS("height", "28px")
    await branchName.fill("bad branch")
    await createWorktree.click()
    await expect(branchName).toHaveAttribute("aria-invalid", "true")
    await expect(branchName).toHaveAccessibleDescription("请输入有效的 Git 分支名。")
    await branchName.fill("feature/remote-workspace")
    await createWorktree.click()
    await expect(manager).toBeHidden()
    await expect(workspace).toHaveText("feature/remote-workspace")
    await expect(projBlock.locator(".sess")).toHaveCount(0)
    const worktrees = git("worktree", "list", "--porcelain")
    expect(worktrees).toContain("branch refs/heads/feature/remote-workspace")
    expect(git("branch", "--show-current")).toBe("main")
    const remoteWorktree = worktrees
      .split("\n")
      .filter((line) => line.startsWith("worktree "))
      .at(-1)!
      .slice("worktree ".length)

    await draft.press("Enter")
    await expect(page.getByText("Hello from fake agent")).toBeVisible()
    await expect(page.locator(".turn").last()).toHaveAttribute("data-status", "completed")
    expect(runPlacements(localDb)).toEqual([])
    expect(runPlacements(remoteDb)).toEqual([
      expect.objectContaining({
        defaultInstanceId: "remote-fake",
        instanceId: "remote-fake",
        projectPath: remoteRepo,
        cwd: realpathSync(remoteWorktree),
      }),
    ])
    await projBlock.locator(".proj-add").click()
    await host.click()
    await page.getByRole("menuitemradio").filter({ hasText: remoteRepo }).click()
    await workspace.click()
    await page.getByRole("menuitemradio", { name: /feature\/remote-workspace/ }).click()
    await draft.fill("reuse remote worktree")
    await draft.press("Enter")
    await expect(page.getByText("Hello from fake agent")).toBeVisible()
    await expect(page.locator(".turn").last()).toHaveAttribute("data-status", "completed")
    await expect(projBlock.locator(".sess")).toHaveCount(2)
    expect(localGit("worktree", "list", "--porcelain")).toBe(localWorktrees)
    expect(git("worktree", "list", "--porcelain")).toBe(worktrees)

    // 7. 停掉远程主机并用同一个 profile 和端口重启，回到原会话继续发消息。
    const runsBeforeRestart = runPlacements(remoteDb)
    const resumedThreadId = runsBeforeRestart[1]!.threadId
    const lanPort = headless.lanPort
    await headless.stop()
    await expect(page.locator(".side-foot-cluster")).toContainText("主机 · 1/2")
    await expect(page.getByRole("button", { name: "重新连接", exact: true })).toBeVisible()
    await expect(page.getByText("reuse remote worktree", { exact: true }).last()).toBeVisible()
    headless = await startHeadlessHostProcess(remoteProfile, lanPort)
    expect(headless.lanPort).toBe(lanPort)
    await expect(page.locator(".side-foot-cluster")).toContainText("主机 · 2/2")
    const resumed = page.locator(".tiptap")
    await resumed.fill("continue after reconnect")
    await resumed.press("Enter")
    await expect(page.locator(".msg-user").last()).toHaveText("continue after reconnect")
    await expect(page.locator(".turn").last()).toHaveAttribute("data-status", "completed")
    const resumedDetails = await openThreadDetails(page)
    await expect(
      resumedDetails.getByRole("region", { name: "工作区" }).locator(".details-row").first(),
    ).toHaveAttribute("title", realpathSync(remoteWorktree))
    await closeThreadDetails(page)
    const resumedRuns = runPlacements(remoteDb).filter(
      ({ threadId }) => threadId === resumedThreadId,
    )
    expect(resumedRuns).toHaveLength(2)
    for (const run of resumedRuns) {
      expect(run).toMatchObject({
        instanceId: "remote-fake",
        cwd: realpathSync(remoteWorktree),
      })
    }
    await expect(projBlock.locator(".sess")).toHaveCount(2)
    expect(git("worktree", "list", "--porcelain")).toBe(worktrees)

    // 项目右键菜单沿用管理弹窗，弹窗里的主机切换只影响 worktree 操作。
    await pickNextMenuItem(app, "管理 worktree")
    await projBlock.locator(".proj-row").click({ button: "right" })
    await expect(manager).toBeVisible()
    const managerHost = manager.getByRole("button", { name: "运行主机" })
    await expect(managerHost).toContainText("Studio Linux")
    await expect(manager.getByText("feature/remote-workspace", { exact: true })).toBeVisible()
    await managerHost.click()
    await page.getByRole("menuitemradio").filter({ hasText: localRepo }).click()
    await expect(manager.getByText("feature/local-only", { exact: true })).toBeVisible()
    await expect(manager.getByText("feature/remote-workspace", { exact: true })).toHaveCount(0)
    await branchName.fill("feature/sidebar-managed")
    await createWorktree.click()
    const addedRow = manager.getByRole("listitem").filter({ hasText: "feature/sidebar-managed" })
    await expect(addedRow).toBeVisible()
    expect(localGit("worktree", "list", "--porcelain")).toContain(
      "branch refs/heads/feature/sidebar-managed",
    )
    expect(git("worktree", "list", "--porcelain")).toBe(worktrees)
    await addedRow.getByRole("button", { name: "移除", exact: true }).click()
    await addedRow.getByRole("button", { name: "确认移除", exact: true }).click()
    await expect(addedRow).toHaveCount(0)
    expect(localGit("worktree", "list", "--porcelain")).toBe(localWorktrees)
    await manager.locator(".dialog-foot").getByRole("button", { name: "关闭", exact: true }).click()
    await expect(page.locator(".msg-user").last()).toHaveText("continue after reconnect")

    await page.locator(".panel-top").getByRole("button", { name: "显示或隐藏右侧面板" }).click()
    await expect(page.locator(".workbench-host-pill")).toContainText("Studio Linux")
    await expect(page.locator(".open-in-split")).toHaveCount(0)
    await page.getByRole("button", { name: "会话详情", exact: true }).click()
    await expect(page.getByRole("button", { name: "复制路径", exact: true })).toBeVisible()
    await page.keyboard.press("Escape")

    // 8. 定时任务：跨主机列表与新建选机。
    await sideActions.getByRole("button", { name: "定时任务", exact: true }).click()
    await page
      .locator(".schedules .page-head")
      .getByRole("button", { name: "新建任务", exact: true })
      .click()
    await page.locator(".schedule-editor").getByRole("button", { name: "运行主机" }).click()
    await page.getByRole("menuitemradio", { name: /Studio Linux/ }).click()
    await page.getByLabel("名字", { exact: true }).fill("远端每日检查")
    await page.getByRole("textbox", { name: "要做什么", exact: true }).fill("Check remote host")
    await page.getByRole("button", { name: "创建任务", exact: true }).click()
    const schedCard = page.locator(".schedule-card").filter({ hasText: "远端每日检查" })
    await expect(schedCard.locator(".host-chip")).toContainText("Studio Linux")

    // 9. 主机作用域设置与远端撤销授权。
    await page.getByRole("button", { name: "设置", exact: true }).click()
    await page.locator(".settings-scope-trigger").click()
    await page.getByRole("menuitemradio", { name: /Studio Linux/ }).click()
    await page.locator(".sidebar").getByRole("button", { name: "插件", exact: true }).click()
    await expect(page.getByText(/桌面端界面渲染插件仅从受信任的本机加载执行/)).toBeVisible()
    await page
      .locator(".sidebar")
      .getByRole("button", { name: "守护进程、中继与识别色", exact: true })
      .click()
    await expect(page.getByText(/防休眠仅控制当前桌面客户端所在主机/)).toBeVisible()

    const desktopClients = await callAdminSocket(headless.socketPath, "desktop.devices.list", {})
    expect(desktopClients).toHaveLength(1)
    await callAdminSocket(headless.socketPath, "desktop.devices.revoke", {
      deviceId: desktopClients[0]!.id,
    })

    await page.locator(".sidebar").getByRole("button", { name: "远程主机", exact: true }).click()
    await expect(page.getByText(/已被远端撤销/)).toBeVisible()
    await backFromSettings(page)
    await expect(page.locator(".side-foot-cluster")).toContainText("主机 · 1/2")
  } finally {
    await app.close()
    await headless.stop()
    rmSync(root, { recursive: true, force: true })
  }
})
