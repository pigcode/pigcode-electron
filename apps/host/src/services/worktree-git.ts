import type { HostErrorCode, WorktreeStart } from "@pigcode/contracts"
import { execFile } from "node:child_process"
import { existsSync, statSync } from "node:fs"
import { mkdtemp, realpath, rm } from "node:fs/promises"
import { basename, dirname, join, relative, resolve, sep } from "node:path"
import { promisify } from "node:util"
import { copyWorktreeIncludes } from "./worktree-includes"

const exec = promisify(execFile)

export async function runWorktreeGit(cwd: string, args: string[]): Promise<string> {
  try {
    return (await exec("git", args, { cwd, maxBuffer: 8 * 1024 * 1024 })).stdout
  } catch (error) {
    const stderr = typeof error === "object" && error && "stderr" in error ? error.stderr : null
    throw new Error(typeof stderr === "string" && stderr.trim() ? stderr.trim() : String(error))
  }
}

export async function repositoryLocation(projectPath: string) {
  const cwd = await realpath(projectPath)
  const root = (await runWorktreeGit(cwd, ["rev-parse", "--show-toplevel"])).replace(/\r?\n$/, "")
  return { root, subdir: relative(root, cwd) }
}

export async function gitWorktrees(root: string) {
  const output = await runWorktreeGit(root, ["worktree", "list", "--porcelain", "-z"])
  return output.split("\0\0").flatMap((record) => {
    const [location, ...attrs] = record.split("\0")
    if (!location?.startsWith("worktree ") || attrs.includes("bare")) return []
    const branch = attrs.find((attr) => attr.startsWith("branch refs/heads/"))
    return [
      {
        path: resolve(location.slice("worktree ".length)),
        branch: branch?.slice("branch refs/heads/".length) ?? null,
      },
    ]
  })
}

export function checkoutExists(path: string, cwd = path): boolean {
  return (
    existsSync(join(path, ".git")) &&
    statSync(cwd, { throwIfNoEntry: false })?.isDirectory() === true
  )
}

class InvalidBranchNameError extends Error {
  readonly code = "GIT_INVALID_BRANCH_NAME" satisfies HostErrorCode

  constructor() {
    super("Invalid branch name")
  }
}

export async function assertGitBranchName(cwd: string, branch: string): Promise<void> {
  if (branch.startsWith("-") || branch.includes("\0") || branch === "HEAD")
    throw new InvalidBranchNameError()
  try {
    await exec("git", ["check-ref-format", `refs/heads/${branch}`], { cwd })
  } catch (error) {
    // check-ref-format 用退出码 1 表示名称不合法。
    if (typeof error === "object" && error !== null && "code" in error && error.code === 1)
      throw new InvalidBranchNameError()
    throw error
  }
}

export async function prepareCheckout(
  root: string,
  subdir: string,
  branch: string,
  start: WorktreeStart | undefined,
  reservePath: (path: string) => void,
) {
  const branchRef = `refs/heads/${branch}`
  await assertGitBranchName(root, branch)
  // 从会话里重建工作树时沿用原分支，之前提交的内容仍然可用。
  const reuse =
    !start &&
    (await runWorktreeGit(root, ["show-ref", "--verify", "--quiet", branchRef]).then(
      () => true,
      () => false,
    ))
  const base = reuse ? branchRef : (start?.baseRef ?? "HEAD")
  if (base.startsWith("refs/")) await runWorktreeGit(root, ["check-ref-format", base])
  const commit = (
    await runWorktreeGit(root, ["rev-parse", "--verify", "--end-of-options", `${base}^{commit}`])
  ).trim()
  if (subdir) {
    const object = `${commit}:${subdir.split(sep).join("/")}`
    const kind = await runWorktreeGit(root, ["cat-file", "-t", object]).catch(() => "")
    if (kind.trim() !== "tree")
      throw new Error(`Project directory is missing in ${base}: ${subdir}`)
  }

  const path = await mkdtemp(join(dirname(root), `${basename(root)}-pigcode-`))
  reservePath(path)
  let createdBranch = false
  async function rollback() {
    try {
      await runWorktreeGit(root, ["worktree", "remove", "--force", "--", path])
    } catch {
      await rm(path, { recursive: true, force: true })
    }
    // 分支仍指向创建时的提交才删除，保留期间产生的提交。
    if (createdBranch && !(await gitWorktrees(root)).some((checkout) => checkout.branch === branch))
      await runWorktreeGit(root, ["update-ref", "-d", branchRef, commit])
  }
  try {
    if (!reuse) {
      await runWorktreeGit(root, ["update-ref", branchRef, commit, "0".repeat(commit.length)])
      createdBranch = true
    }
    // 新分支和复用分支都通过 Git 的占用检查。
    await runWorktreeGit(root, ["worktree", "add", "--", path, branch])
    if (start) await copyWorktreeIncludes(root, path, (args) => runWorktreeGit(root, args))
  } catch (error) {
    await rollback()
    throw error
  }
  return { path, cwd: join(path, subdir), rollback }
}
