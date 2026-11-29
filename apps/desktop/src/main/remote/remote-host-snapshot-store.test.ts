/** 验证 RemoteHostSnapshotStore（含落盘加载有界化与孤儿过滤）、buildSnapshotFromDesktopLists 与 RemoteHostStore localBadgeColor。 */
import { mkdtempSync, rmSync, statSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import {
  mobileHostSnapshotResultSchema,
  mobileSidebarLabelLimit,
  type HostBadgeColor,
  type MobileThreadSummary,
  type Project,
  type Thread,
} from "@pigcode/contracts"
import { mobileTestCipher } from "@pigcode/host/rpc/mobile-test-fixture"
import { afterEach, describe, expect, it } from "vitest"
import {
  MAX_SNAPSHOT_PROJECTS,
  MAX_SNAPSHOT_THREADS,
  RemoteHostSnapshotStore,
  buildSnapshotFromDesktopLists,
  type MobileProjectSummary,
} from "./remote-host-snapshot-store"
import { RemoteHostStore } from "./remote-host-store"

const cleanupDirs: string[] = []

afterEach(() => {
  while (cleanupDirs.length > 0) rmSync(cleanupDirs.pop()!, { recursive: true, force: true })
})

function makeProfileDir(): string {
  const dir = mkdtempSync(join(tmpdir(), "pigcode-remote-snapshot-"))
  cleanupDirs.push(dir)
  return dir
}

const makeProject = (id: string, name = `Project ${id}`): MobileProjectSummary => ({ id, name })

function makeThread(
  id: string,
  projectId: string,
  overrides: Partial<MobileThreadSummary> = {},
): MobileThreadSummary {
  return {
    id,
    projectId,
    title: `Thread ${id}`,
    updatedAt: "2026-11-29T10:00:00.000Z",
    archived: false,
    pinned: false,
    status: "idle",
    unread: false,
    ...overrides,
  }
}

const makeDesktopProject = (id: string, name = `Desktop Project ${id}`): Project => ({
  id,
  rootPath: `/repo/${id}`,
  name,
  createdAt: "2026-11-29T09:00:00.000Z",
})

function makeDesktopThread(id: string, projectId: string, overrides: Partial<Thread> = {}): Thread {
  return {
    id,
    projectId,
    title: `Desktop Thread ${id}`,
    defaultAgentId: "claude",
    defaultInstanceId: null,
    lastAgentId: "claude",
    lastInstanceId: null,
    lastModelId: "claude-sonnet",
    permissionMode: "default",
    createdAt: "2026-11-29T09:00:00.000Z",
    updatedAt: "2026-11-29T10:00:00.000Z",
    archivedAt: null,
    lastRunId: null,
    parentThreadId: null,
    ...overrides,
  }
}

function makeOversizedDataset() {
  const projects = Array.from({ length: 70 }, (_, idx) => makeProject(`p-${idx}`))
  // 包含被淘汰项目（p-64..p-69）的孤儿线程、未知项目线程、两条并列最新线程及 270 条有效线程
  const threads: MobileThreadSummary[] = [
    ...Array.from({ length: 6 }, (_, i) =>
      makeThread(`orphan-${64 + i}`, `p-${64 + i}`, { updatedAt: "2026-11-30T23:59:59.000Z" }),
    ),
    makeThread("orphan-unknown", "p-unknown", { updatedAt: "2026-11-30T23:59:59.000Z" }),
    makeThread("tie-first", "p-0", { updatedAt: "2026-11-30T12:00:00.000Z" }),
    makeThread("tie-second", "p-1", { updatedAt: "2026-11-30T12:00:00.000Z" }),
  ]
  const baseMs = Date.parse("2026-11-29T00:00:00.000Z")
  for (let i = 0; i < 270; i += 1) {
    threads.push(
      makeThread(`t-${i}`, `p-${i % MAX_SNAPSHOT_PROJECTS}`, {
        updatedAt: new Date(baseMs + i * 1_000).toISOString(),
      }),
    )
  }
  return { projects, threads }
}

describe("RemoteHostSnapshotStore", () => {
  it("returns empty default snapshot when missing and persists across reloads", () => {
    const dir = makeProfileDir()
    const store = new RemoteHostSnapshotStore(dir)

    const empty = (hostId: string) => ({ hostId, projects: [], threads: [], syncedAt: null })
    expect(store.get("host-1")).toEqual(empty("host-1"))
    // 防御原型链键名误命中
    expect(store.get("toString")).toEqual(empty("toString"))

    const thread = makeThread("t1", "p1", {
      title: "Refactor bridge",
      pinned: true,
      unread: true,
      status: "completed",
      readTarget: { runId: "run-1", revision: 2 },
    })
    const saved = store.save("host-1", {
      projects: [makeProject("p1", "Pigcode")],
      threads: [thread],
      syncedAt: 1_764_400_000_000,
    })

    expect(mobileHostSnapshotResultSchema.parse(saved)).toEqual(saved)
    // 外部修改返回值不应污染内部缓存
    saved.projects[0]!.name = "Mutated"
    expect(store.get("host-1").projects[0]!.name).toBe("Pigcode")

    if (process.platform !== "win32") {
      expect(statSync(join(dir, "remote-host-snapshots.json")).mode & 0o777).toBe(0o600)
    }

    expect(new RemoteHostSnapshotStore(dir).get("host-1")).toEqual({
      hostId: "host-1",
      projects: [{ id: "p1", name: "Pigcode" }],
      threads: [thread],
      syncedAt: 1_764_400_000_000,
    })
  })

  it("enforces 64-project and 256-thread bounds, drops orphaned threads, and sorts newest first stably on save", () => {
    const dir = makeProfileDir()
    const store = new RemoteHostSnapshotStore(dir)
    const { projects, threads } = makeOversizedDataset()

    const saved = store.save("host-bounded", { projects, threads, syncedAt: 1_764_400_000_123 })
    expect(saved.projects).toHaveLength(MAX_SNAPSHOT_PROJECTS)
    expect(saved.projects[0]!.id).toBe("p-0")
    expect(saved.projects[MAX_SNAPSHOT_PROJECTS - 1]!.id).toBe("p-63")
    expect(saved.threads).toHaveLength(MAX_SNAPSHOT_THREADS)
    expect(saved.threads.some((t) => t.id.startsWith("orphan-"))).toBe(false)
    expect(saved.threads.slice(0, 4).map((t) => t.id)).toEqual([
      "tie-first",
      "tie-second",
      "t-269",
      "t-268",
    ])
    expect(saved.threads[MAX_SNAPSHOT_THREADS - 1]!.id).toBe("t-16")
  })

  it("bounds oversized projects/threads and drops orphaned threads when loading from disk", () => {
    const dir = makeProfileDir()
    const { projects, threads } = makeOversizedDataset()

    writeFileSync(
      join(dir, "remote-host-snapshots.json"),
      JSON.stringify({
        version: 1,
        snapshots: {
          "host-disk": { projects, threads, syncedAt: 1_764_400_000_456 },
        },
      }),
      "utf8",
    )

    const loaded = new RemoteHostSnapshotStore(dir).get("host-disk")
    expect(loaded.syncedAt).toBe(1_764_400_000_456)
    expect(loaded.projects).toHaveLength(MAX_SNAPSHOT_PROJECTS)
    expect(loaded.projects[MAX_SNAPSHOT_PROJECTS - 1]!.id).toBe("p-63")
    expect(loaded.threads).toHaveLength(MAX_SNAPSHOT_THREADS)
    expect(loaded.threads.some((t) => t.id.startsWith("orphan-"))).toBe(false)
    expect(loaded.threads.slice(0, 4).map((t) => t.id)).toEqual([
      "tie-first",
      "tie-second",
      "t-269",
      "t-268",
    ])
    expect(loaded.threads[MAX_SNAPSHOT_THREADS - 1]!.id).toBe("t-16")
  })

  it("truncates overlong labels safely without splitting UTF-16 surrogate pairs", () => {
    const dir = makeProfileDir()
    const store = new RemoteHostSnapshotStore(dir)
    const exact512WithEmoji = `${"a".repeat(mobileSidebarLabelLimit - 2)}😀`
    const boundarySplit = `${"a".repeat(mobileSidebarLabelLimit - 2)}😀tail`
    const allEmojis = "😀".repeat(300)

    const saved = store.save("host-emoji", {
      projects: [makeProject("p-exact", exact512WithEmoji), makeProject("p-split", boundarySplit)],
      threads: [makeThread("t-emoji", "p-split", { title: allEmojis, agentName: boundarySplit })],
      syncedAt: 1_764_400_000_500,
    })

    expect(saved.projects[0]!.name).toBe(exact512WithEmoji)
    for (const label of [
      saved.projects[1]!.name,
      saved.threads[0]!.title,
      saved.threads[0]!.agentName!,
    ]) {
      expect(label.length).toBeLessThanOrEqual(mobileSidebarLabelLimit)
      expect(label.length).toBeGreaterThan(0)
      expect(/[\uD800-\uDBFF]$/.test(label)).toBe(false)
      for (let i = 0; i < label.length; i += 1) {
        const code = label.charCodeAt(i)
        if (code >= 0xd800 && code <= 0xdbff) {
          const next = label.charCodeAt(i + 1)
          expect(next >= 0xdc00 && next <= 0xdfff).toBe(true)
        }
      }
    }
  })

  it("removes snapshots cleanly and recovers from corrupted or invalid JSON files", () => {
    const dir = makeProfileDir()
    const store = new RemoteHostSnapshotStore(dir)
    store.save("h1", {
      projects: [makeProject("p1")],
      threads: [makeThread("t1", "p1")],
      syncedAt: 100,
    })
    store.save("h2", { projects: [makeProject("p2")], threads: [], syncedAt: 200 })

    expect(store.remove("missing")).toBe(false)
    expect(store.remove("h1")).toBe(true)
    expect(store.get("h1").syncedAt).toBeNull()
    expect(store.get("h2").projects).toHaveLength(1)

    const reloaded = new RemoteHostSnapshotStore(dir)
    expect(reloaded.get("h1").syncedAt).toBeNull()
    expect(reloaded.get("h2").projects).toHaveLength(1)

    const filePath = join(dir, "remote-host-snapshots.json")
    writeFileSync(filePath, "{corrupted json", "utf8")
    expect(new RemoteHostSnapshotStore(dir).get("h2")).toEqual({
      hostId: "h2",
      projects: [],
      threads: [],
      syncedAt: null,
    })

    writeFileSync(
      filePath,
      JSON.stringify({
        version: 1,
        snapshots: { h2: { projects: "not-array", threads: [], syncedAt: 123 } },
      }),
      "utf8",
    )
    expect(new RemoteHostSnapshotStore(dir).get("h2").syncedAt).toBeNull()
  })
})

describe("buildSnapshotFromDesktopLists", () => {
  it("excludes subagent threads, maps archive/pin/status/unread fields, and clamps labels", () => {
    const longTitle = `${"x".repeat(mobileSidebarLabelLimit - 2)}🚀extra`
    const built = buildSnapshotFromDesktopLists(
      [makeDesktopProject("p1", longTitle)],
      [
        makeDesktopThread("t-main-null", "p1", {
          title: longTitle,
          archivedAt: "2026-11-29T11:00:00.000Z",
          pinned: true,
          status: "waiting-approval",
          unread: true,
          parentThreadId: null,
          readTarget: { runId: "r1", revision: 1 },
          manualUnread: { runId: "r1", revision: 2 },
        }),
        makeDesktopThread("t-main-undef", "p1", {
          parentThreadId: undefined,
          pinned: undefined,
          status: undefined,
          unread: undefined,
        }),
        makeDesktopThread("t-subagent", "p1", { parentThreadId: "t-main-null" }),
      ],
      1_764_400_000_999,
    )

    expect(built.syncedAt).toBe(1_764_400_000_999)
    expect(built.projects).toHaveLength(1)
    expect(built.projects[0]!.name.length).toBeLessThanOrEqual(mobileSidebarLabelLimit)
    expect(/[\uD800-\uDBFF]$/.test(built.projects[0]!.name)).toBe(false)
    expect(built.threads.map((t) => t.id)).toEqual(["t-main-null", "t-main-undef"])
    expect(built.threads[0]).toMatchObject({
      id: "t-main-null",
      projectId: "p1",
      archived: true,
      pinned: true,
      status: "waiting-approval",
      unread: true,
      readTarget: { runId: "r1", revision: 1 },
      manualUnread: { runId: "r1", revision: 2 },
    })
    expect(built.threads[0]!.title.length).toBeLessThanOrEqual(mobileSidebarLabelLimit)
    expect(built.threads[1]).toEqual({
      id: "t-main-undef",
      projectId: "p1",
      title: "Desktop Thread t-main-undef",
      updatedAt: "2026-11-29T10:00:00.000Z",
      archived: false,
      pinned: false,
      status: "idle",
      unread: false,
    })

    const saved = new RemoteHostSnapshotStore(makeProfileDir()).save("remote-a", built)
    expect(saved.threads).toHaveLength(2)
  })
})

describe("RemoteHostStore localBadgeColor", () => {
  it("defaults to blue, persists updates across reload, and rejects invalid colors", () => {
    const dir = makeProfileDir()
    const store = new RemoteHostStore(dir, { cipher: mobileTestCipher })
    expect(store.getLocalBadgeColor()).toBe("blue")
    expect(store.setLocalBadgeColor("violet")).toBe("violet")
    expect(store.getLocalBadgeColor()).toBe("violet")

    const reloaded = new RemoteHostStore(dir, { cipher: mobileTestCipher })
    expect(reloaded.getLocalBadgeColor()).toBe("violet")
    expect(() => reloaded.setLocalBadgeColor("invalid-color" as HostBadgeColor)).toThrow()
    expect(reloaded.getLocalBadgeColor()).toBe("violet")

    // 旧版缺少 localBadgeColor 字段的 remote-hosts.json 回退到 blue
    const legacyDir = makeProfileDir()
    writeFileSync(
      join(legacyDir, "remote-hosts.json"),
      JSON.stringify({ version: 1, defaultTargetHostId: "local", hosts: [] }),
      "utf8",
    )
    expect(new RemoteHostStore(legacyDir, { cipher: mobileTestCipher }).getLocalBadgeColor()).toBe(
      "blue",
    )
  })
})
