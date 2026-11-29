/** 工作区侧栏的项目优先跨主机归并、拖拽判定与顶部固定导航组件。 */
import type { DragEvent } from "react"
import { HOST_LOCAL_ID, type HostSummary, type Project, type Thread } from "@pigcode/contracts"
import { ListRow, formatShortcut, useLocale } from "@pigcode/ui-primitives"
import { Icon } from "./icon"
import { PROJECT_DRAG_TYPE } from "./sidebar-rows"

/** 拖到项目的上半截放在它前面，下半截放在它后面。 */
export function dropPlace(event: DragEvent<HTMLElement>): "before" | "after" {
  const box = event.currentTarget.getBoundingClientRect()
  return event.clientY > box.top + box.height / 2 ? "after" : "before"
}

export interface ProjectDropState {
  id: string
  place: "before" | "after"
}

/** 生成项目行拖拽放置所需的 DOM 属性与处理器。 */
export function projectDropTargetProps(
  projectId: string,
  drop: ProjectDropState | null,
  dragging: string | null,
  setDrop: (
    next: ProjectDropState | null | ((cur: ProjectDropState | null) => ProjectDropState | null),
  ) => void,
  setDragging: (next: string | null) => void,
  reorder: (id: string, targetId: string, place: "before" | "after") => void,
) {
  return {
    "data-drop": drop?.id === projectId ? drop.place : undefined,
    "data-dragging": dragging === projectId ? "" : undefined,
    onDragOver: (event: DragEvent<HTMLDivElement>) => {
      if (!event.dataTransfer.types.includes(PROJECT_DRAG_TYPE)) return
      event.preventDefault()
      event.dataTransfer.dropEffect = "move"
      const place = dropPlace(event)
      if (drop?.id !== projectId || drop.place !== place) setDrop({ id: projectId, place })
    },
    onDragLeave: (event: DragEvent<HTMLDivElement>) => {
      if (event.currentTarget.contains(event.relatedTarget as Node | null)) return
      setDrop((current) => (current?.id === projectId ? null : current))
    },
    onDrop: (event: DragEvent<HTMLDivElement>) => {
      const id = event.dataTransfer.getData(PROJECT_DRAG_TYPE)
      if (!id) return
      event.preventDefault()
      reorder(id, projectId, dropPlace(event))
      setDrop(null)
      setDragging(null)
    },
  }
}

/** 工作区侧栏顶部固定导航：只保留新会话与定时任务。 */
export function WorkspaceSidebarHead({
  activeNav,
  onNewThread,
  onOpenSchedules,
}: {
  activeNav?: "schedules" | undefined
  onNewThread: () => void
  onOpenSchedules?: (() => void) | undefined
}) {
  const { t } = useLocale()
  return (
    <div className="side-head">
      <nav className="side-actions" aria-label={t("nav.projects")}>
        <ListRow
          render={<button type="button" />}
          className="nav-item new-thread-btn"
          aria-label={t("nav.newThread")}
          onClick={onNewThread}
          leading={<Icon name="compose" />}
          title={t("nav.newThread")}
          meta={<kbd className="nav-kbd">{formatShortcut("Mod+n")}</kbd>}
        />
        {onOpenSchedules ? (
          <ListRow
            render={<button type="button" />}
            className="nav-item"
            selected={activeNav === "schedules"}
            aria-current={activeNav === "schedules" ? "page" : undefined}
            onClick={onOpenSchedules}
            leading={<Icon name="clock" />}
            title={t("settings.schedules")}
          />
        ) : null}
      </nav>
    </div>
  )
}

export interface CollapsedMixedWorkspace {
  projects: Project[]
  threads: Thread[]
  hostsByProjectId: Record<string, HostSummary[]>
  membersByProjectId: Record<string, Project[]>
}

/**
 * Orca 式项目优先归并：同名逻辑项目合并成侧栏里的单个项目行，其下直接挂载该逻辑项目在各主机的全部工作区会话。
 * 代表项目优先取本机（其次首个在线主机），原始会话 ID 与 hostOfThread 映射保持不变。
 */
export function collapseMixedProjects(
  projects: readonly Project[],
  threads: readonly Thread[],
  hostOfProject?: Readonly<Record<string, HostSummary>>,
): CollapsedMixedWorkspace {
  interface Group {
    rep: Project
    repHost: HostSummary | undefined
    members: Project[]
    hosts: HostSummary[]
  }
  const byKey = new Map<string, Group>()
  const ordered: Group[] = []

  for (const project of projects) {
    const key = project.name.trim().toLowerCase() || project.id
    const host = hostOfProject?.[project.id]
    const existing = byKey.get(key)
    if (!existing) {
      const group: Group = {
        rep: project,
        repHost: host,
        members: [project],
        hosts: host ? [host] : [],
      }
      byKey.set(key, group)
      ordered.push(group)
      continue
    }
    existing.members.push(project)
    if (host && !existing.hosts.some((item) => item.id === host.id)) {
      existing.hosts.push(host)
    }
    const curLocal = existing.repHost?.id === HOST_LOCAL_ID
    const nextLocal = host?.id === HOST_LOCAL_ID
    const curOnline = existing.repHost?.status === "connected"
    const nextOnline = host?.status === "connected"
    if (nextLocal || (!curLocal && !curOnline && nextOnline)) {
      existing.rep = project
      existing.repHost = host
    }
  }

  const canonical = new Map<string, string>()
  const hostsByProjectId: Record<string, HostSummary[]> = {}
  const membersByProjectId: Record<string, Project[]> = {}
  const mergedProjects: Project[] = []
  for (const group of ordered) {
    mergedProjects.push(group.rep)
    hostsByProjectId[group.rep.id] = group.hosts
    membersByProjectId[group.rep.id] = group.members
    for (const member of group.members) canonical.set(member.id, group.rep.id)
  }

  const mergedThreads = threads.map((thread) => {
    const target = canonical.get(thread.projectId)
    return target && target !== thread.projectId ? { ...thread, projectId: target } : thread
  })

  return { projects: mergedProjects, threads: mergedThreads, hostsByProjectId, membersByProjectId }
}
