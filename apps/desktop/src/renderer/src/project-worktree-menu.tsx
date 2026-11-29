import { useCallback, useEffect, useRef, useState, type ReactNode } from "react"
import { Check, ChevronDown, Files, GitBranch, GitBranchPlus, Settings2 } from "lucide-react"
import type { GitBranches, ProjectWorktree } from "@pigcode/contracts"
import {
  useAppStore,
  type Connection,
  type HostPool,
  type HostSlot,
  type LogicalProjectGroup,
} from "@pigcode/client-runtime"
import { Field, HostPickerMenu, Menu, toHostError, useLocale } from "@pigcode/ui-primitives"
import type { DraftWorktree } from "./new-thread-draft"
import { ProjectWorktreeDialog, worktreeLabel } from "./project-worktree-dialog"
import { useDraftBranches } from "./use-draft-branches"

const PROJECT_DIRECTORY = ":project"
const NEW_WORKTREE = ":new"

function useProjectWorktrees(connection: Connection, projectId: string) {
  const [items, setItems] = useState<ProjectWorktree[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const request = useRef(0)

  const load = useCallback(async () => {
    const id = ++request.current
    setLoading(true)
    setError(null)
    try {
      const worktrees = (await connection.call("project.worktree.list", {
        projectId,
      })) as ProjectWorktree[]
      if (id === request.current) setItems(worktrees)
    } catch (cause) {
      if (id === request.current) setError(toHostError(cause).message)
    } finally {
      if (id === request.current) setLoading(false)
    }
  }, [connection, projectId])

  async function create(baseRef: string, branch: string): Promise<ProjectWorktree> {
    const created = (await connection.call("project.worktree.create", {
      projectId,
      baseRef,
      ...(branch ? { branch } : {}),
    })) as ProjectWorktree
    setItems((previous) => [...previous.filter(({ id }) => id !== created.id), created])
    return created
  }

  async function remove(worktreeId: string): Promise<void> {
    await connection.call("project.worktree.remove", { projectId, worktreeId })
    setItems((previous) => previous.filter(({ id }) => id !== worktreeId))
  }

  return { items, loading, error, load, create, remove }
}

interface Props {
  connection: Connection
  projectId: string
  branches: GitBranches
  value: DraftWorktree
  disabled: boolean
  onChange: (worktree: DraftWorktree) => void
}

export function ProjectWorktreeMenu({
  connection,
  projectId,
  branches,
  value,
  disabled,
  onChange,
}: Props) {
  const { t } = useLocale()
  const { items, loading, error, load, create, remove } = useProjectWorktrees(connection, projectId)
  const [managing, setManaging] = useState(false)
  const selected = value
    ? "worktreeId" in value
      ? value.worktreeId
      : NEW_WORKTREE
    : PROJECT_DIRECTORY
  const item = items.find(({ id }) => id === selected)
  const canCreate = Boolean(
    branches.head || branches.localBranches.length || branches.remoteBranches.length,
  )
  const defaultBaseRef = branches.defaultBaseRef ?? (branches.head ? "HEAD" : undefined)
  const label =
    selected === PROJECT_DIRECTORY
      ? t("worktree.root")
      : selected === NEW_WORKTREE
        ? t("worktree.create")
        : item
          ? worktreeLabel(item)
          : t("newThread.worktree.unavailable")

  return (
    <>
      <Menu.Root
        onOpenChange={(open) => {
          if (open) void load()
        }}
      >
        <Menu.Trigger
          type="button"
          className="chip-btn draft-workspace"
          aria-label={`${t("newThread.worktree.workspace")} · ${label}`}
          title={item?.path ?? label}
          disabled={disabled}
        >
          <Files className="ic" aria-hidden="true" />
          <span className="truncate">{label}</span>
          <ChevronDown className="ic chip-caret" aria-hidden="true" />
        </Menu.Trigger>
        <Menu.Portal>
          <Menu.Positioner side="top" align="start" sideOffset={6}>
            <Menu.Popup className="draft-worktree-menu">
              <Menu.RadioGroup
                value={selected}
                onValueChange={(id) =>
                  onChange(
                    id === PROJECT_DIRECTORY
                      ? null
                      : id === NEW_WORKTREE
                        ? { baseRef: defaultBaseRef }
                        : { worktreeId: id },
                  )
                }
              >
                <Menu.RadioItem value={PROJECT_DIRECTORY} closeOnClick>
                  <Files className="ic" aria-hidden="true" />
                  <span className="grow">{t("worktree.root")}</span>
                  <Selected />
                </Menu.RadioItem>
                <Menu.RadioItem value={NEW_WORKTREE} disabled={!canCreate} closeOnClick>
                  <GitBranchPlus className="ic" aria-hidden="true" />
                  <span className="grow">{t("worktree.create")}</span>
                  <Selected />
                </Menu.RadioItem>
                {items.length ? <Menu.Separator /> : null}
                {items.map((entry) => (
                  <Menu.RadioItem key={entry.id} value={entry.id} closeOnClick>
                    <GitBranch className="ic" aria-hidden="true" />
                    <span className="draft-worktree-menu-text">
                      <span className="truncate" title={worktreeLabel(entry)}>
                        {worktreeLabel(entry)}
                      </span>
                      <span className="menu-item-desc truncate" title={entry.path}>
                        {entry.path}
                      </span>
                    </span>
                    <Selected />
                  </Menu.RadioItem>
                ))}
              </Menu.RadioGroup>
              <Menu.Separator />
              <Menu.Item onClick={() => setManaging(true)}>
                <Settings2 className="ic" aria-hidden="true" />
                <span className="grow">{t("newThread.worktree.manage")}</span>
              </Menu.Item>
            </Menu.Popup>
          </Menu.Positioner>
        </Menu.Portal>
      </Menu.Root>
      {managing ? (
        <ProjectWorktreeDialog
          branches={branches}
          items={items}
          loading={loading}
          error={error}
          onClose={() => setManaging(false)}
          onCreate={async (baseRef, branch) => {
            const created = await create(baseRef, branch)
            onChange({ worktreeId: created.id })
            setManaging(false)
          }}
          onRemove={async (worktreeId) => {
            await remove(worktreeId)
            if (selected === worktreeId) onChange(null)
          }}
        />
      ) : null}
    </>
  )
}

/** 从侧栏管理项目时，选择的主机只影响这个弹窗。 */
export function ProjectWorktreeManager({
  group,
  pool,
  activeHostId,
  onClose,
}: {
  group: LogicalProjectGroup
  pool: HostPool
  activeHostId: string
  onClose: () => void
}) {
  const { t } = useLocale()
  const bindings = Object.values(group.bindings)
  const [hostId, setHostId] = useState(() =>
    group.bindings[activeHostId]?.host.status === "connected"
      ? activeHostId
      : (bindings.find(({ host }) => host.status === "connected") ?? group.primary).host.id,
  )
  const target = group.bindings[hostId] ?? group.primary
  return (
    <ProjectWorktreeTarget
      key={`${target.host.id}:${target.project.id}`}
      slot={pool.slot(target.host.id)}
      projectId={target.project.id}
      online={target.host.status === "connected"}
      onClose={onClose}
      hostField={(waiting) => (
        <Field.Root>
          <span className="label">{t("hosts.targetHost")}</span>
          <HostPickerMenu
            variant="field"
            hosts={group.hosts}
            value={target.host.id}
            options={bindings.map(({ host, project }) => ({
              host,
              detail: project.rootPath,
              disabled: host.status !== "connected",
              meta: host.status === "connected" ? undefined : t("hosts.offlineBadge"),
            }))}
            onChange={setHostId}
            disabled={waiting}
          />
          <Field.Description className="truncate" title={target.project.rootPath}>
            {target.project.rootPath}
          </Field.Description>
        </Field.Root>
      )}
    />
  )
}

function ProjectWorktreeTarget({
  slot,
  projectId,
  online,
  onClose,
  hostField,
}: {
  slot: HostSlot
  projectId: string
  online: boolean
  onClose: () => void
  hostField: (waiting: boolean) => ReactNode
}) {
  const { t } = useLocale()
  const { status, connectionRevision } = useAppStore(slot.store)
  const connected = online && status === "connected"
  const git = useDraftBranches(slot.connection, connected ? projectId : null)
  const { items, loading, error, load, create, remove } = useProjectWorktrees(
    slot.connection,
    projectId,
  )
  const branches = connected ? git.branches : null
  const hasBranches = branches !== null
  useEffect(() => {
    if (hasBranches) void load()
  }, [connectionRevision, hasBranches, load])
  const unavailable = !online
    ? t("hosts.offlineReadonlyHint")
    : connected && git.loaded && !hasBranches && !git.error
      ? t("newThread.worktree.requiresGit")
      : undefined
  return (
    <ProjectWorktreeDialog
      branches={branches}
      items={hasBranches ? items : []}
      loading={online && (!connected || (!git.loaded && !git.error) || (hasBranches && loading))}
      error={connected ? (git.error ?? (hasBranches ? error : null)) : null}
      unavailable={unavailable}
      hostField={hostField}
      onClose={onClose}
      onCreate={async (baseRef, branch) => {
        await create(baseRef, branch)
      }}
      onRemove={remove}
    />
  )
}

function Selected() {
  return (
    <Menu.RadioItemIndicator className="menu-indicator">
      <Check className="ic ic-sm check-mark" aria-hidden="true" />
    </Menu.RadioItemIndicator>
  )
}
