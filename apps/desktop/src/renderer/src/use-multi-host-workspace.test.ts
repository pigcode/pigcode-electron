/** 验证多主机工作区逻辑项目的跨主机重命名与移除行为。 */
import { HOST_LOCAL_ID, type HostSummary, type Project } from "@pigcode/contracts"
import { AppStore, Connection, HostPool } from "@pigcode/client-runtime"
import { describe, expect, it, vi } from "vitest"
import { buildHostWorkspaceHandlers } from "./use-multi-host-workspace"

const NAS_SUMMARY: HostSummary = {
  id: "nas-1",
  name: "Home Linux NAS",
  hostKey: "N".repeat(43),
  kind: "headless",
  badgeColor: "green",
  status: "connected",
  channel: "lan",
  latencyMs: 12,
  lanAddresses: ["ws://127.0.0.1:39001/ws"],
  relayAddress: null,
  lastConnectedAt: 2000,
  lastError: null,
}

function project(id: string, name: string, rootPath: string): Project {
  return { id, name, rootPath, createdAt: "2026-11-28T00:00:00.000Z" }
}

function fakeConnection(responses: Record<string, (params: Record<string, unknown>) => unknown>) {
  const call = vi.fn(
    async (method: string, params: Record<string, unknown>) => responses[method]?.(params) ?? {},
  )
  return {
    call,
    connection: {
      call,
      attach: vi.fn(),
      detach: vi.fn(),
      onScheduleRunChange: () => () => undefined,
      onPluginsChanged: () => () => undefined,
    } as unknown as Connection,
  }
}

describe("buildHostWorkspaceHandlers", () => {
  it("renames and removes all connected host bindings of a merged logical project together", async () => {
    const localStore = new AppStore()
    const localProject = project("p-local", "pigcode", "/Users/dev/pigcode")
    localStore.update({ status: "connected", projects: [localProject], activeProjectId: "p-local" })
    const localRpc = fakeConnection({
      "project.rename": (params) => ({
        ...localProject,
        id: String(params.projectId),
        name: String(params.name),
      }),
      "project.remove": () => ({ ok: true }),
    })

    const pool = new HostPool({
      localConnection: localRpc.connection,
      localStore,
    })
    pool.syncRemoteHosts([NAS_SUMMARY], { defaultTargetHostId: HOST_LOCAL_ID })

    const remoteSlot = pool.slot("nas-1")
    const remoteProject = project("p-remote", "Pigcode", "/srv/code/pigcode")
    remoteSlot.store.update({
      status: "connected",
      projects: [remoteProject],
      activeProjectId: "p-remote",
    })
    const remoteCall = vi
      .spyOn(remoteSlot.connection, "call")
      .mockImplementation(async (method, params) => {
        const input = (params ?? {}) as Record<string, unknown>
        if (method === "project.rename") {
          return { ...remoteProject, id: String(input.projectId), name: String(input.name) }
        }
        return { ok: true }
      })

    const hosts = pool.listHosts()
    const hostOfProject = {
      "p-local": hosts.find((h) => h.id === HOST_LOCAL_ID)!,
      "p-remote": hosts.find((h) => h.id === "nas-1")!,
    }
    const handlers = buildHostWorkspaceHandlers({
      pool,
      hosts,
      activeSlot: pool.slot(HOST_LOCAL_ID),
      hostOfProject,
      hostOfThread: {},
      onSelectHost: vi.fn(),
      onSlotError: () => vi.fn(),
      routeNextThread: vi.fn(),
    })

    handlers.onRenameProject("p-local", "pigcode-v2")
    await vi.waitFor(() => {
      expect(localRpc.call).toHaveBeenCalledWith("project.rename", {
        projectId: "p-local",
        name: "pigcode-v2",
      })
      expect(remoteCall).toHaveBeenCalledWith("project.rename", {
        projectId: "p-remote",
        name: "pigcode-v2",
      })
    })
    expect(localStore.getSnapshot().projects[0]?.name).toBe("pigcode-v2")
    expect(remoteSlot.store.getSnapshot().projects[0]?.name).toBe("pigcode-v2")

    handlers.onRemoveProject("p-local")
    await vi.waitFor(() => {
      expect(localRpc.call).toHaveBeenCalledWith("project.remove", { projectId: "p-local" })
      expect(remoteCall).toHaveBeenCalledWith("project.remove", { projectId: "p-remote" })
    })
    expect(localStore.getSnapshot().projects).toHaveLength(0)
    expect(remoteSlot.store.getSnapshot().projects).toHaveLength(0)
  })
})
