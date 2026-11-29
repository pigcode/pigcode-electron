import { useId, useState, type ReactNode } from "react"
import { Check, ChevronDown, GitBranch } from "lucide-react"
import type { GitBranches, ProjectWorktree } from "@pigcode/contracts"
import {
  Button,
  Dialog,
  EmptyState,
  Field,
  Input,
  ListRow,
  Select,
  Spinner,
  toHostError,
  useLocale,
} from "@pigcode/ui-primitives"

export function worktreeLabel(item: ProjectWorktree) {
  return item.branch ?? item.path.split(/[\\/]/).at(-1) ?? item.path
}

export function ProjectWorktreeDialog({
  branches,
  items,
  loading,
  error,
  unavailable,
  hostField,
  onClose,
  onCreate,
  onRemove,
}: {
  branches: GitBranches | null
  items: readonly ProjectWorktree[]
  loading: boolean
  error: string | null
  unavailable?: string | undefined
  hostField?: ((waiting: boolean) => ReactNode) | undefined
  onClose: () => void
  onCreate: (baseRef: string, branch: string) => Promise<void>
  onRemove: (worktreeId: string) => Promise<void>
}) {
  const { t } = useLocale()
  const failureId = useId()
  const [branch, setBranch] = useState("")
  const [baseChoice, setBase] = useState<string | null>(null)
  const [confirm, setConfirm] = useState<string | null>(null)
  const [waiting, setWaiting] = useState(false)
  const [failure, setFailure] = useState<string | null>(null)
  const [invalidBranch, setInvalidBranch] = useState(false)
  const base = branches
    ? (baseChoice ?? branches.defaultBaseRef ?? (branches.head ? "HEAD" : null))
    : null
  const disabled = loading || waiting
  const baseOptions = [
    ...(branches?.head
      ? [
          {
            value: "HEAD",
            label: t("newThread.branch.head").replace(
              "{branch}",
              branches.currentBranch ?? branches.head.slice(0, 7),
            ),
          },
        ]
      : []),
    ...(branches?.localBranches ?? []).map((ref) => ({ value: `refs/heads/${ref}`, label: ref })),
    ...(branches?.remoteBranches ?? []).map((ref) => ({
      value: `refs/remotes/${ref}`,
      label: ref,
    })),
  ]

  async function mutate(action: () => Promise<void>) {
    setWaiting(true)
    setFailure(null)
    setInvalidBranch(false)
    try {
      await action()
      setConfirm(null)
    } catch (cause) {
      const error = toHostError(cause)
      if (error.code === "GIT_INVALID_BRANCH_NAME") setInvalidBranch(true)
      else setFailure(error.message)
    } finally {
      setWaiting(false)
    }
  }

  return (
    <Dialog.Root
      open
      onOpenChange={(open) => {
        if (!open && !waiting) onClose()
      }}
    >
      <Dialog.Content
        className="project-worktree-dialog"
        title={t("newThread.worktree.manage")}
        closeLabel={t("common.close")}
        closeDisabled={waiting}
      >
        <form
          aria-describedby={failure ? failureId : undefined}
          onSubmit={(event) => {
            event.preventDefault()
            if (base && !disabled) {
              void mutate(async () => {
                await onCreate(base, branch.trim())
                setBranch("")
              })
            }
          }}
        >
          <Dialog.Body>
            {hostField?.(waiting)}
            {loading ? (
              <EmptyState
                size="compact"
                role="status"
                icon={<Spinner />}
                title={t("newThread.worktree.loading")}
              />
            ) : null}
            {error ? (
              <p className="error-text" role="alert">
                {error}
              </p>
            ) : null}
            {unavailable ? <EmptyState size="compact" title={unavailable} /> : null}
            {items.length ? (
              <ul className="project-worktree-list">
                {items.map((item) => {
                  const name = worktreeLabel(item)
                  const status = item.external
                    ? t("newThread.worktree.external")
                    : item.threadCount > 0
                      ? t("newThread.worktree.inUse").replace("{count}", String(item.threadCount))
                      : undefined
                  return (
                    <ListRow
                      key={item.id}
                      render={<li />}
                      leading={<GitBranch className="ic" aria-hidden="true" />}
                      title={name}
                      titleProps={{ title: name }}
                      description={
                        <span className="truncate" title={item.path}>
                          {item.path}
                        </span>
                      }
                      meta={status}
                      actions={
                        !item.external && item.threadCount === 0 ? (
                          <Button
                            type="button"
                            size="md"
                            variant={confirm === item.id ? "solidDanger" : "ghost"}
                            onClick={() => {
                              if (confirm === item.id) void mutate(() => onRemove(item.id))
                              else setConfirm(item.id)
                            }}
                            disabled={disabled}
                          >
                            {t(confirm === item.id ? "worktree.confirmRemove" : "worktree.remove")}
                          </Button>
                        ) : null
                      }
                    />
                  )
                })}
              </ul>
            ) : branches && !loading && !error ? (
              <EmptyState
                size="compact"
                icon={<GitBranch className="ic" />}
                title={t("newThread.worktree.empty")}
              />
            ) : null}
            {branches ? (
              <>
                <Field.Root>
                  <Select.Root
                    items={baseOptions}
                    value={base}
                    disabled={disabled || baseOptions.length === 0}
                    onValueChange={setBase}
                  >
                    <Select.Label className="label">{t("newThread.branch.base")}</Select.Label>
                    <Select.Trigger className="input select-trigger" data-size="lg">
                      <Select.Value
                        className="grow truncate"
                        placeholder={t("newThread.branch.pickBase")}
                      />
                      <ChevronDown className="ic ic-sm" aria-hidden="true" />
                    </Select.Trigger>
                    <Select.Portal>
                      <Select.Positioner sideOffset={6} align="start" alignItemWithTrigger={false}>
                        <Select.Popup className="choice-popup project-worktree-base-menu">
                          {baseOptions.map(({ value, label }) => (
                            <Select.Item key={value} value={value}>
                              <Select.ItemText className="grow truncate" title={label}>
                                {label}
                              </Select.ItemText>
                              <Select.ItemIndicator className="check-mark">
                                <Check className="ic ic-sm" aria-hidden="true" />
                              </Select.ItemIndicator>
                            </Select.Item>
                          ))}
                        </Select.Popup>
                      </Select.Positioner>
                    </Select.Portal>
                  </Select.Root>
                </Field.Root>
                <Field.Root invalid={invalidBranch}>
                  <Field.Label>{t("newThread.worktree.branch")}</Field.Label>
                  <Input
                    size="lg"
                    value={branch}
                    maxLength={240}
                    disabled={disabled}
                    spellCheck={false}
                    placeholder={t("newThread.branch.namePlaceholder")}
                    onChange={(event) => {
                      setBranch(event.target.value)
                      setInvalidBranch(false)
                    }}
                  />
                  <Field.Error match={invalidBranch} role="alert">
                    {t("hostError.GIT_INVALID_BRANCH_NAME")}
                  </Field.Error>
                </Field.Root>
              </>
            ) : null}
            {confirm ? <p className="hint">{t("newThread.worktree.removeHint")}</p> : null}
            {failure ? (
              <p className="error-text" role="alert" id={failureId}>
                {failure}
              </p>
            ) : null}
          </Dialog.Body>
          <Dialog.Footer>
            <Button type="button" size="lg" variant="ghost" disabled={waiting} onClick={onClose}>
              {t("common.close")}
            </Button>
            {branches ? (
              <Button type="submit" size="lg" variant="primary" disabled={disabled || !base}>
                {t(waiting && !confirm ? "newThread.worktree.creating" : "worktree.create")}
              </Button>
            ) : null}
          </Dialog.Footer>
        </form>
      </Dialog.Content>
    </Dialog.Root>
  )
}
