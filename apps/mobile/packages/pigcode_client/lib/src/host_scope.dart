import 'dart:typed_data';

import 'package:pigcode_transport/pigcode_transport.dart';

import '../composer_commands.dart';
import '../draft_commands.dart';
import '../host_rpc.dart';
import '../mention_commands.dart';
import '../pending_requests.dart';
import '../queued_messages.dart';
import '../run_changes.dart';
import '../run_commands.dart';
import '../sidebar.dart';
import '../timeline.dart';
import 'agent_manage.dart';
import 'attachments.dart';
import 'computer_summary.dart';
import 'plugin_manage.dart';
import 'preview.dart';
import 'project_manage.dart';
import 'schedule_manage.dart';
import 'terminal.dart';
import 'workbench.dart';
import 'workbench_write.dart';

/// 单台目标主机（本地或经桌面端代理的远端主机）的隔离业务作用域，
/// 将所有领域客户端、侧边栏与时间线生命周期绑定到对应的 [ScopedHostRequests]。
class MobileHostScope {
  MobileHostScope({
    required this.hostId,
    required HostRequests rootRpc,
    this.computerId = '',
    this.computerName = '',
    this.supportsSidebar = true,
    this.supportsSidebarCommands = true,
    this.supportsTimeline = true,
    this.supportsRunCommands = true,
    this.supportsRequestCommands = true,
    this.supportsDraftCommands = true,
    this.supportsQueueCommands = true,
    this.supportsTimelineResume = true,
    this.supportsRunChanges = true,
    this.supportsComposerControls = true,
    this.supportsComposerMentions = true,
    this.supportsAttachments = true,
    this.supportsWorkbenchRead = true,
    this.supportsWorkbenchWrite = true,
    this.supportsPreviewTunnel = true,
    this.supportsTerminal = true,
    this.supportsProjectManage = true,
    this.supportsProjectWorktrees = true,
    this.supportsAgentManage = true,
    this.supportsScheduleManage = true,
    this.supportsPluginManage = true,
    this.supportsComputerSummary = true,
  }) : rpc = ScopedHostRequests(rootRpc, hostId);

  final String hostId;
  final HostRequests rpc;
  final String computerId;
  final String computerName;
  final bool supportsSidebar;
  final bool supportsSidebarCommands;
  final bool supportsTimeline;
  final bool supportsRunCommands;
  final bool supportsRequestCommands;
  final bool supportsDraftCommands;
  final bool supportsQueueCommands;
  final bool supportsTimelineResume;
  final bool supportsRunChanges;
  final bool supportsComposerControls;
  final bool supportsComposerMentions;
  final bool supportsAttachments;
  final bool supportsWorkbenchRead;
  final bool supportsWorkbenchWrite;
  final bool supportsPreviewTunnel;
  final bool supportsTerminal;
  final bool supportsProjectManage;
  final bool supportsProjectWorktrees;
  final bool supportsAgentManage;
  final bool supportsScheduleManage;
  final bool supportsPluginManage;
  final bool supportsComputerSummary;

  bool get isLocal => hostId == localHostId;
  bool get isDisposed => _disposed;

  late final MobileRunCommands runCommands = MobileRunCommands(rpc);
  late final MobileSidebarCommands sidebarCommands = MobileSidebarCommands(rpc);
  late final MobileRunChanges changes = MobileRunChanges(rpc);
  late final MobileDraftCommands drafts = MobileDraftCommands(rpc);
  late final MobileComposerCommands composer = MobileComposerCommands(rpc);
  late final MobileMentionCommands mentions = MobileMentionCommands(rpc);
  late final MobileAttachmentCommands attachments = MobileAttachmentCommands(
    rpc,
    supportsAttachments: supportsAttachments,
  );
  late final MobileWorkbenchCommands workbench = MobileWorkbenchCommands(
    rpc,
    supportsWorkbenchRead: supportsWorkbenchRead,
  );
  late final MobileWorkbenchWriteClient workbenchWrite =
      MobileWorkbenchWriteClient(
        rpc,
        supportsWorkbenchWrite: supportsWorkbenchWrite,
      );
  late final MobilePreviewCommands preview = MobilePreviewCommands(
    rpc,
    supportsPreviewTunnel: supportsPreviewTunnel,
  );
  late final MobileTerminalClient terminal = MobileTerminalClient(
    rpc,
    supportsTerminal: supportsTerminal,
  );
  late final MobileProjectManageClient projects = MobileProjectManageClient(
    rpc,
    supportsProjectManage: supportsProjectManage,
  );
  late final MobileProjectWorktreesClient projectWorktrees =
      MobileProjectWorktreesClient(rpc, supported: supportsProjectWorktrees);
  late final MobileAgentManageClient agents = MobileAgentManageClient(
    rpc,
    supportsAgentManage: supportsAgentManage,
  );
  late final MobileScheduleManageClient schedules = MobileScheduleManageClient(
    rpc,
    supportsScheduleManage: supportsScheduleManage,
  );
  late final MobilePluginManageClient plugins = MobilePluginManageClient(
    rpc,
    supportsPluginManage: supportsPluginManage,
  );
  late final MobileSummaryClient summary = MobileSummaryClient(
    rpc,
    supportsComputerSummary: supportsComputerSummary,
    computerId: computerId,
    computerName: computerName,
  );
  late final MobileQueueCommands queue = MobileQueueCommands(rpc);
  late final MobilePendingRequests pendingRequests = MobilePendingRequests(rpc);

  Future<MobileSidebar>? _sidebar;
  MobileSidebar? _activeSidebar;
  int _sidebarEpoch = 0;
  Future<void>? _sidebarClosing;

  Future<MobileTimeline>? _timeline;
  MobileTimeline? _activeTimeline;
  String? _selectedThread;
  int _timelineEpoch = 0;
  Future<void>? _timelineClosing;

  bool _disposed = false;

  Future<MobileAttachmentRef> uploadAttachment({
    required Uint8List bytes,
    required String mimeType,
    String? fileName,
    int? width,
    int? height,
    void Function(MobileAttachmentUploadProgress)? onProgress,
    MobileAttachmentCancelToken? cancelToken,
  }) => attachments.uploadAttachment(
    bytes: bytes,
    mimeType: mimeType,
    fileName: fileName,
    width: width,
    height: height,
    onProgress: onProgress,
    cancelToken: cancelToken,
  );

  Future<MobileAttachmentReadData> readAttachmentThumb(
    String attachmentId, {
    String? threadId,
  }) => attachments.readAttachmentThumb(attachmentId, threadId: threadId);

  Future<MobileAttachmentReadData> readAttachmentFull(
    String attachmentId, {
    String? threadId,
    void Function(int received, int total)? onProgress,
  }) => attachments.readAttachmentFull(
    attachmentId,
    threadId: threadId,
    onProgress: onProgress,
  );

  Future<MobileDirectoryListing> listDirectory({
    required String threadId,
    String path = '',
    int offset = 0,
    int? limit,
  }) => workbench.listDirectory(
    threadId: threadId,
    path: path,
    offset: offset,
    limit: limit,
  );

  Future<MobileFileChunk> readFile({
    required String threadId,
    required String path,
    int offset = 0,
    int? length,
    String mode = 'auto',
    String variant = 'full',
  }) => workbench.readFile(
    threadId: threadId,
    path: path,
    offset: offset,
    length: length,
    mode: mode,
    variant: variant,
  );

  Future<MobileFileImageData> readFileImage({
    required String threadId,
    required String path,
    String variant = 'full',
    void Function(int received, int total)? onProgress,
  }) => workbench.readFileImage(
    threadId: threadId,
    path: path,
    variant: variant,
    onProgress: onProgress,
  );

  Future<MobileSearchResult> searchFiles({
    required String threadId,
    required String query,
    String? glob,
    int? limit,
  }) => workbench.searchFiles(
    threadId: threadId,
    query: query,
    glob: glob,
    limit: limit,
  );

  Future<MobilePrStatusResult> getPrStatus({required String threadId}) =>
      workbench.getPrStatus(threadId: threadId);

  Future<MobilePreviewStatus> getPreviewStatus({String? threadId}) =>
      preview.getStatus(threadId: threadId);

  Future<MobilePreviewFetchResponse> fetchPreview({
    required String url,
    String method = 'GET',
    Map<String, String>? headers,
    Uint8List? bodyBytes,
    String? requestId,
  }) => preview.fetch(
    url: url,
    method: method,
    headers: headers,
    bodyBytes: bodyBytes,
    requestId: requestId,
  );

  Future<MobilePreviewBodyChunk> readPreviewBody({
    required String bodyStreamId,
    required int offset,
    int? length,
  }) => preview.readBody(
    bodyStreamId: bodyStreamId,
    offset: offset,
    length: length,
  );

  Future<void> closePreviewBody(String bodyStreamId) =>
      preview.closeBody(bodyStreamId);

  Stream<Uint8List> streamPreviewBody(
    String bodyStreamId, {
    int chunkBytes = mobilePreviewChunkBytes,
  }) => preview.streamBody(bodyStreamId, chunkBytes: chunkBytes);

  Future<MobileSidebar> openSidebar() {
    if (!supportsSidebar) {
      return Future.error(const ConnectionFailure('update-desktop'));
    }
    if (_disposed) {
      return Future.error(const ConnectionFailure('closed'));
    }
    final existing = _sidebar;
    if (existing != null) return existing;
    final epoch = ++_sidebarEpoch;
    final closeToAwait = _sidebarClosing;
    late final Future<MobileSidebar> next;
    next = _openSidebar(epoch, closeToAwait).catchError((
      Object error,
      StackTrace stack,
    ) {
      if (identical(_sidebar, next)) _sidebar = null;
      Error.throwWithStackTrace(error, stack);
    });
    return _sidebar = next;
  }

  Future<MobileSidebar> _openSidebar(
    int epoch,
    Future<void>? closeToAwait,
  ) async {
    if (closeToAwait != null) {
      try {
        await closeToAwait;
      } catch (_) {}
      if (_disposed || epoch != _sidebarEpoch) {
        throw const ConnectionFailure('closed');
      }
    }
    final sidebar = await MobileSidebar.open(rpc);
    if (_disposed || epoch != _sidebarEpoch) {
      await sidebar.close();
      throw const ConnectionFailure('closed');
    }
    _activeSidebar = sidebar;
    return sidebar;
  }

  Future<void> closeSidebar() {
    _sidebarEpoch++;
    _sidebar = null;
    final active = _activeSidebar;
    _activeSidebar = null;
    if (active == null) return _sidebarClosing ?? Future.value();
    return _enqueueSidebarClose(active);
  }

  Future<void> _enqueueSidebarClose(MobileSidebar target) {
    final previousClose = _sidebarClosing;
    late final Future<void> nextClose;
    nextClose =
        () async {
          if (previousClose != null) {
            try {
              await previousClose;
            } catch (_) {}
          }
          try {
            await target.close();
          } catch (_) {
            // 忽略已失败或已关闭的侧边栏清理异常。
          }
        }().whenComplete(() {
          if (identical(_sidebarClosing, nextClose)) _sidebarClosing = null;
        });
    return _sidebarClosing = nextClose;
  }

  Future<MobileTimeline> openTimeline(
    String threadId, {
    TimelineSnapshot? resumeFrom,
  }) {
    if (!supportsTimeline) {
      return Future.error(const ConnectionFailure('update-desktop'));
    }
    if (_disposed) {
      return Future.error(const ConnectionFailure('closed'));
    }
    final existing = _timeline;
    if (_selectedThread == threadId && existing != null) return existing;
    final epoch = ++_timelineEpoch;
    _selectedThread = threadId;
    final active = _activeTimeline;
    _activeTimeline = null;
    final closeToAwait = active != null
        ? _enqueueTimelineClose(active)
        : _timelineClosing;
    late final Future<MobileTimeline> next;
    next = _selectTimeline(threadId, epoch, closeToAwait, resumeFrom)
        .catchError((Object error, StackTrace stack) {
          if (identical(_timeline, next)) {
            _timeline = null;
            _selectedThread = null;
          }
          Error.throwWithStackTrace(error, stack);
        });
    return _timeline = next;
  }

  Future<void> refreshTimeline() async {
    final current = _timeline;
    if (current == null || _disposed) return;
    final epoch = _timelineEpoch;
    final timeline = await current;
    if (!identical(_timeline, current) ||
        epoch != _timelineEpoch ||
        _disposed) {
      return;
    }
    await timeline.refresh();
  }

  Future<void> closeTimeline() {
    _timelineEpoch++;
    _timeline = null;
    _selectedThread = null;
    final active = _activeTimeline;
    _activeTimeline = null;
    if (active == null) return _timelineClosing ?? Future.value();
    return _enqueueTimelineClose(active);
  }

  Future<void> _enqueueTimelineClose(MobileTimeline target) {
    final previousClose = _timelineClosing;
    late final Future<void> nextClose;
    nextClose =
        () async {
          if (previousClose != null) {
            try {
              await previousClose;
            } catch (_) {}
          }
          try {
            await target.close();
          } catch (_) {
            // A failed previous subscription has no timeline to release.
          }
        }().whenComplete(() {
          if (identical(_timelineClosing, nextClose)) _timelineClosing = null;
        });
    return _timelineClosing = nextClose;
  }

  Future<MobileTimeline> _selectTimeline(
    String threadId,
    int epoch,
    Future<void>? closeToAwait,
    TimelineSnapshot? resumeFrom,
  ) async {
    if (closeToAwait != null) {
      try {
        await closeToAwait;
      } catch (_) {}
      if (_disposed || epoch != _timelineEpoch) {
        throw const ConnectionFailure('closed');
      }
    }
    final timeline = await MobileTimeline.open(
      rpc,
      threadId,
      previous: resumeFrom,
      canResume: supportsTimelineResume,
    );
    if (_disposed || epoch != _timelineEpoch) {
      await timeline.close();
      throw const ConnectionFailure('closed');
    }
    _activeTimeline = timeline;
    return timeline;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await closeTimeline();
    await closeSidebar();
  }
}
