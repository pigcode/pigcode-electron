import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_mobile/host_scoped_id.dart';
import 'package:pigcode_mobile/offline_cache.dart';

SidebarSnapshot sidebar(String title, {List<String> threadIds = const []}) =>
    SidebarSnapshot(
      projects: [MobileProjectSummary(id: 'project', name: title)],
      threads: [
        for (final threadId in threadIds)
          MobileThreadSummary(
            id: threadId,
            projectId: 'project',
            title: '会话 $threadId',
            updatedAt: '2026-11-23T06:00:00.000Z',
            archived: false,
            pinned: false,
            status: MobileThreadStatus.idle,
            unread: false,
          ),
      ],
      syncedAt: DateTime.utc(2026, 11, 23, 6),
    );

MobileHostDescriptor hostDescriptor(
  String id, {
  String name = '主机',
  MobileHostKind? kind,
  MobileHostStatus status = MobileHostStatus.connected,
}) => MobileHostDescriptor(
  id: id,
  name: name,
  kind:
      kind ??
      (id == localHostId ? MobileHostKind.local : MobileHostKind.headless),
  badgeColor: MobileHostBadgeColor.blue,
  status: status,
  proxySupported: true,
  lastConnectedAt: 1732341600000,
);

TimelineSnapshot history(int length, {int chars = 0}) => TimelineSnapshot(
  events: [
    for (var seq = 1; seq <= length; seq++)
      MobileTimelineEvent(
        seq: seq,
        kind: MobileTimelineKind.messageAssistant,
        createdAt: '2026-11-23T00:00:00.000Z',
        text: '第 $seq 条${'字' * chars}',
      ),
  ],
  through: length,
  cursor: length,
  nextBefore: null,
  live: null,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test(
    'cold start reads isolated encrypted summaries and an old writer cannot undo erasure',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'pigcode-offline-test-',
      );
      addTearDown(() => root.delete(recursive: true));
      final store = OfflineCacheStore(directory: () async => root);
      final first = store.open('computer-a');
      await first.saveSidebar(sidebar('仅在甲电脑出现的项目'));
      await store.open('computer-b').saveSidebar(sidebar('仅在乙电脑出现的项目'));

      final restarted = OfflineCacheStore(directory: () async => root);
      final restored = await restarted.open('computer-a').readSidebar();
      expect(restored?.projects.single.name, '仅在甲电脑出现的项目');
      expect(restored?.syncedAt, DateTime.utc(2026, 11, 23, 6));
      expect(
        (await restarted.open('computer-b').readSidebar())
            ?.projects
            .single
            .name,
        '仅在乙电脑出现的项目',
      );
      final files = await root
          .list()
          .where((entry) => entry is File)
          .cast<File>()
          .toList();
      expect(files, hasLength(2));
      for (final file in files) {
        final disk = utf8.decode(
          await file.readAsBytes(),
          allowMalformed: true,
        );
        expect(disk, isNot(contains('仅在')));
      }

      final previous = restarted.open('computer-a');
      final erasing = restarted.clear('computer-a');
      await previous.saveSidebar(sidebar('迟到的响应'));
      await erasing;
      expect(await restarted.open('computer-a').readSidebar(), isNull);
      expect(await restarted.open('computer-b').readSidebar(), isNotNull);
      expect((await const FlutterSecureStorage().readAll()), hasLength(1));
    },
  );

  test(
    'keeps the list and evicts the least recently opened timeline',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'pigcode-cache-recency-',
      );
      addTearDown(() => root.delete(recursive: true));
      final store = OfflineCacheStore(directory: () async => root);
      final cache = store.open('computer');
      final now = DateTime.utc(2026, 11, 23);
      await cache.saveSidebar(sidebar('最近列表'));
      for (var index = 0; index < 31; index++) {
        await cache.saveTimeline('$index', history(1), now);
      }
      await cache.readTimeline('0');
      await cache.saveTimeline('31', history(1), now);
      final restarted = OfflineCacheStore(
        directory: () async => root,
      ).open('computer');
      expect(await restarted.readTimeline('0'), isNotNull);
      expect(await restarted.readTimeline('1'), isNull);
      expect((await restarted.readSidebar())?.projects.single.name, '最近列表');
    },
  );

  test(
    'an unreadable temporary destination does not prevent reading saved history',
    () async {
      final root = await Directory.systemTemp.createTemp('pigcode-cache-read-');
      addTearDown(() => root.delete(recursive: true));
      final cache = OfflineCacheStore(
        directory: () async => root,
      ).open('computer');
      await cache.saveTimeline(
        'thread',
        history(1),
        DateTime.utc(2026, 11, 23),
      );
      final file = (await root.list().toList()).single;
      await Directory('${file.path}.tmp').create();
      expect(
        (await cache.readTimeline('thread'))?.snapshot.events.single.text,
        '第 1 条',
      );
    },
  );

  test(
    'retains a recent event window and stays within the encoded file budget',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'pigcode-cache-budget-',
      );
      addTearDown(() => root.delete(recursive: true));
      final store = OfflineCacheStore(directory: () async => root);
      final cache = store.open('computer');
      final now = DateTime.utc(2026, 11, 23);
      final long = history(36, chars: 3500);
      await cache.saveSidebar(sidebar('需要保留的摘要'));
      for (var index = 0; index < 12; index++) {
        await cache.saveTimeline('$index', long, now);
      }
      final latest = (await cache.readTimeline('11'))!;
      expect(latest.snapshot.events.first.seq, greaterThan(1));
      expect(latest.snapshot.events.last.seq, 36);
      expect(latest.snapshot.nextBefore, latest.snapshot.events.first.seq);
      expect(latest.snapshot.cursor, 36);
      expect(latest.snapshot.live, isNull);
      expect(latest.syncedAt, now);
      expect(await cache.readTimeline('0'), isNull);
      expect(await cache.readSidebar(), isNotNull);
      final file = (await root.list().toList()).single as File;
      expect(await file.length(), lessThanOrEqualTo(offlineMaxBytes));
    },
  );

  test(
    'saves and restores encrypted host catalog and prunes removed remote hosts',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'pigcode-cache-hosts-',
      );
      addTearDown(() => root.delete(recursive: true));
      final store = OfflineCacheStore(directory: () async => root);
      final cache = store.open('computer');
      final now = DateTime.utc(2026, 11, 23, 8);
      final initialCatalog = MobileHostCatalog(
        defaultTargetHostId: localHostId,
        hosts: [
          hostDescriptor(localHostId, name: 'Studio Mac'),
          hostDescriptor('0123456789abcdef', name: 'GPU 集群'),
          hostDescriptor('fedcba9876543210', name: '旧远程机'),
        ],
      );

      await cache.saveHostCatalog(initialCatalog);
      await cache.saveHostSidebar(
        localHostId,
        sidebar('本地项目', threadIds: const ['th-1']),
      );
      await cache.saveHostSidebar(
        '0123456789abcdef',
        sidebar('GPU 项目', threadIds: const ['th-1']),
      );
      await cache.saveHostSidebar(
        'fedcba9876543210',
        sidebar('旧远程项目', threadIds: const ['th-old']),
      );
      await cache.saveScopedTimeline(
        const HostScopedId.local('th-1'),
        history(1),
        now,
      );
      await cache.saveScopedTimeline(
        const HostScopedId('0123456789abcdef', 'th-1'),
        history(2),
        now,
      );
      await cache.saveScopedTimeline(
        const HostScopedId('fedcba9876543210', 'th-old'),
        history(3),
        now,
      );

      final restarted = OfflineCacheStore(
        directory: () async => root,
      ).open('computer');
      expect(await restarted.loadHostCatalog(), initialCatalog);

      // 磁盘上必须保持加密，不能明文出现主机名
      final file = (await root.list().toList()).single as File;
      final disk = utf8.decode(await file.readAsBytes(), allowMalformed: true);
      expect(disk, isNot(contains('GPU 集群')));

      // 移除旧远程机后，其 sidebar 和 timeline 会被同步清理，保留其他主机数据
      final updatedCatalog = MobileHostCatalog(
        defaultTargetHostId: localHostId,
        hosts: [
          hostDescriptor(localHostId, name: 'Studio Mac'),
          hostDescriptor('0123456789abcdef', name: 'GPU 集群'),
        ],
      );
      await restarted.saveHostCatalog(updatedCatalog);
      expect(await restarted.loadHostCatalog(), updatedCatalog);
      expect(await restarted.loadHostSidebar('fedcba9876543210'), isNull);
      expect(
        await restarted.loadScopedTimeline(
          const HostScopedId('fedcba9876543210', 'th-old'),
        ),
        isNull,
      );
      expect(
        (await restarted.loadHostSidebar(localHostId))?.projects.single.name,
        '本地项目',
      );
      expect(
        (await restarted.loadHostSidebar(
          '0123456789abcdef',
        ))?.projects.single.name,
        'GPU 项目',
      );
      expect(
        await restarted.loadScopedTimeline(const HostScopedId.local('th-1')),
        isNotNull,
      );
      expect(
        await restarted.loadScopedTimeline(
          const HostScopedId('0123456789abcdef', 'th-1'),
        ),
        isNotNull,
      );

      // removeHostSidebar 可显式移除指定远程主机缓存
      await restarted.removeHostSidebar('0123456789abcdef');
      expect(await restarted.loadHostSidebar('0123456789abcdef'), isNull);
      expect(
        await restarted.loadScopedTimeline(
          const HostScopedId('0123456789abcdef', 'th-1'),
        ),
        isNull,
      );
      expect(await restarted.readSidebar(), isNotNull);
    },
  );

  test(
    'isolates local and remote host sidebars and protects them from timeline LRU eviction',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'pigcode-cache-multi-sidebar-',
      );
      addTearDown(() => root.delete(recursive: true));
      final store = OfflineCacheStore(directory: () async => root);
      final cache = store.open('computer');
      final now = DateTime.utc(2026, 11, 23, 9);
      final catalog = MobileHostCatalog(
        defaultTargetHostId: localHostId,
        hosts: [
          hostDescriptor(localHostId, name: 'Local'),
          hostDescriptor('remote-a', name: 'Remote A'),
          hostDescriptor('remote-b', name: 'Remote B'),
        ],
      );
      await cache.saveHostCatalog(catalog);
      await cache.saveHostSidebar(localHostId, sidebar('本地侧栏'));
      await cache.saveHostSidebar('remote-a', sidebar('远程甲侧栏'));
      await cache.saveHostSidebar('remote-b', sidebar('远程乙侧栏'));

      // readSidebar 与 loadHostSidebar(localHostId) 完全兼容
      expect((await cache.readSidebar())?.projects.single.name, '本地侧栏');
      expect(
        (await cache.loadHostSidebar(localHostId))?.projects.single.name,
        '本地侧栏',
      );
      expect(
        (await cache.loadHostSidebar('remote-a'))?.projects.single.name,
        '远程甲侧栏',
      );
      expect(
        (await cache.loadHostSidebar('remote-b'))?.projects.single.name,
        '远程乙侧栏',
      );

      // 连续写入超过 offlineMaxEntries 条时间线，保留槽位不会被 LRU 淘汰
      for (var index = 0; index < offlineMaxEntries + 4; index++) {
        await cache.saveScopedTimeline(
          HostScopedId('remote-a', 'th-$index'),
          history(1),
          now,
        );
      }

      final restarted = OfflineCacheStore(
        directory: () async => root,
      ).open('computer');
      expect(await restarted.loadHostCatalog(), catalog);
      expect((await restarted.readSidebar())?.projects.single.name, '本地侧栏');
      expect(
        (await restarted.loadHostSidebar('remote-a'))?.projects.single.name,
        '远程甲侧栏',
      );
      expect(
        (await restarted.loadHostSidebar('remote-b'))?.projects.single.name,
        '远程乙侧栏',
      );
      // 最早写入的 timeline 已被淘汰，最新的仍保留
      expect(
        await restarted.loadScopedTimeline(
          const HostScopedId('remote-a', 'th-0'),
        ),
        isNull,
      );
      expect(
        await restarted.loadScopedTimeline(
          HostScopedId('remote-a', 'th-${offlineMaxEntries + 3}'),
        ),
        isNotNull,
      );
    },
  );

  test(
    'isolates scoped timelines with identical threadId and prunes per host without cross-host clobbering',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'pigcode-cache-scoped-timeline-',
      );
      addTearDown(() => root.delete(recursive: true));
      final store = OfflineCacheStore(directory: () async => root);
      final cache = store.open('computer');
      final localTime = DateTime.utc(2026, 11, 23, 10);
      final remoteTime = DateTime.utc(2026, 11, 23, 11);

      const localRef = HostScopedId.local('th-1');
      const remoteRef = HostScopedId('0123456789abcdef', 'th-1');
      const remoteOtherRef = HostScopedId('0123456789abcdef', 'th-stale');

      await cache.saveScopedTimeline(localRef, history(1), localTime);
      await cache.saveScopedTimeline(remoteRef, history(3), remoteTime);
      await cache.saveScopedTimeline(remoteOtherRef, history(2), remoteTime);

      // 本地 HostScopedId.local 与旧 readTimeline('th-1') 共享槽位
      expect((await cache.readTimeline('th-1'))?.snapshot.events, hasLength(1));
      expect(
        (await cache.loadScopedTimeline(localRef))?.snapshot.events,
        hasLength(1),
      );
      expect(
        (await cache.loadScopedTimeline(remoteRef))?.snapshot.events,
        hasLength(3),
      );

      // 更新本地 sidebar 只裁剪本地已删会话，不误删远程会话
      await cache.saveHostSidebar(
        localHostId,
        sidebar('本地项目', threadIds: const ['th-1']),
      );
      expect(
        (await cache.loadScopedTimeline(remoteRef))?.snapshot.events,
        hasLength(3),
      );
      expect(
        (await cache.loadScopedTimeline(remoteOtherRef))?.snapshot.events,
        hasLength(2),
      );

      // 更新远程 sidebar 只裁剪该远程主机已删会话，不影响本地
      await cache.saveHostSidebar(
        '0123456789abcdef',
        sidebar('远程项目', threadIds: const ['th-1']),
      );
      expect(await cache.loadScopedTimeline(remoteOtherRef), isNull);
      expect(
        (await cache.loadScopedTimeline(remoteRef))?.snapshot.events,
        hasLength(3),
      );
      expect(
        (await cache.loadScopedTimeline(localRef))?.snapshot.events,
        hasLength(1),
      );
    },
  );

  test(
    'clear(computerKey) wipes local and all remote host slots for that computer only',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'pigcode-cache-clear-multi-',
      );
      addTearDown(() => root.delete(recursive: true));
      final store = OfflineCacheStore(directory: () async => root);
      final now = DateTime.utc(2026, 11, 23, 12);

      for (final key in ['computer-a', 'computer-b']) {
        final cache = store.open(key);
        await cache.saveHostCatalog(
          MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: [
              hostDescriptor(localHostId, name: '$key local'),
              hostDescriptor('remote-1', name: '$key remote'),
            ],
          ),
        );
        await cache.saveHostSidebar(
          localHostId,
          sidebar('$key 本地', threadIds: const ['th-1']),
        );
        await cache.saveHostSidebar(
          'remote-1',
          sidebar('$key 远程', threadIds: const ['th-1']),
        );
        await cache.saveScopedTimeline(
          const HostScopedId.local('th-1'),
          history(1),
          now,
        );
        await cache.saveScopedTimeline(
          const HostScopedId('remote-1', 'th-1'),
          history(2),
          now,
        );
      }

      await store.clear('computer-a');

      final cleared = store.open('computer-a');
      expect(await cleared.loadHostCatalog(), isNull);
      expect(await cleared.readSidebar(), isNull);
      expect(await cleared.loadHostSidebar('remote-1'), isNull);
      expect(
        await cleared.loadScopedTimeline(const HostScopedId.local('th-1')),
        isNull,
      );
      expect(
        await cleared.loadScopedTimeline(
          const HostScopedId('remote-1', 'th-1'),
        ),
        isNull,
      );

      final kept = store.open('computer-b');
      expect(await kept.loadHostCatalog(), isNotNull);
      expect(await kept.readSidebar(), isNotNull);
      expect(await kept.loadHostSidebar('remote-1'), isNotNull);
      expect(
        await kept.loadScopedTimeline(const HostScopedId.local('th-1')),
        isNotNull,
      );
      expect(
        await kept.loadScopedTimeline(const HostScopedId('remote-1', 'th-1')),
        isNotNull,
      );
    },
  );

  test(
    'keeps encrypted file within offlineMaxBytes when many large remote sidebars are cached',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'pigcode-cache-remote-budget-',
      );
      addTearDown(() => root.delete(recursive: true));
      final store = OfflineCacheStore(directory: () async => root);
      final cache = store.open('computer');
      final syncedAt = DateTime.utc(2026, 11, 23, 13);

      SidebarSnapshot largeSidebar(String label) => SidebarSnapshot(
        projects: [
          for (var i = 0; i < 200; i++)
            MobileProjectSummary(id: 'p-$i', name: '$label-$i-${'甲' * 400}'),
        ],
        threads: const [],
        syncedAt: syncedAt,
      );

      final catalog = MobileHostCatalog(
        defaultTargetHostId: localHostId,
        hosts: [
          hostDescriptor(localHostId, name: 'Local'),
          for (var i = 0; i < 10; i++)
            hostDescriptor('remote-$i', name: 'Remote $i'),
        ],
      );
      await cache.saveHostCatalog(catalog);
      await cache.saveHostSidebar(localHostId, sidebar('本地侧栏'));
      for (var i = 0; i < 10; i++) {
        await cache.saveHostSidebar('remote-$i', largeSidebar('远程$i'));
      }

      final file = (await root.list().toList()).single as File;
      expect(await file.length(), lessThanOrEqualTo(offlineMaxBytes));

      final restarted = OfflineCacheStore(
        directory: () async => root,
      ).open('computer');
      expect(await restarted.loadHostCatalog(), catalog);
      expect((await restarted.readSidebar())?.projects.single.name, '本地侧栏');
      expect(await restarted.loadHostSidebar('remote-0'), isNull);
      expect(await restarted.loadHostSidebar('remote-9'), isNotNull);
    },
  );

  test(
    'newly saved local and remote timelines evict oldest remote sidebars instead of self-evicting near offlineMaxBytes',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'pigcode-cache-timeline-vs-sidebar-',
      );
      addTearDown(() => root.delete(recursive: true));
      final store = OfflineCacheStore(directory: () async => root);
      final cache = store.open('computer');
      final syncedAt = DateTime.utc(2026, 11, 23, 14);

      SidebarSnapshot largeSidebar(String label) => SidebarSnapshot(
        projects: [
          for (var i = 0; i < 200; i++)
            MobileProjectSummary(id: 'p-$i', name: '$label-$i-${'甲' * 400}'),
        ],
        threads: const [],
        syncedAt: syncedAt,
      );

      final catalog = MobileHostCatalog(
        defaultTargetHostId: localHostId,
        hosts: [
          hostDescriptor(localHostId, name: 'Local'),
          for (var i = 0; i < 9; i++)
            hostDescriptor('remote-$i', name: 'Remote $i'),
        ],
      );
      await cache.saveHostCatalog(catalog);
      await cache.saveHostSidebar(localHostId, sidebar('本地侧栏'));
      for (var i = 0; i < 8; i++) {
        await cache.saveHostSidebar('remote-$i', largeSidebar('远程$i'));
      }

      final largeTimeline = history(36, chars: 3500);
      const localTimelineRef = HostScopedId.local('th-local');
      const remoteTimelineRef = HostScopedId('remote-8', 'th-remote');

      // 写入本地大时间线超出预算时，淘汰最旧的远程侧栏而非自我淘汰
      await cache.saveScopedTimeline(localTimelineRef, largeTimeline, syncedAt);
      final afterLocal = OfflineCacheStore(
        directory: () async => root,
      ).open('computer');
      expect(await afterLocal.loadScopedTimeline(localTimelineRef), isNotNull);
      expect(await afterLocal.loadHostSidebar('remote-0'), isNull);
      final file = (await root.list().toList()).single as File;
      expect(await file.length(), lessThanOrEqualTo(offlineMaxBytes));

      // 再补满远程侧栏后写入远程大时间线，同样先清旧时间线再淘汰最旧远程侧栏，保留新时间线
      await cache.saveHostSidebar('remote-8', largeSidebar('远程8'));
      await cache.saveScopedTimeline(
        remoteTimelineRef,
        largeTimeline,
        syncedAt,
      );
      expect(await file.length(), lessThanOrEqualTo(offlineMaxBytes));

      final restarted = OfflineCacheStore(
        directory: () async => root,
      ).open('computer');
      expect(await restarted.loadHostCatalog(), catalog);
      expect((await restarted.readSidebar())?.projects.single.name, '本地侧栏');
      expect(await restarted.loadScopedTimeline(remoteTimelineRef), isNotNull);
      expect(await restarted.loadHostSidebar('remote-1'), isNull);
      expect(await restarted.loadHostSidebar('remote-8'), isNotNull);
    },
  );
}
