import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:uuid/uuid.dart';

import 'attachments/attachment_cache.dart';
import 'attachments/draft_attachment.dart';
import 'attachments/image_compressor.dart';
import 'composer/composer_catalog.dart';
import 'host_scoped_id.dart';
import 'local_drafts.dart';
import 'manage/manage_utils.dart';
import 'mobile_secure_storage.dart';
import 'multi_host_workspace.dart';

/// 解析新建会话草稿的默认目标执行主机：
/// 优先选用显式指定的 [initialHostId]（若可交互），其次 [defaultTargetHostId]（若可交互），
/// 再次 [localHostId]（若可交互），最后回退到列表中首个可交互主机或 [localHostId]。
String resolveInitialDraftHostId({
  required List<MobileHostDescriptor> hosts,
  String? initialHostId,
  String? defaultTargetHostId,
}) {
  if (hosts.isEmpty) {
    return (initialHostId != null && initialHostId.isNotEmpty)
        ? initialHostId
        : localHostId;
  }

  MobileHostDescriptor? find(String? id) {
    if (id == null || id.isEmpty) return null;
    for (final host in hosts) {
      if (host.id == id) return host;
    }
    return null;
  }

  final explicit = find(initialHostId);
  if (explicit != null && explicit.isInteractive) return explicit.id;

  final preferredDefault = find(defaultTargetHostId);
  if (preferredDefault != null && preferredDefault.isInteractive) {
    return preferredDefault.id;
  }

  final local = find(localHostId);
  if (local != null && local.isInteractive) return local.id;

  for (final host in hosts) {
    if (host.isInteractive) return host.id;
  }

  return explicit?.id ?? preferredDefault?.id ?? hosts.first.id;
}

List<DraftAttachmentRecord> _restageAttachmentsForHostSwitch(
  List<DraftAttachmentRecord> records,
) => List<DraftAttachmentRecord>.unmodifiable([
  for (final item in records)
    if (item.draftFileName != null)
      DraftAttachmentRecord(
        localId: item.localId,
        fileName: item.fileName,
        mimeType: item.mimeType,
        sizeBytes: item.sizeBytes,
        width: item.width,
        height: item.height,
        draftFileName: item.draftFileName,
        remoteRef: null,
        status: 'localOffline',
      ),
]);

class NewThreadForm {
  const NewThreadForm({
    this.hostId = localHostId,
    this.text = '',
    this.projectId,
    this.preferredProjectName,
    this.worktree,
    this.worktreeId,
    this.instanceId,
    this.modelId,
    this.instanceLabel,
    this.modelLabel,
    this.permissionMode,
    this.planMode = false,
    this.attachments = const [],
  });

  final String hostId;
  final String text;
  final String? projectId;
  final String? preferredProjectName;
  final MobileDraftWorktreeStart? worktree;
  final String? worktreeId;
  final String? instanceId;
  final String? modelId;
  final String? instanceLabel;
  final String? modelLabel;
  final MobileDraftPermission? permissionMode;
  final bool planMode;
  final List<DraftAttachmentRecord> attachments;

  bool get hasSavedContent =>
      text.isNotEmpty ||
      attachments.isNotEmpty ||
      projectId != null ||
      preferredProjectName != null ||
      worktree != null ||
      worktreeId != null ||
      instanceId != null ||
      modelId != null ||
      permissionMode != null ||
      planMode;

  factory NewThreadForm.fromJson(Map<String, dynamic> json) => NewThreadForm(
    hostId: (json['hostId'] as String?)?.isNotEmpty == true
        ? json['hostId'] as String
        : localHostId,
    text: json['text'] as String,
    projectId: json['projectId'] as String?,
    preferredProjectName: json['preferredProjectName'] as String?,
    worktree: switch (json['worktree']) {
      null => null,
      final Map<String, dynamic> start => MobileDraftWorktreeStart.fromJson(
        start,
      ),
      _ => throw const FormatException('Invalid worktree draft'),
    },
    worktreeId: json['worktreeId'] as String?,
    instanceId: json['instanceId'] as String?,
    modelId: json['modelId'] as String?,
    instanceLabel: json['instanceLabel'] as String?,
    modelLabel: json['modelLabel'] as String?,
    permissionMode: json['permissionMode'] == null
        ? null
        : MobileDraftPermission.fromWire(json['permissionMode'] as String),
    planMode: json['planMode'] as bool? ?? false,
    attachments: decodeDraftAttachmentRecords(json['attachments']),
  );

  Map<String, Object?> toJson() => {
    'hostId': hostId,
    'text': text,
    'projectId': projectId,
    if (preferredProjectName != null)
      'preferredProjectName': preferredProjectName,
    if (worktree != null) 'worktree': worktree!.toJson(),
    if (worktreeId != null) 'worktreeId': worktreeId,
    'instanceId': instanceId,
    'modelId': modelId,
    'instanceLabel': instanceLabel,
    'modelLabel': modelLabel,
    'permissionMode': permissionMode?.wire,
    'planMode': planMode,
    if (attachments.isNotEmpty)
      'attachments': attachments.map((item) => item.toJson()).toList(),
  };

  NewThreadForm copyWith({
    String? hostId,
    String? text,
    String? projectId,
    MobileDraftWorktreeStart? worktree,
    String? worktreeId,
    String? instanceId,
    String? modelId,
    String? instanceLabel,
    String? modelLabel,
    MobileDraftPermission? permissionMode,
    bool? planMode,
    List<DraftAttachmentRecord>? attachments,
    bool resetProject = false,
    bool resetInstance = false,
    bool resetModel = false,
    bool resetPermission = false,
    bool resetWorkspace = false,
    bool clearPreferredProject = false,
  }) => NewThreadForm(
    hostId: hostId ?? this.hostId,
    text: text ?? this.text,
    projectId: resetProject ? null : (projectId ?? this.projectId),
    preferredProjectName: clearPreferredProject ? null : preferredProjectName,
    worktree: worktree ?? (resetWorkspace ? null : this.worktree),
    worktreeId: worktreeId ?? (resetWorkspace ? null : this.worktreeId),
    instanceId: resetInstance ? null : (instanceId ?? this.instanceId),
    modelId: resetModel ? null : modelId ?? this.modelId,
    instanceLabel: resetInstance ? null : (instanceLabel ?? this.instanceLabel),
    modelLabel: resetModel ? null : modelLabel ?? this.modelLabel,
    permissionMode: resetPermission
        ? null
        : (permissionMode ?? this.permissionMode),
    planMode: planMode ?? this.planMode,
    attachments: attachments ?? this.attachments,
  );

  bool matches(MobileDraftCreateParams command, {String? commandHostId}) {
    if (commandHostId != null && hostId != commandHostId) return false;
    final commandIds = command.attachmentIds ?? const <String>[];
    final formIds = [
      for (final item in attachments)
        if (item.remoteRef case final ref?) ref.id,
    ];
    final sameAttachments =
        commandIds.length == formIds.length &&
        attachments.length == formIds.length &&
        [
          for (var i = 0; i < commandIds.length; i++)
            commandIds[i] == formIds[i],
        ].every((match) => match);
    return text == command.text &&
        projectId == command.projectId &&
        (worktree == null) == (command.worktree == null) &&
        worktree?.baseRef == command.worktree?.baseRef &&
        worktree?.branch == command.worktree?.branch &&
        worktreeId == command.worktreeId &&
        instanceId == command.instanceId &&
        modelId == command.modelId &&
        permissionMode == command.permissionMode &&
        planMode == (command.planMode ?? false) &&
        sameAttachments;
  }
}

class _DraftRecord {
  const _DraftRecord(
    this.form,
    this.pending, {
    this.pendingHostId,
    this.hostExplicit = false,
  });

  final NewThreadForm form;
  final MobileDraftCreateParams? pending;
  final String? pendingHostId;
  final bool hostExplicit;
}

/// One encrypted slot stores the editable draft and its outstanding command.
class NewThreadDraftStorage {
  NewThreadDraftStorage(
    String computerKey,
    String deviceId, {
    this._attachmentCache,
  }) : _lease = ComputerStorageLease(computerKey),
       _key = '${_computerPrefix(computerKey)}$deviceId';

  final AttachmentCacheStore? _attachmentCache;
  final ComputerStorageLease _lease;
  final String _key;

  static String _computerPrefix(String computerKey) =>
      '$newThreadDraftPrefix$computerKey.';

  Future<_DraftRecord> _read() async {
    final raw = _lease.valid ? await mobileSecureStorage.read(key: _key) : null;
    if (raw == null) return const _DraftRecord(NewThreadForm(), null);
    final json = jsonDecode(raw) as Map<String, dynamic>;
    final pending = json['pending'] as Map<String, dynamic>?;
    final formJson = json['form'] as Map<String, dynamic>?;
    final form = formJson == null
        ? const NewThreadForm()
        : NewThreadForm.fromJson(formJson);
    final pendingHostRaw = json['pendingHostId'] as String?;
    return _DraftRecord(
      form,
      pending == null ? null : MobileDraftCreateParams.fromJson(pending),
      pendingHostId: pending == null
          ? null
          : (pendingHostRaw != null && pendingHostRaw.isNotEmpty
                ? pendingHostRaw
                : form.hostId),
      hostExplicit: json['hostExplicit'] as bool? ?? false,
    );
  }

  Future<_DraftRecord> _load() => withLocalDrafts(_read);

  Future<NewThreadForm> readForm() async => (await _load()).form;

  Future<void> appendAttachments(List<DraftAttachmentRecord> added) async {
    if (added.isEmpty) return;
    await _update((current) {
      final merged = <DraftAttachmentRecord>[
        ...current.form.attachments,
        ...added,
      ];
      final capped = merged.length > mobileMaxMessageAttachments
          ? merged.sublist(0, mobileMaxMessageAttachments)
          : merged;
      return _DraftRecord(
        current.form.copyWith(attachments: List.unmodifiable(capped)),
        current.pending,
        pendingHostId: current.pendingHostId,
        hostExplicit: current.hostExplicit,
      );
    });
  }

  Future<_DraftRecord> _update(_DraftRecord Function(_DraftRecord) update) =>
      withLocalDrafts(() async {
        final current = await _read();
        if (!_lease.valid) return current;
        final next = update(current);
        if (!identical(current, next)) {
          await mobileSecureStorage.write(
            key: _key,
            value: jsonEncode({
              'form': next.form.toJson(),
              'pending': next.pending?.toJson(),
              if (next.pending != null && next.pendingHostId != null)
                'pendingHostId': next.pendingHostId,
              if (next.hostExplicit) 'hostExplicit': true,
            }),
          );
          if (!identical(current.form, next.form) ||
              current.hostExplicit != next.hostExplicit) {
            await retainLocalDraft(
              _key,
              hasDraft: next.form.hasSavedContent || next.hostExplicit,
              attachmentCache: _attachmentCache,
            );
          }
        }
        return next;
      });
}

typedef DraftTarget = ({
  MobileConnection? connection,
  String computerKey,
  String deviceId,
  DraftEntry entry,
});

/// 切换主机时携带的文字和项目名称，只用于首次打开目标草稿。
class DraftHostTransfer {
  DraftHostTransfer({
    required String? projectName,
    required String text,
    bool hasAttachments = false,
  }) : _values = (
         projectName: projectName,
         text: text,
         hasAttachments: hasAttachments,
       );

  ({String? projectName, String text, bool hasAttachments})? _values;

  ({String? projectName, String text, bool hasAttachments})? take() {
    final values = _values;
    _values = null;
    return values;
  }
}

/// 项目与主机入口只在新打开草稿时应用，重连时继续用存好的工作区与目标主机。
class DraftEntry {
  DraftEntry(
    this._project, {
    this.transfer,
    this._hostId,
    this.defaultHostId,
    List<MobileHostDescriptor> hosts = const [],
  }) : hosts = List<MobileHostDescriptor>.unmodifiable(hosts);

  String? _project;
  String? _hostId;
  final String? defaultHostId;
  final List<MobileHostDescriptor> hosts;
  final DraftHostTransfer? transfer;

  String? takeProject() {
    final project = _project;
    _project = null;
    return project;
  }

  String? takeHostId() {
    final hostId = _hostId;
    _hostId = null;
    return hostId;
  }
}

class NewThreadDraftState {
  const NewThreadDraftState({
    required this.form,
    this.pending,
    this.pendingHostId,
    this.receipt,
    this.receiptThreadRef,
    this.working = false,
    this.notice,
    this.selectionUnavailable = false,
  });

  final NewThreadForm form;
  final MobileDraftCreateParams? pending;
  final String? pendingHostId;
  final MobileDraftReceipt? receipt;
  final HostScopedId? receiptThreadRef;
  final bool working;
  final String? notice;
  final bool selectionUnavailable;
}

final newThreadDraftProvider = AsyncNotifierProvider.autoDispose
    .family<NewThreadDraftController, NewThreadDraftState, DraftTarget>(
      NewThreadDraftController.new,
    );

class NewThreadDraftController extends AsyncNotifier<NewThreadDraftState> {
  NewThreadDraftController(this.target);

  final DraftTarget target;
  late final NewThreadDraftStorage _store = NewThreadDraftStorage(
    target.computerKey,
    target.deviceId,
    attachmentCache: ref.read(attachmentCacheProvider),
  );

  MobileConnection? _connectionForHost(String hostId) {
    final connection = target.connection;
    if (connection == null) return null;
    if (hostId == localHostId) return connection;
    final scope = hostScopeFor(connection, hostId);
    if (scope == null) return null;
    return HostScopedConnection(parent: connection, scope: scope);
  }

  @override
  Future<NewThreadDraftState> build() async {
    final preferredProject = target.entry.takeProject();
    final requestedHostId = target.entry.takeHostId();
    final transfer = target.entry.transfer?.take();
    final defaultHostId = resolveInitialDraftHostId(
      hosts: target.entry.hosts,
      initialHostId: requestedHostId,
      defaultTargetHostId: target.entry.defaultHostId,
    );
    var keptExisting = false;
    final draft =
        preferredProject == null && requestedHostId == null && transfer == null
        ? await _store._load()
        : await _store._update((current) {
            if (transfer != null) {
              keptExisting =
                  current.pending != null ||
                  current.form.text.isNotEmpty ||
                  current.form.attachments.isNotEmpty;
              if (keptExisting) return current;
              return _DraftRecord(
                NewThreadForm(
                  hostId: defaultHostId,
                  text: transfer.text,
                  preferredProjectName: transfer.projectName,
                ),
                null,
              );
            }
            if (current.pending != null) return current;
            final nextHostId = requestedHostId != null
                ? defaultHostId
                : (current.hostExplicit || current.form.hasSavedContent)
                ? current.form.hostId
                : defaultHostId;
            final effectiveProject =
                (requestedHostId != null && nextHostId == requestedHostId) ||
                    (requestedHostId == null && nextHostId == localHostId)
                ? preferredProject
                : null;
            if (nextHostId != current.form.hostId) {
              return _DraftRecord(
                NewThreadForm(
                  hostId: nextHostId,
                  text: current.form.text,
                  projectId: effectiveProject,
                  attachments: _restageAttachmentsForHostSwitch(
                    current.form.attachments,
                  ),
                ),
                null,
                hostExplicit: requestedHostId != null,
              );
            }
            if (effectiveProject == null) {
              return _DraftRecord(
                current.form,
                null,
                hostExplicit: current.hostExplicit || requestedHostId != null,
              );
            }
            return _DraftRecord(
              current.form.copyWith(
                hostId: nextHostId,
                projectId: effectiveProject,
                clearPreferredProject: true,
                resetWorkspace: current.form.projectId != effectiveProject,
              ),
              null,
              hostExplicit: current.hostExplicit || requestedHostId != null,
            );
          });

    var effectiveForm = draft.form;
    if (draft.pending == null) {
      final hostRemoved =
          target.entry.hosts.isNotEmpty &&
          !target.entry.hosts.any((h) => h.id == effectiveForm.hostId);
      if (hostRemoved) {
        effectiveForm = NewThreadForm(
          hostId: defaultHostId,
          text: effectiveForm.text,
          attachments: _restageAttachmentsForHostSwitch(
            effectiveForm.attachments,
          ),
        );
      } else if (!draft.hostExplicit &&
          !effectiveForm.hasSavedContent &&
          effectiveForm.hostId != defaultHostId) {
        effectiveForm = effectiveForm.copyWith(hostId: defaultHostId);
      }
    }

    final command = draft.pending;
    final commandHostId = command == null
        ? null
        : (draft.pendingHostId ?? effectiveForm.hostId);
    final commandHostInteractive =
        commandHostId != null &&
        (target.entry.hosts.isEmpty ||
            target.entry.hosts.any(
              (host) => host.id == commandHostId && host.isInteractive,
            ));
    if (command != null &&
        commandHostId != null &&
        commandHostInteractive &&
        ref.mounted) {
      final hostConn = _connectionForHost(commandHostId);
      if (hostConn != null) {
        try {
          final receipt = await hostConn.drafts.receipt(command.commandId);
          if (receipt != null && ref.mounted) {
            final resolved = await _saveReceipt(command, receipt);
            return NewThreadDraftState(
              form: resolved.form,
              pending: resolved.pending,
              pendingHostId: resolved.pendingHostId,
              receipt: resolved.pending == null ? receipt : null,
              receiptThreadRef: resolved.pending == null
                  ? HostScopedId(commandHostId, receipt.threadId)
                  : null,
            );
          }
        } on MobileRpcFailure catch (error) {
          if (error.problem.code == 'RESOURCE_NOT_AVAILABLE' && ref.mounted) {
            return _inaccessible(command);
          }
        } catch (_) {
          // Preserve the original command for another lookup.
        }
      }
    }
    return NewThreadDraftState(
      form: effectiveForm,
      pending: command,
      pendingHostId: commandHostId,
      notice: keptExisting
          ? '此主机已有草稿，切换前的内容已保存在原主机。'
          : transfer?.hasAttachments == true
          ? '图片已保存在原主机草稿。'
          : null,
    );
  }

  /// 切换草稿的目标执行主机：清空旧主机专属选择，保留输入文本与本地附件副本并落盘。
  /// 仅当实际切换了目标主机时返回 `true`；若处于发送中、存在待确认命令或目标主机未变化则返回 `false`。
  Future<bool> selectHost(String hostId) async {
    if (!ref.mounted || hostId.isEmpty) return false;
    final current = state.value;
    if (current == null ||
        current.working ||
        current.pending != null ||
        current.form.hostId == hostId) {
      return false;
    }
    final nextForm = NewThreadForm(
      hostId: hostId,
      text: current.form.text,
      attachments: _restageAttachmentsForHostSwitch(current.form.attachments),
    );
    state = AsyncData(
      NewThreadDraftState(
        form: nextForm,
        pending: current.pending,
        pendingHostId: current.pendingHostId,
      ),
    );
    try {
      await _store._update(
        (draft) => _DraftRecord(
          nextForm,
          draft.pending,
          pendingHostId: draft.pendingHostId,
          hostExplicit: true,
        ),
      );
    } catch (_) {
      if (ref.mounted && identical(state.value?.form, nextForm)) {
        _notice('暂时无法保存草稿。');
      }
    }
    return true;
  }

  void edit(NewThreadForm form) {
    if (!ref.mounted) return;
    final current = state.value;
    if (current == null || current.working) return;
    state = AsyncData(
      NewThreadDraftState(
        form: form,
        pending: current.pending,
        pendingHostId: current.pendingHostId,
      ),
    );
    unawaited(_saveEdit(form));
  }

  Future<void> _saveEdit(NewThreadForm form) async {
    try {
      await _store._update(
        (draft) => _DraftRecord(
          form,
          draft.pending,
          pendingHostId: draft.pendingHostId,
          hostExplicit: draft.hostExplicit || form.hostId != draft.form.hostId,
        ),
      );
    } catch (_) {
      if (ref.mounted && identical(state.value?.form, form)) {
        _notice('暂时无法保存草稿。');
      }
    }
  }

  Future<void> submit(
    NewThreadForm form, {
    String? effort,
    bool? fast,
    bool? ultracode,
    bool? planMode,
    List<MobileThreadReference>? references,
    List<String>? attachmentIds,
  }) async {
    final hostConn = _connectionForHost(form.hostId);
    if (hostConn == null || state.value?.pending != null || !_begin()) {
      return;
    }
    try {
      final supported = connectionSupportsComposerControls(hostConn);
      final supportsAttachments = connectionSupportsAttachments(hostConn);
      if ((form.worktree != null || form.worktreeId != null) &&
          !connectionSupportsProjectWorktrees(hostConn)) {
        _notice('当前主机暂不支持选择 worktree，请切换到项目文件夹。');
        return;
      }
      final normalizedEffort = effort?.trim();
      final effectivePlanMode = supported && (planMode ?? form.planMode);
      final command = MobileDraftCreateParams(
        commandId: const Uuid().v4(),
        projectId: form.projectId!,
        instanceId: form.instanceId!,
        modelId: form.modelId,
        permissionMode: form.permissionMode!,
        text: form.text,
        worktree: form.worktree,
        worktreeId: form.worktreeId,
        effort:
            supported && normalizedEffort != null && normalizedEffort.isNotEmpty
            ? normalizedEffort
            : null,
        fast: supported && fast == true ? true : null,
        ultracode: supported && ultracode == true ? true : null,
        planMode: effectivePlanMode ? true : null,
        references: supported && references != null && references.isNotEmpty
            ? references
            : null,
        attachmentIds:
            supportsAttachments &&
                attachmentIds != null &&
                attachmentIds.isNotEmpty
            ? attachmentIds
            : null,
      );
      final retained = await _store._update(
        (draft) => draft.pending == null
            ? _DraftRecord(
                form,
                command,
                pendingHostId: form.hostId,
                hostExplicit: true,
              )
            : draft,
      );
      if (!ref.mounted) return;
      state = AsyncData(
        NewThreadDraftState(
          form: retained.form,
          pending: retained.pending,
          pendingHostId: retained.pendingHostId,
          working: true,
        ),
      );
      if (retained.pending?.commandId == command.commandId) {
        await _transmit(
          command,
          hostId: retained.pendingHostId ?? form.hostId,
          hostConn: hostConn,
        );
      }
    } catch (_) {
      _notice('首发操作未能保存或确认。');
    } finally {
      _end();
    }
  }

  Future<void> check({bool retry = false}) async {
    final current = state.value;
    final command = current?.pending;
    if (command == null) return;
    final commandHostId = current!.pendingHostId ?? current.form.hostId;
    final hostConn = _connectionForHost(commandHostId);
    if (hostConn == null || !_begin()) return;
    try {
      final receipt = await hostConn.drafts.receipt(command.commandId);
      if (receipt != null) {
        await _accept(command, receipt, hostId: commandHostId);
      } else if (retry) {
        await _transmit(command, hostId: commandHostId, hostConn: hostConn);
      }
    } on MobileRpcFailure catch (error) {
      if (error.problem.code == 'RESOURCE_NOT_AVAILABLE' && ref.mounted) {
        await _showInaccessible(command);
      } else {
        _notice(error.problem.message);
      }
    } catch (_) {
      _notice('暂时无法确认，可以稍后查回执。');
    } finally {
      _end();
    }
  }

  Future<void> _transmit(
    MobileDraftCreateParams command, {
    required String hostId,
    required MobileConnection hostConn,
  }) async {
    try {
      await _accept(
        command,
        await hostConn.drafts.create(command),
        hostId: hostId,
      );
    } on MobileRpcFailure catch (error) {
      if (error.problem.code == 'RESOURCE_NOT_AVAILABLE' && ref.mounted) {
        await _showInaccessible(command);
      } else if (error.problem.retryable == true) {
        _notice('首发结果待确认。');
      } else {
        final draft = await _store._update(
          (draft) => draft.pending?.commandId == command.commandId
              ? _DraftRecord(draft.form, null, hostExplicit: draft.hostExplicit)
              : draft,
        );
        if (ref.mounted) {
          state = AsyncData(
            NewThreadDraftState(
              form: draft.form,
              pending: draft.pending,
              pendingHostId: draft.pendingHostId,
              notice: error.problem.message,
              selectionUnavailable:
                  error.problem.code == 'DRAFT_SELECTION_UNAVAILABLE',
            ),
          );
        }
      }
    } catch (_) {
      _notice('首发结果待确认。');
    }
  }

  Future<_DraftRecord> _saveReceipt(
    MobileDraftCreateParams command,
    MobileDraftReceipt receipt,
  ) {
    if (receipt.commandId != command.commandId ||
        receipt.projectId != command.projectId) {
      throw const FormatException('Unexpected draft receipt');
    }
    return _complete(command);
  }

  Future<_DraftRecord> _complete(MobileDraftCreateParams command) async {
    var removedAttachments = const <DraftAttachmentRecord>[];
    final updated = await _store._update((draft) {
      if (!ref.mounted || draft.pending?.commandId != command.commandId) {
        return draft;
      }
      final matched = draft.form.matches(
        command,
        commandHostId: draft.pendingHostId,
      );
      if (matched) removedAttachments = draft.form.attachments;
      final form = matched ? const NewThreadForm() : draft.form;
      return _DraftRecord(
        form,
        null,
        hostExplicit: matched ? false : draft.hostExplicit,
      );
    });
    if (removedAttachments.isNotEmpty) {
      final cache = ref.read(attachmentCacheProvider);
      for (final item in removedAttachments) {
        if (item.draftFileName case final fileName?) {
          unawaited(cache.deleteDraftFile(target.computerKey, fileName));
        }
      }
    }
    return updated;
  }

  Future<NewThreadDraftState> _inaccessible(
    MobileDraftCreateParams command,
  ) async {
    final draft = await _complete(command);
    return NewThreadDraftState(
      form: draft.form,
      pending: draft.pending,
      pendingHostId: draft.pendingHostId,
      notice: '首发已受理，原会话暂不可访问。',
    );
  }

  Future<void> _showInaccessible(MobileDraftCreateParams command) async {
    try {
      final draft = await _inaccessible(command);
      if (ref.mounted) state = AsyncData(draft);
    } catch (_) {
      _notice('原会话暂不可访问，本机待确认记录暂时无法更新。');
    }
  }

  Future<void> _accept(
    MobileDraftCreateParams command,
    MobileDraftReceipt receipt, {
    required String hostId,
  }) async {
    if (!ref.mounted) return;
    final draft = await _saveReceipt(command, receipt);
    if (ref.mounted) {
      state = AsyncData(
        NewThreadDraftState(
          form: draft.form,
          pending: draft.pending,
          pendingHostId: draft.pendingHostId,
          receipt: draft.pending == null ? receipt : null,
          receiptThreadRef: draft.pending == null
              ? HostScopedId(hostId, receipt.threadId)
              : null,
        ),
      );
    }
  }

  bool _begin() {
    final current = state.value;
    if (!ref.mounted || current == null || current.working) return false;
    state = AsyncData(
      NewThreadDraftState(
        form: current.form,
        pending: current.pending,
        pendingHostId: current.pendingHostId,
        working: true,
      ),
    );
    return true;
  }

  void _end() {
    if (!ref.mounted) return;
    final current = state.value;
    if (current?.working != true) return;
    state = AsyncData(
      NewThreadDraftState(
        form: current!.form,
        pending: current.pending,
        pendingHostId: current.pendingHostId,
        notice: current.notice,
      ),
    );
  }

  void _notice(String notice) {
    if (!ref.mounted || state.value == null) return;
    final current = state.requireValue;
    state = AsyncData(
      NewThreadDraftState(
        form: current.form,
        pending: current.pending,
        pendingHostId: current.pendingHostId,
        working: current.working,
        notice: notice,
      ),
    );
  }
}
