/**
 * Electron Main 远程主机离线只读侧栏快照存储（`<profileDir>/remote-host-snapshots.json`）：
 * 为离线或旧版远程主机提供有界（最多 64 个项目、256 条主会话）且原子落盘的侧栏目录快照。
 */
import { chmodSync, existsSync, readFileSync } from "node:fs"
import { join } from "node:path"
import {
  mobileHostSnapshotResultSchema,
  mobileSidebarLabelLimit,
  type MobileHostSnapshotResult,
  type MobileThreadSummary,
  type Project,
  type Thread,
} from "@pigcode/contracts"
import { writeFileAtomicSync } from "@pigcode/host/services/atomic-write"

export const MAX_SNAPSHOT_PROJECTS = 64
export const MAX_SNAPSHOT_THREADS = 256

export type MobileProjectSummary = MobileHostSnapshotResult["projects"][number]

export interface RemoteHostSnapshotInput {
  projects: readonly MobileProjectSummary[]
  threads: readonly MobileThreadSummary[]
  syncedAt: number
}

interface StoredHostSnapshot {
  projects: MobileProjectSummary[]
  threads: MobileThreadSummary[]
  syncedAt: number | null
}

interface RemoteHostSnapshotsFile {
  version: 1
  snapshots: Record<string, StoredHostSnapshot>
}

const SNAPSHOTS_FILE = "remote-host-snapshots.json"

function createEmptySnapshotsMap(): Record<string, StoredHostSnapshot> {
  return Object.create(null) as Record<string, StoredHostSnapshot>
}

function emptyFile(): RemoteHostSnapshotsFile {
  return {
    version: 1,
    snapshots: createEmptySnapshotsMap(),
  }
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value)
}

function clampSidebarLabel(text: string): string {
  if (text.length <= mobileSidebarLabelLimit) return text
  const prefix = text.slice(0, mobileSidebarLabelLimit - 1).replace(/[\uD800-\uDBFF]$/, "")
  return `${prefix}…`
}

function parseTimestamp(value: string): number {
  const ms = Date.parse(value)
  return Number.isFinite(ms) ? ms : Number.NEGATIVE_INFINITY
}

function compareThreadUpdatedDesc(a: MobileThreadSummary, b: MobileThreadSummary): number {
  const aMs = parseTimestamp(a.updatedAt)
  const bMs = parseTimestamp(b.updatedAt)
  if (aMs === bMs) return 0
  return bMs - aMs
}

function cloneThreadSummary(thread: MobileThreadSummary): MobileThreadSummary {
  return {
    ...thread,
    ...(thread.readTarget ? { readTarget: { ...thread.readTarget } } : {}),
    ...(thread.manualUnread ? { manualUnread: { ...thread.manualUnread } } : {}),
  }
}

function normalizeSnapshotEntry(data: {
  projects: readonly MobileProjectSummary[]
  threads: readonly MobileThreadSummary[]
  syncedAt: number | null
}): StoredHostSnapshot {
  const projects: MobileProjectSummary[] = data.projects
    .slice(0, MAX_SNAPSHOT_PROJECTS)
    .map((project) => ({
      id: project.id,
      name: clampSidebarLabel(project.name),
    }))
  const retainedProjectIds = new Set(projects.map((project) => project.id))
  const threads: MobileThreadSummary[] = data.threads
    .filter((thread) => retainedProjectIds.has(thread.projectId))
    .sort(compareThreadUpdatedDesc)
    .slice(0, MAX_SNAPSHOT_THREADS)
    .map((thread) => ({
      ...cloneThreadSummary(thread),
      title: clampSidebarLabel(thread.title),
      ...(thread.agentName !== undefined ? { agentName: clampSidebarLabel(thread.agentName) } : {}),
    }))
  return { projects, threads, syncedAt: data.syncedAt }
}

function parseSnapshotsFile(raw: unknown): RemoteHostSnapshotsFile {
  if (!isPlainObject(raw) || raw.version !== 1 || !isPlainObject(raw.snapshots)) {
    return emptyFile()
  }
  const snapshots = createEmptySnapshotsMap()
  for (const [hostId, entry] of Object.entries(raw.snapshots)) {
    if (!isPlainObject(entry) || Object.hasOwn(entry, "hostId")) {
      return emptyFile()
    }
    const parsed = mobileHostSnapshotResultSchema.safeParse({ ...entry, hostId })
    if (!parsed.success) {
      return emptyFile()
    }
    snapshots[parsed.data.hostId] = normalizeSnapshotEntry(parsed.data)
  }
  return { version: 1, snapshots }
}

function readSnapshotsFile(filePath: string): RemoteHostSnapshotsFile {
  if (!existsSync(filePath)) return emptyFile()
  try {
    const raw = JSON.parse(readFileSync(filePath, "utf8")) as unknown
    return parseSnapshotsFile(raw)
  } catch {
    return emptyFile()
  }
}

/** 将桌面端 `project.list` 与 `thread.list` 结果映射为手机侧栏快照载荷（过滤子代理会话并安全截断标签）。 */
export function buildSnapshotFromDesktopLists(
  projects: readonly Project[],
  threads: readonly Thread[],
  syncedAt: number,
): {
  projects: MobileProjectSummary[]
  threads: MobileThreadSummary[]
  syncedAt: number
} {
  return {
    projects: projects.map((project) => ({
      id: project.id,
      name: clampSidebarLabel(project.name),
    })),
    threads: threads
      .filter((thread) => !thread.parentThreadId)
      .map((thread) => ({
        id: thread.id,
        projectId: thread.projectId,
        title: clampSidebarLabel(thread.title),
        updatedAt: thread.updatedAt,
        archived: thread.archivedAt !== null,
        pinned: thread.pinned === true,
        status: thread.status ?? "idle",
        unread: thread.unread ?? false,
        ...(thread.readTarget ? { readTarget: { ...thread.readTarget } } : {}),
        ...(thread.manualUnread ? { manualUnread: { ...thread.manualUnread } } : {}),
      })),
    syncedAt,
  }
}

export class RemoteHostSnapshotStore {
  private readonly filePath: string
  private data: RemoteHostSnapshotsFile

  constructor(profileDir: string) {
    this.filePath = join(profileDir, SNAPSHOTS_FILE)
    this.data = readSnapshotsFile(this.filePath)
  }

  private persist(nextData: RemoteHostSnapshotsFile): void {
    writeFileAtomicSync(this.filePath, `${JSON.stringify(nextData, null, 2)}\n`)
    try {
      chmodSync(this.filePath, 0o600)
    } catch {
      // Windows does not support POSIX mode bits in chmodSync
    }
  }

  get(hostId: string): MobileHostSnapshotResult {
    const entry = Object.hasOwn(this.data.snapshots, hostId)
      ? this.data.snapshots[hostId]
      : undefined
    if (!entry) {
      return {
        hostId,
        projects: [],
        threads: [],
        syncedAt: null,
      }
    }
    return {
      hostId,
      projects: entry.projects.map((project) => ({ ...project })),
      threads: entry.threads.map((thread) => cloneThreadSummary(thread)),
      syncedAt: entry.syncedAt,
    }
  }

  save(hostId: string, data: RemoteHostSnapshotInput): MobileHostSnapshotResult {
    const normalized = normalizeSnapshotEntry(data)
    const validated = mobileHostSnapshotResultSchema.parse({
      hostId,
      ...normalized,
    })

    const nextSnapshots = Object.assign(createEmptySnapshotsMap(), this.data.snapshots)
    nextSnapshots[validated.hostId] = {
      projects: validated.projects,
      threads: validated.threads,
      syncedAt: validated.syncedAt,
    }
    const nextData: RemoteHostSnapshotsFile = { version: 1, snapshots: nextSnapshots }
    this.persist(nextData)
    this.data = nextData
    return this.get(validated.hostId)
  }

  remove(hostId: string): boolean {
    if (!Object.hasOwn(this.data.snapshots, hostId)) return false
    const nextSnapshots = Object.assign(createEmptySnapshotsMap(), this.data.snapshots)
    delete nextSnapshots[hostId]
    const nextData: RemoteHostSnapshotsFile = { version: 1, snapshots: nextSnapshots }
    this.persist(nextData)
    this.data = nextData
    return true
  }
}
