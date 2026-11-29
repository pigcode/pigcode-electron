/** 定时任务页容器：聚合所有主机的定时任务，新建时与新会话一致支持跨主机逻辑项目与行内运行主机切换。 */
import { useCallback, useEffect, useMemo, useState } from "react"
import { HOST_LOCAL_ID, type HostSummary } from "@pigcode/contracts"
import {
  HostPool,
  groupLogicalProjects,
  useAppStore,
  useContributions,
  useHostPool,
  type Connection,
} from "@pigcode/client-runtime"
import { useLocale, type HostPickerOption } from "@pigcode/ui-primitives"
import {
  SchedulesPage,
  type RunNowResult,
  type ScheduleComposerSources,
  type ScheduleRunsPage,
  type ScheduleWorkspaceControlsProps,
  type UpdateScheduleInput,
} from "@pigcode/ui-settings"
import type { CoreDeps } from "./app"
import { useAgents, useDefaultInstanceId, useModelCatalog } from "./agents"
import { listAgentCommands } from "./agent-commands"
import { DraftWorkspaceControls } from "./draft-workspace-controls"
import { threadOptions } from "./thread-options"
import { useDraftBranches } from "./use-draft-branches"
import { projectFilePaths } from "./workspace-actions"

function ScheduledWorkspace({
  connection,
  projectId,
  worktree,
  onWorktree,
  disabled,
}: ScheduleWorkspaceControlsProps & { connection: Connection }) {
  const git = useDraftBranches(connection, projectId)
  return (
    <DraftWorkspaceControls
      branches={git.branches}
      worktree={worktree ?? null}
      disabled={disabled}
      onOpenBranches={() => void git.refresh()}
      onWorktree={onWorktree}
    />
  )
}

/** 定时任务页容器；支持多主机混排聚合展示与新建/编辑时自动切换到任务归属主机。 */
export function SchedulesContainer({
  deps,
  hostPool,
  preferredHostId,
  onOpenThread,
  onAddHost,
  onAddProjectOnHost,
}: {
  deps: CoreDeps
  hostPool?: HostPool | undefined
  preferredHostId?: string | undefined
  onOpenThread: (threadId: string, hostId?: string) => void
  onAddHost?: (() => void) | undefined
  onAddProjectOnHost?: ((hostId: string, projectName?: string) => void) | undefined
}) {
  const { t } = useLocale()
  const fallbackPool = useMemo(
    () => new HostPool({ localConnection: deps.connection, localStore: deps.store }),
    [deps.connection, deps.store],
  )
  const pool = hostPool ?? fallbackPool
  const poolSnap = useHostPool(pool)
  const [pickedHostId, setPickedHostId] = useState<string>(() =>
    pool.resolveTargetHostId(preferredHostId),
  )
  const [pickedLogicalKey, setPickedLogicalKey] = useState<string | null>(null)
  const rawCreateHostId = pool.resolveTargetHostId(pickedHostId)
  const [editingScheduleId, setEditingScheduleId] = useState<string | null>(null)
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [historyRevision, setHistoryRevision] = useState(0)

  const logicalProjects = useMemo(
    () => groupLogicalProjects(pool.mixedProjects()),
    [pool, poolSnap.revision],
  )
  const activeGroup = useMemo(() => {
    if (pickedLogicalKey) {
      const matched = logicalProjects.find((group) => group.key === pickedLogicalKey)
      if (matched) return matched
    }
    const slotActiveId = pool.slot(rawCreateHostId).store.getSnapshot().activeProjectId
    if (slotActiveId) {
      const matched = logicalProjects.find(
        (group) => group.bindings[rawCreateHostId]?.project.id === slotActiveId,
      )
      if (matched) return matched
    }
    return (
      logicalProjects.find((group) => Boolean(group.bindings[rawCreateHostId])) ??
      logicalProjects[0]
    )
  }, [logicalProjects, pickedLogicalKey, pool, rawCreateHostId, poolSnap.revision])

  // 确保新建定时任务的目标主机与当前选中项目绑定一致，避免把某主机的项目 ID 发往另一台主机。
  const createHostId = useMemo(() => {
    if (!activeGroup) return rawCreateHostId
    if (activeGroup.bindings[rawCreateHostId]) return rawCreateHostId
    return activeGroup.primary.host.id
  }, [activeGroup, rawCreateHostId])

  const mixed = useMemo(() => pool.mixedSchedules(), [pool, poolSnap.revision])
  const schedules = useMemo(() => mixed.map((entry) => entry.schedule), [mixed])
  const scheduleHosts = useMemo<Record<string, HostSummary>>(() => {
    const out: Record<string, HostSummary> = {}
    for (const entry of mixed) out[entry.schedule.id] = entry.host
    return out
  }, [mixed])

  const ownerHost = editingScheduleId ? scheduleHosts[editingScheduleId] : undefined
  const activeEditorHostId = ownerHost?.id ?? createHostId
  const activeSlot = pool.slot(activeEditorHostId)
  const connection = activeSlot.connection
  const state = useAppStore(activeSlot.store)
  const connected = state.status === "connected"
  const agents = useAgents(connection, state.agentRevision, connected)
  const defaultInstanceId = useDefaultInstanceId(connection, state.agentRevision, connected)
  const { catalog, load } = useModelCatalog(connection, state.agentRevision, connected)
  const addProject = useContributions("command").find((command) => command.id === "add-project")
  const listFiles = useCallback(
    (projectId: string) => projectFilePaths(connection, projectId),
    [connection],
  )
  const mentions = useCallback(
    (projectId: string | null, threadId: string | null) =>
      threadOptions(state.threads, state.projects, threadId, projectId),
    [state.threads, state.projects],
  )
  const loadCommands = useCallback<NonNullable<ScheduleComposerSources["loadCommands"]>>(
    (id, scope, refreshFlag) => listAgentCommands(connection, id, scope, refreshFlag),
    [connection],
  )

  const refresh = useCallback(async (): Promise<void> => {
    setLoading(true)
    setError(null)
    try {
      const onlineIds = pool
        .listHosts()
        .filter((h) => h.status === "connected")
        .map((h) => h.id)
      await Promise.all(onlineIds.map((id) => pool.refreshHostSchedules(id)))
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : String(cause))
    } finally {
      setLoading(false)
    }
  }, [pool])

  useEffect(() => {
    void refresh()
  }, [refresh, poolSnap.hosts.length])

  useEffect(
    () =>
      connection.onScheduleRunChange(() => {
        void pool.refreshHostSchedules(activeEditorHostId)
        setHistoryRevision((current) => current + 1)
      }),
    [connection, pool, activeEditorHostId],
  )

  const loadRuns = useCallback(
    (id: string, offset: number, limit: number) => {
      const ownerId = scheduleHosts[id]?.id ?? activeEditorHostId
      return pool.slot(ownerId).connection.call("schedule.runs", {
        id,
        offset,
        limit,
      }) as Promise<ScheduleRunsPage>
    },
    [pool, scheduleHosts, activeEditorHostId],
  )

  async function mutateOn<T>(
    targetId: string,
    action: (conn: Connection) => Promise<T>,
  ): Promise<T> {
    const slot = pool.slot(targetId)
    const result = await action(slot.connection)
    await pool.refreshHostSchedules(slot.id)
    return result
  }

  const selectableProjects = useMemo(() => {
    if (editingScheduleId || logicalProjects.length === 0) return state.projects
    return logicalProjects.map(
      (group) => group.bindings[createHostId]?.project ?? group.primary.project,
    )
  }, [editingScheduleId, logicalProjects, state.projects, createHostId])

  const preferredProjectId = useMemo(() => {
    if (editingScheduleId) return state.activeProjectId
    return activeGroup?.bindings[createHostId]?.project.id ?? state.activeProjectId
  }, [editingScheduleId, activeGroup, createHostId, state.activeProjectId])

  const hostOptions = useMemo<HostPickerOption[] | undefined>(() => {
    if (editingScheduleId || poolSnap.hosts.length === 0 || !activeGroup) return undefined
    return poolSnap.hosts.map((host) => {
      const binding = activeGroup.bindings[host.id]
      const offline = host.status !== "connected"
      if (binding) {
        const channelMeta =
          host.id === HOST_LOCAL_ID
            ? t("hosts.localTag")
            : t(`settings.remoteHosts.channel.${host.channel}`)
        return {
          host,
          ready: !offline,
          detail: binding.project.rootPath,
          meta: offline ? t("hosts.offlineBadge") : channelMeta,
          disabled: offline,
        }
      }
      if (!offline && onAddProjectOnHost) {
        return {
          host,
          ready: false,
          meta: t("hosts.setupProjectDir"),
          onAction: () => onAddProjectOnHost(host.id, activeGroup.name),
        }
      }
      return {
        host,
        ready: false,
        meta: t("hosts.offlineBadge"),
        disabled: true,
      }
    })
  }, [editingScheduleId, poolSnap.hosts, activeGroup, onAddProjectOnHost, t])

  function handleSelectProject(projectId: string): void {
    const targetGroup = logicalProjects.find((group) =>
      Object.values(group.bindings).some((binding) => binding.project.id === projectId),
    )
    if (!targetGroup) return
    setPickedLogicalKey(targetGroup.key)
    if (!targetGroup.bindings[createHostId]) {
      setPickedHostId(targetGroup.primary.host.id)
    }
  }

  function handleSelectHost(nextHostId: string): void {
    setPickedHostId(nextHostId)
    if (activeGroup && !activeGroup.bindings[nextHostId]) {
      setPickedLogicalKey(null)
    }
  }

  return (
    <SchedulesPage
      schedules={schedules}
      projects={selectableProjects}
      preferredProjectId={preferredProjectId}
      onSelectProject={handleSelectProject}
      hosts={poolSnap.hosts}
      hostOptions={hostOptions}
      targetHostId={createHostId}
      onTargetHostChange={handleSelectHost}
      onAddHost={onAddHost}
      scheduleHosts={scheduleHosts}
      onEditingScheduleChange={(editing) => setEditingScheduleId(editing?.id ?? null)}
      agentOptions={{ agents, catalog, onLoadModels: load, defaultInstanceId }}
      composerSources={{
        listFiles,
        threadOptions: mentions,
        loadCommands,
        workspaceControls: (props) => (
          <ScheduledWorkspace
            key={`${activeEditorHostId}:${props.projectId}`}
            connection={connection}
            {...props}
          />
        ),
      }}
      onAddProject={
        onAddProjectOnHost
          ? () => onAddProjectOnHost(createHostId)
          : addProject
            ? () => void addProject.run()
            : undefined
      }
      historyRevision={historyRevision}
      threads={state.threads}
      loading={loading}
      error={error}
      onRefresh={() => void refresh()}
      onCreate={(input) => mutateOn(createHostId, (conn) => conn.call("schedule.create", input))}
      onUpdate={(id: string, patch: UpdateScheduleInput) =>
        mutateOn(scheduleHosts[id]?.id ?? activeEditorHostId, (conn) =>
          conn.call("schedule.update", { id, ...patch }),
        )
      }
      onDelete={(id) =>
        mutateOn(scheduleHosts[id]?.id ?? HOST_LOCAL_ID, (conn) =>
          conn.call("schedule.delete", { id }),
        )
      }
      onRunNow={(id) =>
        mutateOn(
          scheduleHosts[id]?.id ?? activeEditorHostId,
          (conn) => conn.call("schedule.runNow", { id }) as Promise<RunNowResult>,
        )
      }
      onLoadRuns={loadRuns}
      onDeleteRun={(runId) => connection.call("schedule.deleteRun", { id: runId })}
      onOpenThread={(threadId) => onOpenThread(threadId, activeEditorHostId)}
    />
  )
}
