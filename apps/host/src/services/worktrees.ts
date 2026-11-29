/** 主机上的项目 worktree 与会话使用的工作目录。 */
import type { Context } from "cordis"
import type { ProjectWorktree, WorktreeStart } from "@pigcode/contracts"
import { createHash, randomUUID } from "node:crypto"
import { join, resolve } from "node:path"
import {
  checkoutExists,
  gitWorktrees,
  prepareCheckout,
  repositoryLocation,
  runWorktreeGit,
} from "./worktree-git"

export interface Worktree {
  id: string
  path: string
  branch: string | null
}

export interface WorktreeList {
  worktrees: Worktree[]
  activePath: string | null
  canRemoveActive?: false
}

interface WorktreeRow extends Worktree {
  cwd: string | null
  external: number
}

interface Checkout extends ProjectWorktree {
  cwd: string
}

interface PreparedWorktree {
  persist(threadId?: string): Worktree
  rollback(): Promise<void>
}

export interface WorktreesService {
  list(threadId: string): Promise<WorktreeList>
  create(threadId: string): Promise<Worktree>
  prepare(projectId: string, threadId: string, start: WorktreeStart): Promise<PreparedWorktree>
  prepareExisting(projectId: string, worktreeId: string): Promise<(threadId: string) => void>
  switch(threadId: string, path: string): Promise<Worktree>
  useProjectDirectory(threadId: string): void
  remove(threadId: string): Promise<void>
  activePath(threadId: string): string | null
  listProject(projectId: string): Promise<ProjectWorktree[]>
  createProject(
    projectId: string,
    start: WorktreeStart,
    requireAccess?: () => void,
  ): Promise<ProjectWorktree>
  removeProjectWorktree(
    projectId: string,
    worktreeId: string,
    requireAccess?: () => void,
  ): Promise<void>
  isRemoving(path: string): boolean
}

declare module "cordis" {
  interface Context {
    worktrees: WorktreesService
  }
}

export const inject = ["projects", "threads", "storage"]

export interface WorktreesPlugin {
  (ctx: Context): void
  inject: string[]
}

export const apply: WorktreesPlugin = (ctx) => {
  const db = ctx.storage.db
  const creating = new Map<string, Promise<Worktree>>()
  const preparing = new Set<string>()
  const removing = new Set<string>()

  function bindingCount(path: string, exceptThread?: string): number {
    const row = db
      .prepare(
        `SELECT COUNT(*) AS count FROM threads t JOIN worktrees w ON w.id = t.worktree_id
       WHERE w.path = ? AND t.id <> ?`,
      )
      .get(path, exceptThread ?? "") as { count: number }
    return row.count
  }

  async function catalog(projectId: string): Promise<Checkout[]> {
    const { root, subdir } = await repositoryLocation(scopeCwd(ctx, { projectId }))
    const checkouts = await gitWorktrees(root)
    const rows = db
      .prepare(
        `SELECT id, path, branch, external, cwd FROM worktrees
       WHERE project_id = ? AND status <> 'deleted'`,
      )
      .all(projectId) as WorktreeRow[]
    const saved = new Map(rows.map((row) => [resolve(row.path), row]))
    return checkouts.flatMap(({ path, branch }) => {
      const cwd = join(path, subdir)
      if (
        path === resolve(root) ||
        preparing.has(path) ||
        removing.has(path) ||
        !checkoutExists(path, cwd)
      )
        return []
      const row = saved.get(path)
      const id =
        row?.id ??
        `wt_external_${createHash("sha256").update(projectId).update("\0").update(path).digest("hex")}`
      return [
        {
          id,
          path,
          cwd,
          branch,
          external: !row || !!row.external,
          threadCount: bindingCount(path),
        },
      ]
    })
  }

  async function prepare(projectId: string, fallbackName: string, start?: WorktreeStart) {
    const { root, subdir } = await repositoryLocation(scopeCwd(ctx, { projectId }))
    const id = `wt_${randomUUID()}`
    const branch = start?.branch ?? fallbackName
    let reservedPath: string | undefined
    const releasePath = () => {
      if (reservedPath) preparing.delete(reservedPath)
    }
    const { path, cwd, rollback } = await prepareCheckout(root, subdir, branch, start, (path) => {
      reservedPath = resolve(path)
      preparing.add(reservedPath)
    }).catch((error: unknown) => {
      releasePath()
      throw error
    })
    return {
      persist(threadId?: string): Worktree {
        scopeCwd(ctx, { projectId })
        db.prepare(
          `INSERT INTO worktrees (id, project_id, thread_id, path, branch, cwd, status, created_at)
           VALUES (?, ?, ?, ?, ?, ?, 'active', ?)`,
        ).run(id, projectId, threadId ?? null, path, branch, cwd, new Date().toISOString())
        if (threadId) bind(ctx, threadId, id)
        releasePath()
        return { id, path, branch }
      },
      rollback: () => rollback().finally(releasePath),
    }
  }

  function assertThreadCanChange(threadId: string) {
    const thread = ctx.threads.get(threadId)
    if (!thread) throw new Error(`thread not found: ${threadId}`)
    if (thread.parentThreadId) throw new Error("A sub-agent uses its parent thread's workspace")
    if (
      db
        .prepare(
          `SELECT 1 FROM runs r JOIN threads t ON t.id = r.thread_id
       WHERE (t.id = ? OR t.parent_thread_id = ?)
       AND r.status IN ('queued', 'running', 'waiting-approval', 'waiting-input') LIMIT 1`,
        )
        .get(threadId, threadId)
    )
      throw new Error("Wait for the active run to finish before changing worktrees")
    const active = activeRow(ctx, threadId)
    if (active && removing.has(resolve(active.path)))
      throw new Error("The worktree is being removed")
    return { thread, active }
  }

  async function createForThread(threadId: string): Promise<Worktree> {
    const { thread, active } = assertThreadCanChange(threadId)
    if (active) {
      requireCheckout(ctx, active)
      return toWorktree(active)
    }
    const previous = db
      .prepare(
        `SELECT branch FROM worktrees WHERE thread_id = ? ORDER BY created_at DESC, rowid DESC LIMIT 1`,
      )
      .get(threadId) as { branch: string | null } | undefined
    const prepared = await prepare(
      thread.projectId,
      previous?.branch ?? `pigcode/${threadId.slice(-8)}`,
    )
    let worktree: Worktree
    try {
      // 等 Git 准备期间，这个会话也可能已接到新的 run。
      assertThreadCanChange(threadId)
      worktree = db.transaction(() => prepared.persist(threadId))()
    } catch (error) {
      await prepared.rollback()
      throw error
    }
    closeThreadTerminals(ctx, threadId)
    return worktree
  }

  async function removeCheckout(
    projectId: string,
    row: WorktreeRow,
    threadId?: string,
    requireAccess?: () => void,
  ) {
    requireAccess?.()
    if (row.external) throw new Error("Remove external worktrees with Git")
    const path = resolve(row.path)
    if (removing.has(path)) throw new Error("The worktree is being removed")
    if (bindingCount(path, threadId) > 0) throw new Error("The worktree is still used by a session")
    removing.add(path)
    try {
      const { root } = await repositoryLocation(scopeCwd(ctx, { projectId }))
      // 只清理这一条 Git 记录，保留分支。Git 会拒绝删除有未提交改动的目录。
      if ((await gitWorktrees(root)).some((checkout) => checkout.path === path)) {
        if (checkoutExists(path)) {
          // Git 的普通移除也会删除忽略文件，例如本机配置和 .worktreeinclude 复制的文件。
          const ignored = await runWorktreeGit(path, [
            "ls-files",
            "--others",
            "--ignored",
            "--exclude-standard",
            "--directory",
            "-z",
          ])
          if (ignored) throw new Error("Move or remove ignored files before removing this worktree")
        }
        requireAccess?.()
        await runWorktreeGit(root, ["worktree", "remove", "--", path])
      } else requireAccess?.()
      db.transaction(() => {
        if (threadId) bind(ctx, threadId, null)
        db.prepare(`UPDATE worktrees SET status = 'deleted', removed_at = ? WHERE id = ?`).run(
          new Date().toISOString(),
          row.id,
        )
      })()
      if (threadId) closeThreadTerminals(ctx, threadId)
    } finally {
      removing.delete(path)
    }
  }

  const service: WorktreesService = {
    async list(threadId) {
      const active = effectiveRow(ctx, threadId)
      const rows = db
        .prepare(
          `SELECT id, path, branch, external, cwd FROM worktrees
         WHERE (thread_id = ? OR id = ?) AND status <> 'deleted' ORDER BY created_at, rowid`,
        )
        .all(threadId, active?.id ?? null) as WorktreeRow[]
      return {
        worktrees: rows
          .filter((row) => checkoutExists(row.path, row.cwd ?? row.path))
          .map(toWorktree),
        activePath: active?.path ?? null,
        ...(active && (active.external || bindingCount(active.path, threadId) > 0)
          ? { canRemoveActive: false as const }
          : {}),
      }
    },
    create(threadId) {
      const pending = creating.get(threadId)
      if (pending) return pending
      const creation = createForThread(threadId).finally(() => creating.delete(threadId))
      creating.set(threadId, creation)
      return creation
    },
    prepare: (projectId, threadId, start) =>
      prepare(projectId, `pigcode/${threadId.slice(-8)}`, start),
    async prepareExisting(projectId, worktreeId) {
      const checkout = (await catalog(projectId)).find((item) => item.id === worktreeId)
      if (!checkout) throw new Error(`worktree not found: ${worktreeId}`)
      return (threadId) => {
        requireCheckout(ctx, checkout)
        if (checkout.external) {
          db.prepare(
            `INSERT INTO worktrees (id, project_id, path, branch, cwd, status, external, created_at)
             VALUES (?, ?, ?, ?, ?, 'active', 1, ?) ON CONFLICT(id) DO NOTHING`,
          ).run(
            checkout.id,
            projectId,
            checkout.path,
            checkout.branch,
            checkout.cwd,
            new Date().toISOString(),
          )
        }
        const row = db
          .prepare(`SELECT id FROM worktrees WHERE id = ? AND status <> 'deleted'`)
          .get(worktreeId)
        if (!row) throw new Error(`worktree not found: ${worktreeId}`)
        bind(ctx, threadId, worktreeId)
      }
    },
    async switch(threadId, path) {
      if (creating.has(threadId)) throw new Error("A worktree is being created")
      const { thread, active } = assertThreadCanChange(threadId)
      const rows = db
        .prepare(
          `SELECT id, path, branch, external, cwd FROM worktrees
         WHERE project_id = ? AND status <> 'deleted'`,
        )
        .all(thread.projectId) as WorktreeRow[]
      const target = rows.find((row) => resolve(row.path) === resolve(path))
      if (!target) throw new Error(`worktree not found: ${path}`)
      requireCheckout(ctx, target)
      if (target.id !== active?.id) {
        bind(ctx, threadId, target.id)
        closeThreadTerminals(ctx, threadId)
      }
      return toWorktree(target)
    },
    useProjectDirectory(threadId) {
      if (creating.has(threadId)) throw new Error("A worktree is being created")
      const { active } = assertThreadCanChange(threadId)
      if (!active) return
      bind(ctx, threadId, null)
      closeThreadTerminals(ctx, threadId)
    },
    async remove(threadId) {
      if (creating.has(threadId)) throw new Error("A worktree is being created")
      const { thread, active } = assertThreadCanChange(threadId)
      if (!active) throw new Error(`worktree not found: ${threadId}`)
      await removeCheckout(thread.projectId, active, threadId)
    },
    activePath: (threadId) => effectiveRow(ctx, threadId)?.path ?? null,
    async listProject(projectId) {
      return (await catalog(projectId)).map(({ id, path, branch, external, threadCount }) => ({
        id,
        path,
        branch,
        external,
        threadCount,
      }))
    },
    async createProject(projectId, start, requireAccess) {
      requireAccess?.()
      const prepared = await prepare(projectId, `pigcode/${randomUUID().slice(-8)}`, start)
      try {
        requireAccess?.()
        return { ...prepared.persist(), external: false, threadCount: 0 }
      } catch (error) {
        await prepared.rollback()
        throw error
      }
    },
    async removeProjectWorktree(projectId, worktreeId, requireAccess) {
      const row = db
        .prepare(
          `SELECT id, path, branch, external, cwd FROM worktrees
         WHERE id = ? AND project_id = ? AND status <> 'deleted'`,
        )
        .get(worktreeId, projectId) as WorktreeRow | undefined
      if (!row) throw new Error(`worktree not found: ${worktreeId}`)
      await removeCheckout(projectId, row, undefined, requireAccess)
    },
    isRemoving: (path) => removing.has(resolve(path)),
  }
  ctx.provide("worktrees", service)
}

apply.inject = inject

/** 文件、Git、终端与 Agent 都使用同一份会话工作目录。 */
export type WorkspaceScope = string | { projectId: string }

export function scopeCwd(ctx: Context, scope: WorkspaceScope): string {
  if (typeof scope === "string") return threadCwd(ctx, scope)
  const project = ctx.projects.list().find((item) => item.id === scope.projectId)
  if (!project) throw new Error(`project not found: ${scope.projectId}`)
  return project.rootPath
}

export function threadCwd(ctx: Context, threadId: string): string {
  const thread = ctx.threads.get(threadId)
  if (!thread) throw new Error(`thread not found: ${threadId}`)
  const checkout = effectiveRow(ctx, threadId)
  if (checkout) return requireCheckout(ctx, checkout)
  const project = ctx.projects.get(thread.projectId)
  if (!project) throw new Error(`project not found: ${thread.projectId}`)
  return project.rootPath
}

function bind(ctx: Context, threadId: string, worktreeId: string | null) {
  ctx.storage.db
    .prepare(`UPDATE threads SET worktree_id = ? WHERE id = ?`)
    .run(worktreeId, threadId)
}

function activeRow(ctx: Context, threadId: string): WorktreeRow | undefined {
  return ctx.storage.db
    .prepare(
      `SELECT w.id, w.path, w.branch, w.external, w.cwd FROM worktrees w
     JOIN threads t ON t.worktree_id = w.id WHERE t.id = ?`,
    )
    .get(threadId) as WorktreeRow | undefined
}

function effectiveRow(ctx: Context, threadId: string): WorktreeRow | undefined {
  const parent = ctx.threads.get(threadId)?.parentThreadId
  return activeRow(ctx, threadId) ?? (parent ? activeRow(ctx, parent) : undefined)
}

function requireCheckout(
  ctx: Context,
  { path, cwd }: { path: string; cwd: string | null },
): string {
  if (ctx.get("worktrees")?.isRemoving(path)) throw new Error("The worktree is being removed")
  const directory = cwd ?? path
  if (!checkoutExists(path, directory))
    throw new Error(`Worktree directory is missing: ${directory}`)
  return directory
}

function closeThreadTerminals(ctx: Context, threadId: string): void {
  const terminal = ctx.get("terminal")
  terminal?.closeThread(threadId)
  if (terminal) {
    for (const child of ctx.threads.children(threadId)) terminal.closeThread(child.id)
  }
}

function toWorktree({ id, path, branch }: WorktreeRow): Worktree {
  return { id, path, branch }
}
