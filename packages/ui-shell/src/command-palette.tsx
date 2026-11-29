/** 命令面板：命令来自 Command 扩展点，后面接会话切换与项目。 */
import { useLayoutEffect, useMemo, useRef, useState } from "react"
import type { HostSummary, Project, Thread } from "@pigcode/contracts"
import { contributionText, useContributions } from "@pigcode/client-runtime"
import { EmptyState, ListRow, SearchField, formatShortcut, useLocale } from "@pigcode/ui-primitives"
import { Icon, hasIcon } from "./icon"
import { collapseMixedProjects } from "./workspace-sidebar-layout"

/** 命令面板中的一条可执行项。 */
export interface PaletteItem {
  id: string
  group: "actions" | "threads" | "projects"
  label: string
  /** 行尾的补充文字：会话的 Agent、项目的路径。 */
  hint?: string
  /** 命令的快捷键，显示成键帽。 */
  shortcut?: string
  icon: string
  keywords?: string
  run: () => void
}

/** 命令面板属性；会话与项目数据由调用方传入，命令来自扩展点注册表。 */
export interface CommandPaletteProps {
  open: boolean
  onClose: () => void
  threads: Thread[]
  projects: Project[]
  hostOfProject?: Readonly<Record<string, HostSummary>> | undefined
  activeThreadId: string | null
  /** 进入新会话草稿；从「项目」组选的项目作为草稿的项目。 */
  onNewThread: (projectId?: string) => void
  onOpenThread: (threadId: string) => void
}

/** 渲染居中的命令面板；↑↓ 移动，回车执行，Esc 关闭。 */
export function CommandPalette(props: CommandPaletteProps) {
  const { t } = useLocale()
  const commands = useContributions("command")
  const [query, setQuery] = useState("")
  const [active, setActive] = useState(0)
  const [wasOpen, setWasOpen] = useState(props.open)
  const inputRef = useRef<HTMLInputElement>(null)
  if (props.open !== wasOpen) {
    setWasOpen(props.open)
    if (props.open) {
      setQuery("")
      setActive(0)
    }
  }

  // available() 在每次打开面板时重新判断：它可能依赖注册表以外的状态（例如开发服务器有没有启动）。
  const actions = useMemo<PaletteItem[]>(
    () =>
      (props.open ? commands : [])
        .filter((command) => command.available?.() ?? true)
        .map((command) => ({
          id: `command-${command.id}`,
          group: "actions" as const,
          label: contributionText(t, command.title),
          // 插件给的图标名不在图标表里时用通用图标，不留空白。
          icon: command.icon && hasIcon(command.icon) ? command.icon : "spark",
          keywords: (command.keywords ?? []).join(" "),
          ...(command.shortcut ? { shortcut: formatShortcut(command.shortcut) } : {}),
          // 命令返回值不用等：面板关掉后它继续跑。
          run: () => void command.run(),
        })),
    [commands, props.open, t],
  )

  const items = useMemo<PaletteItem[]>(() => {
    // 与侧栏一致：多主机同名逻辑项目归并去重；已归档和已移除项目里的会话不列出。
    const collapsed = props.hostOfProject
      ? collapseMixedProjects(props.projects, props.threads, props.hostOfProject)
      : { projects: props.projects, threads: props.threads, membersByProjectId: undefined }
    const known = new Set(collapsed.projects.map((project) => project.id))
    const threads = collapsed.threads
      .filter((thread) => thread.archivedAt === null && known.has(thread.projectId))
      .map((thread) => ({
        id: `thread-${thread.id}`,
        group: "threads" as const,
        label: thread.title,
        hint: thread.defaultAgentId,
        icon: "chat",
        keywords: `${thread.title} ${thread.defaultAgentId}`,
        run: () => props.onOpenThread(thread.id),
      }))
    const projects = collapsed.projects.map((project) => {
      const members = collapsed.membersByProjectId?.[project.id] ?? [project]
      return {
        id: `project-${project.id}`,
        group: "projects" as const,
        label: project.name,
        ...(members.length === 1 ? { hint: project.rootPath } : {}),
        icon: "folder",
        keywords: `${project.name} ${members.map((item) => item.rootPath).join(" ")}`,
        run: () => props.onNewThread(project.id),
      }
    })
    return [...actions, ...threads, ...projects]
  }, [actions, props, t])

  const needle = query.trim().toLowerCase()
  const visible = needle
    ? items.filter((item) => `${item.label} ${item.keywords ?? ""}`.toLowerCase().includes(needle))
    : items
  const current = visible[Math.min(active, Math.max(0, visible.length - 1))]

  const keyStateRef = useRef({
    onClose: props.onClose,
    current,
    visibleLength: visible.length,
  })
  keyStateRef.current = {
    onClose: props.onClose,
    current,
    visibleLength: visible.length,
  }

  useLayoutEffect(() => {
    if (!props.open) return
    inputRef.current?.focus()
    const timer = window.setTimeout(() => inputRef.current?.focus(), 0)
    function onKeyDown(event: KeyboardEvent): void {
      const { onClose, current: selected, visibleLength } = keyStateRef.current
      if (event.key === "Escape") {
        event.preventDefault()
        onClose()
        return
      }
      if (event.key === "ArrowDown") {
        event.preventDefault()
        setActive((value) => (visibleLength === 0 ? 0 : (value + 1) % visibleLength))
        return
      }
      if (event.key === "ArrowUp") {
        event.preventDefault()
        setActive((value) =>
          visibleLength === 0 ? 0 : (value - 1 + visibleLength) % visibleLength,
        )
        return
      }
      if (event.key === "Enter" && selected) {
        event.preventDefault()
        selected.run()
        onClose()
      }
    }
    window.addEventListener("keydown", onKeyDown)
    return () => {
      window.clearTimeout(timer)
      window.removeEventListener("keydown", onKeyDown)
    }
  }, [props.open])

  if (!props.open) return null

  const groupTitles: Record<PaletteItem["group"], string> = {
    actions: t("palette.actions"),
    threads: t("palette.threads"),
    projects: t("palette.projects"),
  }
  let lastGroup: PaletteItem["group"] | null = null

  return (
    <div
      className="scrim palette-scrim"
      role="presentation"
      onMouseDown={(event) => {
        if (event.target === event.currentTarget) props.onClose()
      }}
    >
      <div
        className="popup palette"
        role="dialog"
        aria-modal="true"
        aria-label={t("palette.actions")}
      >
        <div className="palette-search">
          <SearchField
            size="lg"
            variant="plain"
            inputRef={inputRef}
            value={query}
            onValueChange={(value) => {
              setQuery(value)
              setActive(0)
            }}
            placeholder={t("palette.placeholder")}
            trailing={<kbd>esc</kbd>}
          />
        </div>
        <div className="palette-list" role="listbox" aria-label={t("palette.actions")}>
          {visible.length === 0 ? (
            <EmptyState size="compact" title={t("palette.empty")} />
          ) : (
            visible.map((item, index) => {
              const header = item.group !== lastGroup ? groupTitles[item.group] : null
              lastGroup = item.group
              return (
                <div key={item.id}>
                  {header ? <div className="palette-group">{header}</div> : null}
                  <ListRow
                    render={<button type="button" />}
                    role="option"
                    aria-selected={index === active}
                    data-highlighted={index === active ? "" : undefined}
                    className="palette-item"
                    onMouseEnter={() => setActive(index)}
                    onClick={() => {
                      item.run()
                      props.onClose()
                    }}
                    leading={
                      <span className="palette-icon">
                        <Icon name={item.icon} />
                      </span>
                    }
                    title={item.label}
                    meta={
                      item.shortcut ? (
                        <kbd aria-hidden="true">{item.shortcut}</kbd>
                      ) : item.hint ? (
                        <span className="palette-hint truncate">{item.hint}</span>
                      ) : null
                    }
                  />
                </div>
              )
            })
          )}
        </div>
        <div className="palette-foot">{t("palette.hint")}</div>
      </div>
    </div>
  )
}
