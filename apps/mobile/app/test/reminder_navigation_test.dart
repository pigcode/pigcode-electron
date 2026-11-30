import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_mobile/computer_reconnect.dart';
import 'package:pigcode_mobile/computers.dart';
import 'package:pigcode_mobile/host_scoped_id.dart';
import 'package:pigcode_mobile/main.dart'
    show PigcodeApp, computerReconnectFactoryProvider;
import 'package:pigcode_mobile/mobile_command_journal.dart';
import 'package:pigcode_mobile/mobile_reminders.dart';
import 'package:pigcode_mobile/multi_computer_summary.dart';
import 'package:pigcode_mobile/offline_cache.dart';
import 'package:pigcode_mobile/workspace.dart';
import 'package:pigcode_transport/pigcode_transport.dart';

const first = MobileThreadSummary(
  id: 'recent',
  projectId: 'project',
  title: '最近打开的会话',
  updatedAt: '2026-11-23T08:00:00.000Z',
  archived: false,
  pinned: false,
  status: MobileThreadStatus.idle,
  unread: false,
);
const wanted = MobileThreadSummary(
  id: 'wanted',
  projectId: 'project',
  title: '通知目标会话',
  updatedAt: '2026-11-23T07:00:00.000Z',
  archived: false,
  pinned: false,
  status: MobileThreadStatus.waitingApproval,
  unread: false,
);
const target = MobileReminder(
  version: 1,
  eventId: 'request:req_one',
  threadId: 'wanted',
  kind: ReminderKind.approval,
  computerId:
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
);

Widget workspace({
  required bool online,
  required List<MobileThreadSummary> threads,
  MobileReminder? reminder,
  String? error,
  VoidCallback? onRetry,
  ValueChanged<String?>? onVisibleThread,
  ValueChanged<ValueChanged<bool>>? captureSyncCallback,
}) => MaterialApp(
  home: WorkspaceView(
    snapshot: SidebarSnapshot(
      projects: const [MobileProjectSummary(id: 'project', name: '测试项目')],
      threads: threads,
      syncedAt: DateTime.utc(2026, 11, 23),
    ),
    online: online,
    computerName: '目标电脑',
    openReminder: reminder,
    onComputers: () {},
    error: error,
    onRetry: onRetry,
    onVisibleThread: onVisibleThread,
    timeline: (thread, online, onSynced, _) {
      captureSyncCallback?.call(onSynced);
      return Text('会话内容 ${thread.id} ${online ? "已同步" : "缓存"}');
    },
  ),
);

void main() {
  testWidgets(
    'opens the notified conversation from cache and reconciles with Host',
    (tester) async {
      await tester.pumpWidget(
        workspace(online: false, threads: [first, wanted], reminder: target),
      );
      expect(find.text('会话内容 wanted 缓存'), findsOneWidget);
      await tester.pumpWidget(
        workspace(online: true, threads: [first, wanted], reminder: target),
      );
      expect(find.text('会话内容 wanted 已同步'), findsOneWidget);
    },
  );

  testWidgets(
    'waits for Host when the notified conversation is absent from cache',
    (tester) async {
      await tester.pumpWidget(
        workspace(online: false, threads: [first], reminder: target),
      );
      expect(find.text('连接电脑后打开通知里的会话。'), findsOneWidget);
      expect(find.text('会话内容 recent 缓存'), findsNothing);
      await tester.pumpWidget(
        workspace(online: true, threads: [first], reminder: target),
      );
      expect(find.text('通知对应的会话已不可用。'), findsOneWidget);
      expect(find.text('会话内容 recent 已同步'), findsNothing);
    },
  );

  testWidgets('retries a failed sidebar read while preserving the target', (
    tester,
  ) async {
    var retries = 0;
    await tester.pumpWidget(
      workspace(
        online: false,
        threads: [first],
        reminder: target,
        error: '暂时无法读取电脑上的会话。',
        onRetry: () => retries++,
      ),
    );
    await tester.tap(find.text('重试'));
    expect(retries, 1);
    await tester.pumpWidget(
      workspace(online: true, threads: [first, wanted], reminder: target),
    );
    expect(find.text('会话内容 wanted 已同步'), findsOneWidget);
  });

  testWidgets('reports the target as visible after its timeline syncs', (
    tester,
  ) async {
    final seen = <String?>[];
    late ValueChanged<bool> sync;
    await tester.pumpWidget(
      workspace(
        online: true,
        threads: [first, wanted],
        reminder: target,
        onVisibleThread: seen.add,
        captureSyncCallback: (callback) => sync = callback,
      ),
    );
    expect(seen, isEmpty);
    sync(true);
    await tester.pump();
    expect(seen, ['wanted']);
    sync(false);
    await tester.pump();
    expect(seen, ['wanted', null]);
  });

  test(
    'the computer reference selects the matching paired public key',
    () async {
      ComputerProfile pc(int seed) => ComputerProfile(
        address: 'wss://localhost/ws/v1/connect',
        token: 'fixture',
        computerKey: base64Url
            .encode(List<int>.filled(32, seed))
            .replaceAll('=', ''),
        name: '电脑 $seed',
      );
      final known = pc(2);
      final tap = MobileReminder.fromJson({
        ...target.toJson(),
        'computerId': await reminderComputerId(known),
      });
      expect(await findReminderComputer(tap, [pc(1), known]), same(known));
      expect(await findReminderComputer(tap, [pc(1)]), isNull);
    },
  );

  test(
    'reminderTargetThread resolves local and remote host-prefixed wire thread IDs',
    () {
      MobileReminder withThread(String threadId) => MobileReminder(
        version: target.version,
        eventId: target.eventId,
        threadId: threadId,
        kind: target.kind,
        computerId: target.computerId,
      );

      expect(
        reminderTargetThread(withThread('th-1')),
        const HostScopedId.local('th-1'),
      );
      expect(
        reminderTargetThread(withThread('host:0123456789abcdef:th-remote')),
        const HostScopedId('0123456789abcdef', 'th-remote'),
      );
      expect(
        reminderTargetThread(withThread('host:local:th-1')),
        const HostScopedId.local('th-1'),
      );
      expect(
        reminderTargetThread(
          withThread('host:0123456789abcdef:session:with:colon'),
        ),
        const HostScopedId('0123456789abcdef', 'session:with:colon'),
      );
    },
  );

  test(
    'MobileReminderBridge.setVisibleScoped sends wireThreadId over the native channel',
    () async {
      const channel = MethodChannel('pigcode/mobile-reminders');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <Map<Object?, Object?>>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'setVisible') {
          calls.add(Map<Object?, Object?>.from(call.arguments as Map));
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      const bridge = MobileReminderBridge();
      await bridge.setVisibleScoped(
        target.computerId,
        const HostScopedId.local('th-1'),
      );
      await bridge.setVisibleScoped(
        target.computerId,
        const HostScopedId('0123456789abcdef', 'th-remote'),
      );
      await bridge.setVisibleScoped(null, null);

      expect(calls, [
        {'computerId': target.computerId, 'threadId': 'th-1'},
        {
          'computerId': target.computerId,
          'threadId': 'host:0123456789abcdef:th-remote',
        },
        {'computerId': null, 'threadId': null},
      ]);
    },
  );

  test(
    'MobileCommandJournal.scoped isolates local and remote commands and clearForComputer wipes both',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final first = _FakeJournalConnection(1);
      final second = _FakeJournalConnection(2);

      const localRef = HostScopedId.local('th-1');
      const remoteRef = HostScopedId('0123456789abcdef', 'th-1');

      final localJournal = MobileCommandJournal.scoped(
        first,
        localRef,
        _TestJournalCommand.decode,
      );
      final legacyLocalJournal = MobileCommandJournal(
        first,
        'th-1',
        _TestJournalCommand.decode,
      );
      final remoteJournal = MobileCommandJournal.scoped(
        first,
        remoteRef,
        _TestJournalCommand.decode,
      );
      final otherComputerRemote = MobileCommandJournal.scoped(
        second,
        remoteRef,
        _TestJournalCommand.decode,
      );

      const localCmd = _TestJournalCommand(
        commandId: 'cmd-local',
        slot: 'req:1',
        payload: '本地命令',
      );
      const remoteCmd = _TestJournalCommand(
        commandId: 'cmd-remote',
        slot: 'req:1',
        payload: '远程命令',
      );
      const otherCmd = _TestJournalCommand(
        commandId: 'cmd-other',
        slot: 'req:1',
        payload: '乙电脑远程命令',
      );

      await localJournal.reserve(localCmd);
      await remoteJournal.reserve(remoteCmd);
      await otherComputerRemote.reserve(otherCmd);

      // 本地 scoped 与既有纯 threadId 共享同一槽位且不与远程冲突
      expect((await legacyLocalJournal.read('req:1'))?.commandId, 'cmd-local');
      expect((await localJournal.read('req:1'))?.payload, '本地命令');
      expect((await remoteJournal.read('req:1'))?.payload, '远程命令');
      expect(
        (await localJournal.readMatching('req:')).map((c) => c.commandId),
        ['cmd-local'],
      );
      expect(
        (await remoteJournal.readMatching('req:')).map((c) => c.commandId),
        ['cmd-remote'],
      );

      // clearForComputer 同时清除本地和远程主机日志并使租约失效，且不影响其他电脑
      await MobileCommandJournal.clearForComputer(first.computer.computerKey);
      expect(await localJournal.read('req:1'), isNull);
      expect(await remoteJournal.read('req:1'), isNull);
      expect(await localJournal.readMatching('req:'), isEmpty);
      expect(await remoteJournal.readMatching('req:'), isEmpty);
      await expectLater(localJournal.reserve(localCmd), throwsStateError);
      await expectLater(remoteJournal.reserve(remoteCmd), throwsStateError);

      expect((await otherComputerRemote.read('req:1'))?.commandId, 'cmd-other');
    },
  );

  testWidgets(
    'APNs tap with host-prefixed threadId opens Desktop A workspace at remote HostScopedId and reports wireThreadId to setVisible',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final desktopA = ComputerProfile(
        address: 'wss://relay.example.com/ws/v1/connect',
        token: 'tok-a',
        computerKey: base64Url
            .encode(List<int>.filled(32, 21))
            .replaceAll('=', ''),
        name: 'Desktop A',
      );
      final desktopAId = await reminderComputerId(desktopA);
      final remoteReminder = MobileReminder(
        version: 1,
        eventId: 'evt-remote-b',
        threadId: 'host:host-b:th-remote',
        kind: ReminderKind.approval,
        computerId: desktopAId,
      );

      final reminderBridge = _TestReminderBridge(pendingTap: remoteReminder);
      final connection = _FakeMultiHostAppConnection(computer: desktopA);
      addTearDown(connection.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mobileReminderBridgeProvider.overrideWithValue(reminderBridge),
            offlineCacheProvider.overrideWithValue(
              OfflineCacheStore(
                directory: () => Future.error(MissingPluginException()),
              ),
            ),
            computersProvider.overrideWith(() => _TestComputers([desktopA])),
            computerReconnectFactoryProvider.overrideWithValue(
              (computer, identity, onChange) => ComputerReconnect(
                dial: () async => connection,
                observe: () async =>
                    throw const ConnectionFailure('incompatible'),
                onChange: onChange,
              ),
            ),
            multiComputerCoordinatorFactoryProvider.overrideWithValue(
              (cacheStore) => MultiComputerCoordinator(
                cacheStore: cacheStore,
                observeStatus: (_) async =>
                    throw const ConnectionFailure('incompatible'),
                fetchSummary: (_, _) async =>
                    throw const ConnectionFailure('offline'),
              ),
            ),
          ],
          child: const PigcodeApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Workspace opened Desktop A with remote target HostScopedId('host-b', 'th-remote').
      final workspaceWidget = tester.widget<MobileWorkspace>(
        find.byType(MobileWorkspace),
      );
      expect(
        workspaceWidget.initialThreadRef,
        const HostScopedId('host-b', 'th-remote'),
      );
      expect(
        find.textContaining('来自远端主机 B 的审批内容', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('本地主机 A 消息', findRichText: true),
        findsNothing,
      );

      // Foreground visibility reports wireThreadId ('host:host-b:th-remote') for APNs suppression.
      expect(
        reminderBridge.visibleCalls.any(
          (call) =>
              call.computerId == desktopAId &&
              call.threadId == 'host:host-b:th-remote',
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'tapping a remote host summary item in ComputersHub opens Desktop A at remote HostScopedId',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final desktopA = ComputerProfile(
        address: 'wss://relay.example.com/ws/v1/connect',
        token: 'tok-a',
        computerKey: base64Url
            .encode(List<int>.filled(32, 22))
            .replaceAll('=', ''),
        name: 'Desktop A',
      );
      final desktopAId = await reminderComputerId(desktopA);
      final reminderBridge = _TestReminderBridge();
      final connection = _FakeMultiHostAppConnection(computer: desktopA);
      addTearDown(connection.dispose);

      late MultiComputerCoordinator coordinator;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mobileReminderBridgeProvider.overrideWithValue(reminderBridge),
            offlineCacheProvider.overrideWithValue(
              OfflineCacheStore(
                directory: () => Future.error(MissingPluginException()),
              ),
            ),
            computersProvider.overrideWith(() => _TestComputers([desktopA])),
            computerReconnectFactoryProvider.overrideWithValue(
              (computer, identity, onChange) => ComputerReconnect(
                dial: () async => connection,
                observe: () async =>
                    throw const ConnectionFailure('incompatible'),
                onChange: onChange,
              ),
            ),
            multiComputerCoordinatorFactoryProvider.overrideWithValue((
              cacheStore,
            ) {
              coordinator = MultiComputerCoordinator(
                cacheStore: cacheStore,
                observeStatus: (_) async =>
                    throw const ConnectionFailure('incompatible'),
                fetchSummary: (_, _) async => MobileComputerSummary(
                  computerId: desktopAId,
                  computerName: 'Desktop A',
                  syncedAt: DateTime.utc(2026, 11, 30, 8, 5),
                  counts: const MobileSummaryCounts(
                    attention: 1,
                    error: 0,
                    unread: 0,
                    working: 0,
                    total: 1,
                  ),
                  items: const [
                    MobileSummaryItem(
                      threadId: 'th-remote',
                      projectId: 'proj-b',
                      projectName: 'RemoteApp',
                      title: '远端审批会话',
                      updatedAt: '2026-11-30T08:05:00.000Z',
                      status: MobileThreadStatus.waitingApproval,
                      pendingKind: MobileThreadPendingKind.approval,
                      pendingPreview: '等待审批',
                      unread: true,
                      pinned: false,
                      hostId: 'host-b',
                      hostName: 'Mac Studio',
                      badgeColor: MobileHostBadgeColor.green,
                    ),
                  ],
                  truncated: false,
                ),
              );
              return coordinator;
            }),
          ],
          child: const PigcodeApp(),
        ),
      );
      await tester.pumpAndSettle();

      await coordinator.refreshComputer(desktopA.computerKey, force: true);
      await tester.pumpAndSettle();

      // Remote host badge renders on the summary row.
      expect(
        find.byKey(const ValueKey('summary-item-host-badge-host-b')),
        findsOneWidget,
      );

      // Tap remote summary item -> opens Desktop A straight into Host B's th-remote!
      await tester.tap(find.text('远端审批会话'));
      await tester.pumpAndSettle();

      final workspaceWidget = tester.widget<MobileWorkspace>(
        find.byType(MobileWorkspace),
      );
      expect(
        workspaceWidget.initialThreadRef,
        const HostScopedId('host-b', 'th-remote'),
      );
      expect(
        find.textContaining('来自远端主机 B 的审批内容', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('本地主机 A 消息', findRichText: true),
        findsNothing,
      );
    },
  );
}

class _TestComputers extends Computers {
  _TestComputers(this._profiles);

  final List<ComputerProfile> _profiles;

  @override
  Future<List<ComputerProfile>> build() async {
    identity = await NoiseIdentity.create(List<int>.filled(32, 7));
    deviceId = await publicKeyFingerprint(identity.publicKey);
    deviceNumber = deviceId.substring(0, 8).toUpperCase();
    return _profiles;
  }
}

class _TestReminderBridge extends MobileReminderBridge {
  _TestReminderBridge({this.pendingTap});

  MobileReminder? pendingTap;
  final List<({String? computerId, String? threadId})> visibleCalls = [];

  @override
  void watch({VoidCallback? onTap, VoidCallback? onSettingsChanged}) {}

  @override
  Future<MobileReminder?> takeTap() async {
    final tap = pendingTap;
    pendingTap = null;
    return tap;
  }

  @override
  Future<MobileReminderSettings> settings() async =>
      const MobileReminderSettings(
        enabled: true,
        permission: MobileReminderPermission.granted,
      );

  @override
  Future<void> setVisible(String? computerId, String? threadId) async {
    visibleCalls.add((computerId: computerId, threadId: threadId));
  }
}

class _FakeAppHostRpc implements HostRequests {
  _FakeAppHostRpc({required this.catalog});

  final MobileHostCatalog catalog;
  final _notifications = StreamController<Map<String, dynamic>>.broadcast();

  @override
  Stream<Map<String, dynamic>> get notifications => _notifications.stream;

  Future<void> dispose() => _notifications.close();

  @override
  Future<Object?> call(String method, Map<String, Object?> params) async {
    if (method == MobileHostsMethods.list) {
      return catalog.toJson();
    }
    if (method == MobileHostsMethods.subscribe) {
      return const {'subscribed': true};
    }
    if (method == MobileHostsMethods.rpc) {
      final hostId = params['hostId'] as String;
      final innerMethod = params['method'] as String;
      final innerParams =
          (params['params'] as Map<Object?, Object?>?)
              ?.cast<String, Object?>() ??
          const <String, Object?>{};
      return _handleHost(hostId, innerMethod, innerParams);
    }
    return _handleHost(localHostId, method, params);
  }

  Future<Object?> _handleHost(
    String hostId,
    String method,
    Map<String, Object?> params,
  ) async {
    switch (method) {
      case MobileSidebarMethods.projectList:
        final offset = (params['offset'] as int?) ?? 0;
        if (offset > 0) return const <Object>[];
        return hostId == localHostId
            ? [
                const MobileProjectSummary(
                  id: 'proj-a',
                  name: 'LocalApp',
                ).toJson(),
              ]
            : [
                const MobileProjectSummary(
                  id: 'proj-b',
                  name: 'RemoteApp',
                ).toJson(),
              ];
      case MobileSidebarMethods.threadList:
        final offset = (params['offset'] as int?) ?? 0;
        if (offset > 0) return const <Object>[];
        return hostId == localHostId
            ? [
                const MobileThreadSummary(
                  id: 'th-local',
                  projectId: 'proj-a',
                  title: '本地会话',
                  updatedAt: '2026-11-30T08:00:00.000Z',
                  archived: false,
                  pinned: false,
                  status: MobileThreadStatus.completed,
                  unread: false,
                ).toJson(),
              ]
            : [
                const MobileThreadSummary(
                  id: 'th-remote',
                  projectId: 'proj-b',
                  title: '远端审批会话',
                  updatedAt: '2026-11-30T08:05:00.000Z',
                  archived: false,
                  pinned: false,
                  status: MobileThreadStatus.waitingApproval,
                  unread: true,
                ).toJson(),
              ];
      case MobileSidebarMethods.subscribe:
        return const <String, dynamic>{};
      case MobileTimelineMethods.subscribe:
        final text = hostId == localHostId ? '本地主机 A 消息' : '来自远端主机 B 的审批内容';
        return {
          'page': {
            'events': [
              {
                'seq': 1,
                'kind': 'message.assistant',
                'createdAt': '2026-11-30T08:05:00.000Z',
                'text': text,
              },
            ],
            'through': 1,
            'nextBefore': null,
          },
          'live': null,
        };
      case MobileTimelineMethods.unsubscribe:
        return const <String, dynamic>{};
      default:
        return const <String, Object?>{};
    }
  }
}

class _FakeMultiHostAppConnection implements MobileConnection {
  _FakeMultiHostAppConnection({required this.computer})
    : _rpc = _FakeAppHostRpc(
        catalog: MobileHostCatalog(
          defaultTargetHostId: localHostId,
          hosts: const [
            MobileHostDescriptor(
              id: localHostId,
              name: 'Desktop A',
              kind: MobileHostKind.local,
              badgeColor: MobileHostBadgeColor.blue,
              status: MobileHostStatus.connected,
              proxySupported: true,
            ),
            MobileHostDescriptor(
              id: 'host-b',
              name: 'Mac Studio',
              kind: MobileHostKind.desktop,
              badgeColor: MobileHostBadgeColor.green,
              status: MobileHostStatus.connected,
              proxySupported: true,
            ),
          ],
        ),
      ) {
    hosts = MobileHostsClient(_rpc, supported: true);
  }

  @override
  final ComputerProfile computer;
  final _FakeAppHostRpc _rpc;
  final _done = Completer<void>();
  final Map<String, MobileHostScope> _scopes = {};

  @override
  late final MobileHostsClient hosts;

  @override
  String get computerName => computer.name;
  @override
  String get computerId => '';
  @override
  String get deviceId => 'device-test';
  @override
  bool get isDirect => false;
  @override
  bool get revoked => false;
  @override
  Future<void> get done => _done.future;
  @override
  bool get supportsSidebar => true;
  @override
  bool get supportsSidebarCommands => true;
  @override
  bool get supportsTimeline => true;
  @override
  bool get supportsRunCommands => false;
  @override
  bool get supportsRequestCommands => false;
  @override
  bool get supportsDraftCommands => false;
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
  bool get supportsAttachments => false;
  @override
  bool get supportsWorkbenchRead => false;
  @override
  bool get supportsWorkbenchWrite => false;
  @override
  bool get supportsPreviewTunnel => false;
  @override
  bool get supportsTerminal => false;
  @override
  bool get supportsProjectManage => false;
  @override
  bool get supportsProjectWorktrees => false;
  @override
  bool get supportsAgentManage => false;
  @override
  bool get supportsScheduleManage => false;
  @override
  bool get supportsPluginManage => false;
  @override
  bool get supportsComputerSummary => false;
  @override
  bool get supportsHostProxy => true;

  @override
  MobileHostScope forHost(String hostId) => _scopes.putIfAbsent(
    hostId,
    () => MobileHostScope(
      hostId: hostId,
      rootRpc: _rpc,
      computerName: hostId == localHostId ? 'Desktop A' : 'Mac Studio',
      supportsRunCommands: false,
      supportsRequestCommands: false,
      supportsDraftCommands: false,
      supportsQueueCommands: false,
      supportsTimelineResume: false,
      supportsRunChanges: false,
      supportsComposerControls: false,
      supportsComposerMentions: false,
      supportsAttachments: false,
      supportsWorkbenchRead: false,
      supportsWorkbenchWrite: false,
      supportsPreviewTunnel: false,
      supportsTerminal: false,
      supportsProjectManage: false,
      supportsProjectWorktrees: false,
      supportsAgentManage: false,
      supportsScheduleManage: false,
      supportsPluginManage: false,
      supportsComputerSummary: false,
    ),
  );

  @override
  Future<MobileSidebar> openSidebar() => forHost(localHostId).openSidebar();

  @override
  Future<MobileTimeline> openTimeline(
    String threadId, {
    TimelineSnapshot? resumeFrom,
  }) => forHost(localHostId).openTimeline(threadId, resumeFrom: resumeFrom);

  @override
  Future<void> disposeHost(String hostId) async {
    await _scopes.remove(hostId)?.dispose();
  }

  @override
  Future<void> reportReminderSettings(MobileReminderSettings settings) async {}

  @override
  Future<void> close() async => dispose();

  Future<void> dispose() async {
    for (final scope in _scopes.values) {
      await scope.dispose();
    }
    _scopes.clear();
    await hosts.dispose();
    await _rpc.dispose();
    if (!_done.isCompleted) _done.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestJournalCommand implements JournalCommand {
  const _TestJournalCommand({
    required this.commandId,
    required this.slot,
    required this.payload,
  });

  @override
  final String commandId;
  @override
  final String slot;
  final String payload;

  @override
  Map<String, Object?> toJson() => {'commandId': commandId, 'payload': payload};

  static _TestJournalCommand decode(String slot, Map<String, dynamic> data) =>
      _TestJournalCommand(
        commandId: data['commandId'] as String,
        slot: slot,
        payload: data['payload'] as String,
      );
}

class _FakeJournalConnection implements MobileConnection {
  _FakeJournalConnection(int seed)
    : computer = ComputerProfile(
        address: 'wss://localhost/ws/v1/connect',
        token: 'fixture',
        computerKey: base64Url
            .encode(List<int>.filled(32, seed))
            .replaceAll('=', ''),
        name: '电脑 $seed',
      );

  @override
  final ComputerProfile computer;

  @override
  String get deviceId => 'device-test';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
