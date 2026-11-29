import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:pigcode_transport/pigcode_transport.dart';
import 'composer_commands.dart';
import 'host_rpc.dart';
import 'draft_commands.dart';
import 'mention_commands.dart';
import 'pending_requests.dart';
import 'queued_messages.dart';
import 'reminder_models.dart';
import 'run_changes.dart';
import 'run_commands.dart';
import 'sidebar.dart';
import 'sidebar_models.dart';
import 'src/agent_manage.dart';
import 'src/attachments.dart';
import 'src/computer_summary.dart';
import 'src/host_scope.dart';
import 'src/hosts.dart';
import 'src/plugin_manage.dart';
import 'src/preview.dart';
import 'src/project_manage.dart';
import 'src/schedule_manage.dart';
import 'src/terminal.dart';
import 'src/workbench.dart';
import 'src/workbench_write.dart';
import 'timeline.dart';

export 'host_rpc.dart'
    show HostRequests, MobileRpcFailure, ScopedHostRequests, localHostId;
export 'command_models.dart';
export 'composer_commands.dart';
export 'composer_models.dart';
export 'draft_commands.dart';
export 'draft_models.dart';
export 'mention_commands.dart';
export 'mention_models.dart';
export 'run_change_models.dart';
export 'run_changes.dart';
export 'run_commands.dart';
export 'pending_requests.dart';
export 'request_models.dart';
export 'queued_messages.dart';
export 'queue_models.dart';
export 'reminder_models.dart';
export 'sidebar.dart';
export 'sidebar_models.dart';
export 'src/agent_manage.dart';
export 'src/attachments.dart';
export 'src/computer_summary.dart';
export 'src/host_scope.dart';
export 'src/hosts.dart';
export 'src/plugin_manage.dart';
export 'src/preview.dart';
export 'src/project_manage.dart';
export 'src/schedule_manage.dart';
export 'src/terminal.dart';
export 'src/workbench.dart';
export 'src/workbench_write.dart';
export 'timeline.dart';
export 'timeline_turns.dart';
export 'timeline_models.dart';

const mobileProtocolVersion = 1;
const mobileClientFeatures = <String>[
  'connection.status',
  'relay.saveReceipt',
  'sidebar.read',
  'sidebar.write',
  'sidebar.presentation',
  'timeline.read',
  'timeline.resume',
  'changes.read',
  'connection.revocation',
  'reminders.status',
  'reminders.apns',
  'run.write',
  'request.write',
  'draft.write',
  'queue.write',
  'composer.controls',
  'composer.mentions',
  'composer.attachments',
  'workbench.read',
  'workbench.write',
  'preview.tunnel',
  'terminal',
  'projects.manage',
  'projects.worktrees',
  'agents.manage',
  'schedules.manage',
  'plugins.manage',
  'computer.summary',
  'hosts.proxy',
];

class MobileConnection {
  MobileConnection.fromLink({
    required SecureLink link,
    required this.computerId,
    required this.computerName,
    required this.computer,
    required this.deviceId,
    this._acceptsRelayReceipt = false,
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
    this.supportsHostProxy = false,
    this._reportsReminderSettings = false,
    this._registersApns = false,
  }) : _link = link,
       _rpc = HostRpc(link);

  final SecureLink _link;
  bool get isDirect => _link.isDirect;
  final String computerId;
  final String computerName;
  final ComputerProfile computer;
  final bool _acceptsRelayReceipt;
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
  final bool supportsHostProxy;
  final bool _reportsReminderSettings;
  final bool _registersApns;
  final String deviceId;
  final HostRpc _rpc;
  final _scopes = <String, MobileHostScope>{};
  MobileHostsClient? _hosts;
  bool _closed = false;
  Future<void>? _closing;

  MobileHostsClient get hosts {
    final existing = _hosts;
    if (existing != null) return existing;
    final client = MobileHostsClient(_rpc, supported: supportsHostProxy);
    if (_closed) {
      unawaited(client.dispose());
    }
    return _hosts = client;
  }

  MobileHostScope get _localScope => forHost(localHostId);

  MobileHostScope forHost(String hostId) {
    if (_closed) {
      throw const ConnectionFailure('closed');
    }
    if (hostId.isEmpty) {
      throw ArgumentError.value(hostId, 'hostId', 'must not be empty');
    }
    final existing = _scopes[hostId];
    if (existing != null && !existing.isDisposed) {
      return existing;
    }
    final isLocal = hostId == localHostId;
    final scope = MobileHostScope(
      hostId: hostId,
      rootRpc: _rpc,
      computerId: isLocal ? computerId : '',
      computerName: isLocal ? computerName : '',
      supportsSidebar: supportsSidebar,
      supportsSidebarCommands: supportsSidebarCommands,
      supportsTimeline: supportsTimeline,
      supportsRunCommands: supportsRunCommands,
      supportsRequestCommands: supportsRequestCommands,
      supportsDraftCommands: supportsDraftCommands,
      supportsQueueCommands: supportsQueueCommands,
      supportsTimelineResume: supportsTimelineResume,
      supportsRunChanges: supportsRunChanges,
      supportsComposerControls: supportsComposerControls,
      supportsComposerMentions: supportsComposerMentions,
      supportsAttachments: supportsAttachments,
      supportsWorkbenchRead: supportsWorkbenchRead,
      supportsWorkbenchWrite: supportsWorkbenchWrite,
      supportsPreviewTunnel: supportsPreviewTunnel,
      supportsTerminal: supportsTerminal,
      supportsProjectManage: supportsProjectManage,
      supportsProjectWorktrees: supportsProjectWorktrees,
      supportsAgentManage: supportsAgentManage,
      supportsScheduleManage: supportsScheduleManage,
      supportsPluginManage: supportsPluginManage,
      supportsComputerSummary: supportsComputerSummary,
    );
    _scopes[hostId] = scope;
    return scope;
  }

  Future<void> disposeHost(String hostId) async {
    if (hostId == localHostId || hostId.isEmpty) return;
    final scope = _scopes.remove(hostId);
    if (scope != null) {
      await scope.dispose();
    }
  }

  MobileRunCommands get runCommands => _localScope.runCommands;
  MobileSidebarCommands get sidebarCommands => _localScope.sidebarCommands;
  MobileRunChanges get changes => _localScope.changes;
  MobileDraftCommands get drafts => _localScope.drafts;
  MobileComposerCommands get composer => _localScope.composer;
  MobileMentionCommands get mentions => _localScope.mentions;
  MobileAttachmentCommands get attachments => _localScope.attachments;
  MobileWorkbenchCommands get workbench => _localScope.workbench;
  MobileWorkbenchWriteClient get workbenchWrite => _localScope.workbenchWrite;
  MobilePreviewCommands get preview => _localScope.preview;
  MobileTerminalClient get terminal => _localScope.terminal;
  MobileProjectManageClient get projects => _localScope.projects;
  MobileProjectWorktreesClient get projectWorktrees =>
      _localScope.projectWorktrees;
  MobileAgentManageClient get agents => _localScope.agents;
  MobileScheduleManageClient get schedules => _localScope.schedules;
  MobilePluginManageClient get plugins => _localScope.plugins;
  MobileSummaryClient get summary => _localScope.summary;
  MobileQueueCommands get queue => _localScope.queue;
  MobilePendingRequests get pendingRequests => _localScope.pendingRequests;

  Future<MobileAttachmentRef> uploadAttachment({
    required Uint8List bytes,
    required String mimeType,
    String? fileName,
    int? width,
    int? height,
    void Function(MobileAttachmentUploadProgress)? onProgress,
    MobileAttachmentCancelToken? cancelToken,
  }) => _localScope.uploadAttachment(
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
  }) => _localScope.readAttachmentThumb(attachmentId, threadId: threadId);

  Future<MobileAttachmentReadData> readAttachmentFull(
    String attachmentId, {
    String? threadId,
    void Function(int received, int total)? onProgress,
  }) => _localScope.readAttachmentFull(
    attachmentId,
    threadId: threadId,
    onProgress: onProgress,
  );

  Future<MobileDirectoryListing> listDirectory({
    required String threadId,
    String path = '',
    int offset = 0,
    int? limit,
  }) => _localScope.listDirectory(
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
  }) => _localScope.readFile(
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
  }) => _localScope.readFileImage(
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
  }) => _localScope.searchFiles(
    threadId: threadId,
    query: query,
    glob: glob,
    limit: limit,
  );

  Future<MobilePrStatusResult> getPrStatus({required String threadId}) =>
      _localScope.getPrStatus(threadId: threadId);

  Future<MobilePreviewStatus> getPreviewStatus({String? threadId}) =>
      _localScope.getPreviewStatus(threadId: threadId);

  Future<MobilePreviewFetchResponse> fetchPreview({
    required String url,
    String method = 'GET',
    Map<String, String>? headers,
    Uint8List? bodyBytes,
    String? requestId,
  }) => _localScope.fetchPreview(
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
  }) => _localScope.readPreviewBody(
    bodyStreamId: bodyStreamId,
    offset: offset,
    length: length,
  );

  Future<void> closePreviewBody(String bodyStreamId) =>
      _localScope.closePreviewBody(bodyStreamId);

  Stream<Uint8List> streamPreviewBody(
    String bodyStreamId, {
    int chunkBytes = mobilePreviewChunkBytes,
  }) => _localScope.streamPreviewBody(bodyStreamId, chunkBytes: chunkBytes);

  Future<MobileSidebar> openSidebar() {
    if (_closed) return Future.error(const ConnectionFailure('closed'));
    return _localScope.openSidebar();
  }

  Future<MobileTimeline> openTimeline(
    String threadId, {
    TimelineSnapshot? resumeFrom,
  }) {
    if (_closed) return Future.error(const ConnectionFailure('closed'));
    return _localScope.openTimeline(threadId, resumeFrom: resumeFrom);
  }

  Future<void> get done => _rpc.done;
  bool get revoked => _rpc.revoked;

  Future<void> reportReminderSettings(MobileReminderSettings settings) async {
    if (_reportsReminderSettings) {
      final report = settings.toJson();
      if (settings.apns == null) report.remove('apns');
      if (_registersApns) {
        final result = await _rpc.call(MobileReminderMethods.configure, report);
        if (result is! Map || result['saved'] != true) {
          throw const ConnectionFailure('reminders-not-saved');
        }
        return;
      }
      report.remove('apns');
      await _link.send({'type': MobileReminderMethods.report, ...report});
    }
  }

  Future<void> close() {
    final inFlight = _closing;
    if (inFlight != null) return inFlight;
    _closed = true;
    return _closing = _closeInternal();
  }

  Future<void> _closeInternal() async {
    final hostsClient = _hosts;
    if (hostsClient != null) {
      await hostsClient.dispose();
    }
    final scopes = List<MobileHostScope>.of(_scopes.values);
    _scopes.clear();
    await _link.close();
    for (final scope in scopes) {
      await scope.dispose();
    }
  }

  /// Send only after the app has stored the approved profile. A later resume
  /// announces the stored revision again if the connection was interrupted.
  Future<void> announceRelaySaved() async {
    if (!_acceptsRelayReceipt) return;
    if (computer.relayRevision case final revision?) {
      try {
        await _link.send({
          'type': 'device.relaySaved',
          'relayRevision': revision,
        });
      } catch (_) {
        // The stored profile can be acknowledged again on its next connection.
      }
    }
  }

  static Future<MobileConnection> pair({
    required PairingInvite invite,
    required NoiseIdentity identity,
    required String deviceName,
    required String platform,
    required void Function(String) showVerificationCode,
    HttpClient? client,
  }) => _withDesktopConfirmation(
    invite: invite,
    identity: identity,
    client: client,
    handshake: {
      'type': 'device.pair',
      'secret': invite.secret,
      'name': deviceName,
      'platform': platform,
    },
    showVerificationCode: showVerificationCode,
  );

  static Future<MobileConnection> updateRelay({
    required ComputerProfile computer,
    required PairingInvite invite,
    required NoiseIdentity identity,
    required void Function(String) showVerificationCode,
    HttpClient? client,
  }) async {
    if (computer.computerKey != invite.computer.computerKey) {
      throw const ConnectionFailure('computer-key-changed');
    }
    return _withDesktopConfirmation(
      invite: invite,
      identity: identity,
      client: client,
      handshake: {'type': 'device.updateRelay', 'secret': invite.secret},
      showVerificationCode: showVerificationCode,
    );
  }

  static Future<MobileConnection> _withDesktopConfirmation({
    required PairingInvite invite,
    required NoiseIdentity identity,
    required Map<String, Object> handshake,
    required void Function(String) showVerificationCode,
    HttpClient? client,
  }) => _connect(
    invite.computer,
    identity,
    client: client,
    handshake: handshake,
    confirm: (link) async {
      await link.send({'type': 'device.confirm'});
      final prompt = await link.receive();
      if (prompt['type'] != 'device.check') {
        throw const ConnectionFailure('authentication-failed');
      }
      showVerificationCode(link.verificationCode);
      final remaining = invite.expiresAt.difference(DateTime.now());
      if (remaining.isNegative) throw const ConnectionFailure('expired');
      final approval = await link.receive(timeout: remaining);
      if (approval['type'] != 'device.approved') {
        throw const ConnectionFailure('authentication-failed');
      }
      return approval['relayRevision'] as String?;
    },
  );

  static Future<MobileConnection> resume(
    ComputerProfile computer,
    NoiseIdentity identity, {
    HttpClient? client,
  }) => _connect(
    computer,
    identity,
    client: client,
    handshake: {'type': 'device.connect', 'revocationNotice': true},
  );

  static List<String> _parseLanAddresses(Object? raw) {
    if (raw is! List) return const [];
    return raw.whereType<String>().toList(growable: false);
  }

  static bool _sameStrings(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static Future<({Map<String, dynamic> welcome, List<String> lanAddresses})>
  _hello(SecureLink link) async {
    await link.send({
      'type': 'mobile.hello',
      'minVersion': mobileProtocolVersion,
      'maxVersion': mobileProtocolVersion,
      'features': mobileClientFeatures,
    });
    final welcome = await link.receive();
    if (welcome['type'] == 'mobile.incompatible') {
      final min = welcome['minVersion'];
      final max = welcome['maxVersion'];
      if (min is int && min > mobileProtocolVersion) {
        throw const ConnectionFailure('update-phone');
      }
      if (max is int && max < mobileProtocolVersion) {
        throw const ConnectionFailure('update-desktop');
      }
    }
    if (welcome['type'] != 'mobile.welcome' ||
        welcome['version'] != mobileProtocolVersion ||
        !(welcome['features'] as List).contains('connection.status')) {
      throw const ConnectionFailure('incompatible');
    }
    return (
      welcome: welcome,
      lanAddresses: _parseLanAddresses(welcome['lanAddresses']),
    );
  }

  static Future<MobileConnection> _connect(
    ComputerProfile computer,
    NoiseIdentity identity, {
    required Map<String, Object> handshake,
    required HttpClient? client,
    Future<String?> Function(SecureLink)? confirm,
  }) async {
    var link = await SecureLink.connect(
      computer,
      identity,
      handshake,
      client: client,
    );
    try {
      final revision = confirm == null
          ? computer.relayRevision
          : await confirm(link);
      var negotiated = await _hello(link);
      final discoveredLan = negotiated.lanAddresses;

      // 若本次走的是中继且 Host 通告了新的局域网地址，立即尝试 450ms 内切换为局域网 Noise 直连。
      if (client == null &&
          !link.isDirect &&
          discoveredLan.isNotEmpty &&
          !_sameStrings(discoveredLan, computer.lanAddresses)) {
        try {
          final directLink = await SecureLink.connectDirect(
            discoveredLan,
            computerKey: computer.computerKey,
            identity: identity,
            handshake: const {
              'type': 'device.connect',
              'revocationNotice': true,
            },
            timeout: const Duration(milliseconds: 450),
          );
          try {
            negotiated = await _hello(directLink);
            await link.close();
            link = directLink;
          } catch (_) {
            await directLink.close();
          }
        } on ConnectionFailure catch (failure) {
          if (failure.code == 'device-revoked') rethrow;
        } catch (_) {
          // 局域网不可达时继续平滑使用已建好的中继连接。
        }
      }

      final welcome = negotiated.welcome;
      final finalLan = negotiated.lanAddresses.isNotEmpty
          ? negotiated.lanAddresses
          : discoveredLan;
      await link.send({
        'jsonrpc': '2.0',
        'id': 'status',
        'method': MobileSidebarMethods.status,
        'params': const MobileStatusParams().toJson(),
      });
      final response = await link.receive();
      if (response['id'] != 'status') {
        throw const ConnectionFailure('authentication-failed');
      }
      final status = MobileStatus.fromJson(
        response['result'] as Map<String, dynamic>,
      );
      final updatedProfile = computer
          .withRelayRevision(revision)
          .withLanAddresses(finalLan);
      final features = welcome['features'] as List;
      final connection = MobileConnection.fromLink(
        link: link,
        computerId: status.computerId,
        computerName: status.computerName,
        computer: updatedProfile,
        deviceId: status.deviceId,
        acceptsRelayReceipt: features.contains('relay.saveReceipt'),
        supportsSidebar: features.contains('sidebar.read'),
        supportsSidebarCommands: features.contains('sidebar.write'),
        supportsTimeline: features.contains('timeline.read'),
        supportsRunCommands: features.contains('run.write'),
        supportsRequestCommands: features.contains('request.write'),
        supportsDraftCommands: features.contains('draft.write'),
        supportsQueueCommands: features.contains('queue.write'),
        supportsTimelineResume: features.contains('timeline.resume'),
        supportsRunChanges: features.contains('changes.read'),
        supportsComposerControls: features.contains('composer.controls'),
        supportsComposerMentions: features.contains('composer.mentions'),
        supportsAttachments: features.contains('composer.attachments'),
        supportsWorkbenchRead: features.contains('workbench.read'),
        supportsWorkbenchWrite: features.contains('workbench.write'),
        supportsPreviewTunnel: features.contains('preview.tunnel'),
        supportsTerminal: features.contains('terminal'),
        supportsProjectManage: features.contains('projects.manage'),
        supportsProjectWorktrees: features.contains('projects.worktrees'),
        supportsAgentManage: features.contains('agents.manage'),
        supportsScheduleManage: features.contains('schedules.manage'),
        supportsPluginManage: features.contains('plugins.manage'),
        supportsComputerSummary: features.contains('computer.summary'),
        supportsHostProxy: features.contains('hosts.proxy'),
        reportsReminderSettings: features.contains('reminders.status'),
        registersApns: features.contains('reminders.apns'),
      );
      if (confirm == null) await connection.announceRelaySaved();
      return connection;
    } catch (_) {
      await link.close();
      rethrow;
    }
  }
}
