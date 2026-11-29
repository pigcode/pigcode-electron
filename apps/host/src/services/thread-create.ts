/** 新会话可在独立 worktree 启动。先准备 Git 目录，再同时写入会话和活动 worktree。 */
import { modesForAgent, resolveModes } from "../agents/execution-modes"
import { randomUUID } from "node:crypto"
import type { Context } from "cordis"
import type { CommandParams, Thread } from "@pigcode/contracts"
import { recordSubagentBrief } from "../agents/switching"
import { scopeCwd } from "./worktrees"
import type { PigcodeDatabase } from "../storage/database"

interface CreationReceipt {
  params: string
  threadId: string
}

const pendingCreations = new WeakMap<
  PigcodeDatabase,
  Map<string, { params: string; creation: Promise<Thread> }>
>()

export function appendThreadCreated(ctx: Context, thread: Thread): void {
  const { id, title, parentThreadId, createdAt } = thread
  ctx.sessions.append({
    threadId: id,
    runId: null,
    type: "thread.created",
    payload: { title, ...(parentThreadId ? { parentThreadId } : {}) },
    schemaVersion: 1,
    createdAt,
  })
}

export async function createThread(
  ctx: Context,
  value: CommandParams<"thread.create">,
): Promise<Thread> {
  if (!value.requestId) return createOnce(ctx, value)
  const key = `thread.create:${value.requestId}`
  const params = JSON.stringify(value)
  const db = ctx.storage.db
  const receipt = ctx.storage.receipts.get(key) as CreationReceipt | undefined
  if (receipt) {
    if (receipt.params !== params) throw new Error("Thread creation request ID is already in use")
    const thread = ctx.threads.get(receipt.threadId)
    if (!thread) throw new Error(`thread not found: ${receipt.threadId}`)
    return thread
  }
  const pending = pendingCreations.get(db) ?? new Map()
  pendingCreations.set(db, pending)
  const previous = pending.get(key)
  if (previous) {
    if (previous.params !== params) throw new Error("Thread creation request ID is already in use")
    return previous.creation
  }
  const creation = createOnce(ctx, value, (threadId) => {
    ctx.storage.receipts.insert(key, { params, threadId })
  }).finally(() => pending.delete(key))
  pending.set(key, { params, creation })
  return creation
}

async function createOnce(
  ctx: Context,
  value: CommandParams<"thread.create">,
  record?: (threadId: string) => void,
): Promise<Thread> {
  const { projectId, title, agentId, parentThreadId, worktree, worktreeId } = value
  const parent = parentThreadId ? ctx.threads.get(parentThreadId) : undefined
  const modes = resolveModes(
    modesForAgent(ctx, agentId, value.instanceId),
    {
      permissionMode: value.permissionMode ?? parent?.permissionMode,
      planMode: value.planMode ?? parent?.planMode,
    },
    agentId,
  )
  if (parentThreadId && (worktree || worktreeId))
    throw new Error("A sub-agent uses its parent thread's workspace")
  const attach = worktreeId ? await ctx.worktrees.prepareExisting(projectId, worktreeId) : null
  const id = worktree ? `th_${randomUUID()}` : undefined
  const prepared = worktree && id ? await ctx.worktrees.prepare(projectId, id, worktree) : null

  try {
    return ctx.storage.db.transaction(() => {
      if (prepared || worktreeId) scopeCwd(ctx, { projectId })
      const thread = ctx.threads.create(projectId, title, agentId, parentThreadId, {
        id,
        instanceId: value.instanceId,
        modelId: value.modelId,
        ...modes,
      })
      prepared?.persist(thread.id)
      attach?.(thread.id)
      appendThreadCreated(ctx, thread)
      if (parentThreadId) recordSubagentBrief(ctx, thread.id, parentThreadId)
      record?.(thread.id)
      return ctx.threads.get(thread.id) ?? thread
    })()
  } catch (error) {
    await prepared?.rollback()
    throw error
  }
}
