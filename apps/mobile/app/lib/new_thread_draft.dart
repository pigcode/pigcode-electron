import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pigcode_client/pigcode_client.dart';

import 'attachments/attachment_cache.dart';
import 'attachments/composer_attachment_strip.dart';
import 'attachments/composer_attachments_controller.dart';
import 'attachments/image_compressor.dart';
import 'composer/composer_catalog.dart';
import 'composer/composer_status_banner.dart';
import 'composer/composer_suggestion_panel.dart';
import 'composer/composer_tokens.dart';
import 'composer/mention_editing_controller.dart';
import 'composer/mobile_composer_card.dart';
import 'composer/model_picker_sheet.dart';
import 'composer/model_preferences.dart';
import 'host_scoped_id.dart';
import 'logical_projects.dart';
import 'manage/manage_form_widgets.dart';
import 'manage/manage_utils.dart';
import 'manage/project_worktrees.dart';
import 'mobile_glass.dart';
import 'mobile_sheet.dart';
import 'multi_computer_summary.dart';
import 'multi_host_workspace.dart';
import 'new_thread_draft_state.dart';
import 'share/share_receiver.dart';
import 'sidebar_host_widgets.dart';
import 'theme_colors.dart';
import 'timeline/timeline_tokens.dart';
import 'workspace_icon.dart';

class NewThreadDraft extends ConsumerStatefulWidget {
  const NewThreadDraft({
    super.key,
    required this.connection,
    required this.projects,
    required this.online,
    required this.onAccepted,
    this.onAcceptedScoped,
    this.onCreatedScoped,
    this.multiHost,
    this.initialHostId,
    this.fallbackHostId,
    this.threads = const [],
    this.projectId,
    this.fallbackProjectId,
    this.onProjectNameChanged,
    this.hosts = const [],
    this.onSelectHost,
    this.transfer,
    this.onBindProject,
    this.onBindProjectOnHost,
    this.onManageWorktrees,
    this.onManageWorktreesOnHost,
    this.computerKey,
    this.deviceId,
    this.leading,
    this.supportsAttachments,
    this.liveShare,
  });

  final MobileConnection? connection;
  final MultiHostWorkspaceData? multiHost;
  final String? initialHostId;
  final String? fallbackHostId;
  final String? computerKey;
  final String? deviceId;
  final String? projectId;
  final String? fallbackProjectId;
  final ValueChanged<String?>? onProjectNameChanged;
  final List<ComputerSummaryEntry> hosts;
  final void Function(ComputerSummaryEntry, DraftHostTransfer)? onSelectHost;
  final DraftHostTransfer? transfer;
  final Future<MobileManagedProject?> Function(BuildContext, String)?
  onBindProject;
  final Future<MobileManagedProject?> Function(
    BuildContext,
    String hostId,
    String projectName,
  )?
  onBindProjectOnHost;
  final Future<void> Function(BuildContext, MobileProjectSummary)?
  onManageWorktrees;
  final Future<void> Function(
    BuildContext,
    String hostId,
    MobileProjectSummary project,
  )?
  onManageWorktreesOnHost;
  final List<MobileProjectSummary> projects;
  final List<MobileThreadSummary> threads;
  final bool online;
  final ValueChanged<MobileDraftReceipt> onAccepted;
  final void Function(HostScopedId threadRef, MobileDraftReceipt receipt)?
  onAcceptedScoped;
  final ValueChanged<HostScopedId>? onCreatedScoped;
  final Widget? leading;
  final bool? supportsAttachments;
  final LiveShareInjection? liveShare;

  @override
  ConsumerState<NewThreadDraft> createState() => _NewThreadDraftState();
}

class _NewThreadDraftState extends ConsumerState<NewThreadDraft> {
  late final _entry = DraftEntry(
    widget.projectId,
    transfer: widget.transfer,
    hostId: widget.initialHostId,
    defaultHostId: widget.multiHost?.catalog.defaultTargetHostId,
    hosts: widget.multiHost?.catalog.hosts ?? const [],
  );
  final Map<String, HostScopedConnection> _scopedConnections = {};
  MobileConnection? _scopedConnectionOwner;
  String? _reportedProjectName;
  final _textController = ComposerTextEditingController();
  final _focusNode = FocusNode();
  bool _initialTextSynced = false;
  bool _initialAttachmentsSynced = false;
  bool _initialAttachmentsRestored = false;
  bool _submittingAttachments = false;
  final Map<String, bool> _rememberedAttachmentsSupportByHost = {};
  String? _handledLiveShareId;
  String? _attachmentNotice;
  late ComposerAttachmentsController _attachments;
  late String _attachmentsComputerKey;
  late String _attachmentsHostId;
  final _selectionNotifier = ValueNotifier<ComposerSelectionSnapshot>(
    const ComposerSelectionSnapshot(),
  );
  ComposerSelectionSnapshot _latestSelection =
      const ComposerSelectionSnapshot();

  DraftTarget get _target => (
    connection: widget.connection,
    computerKey: widget.computerKey ?? widget.connection!.computer.computerKey,
    deviceId: widget.deviceId ?? widget.connection!.deviceId,
    entry: _entry,
  );

  MobileConnection? _resolveHostConnection(
    MobileConnection? connection,
    String hostId,
    MobileHostDescriptor? host,
  ) {
    if (connection == null) return null;
    if (hostId == localHostId) return connection;
    if (!identical(_scopedConnectionOwner, connection)) {
      _scopedConnections.clear();
      _scopedConnectionOwner = connection;
    }
    final existing = _scopedConnections[hostId];
    if (existing != null && !existing.scope.isDisposed) {
      return existing;
    }
    final scope = hostScopeFor(connection, hostId);
    if (scope == null) return null;
    final wrapped = HostScopedConnection(
      parent: connection,
      scope: scope,
      host: host,
    );
    _scopedConnections[hostId] = wrapped;
    return wrapped;
  }

  bool _isHostOnline(String hostId) {
    if (!widget.online) return false;
    final multiHost = widget.multiHost;
    if (multiHost == null) return hostId == localHostId;
    final host = multiHost.hostOf(hostId);
    if (host == null) return hostId == localHostId;
    return host.isInteractive;
  }

  bool _supportsAttachmentsFor(String hostId, MobileConnection? link) {
    if (widget.supportsAttachments case final explicit?) return explicit;
    if (link != null) {
      final supported = connectionSupportsAttachments(link);
      _rememberedAttachmentsSupportByHost[hostId] = supported;
      return supported;
    }
    return _rememberedAttachmentsSupportByHost[hostId] ?? false;
  }

  @override
  void initState() {
    super.initState();
    _attachmentsHostId = resolveInitialDraftHostId(
      hosts: widget.multiHost?.catalog.hosts ?? const [],
      initialHostId: widget.initialHostId,
      defaultTargetHostId: widget.multiHost?.catalog.defaultTargetHostId,
    );
    final initialOnline = _isHostOnline(_attachmentsHostId);
    final initialConn = initialOnline
        ? _resolveHostConnection(
            widget.connection,
            _attachmentsHostId,
            widget.multiHost?.hostOf(_attachmentsHostId),
          )
        : null;
    if (initialConn != null) {
      _rememberedAttachmentsSupportByHost[_attachmentsHostId] =
          connectionSupportsAttachments(initialConn);
    }
    _attachmentsComputerKey = _target.computerKey;
    _attachments = _createAttachmentsController(
      _attachmentsComputerKey,
      connection: initialConn,
      online: initialOnline,
    );
  }

  ComposerAttachmentsController _createAttachmentsController(
    String computerKey, {
    required MobileConnection? connection,
    required bool online,
  }) => ComposerAttachmentsController(
    computerKey: computerKey,
    cache: ref.read(attachmentCacheProvider),
    compressor: ref.read(imageCompressorProvider),
    connection: connection,
    online: online,
    onDraftChanged: (records) {
      unawaited(
        _applyDraftEdit((current) => current.copyWith(attachments: records)),
      );
    },
  );

  @override
  void didUpdateWidget(covariant NewThreadDraft oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.connection, widget.connection)) {
      _scopedConnections.clear();
      _scopedConnectionOwner = widget.connection;
    }
    final activeOnline = _isHostOnline(_attachmentsHostId);
    final activeConn = activeOnline
        ? _resolveHostConnection(
            widget.connection,
            _attachmentsHostId,
            widget.multiHost?.hostOf(_attachmentsHostId),
          )
        : null;
    if (activeConn != null) {
      _rememberedAttachmentsSupportByHost[_attachmentsHostId] =
          connectionSupportsAttachments(activeConn);
    }
    final nextKey = _target.computerKey;
    if (nextKey != _attachmentsComputerKey) {
      _attachments.dispose();
      _attachmentsComputerKey = nextKey;
      _initialAttachmentsSynced = false;
      _initialAttachmentsRestored = false;
      _attachments = _createAttachmentsController(
        nextKey,
        connection: activeConn,
        online: activeOnline,
      );
    }
    _attachments.updateConnection(activeConn, online: activeOnline);
    _maybeApplyLiveShare();
  }

  void _maybeApplyLiveShare() {
    final share = widget.liveShare;
    if (share == null ||
        !share.forNewThread ||
        share.id == _handledLiveShareId ||
        !_initialAttachmentsRestored) {
      return;
    }
    _handledLiveShareId = share.id;
    unawaited(
      _attachments.stageSharedImages(share.paths).whenComplete(share.complete),
    );
  }

  @override
  void dispose() {
    _scopedConnections.clear();
    _attachments.dispose();
    _textController.dispose();
    _focusNode.dispose();
    _selectionNotifier.dispose();
    super.dispose();
  }

  Future<void> _pickPhotos() async {
    final remaining = _attachments.remainingSlots;
    if (remaining <= 0) {
      setState(
        () => _attachmentNotice = '每条消息最多添加 $mobileMaxMessageAttachments 张图片。',
      );
      return;
    }
    try {
      final picked = await ref
          .read(mobileImagePickerProvider)
          .pickFromGallery(limit: remaining);
      if (!mounted || picked.isEmpty) return;
      if (_attachmentNotice != null) setState(() => _attachmentNotice = null);
      await _attachments.addLocalFiles([for (final file in picked) file.path]);
    } on PlatformException {
      if (mounted) {
        setState(() => _attachmentNotice = '无法访问相册，请在系统设置中允许 Pigcode 访问照片。');
      }
    } catch (_) {
      if (mounted) {
        setState(() => _attachmentNotice = '无法打开相册，请重试。');
      }
    }
  }

  Future<void> _takePhoto() async {
    if (_attachments.remainingSlots <= 0) {
      setState(
        () => _attachmentNotice = '每条消息最多添加 $mobileMaxMessageAttachments 张图片。',
      );
      return;
    }
    try {
      final picked = await ref
          .read(mobileImagePickerProvider)
          .captureFromCamera();
      if (!mounted || picked == null) return;
      if (_attachmentNotice != null) setState(() => _attachmentNotice = null);
      await _attachments.addLocalFiles([picked.path]);
    } on PlatformException {
      if (mounted) {
        setState(() => _attachmentNotice = '无法使用相机，请在系统设置中允许 Pigcode 使用相机。');
      }
    } catch (_) {
      if (mounted) {
        setState(() => _attachmentNotice = '无法启动拍照，请重试。');
      }
    }
  }

  Future<void> _handleSubmit({
    required NewThreadDraftController actions,
    required NewThreadForm form,
    required NewThreadForm displayed,
    required MobileProjectSummary project,
    required MobileDraftInstance instance,
    required String? selectedModel,
    required MobileDraftPermission? permission,
    required bool effectivePlanMode,
    required ResolvedComposerRunOptions runOptions,
    required bool supportsControls,
  }) async {
    if (_submittingAttachments) return;
    List<String>? attachmentIds;
    if (_attachments.hasItems) {
      setState(() => _submittingAttachments = true);
      try {
        attachmentIds = await _attachments.ensureAllUploaded();
      } finally {
        if (mounted) setState(() => _submittingAttachments = false);
      }
      if (!mounted || attachmentIds == null) return;
    }
    final references = _textController.resolveReferences(form.text);
    unawaited(
      actions.submit(
        NewThreadForm(
          hostId: form.hostId,
          text: form.text,
          projectId: project.id,
          worktree: form.worktree,
          worktreeId: form.worktreeId,
          instanceId: instance.instanceId,
          modelId: selectedModel,
          instanceLabel: displayed.instanceLabel,
          modelLabel: displayed.modelLabel,
          permissionMode: permission,
          planMode: effectivePlanMode,
          attachments: _attachments.serializeForDraft(),
        ),
        effort: runOptions.effort,
        fast: runOptions.fast,
        ultracode: runOptions.ultracode,
        planMode: effectivePlanMode ? true : null,
        references: supportsControls && references.isNotEmpty
            ? references
            : null,
        attachmentIds: attachmentIds != null && attachmentIds.isNotEmpty
            ? attachmentIds
            : null,
      ),
    );
  }

  Future<void> _pickHost(String? projectName) async {
    final selectedKey = _target.computerKey;
    final key = await pickWorkspaceHost(context, widget.hosts, selectedKey);
    if (!mounted || key == null || key == selectedKey) return;
    final host = widget.hosts
        .where((entry) => entry.profile.computerKey == key)
        .firstOrNull;
    final view = ref.read(newThreadDraftProvider(_target)).value;
    if (host == null ||
        host.isRevoked ||
        _submittingAttachments ||
        view == null ||
        view.working) {
      return;
    }
    widget.onSelectHost?.call(
      host,
      DraftHostTransfer(
        projectName: projectName,
        text: view.pending == null ? _textController.text : '',
        hasAttachments: _attachments.hasItems,
      ),
    );
  }

  void _syncHostSwitch(String targetHostId) {
    if (_attachmentsHostId == targetHostId) return;
    _textController.clearThreadReferences();
    final nextOnline = _isHostOnline(targetHostId);
    final nextConn = nextOnline
        ? _resolveHostConnection(
            widget.connection,
            targetHostId,
            widget.multiHost?.hostOf(targetHostId),
          )
        : null;
    setState(() {
      _attachmentsHostId = targetHostId;
      if (nextConn != null) {
        _rememberedAttachmentsSupportByHost[targetHostId] =
            connectionSupportsAttachments(nextConn);
      }
    });
    _attachments.resetRemoteRefsForHostSwitch(nextConn, online: nextOnline);
  }

  Future<void> _pickProxyHost(
    NewThreadDraftController actions,
    NewThreadForm form,
  ) async {
    final hosts = widget.multiHost?.catalog.hosts ?? const [];
    final currentHostMissing =
        widget.multiHost != null &&
        widget.multiHost!.hostOf(form.hostId) == null &&
        form.hostId != localHostId;
    if (hosts.isEmpty || (hosts.length <= 1 && !currentHostMissing)) return;
    final selectedHostId = await _showDraftHostPickerSheet(
      context,
      hosts: hosts,
      selectedHostId: form.hostId,
    );
    if (!mounted ||
        selectedHostId == null ||
        selectedHostId == form.hostId ||
        _submittingAttachments) {
      return;
    }
    final nextHost = widget.multiHost?.hostOf(selectedHostId);
    if (nextHost == null || !nextHost.isInteractive) return;
    final switched = await actions.selectHost(selectedHostId);
    if (!mounted || !switched) return;
    _syncHostSwitch(selectedHostId);
  }

  Future<void> _pickWorkspace(
    NewThreadForm form,
    MobileProjectSummary project,
    MobileProjectWorktreeOptions? catalog,
    (MobileConnection, String)? catalogTarget,
  ) async {
    const root = ':root';
    const create = ':new';
    const manage = ':manage';
    final canManageWorktrees =
        widget.onManageWorktreesOnHost != null ||
        (form.hostId == localHostId && widget.onManageWorktrees != null);
    final selected = await ManageSelectSheet.show<String>(
      context,
      title: '选择工作区',
      selected: form.worktreeId ?? (form.worktree != null ? create : root),
      options: [
        ManageSelectOption(
          value: root,
          label: '项目文件夹',
          subtitle: catalog?.displayPath,
        ),
        if (catalog?.baseRefs.isNotEmpty == true)
          const ManageSelectOption(value: create, label: '新建 worktree'),
        for (final item
            in catalog?.worktrees ?? const <MobileProjectWorktree>[])
          ManageSelectOption(
            value: item.id,
            label: item.name,
            subtitle: item.displayPath,
          ),
        if (catalog?.isGitRepo == true && canManageWorktrees)
          const ManageSelectOption(value: manage, label: '管理 worktree'),
      ],
    );
    if (!mounted || selected == null) return;
    if (selected == manage) {
      if (widget.onManageWorktreesOnHost case final manageOnHost?) {
        await manageOnHost(context, form.hostId, project);
      } else {
        await widget.onManageWorktrees?.call(context, project);
      }
      if (mounted && catalogTarget != null) {
        ref.invalidate(projectWorktreeOptionsProvider(catalogTarget));
      }
      return;
    }
    final start = selected == create && catalog != null
        ? await showWorktreeStart(context, catalog, initial: form.worktree)
        : null;
    if (!mounted || (selected == create && start == null)) return;
    await _applyDraftEdit((current) {
      if (current.projectId != null && current.projectId != project.id) {
        return current;
      }
      return current.copyWith(
        projectId: project.id,
        clearPreferredProject: true,
        resetWorkspace: true,
        worktree: start,
        worktreeId: selected == root || selected == create ? null : selected,
      );
    });
  }

  void _syncTextFromForm(String nextText) {
    if (_textController.text == nextText) return;
    _textController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextText.length),
    );
  }

  void _scheduleSelectionSync(ComposerSelectionSnapshot snapshot) {
    _latestSelection = snapshot;
    if (_selectionNotifier.value == snapshot) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _selectionNotifier.value != _latestSelection) {
        _selectionNotifier.value = _latestSelection;
      }
    });
  }

  Future<void> _applyDraftEdit(
    NewThreadForm Function(NewThreadForm current) update,
  ) async {
    while (mounted) {
      final active = _target;
      final provider = newThreadDraftProvider(active);
      final NewThreadDraftState view;
      try {
        view = await ref.read(provider.future);
      } catch (_) {
        if (mounted && active != _target) continue;
        return;
      }
      if (!mounted) return;
      if (active != _target) continue;
      final current = ref.read(provider).value?.form ?? view.form;
      ref.read(provider.notifier).edit(update(current));
      return;
    }
  }

  Future<void> _openModelPicker(MobileConnection connection) async {
    _selectionNotifier.value = _latestSelection;
    await showMobileModelPickerSheet(
      context: context,
      connection: connection,
      selection: _selectionNotifier,
      onSelectModel: (nextInstance, nextModel) async {
        await _applyDraftEdit((current) {
          final currentPermission = current.permissionMode;
          final nextPermission =
              currentPermission != null &&
                  nextInstance.permissionModes.contains(currentPermission)
              ? currentPermission
              : nextInstance.defaultPermissionMode;
          final nextPlanMode = nextInstance.supportsPlanMode == true
              ? current.planMode
              : false;
          final nextForm = current.copyWith(
            instanceId: nextInstance.instanceId,
            instanceLabel: nextInstance.label,
            modelId: nextModel.id,
            modelLabel: nextModel.label,
            permissionMode: nextPermission,
            planMode: nextPlanMode,
          );
          _selectionNotifier.value = ComposerSelectionSnapshot(
            instanceId: nextInstance.instanceId,
            agentId: nextInstance.agentId ?? nextInstance.instanceId,
            modelId: nextModel.id,
            permissionMode: nextPermission,
            planMode: nextPlanMode,
            supportsPlanMode: nextInstance.supportsPlanMode == true,
            locked: _latestSelection.locked,
            instanceLabel: nextInstance.label,
            modelLabel: nextModel.label,
          );
          return nextForm;
        });
      },
      onPermissionMode: (mode) async {
        await _applyDraftEdit((current) {
          final nextForm = current.copyWith(permissionMode: mode);
          final base = _selectionNotifier.value;
          _selectionNotifier.value = ComposerSelectionSnapshot(
            instanceId: base.instanceId,
            agentId: base.agentId,
            modelId: base.modelId,
            permissionMode: mode,
            planMode: base.planMode,
            supportsPlanMode: base.supportsPlanMode,
            locked: base.locked,
            instanceLabel: base.instanceLabel,
            modelLabel: base.modelLabel,
          );
          return nextForm;
        });
      },
      onPlanMode: (enabled) async {
        await _applyDraftEdit((current) {
          final nextForm = current.copyWith(planMode: enabled);
          final base = _selectionNotifier.value;
          _selectionNotifier.value = ComposerSelectionSnapshot(
            instanceId: base.instanceId,
            agentId: base.agentId,
            modelId: base.modelId,
            permissionMode: base.permissionMode,
            planMode: enabled,
            supportsPlanMode: base.supportsPlanMode,
            locked: base.locked,
            instanceLabel: base.instanceLabel,
            modelLabel: base.modelLabel,
          );
          return nextForm;
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final target = _target;
    final provider = newThreadDraftProvider(target);
    final draft = ref.watch(provider);
    ref.listen(provider, (previous, next) {
      final nextState = next.value;
      if (nextState != null) {
        _initialTextSynced = true;
        _syncTextFromForm(nextState.form.text);
      }
      final receipt = nextState?.receipt;
      if (receipt != null &&
          receipt.commandId != previous?.value?.receipt?.commandId) {
        final createdRef =
            nextState?.receiptThreadRef ??
            HostScopedId(
              nextState?.form.hostId ?? localHostId,
              receipt.threadId,
            );
        _textController.clearThreadReferences();
        unawaited(_attachments.clear(deleteDraftFiles: true));
        if (widget.onAcceptedScoped case final acceptScoped?) {
          acceptScoped(createdRef, receipt);
        } else {
          widget.onAccepted(receipt);
        }
        widget.onCreatedScoped?.call(createdRef);
      }
    });
    final view = draft.value;
    if (view == null) {
      return Center(
        child: draft.hasError
            ? TextButton(
                onPressed: () => ref.invalidate(provider),
                child: const Text('重新读取草稿'),
              )
            : const CircularProgressIndicator.adaptive(),
      );
    }
    final form = view.form;
    if (!_initialTextSynced) {
      _initialTextSynced = true;
      if (_textController.text != form.text) {
        final targetText = form.text;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _syncTextFromForm(targetText);
        });
      }
    }
    if (!_initialAttachmentsSynced) {
      _initialAttachmentsSynced = true;
      final savedAttachments = form.attachments;
      final initialHostId = form.hostId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_attachmentsHostId != initialHostId) {
          final targetOnline = _isHostOnline(initialHostId);
          final targetConn = targetOnline
              ? _resolveHostConnection(
                  widget.connection,
                  initialHostId,
                  widget.multiHost?.hostOf(initialHostId),
                )
              : null;
          setState(() {
            _attachmentsHostId = initialHostId;
            if (targetConn != null) {
              _rememberedAttachmentsSupportByHost[initialHostId] =
                  connectionSupportsAttachments(targetConn);
            }
          });
          _attachments.updateConnection(targetConn, online: targetOnline);
        }
        if (savedAttachments.isNotEmpty) {
          unawaited(
            _attachments.restoreFromDraft(savedAttachments).whenComplete(() {
              if (!mounted) return;
              _initialAttachmentsRestored = true;
              _maybeApplyLiveShare();
            }),
          );
        } else {
          _initialAttachmentsRestored = true;
          _maybeApplyLiveShare();
        }
      });
    } else if (_attachmentsHostId != form.hostId) {
      final targetHostId = form.hostId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _syncHostSwitch(targetHostId);
      });
    }

    final proxyHosts =
        widget.multiHost?.catalog.hosts ?? const <MobileHostDescriptor>[];
    final isMultiHost = proxyHosts.length > 1;
    final exactProxyHost = widget.multiHost?.hostOf(form.hostId);
    final selectedProxyHostMissing =
        widget.multiHost != null &&
        exactProxyHost == null &&
        form.hostId != localHostId;
    final selectedProxyHost = selectedProxyHostMissing
        ? null
        : (exactProxyHost ?? (isMultiHost ? proxyHosts.first : null));
    final showProxyHostSelector =
        (isMultiHost && selectedProxyHost != null) ||
        (selectedProxyHostMissing && proxyHosts.isNotEmpty);
    final proxyHostInteractive = selectedProxyHostMissing
        ? false
        : (selectedProxyHost == null || selectedProxyHost.isInteractive);
    final online = widget.online && proxyHostInteractive;
    final link = online
        ? _resolveHostConnection(
            widget.connection,
            form.hostId,
            selectedProxyHost,
          )
        : null;
    final projects = widget.multiHost != null
        ? (widget.multiHost!.entryOf(form.hostId)?.snapshot?.projects ??
              (form.hostId == localHostId
                  ? widget.projects
                  : const <MobileProjectSummary>[]))
        : widget.projects;
    final threads = widget.multiHost != null
        ? (widget.multiHost!.entryOf(form.hostId)?.snapshot?.threads ??
              (form.hostId == localHostId
                  ? widget.threads
                  : const <MobileThreadSummary>[]))
        : widget.threads;
    final supportsControls = online && connectionSupportsComposerControls(link);
    final supportsAttachments = _supportsAttachmentsFor(form.hostId, link);

    final actions = ref.read(provider.notifier);
    final optionsKey = link == null ? null : composerDraftOptionsProvider(link);
    final options = online && optionsKey != null ? ref.watch(optionsKey) : null;
    final fallbackMatchesHost =
        widget.fallbackHostId == null || widget.fallbackHostId == form.hostId;
    final currentProject = fallbackMatchesHost
        ? projects
              .where((item) => item.id == widget.fallbackProjectId)
              .firstOrNull
        : null;
    final preferredProjectName = form.preferredProjectName;
    final matches = preferredProjectName == null
        ? const <MobileProjectSummary>[]
        : projects
              .where(
                (item) => sameLogicalProject(item.name, preferredProjectName),
              )
              .toList();
    final selectedProject =
        form.projectId ??
        (preferredProjectName != null
            ? (matches.length == 1 ? matches.single.id : null)
            : currentProject?.id ?? projects.firstOrNull?.id);
    final project = projects
        .where((item) => item.id == selectedProject)
        .firstOrNull;
    final projectName =
        project?.name ??
        (form.projectId == null
            ? null
            : online
            ? '所选项目不可用'
            : '已选项目');
    final workspaceTarget =
        online &&
            link != null &&
            project != null &&
            connectionSupportsProjectWorktrees(link)
        ? (link, project.id)
        : null;
    final workspaceKey = workspaceTarget == null
        ? null
        : projectWorktreeOptionsProvider(workspaceTarget);
    final workspaceCatalog = workspaceKey == null
        ? null
        : ref.watch(workspaceKey);
    final workspace = workspaceCatalog?.value;
    final hasWorkspaceSelection =
        form.worktree != null || form.worktreeId != null;
    final selectedWorktree = workspace?.worktrees
        .where((item) => item.id == form.worktreeId)
        .firstOrNull;
    final validWorkspace =
        !hasWorkspaceSelection ||
        (workspace?.isGitRepo == true &&
            (form.worktreeId == null ||
                selectedWorktree != null ||
                workspace!.truncated));
    if (projectName != _reportedProjectName) {
      _reportedProjectName = projectName;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _reportedProjectName == projectName) {
          widget.onProjectNameChanged?.call(projectName);
        }
      });
    }
    final instances =
        options?.value?.instances ?? const <MobileDraftInstance>[];
    final selectedInstance =
        form.instanceId ?? options?.value?.defaultInstanceId;
    final instance = instances
        .where((item) => item.instanceId == selectedInstance)
        .firstOrNull;
    final modelsKey = instance == null || link == null
        ? null
        : composerDraftModelsProvider((link, instance.instanceId));
    final models = modelsKey == null ? null : ref.watch(modelsKey);
    final modelCatalog = models?.value;
    final selectedModel = form.modelId ?? modelCatalog?.defaultModelId;
    final model = modelCatalog?.models
        .where((item) => item.id == selectedModel)
        .firstOrNull;
    final resolvedModel = resolveDraftModel(modelCatalog, selectedModel);
    final permission = form.permissionMode ?? instance?.defaultPermissionMode;
    final planModeUnsupported =
        instance != null && instance.supportsPlanMode != true;
    final effectivePlanMode =
        supportsControls && !planModeUnsupported && form.planMode;
    final persistedPlanMode = planModeUnsupported ? false : form.planMode;
    final displayed = form.copyWith(
      projectId: selectedProject,
      clearPreferredProject: project != null,
      instanceId: selectedInstance,
      modelId: selectedModel,
      permissionMode: permission,
      planMode: persistedPlanMode,
      instanceLabel: instance?.label,
      modelLabel: model?.label,
    );
    final defaultsLoaded =
        form.projectId != displayed.projectId ||
        form.preferredProjectName != displayed.preferredProjectName ||
        form.instanceId != displayed.instanceId ||
        form.modelId != displayed.modelId ||
        form.permissionMode != displayed.permissionMode ||
        form.planMode != displayed.planMode ||
        form.instanceLabel != displayed.instanceLabel ||
        form.modelLabel != displayed.modelLabel;
    if (defaultsLoaded &&
        (form.text.isNotEmpty ||
            form.attachments.isNotEmpty ||
            (planModeUnsupported && form.planMode)) &&
        !view.working &&
        view.notice == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _target == target &&
            identical(ref.read(provider).value?.form, form)) {
          actions.edit(displayed);
        }
      });
    }
    final validPermission =
        permission != null &&
        instance?.permissionModes.contains(permission) == true;
    final validModel =
        modelCatalog != null && (selectedModel == null || model != null);
    final baseAllowed =
        online &&
        !view.working &&
        !_submittingAttachments &&
        view.pending == null &&
        project != null &&
        instance != null &&
        validModel &&
        validPermission &&
        validWorkspace &&
        form.text.length <= mobileCommandTextLimit;

    final preferences = supportsControls
        ? ref.watch(modelPreferencesProvider)
        : ModelPreferences.empty;
    final runOptions = resolveComposerRunOptions(
      supportsComposerControls: supportsControls,
      instanceId: instance?.instanceId,
      model: resolvedModel,
      preferences: preferences,
    );
    if (supportsControls) {
      _scheduleSelectionSync(
        ComposerSelectionSnapshot(
          instanceId: selectedInstance,
          agentId: instance?.agentId ?? selectedInstance,
          modelId: resolvedModel?.id ?? selectedModel,
          permissionMode: permission,
          planMode: effectivePlanMode,
          supportsPlanMode: instance?.supportsPlanMode == true,
          locked: view.working,
          instanceLabel: instance?.label ?? form.instanceLabel,
          modelLabel: resolvedModel?.label ?? form.modelLabel,
        ),
      );
    }

    Future<void> pick<T>(
      String title,
      List<(T, String)> choices,
      NewThreadForm Function(NewThreadForm form, T choice) select,
    ) async {
      final choice = await _choose(context, title, choices);
      if (choice == null) return;
      await _applyDraftEdit((current) => select(current, choice));
    }

    String instanceLabel(MobileDraftInstance item) =>
        item.label == item.agentName
        ? item.agentName
        : '${item.label} · ${item.agentName}';

    final projectPicker = MobileComposerChip(
      icon: WorkspaceGlyph.folder,
      variant: MobileComposerChipVariant.header,
      label: projectName ?? '选择项目',
      tooltip: '草稿项目',
      onTap: !view.working && projects.isNotEmpty
          ? () => pick(
              '选择项目',
              [for (final item in projects) (item.id, item.name)],
              (current, id) => current.copyWith(
                projectId: id,
                clearPreferredProject: true,
                resetWorkspace: current.projectId != id,
              ),
            )
          : null,
    );
    final host = widget.hosts
        .where((entry) => entry.profile.computerKey == target.computerKey)
        .firstOrNull;
    final header = Wrap(
      children: [
        if (showProxyHostSelector)
          _DraftHostSelectorChip(
            key: const ValueKey('draft-host-selector'),
            host: selectedProxyHost,
            online: widget.online,
            onTap:
                !view.working && !_submittingAttachments && view.pending == null
                ? () => unawaited(_pickProxyHost(actions, form))
                : null,
          )
        else if (host != null)
          MobileComposerChip(
            icon: WorkspaceGlyph.laptop,
            variant: MobileComposerChipVariant.header,
            label: host.profile.name,
            tooltip: '运行主机',
            onTap:
                widget.onSelectHost != null &&
                    !view.working &&
                    !_submittingAttachments
                ? () => unawaited(
                    _pickHost(project?.name ?? preferredProjectName),
                  )
                : null,
          ),
        projectPicker,
        if (project != null &&
            (workspace?.isGitRepo == true || hasWorkspaceSelection))
          MobileComposerChip(
            icon: WorkspaceGlyph.folderOpen,
            variant: MobileComposerChipVariant.header,
            label:
                selectedWorktree?.name ??
                (form.worktree != null
                    ? '新建 worktree'
                    : form.worktreeId != null
                    ? '已有 worktree'
                    : workspace?.currentBranch ?? '项目文件夹'),
            tooltip: '会话工作区',
            onTap: view.working
                ? null
                : () => unawaited(
                    _pickWorkspace(form, project, workspace, workspaceTarget),
                  ),
          ),
      ],
    );

    final isLoadingCatalog =
        online && (options?.isLoading == true || models?.isLoading == true);
    final Widget trailingControls;
    if (supportsControls && link != null) {
      final modelLabel =
          resolvedModel?.label ??
          form.modelLabel ??
          instance?.label ??
          form.instanceLabel ??
          (isLoadingCatalog
              ? '加载模型…'
              : validModel
              ? 'Agent 默认模型'
              : form.modelId ?? '选择模型');
      trailingControls = MobileModelPickerChip(
        agentId: instance?.agentId ?? selectedInstance,
        instanceId: selectedInstance,
        accentColor: instance?.accentColor,
        instanceLabel: instance?.label ?? form.instanceLabel,
        modelLabel: modelLabel,
        effort: runOptions.effort,
        fast: runOptions.fast == true,
        ultracode: runOptions.ultracode == true,
        planMode: effectivePlanMode,
        loading: isLoadingCatalog,
        permissionMode: permission,
        defaultPermissionMode: instance?.defaultPermissionMode,
        onTap: !view.working && instances.isNotEmpty
            ? () => unawaited(_openModelPicker(link))
            : null,
      );
    } else {
      final instancePicker = MobileComposerChip(
        label: instance == null
            ? form.instanceLabel ??
                  (form.instanceId == null ? '选择 Agent 实例' : '已选 Agent 实例')
            : instanceLabel(instance),
        tooltip: '草稿 Agent 实例',
        onTap: !view.working && instances.isNotEmpty
            ? () => pick(
                '选择 Agent 实例',
                [for (final item in instances) (item, instanceLabel(item))],
                (current, item) => current.copyWith(
                  instanceId: item.instanceId,
                  instanceLabel: item.label,
                  planMode: false,
                  resetModel: true,
                ),
              )
            : null,
      );

      final modelPicker = MobileComposerChip(
        label:
            model?.label ??
            form.modelLabel ??
            (validModel ? 'Agent 默认模型' : form.modelId ?? '选择模型'),
        tooltip: '草稿模型',
        onTap: !view.working && (modelCatalog?.models.isNotEmpty ?? false)
            ? () => pick(
                '选择模型',
                [
                  for (final item in modelCatalog!.models)
                    (item.id, item.label),
                ],
                (current, id) => current.copyWith(
                  modelId: id,
                  modelLabel: modelCatalog.models
                      .firstWhere((item) => item.id == id)
                      .label,
                ),
              )
            : null,
      );

      final permissionPicker = MobileComposerChip(
        label: permission == null
            ? '选择权限'
            : composerPermissionLabel(permission),
        tooltip: '草稿权限',
        warning: permission == MobileDraftPermission.fullAccess,
        onTap: !view.working && instance != null
            ? () => pick('选择权限模式', [
                for (final item in instance.permissionModes)
                  (item, composerPermissionLabel(item)),
              ], (current, mode) => current.copyWith(permissionMode: mode))
            : null,
      );

      trailingControls = Row(
        mainAxisSize: MainAxisSize.min,
        spacing: ComposerSpace.toolbarGap,
        children: [instancePicker, modelPicker, permissionPicker],
      );
    }

    final canBindProject =
        widget.onBindProjectOnHost != null ||
        (form.hostId == localHostId && widget.onBindProject != null);
    final pendingHostOnline = _isHostOnline(view.pendingHostId ?? form.hostId);
    final selectedHostNeedsUpdate =
        !selectedProxyHostMissing &&
        selectedProxyHost != null &&
        (selectedProxyHost.status == MobileHostStatus.incompatible ||
            (selectedProxyHost.status.isOnline &&
                !selectedProxyHost.proxySupported));
    final canSwitchFromUnavailableHost =
        !view.working &&
        !_submittingAttachments &&
        view.pending == null &&
        proxyHosts.any((item) => item.isInteractive);
    final banners = <Widget>[
      if (widget.online &&
          (selectedProxyHostMissing ||
              (selectedProxyHost != null && !selectedProxyHost.isInteractive)))
        ComposerStatusBanner(
          key: selectedHostNeedsUpdate
              ? const ValueKey('draft-host-update-notice')
              : const ValueKey('draft-host-offline-notice'),
          tone: ComposerStatusTone.attention,
          title: selectedProxyHostMissing || selectedProxyHost == null
              ? '所选主机当前不可用，无法发送，请切换其他主机。'
              : selectedHostNeedsUpdate
              ? '主机「${selectedProxyHost.name}」需更新 Pigcode 后才能新建会话，请切换其他主机。'
              : '主机「${selectedProxyHost.name}」当前离线，无法发送，请切换其他主机或等待恢复。',
          actions: [
            if (selectedProxyHostMissing && canSwitchFromUnavailableHost)
              ComposerBannerAction(
                label: '切换主机',
                emphasized: true,
                onPressed: () => unawaited(_pickProxyHost(actions, form)),
              ),
          ],
        ),
      if (online && preferredProjectName != null && project == null)
        ComposerStatusBanner(
          title: matches.isEmpty
              ? '此主机还未绑定「$preferredProjectName」。'
              : '此主机有多个同名项目，请选择目录。',
          actions: [
            if (matches.isEmpty && canBindProject)
              ComposerBannerAction(
                label: '设置目录',
                onPressed: view.working
                    ? null
                    : () async {
                        final added = widget.onBindProjectOnHost != null
                            ? await widget.onBindProjectOnHost!(
                                context,
                                form.hostId,
                                preferredProjectName,
                              )
                            : await widget.onBindProject?.call(
                                context,
                                preferredProjectName,
                              );
                        if (mounted && added != null) {
                          await _applyDraftEdit(
                            (current) => current.copyWith(
                              projectId: added.id,
                              clearPreferredProject: true,
                              resetWorkspace: true,
                            ),
                          );
                        }
                      },
              ),
          ],
        ),
      if (online && workspaceCatalog?.hasError == true && workspaceKey != null)
        ComposerStatusBanner(
          title: '暂时无法读取项目工作区。',
          actions: [
            ComposerBannerAction(
              label: '重试',
              onPressed: () => ref.invalidate(workspaceKey),
            ),
          ],
        ),
      if (online &&
          !validWorkspace &&
          workspaceCatalog?.isLoading != true &&
          workspaceCatalog?.hasError != true)
        const _DraftNotice('所选工作区已不可用，请重新选择。'),
      if (online &&
          (view.selectionUnavailable ||
              options?.hasError == true ||
              models?.hasError == true))
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            onPressed: () {
              if (optionsKey != null) ref.invalidate(optionsKey);
              if (modelsKey != null) ref.invalidate(modelsKey);
            },
            child: const Text('重新读取可用选项'),
          ),
        ),
      if (online && options?.value?.instances.isEmpty == true)
        const Text('电脑上暂无可用的 Agent 实例。'),
      if (view.notice case final notice?) _DraftNotice(notice),
      if (_attachmentNotice case final notice?) _DraftNotice(notice),
      if (view.pending != null)
        ComposerStatusBanner(
          tone: view.working
              ? ComposerStatusTone.neutral
              : ComposerStatusTone.attention,
          loading: view.working,
          title: view.working ? '正在确认发送…' : '首发结果待确认',
          actions: view.working
              ? const []
              : [
                  ComposerBannerAction(
                    label: '查回执',
                    onPressed: pendingHostOnline ? () => actions.check() : null,
                  ),
                  ComposerBannerAction(
                    label: '用原编号重试',
                    emphasized: true,
                    onPressed: pendingHostOnline
                        ? () => actions.check(retry: true)
                        : null,
                  ),
                ],
        ),
      if (form.text.length > mobileCommandTextLimit)
        const _DraftNotice('首条消息超过长度上限，请缩短后发送。'),
    ];

    final supportsImages = instance?.supportsImages ?? true;
    return ListenableBuilder(
      listenable: _attachments,
      builder: (context, _) {
        final hasAttachments = _attachments.hasItems;
        final allowed =
            baseAllowed && (form.text.trim().isNotEmpty || hasAttachments);
        final showAttachmentStrip =
            _attachments.hasItems || _attachments.bannerError != null;
        final dock = SingleChildScrollView(
          child: MobileComposerMentionHost(
            connection: link,
            online: online,
            controller: _textController,
            focusNode: _focusNode,
            enabled: !view.working,
            projectId: selectedProject,
            threadId: null,
            instanceId: selectedInstance,
            projects: projects,
            threads: threads,
            supportsPlanMode:
                supportsControls &&
                (instance?.supportsPlanMode == true || effectivePlanMode),
            permissionModes: supportsControls
                ? (instance?.permissionModes ?? const [])
                : const [],
            canOpenModelPicker:
                supportsControls &&
                link != null &&
                !view.working &&
                instances.isNotEmpty,
            onOpenModelPicker:
                supportsControls &&
                    link != null &&
                    !view.working &&
                    instances.isNotEmpty
                ? () => unawaited(_openModelPicker(link))
                : null,
            onTogglePlanMode: supportsControls && !view.working
                ? () => unawaited(
                    _applyDraftEdit(
                      (current) =>
                          current.copyWith(planMode: !effectivePlanMode),
                    ),
                  )
                : null,
            onSelectPermissionMode: supportsControls && !view.working
                ? (mode) => unawaited(
                    _applyDraftEdit(
                      (current) => current.copyWith(permissionMode: mode),
                    ),
                  )
                : null,
            onTextChanged: (text) =>
                actions.edit(displayed.copyWith(text: text)),
            externalLeading: widget.leading,
            supportsAttachments: supportsAttachments,
            attachmentCount: _attachments.count,
            onPickPhotos: supportsAttachments
                ? () => unawaited(_pickPhotos())
                : null,
            onTakePhoto: supportsAttachments
                ? () => unawaited(_takePhoto())
                : null,
            builder: (context, leading) => _DraftComposer(
              controller: _textController,
              focusNode: _focusNode,
              header: header,
              banners: banners,
              attachments: showAttachmentStrip
                  ? ComposerAttachmentStrip(
                      controller: _attachments,
                      supportsImages: supportsImages,
                    )
                  : null,
              leading: leading,
              trailing: trailingControls,
              offline: !online,
              working: view.working,
              onChanged: (text) => actions.edit(displayed.copyWith(text: text)),
              onSend: allowed
                  ? () => unawaited(
                      _handleSubmit(
                        actions: actions,
                        form: form,
                        displayed: displayed,
                        project: project,
                        instance: instance,
                        selectedModel: selectedModel,
                        permission: permission,
                        effectivePlanMode: effectivePlanMode,
                        runOptions: runOptions,
                        supportsControls: supportsControls,
                      ),
                    )
                  : null,
            ),
          ),
        );
        final topInset = MobileChromeInsets.topOf(context);
        return SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.only(top: topInset),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final showPrompt =
                    form.text.trim().isEmpty &&
                    !hasAttachments &&
                    MediaQuery.viewInsetsOf(context).bottom == 0 &&
                    constraints.maxHeight >= ComposerType.heroMinViewportHeight;
                return Column(
                  children: [
                    Expanded(
                      child: Center(
                        child: showPrompt
                            ? Text(
                                '做点什么？',
                                style: Theme.of(context).textTheme.headlineSmall
                                    ?.copyWith(
                                      fontSize: ComposerType.heroFontSize,
                                      fontWeight: FontWeight.w500,
                                      letterSpacing: 0,
                                      height: ComposerType.heroHeight,
                                      leadingDistribution:
                                          TextLeadingDistribution.even,
                                    ),
                              )
                            : null,
                      ),
                    ),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: constraints.maxHeight,
                      ),
                      child: dock,
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }
}

Future<String?> _showDraftHostPickerSheet(
  BuildContext context, {
  required List<MobileHostDescriptor> hosts,
  required String selectedHostId,
}) {
  final brightness = Theme.of(context).brightness;
  final colors = brightness == Brightness.dark ? pigcodeDark : pigcodeLight;

  return showMobileSheet<String>(
    context,
    title: '选择目标主机',
    content: (sheet) => SliverList.separated(
      itemCount: hosts.length,
      separatorBuilder: (_, _) => Divider(height: 1, color: colors.divider),
      itemBuilder: (context, index) {
        final host = hosts[index];
        final interactive = host.isInteractive;
        final isSelected = host.id == selectedHostId;
        final dotColor = hostBadgeDisplayColor(host.badgeColor, brightness);
        final statusLabel = hostStatusLabel(host);
        final (pillBg, pillFg) = _draftHostStatusColors(host, brightness);

        return Semantics(
          button: true,
          enabled: interactive,
          selected: isSelected,
          child: Opacity(
            opacity: interactive ? 1.0 : 0.48,
            child: InkWell(
              key: ValueKey('draft-host-option-${host.id}'),
              borderRadius: BorderRadius.circular(12),
              onTap: interactive ? () => Navigator.pop(sheet, host.id) : null,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 54),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      SizedBox.square(
                        dimension: 8,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: interactive
                                ? dotColor
                                : dotColor.withValues(alpha: 0.4),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              host.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TimelineType.contentStyle(
                                colors.foreground,
                                weight: isSelected
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              hostKindLabel(host.kind),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TimelineType.smallStyle(colors.muted),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: pillBg,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          child: Text(
                            statusLabel,
                            style: Theme.of(context).textTheme.labelSmall
                                ?.copyWith(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                  color: pillFg,
                                  height: 1.3,
                                  leadingDistribution:
                                      TextLeadingDistribution.even,
                                  locale: const Locale('zh', 'CN'),
                                ),
                          ),
                        ),
                      ),
                      if (isSelected) ...[
                        const SizedBox(width: 8),
                        Icon(
                          Icons.check_rounded,
                          size: 18,
                          color: colors.foreground,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

(Color, Color) _draftHostStatusColors(
  MobileHostDescriptor host,
  Brightness brightness,
) {
  final colors = brightness == Brightness.dark ? pigcodeDark : pigcodeLight;
  if (host.isInteractive) {
    return (colors.readyMark.withValues(alpha: 0.14), colors.online);
  }
  if (host.status == MobileHostStatus.incompatible ||
      (host.status.isOnline && !host.proxySupported)) {
    return (colors.attentionTint, colors.attention);
  }
  if (host.status == MobileHostStatus.authFailed ||
      host.status == MobileHostStatus.revoked) {
    return (colors.errorTint, colors.error);
  }
  if (host.status == MobileHostStatus.connecting) {
    return (colors.running.withValues(alpha: 0.12), colors.running);
  }
  return (colors.field, colors.muted);
}

class _DraftHostSelectorChip extends StatelessWidget {
  const _DraftHostSelectorChip({
    super.key,
    required this.host,
    required this.online,
    this.onTap,
  });

  final MobileHostDescriptor? host;
  final bool online;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final colors = ComposerSurface.palette(brightness);
    final visualHeight = ComposerControl.chipHeight(context);
    final touchHeight = math.max(visualHeight, timelineTouchHeight(context));
    final enabled = onTap != null;
    final currentHost = host;
    final interactive = currentHost?.isInteractive == true;
    final dotColor = currentHost == null
        ? colors.attention
        : hostBadgeDisplayColor(currentHost.badgeColor, brightness);
    final dimmed = currentHost != null && (!online || !interactive);
    final foreground = !enabled
        ? colors.faint
        : !interactive
        ? colors.attention
        : colors.secondaryText;
    final radius = BorderRadius.circular(ComposerRadius.headerChip);

    return Tooltip(
      message: '目标主机',
      child: Semantics(
        button: true,
        enabled: enabled,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: touchHeight,
              minHeight: touchHeight,
            ),
            child: Align(
              widthFactor: 1,
              child: Container(
                height: visualHeight,
                constraints: const BoxConstraints(
                  maxWidth: ComposerSpace.headerChipMaxWidth,
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: ComposerSpace.chipHeaderHorizontal,
                ),
                decoration: BoxDecoration(
                  color: !interactive && enabled
                      ? colors.attentionTint
                      : Colors.transparent,
                  borderRadius: radius,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox.square(
                      dimension: 7,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: dimmed
                              ? dotColor.withValues(alpha: 0.4)
                              : dotColor,
                        ),
                      ),
                    ),
                    const SizedBox(width: ComposerSpace.chipGap),
                    Flexible(
                      child: Text(
                        currentHost?.name ?? '不可用主机',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ComposerType.chip(foreground),
                      ),
                    ),
                    const SizedBox(width: ComposerSpace.chipGap),
                    IconTheme(
                      data: IconThemeData(
                        color: !interactive && enabled
                            ? colors.attention
                            : colors.faint,
                      ),
                      child: const WorkspaceIcon(
                        WorkspaceGlyph.chevronDown,
                        size: ComposerControl.chipCaret,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<T?> _choose<T>(
  BuildContext context,
  String title,
  List<(T, String)> choices,
) => showMobileSheet<T>(
  context,
  title: title,
  content: (context) => SliverList.builder(
    itemCount: choices.length,
    itemBuilder: (_, index) {
      final (value, label) = choices[index];
      return MobileSheetAction(
        label: label,
        dividerAbove: index > 0,
        onTap: () => Navigator.pop(context, value),
      );
    },
  ),
);

class _DraftNotice extends StatelessWidget {
  const _DraftNotice(this.text);
  final String text;

  @override
  Widget build(BuildContext context) =>
      ComposerStatusBanner(tone: ComposerStatusTone.attention, title: text);
}

class _DraftComposer extends StatelessWidget {
  const _DraftComposer({
    required this.controller,
    required this.focusNode,
    required this.header,
    required this.banners,
    required this.trailing,
    required this.offline,
    required this.working,
    required this.onChanged,
    this.attachments,
    this.leading,
    this.onSend,
  });

  final ComposerTextEditingController controller;
  final FocusNode focusNode;
  final Widget header;
  final List<Widget> banners;
  final Widget? attachments;
  final Widget? leading;
  final Widget trailing;
  final bool offline;
  final bool working;
  final ValueChanged<String> onChanged;
  final VoidCallback? onSend;

  @override
  Widget build(BuildContext context) => MobileComposerCard(
    controller: controller,
    focusNode: focusNode,
    inputKey: const ValueKey('first-message-input'),
    hintText: '描述要做的事',
    header: header,
    banners: banners,
    attachments: attachments,
    leading: leading,
    trailing: trailing,
    offline: offline,
    readOnly: working,
    glass: true,
    onChanged: onChanged,
    onSubmitted: (_) => onSend?.call(),
    actions: [
      MobileComposerActionButton(
        tooltip: '发送首条消息',
        glyph: WorkspaceGlyph.arrowUp,
        offline: offline,
        onPressed: onSend,
      ),
    ],
  );
}
