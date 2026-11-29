/** 新会话输入框上方的分支与 worktree 控件。 */
import { useEffect, useRef, useState } from "react"
import { Check, ChevronDown, GitBranch, GitBranchPlus, Search } from "lucide-react"
import type { GitBranches, WorktreeStart } from "@pigcode/contracts"
import {
  Autocomplete,
  Button,
  Dialog,
  Field,
  Input,
  Popover,
  Switch,
  toHostError,
  useLocale,
} from "@pigcode/ui-primitives"
import type { Connection } from "@pigcode/client-runtime"
import type { DraftWorktree } from "./new-thread-draft"
import { ProjectWorktreeMenu } from "./project-worktree-menu"

interface BranchControls {
  branches: GitBranches | null
  disabled: boolean
  onOpenBranches: () => void
  onSwitchBranch?: (branch: string) => void
  onCreateBranch?: (branch: string) => Promise<unknown>
}

type Props = BranchControls &
  (
    | {
        connection: Connection
        projectId: string
        branchErrorId?: string | undefined
        worktree: DraftWorktree
        onWorktree: (worktree: DraftWorktree) => void
      }
    | {
        connection?: never
        projectId?: never
        worktree: WorktreeStart | null
        onWorktree: (worktree: WorktreeStart | null) => void
      }
  )

export function DraftWorkspaceControls(props: Props) {
  const { t } = useLocale()
  const [creating, setCreating] = useState(false)
  const { branches, worktree: target, disabled } = props
  const existing = target && "worktreeId" in target
  const worktree = existing ? null : target

  if (!branches) return null

  return (
    <>
      <span className="draft-workspace-divider" aria-hidden="true" />
      {props.connection ? (
        <ProjectWorktreeMenu
          connection={props.connection}
          projectId={props.projectId}
          branches={branches}
          value={target}
          disabled={disabled}
          onChange={props.onWorktree}
        />
      ) : null}
      {!existing && (worktree || props.onSwitchBranch) ? (
        <BranchPicker
          {...props}
          worktree={worktree}
          branches={branches}
          onCreate={!worktree && props.onCreateBranch ? () => setCreating(true) : undefined}
        />
      ) : null}
      {props.connection && worktree ? (
        <Input
          className="draft-worktree-branch"
          size="md"
          aria-label={t("newThread.worktree.branch")}
          aria-invalid={props.branchErrorId ? true : undefined}
          aria-describedby={props.branchErrorId}
          placeholder={t("newThread.worktree.branch")}
          spellCheck={false}
          value={worktree.branch ?? ""}
          maxLength={240}
          disabled={disabled}
          onChange={(event) => props.onWorktree({ ...worktree, branch: event.target.value })}
        />
      ) : null}
      {!props.connection ? (
        <label className="draft-worktree">
          <span>{t("worktree.label")}</span>
          <Switch
            checked={worktree !== null}
            disabled={
              disabled ||
              (!worktree &&
                !branches.head &&
                !branches.localBranches.length &&
                !branches.remoteBranches.length)
            }
            onCheckedChange={(checked) => props.onWorktree(checked ? {} : null)}
          />
        </label>
      ) : null}
      {creating && props.onCreateBranch ? (
        <CreateBranchDialog onSave={props.onCreateBranch} onClose={() => setCreating(false)} />
      ) : null}
    </>
  )
}

const CURRENT_HEAD = "HEAD"

function BranchPicker({
  branches,
  worktree,
  disabled,
  onOpenBranches,
  onSwitchBranch,
  onWorktree,
  onCreate,
}: Pick<BranchControls, "disabled" | "onOpenBranches" | "onSwitchBranch"> & {
  onWorktree: (worktree: WorktreeStart) => void
  worktree: WorktreeStart | null
  branches: GitBranches
  onCreate?: (() => void) | undefined
}) {
  const { t } = useLocale()
  const [open, setOpen] = useState(false)
  const [query, setQuery] = useState("")
  const input = useRef<HTMLInputElement>(null)
  const list = useRef<HTMLDivElement>(null)
  const detached = t("newThread.branch.detached")
  const currentLabel =
    branches.currentBranch ??
    (branches.head ? `${detached} · ${branches.head.slice(0, 7)}` : detached)
  const selected = worktree
    ? (worktree.baseRef ?? CURRENT_HEAD)
    : `refs/heads/${branches.currentBranch ?? ""}`
  const headLabel = t("newThread.branch.head").replace("{branch}", currentLabel)
  const labelOf = (ref: string) =>
    ref === CURRENT_HEAD ? headLabel : ref.replace(/^refs\/(heads|remotes)\//, "")
  const commit = worktree && /^[a-f0-9]{7,64}$/i.test(query.trim()) ? query.trim() : null
  const localBranches = [...branches.localBranches].sort(
    (left, right) =>
      Number(right === branches.currentBranch) - Number(left === branches.currentBranch),
  )
  const groups = [
    ...(commit ? [{ label: t("newThread.branch.commit"), items: [commit] }] : []),
    ...(worktree && branches.head ? [{ label: "", items: [CURRENT_HEAD] }] : []),
    {
      label: worktree ? t("newThread.branch.local") : "",
      items: localBranches.map((name) => `refs/heads/${name}`),
    },
    ...(worktree
      ? [
          {
            label: t("newThread.branch.remote"),
            items: branches.remoteBranches.map((name) => `refs/remotes/${name}`),
          },
        ]
      : []),
  ].filter((group) => group.items.length > 0)
  const label = worktree?.baseRef
    ? worktree.baseRef === CURRENT_HEAD
      ? currentLabel
      : labelOf(worktree.baseRef)
    : worktree && !branches.head
      ? t("newThread.branch.pickBase")
      : currentLabel
  const action = t(worktree ? "newThread.branch.base" : "newThread.branch.switch")
  const search = t(worktree ? "newThread.branch.searchBase" : "newThread.branch.search")

  useEffect(() => {
    if (open)
      list.current?.querySelector('[aria-current="true"]')?.scrollIntoView({ block: "nearest" })
  }, [open, selected])

  function pick(ref: string) {
    setOpen(false)
    if (worktree) onWorktree({ ...worktree, baseRef: ref })
    else if (ref !== selected) onSwitchBranch?.(labelOf(ref))
  }

  return (
    <Popover.Root
      open={open}
      onOpenChange={(next) => {
        setOpen(next)
        setQuery("")
        if (next) onOpenBranches()
      }}
    >
      <Popover.Trigger
        className="chip-btn draft-branch"
        aria-label={`${action} · ${label}`}
        title={label}
        disabled={disabled}
      >
        <GitBranch className="ic" aria-hidden="true" />
        <span className="truncate draft-branch-label">{label}</span>
        <ChevronDown className="ic chip-caret" aria-hidden="true" />
      </Popover.Trigger>
      <Popover.Portal>
        <Popover.Positioner side="top" align="start" sideOffset={8}>
          <Popover.Popup className="draft-branch-menu" initialFocus={input}>
            {open ? (
              <Autocomplete.Root inline open items={groups} itemToStringValue={labelOf}>
                <div className="draft-branch-search">
                  <Autocomplete.InputGroup
                    className="search-field"
                    data-size="lg"
                    data-variant="plain"
                  >
                    <Search className="ic search-field-icon" aria-hidden="true" />
                    <Autocomplete.Input
                      ref={input}
                      type="search"
                      aria-label={search}
                      placeholder={search}
                      spellCheck={false}
                      onChange={(event) => setQuery(event.target.value)}
                    />
                  </Autocomplete.InputGroup>
                </div>
                <Autocomplete.List ref={list} className="draft-branch-list" aria-label={action}>
                  {(group: (typeof groups)[number]) => (
                    <Autocomplete.Group key={group.items[0]} items={group.items}>
                      {group.label ? (
                        <Autocomplete.GroupLabel className="draft-branch-group">
                          {group.label}
                        </Autocomplete.GroupLabel>
                      ) : null}
                      <Autocomplete.Collection>
                        {(ref: string) => (
                          <Autocomplete.Item
                            key={ref}
                            className="draft-branch-option"
                            value={ref}
                            aria-current={selected === ref}
                            aria-label={labelOf(ref)}
                            onClick={() => pick(ref)}
                          >
                            <span className="draft-branch-check" aria-hidden="true">
                              {selected === ref ? <Check className="ic ic-sm" /> : null}
                            </span>
                            <span className="grow truncate draft-branch-name" title={labelOf(ref)}>
                              {labelOf(ref)}
                            </span>
                            {ref === `refs/heads/${branches.currentBranch}` ? (
                              <span className="draft-branch-current">
                                {t("newThread.branch.current")}
                              </span>
                            ) : null}
                          </Autocomplete.Item>
                        )}
                      </Autocomplete.Collection>
                    </Autocomplete.Group>
                  )}
                </Autocomplete.List>
                <Autocomplete.Empty className="draft-branch-empty">
                  {t("newThread.branch.empty")}
                </Autocomplete.Empty>
              </Autocomplete.Root>
            ) : null}
            {worktree ? (
              <p className="draft-branch-note">{t("newThread.worktree.baseHint")}</p>
            ) : onCreate ? (
              <div className="draft-branch-footer">
                <Button
                  type="button"
                  size="lg"
                  variant="ghost"
                  className="draft-branch-create"
                  onClick={() => {
                    setOpen(false)
                    onCreate()
                  }}
                >
                  <GitBranchPlus className="ic" aria-hidden="true" />
                  {t("newThread.branch.create")}
                </Button>
              </div>
            ) : null}
          </Popover.Popup>
        </Popover.Positioner>
      </Popover.Portal>
    </Popover.Root>
  )
}

function CreateBranchDialog({
  onSave,
  onClose,
}: {
  onSave: (name: string) => Promise<unknown>
  onClose: () => void
}) {
  const { t } = useLocale()
  const input = useRef<HTMLInputElement>(null)
  const [name, setName] = useState("")
  const [error, setError] = useState<string | null>(null)
  const [saving, setSaving] = useState(false)
  const action = t("newThread.branch.create")

  async function save() {
    const value = name.trim()
    if (saving || !value) return
    setSaving(true)
    setError(null)
    try {
      await onSave(value)
      onClose()
    } catch (cause) {
      const failure = toHostError(cause)
      setError(
        failure.code === "GIT_INVALID_BRANCH_NAME"
          ? t("hostError.GIT_INVALID_BRANCH_NAME")
          : failure.message,
      )
      setSaving(false)
    }
  }

  return (
    <Dialog.Root
      open
      onOpenChange={(open) => {
        if (!open && !saving) onClose()
      }}
    >
      <Dialog.Content
        title={action}
        description={t("newThread.branch.createHint")}
        closeLabel={t("common.close")}
        closeDisabled={saving}
        initialFocus={input}
      >
        <form
          onSubmit={(event) => {
            event.preventDefault()
            void save()
          }}
        >
          <Dialog.Body>
            <Field.Root invalid={error !== null}>
              <Field.Label>{t("newThread.branch.name")}</Field.Label>
              <Input
                size="xl"
                ref={input}
                value={name}
                spellCheck={false}
                maxLength={240}
                placeholder={t("newThread.branch.namePlaceholder")}
                disabled={saving}
                onChange={(event) => {
                  setName(event.target.value)
                  setError(null)
                }}
              />
              <Field.Error role="alert" match={error !== null}>
                {error}
              </Field.Error>
            </Field.Root>
          </Dialog.Body>
          <Dialog.Footer>
            <Button size="lg" type="button" variant="ghost" onClick={onClose} disabled={saving}>
              {t("common.cancel")}
            </Button>
            <Button size="lg" type="submit" variant="primary" disabled={saving || !name.trim()}>
              {action}
            </Button>
          </Dialog.Footer>
        </form>
      </Dialog.Content>
    </Dialog.Root>
  )
}
