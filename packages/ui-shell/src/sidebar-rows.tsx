/** 侧栏里的项目行与会话行：右键菜单、就地改名，会话行还有状态点、时间与数字快捷键。 */
import { useRef, useState, type ReactNode } from "react"
import type { Project, Thread } from "@pigcode/contracts"
import {
  Button,
  ListRow,
  StatusDot,
  formatRelativeTime,
  nativeContextMenu,
  useLocale,
} from "@pigcode/ui-primitives"
import { Icon } from "./icon"
import { THREAD_STATUS_MESSAGE, THREAD_STATUS_TONE, type ThreadStatus } from "./thread-status"

/** 右键菜单里的一项；separated 时在它上方画分隔线。 */
export interface RowAction {
  id: string
  label: string
  run: () => void
  separated?: boolean
}

/** 改名中的行：提交新名字或放弃。 */
export interface RenameHandlers {
  onRename: (value: string) => void
  onCancel: () => void
}

/** 侧栏行复用桌面原生菜单，菜单打开时保持目标行高亮。 */
function RowMenu({ actions, children }: { actions: RowAction[]; children: ReactNode }) {
  const [open, setOpen] = useState(false)
  const popup = typeof window === "undefined" ? undefined : window.pigcodeNative?.popupMenu
  if (!popup || actions.length === 0) return children

  const onContextMenu = nativeContextMenu((point) => {
    if (open) return
    const items = actions.flatMap(({ id, label, separated }) =>
      separated ? [{ type: "separator" as const }, { id, label }] : [{ id, label }],
    )
    setOpen(true)
    void popup(items, point).then(
      (id) => {
        setOpen(false)
        actions.find((action) => action.id === id)?.run()
      },
      () => setOpen(false),
    )
  })
  return (
    <div
      className="row-menu-area"
      data-popup-open={open ? "" : undefined}
      onContextMenu={onContextMenu}
    >
      {children}
    </div>
  )
}

/** 改名输入框：回车或失焦提交，Esc 取消；没有改动或清空时等同取消。 */
function RenameInput({
  value,
  label,
  onRename,
  onCancel,
}: { value: string; label: string } & RenameHandlers) {
  const done = useRef(false)
  function finish(next: string | null): void {
    if (done.current) return
    done.current = true
    const trimmed = next?.trim() ?? ""
    if (trimmed && trimmed !== value) onRename(trimmed)
    else onCancel()
  }
  return (
    <input
      className="row-rename"
      defaultValue={value}
      autoFocus
      maxLength={120}
      aria-label={label}
      onFocus={(event) => event.currentTarget.select()}
      onKeyDown={(event) => {
        if (event.key === "Enter") {
          event.preventDefault()
          finish(event.currentTarget.value)
        } else if (event.key === "Escape") {
          event.preventDefault()
          finish(null)
        }
      }}
      onBlur={(event) => finish(event.currentTarget.value)}
    />
  )
}

/**
 * 会话的状态标记：运行中是游走的点阵（.sess-indicator），其余状态是一个彩色圆点（.sess-dot）。
 * 跑完的会话只在结果还没看时亮绿点，看过以后和空闲的一样，侧栏里不会满是绿点；失败一直是红点。
 */
export function ThreadStatusMark({
  status,
  unread = false,
}: {
  status: ThreadStatus
  unread?: boolean
}) {
  const tone =
    unread && status !== "failed"
      ? "ready"
      : status === "completed"
        ? "idle"
        : THREAD_STATUS_TONE[status]
  return (
    <StatusDot
      tone={tone}
      className={status === "running" ? "sess-indicator" : "sess-dot"}
      data-status={status}
      data-unread={unread ? "" : undefined}
    />
  )
}

/**
 * Orca 风格双层工作区会话卡：左列状态轨道对齐标题行，第一行全宽标题 + 更新时间（按住 ⌘/Ctrl 切换快捷键），
 * 第二行平铺静谧主机胶囊、Agent 标识与（按时间/状态分组时的）所属项目名。
 */
export function ThreadRow({
  thread,
  active,
  status,
  detail,
  hostBadge,
  worktree,
  offline = false,
  description,
  showTime = true,
  shortcut,
  rename,
  actions,
  onOpen,
  now,
}: {
  thread: Thread
  active: boolean
  status: ThreadStatus
  detail: ReactNode
  /** 多主机时显示的主机识别标签。 */
  hostBadge?: ReactNode | undefined
  /** 绑定独立 Git worktree 时显示的分支标识。 */
  worktree?: ReactNode | undefined
  /** 所属主机当前离线，仅只读预览缓存内容。 */
  offline?: boolean | undefined
  /** 非项目分组时显示的所属项目名。 */
  description?: ReactNode
  showTime?: boolean
  shortcut: string | null
  /** 改名中时传入；行换成输入框。 */
  rename: RenameHandlers | null
  actions: RowAction[]
  onOpen: () => void
  /** 计算相对时间用的当前时间；侧栏每分钟刷新一次。 */
  now?: number
}) {
  const { t, locale } = useLocale()
  const statusKey = THREAD_STATUS_MESSAGE[status]
  const unread = thread.unread === true
  const mark = <ThreadStatusMark status={status} unread={unread} />
  if (rename) {
    return (
      <ListRow
        className="sess is-editing"
        data-status={status}
        selected
        leading={mark}
        title={<RenameInput value={thread.title} label={t("sidebar.threadName")} {...rename} />}
      />
    )
  }
  const hasMetaRow = Boolean(hostBadge || worktree || detail || description)
  return (
    <RowMenu actions={actions}>
      <button
        type="button"
        className={active ? "list-row sess is-active" : "list-row sess"}
        data-interactive=""
        data-selected={active ? "" : undefined}
        aria-current={active ? "page" : undefined}
        data-status={status}
        data-unread={unread ? "" : undefined}
        data-archived={thread.archivedAt !== null ? "" : undefined}
        data-offline={offline ? "" : undefined}
        onClick={onOpen}
      >
        <span className="list-row-leading sess-lane">
          {mark}
          {statusKey ? <span className="sr-only">{t(statusKey)}</span> : null}
          {unread ? <span className="sr-only">{t("sidebar.status.unread")}</span> : null}
        </span>
        <span className="sess-body">
          <span className="sess-head">
            <span className="list-row-title sess-title" title={thread.title}>
              {thread.title}
            </span>
            {shortcut ? (
              <kbd className="sess-kbd">{shortcut}</kbd>
            ) : showTime ? (
              <time dateTime={thread.updatedAt}>
                {formatRelativeTime(thread.updatedAt, locale, now)}
              </time>
            ) : null}
          </span>
          {hasMetaRow ? (
            <span className="sess-meta">
              {hostBadge}
              {worktree}
              {detail}
              {description ? (
                <span className="list-row-desc sess-project">{description}</span>
              ) : null}
            </span>
          ) : null}
        </span>
      </button>
    </RowMenu>
  )
}

/** 拖动项目行时 dataTransfer 里的类型；只认这种拖动，拖进来的文件、文字不当成调整顺序。 */
export const PROJECT_DRAG_TYPE = "application/x-pigcode-project"

/**
 * 项目行：文件夹图标与名字，点击折叠或展开；悬停时右侧只出现新会话按钮（照 Cursor），查看文件、
 * 在文件管理器中打开这些都在右键菜单里；可以拖动调整顺序。
 */
export function ProjectRow({
  project,
  open,
  hostBadge,
  offline = false,
  rename,
  actions,
  onToggle,
  onNewThread,
  onDragStart,
  onDragEnd,
}: {
  project: Project
  open: boolean
  hostBadge?: ReactNode | undefined
  offline?: boolean | undefined
  rename: RenameHandlers | null
  actions: RowAction[]
  onToggle: () => void
  onNewThread: () => void
  /** 传了才能拖动。 */
  onDragStart?: (() => void) | undefined
  onDragEnd?: (() => void) | undefined
}) {
  const { t } = useLocale()
  const folder = <Icon name={open ? "folder-open" : "folder"} className="proj-folder" />
  if (rename) {
    return (
      <ListRow
        className="proj-row is-editing"
        selected
        leading={folder}
        title={<RenameInput value={project.name} label={t("sidebar.projectName")} {...rename} />}
      />
    )
  }
  return (
    <RowMenu actions={actions}>
      <ListRow
        className="proj-row"
        data-offline={offline ? "" : undefined}
        draggable={onDragStart ? true : undefined}
        onDragStart={
          onDragStart
            ? (event) => {
                event.dataTransfer.effectAllowed = "move"
                event.dataTransfer.setData(PROJECT_DRAG_TYPE, project.id)
                onDragStart()
              }
            : undefined
        }
        onDragEnd={onDragEnd}
        button={{ className: "proj", "aria-expanded": open, onClick: onToggle }}
        leading={folder}
        title={project.name}
        meta={hostBadge}
        actions={
          offline ? undefined : (
            <Button
              variant="plain"
              className="icon-btn proj-add"
              type="button"
              aria-label={t("nav.newThread")}
              title={t("nav.newThread")}
              onClick={onNewThread}
            >
              <Icon name="plus" small />
            </Button>
          )
        }
      />
    </RowMenu>
  )
}
