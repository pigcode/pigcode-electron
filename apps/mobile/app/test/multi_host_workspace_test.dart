import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_mobile/host_scoped_id.dart';
import 'package:pigcode_mobile/multi_host_workspace.dart';
import 'package:pigcode_mobile/offline_cache.dart';
import 'package:pigcode_mobile/sidebar_host_widgets.dart';
import 'package:pigcode_mobile/sidebar_menu.dart';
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

final _hostC = MobileHostDescriptor(
  id: 'host-c',
  name: 'Linux Rig',
  kind: MobileHostKind.headless,
  badgeColor: MobileHostBadgeColor.amber,
  status: MobileHostStatus.offline,
  proxySupported: true,
  lastConnectedAt: DateTime.utc(2026, 11, 28, 14, 30).millisecondsSinceEpoch,
);

const _hostD = MobileHostDescriptor(
  id: 'host-d',
  name: 'Old Mini',
  kind: MobileHostKind.desktop,
  badgeColor: MobileHostBadgeColor.slate,
  status: MobileHostStatus.connected,
  proxySupported: false,
);

const _projA = MobileProjectSummary(id: 'proj-a', name: 'Pigcode');
const _projB = MobileProjectSummary(id: 'proj-b', name: 'pigcode');
const _projBLab = MobileProjectSummary(id: 'proj-b-lab', name: 'Lab');
const _projC = MobileProjectSummary(id: 'proj-c', name: 'Infra');
const _projD = MobileProjectSummary(id: 'proj-d', name: 'LegacyApp');

const _threadA1 = MobileThreadSummary(
  id: 't-a1',
  projectId: 'proj-a',
  title: '本地重构',
  updatedAt: '2026-11-29T12:00:00.000Z',
  archived: false,
  pinned: false,
  status: MobileThreadStatus.completed,
  unread: true,
  readTarget: MobileThreadReadTarget(runId: 'run-a1', revision: 1),
);

const _threadB1 = MobileThreadSummary(
  id: 't-b1',
  projectId: 'proj-b',
  title: '远端构建',
  updatedAt: '2026-11-29T13:00:00.000Z',
  archived: false,
  pinned: false,
  status: MobileThreadStatus.running,
  unread: true,
  readTarget: MobileThreadReadTarget(runId: 'run-b1', revision: 0),
);

const _threadB2 = MobileThreadSummary(
  id: 't-b2',
  projectId: 'proj-b-lab',
  title: '实验脚本',
  updatedAt: '2026-11-29T11:00:00.000Z',
  archived: false,
  pinned: false,
  status: MobileThreadStatus.idle,
  unread: false,
);

const _threadC1 = MobileThreadSummary(
  id: 't-c1',
  projectId: 'proj-c',
  title: '离线巡检',
  updatedAt: '2026-11-28T10:00:00.000Z',
  archived: false,
  pinned: false,
  status: MobileThreadStatus.waitingApproval,
  unread: true,
  readTarget: MobileThreadReadTarget(runId: 'run-c1', revision: 1),
);

const _threadD1 = MobileThreadSummary(
  id: 't-d1',
  projectId: 'proj-d',
  title: '旧版同步',
  updatedAt: '2026-11-27T10:00:00.000Z',
  archived: false,
  pinned: false,
  status: MobileThreadStatus.waitingApproval,
  unread: true,
  readTarget: MobileThreadReadTarget(runId: 'run-d1', revision: 1),
);

final _syncTime = DateTime.utc(2026, 11, 29, 13, 0);

SidebarSnapshot _snap(
  List<MobileProjectSummary> projects,
  List<MobileThreadSummary> threads,
) => SidebarSnapshot(projects: projects, threads: threads, syncedAt: _syncTime);

MultiHostWorkspaceData _buildFourHostData() {
  final catalog = MobileHostCatalog(
    defaultTargetHostId: localHostId,
    hosts: [_hostA, _hostB, _hostC, _hostD],
  );
  return MultiHostWorkspaceData(
    catalog: catalog,
    entriesByHost: {
      _hostA.id: MultiHostSidebarEntry(
        host: _hostA,
        snapshot: _snap(const [_projA], const [_threadA1]),
        live: true,
      ),
      _hostB.id: MultiHostSidebarEntry(
        host: _hostB,
        snapshot: _snap(
          const [_projB, _projBLab],
          const [_threadB1, _threadB2],
        ),
        live: true,
      ),
      _hostC.id: MultiHostSidebarEntry(
        host: _hostC,
        snapshot: _snap(const [_projC], const [_threadC1]),
        live: false,
      ),
      _hostD.id: MultiHostSidebarEntry(
        host: _hostD,
        snapshot: _snap(const [_projD], const [_threadD1]),
        live: false,
      ),
    },
    online: true,
  );
}

class _RecordingCommands implements MobileSidebarCommands {
  final calls = <String>[];
  final acknowledged = <(String, MobileThreadReadTarget)>[];

  @override
  Future<void> setPinned(String threadId, bool pinned) async {
    calls.add('setPinned:$threadId:$pinned');
  }

  @override
  Future<void> archive(String threadId, bool archived) async {
    calls.add('archive:$threadId:$archived');
  }

  @override
  Future<void> markRead(String threadId, bool read) async {
    calls.add('markRead:$threadId:$read');
  }

  @override
  Future<void> markAllRead() async {
    calls.add('markAllRead');
  }

  @override
  Future<void> acknowledgeRead(
    String threadId,
    MobileThreadReadTarget target,
  ) async {
    calls.add('acknowledgeRead:$threadId:${target.runId}:${target.revision}');
    acknowledged.add((threadId, target));
  }
}

class _FakeSidebar implements MobileSidebar {
  _FakeSidebar(this._snapshot);

  SidebarSnapshot? _snapshot;
  final controller = StreamController<SidebarSnapshot>.broadcast();
  int refreshCalls = 0;
  bool closed = false;

  void emit(SidebarSnapshot next) {
    _snapshot = next;
    controller.add(next);
  }

  @override
  SidebarSnapshot? get snapshot => _snapshot;

  @override
  Stream<SidebarSnapshot> get updates => controller.stream;

  @override
  Future<void> refresh() async {
    refreshCalls++;
  }

  @override
  Future<void> close() async {
    closed = true;
    await controller.close();
  }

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

class _FakeHostScope implements MobileHostScope {
  _FakeHostScope({
    required this.hostId,
    required this.sidebar,
    this.openSidebarGate,
  });

  @override
  final String hostId;
  final _FakeSidebar sidebar;
  Completer<MobileSidebar>? openSidebarGate;
  Completer<void>? closeSidebarGate;
  final _RecordingCommands recordedCommands = _RecordingCommands();
  int openSidebarCalls = 0;
  int closeSidebarCalls = 0;
  int closeTimelineCalls = 0;
  final openedTimelines = <String>[];
  bool disposed = false;

  @override
  bool get isLocal => hostId == localHostId;

  @override
  bool get isDisposed => disposed;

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
  MobileSidebarCommands get sidebarCommands => recordedCommands;

  @override
  Future<MobileSidebar> openSidebar() async {
    openSidebarCalls++;
    if (openSidebarGate case final gate?) {
      return gate.future;
    }
    return sidebar;
  }

  @override
  Future<void> closeSidebar() async {
    closeSidebarCalls++;
    if (closeSidebarGate case final gate?) {
      await gate.future;
    }
  }

  @override
  Future<void> closeTimeline() async {
    closeTimelineCalls++;
  }

  @override
  Future<MobileTimeline> openTimeline(
    String threadId, {
    TimelineSnapshot? resumeFrom,
  }) async {
    openedTimelines.add(threadId);
    return _FakeTimeline(
      TimelineSnapshot(
        events: const [
          MobileTimelineEvent(
            seq: 1,
            kind: MobileTimelineKind.runCompleted,
            runId: 'run-b1',
            createdAt: '2026-11-29T13:00:00.000Z',
            text: '远端完成',
          ),
        ],
        through: 1,
        cursor: 1,
        nextBefore: null,
        live: null,
      ),
    );
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await closeSidebar();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHostsClient implements MobileHostsClient {
  _FakeHostsClient({
    required this.initialCatalog,
    Map<String, MobileHostSnapshot>? snapshots,
    Set<String>? failingSnapshots,
    Map<String, Completer<MobileHostSnapshot>>? snapshotGates,
  }) : _latest = initialCatalog,
       _snapshots = Map<String, MobileHostSnapshot>.of(snapshots ?? const {}),
       _failingSnapshots = Set<String>.of(failingSnapshots ?? const {}),
       _snapshotGates = Map<String, Completer<MobileHostSnapshot>>.of(
         snapshotGates ?? const {},
       );

  final MobileHostCatalog initialCatalog;
  final Map<String, MobileHostSnapshot> _snapshots;
  final Set<String> _failingSnapshots;
  final Map<String, Completer<MobileHostSnapshot>> _snapshotGates;
  final controller = StreamController<MobileHostCatalog>.broadcast();
  MobileHostCatalog? _latest;
  int listCalls = 0;
  int subscribeCalls = 0;
  final snapshotCalls = <String>[];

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
  Future<MobileHostCatalog> list() async {
    listCalls++;
    return _latest ?? initialCatalog;
  }

  @override
  Future<void> subscribe() async {
    subscribeCalls++;
  }

  @override
  Future<MobileHostSnapshot> snapshot(String hostId) async {
    snapshotCalls.add(hostId);
    if (_snapshotGates[hostId] case final gate?) {
      return gate.future;
    }
    if (_failingSnapshots.contains(hostId)) {
      throw const MobileRpcFailure(
        MobileRpcProblem(
          code: 'RESOURCE_NOT_AVAILABLE',
          message: 'snapshot unavailable',
          retryable: true,
        ),
      );
    }
    return _snapshots[hostId] ??
        MobileHostSnapshot(
          hostId: hostId,
          projects: const [],
          threads: const [],
        );
  }

  @override
  Future<void> dispose() async {
    await controller.close();
  }
}

class _FakeMultiHostConnection implements MobileConnection {
  _FakeMultiHostConnection({
    required this.supportsHostProxy,
    required this.scopes,
    this.hostsClient,
    this.computerName = 'MacBook Pro',
  });

  final doneCompleter = Completer<void>();
  final Map<String, _FakeHostScope> scopes;
  final _FakeHostsClient? hostsClient;
  final disposedHosts = <String>[];

  @override
  final bool supportsHostProxy;

  @override
  final String computerName;

  @override
  String get computerId => 'comp-a';

  @override
  ComputerProfile get computer => ComputerProfile(
    address: 'wss://relay.example.com/ws/v1/connect',
    token: 'tok-a',
    computerKey: base64Url.encode(List<int>.filled(32, 7)).replaceAll('=', ''),
    name: computerName,
  );

  @override
  Future<void> get done => doneCompleter.future;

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
  MobileHostsClient get hosts => hostsClient!;

  @override
  MobileHostScope forHost(String hostId) => scopes[hostId]!;

  @override
  Future<void> disposeHost(String hostId) async {
    disposedHosts.add(hostId);
    await scopes[hostId]?.dispose();
  }

  @override
  MobileSidebarCommands get sidebarCommands =>
      scopes[localHostId]!.sidebarCommands;

  @override
  Future<MobileSidebar> openSidebar() => scopes[localHostId]!.openSidebar();

  @override
  Future<MobileTimeline> openTimeline(
    String threadId, {
    TimelineSnapshot? resumeFrom,
  }) => scopes[localHostId]!.openTimeline(threadId, resumeFrom: resumeFrom);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _app(Widget child) => MaterialApp(
  builder: (context, inner) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: true),
    child: inner!,
  ),
  home: Scaffold(body: child),
);

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('SidebarMenu single-host zero-noise', () {
    testWidgets('renders no host status pill or host badges for 1 host', (
      tester,
    ) async {
      final focus = FocusNode();
      addTearDown(focus.dispose);
      final singleHostData = MultiHostWorkspaceData(
        catalog: MobileHostCatalog(
          defaultTargetHostId: localHostId,
          hosts: const [_hostA],
        ),
        entriesByHost: {
          _hostA.id: MultiHostSidebarEntry(
            host: _hostA,
            snapshot: _snap(const [_projA], const [_threadA1]),
            live: true,
          ),
        },
        online: true,
      );

      expect(singleHostData.isMultiHost, isFalse);

      await tester.pumpWidget(
        _app(
          SidebarMenu(
            snapshot: singleHostData.localSnapshot,
            multiHost: singleHostData,
            selectedId: _threadA1.id,
            selectedThreadRef: HostScopedId.local(_threadA1.id),
            computerName: _hostA.name,
            online: true,
            onSelect: (_) {},
            onComputers: () {},
            focusNode: focus,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('sidebar-hosts-status-pill')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('sidebar-host-badge-local')),
        findsNothing,
      );
      expect(find.text('本地重构'), findsOneWidget);
      // 仅底部电脑栏显示 MacBook Pro，会话行不应出现主机徽章副本。
      expect(find.text('MacBook Pro'), findsOneWidget);
    });
  });

  group('SidebarMenu multi-host mixed view & logical projects', () {
    testWidgets(
      'merges same-name projects across hosts, shows host badges, and renders offline/legacy snapshots',
      (tester) async {
        final focus = FocusNode();
        addTearDown(focus.dispose);
        final data = _buildFourHostData();
        HostScopedId? tapped;

        await tester.pumpWidget(
          _app(
            SidebarMenu(
              snapshot: data.localSnapshot,
              multiHost: data,
              selectedId: _threadA1.id,
              selectedThreadRef: const HostScopedId('host-b', 't-b1'),
              computerName: _hostA.name,
              online: true,
              onSelect: (_) {},
              onSelectScoped: (ref) => tapped = ref,
              onComputers: () {},
              focusNode: focus,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Host status summary pill shows offline + update required counts.
        final statusPill = find.byKey(
          const ValueKey('sidebar-hosts-status-pill'),
        );
        expect(statusPill, findsOneWidget);
        expect(
          find.descendant(
            of: statusPill,
            matching: find.text('4 台主机 · 1 台离线 · 1 台需更新'),
          ),
          findsOneWidget,
        );

        // Same-name "Pigcode" / "pigcode" projects merge into ONE logical project header inside the list.
        expect(
          find.descendant(
            of: find.byType(ListView),
            matching: find.text('Pigcode'),
          ),
          findsOneWidget,
        );
        expect(find.text('pigcode'), findsNothing);
        // Both Host A and Host B threads appear under the merged logical project.
        expect(find.text('本地重构'), findsOneWidget);
        expect(find.text('远端构建'), findsOneWidget);
        // Other host projects & snapshot threads appear too.
        expect(find.text('Lab'), findsOneWidget);
        expect(find.text('实验脚本'), findsOneWidget);
        expect(find.text('Infra'), findsOneWidget);
        expect(find.text('离线巡检'), findsOneWidget);
        expect(find.text('LegacyApp'), findsOneWidget);
        expect(find.text('旧版同步'), findsOneWidget);

        // Host badges appear on threads, including offline & update-required tags.
        expect(find.text('Mac Studio'), findsWidgets);
        expect(find.text('Linux Rig · 离线'), findsOneWidget);
        expect(find.text('Old Mini · 需更新'), findsOneWidget);
        // Offline C & legacy D suppress stale live markers ("等你处理").
        expect(find.text('等你处理'), findsNothing);

        // Tapping a remote thread emits HostScopedId with its owning hostId.
        await tester.tap(find.text('远端构建'));
        await tester.pumpAndSettle();
        expect(tapped, const HostScopedId('host-b', 't-b1'));
      },
    );

    testWidgets(
      'opens host status sheet listing all hosts with kind and status labels',
      (tester) async {
        final focus = FocusNode();
        addTearDown(focus.dispose);
        final data = _buildFourHostData();

        await tester.pumpWidget(
          _app(
            SidebarMenu(
              snapshot: data.localSnapshot,
              multiHost: data,
              selectedId: null,
              computerName: _hostA.name,
              online: true,
              onSelect: (_) {},
              onComputers: () {},
              focusNode: focus,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('sidebar-hosts-status-pill')),
        );
        await tester.pumpAndSettle();

        final sheet = find.byType(BottomSheet);
        expect(sheet, findsOneWidget);
        expect(
          find.descendant(of: sheet, matching: find.text('MacBook Pro')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('Mac Studio')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('Linux Rig')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('Old Mini')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.textContaining('本机')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.textContaining('桌面')),
          findsNWidgets(2),
        );
        expect(
          find.descendant(of: sheet, matching: find.textContaining('无界面')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('在线')),
          findsNWidgets(2),
        );
        expect(
          find.descendant(of: sheet, matching: find.text('离线')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('需更新')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.textContaining('最后在线')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'opens host picker for 2-host logical project actions and dispatches directly for 1-host projects',
      (tester) async {
        final focus = FocusNode();
        addTearDown(focus.dispose);

        // Include offline host C also bound to "Pigcode" to verify disabled host entry.
        const projCPigcode = MobileProjectSummary(
          id: 'proj-c-pig',
          name: 'Pigcode',
        );
        final data = MultiHostWorkspaceData(
          catalog: MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: [_hostA, _hostB, _hostC],
          ),
          entriesByHost: {
            _hostA.id: MultiHostSidebarEntry(
              host: _hostA,
              snapshot: _snap(const [_projA], const [_threadA1]),
              live: true,
            ),
            _hostB.id: MultiHostSidebarEntry(
              host: _hostB,
              snapshot: _snap(
                const [_projB, _projBLab],
                const [_threadB1, _threadB2],
              ),
              live: true,
            ),
            _hostC.id: MultiHostSidebarEntry(
              host: _hostC,
              snapshot: _snap(const [projCPigcode], const []),
              live: false,
            ),
          },
          online: true,
        );

        (String, String?)? newThreadCall;
        (String, String)? worktreeCall;

        await tester.pumpWidget(
          _app(
            SidebarMenu(
              snapshot: data.localSnapshot,
              multiHost: data,
              selectedId: null,
              computerName: _hostA.name,
              online: true,
              onSelect: (_) {},
              onComputers: () {},
              focusNode: focus,
              onNewThread: (_) {},
              onNewThreadOnHost: (hostId, projectId) =>
                  newThreadCall = (hostId, projectId),
              onManageWorktreesOnHost: (hostId, project) =>
                  worktreeCall = (hostId, project.id),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Tap "+" on merged multi-host project "Pigcode" -> host picker opens.
        await tester.tap(find.byTooltip('在Pigcode新建会话'));
        await tester.pumpAndSettle();
        expect(find.text('选择目标主机'), findsOneWidget);

        // Offline Linux Rig should be disabled; tapping it does not close the sheet.
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('Linux Rig'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('选择目标主机'), findsOneWidget);
        expect(newThreadCall, isNull);

        // Picking online Mac Studio dispatches onNewThreadOnHost('host-b', 'proj-b').
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('Mac Studio'),
          ),
        );
        await tester.pumpAndSettle();
        expect(newThreadCall, ('host-b', 'proj-b'));

        // 2. Tap "⋯" on merged multi-host project -> choose "管理 worktree" -> pick Host B.
        await tester.tap(find.byTooltip('Pigcode更多操作'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('管理 worktree'));
        await tester.pumpAndSettle();
        expect(find.text('选择目标主机'), findsOneWidget);
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('Mac Studio'),
          ),
        );
        await tester.pumpAndSettle();
        expect(worktreeCall, ('host-b', 'proj-b'));

        // 3. Tap "+" on 1-host project "Lab" -> dispatches directly without picker.
        newThreadCall = null;
        await tester.tap(find.byTooltip('在Lab新建会话'));
        await tester.pumpAndSettle();
        expect(find.text('选择目标主机'), findsNothing);
        expect(newThreadCall, ('host-b', 'proj-b-lab'));
      },
    );

    testWidgets(
      'routes thread commands to the owning host, disables writes on offline/legacy hosts, and marks all interactive hosts read',
      (tester) async {
        final focus = FocusNode();
        addTearDown(focus.dispose);
        final data = _buildFourHostData();
        final commandsByHost = <String, _RecordingCommands>{
          _hostA.id: _RecordingCommands(),
          _hostB.id: _RecordingCommands(),
          _hostC.id: _RecordingCommands(),
          _hostD.id: _RecordingCommands(),
        };

        await tester.pumpWidget(
          _app(
            SidebarMenu(
              snapshot: data.localSnapshot,
              multiHost: data,
              selectedId: null,
              computerName: _hostA.name,
              online: true,
              onSelect: (_) {},
              onComputers: () {},
              focusNode: focus,
              commands: commandsByHost[_hostA.id],
              commandsForHost: (hostId) => commandsByHost[hostId],
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Pin a thread on Host B -> routed strictly to Host B, NOT local.
        await tester.longPress(find.text('远端构建'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('置顶'));
        await tester.pumpAndSettle();
        expect(commandsByHost[_hostB.id]!.calls, ['setPinned:t-b1:true']);
        expect(commandsByHost[_hostA.id]!.calls, isEmpty);

        // Archive a thread on Host B -> routed strictly to Host B.
        await tester.longPress(find.text('远端构建'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('归档'));
        await tester.pumpAndSettle();
        expect(commandsByHost[_hostB.id]!.calls, [
          'setPinned:t-b1:true',
          'archive:t-b1:true',
        ]);

        // Offline Host C thread disables write actions even when Desktop A is online.
        await tester.longPress(find.text('离线巡检'));
        await tester.pumpAndSettle();
        expect(find.text('置顶'), findsNothing);
        expect(find.text('归档'), findsNothing);

        // Legacy Host D (proxySupported: false) thread disables write actions.
        await tester.longPress(find.text('旧版同步'));
        await tester.pumpAndSettle();
        expect(find.text('置顶'), findsNothing);
        expect(find.text('归档'), findsNothing);

        // "全部标为已读" dispatches markAllRead only to interactive online hosts A & B.
        await tester.tap(find.byTooltip('分组和筛选'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全部标为已读'));
        await tester.pumpAndSettle();
        expect(commandsByHost[_hostA.id]!.calls, ['markAllRead']);
        expect(commandsByHost[_hostB.id]!.calls, [
          'setPinned:t-b1:true',
          'archive:t-b1:true',
          'markAllRead',
        ]);
        expect(commandsByHost[_hostC.id]!.calls, isEmpty);
        expect(commandsByHost[_hostD.id]!.calls, isEmpty);
      },
    );
  });

  group('MultiHostWorkspaceController live reconciliation & cache', () {
    test(
      'subscribes to hosts.changed, reconciles live/snapshot/cache hosts, handles offline/removal and connection.done',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'pigcode_multi_host_test_',
        );
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });
        final store = OfflineCacheStore(directory: () async => dir);
        final computerKey = base64Url
            .encode(List<int>.filled(32, 9))
            .replaceAll('=', '');
        final cache = store.open(computerKey);

        // Pre-seed cache for host-e (whose server snapshot will fail).
        const hostE = MobileHostDescriptor(
          id: 'host-e',
          name: 'Cached Box',
          kind: MobileHostKind.headless,
          badgeColor: MobileHostBadgeColor.rose,
          status: MobileHostStatus.offline,
          proxySupported: true,
        );
        final cachedHostESnap = _snap(
          const [MobileProjectSummary(id: 'proj-e', name: 'CachedProj')],
          const [
            MobileThreadSummary(
              id: 't-e1',
              projectId: 'proj-e',
              title: '本地缓存会话',
              updatedAt: '2026-11-26T09:00:00.000Z',
              archived: false,
              pinned: false,
              status: MobileThreadStatus.completed,
              unread: false,
            ),
          ],
        );
        await cache.saveHostSidebar(hostE.id, cachedHostESnap);

        final sidebarA = _FakeSidebar(_snap(const [_projA], const [_threadA1]));
        final sidebarB = _FakeSidebar(_snap(const [_projB], const [_threadB1]));
        final scopeA = _FakeHostScope(hostId: _hostA.id, sidebar: sidebarA);
        final scopeB = _FakeHostScope(hostId: _hostB.id, sidebar: sidebarB);
        final scopeC = _FakeHostScope(
          hostId: _hostC.id,
          sidebar: _FakeSidebar(null),
        );
        final scopeD = _FakeHostScope(
          hostId: _hostD.id,
          sidebar: _FakeSidebar(null),
        );
        final scopeE = _FakeHostScope(
          hostId: hostE.id,
          sidebar: _FakeSidebar(null),
        );

        final hostsClient = _FakeHostsClient(
          initialCatalog: MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: [_hostA, _hostB, _hostC, _hostD, hostE],
          ),
          snapshots: {
            _hostC.id: MobileHostSnapshot(
              hostId: _hostC.id,
              projects: const [_projC],
              threads: const [_threadC1],
              syncedAt: _syncTime.millisecondsSinceEpoch,
            ),
            _hostD.id: MobileHostSnapshot(
              hostId: _hostD.id,
              projects: const [_projD],
              threads: const [_threadD1],
              syncedAt: _syncTime.millisecondsSinceEpoch,
            ),
          },
          failingSnapshots: {hostE.id},
        );

        final connection = _FakeMultiHostConnection(
          supportsHostProxy: true,
          scopes: {
            _hostA.id: scopeA,
            _hostB.id: scopeB,
            _hostC.id: scopeC,
            _hostD.id: scopeD,
            hostE.id: scopeE,
          },
          hostsClient: hostsClient,
        );

        final container = ProviderContainer();
        addTearDown(container.dispose);

        final provider = multiHostWorkspaceProvider((
          connection: connection,
          cache: cache,
        ));
        final sub = container.listen(provider, (_, _) {});
        addTearDown(sub.close);

        // Wait deterministically for initial microtask refresh + concurrent reconciliation.
        await Future<void>.microtask(() {});
        await container.read(provider.notifier).refresh();

        final initial = container.read(provider);
        expect(initial, isNotNull);
        expect(initial!.online, isTrue);
        expect(initial.isMultiHost, isTrue);
        expect(hostsClient.listCalls, 1);
        expect(hostsClient.subscribeCalls, 1);

        // Interactive A & B opened live sidebars; offline/legacy C/D/E did NOT.
        expect(scopeA.openSidebarCalls, 1);
        expect(scopeB.openSidebarCalls, 1);
        expect(scopeC.openSidebarCalls, 0);
        expect(scopeD.openSidebarCalls, 0);
        expect(scopeE.openSidebarCalls, 0);
        expect(
          hostsClient.snapshotCalls,
          containsAll(['host-c', 'host-d', 'host-e']),
        );

        expect(initial.entryOf(_hostA.id)!.live, isTrue);
        expect(initial.entryOf(_hostA.id)!.snapshot!.threads.single.id, 't-a1');
        expect(initial.entryOf(_hostB.id)!.live, isTrue);
        expect(initial.entryOf(_hostB.id)!.snapshot!.threads.single.id, 't-b1');
        expect(initial.entryOf(_hostC.id)!.live, isFalse);
        expect(initial.entryOf(_hostC.id)!.snapshot!.threads.single.id, 't-c1');
        expect(initial.entryOf(_hostD.id)!.live, isFalse);
        expect(initial.entryOf(_hostD.id)!.snapshot!.threads.single.id, 't-d1');
        // Host E fell back cleanly to local offline cache.
        expect(initial.entryOf(hostE.id)!.live, isFalse);
        expect(initial.entryOf(hostE.id)!.snapshot!.threads.single.id, 't-e1');

        // Verify persistence into OfflineCacheStore.
        final savedCatalog = await cache.loadHostCatalog();
        expect(savedCatalog?.hosts.map((h) => h.id).toList(), [
          _hostA.id,
          _hostB.id,
          _hostC.id,
          _hostD.id,
          hostE.id,
        ]);
        expect(
          (await cache.loadHostSidebar(_hostB.id))?.threads.single.id,
          't-b1',
        );
        expect(
          (await cache.loadHostSidebar(_hostC.id))?.threads.single.id,
          't-c1',
        );

        // Live sidebar update on Host B propagates into state and cache.
        const updatedB1 = MobileThreadSummary(
          id: 't-b1',
          projectId: 'proj-b',
          title: '远端构建（已更新）',
          updatedAt: '2026-11-29T13:05:00.000Z',
          archived: false,
          pinned: true,
          status: MobileThreadStatus.completed,
          unread: false,
        );
        sidebarB.emit(_snap(const [_projB], const [updatedB1]));
        await _waitUntil(
          () =>
              container
                  .read(provider)
                  ?.entryOf(_hostB.id)
                  ?.snapshot
                  ?.threads
                  .single
                  .title ==
              '远端构建（已更新）',
        );
        expect(
          container
              .read(provider)!
              .entryOf(_hostB.id)!
              .snapshot!
              .threads
              .single
              .title,
          '远端构建（已更新）',
        );

        // Host B goes offline -> closeSidebar called, live becomes false, snapshot retained.
        const hostBOffline = MobileHostDescriptor(
          id: 'host-b',
          name: 'Mac Studio',
          kind: MobileHostKind.desktop,
          badgeColor: MobileHostBadgeColor.green,
          status: MobileHostStatus.offline,
          proxySupported: true,
        );
        hostsClient.pushCatalog(
          MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: [_hostA, hostBOffline, _hostC, _hostD, hostE],
          ),
        );
        await _waitUntil(
          () =>
              scopeB.closeSidebarCalls == 1 &&
              container.read(provider)?.entryOf(_hostB.id)?.live == false,
        );
        expect(scopeB.closeSidebarCalls, 1);
        final afterOffline = container.read(provider)!;
        expect(afterOffline.entryOf(_hostB.id)!.live, isFalse);
        expect(
          afterOffline.entryOf(_hostB.id)!.snapshot!.threads.single.title,
          '远端构建（已更新）',
        );

        // Host B is removed from catalog -> disposeHost called and entry removed.
        hostsClient.pushCatalog(
          MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: [_hostA, _hostC, _hostD],
          ),
        );
        await _waitUntil(
          () =>
              connection.disposedHosts.contains('host-b') &&
              container.read(provider)?.entryOf(_hostB.id) == null,
        );
        expect(connection.disposedHosts, contains('host-b'));
        expect(container.read(provider)!.entryOf(_hostB.id), isNull);

        // connection.done completes -> online becomes false and all entries live == false.
        connection.doneCompleter.complete();
        await _waitUntil(() => container.read(provider)?.online == false);
        final afterDone = container.read(provider)!;
        expect(afterDone.online, isFalse);
        expect(afterDone.entryOf(_hostA.id)!.live, isFalse);
        expect(
          afterDone.entryOf(_hostA.id)!.snapshot!.threads.single.id,
          't-a1',
        );

        // Disposing the container cancels all stream subscriptions.
        expect(hostsClient.controller.hasListener, isTrue);
        expect(sidebarA.controller.hasListener, isTrue);
        container.dispose();
        await _waitUntil(
          () =>
              !hostsClient.controller.hasListener &&
              !sidebarA.controller.hasListener &&
              !sidebarB.controller.hasListener,
        );
        expect(hostsClient.controller.hasListener, isFalse);
        expect(sidebarA.controller.hasListener, isFalse);
        expect(sidebarB.controller.hasListener, isFalse);
      },
    );

    test(
      'hosts.changed arriving while openSidebar is in flight does not duplicate-open or close the live sidebar',
      () async {
        final sidebarA = _FakeSidebar(_snap(const [_projA], const [_threadA1]));
        final sidebarB = _FakeSidebar(_snap(const [_projB], const [_threadB1]));
        final gateB = Completer<MobileSidebar>();
        final scopeA = _FakeHostScope(hostId: _hostA.id, sidebar: sidebarA);
        final scopeB = _FakeHostScope(
          hostId: _hostB.id,
          sidebar: sidebarB,
          openSidebarGate: gateB,
        );
        final hostsClient = _FakeHostsClient(
          initialCatalog: MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA, _hostB],
          ),
          snapshots: {
            _hostC.id: MobileHostSnapshot(
              hostId: _hostC.id,
              projects: const [_projC],
              threads: const [_threadC1],
              syncedAt: _syncTime.millisecondsSinceEpoch,
            ),
          },
        );
        final connection = _FakeMultiHostConnection(
          supportsHostProxy: true,
          scopes: {_hostA.id: scopeA, _hostB.id: scopeB},
          hostsClient: hostsClient,
        );

        final container = ProviderContainer();
        addTearDown(container.dispose);
        final provider = multiHostWorkspaceProvider((
          connection: connection,
          cache: null,
        ));
        final sub = container.listen(provider, (_, _) {});
        addTearDown(sub.close);

        // Wait until Host B's openSidebar() is in flight (loading: true).
        await _waitUntil(() => scopeB.openSidebarCalls == 1);
        expect(container.read(provider)!.entryOf(_hostB.id)!.loading, isTrue);

        // Push hosts.changed while Host B's openSidebar() is still pending.
        hostsClient.pushCatalog(
          MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: [_hostA, _hostB, _hostC],
          ),
        );
        await _waitUntil(
          () => container.read(provider)?.entryOf(_hostC.id)?.snapshot != null,
        );

        // Must NOT open a second time or close Host B's sidebar.
        expect(scopeB.openSidebarCalls, 1);
        expect(scopeB.closeSidebarCalls, 0);

        // Complete the in-flight openSidebar -> Host B becomes live without being closed.
        gateB.complete(sidebarB);
        await _waitUntil(
          () => container.read(provider)?.entryOf(_hostB.id)?.live == true,
        );
        expect(scopeB.openSidebarCalls, 1);
        expect(scopeB.closeSidebarCalls, 0);
        expect(container.read(provider)!.entryOf(_hostB.id)!.loading, isFalse);
        expect(
          container
              .read(provider)!
              .entryOf(_hostB.id)!
              .snapshot!
              .threads
              .single
              .id,
          't-b1',
        );

        // Verify live updates still flow and dispose cancels every subscription.
        expect(hostsClient.controller.hasListener, isTrue);
        expect(sidebarA.controller.hasListener, isTrue);
        expect(sidebarB.controller.hasListener, isTrue);
        container.dispose();
        await _waitUntil(
          () =>
              !hostsClient.controller.hasListener &&
              !sidebarA.controller.hasListener &&
              !sidebarB.controller.hasListener,
        );
        expect(hostsClient.controller.hasListener, isFalse);
        expect(sidebarA.controller.hasListener, isFalse);
        expect(sidebarB.controller.hasListener, isFalse);
      },
    );

    test(
      'remote host transitioning offline -> connected re-opens live sidebar cleanly',
      () async {
        const hostBOffline = MobileHostDescriptor(
          id: 'host-b',
          name: 'Mac Studio',
          kind: MobileHostKind.desktop,
          badgeColor: MobileHostBadgeColor.green,
          status: MobileHostStatus.offline,
          proxySupported: true,
        );
        final sidebarA = _FakeSidebar(_snap(const [_projA], const [_threadA1]));
        final sidebarB = _FakeSidebar(_snap(const [_projB], const [_threadB1]));
        final scopeA = _FakeHostScope(hostId: _hostA.id, sidebar: sidebarA);
        final scopeB = _FakeHostScope(hostId: _hostB.id, sidebar: sidebarB);
        final hostsClient = _FakeHostsClient(
          initialCatalog: MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA, hostBOffline],
          ),
          snapshots: {
            _hostB.id: MobileHostSnapshot(
              hostId: _hostB.id,
              projects: const [_projB],
              threads: const [
                MobileThreadSummary(
                  id: 't-b-snap',
                  projectId: 'proj-b',
                  title: '离线快照会话',
                  updatedAt: '2026-11-28T10:00:00.000Z',
                  archived: false,
                  pinned: false,
                  status: MobileThreadStatus.completed,
                  unread: false,
                ),
              ],
              syncedAt: _syncTime.millisecondsSinceEpoch,
            ),
          },
        );
        final connection = _FakeMultiHostConnection(
          supportsHostProxy: true,
          scopes: {_hostA.id: scopeA, _hostB.id: scopeB},
          hostsClient: hostsClient,
        );

        final container = ProviderContainer();
        addTearDown(container.dispose);
        final provider = multiHostWorkspaceProvider((
          connection: connection,
          cache: null,
        ));
        final sub = container.listen(provider, (_, _) {});
        addTearDown(sub.close);

        await Future<void>.microtask(() {});
        await container.read(provider.notifier).refresh();
        expect(scopeB.openSidebarCalls, 0);
        expect(container.read(provider)!.entryOf(_hostB.id)!.live, isFalse);
        expect(
          container
              .read(provider)!
              .entryOf(_hostB.id)!
              .snapshot!
              .threads
              .single
              .id,
          't-b-snap',
        );

        // Transition Host B offline -> connected -> live sidebar opens & streams updates.
        hostsClient.pushCatalog(
          MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA, _hostB],
          ),
        );
        await _waitUntil(
          () =>
              scopeB.openSidebarCalls == 1 &&
              container.read(provider)?.entryOf(_hostB.id)?.live == true &&
              container.read(provider)?.entryOf(_hostB.id)?.loading == false,
        );
        expect(scopeB.openSidebarCalls, 1);
        expect(
          container
              .read(provider)!
              .entryOf(_hostB.id)!
              .snapshot!
              .threads
              .single
              .id,
          't-b1',
        );

        const nextThread = MobileThreadSummary(
          id: 't-b-live',
          projectId: 'proj-b',
          title: '上线后的实时会话',
          updatedAt: '2026-11-29T14:00:00.000Z',
          archived: false,
          pinned: false,
          status: MobileThreadStatus.running,
          unread: false,
        );
        sidebarB.emit(_snap(const [_projB], const [nextThread]));
        await _waitUntil(
          () =>
              container
                  .read(provider)
                  ?.entryOf(_hostB.id)
                  ?.snapshot
                  ?.threads
                  .single
                  .id ==
              't-b-live',
        );
        expect(
          container
              .read(provider)!
              .entryOf(_hostB.id)!
              .snapshot!
              .threads
              .single
              .title,
          '上线后的实时会话',
        );
      },
    );

    test(
      'supportsHostProxy == false builds single-host local catalog and degrades cleanly on connection.done',
      () async {
        final sidebarA = _FakeSidebar(_snap(const [_projA], const [_threadA1]));
        final scopeA = _FakeHostScope(hostId: _hostA.id, sidebar: sidebarA);
        final connection = _FakeMultiHostConnection(
          supportsHostProxy: false,
          scopes: {_hostA.id: scopeA},
          computerName: 'Legacy Desktop',
        );

        final container = ProviderContainer();
        addTearDown(container.dispose);

        final provider = multiHostWorkspaceProvider((
          connection: connection,
          cache: null,
        ));
        final sub = container.listen(provider, (_, _) {});
        addTearDown(sub.close);

        await Future<void>.microtask(() {});
        await container.read(provider.notifier).refresh();
        final initial = container.read(provider);
        expect(initial, isNotNull);
        expect(initial!.isMultiHost, isFalse);
        expect(initial.catalog.hosts.single.id, localHostId);
        expect(initial.catalog.hosts.single.name, 'Legacy Desktop');
        expect(initial.localSnapshot?.threads.single.id, 't-a1');
        expect(initial.entryOf(localHostId)!.live, isTrue);

        connection.doneCompleter.complete();
        await _waitUntil(() => container.read(provider)?.online == false);
        final offline = container.read(provider)!;
        expect(offline.online, isFalse);
        expect(offline.entryOf(localHostId)!.live, isFalse);
        expect(offline.localSnapshot?.threads.single.id, 't-a1');
      },
    );

    test(
      'loadCachedMultiHostWorkspace round-trips real encrypted OfflineCacheStore',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'pigcode_cached_multi_host_',
        );
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });
        final store = OfflineCacheStore(directory: () async => dir);
        final key = base64Url
            .encode(List<int>.filled(32, 12))
            .replaceAll('=', '');
        final cache = store.open(key);

        await cache.saveHostCatalog(
          MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA, _hostB],
          ),
        );
        await cache.saveHostSidebar(
          _hostA.id,
          _snap(const [_projA], const [_threadA1]),
        );
        await cache.saveHostSidebar(
          _hostB.id,
          _snap(const [_projB], const [_threadB1]),
        );

        final restored = await loadCachedMultiHostWorkspace(
          cache,
          fallbackComputerName: 'MacBook Pro',
        );
        expect(restored, isNotNull);
        expect(restored!.online, isFalse);
        expect(restored.isMultiHost, isTrue);
        expect(restored.entryOf(_hostA.id)!.live, isFalse);
        expect(
          restored.entryOf(_hostA.id)!.snapshot!.threads.single.id,
          't-a1',
        );
        expect(restored.entryOf(_hostB.id)!.live, isFalse);
        expect(
          restored.entryOf(_hostB.id)!.snapshot!.threads.single.id,
          't-b1',
        );
      },
    );

    test(
      'loadCachedMultiHostWorkspace falls back to legacy readSidebar when __hosts__ is absent',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'pigcode_cached_legacy_single_',
        );
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });
        final store = OfflineCacheStore(directory: () async => dir);
        final key = base64Url
            .encode(List<int>.filled(32, 13))
            .replaceAll('=', '');
        final cache = store.open(key);

        // Save only legacy local sidebar without saving a host catalog (__hosts__).
        await cache.saveSidebar(_snap(const [_projA], const [_threadA1]));
        expect(await cache.loadHostCatalog(), isNull);

        final restored = await loadCachedMultiHostWorkspace(
          cache,
          fallbackComputerName: 'Legacy Mac',
        );
        expect(restored, isNotNull);
        expect(restored!.online, isFalse);
        expect(restored.isMultiHost, isFalse);
        expect(restored.catalog.hosts.single.id, localHostId);
        expect(restored.catalog.hosts.single.name, 'Legacy Mac');
        expect(restored.entryOf(localHostId)!.live, isFalse);
        expect(restored.localSnapshot!.threads.single.id, 't-a1');
      },
    );

    test(
      'hostStatusLabel covers all host connection and compatibility states',
      () {
        MobileHostDescriptor hostWith(
          MobileHostStatus status, {
          bool proxySupported = true,
        }) => MobileHostDescriptor(
          id: 'h',
          name: 'Host',
          kind: MobileHostKind.desktop,
          badgeColor: MobileHostBadgeColor.blue,
          status: status,
          proxySupported: proxySupported,
        );

        expect(hostStatusLabel(hostWith(MobileHostStatus.connected)), '在线');
        expect(
          hostStatusLabel(
            hostWith(MobileHostStatus.connected, proxySupported: false),
          ),
          '需更新',
        );
        expect(hostStatusLabel(hostWith(MobileHostStatus.connecting)), '连接中');
        expect(hostStatusLabel(hostWith(MobileHostStatus.offline)), '离线');
        expect(hostStatusLabel(hostWith(MobileHostStatus.incompatible)), '需更新');
        expect(hostStatusLabel(hostWith(MobileHostStatus.revoked)), '已撤销');
        expect(hostStatusLabel(hostWith(MobileHostStatus.authFailed)), '认证失败');
      },
    );
  });

  group('MobileWorkspace multi-host integration', () {
    testWidgets('restores cached multi-host sidebar on offline cold start', (
      tester,
    ) async {
      final profile = ComputerProfile(
        address: 'wss://relay.example.com/ws/v1/connect',
        token: 'tok-offline',
        computerKey: base64Url
            .encode(List<int>.filled(32, 11))
            .replaceAll('=', ''),
        name: 'MacBook Pro',
      );
      final cache = _InMemoryOfflineCache(
        catalog: MobileHostCatalog(
          defaultTargetHostId: localHostId,
          hosts: const [_hostA, _hostB],
        ),
        sidebars: {
          _hostA.id: _snap(const [_projA], const [_threadA1]),
          _hostB.id: _snap(const [_projB], const [_threadB1]),
        },
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: MobileWorkspace(
              connection: null,
              connected: false,
              connectionLabel: '电脑离线',
              reconnect: () {},
              onComputers: () {},
              computer: profile,
              deviceId: 'phone-1',
              cache: cache,
              initialMenuOpen: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('sidebar-hosts-status-pill')),
        findsOneWidget,
      );
      expect(find.text('本地重构'), findsWidgets);
      expect(find.text('远端构建'), findsWidgets);
      expect(find.text('Mac Studio'), findsWidgets);
    });

    testWidgets(
      'routes remote thread timeline, read receipts, and header actions to the owning host scope',
      (tester) async {
        final originalLifecycle = tester.binding.lifecycleState;
        addTearDown(() {
          if (originalLifecycle != null) {
            tester.binding.handleAppLifecycleStateChanged(originalLifecycle);
          }
        });
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );

        final sidebarA = _FakeSidebar(_snap(const [_projA], const [_threadA1]));
        final sidebarB = _FakeSidebar(_snap(const [_projB], const [_threadB1]));
        final scopeA = _FakeHostScope(hostId: _hostA.id, sidebar: sidebarA);
        final scopeB = _FakeHostScope(hostId: _hostB.id, sidebar: sidebarB);
        final hostsClient = _FakeHostsClient(
          initialCatalog: MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA, _hostB],
          ),
        );
        final connection = _FakeMultiHostConnection(
          supportsHostProxy: true,
          scopes: {_hostA.id: scopeA, _hostB.id: scopeB},
          hostsClient: hostsClient,
        );

        final visibleStrings = <String?>[];
        final visibleScoped = <HostScopedId?>[];

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              ),
              home: MobileWorkspace(
                connection: connection,
                connected: true,
                connectionLabel: '已连接',
                reconnect: () {},
                onComputers: () {},
                initialThreadRef: const HostScopedId('host-b', 't-b1'),
                onVisibleThread: visibleStrings.add,
                onVisibleThreadScoped: visibleScoped.add,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Opened Host B's timeline, NOT local's.
        expect(scopeB.openedTimelines, ['t-b1']);
        expect(scopeA.openedTimelines, isEmpty);

        // Read receipt acknowledged on Host B, NOT local.
        expect(scopeB.recordedCommands.acknowledged, [
          ('t-b1', const MobileThreadReadTarget(runId: 'run-b1', revision: 0)),
        ]);
        expect(scopeA.recordedCommands.acknowledged, isEmpty);

        // Visible thread reported with wireThreadId and HostScopedId.
        expect(visibleStrings, contains('host:host-b:t-b1'));
        expect(visibleScoped, contains(const HostScopedId('host-b', 't-b1')));

        // Header thread action sheet routes pin command to Host B.
        await tester.tap(find.byTooltip('会话详情'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('置顶'));
        await tester.pumpAndSettle();
        expect(scopeB.recordedCommands.calls, contains('setPinned:t-b1:true'));
        expect(scopeA.recordedCommands.calls, isEmpty);
      },
    );

    testWidgets(
      'preserves remote initialThreadRef across offline-cache-first startup until live sync arrives',
      (tester) async {
        final profile = ComputerProfile(
          address: 'wss://relay.example.com/ws/v1/connect',
          token: 'tok-offline-first',
          computerKey: base64Url
              .encode(List<int>.filled(32, 14))
              .replaceAll('=', ''),
          name: 'MacBook Pro',
        );
        // Cache only knows about local Host A (no Host B cached yet).
        final cache = _InMemoryOfflineCache(
          catalog: MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA],
          ),
          sidebars: {
            _hostA.id: _snap(const [_projA], const [_threadA1]),
          },
        );

        Widget buildApp({
          required MobileConnection? connection,
          required bool connected,
        }) => ProviderScope(
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: MobileWorkspace(
              connection: connection,
              connected: connected,
              connectionLabel: connected ? '已连接' : '电脑离线',
              reconnect: () {},
              onComputers: () {},
              computer: profile,
              deviceId: 'phone-1',
              cache: cache,
              initialThreadRef: const HostScopedId('host-b', 't-b1'),
            ),
          ),
        );

        // 1. Offline cold start: cache loads local Host A, but initialThreadRef for Host B stays pending.
        await tester.pumpWidget(buildApp(connection: null, connected: false));
        await tester.pumpAndSettle();
        expect(find.text('本地重构'), findsNothing);

        // 2. Live connection arrives: Host A opens immediately, Host B opens after a delay.
        final sidebarA = _FakeSidebar(_snap(const [_projA], const [_threadA1]));
        final sidebarB = _FakeSidebar(_snap(const [_projB], const [_threadB1]));
        final gateB = Completer<MobileSidebar>();
        final scopeA = _FakeHostScope(hostId: _hostA.id, sidebar: sidebarA);
        final scopeB = _FakeHostScope(
          hostId: _hostB.id,
          sidebar: sidebarB,
          openSidebarGate: gateB,
        );
        final hostsClient = _FakeHostsClient(
          initialCatalog: MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA, _hostB],
          ),
        );
        final connection = _FakeMultiHostConnection(
          supportsHostProxy: true,
          scopes: {_hostA.id: scopeA, _hostB.id: scopeB},
          hostsClient: hostsClient,
        );

        await tester.pumpWidget(
          buildApp(connection: connection, connected: true),
        );
        await tester.pump();
        await tester.pump();

        // While Host B is still opening, Host A's thread must NOT hijack selection.
        expect(scopeA.openedTimelines, isEmpty);
        expect(scopeB.openSidebarCalls, 1);

        // 3. Host B finishes opening -> jumps straight to Host B's requested thread.
        gateB.complete(sidebarB);
        await tester.pumpAndSettle();
        expect(scopeB.openedTimelines, ['t-b1']);
        expect(scopeA.openedTimelines, isEmpty);
        expect(find.text('远端构建'), findsWidgets);
      },
    );

    testWidgets(
      'keeps reminder target waiting while offline host snapshot is still loading',
      (tester) async {
        final sidebarA = _FakeSidebar(_snap(const [_projA], const [_threadA1]));
        final scopeA = _FakeHostScope(hostId: _hostA.id, sidebar: sidebarA);
        final scopeC = _FakeHostScope(
          hostId: _hostC.id,
          sidebar: _FakeSidebar(null),
        );
        final snapshotGateC = Completer<MobileHostSnapshot>();
        final hostsClient = _FakeHostsClient(
          initialCatalog: MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: [_hostA, _hostC],
          ),
          snapshotGates: {_hostC.id: snapshotGateC},
        );
        final connection = _FakeMultiHostConnection(
          supportsHostProxy: true,
          scopes: {_hostA.id: scopeA, _hostC.id: scopeC},
          hostsClient: hostsClient,
        );
        const remoteReminder = MobileReminder(
          version: 1,
          eventId: 'req:offline-c',
          threadId: 'host:host-c:t-c1',
          kind: ReminderKind.approval,
          computerId:
              'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              ),
              home: MobileWorkspace(
                connection: connection,
                connected: true,
                connectionLabel: '已连接',
                reconnect: () {},
                onComputers: () {},
                openReminder: remoteReminder,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        // Offline Host C snapshot is still in flight -> must NOT declare unavailable yet.
        expect(hostsClient.snapshotCalls, contains(_hostC.id));
        expect(find.text('通知对应的会话已不可用。'), findsNothing);

        // Complete Host C's snapshot -> opens the notified offline snapshot thread cleanly.
        snapshotGateC.complete(
          MobileHostSnapshot(
            hostId: _hostC.id,
            projects: const [_projC],
            threads: const [_threadC1],
            syncedAt: _syncTime.millisecondsSinceEpoch,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('离线巡检'), findsWidgets);
        expect(find.text('通知对应的会话已不可用。'), findsNothing);
      },
    );

    test(
      'closeSidebar in-flight during offline -> online flap does not deadlock _openingHosts and live updates resume',
      () async {
        const hostBOffline = MobileHostDescriptor(
          id: 'host-b',
          name: 'Mac Studio',
          kind: MobileHostKind.desktop,
          badgeColor: MobileHostBadgeColor.green,
          status: MobileHostStatus.offline,
          proxySupported: true,
        );
        final sidebarA = _FakeSidebar(_snap(const [_projA], const [_threadA1]));
        final sidebarB = _FakeSidebar(_snap(const [_projB], const [_threadB1]));
        final scopeA = _FakeHostScope(hostId: _hostA.id, sidebar: sidebarA);
        final scopeB = _FakeHostScope(hostId: _hostB.id, sidebar: sidebarB);
        final hostsClient = _FakeHostsClient(
          initialCatalog: MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA, _hostB],
          ),
        );
        final connection = _FakeMultiHostConnection(
          supportsHostProxy: true,
          scopes: {_hostA.id: scopeA, _hostB.id: scopeB},
          hostsClient: hostsClient,
        );

        final container = ProviderContainer();
        addTearDown(container.dispose);
        final provider = multiHostWorkspaceProvider((
          connection: connection,
          cache: null,
        ));
        final sub = container.listen(provider, (_, _) {});
        addTearDown(sub.close);

        await Future<void>.microtask(() {});
        await container.read(provider.notifier).refresh();
        expect(scopeB.openSidebarCalls, 1);
        expect(container.read(provider)!.entryOf(_hostB.id)!.live, isTrue);

        // Hold closeSidebar in flight while Host B flaps offline -> online.
        final closeGate = Completer<void>();
        scopeB.closeSidebarGate = closeGate;
        hostsClient.pushCatalog(
          MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA, hostBOffline],
          ),
        );
        await _waitUntil(() => scopeB.closeSidebarCalls == 1);

        // Flip back online BEFORE closeSidebar finishes!
        hostsClient.pushCatalog(
          MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA, _hostB],
          ),
        );
        await _waitUntil(
          () =>
              scopeB.openSidebarCalls == 2 &&
              container.read(provider)?.entryOf(_hostB.id)?.live == true &&
              container.read(provider)?.entryOf(_hostB.id)?.loading == false,
        );

        // Release the stale closeSidebar future -> must NOT bump epoch, close timeline, or break live updates.
        closeGate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(scopeB.closeTimelineCalls, 0);
        expect(container.read(provider)!.entryOf(_hostB.id)!.live, isTrue);

        const resumedThread = MobileThreadSummary(
          id: 't-b-flapped',
          projectId: 'proj-b',
          title: '闪断恢复后的实时会话',
          updatedAt: '2026-11-29T15:00:00.000Z',
          archived: false,
          pinned: false,
          status: MobileThreadStatus.completed,
          unread: false,
        );
        sidebarB.emit(_snap(const [_projB], const [resumedThread]));
        await _waitUntil(
          () =>
              container
                  .read(provider)
                  ?.entryOf(_hostB.id)
                  ?.snapshot
                  ?.threads
                  .single
                  .id ==
              't-b-flapped',
        );
        expect(
          container
              .read(provider)!
              .entryOf(_hostB.id)!
              .snapshot!
              .threads
              .single
              .title,
          '闪断恢复后的实时会话',
        );
      },
    );

    test(
      'remote host online -> offline -> online calls closeTimeline on offline and reopens cleanly',
      () async {
        const hostBOffline = MobileHostDescriptor(
          id: 'host-b',
          name: 'Mac Studio',
          kind: MobileHostKind.desktop,
          badgeColor: MobileHostBadgeColor.green,
          status: MobileHostStatus.offline,
          proxySupported: true,
        );
        final sidebarA = _FakeSidebar(_snap(const [_projA], const [_threadA1]));
        final sidebarB = _FakeSidebar(_snap(const [_projB], const [_threadB1]));
        final scopeA = _FakeHostScope(hostId: _hostA.id, sidebar: sidebarA);
        final scopeB = _FakeHostScope(hostId: _hostB.id, sidebar: sidebarB);
        final hostsClient = _FakeHostsClient(
          initialCatalog: MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA, _hostB],
          ),
        );
        final connection = _FakeMultiHostConnection(
          supportsHostProxy: true,
          scopes: {_hostA.id: scopeA, _hostB.id: scopeB},
          hostsClient: hostsClient,
        );

        final container = ProviderContainer();
        addTearDown(container.dispose);
        final provider = multiHostWorkspaceProvider((
          connection: connection,
          cache: null,
        ));
        final sub = container.listen(provider, (_, _) {});
        addTearDown(sub.close);

        await Future<void>.microtask(() {});
        await container.read(provider.notifier).refresh();
        expect(scopeB.openSidebarCalls, 1);
        expect(scopeB.closeTimelineCalls, 0);

        hostsClient.pushCatalog(
          MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA, hostBOffline],
          ),
        );
        await _waitUntil(
          () =>
              scopeB.closeSidebarCalls == 1 &&
              scopeB.closeTimelineCalls == 1 &&
              container.read(provider)?.entryOf(_hostB.id)?.live == false,
        );
        expect(scopeB.closeSidebarCalls, 1);
        expect(scopeB.closeTimelineCalls, 1);

        hostsClient.pushCatalog(
          MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [_hostA, _hostB],
          ),
        );
        await _waitUntil(
          () =>
              scopeB.openSidebarCalls == 2 &&
              container.read(provider)?.entryOf(_hostB.id)?.live == true,
        );
        expect(scopeB.openSidebarCalls, 2);
      },
    );

    testWidgets(
      'keeps interactively selected remote thread across reconnect when local host finishes loading first',
      (tester) async {
        final sidebarA1 = _FakeSidebar(
          _snap(const [_projA], const [_threadA1]),
        );
        final sidebarB1 = _FakeSidebar(
          _snap(const [_projB], const [_threadB1]),
        );
        final scopeA1 = _FakeHostScope(hostId: _hostA.id, sidebar: sidebarA1);
        final scopeB1 = _FakeHostScope(hostId: _hostB.id, sidebar: sidebarB1);
        final conn1 = _FakeMultiHostConnection(
          supportsHostProxy: true,
          scopes: {_hostA.id: scopeA1, _hostB.id: scopeB1},
          hostsClient: _FakeHostsClient(
            initialCatalog: MobileHostCatalog(
              defaultTargetHostId: localHostId,
              hosts: const [_hostA, _hostB],
            ),
          ),
        );

        final activeTargets = <({String? threadId, bool draftOpen})>[];

        Widget buildWorkspace(MobileConnection conn) => ProviderScope(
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
              onActiveTargetChanged: activeTargets.add,
            ),
          ),
        );

        await tester.pumpWidget(buildWorkspace(conn1));
        await tester.pumpAndSettle();

        // Interactively open sidebar and select remote thread on Host B.
        await tester.tap(find.byTooltip('打开菜单'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(SidebarMenu),
            matching: find.text('远端构建'),
          ),
        );
        await tester.pumpAndSettle();
        expect(scopeB1.openedTimelines, ['t-b1']);

        // Reconnect with a new connection where local Host A finishes immediately and Host B is still opening.
        final sidebarA2 = _FakeSidebar(
          _snap(const [_projA], const [_threadA1]),
        );
        final sidebarB2 = _FakeSidebar(
          _snap(const [_projB], const [_threadB1]),
        );
        final gateB2 = Completer<MobileSidebar>();
        final scopeA2 = _FakeHostScope(hostId: _hostA.id, sidebar: sidebarA2);
        final scopeB2 = _FakeHostScope(
          hostId: _hostB.id,
          sidebar: sidebarB2,
          openSidebarGate: gateB2,
        );
        final conn2 = _FakeMultiHostConnection(
          supportsHostProxy: true,
          scopes: {_hostA.id: scopeA2, _hostB.id: scopeB2},
          hostsClient: _FakeHostsClient(
            initialCatalog: MobileHostCatalog(
              defaultTargetHostId: localHostId,
              hosts: const [_hostA, _hostB],
            ),
          ),
        );

        await tester.pumpWidget(buildWorkspace(conn2));
        await tester.pump();
        await tester.pump();

        // Must NOT hijack back to local Host A; preserved Host B thread stays visible.
        expect(scopeA2.openedTimelines, isEmpty);
        expect(find.text('远端构建'), findsWidgets);
        expect(activeTargets.last.threadId, 'host:host-b:t-b1');

        // Once Host B finishes opening on conn2, Host B's timeline opens on conn2.
        gateB2.complete(sidebarB2);
        await tester.pumpAndSettle();
        expect(scopeB2.openedTimelines, ['t-b1']);
        expect(scopeA2.openedTimelines, isEmpty);
      },
    );

    testWidgets(
      'showMultiHostStatusSheet renders offline cache state instead of green online when online == false and incompatible counts match',
      (tester) async {
        const incompatibleHost = MobileHostDescriptor(
          id: 'host-inc',
          name: 'Old Linux',
          kind: MobileHostKind.headless,
          badgeColor: MobileHostBadgeColor.slate,
          status: MobileHostStatus.incompatible,
          proxySupported: false,
        );
        final incompatibleData = MultiHostWorkspaceData(
          catalog: MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: [_hostA, _hostC, incompatibleHost],
          ),
          entriesByHost: {
            _hostA.id: MultiHostSidebarEntry(
              host: _hostA,
              snapshot: _snap(const [_projA], const [_threadA1]),
              live: true,
            ),
            _hostC.id: MultiHostSidebarEntry(
              host: _hostC,
              snapshot: _snap(const [_projC], const [_threadC1]),
              live: false,
            ),
            incompatibleHost.id: MultiHostSidebarEntry(
              host: incompatibleHost,
              snapshot: null,
              live: false,
            ),
          },
          online: true,
        );
        // Incompatible host is counted under updateRequiredCount, NOT offlineCount.
        expect(incompatibleData.offlineCount, 1);
        expect(incompatibleData.updateRequiredCount, 1);
        expect(
          multiHostStatusSummaryLabel(incompatibleData, online: true),
          '3 台主机 · 1 台离线 · 1 台需更新',
        );

        final focus = FocusNode();
        addTearDown(focus.dispose);
        final offlineData = _buildFourHostData().asOffline();
        await tester.pumpWidget(
          _app(
            SidebarMenu(
              snapshot: offlineData.localSnapshot,
              multiHost: offlineData,
              selectedId: null,
              computerName: _hostA.name,
              online: false,
              onSelect: (_) {},
              onComputers: () {},
              focusNode: focus,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('sidebar-hosts-status-pill')),
        );
        await tester.pumpAndSettle();

        final sheet = find.byType(BottomSheet);
        expect(sheet, findsOneWidget);
        expect(
          find.descendant(of: sheet, matching: find.text('在线')),
          findsNothing,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('只读快照')),
          findsNWidgets(4),
        );
        expect(
          find.descendant(of: sheet, matching: find.textContaining('离线缓存')),
          findsNWidgets(4),
        );
      },
    );
  });
}

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for condition after $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _InMemoryOfflineCache implements ComputerOfflineCache {
  _InMemoryOfflineCache({this.catalog, Map<String, SidebarSnapshot>? sidebars})
    : _sidebars = Map<String, SidebarSnapshot>.of(sidebars ?? const {});

  MobileHostCatalog? catalog;
  final Map<String, SidebarSnapshot> _sidebars;

  @override
  Future<MobileHostCatalog?> loadHostCatalog() async => catalog;

  @override
  Future<void> saveHostCatalog(MobileHostCatalog value) async {
    catalog = value;
  }

  @override
  Future<SidebarSnapshot?> loadHostSidebar(String hostId) async =>
      _sidebars[hostId];

  @override
  Future<void> saveHostSidebar(String hostId, SidebarSnapshot snapshot) async {
    _sidebars[hostId] = snapshot;
  }

  @override
  Future<SidebarSnapshot?> readSidebar() async => _sidebars[localHostId];

  @override
  Future<CachedTimeline?> readTimeline(String threadId) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
