import 'package:flutter/foundation.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_transport/pigcode_transport.dart';

/// 返回连接对应的主机 ID：普通连接为 [localHostId]，[HostScopedConnection] 为其代理目标主机 ID。
String hostIdOfConnection(MobileConnection? connection) =>
    connection is HostScopedConnection ? connection.hostId : localHostId;

/// 将 [MobileHostScope] 适配为 [MobileConnection] 接口，供当前依赖 [MobileConnection] 的
/// 时间线 / Worktree 等子页面在远端主机作用域下安全收发 RPC 与已读回执。
final class HostScopedConnection implements MobileConnection {
  HostScopedConnection({required this.parent, required this.scope, this.host});

  final MobileConnection parent;
  final MobileHostScope scope;
  final MobileHostDescriptor? host;

  String get hostId => scope.hostId;

  @override
  bool get isDirect => parent.isDirect;

  @override
  String get computerId =>
      scope.computerId.isNotEmpty ? scope.computerId : parent.computerId;

  @override
  String get computerName =>
      host?.name ??
      (scope.computerName.isNotEmpty
          ? scope.computerName
          : parent.computerName);

  @override
  ComputerProfile get computer => parent.computer;

  @override
  String get deviceId => parent.deviceId;

  @override
  bool get supportsSidebar => scope.supportsSidebar;

  @override
  bool get supportsSidebarCommands => scope.supportsSidebarCommands;

  @override
  bool get supportsTimeline => scope.supportsTimeline;

  @override
  bool get supportsRunCommands => scope.supportsRunCommands;

  @override
  bool get supportsRequestCommands => scope.supportsRequestCommands;

  @override
  bool get supportsDraftCommands => scope.supportsDraftCommands;

  @override
  bool get supportsQueueCommands => scope.supportsQueueCommands;

  @override
  bool get supportsTimelineResume => scope.supportsTimelineResume;

  @override
  bool get supportsRunChanges => scope.supportsRunChanges;

  @override
  bool get supportsComposerControls => scope.supportsComposerControls;

  @override
  bool get supportsComposerMentions => scope.supportsComposerMentions;

  @override
  bool get supportsAttachments => scope.supportsAttachments;

  @override
  bool get supportsWorkbenchRead => scope.supportsWorkbenchRead;

  @override
  bool get supportsWorkbenchWrite => scope.supportsWorkbenchWrite;

  @override
  bool get supportsPreviewTunnel => scope.supportsPreviewTunnel;

  @override
  bool get supportsTerminal => scope.supportsTerminal;

  @override
  bool get supportsProjectManage => scope.supportsProjectManage;

  @override
  bool get supportsProjectWorktrees => scope.supportsProjectWorktrees;

  @override
  bool get supportsAgentManage => scope.supportsAgentManage;

  @override
  bool get supportsScheduleManage => scope.supportsScheduleManage;

  @override
  bool get supportsPluginManage => scope.supportsPluginManage;

  @override
  bool get supportsComputerSummary => scope.supportsComputerSummary;

  @override
  bool get supportsHostProxy => false;

  @override
  MobileHostsClient get hosts => parent.hosts;

  @override
  MobileHostScope forHost(String hostId) => parent.forHost(hostId);

  @override
  Future<void> disposeHost(String hostId) => parent.disposeHost(hostId);

  @override
  MobileRunCommands get runCommands => scope.runCommands;

  @override
  MobileSidebarCommands get sidebarCommands => scope.sidebarCommands;

  @override
  MobileRunChanges get changes => scope.changes;

  @override
  MobileDraftCommands get drafts => scope.drafts;

  @override
  MobileComposerCommands get composer => scope.composer;

  @override
  MobileMentionCommands get mentions => scope.mentions;

  @override
  MobileAttachmentCommands get attachments => scope.attachments;

  @override
  MobileWorkbenchCommands get workbench => scope.workbench;

  @override
  MobileWorkbenchWriteClient get workbenchWrite => scope.workbenchWrite;

  @override
  MobilePreviewCommands get preview => scope.preview;

  @override
  MobileTerminalClient get terminal => scope.terminal;

  @override
  MobileProjectManageClient get projects => scope.projects;

  @override
  MobileProjectWorktreesClient get projectWorktrees => scope.projectWorktrees;

  @override
  MobileAgentManageClient get agents => scope.agents;

  @override
  MobileScheduleManageClient get schedules => scope.schedules;

  @override
  MobilePluginManageClient get plugins => scope.plugins;

  @override
  MobileSummaryClient get summary => scope.summary;

  @override
  MobileQueueCommands get queue => scope.queue;

  @override
  MobilePendingRequests get pendingRequests => scope.pendingRequests;

  @override
  Future<MobileAttachmentRef> uploadAttachment({
    required Uint8List bytes,
    required String mimeType,
    String? fileName,
    int? width,
    int? height,
    void Function(MobileAttachmentUploadProgress)? onProgress,
    MobileAttachmentCancelToken? cancelToken,
  }) => scope.uploadAttachment(
    bytes: bytes,
    mimeType: mimeType,
    fileName: fileName,
    width: width,
    height: height,
    onProgress: onProgress,
    cancelToken: cancelToken,
  );

  @override
  Future<MobileAttachmentReadData> readAttachmentThumb(
    String attachmentId, {
    String? threadId,
  }) => scope.readAttachmentThumb(attachmentId, threadId: threadId);

  @override
  Future<MobileAttachmentReadData> readAttachmentFull(
    String attachmentId, {
    String? threadId,
    void Function(int received, int total)? onProgress,
  }) => scope.readAttachmentFull(
    attachmentId,
    threadId: threadId,
    onProgress: onProgress,
  );

  @override
  Future<MobileDirectoryListing> listDirectory({
    required String threadId,
    String path = '',
    int offset = 0,
    int? limit,
  }) => scope.listDirectory(
    threadId: threadId,
    path: path,
    offset: offset,
    limit: limit,
  );

  @override
  Future<MobileFileChunk> readFile({
    required String threadId,
    required String path,
    int offset = 0,
    int? length,
    String mode = 'auto',
    String variant = 'full',
  }) => scope.readFile(
    threadId: threadId,
    path: path,
    offset: offset,
    length: length,
    mode: mode,
    variant: variant,
  );

  @override
  Future<MobileFileImageData> readFileImage({
    required String threadId,
    required String path,
    String variant = 'full',
    void Function(int received, int total)? onProgress,
  }) => scope.readFileImage(
    threadId: threadId,
    path: path,
    variant: variant,
    onProgress: onProgress,
  );

  @override
  Future<MobileSearchResult> searchFiles({
    required String threadId,
    required String query,
    String? glob,
    int? limit,
  }) => scope.searchFiles(
    threadId: threadId,
    query: query,
    glob: glob,
    limit: limit,
  );

  @override
  Future<MobilePrStatusResult> getPrStatus({required String threadId}) =>
      scope.getPrStatus(threadId: threadId);

  @override
  Future<MobilePreviewStatus> getPreviewStatus({String? threadId}) =>
      scope.getPreviewStatus(threadId: threadId);

  @override
  Future<MobilePreviewFetchResponse> fetchPreview({
    required String url,
    String method = 'GET',
    Map<String, String>? headers,
    Uint8List? bodyBytes,
    String? requestId,
  }) => scope.fetchPreview(
    url: url,
    method: method,
    headers: headers,
    bodyBytes: bodyBytes,
    requestId: requestId,
  );

  @override
  Future<MobilePreviewBodyChunk> readPreviewBody({
    required String bodyStreamId,
    required int offset,
    int? length,
  }) => scope.readPreviewBody(
    bodyStreamId: bodyStreamId,
    offset: offset,
    length: length,
  );

  @override
  Future<void> closePreviewBody(String bodyStreamId) =>
      scope.closePreviewBody(bodyStreamId);

  @override
  Stream<Uint8List> streamPreviewBody(
    String bodyStreamId, {
    int chunkBytes = mobilePreviewChunkBytes,
  }) => scope.streamPreviewBody(bodyStreamId, chunkBytes: chunkBytes);

  @override
  Future<MobileSidebar> openSidebar() => scope.openSidebar();

  @override
  Future<MobileTimeline> openTimeline(
    String threadId, {
    TimelineSnapshot? resumeFrom,
  }) => scope.openTimeline(threadId, resumeFrom: resumeFrom);

  @override
  Future<void> get done => parent.done;

  @override
  bool get revoked => parent.revoked;

  @override
  Future<void> reportReminderSettings(MobileReminderSettings settings) =>
      parent.reportReminderSettings(settings);

  @override
  Future<void> close() => parent.close();

  @override
  Future<void> announceRelaySaved() => parent.announceRelaySaved();

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HostScopedConnection &&
          identical(other.parent, parent) &&
          identical(other.scope, scope);

  @override
  int get hashCode =>
      Object.hash(identityHashCode(parent), identityHashCode(scope));
}
