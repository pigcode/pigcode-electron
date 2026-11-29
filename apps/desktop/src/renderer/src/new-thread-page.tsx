import {
  DEFAULT_RUNTIME_MODE,
  HOST_LOCAL_ID,
  type AgentFeatures,
  type GitBranches,
  type HostSummary,
} from "@pigcode/contracts"
/**
 * 新会话草稿页的容器：把项目、运行主机、agent 与模型、权限接到草稿页；第一次发送时按草稿建会话，再把这条消息发出去。
 * 没发出去时文字放回输入框，不会丢。
 */
import { useCallback, useEffect, useId, useMemo, useRef, useState, type ReactNode } from "react"
import { useThreadOptions } from "./thread-options"
import {
  CONNECTION_CLOSED,
  RpcCallError,
  useAppStore,
  useContributions,
  type LogicalProjectGroup,
} from "@pigcode/client-runtime"
import { NewThreadView } from "@pigcode/ui-chat"
import {
  captureComposerDraft,
  type ComposerAgent,
  type ComposerAttachmentUploadInput,
  type ComposerCommand,
  type ComposerModelCatalog,
  type ComposerSubmitOptions,
} from "@pigcode/ui-composer"
import { HostPickerMenu, useLocale, type HostPickerOption } from "@pigcode/ui-primitives"
import { useAgentCommandsLoader } from "./agent-commands"
import { useDefaultInstanceId } from "./agents"
import type { CoreDeps } from "./chat-container"
import { DraftWorkspaceControls } from "./draft-workspace-controls"
import { submitDesktopMessage } from "./desktop-message-recovery"
import { ThreadWorkspaceDetails } from "./thread-workspace-details"
import { useDraftBranches } from "./use-draft-branches"
import { projectFilePaths } from "./workspace-actions"
import {
  NEW_THREAD_DRAFT_KEY,
  draftProjectId,
  materializeDraft,
  updateDraftOptions,
  selectDraftAgent,
  useDraftOptions,
  type DraftWorktree,
} from "./new-thread-draft"

/** 内置的「添加项目」命令；草稿页的项目菜单借它打开添加项目对话框。 */
const ADD_PROJECT_COMMAND = "add-project"

function messageOf(error: unknown): string {
  return error instanceof Error ? error.message : String(error)
}

interface NewThreadPageProps {
  deps: CoreDeps
  hosts?: readonly HostSummary[] | undefined
  activeHost?: HostSummary | undefined
  logicalProjects?: readonly LogicalProjectGroup[] | undefined
  onSelectHost?: ((hostId: string) => void) | undefined
  onSelectProjectTarget?: ((hostId: string, projectId: string) => void) | undefined
  onBindProjectOnHost?: ((hostId: string, projectName?: string) => void) | undefined
  onAddHost?: (() => void) | undefined
  agents: readonly ComposerAgent[]
  catalog: ComposerModelCatalog
  onLoadModels: (agentId: string) => void
  featuresByAgent: Readonly<Record<string, AgentFeatures>>
  commands: readonly ComposerCommand[]
  focusKey?: number | undefined
  layoutControls?: ReactNode
  onBranchChanged?: (() => void) | undefined
  /** 详情卡里的「改动」在右侧面板打开草稿项目的 Diff。 */
  onOpenDiff?: (() => void) | undefined
  /** 切过分支就变，详情卡据此重读 git 状态。 */
  checkoutRevision?: number | undefined
}

export function NewThreadPage(props: NewThreadPageProps) {
  const state = useAppStore(props.deps.store)
  const projectId = draftProjectId(state)
  const draftKey = `${props.activeHost?.id ?? HOST_LOCAL_ID}:${projectId ?? "none"}`
  return <ProjectDraft key={draftKey} {...props} projectId={projectId} />
}

function ProjectDraft({
  deps,
  hosts,
  activeHost,
  logicalProjects,
  onSelectHost,
  onSelectProjectTarget,
  onBindProjectOnHost,
  onAddHost,
  agents,
  catalog,
  onLoadModels,
  featuresByAgent,
  commands,
  focusKey,
  layoutControls,
  onBranchChanged,
  onOpenDiff,
  checkoutRevision = 0,
  projectId,
}: NewThreadPageProps & { projectId: string | null }) {
  const state = useAppStore(deps.store)
  const { locale, t } = useLocale()
  const registeredCommands = useContributions("command")
  const connected = state.status === "connected"
  const defaultInstanceId = useDefaultInstanceId(deps.connection, state.agentRevision, connected)
  const options = useDraftOptions()
  const [pending, setPending] = useState(false)
  const [worktree, setWorktree] = useState<DraftWorktree>(null)
  const [failure, setFailure] = useState<{ message: string; invalidBranch: boolean } | null>(null)
  const branchErrorId = useId()
  const [switching, setSwitching] = useState(false)
  const busy = useRef(false)
  const current = useRef(false)
  const pendingCreationId = useRef<string | null>(null)
  useEffect(() => {
    current.current = true
    return () => {
      current.current = false
    }
  }, [])
  const project = state.projects.find((item) => item.id === projectId)
  const git = useDraftBranches(deps.connection, connected ? projectId : null)
  const newWorktree = worktree && !("worktreeId" in worktree) ? worktree : null
  const needsBase = newWorktree && !newWorktree.baseRef && !git.branches?.head
  const threadChoices = useThreadOptions(state.threads, state.projects, null, projectId)

  // 选过的实例停用、删除或卸载以后退回默认实例。
  const chosenAgent = agents.find(
    (agent) => agent.id === options.instanceId && agent.agentId === options.agentId,
  )
  const chosenGone = options.instanceId !== null && agents.length > 0 && !chosenAgent
  useEffect(() => {
    if (chosenGone)
      updateDraftOptions({
        instanceId: null,
        agentId: null,
        modelId: null,
      })
  }, [chosenGone])
  const instanceId = chosenAgent?.id ?? defaultInstanceId
  const modelId = chosenAgent ? options.modelId : null
  const selectedAgent = agents.find((agent) => agent.id === instanceId)
  const selectedFeatures = selectedAgent ? featuresByAgent[selectedAgent.agentId] : undefined

  const uploadImage = useCallback(
    (input: ComposerAttachmentUploadInput) => deps.connection.uploadAttachment(input),
    [deps.connection],
  )
  const readAttachment = useCallback(
    (attachmentId: string, variant: "thumb" | "full") =>
      deps.connection.readAttachmentDataUrl({ attachmentId, variant }),
    [deps.connection],
  )
  const peekAttachment = useCallback(
    (attachmentId: string, variant: "thumb" | "full") =>
      deps.connection.peekAttachmentDataUrl({ attachmentId, variant }),
    [deps.connection],
  )

  const loadAgentCommands = useAgentCommandsLoader(
    deps.connection,
    projectId ? { projectId } : null,
  )
  const files = useMemo(
    () => (projectId ? () => projectFilePaths(deps.connection, projectId) : undefined),
    [deps.connection, projectId],
  )

  async function submit(text: string, submitOptions: ComposerSubmitOptions): Promise<void> {
    if (busy.current) return
    busy.current = true
    const restore = captureComposerDraft(NEW_THREAD_DRAFT_KEY)
    setPending(true)
    setFailure(null)
    let threadId: string | null = null
    try {
      pendingCreationId.current ??= crypto.randomUUID()
      const thread = await materializeDraft(deps.connection, deps.store, locale, {
        worktree,
        requestId: pendingCreationId.current,
        isCurrent: () => current.current,
        selection: {
          ...options,
          instanceId: chosenAgent?.id ?? null,
          agentId: chosenAgent?.agentId ?? null,
          modelId,
        },
      })
      threadId = thread.id
      pendingCreationId.current = null
      if (deps.store.getSnapshot().activeThreadId === threadId) {
        await deps.connection.openThread(threadId)
      }
      await submitDesktopMessage(
        deps.connection,
        thread.id,
        text,
        submitOptions,
        (error) => deps.store.update({ error: messageOf(error) }),
        () => restore(thread.id),
      )
    } catch (error) {
      if (!(error instanceof RpcCallError && error.code === CONNECTION_CLOSED)) {
        pendingCreationId.current = null
      }
      // 还没建成会话时放回草稿；建成了就放进新会话的输入框。
      restore(threadId ?? NEW_THREAD_DRAFT_KEY)
      if (worktree && !threadId) {
        const invalidBranch =
          newWorktree !== null &&
          error instanceof RpcCallError &&
          error.code === "GIT_INVALID_BRANCH_NAME"
        setFailure({
          invalidBranch,
          message: invalidBranch ? t("hostError.GIT_INVALID_BRANCH_NAME") : messageOf(error),
        })
      } else deps.store.update({ error: messageOf(error) })
    } finally {
      busy.current = false
      setPending(false)
    }
  }

  async function changeBranch(method: "git.switchBranch" | "git.createBranch", branch: string) {
    if (!projectId || busy.current) return
    busy.current = true
    setSwitching(true)
    try {
      const next = (await deps.connection.call(method, { projectId, branch })) as GitBranches | null
      git.accept(next)
      onBranchChanged?.()
    } catch (error) {
      void git.refresh()
      throw error
    } finally {
      busy.current = false
      setSwitching(false)
    }
  }

  const workspaceStatus =
    pending && newWorktree ? (
      <p className="draft-workspace-status" role="status">
        {t("newThread.worktree.creating")}
      </p>
    ) : failure ? (
      <div
        className="draft-workspace-status error-text"
        role="alert"
        id={failure.invalidBranch ? branchErrorId : undefined}
      >
        {!failure.invalidBranch ? <span>{t("newThread.worktree.failed")}</span> : null}
        <span>{failure.message}</span>
      </div>
    ) : git.error && !git.branches ? (
      <p className="draft-workspace-status hint" title={git.error}>
        {t("newThread.branch.loadFailed")}
      </p>
    ) : null

  const selectableProjects = useMemo(() => {
    if (!logicalProjects || logicalProjects.length === 0) return state.projects
    const hostId = activeHost?.id ?? HOST_LOCAL_ID
    return logicalProjects.map((group) => group.bindings[hostId]?.project ?? group.primary.project)
  }, [logicalProjects, state.projects, activeHost?.id])

  const currentGroup = useMemo(() => {
    if (!logicalProjects || !projectId) return undefined
    return logicalProjects.find((group) =>
      Object.values(group.bindings).some((binding) => binding.project.id === projectId),
    )
  }, [logicalProjects, projectId])

  const hostOptions = useMemo<HostPickerOption[] | undefined>(() => {
    if (!hosts || hosts.length === 0 || !currentGroup) return undefined
    return hosts.map((host) => {
      const binding = currentGroup.bindings[host.id]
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
      if (!offline && onBindProjectOnHost) {
        return {
          host,
          ready: false,
          meta: t("hosts.setupProjectDir"),
          onAction: () => onBindProjectOnHost(host.id, currentGroup.name),
        }
      }
      return {
        host,
        ready: false,
        meta: t("hosts.offlineBadge"),
        disabled: true,
      }
    })
  }, [hosts, currentGroup, onBindProjectOnHost, t])

  function handleSelectProject(id: string): void {
    const targetGroup = logicalProjects?.find((group) =>
      Object.values(group.bindings).some((binding) => binding.project.id === id),
    )
    const hostId = activeHost?.id ?? HOST_LOCAL_ID
    const onActive = targetGroup?.bindings[hostId]
    if (onActive) {
      deps.store.update({ activeProjectId: onActive.project.id })
      return
    }
    if (targetGroup && onSelectProjectTarget) {
      onSelectProjectTarget(targetGroup.primary.host.id, targetGroup.primary.project.id)
      return
    }
    deps.store.update({ activeProjectId: id })
  }

  function handleSelectHost(nextHostId: string): void {
    const binding = currentGroup?.bindings[nextHostId]
    if (binding && onSelectProjectTarget) {
      onSelectProjectTarget(nextHostId, binding.project.id)
      return
    }
    onSelectHost?.(nextHostId)
  }

  return (
    <NewThreadView
      projects={selectableProjects}
      projectId={projectId}
      onSelectProject={handleSelectProject}
      onAddProject={() =>
        void registeredCommands.find((command) => command.id === ADD_PROJECT_COMMAND)?.run()
      }
      hostControls={
        hosts && hosts.length > 0 && activeHost && onSelectHost ? (
          <div className="composer-host-select">
            <HostPickerMenu
              hosts={hosts}
              value={activeHost.id}
              options={hostOptions}
              onChange={handleSelectHost}
              onAddHost={onAddHost}
              onlineOnly
              disabled={pending || switching}
            />
          </div>
        ) : undefined
      }
      workspaceControls={
        project ? (
          <DraftWorkspaceControls
            connection={deps.connection}
            projectId={project.id}
            branchErrorId={failure?.invalidBranch ? branchErrorId : undefined}
            branches={git.branches}
            worktree={worktree}
            disabled={!connected || pending || switching}
            onOpenBranches={() => void git.refresh()}
            onSwitchBranch={(branch) =>
              void changeBranch("git.switchBranch", branch).catch((error: unknown) =>
                deps.store.update({ error: messageOf(error) }),
              )
            }
            onWorktree={(next) => {
              if (busy.current) return
              pendingCreationId.current = null
              setWorktree(next)
              setFailure(null)
            }}
            onCreateBranch={(branch) => changeBranch("git.createBranch", branch)}
          />
        ) : null
      }
      workspaceStatus={workspaceStatus}
      draftKey={NEW_THREAD_DRAFT_KEY}
      agents={agents}
      catalog={catalog}
      onLoadModels={onLoadModels}
      agentId={instanceId}
      modelId={modelId}
      onSelectModel={selectDraftAgent}
      permissionMode={options.permissionMode ?? DEFAULT_RUNTIME_MODE}
      onPermissionMode={(mode) =>
        updateDraftOptions({
          permissionMode: mode,
          instanceId,
          agentId: selectedAgent?.agentId ?? null,
        })
      }
      planMode={options.planMode ?? false}
      onPlanMode={(planMode) =>
        updateDraftOptions({ planMode, instanceId, agentId: selectedAgent?.agentId ?? null })
      }
      {...(files ? { files } : {})}
      threads={threadChoices}
      commands={commands}
      loadAgentCommands={loadAgentCommands}
      onUploadImage={uploadImage}
      readAttachment={readAttachment}
      peekAttachment={peekAttachment}
      supportsImages={selectedFeatures?.images}
      onSubmit={(text, submitOptions) => void submit(text, submitOptions)}
      pending={pending || switching || Boolean(needsBase)}
      {...(focusKey !== undefined ? { focusKey } : {})}
      details={
        project ? (
          <ThreadWorkspaceDetails
            connection={deps.connection}
            projectId={project.id}
            root={project.rootPath}
            projectRoot={project.rootPath}
            isRemote={Boolean(activeHost && activeHost.id !== "local")}
            revision={checkoutRevision}
            onOpenDiff={onOpenDiff}
          />
        ) : undefined
      }
      layoutControls={layoutControls}
    />
  )
}
