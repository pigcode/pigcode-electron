import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_mobile/app_theme.dart';
import 'package:pigcode_mobile/computers_hub.dart';
import 'package:pigcode_mobile/host_scoped_id.dart';
import 'package:pigcode_mobile/multi_computer_summary.dart';
import 'package:pigcode_mobile/offline_cache.dart';
import 'package:pigcode_transport/pigcode_transport.dart';

ComputerProfile _computer(String suffix, String name) {
  final key = base64Url
      .encode(List<int>.filled(32, suffix.codeUnitAt(0)))
      .replaceAll('=', '');
  return ComputerProfile(
    computerKey: key,
    name: name,
    address: 'wss://relay.example.com/ws/v1/connect',
    token: 'tok-$suffix',
  );
}

MobileComputerSummary _summary({
  required String idHex,
  required String name,
  required DateTime syncedAt,
  required List<MobileSummaryItem> items,
  int working = 0,
  int total = 0,
}) {
  final attention = items.where((i) => i.isAttention).length;
  final error = items.where((i) => i.isError).length;
  final unread = items.where((i) => i.isUnread).length;
  return MobileComputerSummary(
    computerId: idHex * 64,
    computerName: name,
    syncedAt: syncedAt,
    counts: MobileSummaryCounts(
      attention: attention,
      error: error,
      unread: unread,
      working: working,
      total: total == 0 ? items.length + working : total,
    ),
    items: items,
    truncated: false,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  late OfflineCacheStore cacheStore;
  late NoiseIdentity identity;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('pigcode-multi-summary-');
    cacheStore = OfflineCacheStore(directory: () async => tempDir);
    identity = await NoiseIdentity.create();
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('加密缓存按 computerKey 隔离持久化摘要且不被 saveSidebar 覆盖，clear 后彻底销毁', () async {
    final macA = _computer('a', 'MacBook Pro');
    final macB = _computer('b', 'Mac mini');
    final summaryA = _summary(
      idHex: 'a',
      name: 'MacBook Pro',
      syncedAt: DateTime.utc(2026, 11, 26, 12, 0),
      items: const [
        MobileSummaryItem(
          threadId: 't-a',
          projectId: 'p-1',
          projectName: 'pigcode',
          title: '等待审批脚本',
          updatedAt: '2026-11-26T12:00:00Z',
          status: MobileThreadStatus.waitingApproval,
          pendingKind: MobileThreadPendingKind.approval,
          pendingPreview: 'Bash · 运行测试',
          unread: true,
          pinned: false,
        ),
      ],
    );
    final summaryB = _summary(
      idHex: 'b',
      name: 'Mac mini',
      syncedAt: DateTime.utc(2026, 11, 26, 11, 0),
      items: const [],
    );

    final cacheA = cacheStore.open(macA.computerKey);
    final cacheB = cacheStore.open(macB.computerKey);
    await cacheA.saveSummary(summaryA);
    await cacheB.saveSummary(summaryB);
    // 保存空侧栏不应清理保留槽位 __summary__
    await cacheA.saveSidebar(
      SidebarSnapshot(
        projects: const [],
        threads: const [],
        syncedAt: DateTime.utc(2026, 11, 26, 12, 1),
      ),
    );

    expect(
      (await cacheA.readSummary())?.items.single.pendingPreview,
      'Bash · 运行测试',
    );
    expect((await cacheB.readSummary())?.items, isEmpty);

    await cacheStore.clear(macA.computerKey);
    expect(await cacheA.readSummary(), isNull);
    expect((await cacheB.readSummary())?.computerName, 'Mac mini');
  });

  test('跨电脑汇总按紧急度排序、并发上限受控、冷却生效并支持强制刷新', () async {
    var clock = DateTime.utc(2026, 11, 26, 14, 0, 0);
    final computers = [
      _computer('a', 'MacBook Pro'),
      _computer('b', 'Mac mini'),
      _computer('c', 'Lab Server'),
      _computer('d', 'NAS'),
      _computer('e', 'Studio'),
    ];
    var inFlight = 0;
    var maxInFlight = 0;
    final fetchCounts = <String, int>{};

    final coordinator = MultiComputerCoordinator(
      cacheStore: cacheStore,
      now: () => clock,
      maxConcurrency: 2,
      autoCooldown: const Duration(seconds: 20),
      observeStatus: (_) async => throw const ConnectionFailure('incompatible'),
      fetchSummary: (computer, _) async {
        inFlight++;
        if (inFlight > maxInFlight) maxInFlight = inFlight;
        fetchCounts[computer.computerKey] =
            (fetchCounts[computer.computerKey] ?? 0) + 1;
        await Future<void>.delayed(const Duration(milliseconds: 25));
        inFlight--;
        if (computer.name == 'Mac mini') {
          return _summary(
            idHex: 'b',
            name: 'Mac mini',
            syncedAt: clock,
            items: const [
              MobileSummaryItem(
                threadId: 't-mini-approval',
                projectId: 'p-m',
                projectName: 'backend',
                title: '生产发布确认',
                updatedAt: '2026-11-26T13:59:00Z',
                status: MobileThreadStatus.waitingApproval,
                pendingKind: MobileThreadPendingKind.approval,
                pendingPreview: '执行部署脚本',
                unread: true,
                pinned: false,
              ),
              MobileSummaryItem(
                threadId: 't-mini-unread',
                projectId: 'p-m',
                projectName: 'backend',
                title: '单测跑完',
                updatedAt: '2026-11-26T14:00:00Z',
                status: MobileThreadStatus.completed,
                unread: true,
                pinned: false,
              ),
            ],
            working: 1,
          );
        }
        if (computer.name == 'Lab Server') {
          return _summary(
            idHex: 'c',
            name: 'Lab Server',
            syncedAt: clock,
            items: const [
              MobileSummaryItem(
                threadId: 't-lab-error',
                projectId: 'p-l',
                projectName: 'ml-train',
                title: '训练任务中断',
                updatedAt: '2026-11-26T13:58:00Z',
                status: MobileThreadStatus.failed,
                unread: false,
                pinned: false,
              ),
            ],
          );
        }
        return _summary(
          idHex: 'e',
          name: computer.name,
          syncedAt: clock,
          items: const [],
        );
      },
    );
    addTearDown(coordinator.dispose);

    coordinator.updateComputers(computers, identity: identity);
    // MacBook Pro 作为当前活跃电脑，本地直接从实时侧栏衍生摘要，不走后台短连接
    coordinator.setActiveComputer(
      computerKey: computers[0].computerKey,
      connected: true,
      sidebar: SidebarSnapshot(
        projects: const [MobileProjectSummary(id: 'p-a', name: 'frontend')],
        threads: const [
          MobileThreadSummary(
            id: 't-mac-question',
            projectId: 'p-a',
            title: '请确认视觉方案',
            updatedAt: '2026-11-26T13:55:00Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.waitingApproval,
            pendingKind: MobileThreadPendingKind.question,
            unread: false,
          ),
        ],
        syncedAt: clock,
      ),
    );

    await coordinator.refreshAll(force: true);

    expect(maxInFlight, lessThanOrEqualTo(2));
    expect(fetchCounts[computers[0].computerKey], isNull);
    expect(fetchCounts[computers[1].computerKey], 1);
    expect(fetchCounts[computers[2].computerKey], 1);

    // 跨机紧急度计数仅统计「非当前电脑」的 attention + error：Mac mini(1) + Lab(1) = 2
    expect(coordinator.otherComputersUrgentCount, 2);
    expect(coordinator.totalCounts.attention, 2);
    expect(coordinator.totalCounts.error, 1);
    expect(coordinator.totalCounts.unread, 1);
    expect(coordinator.totalCounts.working, 1);

    // 排序：attention 按时间倒序（t-mini-approval 13:59 > t-mac-question 13:55）> error（t-lab-error）> unread（t-mini-unread）
    final all = coordinator.inboxItems();
    expect(all.map((e) => e.item.threadId).toList(), [
      't-mini-approval',
      't-mac-question',
      't-lab-error',
      't-mini-unread',
    ]);
    expect(
      coordinator
          .inboxItems(filter: CrossComputerFilter.attention)
          .map((e) => e.item.threadId)
          .toList(),
      ['t-mini-approval', 't-mac-question'],
    );
    expect(
      coordinator
          .inboxItems(computerKey: computers[1].computerKey)
          .map((e) => e.item.threadId)
          .toList(),
      ['t-mini-approval', 't-mini-unread'],
    );

    // 冷却期内非强制刷新跳过，强制刷新立即生效
    clock = clock.add(const Duration(seconds: 5));
    await coordinator.refreshComputer(computers[1].computerKey, force: false);
    expect(fetchCounts[computers[1].computerKey], 1);
    await coordinator.refreshComputer(computers[1].computerKey, force: true);
    expect(fetchCounts[computers[1].computerKey], 2);
  });

  test('单台非当前电脑收到 device-revoked 时仅标记该电脑，不影响其他电脑与汇总', () async {
    final macA = _computer('a', 'MacBook Pro');
    final macB = _computer('b', 'Mac mini');
    final coordinator = MultiComputerCoordinator(
      cacheStore: cacheStore,
      observeStatus: (_) async => throw const ConnectionFailure('incompatible'),
      fetchSummary: (computer, _) async {
        if (computer.computerKey == macB.computerKey) {
          throw const ConnectionFailure('device-revoked');
        }
        return _summary(
          idHex: 'a',
          name: 'MacBook Pro',
          syncedAt: DateTime.utc(2026, 11, 26, 14, 0),
          items: const [],
        );
      },
    );
    addTearDown(coordinator.dispose);

    coordinator.updateComputers([macA, macB], identity: identity);
    coordinator.setActiveComputer(
      computerKey: macA.computerKey,
      connected: true,
    );

    await coordinator.refreshComputer(macB.computerKey, force: true);

    final entryB = coordinator.entryFor(macB.computerKey)!;
    final entryA = coordinator.entryFor(macA.computerKey)!;
    expect(entryB.isRevoked, isTrue);
    expect(entryB.lastError, 'device-revoked');
    expect(entryA.isRevoked, isFalse);
    expect(entryA.activeConnected, isTrue);
  });

  testWidgets('汇总行展示远端主机色点徽章并在点击时传递 HostScopedId', (tester) async {
    final macA = _computer('a', 'Desktop A');
    final noDiskStore = OfflineCacheStore(
      directory: () => Future.error(MissingPluginException('no disk in test')),
    );
    final coordinator = MultiComputerCoordinator(
      cacheStore: noDiskStore,
      observeStatus: (_) async => throw const ConnectionFailure('incompatible'),
    );
    addTearDown(coordinator.dispose);

    coordinator.updateComputers([macA], identity: identity);
    coordinator.setActiveComputer(
      computerKey: macA.computerKey,
      connected: true,
      summary: _summary(
        idHex: 'a',
        name: 'Desktop A',
        syncedAt: DateTime.utc(2026, 11, 30, 8, 0),
        items: const [
          MobileSummaryItem(
            threadId: 'th-remote',
            projectId: 'p-remote',
            projectName: 'gpu-worker',
            title: '远端训练审批',
            updatedAt: '2026-11-30T08:00:00Z',
            status: MobileThreadStatus.waitingApproval,
            pendingKind: MobileThreadPendingKind.approval,
            pendingPreview: '运行训练脚本',
            unread: true,
            pinned: false,
            hostId: 'host-b',
            hostName: 'Mac Studio',
            badgeColor: MobileHostBadgeColor.green,
          ),
          MobileSummaryItem(
            threadId: 'th-local',
            projectId: 'p-local',
            projectName: 'pigcode',
            title: '本地未读会话',
            updatedAt: '2026-11-30T07:55:00Z',
            status: MobileThreadStatus.completed,
            unread: true,
            pinned: false,
          ),
        ],
      ),
    );

    final items = coordinator.inboxItems();
    expect(items[0].threadRef, const HostScopedId('host-b', 'th-remote'));
    expect(items[1].threadRef, const HostScopedId.local('th-local'));

    HostScopedId? openedScoped;
    CrossComputerInboxItem? openedInbox;

    await tester.pumpWidget(
      MaterialApp(
        theme: pigcodeTheme(Brightness.light),
        home: ComputersHub(
          coordinator: coordinator,
          loadingComputers: false,
          computersError: false,
          onRetryComputers: () {},
          selectedComputerKey: macA.computerKey,
          activeConnectionLabel: '已连接',
          working: false,
          updatingRelay: false,
          verificationCode: null,
          feedback: null,
          onBackToWorkspace: () {},
          onOpenReminderSettings: () {},
          onRefreshAll: () async {},
          onRefreshComputer: (_) async {},
          onSelectComputer: (_) {},
          onOpenInboxItem: (entry) => openedInbox = entry,
          onOpenScopedThread: (computer, threadRef) {
            expect(computer.computerKey, macA.computerKey);
            openedScoped = threadRef;
          },
          onForgetComputer: (_) {},
          onScanPair: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Remote summary item shows colored host badge with hostName; local item without hostId shows none.
    final badgeFinder = find.byKey(
      const ValueKey('summary-item-host-badge-host-b'),
    );
    expect(badgeFinder, findsOneWidget);
    expect(
      find.descendant(of: badgeFinder, matching: find.text('Mac Studio')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('summary-item-host-badge-local')),
      findsNothing,
    );

    // Tapping remote item emits HostScopedId('host-b', 'th-remote').
    await tester.tap(find.text('远端训练审批'));
    await tester.pump();
    expect(openedScoped, const HostScopedId('host-b', 'th-remote'));
    expect(openedInbox?.threadRef, const HostScopedId('host-b', 'th-remote'));
  });

  test('活跃多主机电脑收到本地侧栏快照更新时保留远端主机汇总条目、本地主机徽章与聚合计数', () async {
    final macA = _computer('a', 'Desktop A');
    final coordinator = MultiComputerCoordinator(
      cacheStore: cacheStore,
      observeStatus: (_) async => throw const ConnectionFailure('incompatible'),
    );
    addTearDown(coordinator.dispose);

    coordinator.updateComputers([macA], identity: identity);
    coordinator.setActiveComputer(
      computerKey: macA.computerKey,
      connected: true,
    );

    // 主连接拉取到的完整多主机汇总：包含本地主机（带 hostId/hostName/badgeColor 和预览）+ 远端 Host B 条目。
    coordinator.recordActiveSummary(
      macA.computerKey,
      MobileComputerSummary(
        computerId: 'a' * 64,
        computerName: 'Desktop A',
        syncedAt: DateTime.utc(2026, 11, 30, 8, 0),
        counts: const MobileSummaryCounts(
          attention: 2,
          error: 1,
          unread: 1,
          working: 2,
          total: 7,
        ),
        items: const [
          MobileSummaryItem(
            threadId: 'th-local-approve',
            projectId: 'p-local',
            projectName: 'pigcode',
            title: '本地审批会话',
            updatedAt: '2026-11-30T08:00:00Z',
            status: MobileThreadStatus.waitingApproval,
            pendingKind: MobileThreadPendingKind.approval,
            pendingPreview: 'Bash · 本地测试',
            unread: true,
            pinned: false,
            hostId: localHostId,
            hostName: 'Desktop A',
            badgeColor: MobileHostBadgeColor.blue,
          ),
          MobileSummaryItem(
            threadId: 'th-remote-approve',
            projectId: 'p-remote',
            projectName: 'gpu-worker',
            title: '远端审批会话',
            updatedAt: '2026-11-30T07:59:00Z',
            status: MobileThreadStatus.waitingApproval,
            pendingKind: MobileThreadPendingKind.approval,
            pendingPreview: 'Bash · 训练脚本',
            unread: true,
            pinned: false,
            hostId: 'host-b',
            hostName: 'Mac Studio',
            badgeColor: MobileHostBadgeColor.green,
          ),
          MobileSummaryItem(
            threadId: 'th-remote-err',
            projectId: 'p-remote',
            projectName: 'gpu-worker',
            title: '远端失败会话',
            updatedAt: '2026-11-30T07:58:00Z',
            status: MobileThreadStatus.failed,
            unread: false,
            pinned: false,
            hostId: 'host-b',
            hostName: 'Mac Studio',
            badgeColor: MobileHostBadgeColor.green,
          ),
          MobileSummaryItem(
            threadId: 'th-local-unread',
            projectId: 'p-local',
            projectName: 'pigcode',
            title: '本地未读会话',
            updatedAt: '2026-11-30T07:55:00Z',
            status: MobileThreadStatus.completed,
            unread: true,
            pinned: false,
            hostId: localHostId,
            hostName: 'Desktop A',
            badgeColor: MobileHostBadgeColor.blue,
          ),
        ],
        truncated: false,
      ),
    );

    // 本地侧栏快照实时更新：th-local-approve 仍在等待审批、th-local-unread 已被读掉，新增 1 个运行中会话。
    coordinator.setActiveComputer(
      computerKey: macA.computerKey,
      connected: true,
      sidebar: SidebarSnapshot(
        projects: const [MobileProjectSummary(id: 'p-local', name: 'pigcode')],
        threads: const [
          MobileThreadSummary(
            id: 'th-local-approve',
            projectId: 'p-local',
            title: '本地审批会话',
            updatedAt: '2026-11-30T08:01:00Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.waitingApproval,
            pendingKind: MobileThreadPendingKind.approval,
            unread: true,
          ),
          MobileThreadSummary(
            id: 'th-local-unread',
            projectId: 'p-local',
            title: '本地未读会话',
            updatedAt: '2026-11-30T07:55:00Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.completed,
            unread: false,
          ),
          MobileThreadSummary(
            id: 'th-local-running',
            projectId: 'p-local',
            title: '本地进行中',
            updatedAt: '2026-11-30T08:01:30Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.running,
            unread: false,
          ),
          MobileThreadSummary(
            id: 'th-local-idle',
            projectId: 'p-local',
            title: '本地普通会话',
            updatedAt: '2026-11-30T07:00:00Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.completed,
            unread: false,
          ),
        ],
        syncedAt: DateTime.utc(2026, 11, 30, 8, 2),
      ),
    );

    final summary = coordinator.entryFor(macA.computerKey)!.summary!;
    // 远端 Host B 条目与徽章完整保留，本地条目同步更新并保留本地主机徽章与 pendingPreview。
    expect(
      summary.items
          .map(
            (item) => HostScopedId(item.hostId ?? localHostId, item.threadId),
          )
          .toList(),
      const [
        HostScopedId.local('th-local-approve'),
        HostScopedId('host-b', 'th-remote-approve'),
        HostScopedId('host-b', 'th-remote-err'),
      ],
    );
    final localItem = summary.items.first;
    expect(localItem.hostId, localHostId);
    expect(localItem.hostName, 'Desktop A');
    expect(localItem.badgeColor, MobileHostBadgeColor.blue);
    expect(localItem.pendingPreview, 'Bash · 本地测试');

    final remoteItem = summary.items[1];
    expect(remoteItem.hostId, 'host-b');
    expect(remoteItem.hostName, 'Mac Studio');
    expect(remoteItem.badgeColor, MobileHostBadgeColor.green);
    expect(remoteItem.pendingPreview, 'Bash · 训练脚本');

    // 聚合计数保留远端贡献，同时准确反映本地 unread 归零。
    expect(summary.counts.attention, 2);
    expect(summary.counts.error, 1);
    expect(summary.counts.unread, 0);
    expect(summary.counts.working, 2);
    expect(summary.counts.total, 7);

    // 写入磁盘缓存的摘要同样未抹掉远端主机条目。
    final persisted = await cacheStore.open(macA.computerKey).readSummary();
    expect(
      persisted?.items.any(
        (item) =>
            item.hostId == 'host-b' && item.threadId == 'th-remote-approve',
      ),
      isTrue,
    );
  });

  test(
    '场景 A：活跃电脑本地 running 会话在 recordActiveSummary 后结束时 working 归零而非虚增',
    () async {
      final macA = _computer('a', 'Desktop A');
      final coordinator = MultiComputerCoordinator(
        cacheStore: cacheStore,
        observeStatus: (_) async =>
            throw const ConnectionFailure('incompatible'),
      );
      addTearDown(coordinator.dispose);

      coordinator.updateComputers([macA], identity: identity);
      // 1. 活跃电脑初始本地侧栏有 2 个运行中会话 + 1 个空闲会话（total=3, working=2）。
      coordinator.setActiveComputer(
        computerKey: macA.computerKey,
        connected: true,
        sidebar: SidebarSnapshot(
          projects: const [
            MobileProjectSummary(id: 'p-local', name: 'pigcode'),
          ],
          threads: const [
            MobileThreadSummary(
              id: 'th-run-1',
              projectId: 'p-local',
              title: '本地任务 1',
              updatedAt: '2026-11-30T08:00:00Z',
              archived: false,
              pinned: false,
              status: MobileThreadStatus.running,
              unread: false,
            ),
            MobileThreadSummary(
              id: 'th-run-2',
              projectId: 'p-local',
              title: '本地任务 2',
              updatedAt: '2026-11-30T08:00:10Z',
              archived: false,
              pinned: false,
              status: MobileThreadStatus.running,
              unread: false,
            ),
            MobileThreadSummary(
              id: 'th-idle',
              projectId: 'p-local',
              title: '本地空闲',
              updatedAt: '2026-11-30T07:50:00Z',
              archived: false,
              pinned: false,
              status: MobileThreadStatus.completed,
              unread: false,
            ),
          ],
          syncedAt: DateTime.utc(2026, 11, 30, 8, 0),
        ),
      );

      // 2. 主连接拉取多主机汇总：本地 working=2 + 远端 Host B working=0、attention=1（总 working=2, total=5）。
      coordinator.recordActiveSummary(
        macA.computerKey,
        MobileComputerSummary(
          computerId: 'a' * 64,
          computerName: 'Desktop A',
          syncedAt: DateTime.utc(2026, 11, 30, 8, 1),
          counts: const MobileSummaryCounts(
            attention: 1,
            error: 0,
            unread: 0,
            working: 2,
            total: 5,
          ),
          items: const [
            MobileSummaryItem(
              threadId: 'th-remote-approve',
              projectId: 'p-remote',
              projectName: 'gpu-worker',
              title: '远端审批会话',
              updatedAt: '2026-11-30T08:00:30Z',
              status: MobileThreadStatus.waitingApproval,
              pendingKind: MobileThreadPendingKind.approval,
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

      // 3. 本地 2 个运行中会话全部结束（working 降至 0）。
      coordinator.setActiveComputer(
        computerKey: macA.computerKey,
        connected: true,
        sidebar: SidebarSnapshot(
          projects: const [
            MobileProjectSummary(id: 'p-local', name: 'pigcode'),
          ],
          threads: const [
            MobileThreadSummary(
              id: 'th-run-1',
              projectId: 'p-local',
              title: '本地任务 1',
              updatedAt: '2026-11-30T08:02:00Z',
              archived: false,
              pinned: false,
              status: MobileThreadStatus.completed,
              unread: false,
            ),
            MobileThreadSummary(
              id: 'th-run-2',
              projectId: 'p-local',
              title: '本地任务 2',
              updatedAt: '2026-11-30T08:02:10Z',
              archived: false,
              pinned: false,
              status: MobileThreadStatus.completed,
              unread: false,
            ),
            MobileThreadSummary(
              id: 'th-idle',
              projectId: 'p-local',
              title: '本地空闲',
              updatedAt: '2026-11-30T07:50:00Z',
              archived: false,
              pinned: false,
              status: MobileThreadStatus.completed,
              unread: false,
            ),
          ],
          syncedAt: DateTime.utc(2026, 11, 30, 8, 2),
        ),
      );

      final summary = coordinator.entryFor(macA.computerKey)!.summary!;
      expect(summary.counts.working, 0);
      expect(summary.counts.attention, 1);
      expect(summary.counts.total, 5);
      expect(summary.items.single.hostId, 'host-b');
    },
  );

  test('场景 B：切走电脑后后台探针更新摘要再切回时，不沿用旧侧栏基线导致 working/total 虚增', () async {
    final macA = _computer('a', 'Desktop A');
    final macB = _computer('b', 'Desktop B');
    final coordinator = MultiComputerCoordinator(
      cacheStore: cacheStore,
      observeStatus: (_) async => throw const ConnectionFailure('incompatible'),
      fetchSummary: (computer, _) async {
        expect(computer.computerKey, macA.computerKey);
        // 探针返回 A 的新多主机摘要：本地已新增 2 个 running（共 3 个本地会话）+ 远端 Host B 1 个审批 + 1 个空闲（共 2 个远端会话）。
        return MobileComputerSummary(
          computerId: 'a' * 64,
          computerName: 'Desktop A',
          syncedAt: DateTime.utc(2026, 11, 30, 8, 5),
          counts: const MobileSummaryCounts(
            attention: 1,
            error: 0,
            unread: 0,
            working: 2,
            total: 5,
          ),
          items: const [
            MobileSummaryItem(
              threadId: 'th-remote-approve',
              projectId: 'p-remote',
              projectName: 'gpu-worker',
              title: '远端审批会话',
              updatedAt: '2026-11-30T08:04:00Z',
              status: MobileThreadStatus.waitingApproval,
              pendingKind: MobileThreadPendingKind.approval,
              unread: true,
              pinned: false,
              hostId: 'host-b',
              hostName: 'Mac Studio',
              badgeColor: MobileHostBadgeColor.green,
            ),
          ],
          truncated: false,
        );
      },
    );
    addTearDown(coordinator.dispose);

    coordinator.updateComputers([macA, macB], identity: identity);
    // 1. 初始停留在 A，旧本地侧栏只有 1 个空闲会话（working=0, total=1）。
    coordinator.setActiveComputer(
      computerKey: macA.computerKey,
      connected: true,
      sidebar: SidebarSnapshot(
        projects: const [MobileProjectSummary(id: 'p-local', name: 'pigcode')],
        threads: const [
          MobileThreadSummary(
            id: 'th-idle',
            projectId: 'p-local',
            title: '本地空闲',
            updatedAt: '2026-11-30T08:00:00Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.completed,
            unread: false,
          ),
        ],
        syncedAt: DateTime.utc(2026, 11, 30, 8, 0),
      ),
    );

    // 2. 切到 B，随后后台探针刷新 A 的多主机摘要。
    coordinator.setActiveComputer(
      computerKey: macB.computerKey,
      connected: true,
    );
    await coordinator.refreshComputer(macA.computerKey, force: true);
    expect(coordinator.entryFor(macA.computerKey)!.summary!.counts.working, 2);

    // 3. 切回 A 并收到与探针一致的新本地侧栏（working=2, total=3）：不得减掉切走前的旧基线 (0, 1) 导致 working=4, total=7。
    coordinator.setActiveComputer(
      computerKey: macA.computerKey,
      connected: true,
      sidebar: SidebarSnapshot(
        projects: const [MobileProjectSummary(id: 'p-local', name: 'pigcode')],
        threads: const [
          MobileThreadSummary(
            id: 'th-run-1',
            projectId: 'p-local',
            title: '本地任务 1',
            updatedAt: '2026-11-30T08:05:10Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.running,
            unread: false,
          ),
          MobileThreadSummary(
            id: 'th-run-2',
            projectId: 'p-local',
            title: '本地任务 2',
            updatedAt: '2026-11-30T08:05:20Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.running,
            unread: false,
          ),
          MobileThreadSummary(
            id: 'th-idle',
            projectId: 'p-local',
            title: '本地空闲',
            updatedAt: '2026-11-30T08:00:00Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.completed,
            unread: false,
          ),
        ],
        syncedAt: DateTime.utc(2026, 11, 30, 8, 6),
      ),
    );

    final afterSwitchBack = coordinator.entryFor(macA.computerKey)!.summary!;
    expect(afterSwitchBack.counts.working, 2);
    expect(afterSwitchBack.counts.total, 5);
    expect(afterSwitchBack.counts.attention, 1);

    // 4. 同样验证显式传入 setActiveComputer(summary: ...) 会清除旧的本地基线。
    coordinator.setActiveComputer(
      computerKey: macA.computerKey,
      connected: true,
      summary: MobileComputerSummary(
        computerId: 'a' * 64,
        computerName: 'Desktop A',
        syncedAt: DateTime.utc(2026, 11, 30, 8, 7),
        counts: const MobileSummaryCounts(
          attention: 1,
          error: 0,
          unread: 0,
          working: 3,
          total: 6,
        ),
        items: afterSwitchBack.items,
        truncated: false,
      ),
    );
    coordinator.setActiveComputer(
      computerKey: macA.computerKey,
      connected: true,
      sidebar: SidebarSnapshot(
        projects: const [MobileProjectSummary(id: 'p-local', name: 'pigcode')],
        threads: const [
          MobileThreadSummary(
            id: 'th-run-1',
            projectId: 'p-local',
            title: '本地任务 1',
            updatedAt: '2026-11-30T08:07:10Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.running,
            unread: false,
          ),
          MobileThreadSummary(
            id: 'th-run-2',
            projectId: 'p-local',
            title: '本地任务 2',
            updatedAt: '2026-11-30T08:07:20Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.running,
            unread: false,
          ),
          MobileThreadSummary(
            id: 'th-run-3',
            projectId: 'p-local',
            title: '本地任务 3',
            updatedAt: '2026-11-30T08:07:30Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.running,
            unread: false,
          ),
          MobileThreadSummary(
            id: 'th-idle',
            projectId: 'p-local',
            title: '本地空闲',
            updatedAt: '2026-11-30T08:00:00Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.completed,
            unread: false,
          ),
        ],
        syncedAt: DateTime.utc(2026, 11, 30, 8, 8),
      ),
    );

    final afterExplicitSummary = coordinator
        .entryFor(macA.computerKey)!
        .summary!;
    expect(afterExplicitSummary.counts.working, 3);
    expect(afterExplicitSummary.counts.total, 6);
  });

  test(
    '相同 SidebarSnapshot 实例去重且旧时间戳侧栏即使在 connected: true 下也不覆盖更新的探针摘要',
    () async {
      final macA = _computer('a', 'Desktop A');
      final macB = _computer('b', 'Desktop B');
      final coordinator = MultiComputerCoordinator(
        cacheStore: cacheStore,
        observeStatus: (_) async =>
            throw const ConnectionFailure('incompatible'),
        fetchSummary: (computer, _) async => MobileComputerSummary(
          computerId: 'a' * 64,
          computerName: 'Desktop A',
          syncedAt: DateTime.utc(2026, 11, 30, 8, 5),
          counts: const MobileSummaryCounts(
            attention: 1,
            error: 0,
            unread: 0,
            working: 2,
            total: 5,
          ),
          items: const [
            MobileSummaryItem(
              threadId: 'th-remote-approve',
              projectId: 'p-remote',
              projectName: 'gpu-worker',
              title: '远端审批会话',
              updatedAt: '2026-11-30T08:04:00Z',
              status: MobileThreadStatus.waitingApproval,
              pendingKind: MobileThreadPendingKind.approval,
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
      addTearDown(coordinator.dispose);

      coordinator.updateComputers([macA, macB], identity: identity);
      final oldSidebar = SidebarSnapshot(
        projects: const [MobileProjectSummary(id: 'p-local', name: 'pigcode')],
        threads: const [
          MobileThreadSummary(
            id: 'th-idle',
            projectId: 'p-local',
            title: '本地空闲',
            updatedAt: '2026-11-30T08:00:00Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.completed,
            unread: false,
          ),
        ],
        syncedAt: DateTime.utc(2026, 11, 30, 8, 0),
      );

      coordinator.setActiveComputer(
        computerKey: macA.computerKey,
        connected: true,
        sidebar: oldSidebar,
      );
      coordinator.setActiveComputer(
        computerKey: macB.computerKey,
        connected: true,
      );
      await coordinator.refreshComputer(macA.computerKey, force: true);

      // 切回 A 时，即使带着旧缓存侧栏且 connected: true（含重新反序列化的同时间戳新对象），
      // 也不得覆盖探针的 08:05 摘要或写入过期基线。
      final staleCopy = SidebarSnapshot(
        projects: oldSidebar.projects,
        threads: oldSidebar.threads,
        syncedAt: oldSidebar.syncedAt,
      );
      coordinator.setActiveComputer(
        computerKey: macA.computerKey,
        connected: true,
        sidebar: staleCopy,
      );
      final afterStale = coordinator.entryFor(macA.computerKey)!.summary!;
      expect(afterStale.syncedAt, DateTime.utc(2026, 11, 30, 8, 5));
      expect(afterStale.counts.working, 2);
      expect(afterStale.counts.total, 5);

      // 随后收到实时侧栏（working=2, total=3）时基线干净，不虚增为 4。
      final liveSidebar = SidebarSnapshot(
        projects: const [MobileProjectSummary(id: 'p-local', name: 'pigcode')],
        threads: const [
          MobileThreadSummary(
            id: 'th-run-1',
            projectId: 'p-local',
            title: '本地任务 1',
            updatedAt: '2026-11-30T08:05:30Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.running,
            unread: false,
          ),
          MobileThreadSummary(
            id: 'th-run-2',
            projectId: 'p-local',
            title: '本地任务 2',
            updatedAt: '2026-11-30T08:05:40Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.running,
            unread: false,
          ),
          MobileThreadSummary(
            id: 'th-idle',
            projectId: 'p-local',
            title: '本地空闲',
            updatedAt: '2026-11-30T08:00:00Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.completed,
            unread: false,
          ),
        ],
        syncedAt: DateTime.utc(2026, 11, 30, 8, 6),
      );
      coordinator.setActiveComputer(
        computerKey: macA.computerKey,
        connected: true,
        sidebar: liveSidebar,
      );
      expect(
        coordinator.entryFor(macA.computerKey)!.summary!.counts.working,
        2,
      );
      expect(coordinator.entryFor(macA.computerKey)!.summary!.counts.total, 5);

      // 重复传入完全相同的 liveSidebar 引用不再触发额外通知与覆盖。
      var notifyCount = 0;
      coordinator.addListener(() => notifyCount++);
      coordinator.setActiveComputer(
        computerKey: macA.computerKey,
        connected: true,
        sidebar: liveSidebar,
      );
      expect(notifyCount, 0);
    },
  );

  test('多主机电脑可操作条目清空后仅剩远端运行中会话时，本地侧栏刷新仍保留远端 working 与 total', () async {
    final macA = _computer('a', 'Desktop A');
    final coordinator = MultiComputerCoordinator(
      cacheStore: cacheStore,
      observeStatus: (_) async => throw const ConnectionFailure('incompatible'),
    );
    addTearDown(coordinator.dispose);

    coordinator.updateComputers([macA], identity: identity);
    coordinator.setActiveComputer(
      computerKey: macA.computerKey,
      connected: true,
      sidebar: SidebarSnapshot(
        projects: const [MobileProjectSummary(id: 'p-local', name: 'pigcode')],
        threads: const [
          MobileThreadSummary(
            id: 'th-local-run',
            projectId: 'p-local',
            title: '本地任务',
            updatedAt: '2026-11-30T08:00:00Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.running,
            unread: false,
          ),
        ],
        syncedAt: DateTime.utc(2026, 11, 30, 8, 0),
      ),
    );
    // 首次拉取到带远端 hostId 的多主机摘要，确认该电脑处于多主机模式。
    coordinator.recordActiveSummary(
      macA.computerKey,
      MobileComputerSummary(
        computerId: 'a' * 64,
        computerName: 'Desktop A',
        syncedAt: DateTime.utc(2026, 11, 30, 8, 1),
        counts: const MobileSummaryCounts(
          attention: 1,
          error: 0,
          unread: 0,
          working: 2,
          total: 4,
        ),
        items: const [
          MobileSummaryItem(
            threadId: 'th-remote-attn',
            projectId: 'p-remote',
            projectName: 'gpu-worker',
            title: '远端审批',
            updatedAt: '2026-11-30T08:01:00Z',
            status: MobileThreadStatus.waitingApproval,
            pendingKind: MobileThreadPendingKind.approval,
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
    // 远端审批处理完毕，此刻 items 为空，但远端仍有 1 个 running 和 3 个总会话。
    coordinator.recordActiveSummary(
      macA.computerKey,
      MobileComputerSummary(
        computerId: 'a' * 64,
        computerName: 'Desktop A',
        syncedAt: DateTime.utc(2026, 11, 30, 8, 2),
        counts: const MobileSummaryCounts(
          attention: 0,
          error: 0,
          unread: 0,
          working: 2,
          total: 4,
        ),
        items: const [],
        truncated: false,
      ),
    );
    // 本地 running 结束后，远端 1 个 running 和 3 个总会话仍被保留。
    coordinator.setActiveComputer(
      computerKey: macA.computerKey,
      connected: true,
      sidebar: SidebarSnapshot(
        projects: const [MobileProjectSummary(id: 'p-local', name: 'pigcode')],
        threads: const [
          MobileThreadSummary(
            id: 'th-local-run',
            projectId: 'p-local',
            title: '本地任务',
            updatedAt: '2026-11-30T08:03:00Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.completed,
            unread: false,
          ),
        ],
        syncedAt: DateTime.utc(2026, 11, 30, 8, 3),
      ),
    );

    final summary = coordinator.entryFor(macA.computerKey)!.summary!;
    expect(summary.counts.working, 1);
    expect(summary.counts.total, 4);
  });
}
