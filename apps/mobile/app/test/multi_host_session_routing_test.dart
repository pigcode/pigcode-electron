import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_mobile/attachments/attachment_cache.dart';
import 'package:pigcode_mobile/host_scoped_id.dart';
import 'package:pigcode_mobile/local_drafts.dart';
import 'package:pigcode_mobile/multi_host_workspace.dart';
import 'package:pigcode_mobile/offline_cache.dart';
import 'package:pigcode_mobile/preview/preview_webview_screen.dart';
import 'package:pigcode_mobile/run_command_journal.dart';
import 'package:pigcode_mobile/sidebar_menu.dart';
import 'package:pigcode_mobile/terminal/mobile_terminal_screen.dart';
import 'package:pigcode_mobile/timeline_pane.dart';
import 'package:pigcode_mobile/workbench/mobile_workbench_screen.dart';
import 'package:pigcode_mobile/workspace.dart';
import 'package:pigcode_transport/pigcode_transport.dart';

const _hostA = MobileHostDescriptor(
  id: localHostId,
  name: 'MacBook Pro',
  kind: MobileHostKind.local,
  badgeColor: MobileHostBadgeColor.blue,
  status: MobileHostStatus.connected,
  proxySupported: true,
);

const _hostB = MobileHostDescriptor(
  id: 'host-b',
  name: 'Mac Studio',
  kind: MobileHostKind.desktop,
  badgeColor: MobileHostBadgeColor.green,
  status: MobileHostStatus.connected,
  proxySupported: true,
);

const _hostCOffline = MobileHostDescriptor(
  id: 'host-c',
  name: 'Linux Rig',
  kind: MobileHostKind.headless,
  badgeColor: MobileHostBadgeColor.amber,
  status: MobileHostStatus.offline,
  proxySupported: true,
);

const _hostDLegacy = MobileHostDescriptor(
  id: 'host-d',
  name: 'Old Mini',
  kind: MobileHostKind.desktop,
  badgeColor: MobileHostBadgeColor.slate,
  status: MobileHostStatus.connected,
  proxySupported: false,
);

const _projA = MobileProjectSummary(id: 'proj-a', name: 'LocalRepo');
const _projB = MobileProjectSummary(id: 'proj-b', name: 'StudioRepo');
const _projC = MobileProjectSummary(id: 'proj-c', name: 'OfflineRepo');
const _projD = MobileProjectSummary(id: 'proj-d', name: 'LegacyRepo');

const _threadA = MobileThreadSummary(
  id: 'shared-th',
  projectId: 'proj-a',
  title: '本地同名会话',
  updatedAt: '2026-11-29T12:00:00.000Z',
  archived: false,
  pinned: false,
  status: MobileThreadStatus.completed,
  unread: false,
);

const _threadB = MobileThreadSummary(
  id: 'shared-th',
  projectId: 'proj-b',
  title: '远端同名会话',
  updatedAt: '2026-11-29T13:00:00.000Z',
  archived: false,
  pinned: false,
  status: MobileThreadStatus.completed,
  unread: false,
);

const _threadC = MobileThreadSummary(
  id: 'th-c',
  projectId: 'proj-c',
  title: '离线主机缓存会话',
  updatedAt: '2026-11-28T10:00:00.000Z',
  archived: false,
  pinned: false,
  status: MobileThreadStatus.waitingApproval,
  unread: false,
);

const _threadD = MobileThreadSummary(
  id: 'th-d',
  projectId: 'proj-d',
  title: '旧版主机缓存会话',
  updatedAt: '2026-11-27T10:00:00.000Z',
  archived: false,
  pinned: false,
  status: MobileThreadStatus.waitingApproval,
  unread: false,
);

ComputerProfile _profile(int seed, String name) => ComputerProfile(
  address: 'wss://relay.example.com/ws/v1/connect',
  token: 'tok-$seed',
  computerKey: base64Url.encode(List<int>.filled(32, seed)).replaceAll('=', ''),
  name: name,
);

TimelineSnapshot _snapshotWithMessage(
  String text, {
  bool withPendingApproval = false,
}) => TimelineSnapshot(
  events: [
    MobileTimelineEvent(
      seq: 1,
      kind: MobileTimelineKind.messageAssistant,
      runId: 'run-1',
      createdAt: '2026-11-29T12:00:00.000Z',
      text: text,
    ),
    if (withPendingApproval)
      const MobileTimelineEvent(
        seq: 2,
        kind: MobileTimelineKind.approvalRequested,
        runId: 'run-1',
        itemId: 'req-1',
        createdAt: '2026-11-29T12:01:00.000Z',
        text: '是否允许执行命令',
      ),
  ],
  through: withPendingApproval ? 2 : 1,
  cursor: withPendingApproval ? 2 : 1,
  nextBefore: null,
  live: null,
);

/// 拦截 ScopedHostRequests 的 `host.rpc` 封包并记录每次真实 RPC 方法与参数。
class _RecordingHostRpc implements HostRequests {
  _RecordingHostRpc({
    required this.hostLabel,
    this.loseRunStart = false,
    this.createdThreadId = 'created-remote-thread',
  });

  final String hostLabel;
  bool loseRunStart;
  final String createdThreadId;

  final calls = <(String method, Map<String, Object?> params)>[];
  final _notifications = StreamController<Map<String, dynamic>>.broadcast();

  @override
  Stream<Map<String, dynamic>> get notifications => _notifications.stream;

  Future<void> dispose() => _notifications.close();

  @override
  Future<Object?> call(String method, Map<String, Object?> params) async {
    if (method == MobileHostsMethods.rpc) {
      final innerMethod = params['method'] as String;
      final innerParams =
          (params['params'] as Map<Object?, Object?>?)
              ?.cast<String, Object?>() ??
          const <String, Object?>{};
      return _handleInner(innerMethod, innerParams);
    }
    return _handleInner(method, params);
  }

  Future<Object?> _handleInner(
    String method,
    Map<String, Object?> params,
  ) async {
    calls.add((method, params));
    switch (method) {
      case 'run.start':
        if (loseRunStart) throw const ConnectionFailure('lost');
        return MobileRunReceipt(
          method: MobileRunMethod.runStart,
          commandId: params['commandId'] as String,
          threadId: params['threadId'] as String,
          runId: 'run-$hostLabel',
        ).toJson();
      case MobileCommandMethods.receipt:
        return const {'receipt': null};
      case MobileWorkbenchMethods.list:
        return MobileDirectoryListing(
          path: (params['path'] as String?) ?? '',
          entries: [
            MobileDirectoryEntry(
              name: '$hostLabel-README.md',
              path: '$hostLabel-README.md',
              kind: 'file',
              size: 128,
            ),
          ],
          truncated: false,
        ).toJson();
      case MobileWorkbenchMethods.prStatus:
        return const MobilePrStatusResult(
          status: 'none',
          branch: 'main',
        ).toJson();
      case MobileWorkbenchWriteMethods.worktreeList:
        return const MobileWorktreeListResult(
          worktrees: [],
          mainActive: true,
        ).toJson();
      case MobileWorkbenchWriteMethods.checkpointList:
        return const MobileCheckpointListResult(checkpoints: []).toJson();
      case MobileProjectWorktreeMethods.options:
        return MobileProjectWorktreeOptions(
          displayPath: '~/$hostLabel/repo',
          isGitRepo: true,
          currentBranch: '$hostLabel-main',
          defaultBaseRef: 'HEAD',
          baseRefs: const ['HEAD'],
          worktrees: [
            MobileProjectWorktree(
              id: 'wt-$hostLabel',
              name: 'feature/$hostLabel-wt',
              displayPath: '~/$hostLabel/repo-wt',
              external: false,
              threadCount: 0,
            ),
          ],
        ).toJson();
      case MobilePreviewMethods.status:
        return const MobilePreviewStatus(
          enabled: true,
          desktopUrls: ['http://localhost:5173'],
        ).toJson();
      case MobileTerminalMethods.list:
        return {
          'terminals': [
            MobileTerminalSummary(
              id: 'term-$hostLabel',
              threadId: params['threadId'] as String,
              shell: 'zsh',
              cwdLabel: '~/$hostLabel',
              cols: 80,
              rows: 24,
              cursor: 0,
              origin: MobileTerminalOrigin.mobile,
              writable: true,
              createdAt: '2026-11-29T12:00:00.000Z',
            ).toJson(),
          ],
        };
      case MobileTerminalMethods.attach:
        return MobileTerminalAttachResult(
          terminal: MobileTerminalSummary(
            id: params['terminalId'] as String,
            threadId: params['threadId'] as String,
            shell: 'zsh',
            cwdLabel: '~/$hostLabel',
            cols: 80,
            rows: 24,
            cursor: 0,
            origin: MobileTerminalOrigin.mobile,
            writable: true,
            createdAt: '2026-11-29T12:00:00.000Z',
          ),
          cursor: 0,
          replayChunks: 0,
          truncated: false,
        ).toJson();
      case MobileTerminalMethods.detach:
      case MobileTerminalMethods.write:
        return const {'ok': true};
      case MobileTerminalMethods.resize:
        return {'cols': params['cols'] ?? 80, 'rows': params['rows'] ?? 24};
      case MobileDraftMethods.options:
        return const MobileDraftOptions(
          defaultInstanceId: 'inst-1',
          instances: [
            MobileDraftInstance(
              instanceId: 'inst-1',
              label: '默认实例',
              agentName: 'Agent',
              permissionModes: [MobileDraftPermission.approvalRequired],
              defaultPermissionMode: MobileDraftPermission.approvalRequired,
            ),
          ],
        ).toJson();
      case MobileDraftMethods.models:
        return const MobileDraftModels(
          models: [MobileDraftModel(id: 'model-1', label: 'Model 1')],
          defaultModelId: 'model-1',
        ).toJson();
      case MobileDraftMethods.create:
        return MobileDraftReceipt(
          method: MobileDraftMethods.create,
          commandId: params['commandId'] as String,
          projectId: params['projectId'] as String,
          threadId: createdThreadId,
          title: params['text'] as String,
          runId: 'first-run-$hostLabel',
        ).toJson();
      default:
        return const <String, Object?>{};
    }
  }
}

class _FakeSidebar implements MobileSidebar {
  _FakeSidebar(this._snapshot);

  final SidebarSnapshot? _snapshot;
  final _updates = StreamController<SidebarSnapshot>.broadcast();

  @override
  SidebarSnapshot? get snapshot => _snapshot;

  @override
  Stream<SidebarSnapshot> get updates => _updates.stream;

  @override
  Future<void> refresh() async {}

  @override
  Future<void> close() => _updates.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeTimeline implements MobileTimeline {
  _FakeTimeline(this._snapshot);

  final TimelineSnapshot _snapshot;

  @override
  TimelineSnapshot? get snapshot => _snapshot;

  @override
  Stream<TimelineSnapshot> get updates => const Stream.empty();

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RoutedHostScope extends MobileHostScope {
  _RoutedHostScope({
    required super.hostId,
    required super.rootRpc,
    required this.sidebar,
    required this.timelineSnapshot,
    super.supportsAttachments = false,
    this.sidebarGate,
  }) : super(
         supportsSidebar: true,
         supportsSidebarCommands: true,
         supportsTimeline: true,
         supportsRunCommands: true,
         supportsRequestCommands: true,
         supportsDraftCommands: true,
         supportsQueueCommands: false,
         supportsComposerControls: false,
         supportsComposerMentions: false,
         supportsWorkbenchRead: true,
         supportsWorkbenchWrite: true,
         supportsPreviewTunnel: true,
         supportsTerminal: true,
         supportsProjectManage: false,
         supportsProjectWorktrees: true,
       );

  final _FakeSidebar sidebar;
  final TimelineSnapshot timelineSnapshot;
  final Future<void>? sidebarGate;
  final openedTimelines = <String>[];

  @override
  Future<MobileSidebar> openSidebar() async {
    if (sidebarGate case final gate?) {
      await gate;
    }
    return sidebar;
  }

  @override
  Future<void> closeSidebar() async {}

  @override
  Future<void> closeTimeline() async {}

  @override
  Future<MobileTimeline> openTimeline(
    String threadId, {
    TimelineSnapshot? resumeFrom,
  }) async {
    openedTimelines.add(threadId);
    return _FakeTimeline(timelineSnapshot);
  }
}

class _FakeHostsClient implements MobileHostsClient {
  _FakeHostsClient({
    required this.initialCatalog,
    Map<String, MobileHostSnapshot>? snapshots,
  }) : _latest = initialCatalog,
       _snapshots = snapshots ?? const {};

  final MobileHostCatalog initialCatalog;
  final Map<String, MobileHostSnapshot> _snapshots;
  final controller = StreamController<MobileHostCatalog>.broadcast();
  MobileHostCatalog? _latest;

  void pushCatalog(MobileHostCatalog next) {
    _latest = next;
    controller.add(next);
  }

  @override
  bool get supported => true;

  @override
  bool get isDisposed => false;

  @override
  MobileHostCatalog? get latest => _latest;

  @override
  Stream<MobileHostCatalog> get updates => controller.stream;

  @override
  Future<MobileHostCatalog> list() async => _latest ?? initialCatalog;

  @override
  Future<void> subscribe() async {}

  @override
  Future<MobileHostSnapshot> snapshot(String hostId) async =>
      _snapshots[hostId] ??
      MobileHostSnapshot(hostId: hostId, projects: const [], threads: const []);

  @override
  Future<void> dispose() => controller.close();
}

class _RoutedConnection implements MobileConnection {
  _RoutedConnection({
    required this.computer,
    required this.supportsHostProxy,
    required this.hosts,
    required this._scopes,
  });

  final Map<String, _RoutedHostScope> _scopes;
  final _done = Completer<void>();

  _RoutedHostScope get _local => _scopes[localHostId]!;

  @override
  final ComputerProfile computer;
  @override
  String get computerId => 'comp-a';
  @override
  String get computerName => computer.name;
  @override
  String get deviceId => 'phone-1';
  @override
  final bool supportsHostProxy;
  @override
  final MobileHostsClient hosts;
  @override
  bool get supportsSidebar => true;
  @override
  bool get supportsSidebarCommands => true;
  @override
  bool get supportsTimeline => true;
  @override
  bool get supportsRunCommands => true;
  @override
  bool get supportsRequestCommands => true;
  @override
  bool get supportsDraftCommands => true;
  @override
  bool get supportsQueueCommands => false;
  @override
  bool get supportsTimelineResume => false;
  @override
  bool get supportsRunChanges => false;
  @override
  bool get supportsComposerControls => false;
  @override
  bool get supportsComposerMentions => false;
  @override
  bool get supportsAttachments => _local.supportsAttachments;
  @override
  bool get supportsWorkbenchRead => true;
  @override
  bool get supportsWorkbenchWrite => true;
  @override
  bool get supportsPreviewTunnel => true;
  @override
  bool get supportsTerminal => true;
  @override
  bool get supportsProjectManage => false;
  @override
  bool get supportsProjectWorktrees => true;

  @override
  MobileHostScope forHost(String hostId) =>
      _scopes[hostId] ?? (throw StateError('Unknown host: $hostId'));

  @override
  Future<void> disposeHost(String hostId) async {}

  @override
  MobileSidebarCommands get sidebarCommands => _local.sidebarCommands;
  @override
  MobileRunCommands get runCommands => _local.runCommands;
  @override
  MobileDraftCommands get drafts => _local.drafts;
  @override
  MobileWorkbenchCommands get workbench => _local.workbench;
  @override
  MobileWorkbenchWriteClient get workbenchWrite => _local.workbenchWrite;
  @override
  MobileProjectWorktreesClient get projectWorktrees => _local.projectWorktrees;
  @override
  MobilePreviewCommands get preview => _local.preview;
  @override
  MobileTerminalClient get terminal => _local.terminal;
  @override
  Future<MobileSidebar> openSidebar() => _local.openSidebar();
  @override
  Future<MobileTimeline> openTimeline(
    String threadId, {
    TimelineSnapshot? resumeFrom,
  }) => _local.openTimeline(threadId, resumeFrom: resumeFrom);

  @override
  Future<MobileDirectoryListing> listDirectory({
    required String threadId,
    String path = '',
    int offset = 0,
    int? limit,
  }) => _local.listDirectory(
    threadId: threadId,
    path: path,
    offset: offset,
    limit: limit,
  );

  @override
  Future<MobilePrStatusResult> getPrStatus({required String threadId}) =>
      _local.getPrStatus(threadId: threadId);

  @override
  Future<MobilePreviewStatus> getPreviewStatus({String? threadId}) =>
      _local.getPreviewStatus(threadId: threadId);

  @override
  Future<void> get done => _done.future;
  @override
  bool get revoked => false;
  @override
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MemoryScopedCache implements ComputerOfflineCache {
  final Map<String, CachedTimeline> timelines = {};
  final List<HostScopedId> loadedRefs = [];
  final List<HostScopedId> savedRefs = [];

  @override
  Future<CachedTimeline?> loadScopedTimeline(HostScopedId ref) async {
    loadedRefs.add(ref);
    return timelines[ref.storageKey];
  }

  @override
  Future<void> saveScopedTimeline(
    HostScopedId ref,
    TimelineSnapshot snapshot,
    DateTime syncedAt,
  ) async {
    savedRefs.add(ref);
    timelines[ref.storageKey] = CachedTimeline(snapshot, syncedAt);
  }

  @override
  Future<CachedTimeline?> readTimeline(String threadId) async =>
      timelines[threadId];

  @override
  Future<void> saveTimeline(
    String threadId,
    TimelineSnapshot snapshot,
    DateTime syncedAt,
  ) async {
    timelines[threadId] = CachedTimeline(snapshot, syncedAt);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('TimelinePane host-scoped isolation & read-only banners', () {
    testWidgets(
      'isolates offline cache, composer drafts, and command journal between local and remote threads sharing the same threadId',
      (tester) async {
        final profile = _profile(21, 'MacBook Pro');
        final cache = _MemoryScopedCache();

        final localRef = const HostScopedId.local('shared-th');
        final remoteRef = const HostScopedId('host-b', 'shared-th');

        // Pre-seed local & remote caches + local & remote drafts for the SAME threadId.
        await cache.saveScopedTimeline(
          localRef,
          _snapshotWithMessage('这是本地缓存消息'),
          DateTime.utc(2026, 11, 29, 10),
        );
        await cache.saveScopedTimeline(
          remoteRef,
          _snapshotWithMessage('这是远端缓存消息'),
          DateTime.utc(2026, 11, 29, 11),
        );
        await saveScopedThreadDraft(profile.computerKey, localRef, '本地草稿内容');
        await saveScopedThreadDraft(profile.computerKey, remoteRef, '远端草稿内容');

        final localRpc = _RecordingHostRpc(hostLabel: 'local');
        final remoteRpc = _RecordingHostRpc(
          hostLabel: 'host-b',
          loseRunStart: true,
        );
        addTearDown(() async {
          await localRpc.dispose();
          await remoteRpc.dispose();
        });
        final scopeA = _RoutedHostScope(
          hostId: localHostId,
          rootRpc: localRpc,
          sidebar: _FakeSidebar(null),
          timelineSnapshot: _snapshotWithMessage('本地实时消息'),
        );
        final scopeB = _RoutedHostScope(
          hostId: 'host-b',
          rootRpc: remoteRpc,
          sidebar: _FakeSidebar(null),
          timelineSnapshot: _snapshotWithMessage('远端实时消息'),
        );
        final rootConn = _RoutedConnection(
          computer: profile,
          supportsHostProxy: true,
          hosts: _FakeHostsClient(
            initialCatalog: MobileHostCatalog(
              defaultTargetHostId: localHostId,
              hosts: const [_hostA, _hostB],
            ),
          ),
          scopes: {localHostId: scopeA, 'host-b': scopeB},
        );
        final remoteConn = HostScopedConnection(
          parent: rootConn,
          scope: scopeB,
          host: _hostB,
        );

        // 1. Offline remote TimelinePane reads ONLY remote cached timeline & remote draft.
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: TimelinePane(
                  key: const ValueKey('remote-offline'),
                  connection: null,
                  hostId: 'host-b',
                  hostDescriptor: _hostCOffline,
                  threadId: 'shared-th',
                  online: false,
                  cache: cache,
                  computerKey: profile.computerKey,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(cache.loadedRefs, contains(remoteRef));
        expect(find.text('这是远端缓存消息'), findsOneWidget);
        expect(find.text('这是本地缓存消息'), findsNothing);
        final composerInput = find.byKey(const ValueKey('run-composer-input'));
        expect(
          tester.widget<TextField>(composerInput).controller?.text,
          '远端草稿内容',
        );

        // 2. Live remote TimelinePane sends a message whose reply is lost -> saved in remote journal only.
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: TimelinePane(
                  key: const ValueKey('remote-online'),
                  connection: remoteConn,
                  hostId: 'host-b',
                  hostDescriptor: _hostB,
                  threadId: 'shared-th',
                  online: true,
                  cache: cache,
                  computerKey: profile.computerKey,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('远端实时消息'), findsOneWidget);
        await tester.enterText(composerInput, '发往远端的指令');
        await tester.pumpAndSettle();
        await tester.tap(
          find.byWidgetPredicate(
            (widget) => widget is IconButton && widget.tooltip == '发送消息',
          ),
        );
        await tester.pumpAndSettle();

        // Remote RPC received run.start with RAW threadId ('shared-th', NOT 'host:host-b:shared-th');
        // local RPC received ZERO calls.
        final runStartCall = remoteRpc.calls.firstWhere(
          (c) => c.$1 == MobileRunMethod.runStart.wire,
        );
        expect(runStartCall.$2['threadId'], 'shared-th');
        expect(localRpc.calls, isEmpty);

        // Command journal is isolated: remote has pending runStart, local has NONE.
        final remoteJournal = RunCommandJournal.scoped(rootConn, remoteRef);
        final localJournal = RunCommandJournal.scoped(rootConn, localRef);
        expect(await remoteJournal.read(MobileRunMethod.runStart), isNotNull);
        expect(await localJournal.read(MobileRunMethod.runStart), isNull);

        // Local draft and local cached timeline remain 100% untouched!
        expect(
          await loadScopedThreadDraft(profile.computerKey, localRef),
          '本地草稿内容',
        );
        final localCached = await cache.loadScopedTimeline(localRef);
        expect(localCached?.snapshot.events.single.text, '这是本地缓存消息');
      },
    );

    testWidgets(
      'offline remote host shows timeline-host-offline-banner and disables sending, approvals, and localhost preview',
      (tester) async {
        final profile = _profile(22, 'MacBook Pro');
        final cache = _MemoryScopedCache();
        const refC = HostScopedId('host-c', 'th-c');
        await cache.saveScopedTimeline(
          refC,
          _snapshotWithMessage(
            '离线主机只读记录\n\n[打开本地预览](http://localhost:5173/app)',
            withPendingApproval: true,
          ),
          DateTime.utc(2026, 11, 28, 10),
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: TimelinePane(
                  connection: null,
                  hostId: 'host-c',
                  hostDescriptor: _hostCOffline,
                  threadId: 'th-c',
                  online: true,
                  cache: cache,
                  computerKey: profile.computerKey,
                  previewWebViewBuilder: (_, _) =>
                      const Center(child: Text('InlinePreviewWebView')),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final banner = find.byKey(
          const ValueKey('timeline-host-offline-banner'),
        );
        expect(banner, findsOneWidget);
        expect(
          find.descendant(
            of: banner,
            matching: find.textContaining('主机离线（只读缓存）'),
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining('离线主机只读记录', findRichText: true),
          findsOneWidget,
        );
        // Send button must be disabled.
        final sendBtn = find.byWidgetPredicate(
          (widget) => widget is IconButton && widget.tooltip == '发送消息',
        );
        expect(tester.widget<IconButton>(sendBtn).onPressed, isNull);
        // Interactive approval buttons must not be rendered.
        expect(find.text('允许一次'), findsNothing);
        // Localhost preview link must be blocked on offline remote host.
        await tester.tap(find.text('打开本地预览', findRichText: true));
        await tester.pumpAndSettle();
        expect(find.byType(MobilePreviewWebViewScreen), findsNothing);
        expect(find.text('远程主机不可用，恢复在线后再打开本机预览'), findsOneWidget);
      },
    );

    testWidgets(
      'legacy (!proxySupported) remote host shows timeline-host-update-banner and disables sending, approvals, and localhost preview',
      (tester) async {
        final profile = _profile(23, 'MacBook Pro');
        final cache = _MemoryScopedCache();
        const refD = HostScopedId('host-d', 'th-d');
        await cache.saveScopedTimeline(
          refD,
          _snapshotWithMessage(
            '旧版主机只读记录\n\n[打开本地预览](http://localhost:5173/app)',
            withPendingApproval: true,
          ),
          DateTime.utc(2026, 11, 27, 10),
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: TimelinePane(
                  connection: null,
                  hostId: 'host-d',
                  hostDescriptor: _hostDLegacy,
                  threadId: 'th-d',
                  online: true,
                  cache: cache,
                  computerKey: profile.computerKey,
                  previewWebViewBuilder: (_, _) =>
                      const Center(child: Text('InlinePreviewWebView')),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final banner = find.byKey(
          const ValueKey('timeline-host-update-banner'),
        );
        expect(banner, findsOneWidget);
        expect(
          find.descendant(
            of: banner,
            matching: find.textContaining('需更新该远程主机上的 Pigcode'),
          ),
          findsOneWidget,
        );
        expect(
          find.textContaining('旧版主机只读记录', findRichText: true),
          findsOneWidget,
        );
        final sendBtn = find.byWidgetPredicate(
          (widget) => widget is IconButton && widget.tooltip == '发送消息',
        );
        expect(tester.widget<IconButton>(sendBtn).onPressed, isNull);
        expect(find.text('允许一次'), findsNothing);
        // Localhost preview link must be blocked on legacy remote host.
        await tester.tap(find.text('打开本地预览', findRichText: true));
        await tester.pumpAndSettle();
        expect(find.byType(MobilePreviewWebViewScreen), findsNothing);
        expect(find.text('远程主机不可用，恢复在线后再打开本机预览'), findsOneWidget);
      },
    );

    testWidgets(
      'switching TimelinePane from an attachment-capable host to a non-capable host resets remembered attachment support',
      (tester) async {
        final profile = _profile(26, 'MacBook Pro');
        final localRpc = _RecordingHostRpc(hostLabel: 'local');
        final remoteRpc = _RecordingHostRpc(hostLabel: 'host-b');
        addTearDown(() async {
          await localRpc.dispose();
          await remoteRpc.dispose();
        });
        final scopeA = _RoutedHostScope(
          hostId: localHostId,
          rootRpc: localRpc,
          supportsAttachments: true,
          sidebar: _FakeSidebar(
            SidebarSnapshot(
              projects: const [_projA],
              threads: const [_threadA],
              syncedAt: DateTime.utc(2026, 11, 29),
            ),
          ),
          timelineSnapshot: _snapshotWithMessage('支持附件的本地会话'),
        );
        final scopeB = _RoutedHostScope(
          hostId: 'host-b',
          rootRpc: remoteRpc,
          supportsAttachments: false,
          sidebar: _FakeSidebar(
            SidebarSnapshot(
              projects: const [_projB],
              threads: const [_threadB],
              syncedAt: DateTime.utc(2026, 11, 29),
            ),
          ),
          timelineSnapshot: _snapshotWithMessage('不支持附件的远端会话'),
        );
        final rootConn = _RoutedConnection(
          computer: profile,
          supportsHostProxy: true,
          hosts: _FakeHostsClient(
            initialCatalog: MobileHostCatalog(
              defaultTargetHostId: localHostId,
              hosts: const [_hostA, _hostB],
            ),
          ),
          scopes: {localHostId: scopeA, 'host-b': scopeB},
        );
        final remoteConn = HostScopedConnection(
          parent: rootConn,
          scope: scopeB,
          host: _hostB,
        );
        final attachmentCache = AttachmentCacheStore.inMemory();

        // Mount on Host A (supportsAttachments == true) -> attach button is visible.
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              attachmentCacheProvider.overrideWithValue(attachmentCache),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: TimelinePane(
                  connection: rootConn,
                  hostId: localHostId,
                  hostDescriptor: _hostA,
                  threadId: 'shared-th',
                  online: true,
                  computerKey: profile.computerKey,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byTooltip('添加内容'), findsOneWidget);

        // Update the SAME TimelinePane widget slot to Host B (supportsAttachments == false) ->
        // didUpdateWidget targetChanged MUST reset _rememberedAttachmentsSupport and hide attach button!
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              attachmentCacheProvider.overrideWithValue(attachmentCache),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: TimelinePane(
                  connection: remoteConn,
                  hostId: 'host-b',
                  hostDescriptor: _hostB,
                  threadId: 'shared-th',
                  online: true,
                  computerKey: profile.computerKey,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byTooltip('添加内容'), findsNothing);
      },
    );
  });

  group('MobileWorkspace multi-host workbench, terminal, preview & draft routing', () {
    testWidgets(
      'routes remote thread workbench, preview, and terminal to host-b, renders header host badge in multi-host mode, and hides it in single-host mode',
      (tester) async {
        final profile = _profile(24, 'MacBook Pro');
        final localRpc = _RecordingHostRpc(hostLabel: 'local');
        final remoteRpc = _RecordingHostRpc(hostLabel: 'host-b');
        addTearDown(() async {
          await localRpc.dispose();
          await remoteRpc.dispose();
        });

        final scopeA = _RoutedHostScope(
          hostId: localHostId,
          rootRpc: localRpc,
          sidebar: _FakeSidebar(
            SidebarSnapshot(
              projects: const [_projA],
              threads: const [_threadA],
              syncedAt: DateTime.utc(2026, 11, 29),
            ),
          ),
          timelineSnapshot: _snapshotWithMessage('本地会话内容'),
        );
        final scopeB = _RoutedHostScope(
          hostId: 'host-b',
          rootRpc: remoteRpc,
          sidebar: _FakeSidebar(
            SidebarSnapshot(
              projects: const [_projB],
              threads: const [_threadB],
              syncedAt: DateTime.utc(2026, 11, 29),
            ),
          ),
          timelineSnapshot: _snapshotWithMessage('远端会话内容'),
        );

        // 1. Single-host mode: workspace-header-host-badge must NOT appear.
        final singleHostsClient = _FakeHostsClient(
          initialCatalog: MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA],
          ),
        );
        final singleConn = _RoutedConnection(
          computer: profile,
          supportsHostProxy: true,
          hosts: singleHostsClient,
          scopes: {localHostId: scopeA},
        );
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              ),
              home: MobileWorkspace(
                connection: singleConn,
                connected: true,
                connectionLabel: '已连接',
                reconnect: () {},
                onComputers: () {},
                computer: profile,
                deviceId: 'phone-1',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('workspace-header-host-badge')),
          findsNothing,
        );

        // 2. Multi-host mode viewing remote thread (host-b, shared-th).
        final multiHostsClient = _FakeHostsClient(
          initialCatalog: MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA, _hostB, _hostCOffline, _hostDLegacy],
          ),
          snapshots: {
            'host-c': MobileHostSnapshot(
              hostId: 'host-c',
              projects: const [_projC],
              threads: const [_threadC],
              syncedAt: DateTime.utc(2026, 11, 28).millisecondsSinceEpoch,
            ),
            'host-d': MobileHostSnapshot(
              hostId: 'host-d',
              projects: const [_projD],
              threads: const [_threadD],
              syncedAt: DateTime.utc(2026, 11, 27).millisecondsSinceEpoch,
            ),
          },
        );
        final multiConn = _RoutedConnection(
          computer: profile,
          supportsHostProxy: true,
          hosts: multiHostsClient,
          scopes: {localHostId: scopeA, 'host-b': scopeB},
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              ),
              home: MobileWorkspace(
                key: const ValueKey('multi-host-ws'),
                connection: multiConn,
                connected: true,
                connectionLabel: '已连接',
                reconnect: () {},
                onComputers: () {},
                computer: profile,
                deviceId: 'phone-1',
                initialThreadRef: const HostScopedId('host-b', 'shared-th'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Header shows subtle host badge with Mac Studio.
        final headerHostBadge = find.byKey(
          const ValueKey('workspace-header-host-badge'),
        );
        expect(headerHostBadge, findsOneWidget);
        expect(
          find.descendant(
            of: headerHostBadge,
            matching: find.text('Mac Studio'),
          ),
          findsOneWidget,
        );

        // Workbench & Terminal buttons MUST be available for interactive remote thread.
        final workbenchBtn = find.byKey(
          const ValueKey('workspace-workbench-button'),
        );
        final terminalBtn = find.byKey(
          const ValueKey('workspace-terminal-button'),
        );
        expect(workbenchBtn, findsOneWidget);
        expect(terminalBtn, findsOneWidget);

        // Open Workbench -> routes Files & Preview RPCs to host-b (NOT local).
        await tester.tap(workbenchBtn);
        await tester.pumpAndSettle();
        expect(find.byType(MobileWorkbenchScreen), findsOneWidget);
        expect(find.text('host-b-README.md'), findsOneWidget);
        expect(
          remoteRpc.calls.any((c) => c.$1 == MobileWorkbenchMethods.list),
          isTrue,
        );
        expect(
          localRpc.calls.any((c) => c.$1 == MobileWorkbenchMethods.list),
          isFalse,
        );

        // Switch to Git tab -> routes worktree.list & checkpoint.list to host-b (NOT local).
        await tester.tap(find.byKey(MobileWorkbenchScreen.gitTabKey));
        await tester.pumpAndSettle();
        expect(
          remoteRpc.calls.any(
            (c) => c.$1 == MobileWorkbenchWriteMethods.worktreeList,
          ),
          isTrue,
        );
        expect(
          remoteRpc.calls.any(
            (c) => c.$1 == MobileWorkbenchWriteMethods.checkpointList,
          ),
          isTrue,
        );
        expect(
          localRpc.calls.any(
            (c) => c.$1 == MobileWorkbenchWriteMethods.worktreeList,
          ),
          isFalse,
        );

        // Switch to PR tab -> routes pr.status to host-b (NOT local).
        await tester.tap(find.byKey(MobileWorkbenchScreen.prTabKey));
        await tester.pumpAndSettle();
        expect(
          remoteRpc.calls.any((c) => c.$1 == MobileWorkbenchMethods.prStatus),
          isTrue,
        );
        expect(
          localRpc.calls.any((c) => c.$1 == MobileWorkbenchMethods.prStatus),
          isFalse,
        );

        // Switch to Preview tab -> calls preview.status on host-b (NOT local).
        await tester.tap(find.byKey(MobileWorkbenchScreen.previewTabKey));
        await tester.pumpAndSettle();
        expect(
          remoteRpc.calls.any((c) => c.$1 == MobilePreviewMethods.status),
          isTrue,
        );
        expect(
          localRpc.calls.any((c) => c.$1 == MobilePreviewMethods.status),
          isFalse,
        );

        // Close Workbench back to workspace.
        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();

        // Open Worktrees for Host B's project via sidebar -> routes to host-b (NOT local).
        await tester.tap(find.byTooltip('打开菜单'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(SidebarMenu),
            matching: find.byTooltip('StudioRepo更多操作'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('管理 worktree'));
        await tester.pumpAndSettle();
        expect(find.text('feature/host-b-wt'), findsOneWidget);
        expect(
          remoteRpc.calls.any(
            (c) => c.$1 == MobileProjectWorktreeMethods.options,
          ),
          isTrue,
        );
        expect(
          localRpc.calls.any(
            (c) => c.$1 == MobileProjectWorktreeMethods.options,
          ),
          isFalse,
        );
        await tester.tap(find.byTooltip('关闭弹层'));
        await tester.pumpAndSettle();
        // Drawer slides main content to x = 84%..100%; tap the visible scrim strip on the right edge.
        await tester.tapAt(const Offset(750, 300));
        await tester.pumpAndSettle();

        // Open Terminal -> routes terminal.list to host-b (NOT local).
        await tester.tap(terminalBtn);
        await tester.pumpAndSettle();
        expect(find.byType(MobileTerminalScreen), findsOneWidget);
        expect(
          remoteRpc.calls.any((c) => c.$1 == MobileTerminalMethods.list),
          isTrue,
        );
        expect(
          localRpc.calls.any((c) => c.$1 == MobileTerminalMethods.list),
          isFalse,
        );

        // If Host B goes offline while Terminal is open, scopedNotifier updates and offline banner appears!
        multiHostsClient.pushCatalog(
          MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [
              _hostA,
              MobileHostDescriptor(
                id: 'host-b',
                name: 'Mac Studio',
                kind: MobileHostKind.desktop,
                badgeColor: MobileHostBadgeColor.green,
                status: MobileHostStatus.offline,
                proxySupported: true,
              ),
              _hostCOffline,
              _hostDLegacy,
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(MobileTerminalScreen.offlineBannerKey),
          findsOneWidget,
        );

        // Close Terminal back to workspace -> workbench & terminal buttons disabled while host-b is offline!
        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();
        expect(workbenchBtn, findsNothing);
        expect(terminalBtn, findsNothing);
        expect(
          find.byKey(const ValueKey('timeline-host-offline-banner')),
          findsOneWidget,
        );

        // When Host B recovers online, reopen Terminal -> then REMOVE Host B completely from catalog!
        // scopedNotifier MUST be nulled out (never resurrecting a removed remote host).
        multiHostsClient.pushCatalog(
          MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA, _hostB, _hostCOffline, _hostDLegacy],
          ),
        );
        await tester.pumpAndSettle();
        expect(terminalBtn, findsOneWidget);
        await tester.tap(terminalBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(MobileTerminalScreen.offlineBannerKey), findsNothing);

        multiHostsClient.pushCatalog(
          MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA],
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(MobileTerminalScreen.offlineBannerKey),
          findsOneWidget,
        );

        // Close Terminal cleanly back to workspace.
        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();
        expect(find.byType(MobileTerminalScreen), findsNothing);
      },
    );

    testWidgets(
      'opening new-thread draft from a remote host project preselects that host and opens the created remote thread on submit',
      (tester) async {
        final profile = _profile(25, 'MacBook Pro');
        final localRpc = _RecordingHostRpc(hostLabel: 'local');
        final remoteRpc = _RecordingHostRpc(
          hostLabel: 'host-b',
          createdThreadId: 'created-on-studio',
        );
        addTearDown(() async {
          await localRpc.dispose();
          await remoteRpc.dispose();
        });

        final scopeA = _RoutedHostScope(
          hostId: localHostId,
          rootRpc: localRpc,
          sidebar: _FakeSidebar(
            SidebarSnapshot(
              projects: const [_projA],
              threads: const [_threadA],
              syncedAt: DateTime.utc(2026, 11, 29),
            ),
          ),
          timelineSnapshot: _snapshotWithMessage('本地会话内容'),
        );
        final scopeB = _RoutedHostScope(
          hostId: 'host-b',
          rootRpc: remoteRpc,
          sidebar: _FakeSidebar(
            SidebarSnapshot(
              projects: const [_projB],
              threads: const [_threadB],
              syncedAt: DateTime.utc(2026, 11, 29),
            ),
          ),
          timelineSnapshot: _snapshotWithMessage('新建的远端会话时间线'),
        );
        final conn = _RoutedConnection(
          computer: profile,
          supportsHostProxy: true,
          hosts: _FakeHostsClient(
            initialCatalog: MobileHostCatalog(
              defaultTargetHostId: localHostId,
              hosts: const [_hostA, _hostB],
            ),
          ),
          scopes: {localHostId: scopeA, 'host-b': scopeB},
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              ),
              home: MobileWorkspace(
                connection: conn,
                connected: true,
                connectionLabel: '已连接',
                reconnect: () {},
                onComputers: () {},
                computer: profile,
                deviceId: 'phone-1',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open sidebar and tap '+' on Host B's StudioRepo project.
        await tester.tap(find.byTooltip('打开菜单'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(SidebarMenu),
            matching: find.byTooltip('在StudioRepo新建会话'),
          ),
        );
        await tester.pumpAndSettle();

        // Draft opens pre-selected to Mac Studio & StudioRepo.
        final hostSelector = find.byKey(const ValueKey('draft-host-selector'));
        expect(hostSelector, findsOneWidget);
        expect(
          find.descendant(of: hostSelector, matching: find.text('Mac Studio')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byTooltip('草稿项目'),
            matching: find.text('StudioRepo'),
          ),
          findsOneWidget,
        );

        // Submit first message -> routes to host-b and opens (host-b, created-on-studio).
        await tester.enterText(
          find.byKey(const ValueKey('first-message-input')),
          '启动远端新会话',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byWidgetPredicate(
            (widget) => widget is IconButton && widget.tooltip == '发送首条消息',
          ),
        );
        await tester.pumpAndSettle();

        expect(
          remoteRpc.calls.any((c) => c.$1 == MobileDraftMethods.create),
          isTrue,
        );
        expect(
          localRpc.calls.any((c) => c.$1 == MobileDraftMethods.create),
          isFalse,
        );
        expect(scopeB.openedTimelines, contains('created-on-studio'));
        expect(find.text('新建的远端会话时间线'), findsOneWidget);
      },
    );

    testWidgets(
      'reconnecting Desktop while a remote Terminal is open never resurrects an offline or removed remote host from stale _lastMultiHost before snapshots load',
      (tester) async {
        final profile = _profile(27, 'MacBook Pro');
        final localRpc1 = _RecordingHostRpc(hostLabel: 'local-1');
        final remoteRpc1 = _RecordingHostRpc(hostLabel: 'host-b-1');
        final localRpc2 = _RecordingHostRpc(hostLabel: 'local-2');
        final remoteRpc2 = _RecordingHostRpc(hostLabel: 'host-b-2');
        addTearDown(() async {
          await localRpc1.dispose();
          await remoteRpc1.dispose();
          await localRpc2.dispose();
          await remoteRpc2.dispose();
        });

        final conn1 = _RoutedConnection(
          computer: profile,
          supportsHostProxy: true,
          hosts: _FakeHostsClient(
            initialCatalog: MobileHostCatalog(
              defaultTargetHostId: localHostId,
              hosts: const [_hostA, _hostB],
            ),
          ),
          scopes: {
            localHostId: _RoutedHostScope(
              hostId: localHostId,
              rootRpc: localRpc1,
              sidebar: _FakeSidebar(
                SidebarSnapshot(
                  projects: const [_projA],
                  threads: const [_threadA],
                  syncedAt: DateTime.utc(2026, 11, 29),
                ),
              ),
              timelineSnapshot: _snapshotWithMessage('本地1'),
            ),
            'host-b': _RoutedHostScope(
              hostId: 'host-b',
              rootRpc: remoteRpc1,
              sidebar: _FakeSidebar(
                SidebarSnapshot(
                  projects: const [_projB],
                  threads: const [_threadB],
                  syncedAt: DateTime.utc(2026, 11, 29),
                ),
              ),
              timelineSnapshot: _snapshotWithMessage('远端1'),
            ),
          },
        );

        // Connection 2 reconnects with host-b REMOVED and its sidebar gated so hasAnySnapshot == false when catalog first arrives!
        final sidebarGate2 = Completer<void>();
        final hosts2 = _FakeHostsClient(
          initialCatalog: MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA],
          ),
        );
        final conn2 = _RoutedConnection(
          computer: profile,
          supportsHostProxy: true,
          hosts: hosts2,
          scopes: {
            localHostId: _RoutedHostScope(
              hostId: localHostId,
              rootRpc: localRpc2,
              sidebarGate: sidebarGate2.future,
              sidebar: _FakeSidebar(
                SidebarSnapshot(
                  projects: const [_projA],
                  threads: const [_threadA],
                  syncedAt: DateTime.utc(2026, 11, 29, 14),
                ),
              ),
              timelineSnapshot: _snapshotWithMessage('本地2'),
            ),
            'host-b': _RoutedHostScope(
              hostId: 'host-b',
              rootRpc: remoteRpc2,
              sidebar: _FakeSidebar(
                SidebarSnapshot(
                  projects: const [_projB],
                  threads: const [_threadB],
                  syncedAt: DateTime.utc(2026, 11, 29, 14),
                ),
              ),
              timelineSnapshot: _snapshotWithMessage('远端2'),
            ),
          },
        );

        final stateNotifier =
            ValueNotifier<({MobileConnection? conn, bool connected})>((
              conn: conn1,
              connected: true,
            ));
        addTearDown(stateNotifier.dispose);

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              ),
              home:
                  ValueListenableBuilder<
                    ({MobileConnection? conn, bool connected})
                  >(
                    valueListenable: stateNotifier,
                    builder: (_, current, _) => MobileWorkspace(
                      connection: current.conn,
                      connected: current.connected,
                      connectionLabel: current.connected ? '已连接' : '已断开',
                      reconnect: () {},
                      onComputers: () {},
                      computer: profile,
                      deviceId: 'phone-1',
                      initialThreadRef: const HostScopedId(
                        'host-b',
                        'shared-th',
                      ),
                    ),
                  ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open Terminal on Host B via conn1.
        await tester.tap(
          find.byKey(const ValueKey('workspace-terminal-button')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(MobileTerminalScreen), findsOneWidget);
        expect(find.byKey(MobileTerminalScreen.offlineBannerKey), findsNothing);
        expect(
          remoteRpc1.calls.any((c) => c.$1 == MobileTerminalMethods.list),
          isTrue,
        );

        // 1. Desktop disconnects -> offline banner appears immediately.
        stateNotifier.value = (conn: null, connected: false);
        await tester.pumpAndSettle();
        expect(
          find.byKey(MobileTerminalScreen.offlineBannerKey),
          findsOneWidget,
        );

        // 2. Desktop reconnects with conn2 where host-b is REMOVED and sidebarGate2 keeps hasAnySnapshot == false!
        stateNotifier.value = (conn: conn2, connected: true);
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Must NOT momentarily resurrect host-b from stale _lastMultiHost or hit remoteRpc2!
        expect(
          find.byKey(MobileTerminalScreen.offlineBannerKey),
          findsOneWidget,
        );
        expect(
          remoteRpc2.calls.any((c) => c.$1 == MobileTerminalMethods.list),
          isFalse,
        );

        // 3. Even if host-b comes back online on conn2 BEFORE sidebarGate2 resolves (still hasAnySnapshot == false),
        // _latestLiveCatalog immediately restores the live scoped connection!
        hosts2.pushCatalog(
          MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA, _hostB],
          ),
        );
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(MobileTerminalScreen.offlineBannerKey), findsNothing);
        expect(
          remoteRpc2.calls.any((c) => c.$1 == MobileTerminalMethods.list),
          isTrue,
        );

        sidebarGate2.complete();
        await tester.pumpAndSettle();
      },
    );
  });
}
