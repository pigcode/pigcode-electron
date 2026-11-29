import 'dart:async';
import 'dart:convert';

import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_transport/pigcode_transport.dart';
import 'package:test/test.dart';

class _RecordedCall {
  const _RecordedCall(this.method, this.params);
  final String method;
  final Map<String, Object?> params;
}

class _FakeRootRpc implements HostRequests {
  final _notifications = StreamController<Map<String, dynamic>>.broadcast();
  final List<_RecordedCall> calls = [];
  FutureOr<Object?> Function(String method, Map<String, Object?> params)?
  onCall;

  @override
  Stream<Map<String, dynamic>> get notifications => _notifications.stream;

  void emitNotification(Map<String, dynamic> event) {
    _notifications.add(event);
  }

  Future<void> close() => _notifications.close();

  @override
  Future<Object?> call(String method, Map<String, Object?> params) async {
    final copied = Map<String, Object?>.from(params);
    calls.add(_RecordedCall(method, copied));
    final handler = onCall;
    if (handler == null) return const <String, Object?>{};
    return await handler(method, copied);
  }
}

class _FakeSecureLink implements SecureLink {
  final _closedCompleter = Completer<void>();
  int closeCount = 0;

  @override
  bool get isDirect => true;

  @override
  Future<void> get done => _closedCompleter.future;

  @override
  Future<void> send(Map<String, Object?> message) async {
    if (_closedCompleter.isCompleted) {
      throw const ConnectionFailure('closed');
    }
  }

  @override
  Future<Map<String, dynamic>> receive({
    Duration? timeout = const Duration(seconds: 8),
  }) async {
    await _closedCompleter.future;
    throw const ConnectionFailure('closed');
  }

  @override
  Future<void> close() async {
    closeCount++;
    if (!_closedCompleter.isCompleted) {
      _closedCompleter.complete();
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ComputerProfile _sampleProfile() => ComputerProfile(
  address: 'wss://relay.example.com/ws/v1/connect',
  token: 'tok-1',
  computerKey: base64Url.encode(List<int>.filled(32, 7)).replaceAll('=', ''),
  name: 'Mac Studio',
);

Map<String, Object?> _sampleCatalogJson(String remoteStatus) => {
  'defaultTargetHostId': 'local',
  'hosts': [
    {
      'id': 'local',
      'name': 'MacBook Pro',
      'kind': 'local',
      'badgeColor': 'blue',
      'status': 'connected',
      'proxySupported': true,
      'lastConnectedAt': 1700000000000,
    },
    {
      'id': 'host-b',
      'name': 'Linux Box',
      'kind': 'headless',
      'badgeColor': 'violet',
      'status': remoteStatus,
      'proxySupported': true,
      'lastConnectedAt': 1700000001000,
    },
  ],
};

void main() {
  test('mobileClientFeatures advertises hosts.proxy within 32 budget', () {
    expect(mobileClientFeatures, contains('hosts.proxy'));
    expect(mobileClientFeatures.length, lessThanOrEqualTo(32));
    expect(localHostId, 'local');
    expect(MobileHostsMethods.list, 'hosts.list');
    expect(MobileHostsMethods.subscribe, 'hosts.subscribe');
    expect(MobileHostsMethods.changed, 'hosts.changed');
    expect(MobileHostsMethods.snapshot, 'hosts.snapshot');
    expect(MobileHostsMethods.rpc, 'host.rpc');
    expect(MobileHostsMethods.event, 'host.event');
  });

  group('ScopedHostRequests', () {
    test(
      'local scope calls directly and filters out host.event and hosts.changed',
      () async {
        final root = _FakeRootRpc()
          ..onCall = (method, params) => {'ok': method, 'count': params['n']};
        addTearDown(root.close);

        final local = ScopedHostRequests(root, localHostId);
        expect(local.isLocal, isTrue);
        expect(local.hostId, 'local');

        final result = await local.call('project.list', {'n': 1});
        expect(result, {'ok': 'project.list', 'count': 1});
        expect(root.calls, hasLength(1));
        expect(root.calls.single.method, 'project.list');
        expect(root.calls.single.params, {'n': 1});

        final seenA = <Map<String, dynamic>>[];
        final seenB = <Map<String, dynamic>>[];
        final subA = local.notifications.listen(seenA.add);
        final subB = local.notifications.listen(seenB.add);
        addTearDown(() async {
          await subA.cancel();
          await subB.cancel();
        });

        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'sidebar.changed',
          'params': <String, dynamic>{},
        });
        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'host.event',
          'params': <String, dynamic>{
            'hostId': 'host-b',
            'method': 'sidebar.changed',
            'params': <String, dynamic>{},
          },
        });
        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'hosts.changed',
          'params': <String, dynamic>{
            'defaultTargetHostId': 'local',
            'hosts': <Object?>[],
          },
        });
        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'timeline.event',
          'params': <String, dynamic>{'threadId': 'th_local'},
        });
        await Future<void>.delayed(Duration.zero);

        expect(seenA.map((e) => e['method']).toList(), [
          'sidebar.changed',
          'timeline.event',
        ]);
        expect(seenB.map((e) => e['method']).toList(), [
          'sidebar.changed',
          'timeline.event',
        ]);
      },
    );

    test(
      'remote scope wraps calls in host.rpc and unwraps only matching host.event',
      () async {
        final root = _FakeRootRpc()
          ..onCall = (method, params) {
            expect(method, 'host.rpc');
            return {'routedTo': params['hostId'], 'inner': params['method']};
          };
        addTearDown(root.close);

        final remote = ScopedHostRequests(root, 'host-b');
        expect(remote.isLocal, isFalse);
        expect(remote.hostId, 'host-b');

        final result = await remote.call('thread.setPinned', {
          'threadId': 'th_1',
          'pinned': true,
        });
        expect(result, {'routedTo': 'host-b', 'inner': 'thread.setPinned'});
        expect(root.calls, hasLength(1));
        expect(root.calls.single.method, 'host.rpc');
        expect(root.calls.single.params, {
          'hostId': 'host-b',
          'method': 'thread.setPinned',
          'params': {'threadId': 'th_1', 'pinned': true},
        });

        final seenA = <Map<String, dynamic>>[];
        final seenB = <Map<String, dynamic>>[];
        final subA = remote.notifications.listen(seenA.add);
        final subB = remote.notifications.listen(seenB.add);
        addTearDown(() async {
          await subA.cancel();
          await subB.cancel();
        });

        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'sidebar.changed',
          'params': <String, dynamic>{},
        });
        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'hosts.changed',
          'params': <String, dynamic>{},
        });
        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'host.event',
          'params': <String, dynamic>{
            'hostId': 'host-c',
            'method': 'sidebar.changed',
            'params': <String, dynamic>{},
          },
        });
        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'host.event',
          'params': 'invalid',
        });
        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'host.event',
          'params': <String, dynamic>{
            'hostId': 'host-b',
            'method': 123,
            'params': <String, dynamic>{},
          },
        });
        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'host.event',
          'params': <String, dynamic>{
            'hostId': 'host-b',
            'method': '',
            'params': <String, dynamic>{},
          },
        });
        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'host.event',
          'params': <String, dynamic>{
            'hostId': 'host-b',
            'method': 'sidebar.changed',
            'params': 'not-a-map',
          },
        });
        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'host.event',
          'params': <String, dynamic>{
            'hostId': 'host-b',
            'method': 'timeline.event',
            'params': <String, dynamic>{'threadId': 'th_b1', 'seq': 7},
          },
        });
        await Future<void>.delayed(Duration.zero);

        expect(seenA, [
          {
            'jsonrpc': '2.0',
            'method': 'timeline.event',
            'params': {'threadId': 'th_b1', 'seq': 7},
          },
        ]);
        expect(seenB, seenA);
      },
    );

    test('rejects empty hostId', () {
      final root = _FakeRootRpc();
      addTearDown(root.close);
      expect(() => ScopedHostRequests(root, ''), throwsArgumentError);
    });
  });

  group('Host models and MobileHostsClient', () {
    test('enums map all wire values accurately and reject unknown values', () {
      for (final kind in MobileHostKind.values) {
        expect(MobileHostKind.fromWire(kind.wire), kind);
      }
      expect(MobileHostKind.values.map((v) => v.wire), [
        'local',
        'desktop',
        'headless',
      ]);
      expect(() => MobileHostKind.fromWire('mobile'), throwsFormatException);

      for (final color in MobileHostBadgeColor.values) {
        expect(MobileHostBadgeColor.fromWire(color.wire), color);
      }
      expect(MobileHostBadgeColor.values.map((v) => v.wire), [
        'blue',
        'green',
        'amber',
        'violet',
        'rose',
        'slate',
      ]);
      expect(
        () => MobileHostBadgeColor.fromWire('purple'),
        throwsFormatException,
      );

      for (final status in MobileHostStatus.values) {
        expect(MobileHostStatus.fromWire(status.wire), status);
        expect(status.isOnline, status == MobileHostStatus.connected);
      }
      expect(MobileHostStatus.values.map((v) => v.wire), [
        'connected',
        'connecting',
        'offline',
        'auth-failed',
        'revoked',
        'incompatible',
      ]);
      expect(
        () => MobileHostStatus.fromWire('disconnected'),
        throwsFormatException,
      );
    });

    test(
      'MobileHostDescriptor, MobileHostCatalog and MobileHostSnapshot round-trip JSON and enforce strict fields',
      () {
        const localHost = MobileHostDescriptor(
          id: 'local',
          name: 'MacBook Pro',
          kind: MobileHostKind.local,
          badgeColor: MobileHostBadgeColor.blue,
          status: MobileHostStatus.connected,
          proxySupported: true,
          lastConnectedAt: 1700000000000,
        );
        const remoteInteractive = MobileHostDescriptor(
          id: 'host-b',
          name: 'GPU Server',
          kind: MobileHostKind.headless,
          badgeColor: MobileHostBadgeColor.green,
          status: MobileHostStatus.connected,
          proxySupported: true,
          lastConnectedAt: 1700000001234,
        );
        const remoteNeedsUpdate = MobileHostDescriptor(
          id: 'host-c',
          name: 'Old Mac',
          kind: MobileHostKind.desktop,
          badgeColor: MobileHostBadgeColor.amber,
          status: MobileHostStatus.connected,
          proxySupported: false,
          lastConnectedAt: null,
        );
        const remoteOffline = MobileHostDescriptor(
          id: 'host-d',
          name: 'Office Box',
          kind: MobileHostKind.desktop,
          badgeColor: MobileHostBadgeColor.rose,
          status: MobileHostStatus.authFailed,
          proxySupported: true,
          lastConnectedAt: null,
        );

        expect(localHost.isInteractive, isTrue);
        expect(remoteInteractive.isInteractive, isTrue);
        expect(remoteNeedsUpdate.isInteractive, isFalse);
        expect(remoteOffline.isInteractive, isFalse);

        for (final host in [
          localHost,
          remoteInteractive,
          remoteNeedsUpdate,
          remoteOffline,
        ]) {
          final decoded = MobileHostDescriptor.fromJson(
            Map<String, dynamic>.from(host.toJson()),
          );
          expect(decoded, host);
          expect(decoded.hashCode, host.hashCode);
        }

        final singleCatalog = MobileHostCatalog(
          defaultTargetHostId: 'local',
          hosts: const [localHost],
        );
        expect(singleCatalog.isMultiHost, isFalse);
        expect(singleCatalog.hostById('local'), localHost);
        expect(singleCatalog.hostById('missing'), isNull);

        final multiCatalog = MobileHostCatalog(
          defaultTargetHostId: 'host-b',
          hosts: const [
            localHost,
            remoteInteractive,
            remoteNeedsUpdate,
            remoteOffline,
          ],
        );
        expect(multiCatalog.isMultiHost, isTrue);
        expect(multiCatalog.hostById('host-b'), remoteInteractive);
        final decodedCatalog = MobileHostCatalog.fromJson(
          Map<String, dynamic>.from(multiCatalog.toJson()),
        );
        expect(decodedCatalog, multiCatalog);
        expect(decodedCatalog.hashCode, multiCatalog.hashCode);

        final snapshot = MobileHostSnapshot(
          hostId: 'host-b',
          projects: const [MobileProjectSummary(id: 'pr_1', name: 'Pigcode')],
          threads: const [
            MobileThreadSummary(
              id: 'th_1',
              projectId: 'pr_1',
              title: '远端训练任务',
              updatedAt: '2026-11-29T10:00:00.000Z',
              archived: false,
              pinned: true,
              status: MobileThreadStatus.running,
              unread: false,
              agentName: 'Claude',
            ),
          ],
          syncedAt: 1732874400000,
        );
        final decodedSnapshot = MobileHostSnapshot.fromJson(
          Map<String, dynamic>.from(snapshot.toJson()),
        );
        expect(decodedSnapshot, snapshot);
        expect(decodedSnapshot.hashCode, snapshot.hashCode);

        final sidebarSnap = snapshot.toSidebarSnapshot();
        expect(sidebarSnap.projects.single.id, 'pr_1');
        expect(sidebarSnap.threads.single.id, 'th_1');
        expect(
          sidebarSnap.syncedAt,
          DateTime.fromMillisecondsSinceEpoch(1732874400000, isUtc: true),
        );

        final emptySnapshot = MobileHostSnapshot(
          hostId: 'host-d',
          projects: const [],
          threads: const [],
          syncedAt: null,
        );
        expect(
          emptySnapshot.toSidebarSnapshot().syncedAt,
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        );

        expect(
          () => MobileHostDescriptor.fromJson({
            ...localHost.toJson(),
            'extra': 1,
          }),
          throwsFormatException,
        );
        expect(
          () => MobileHostCatalog.fromJson({
            ...singleCatalog.toJson(),
            'extra': true,
          }),
          throwsFormatException,
        );
        expect(
          () => MobileHostSnapshot.fromJson({
            ...emptySnapshot.toJson(),
            'extra': 1,
          }),
          throwsFormatException,
        );
      },
    );

    test(
      'MobileHostsClient supports list, subscribe/updates, snapshot and dispose',
      () async {
        final root = _FakeRootRpc();
        addTearDown(root.close);

        root.onCall = (method, params) {
          switch (method) {
            case 'hosts.list':
              return _sampleCatalogJson('offline');
            case 'hosts.subscribe':
              return const <String, Object?>{};
            case 'hosts.snapshot':
              expect(params, {'hostId': 'host-b'});
              return {
                'hostId': 'host-b',
                'projects': [
                  {'id': 'pr_b', 'name': 'Backend'},
                ],
                'threads': [
                  {
                    'id': 'th_b',
                    'projectId': 'pr_b',
                    'title': '离线快照会话',
                    'updatedAt': '2026-11-29T12:00:00.000Z',
                    'archived': false,
                    'pinned': false,
                    'status': 'idle',
                    'unread': true,
                  },
                ],
                'syncedAt': 1732881600000,
              };
            default:
              throw StateError('Unexpected method: $method');
          }
        };

        final client = MobileHostsClient(root, supported: true);
        expect(client.latest, isNull);

        final initial = await client.list();
        expect(initial.isMultiHost, isTrue);
        expect(initial.hostById('host-b')?.status, MobileHostStatus.offline);
        expect(client.latest, initial);

        final received = <MobileHostCatalog>[];
        final sub = client.updates.listen(received.add);
        addTearDown(sub.cancel);

        await client.subscribe();
        // 已订阅时再次调用应直接复用，不重复发 RPC 或重复监听
        await client.subscribe();
        expect(
          root.calls.where((c) => c.method == 'hosts.subscribe'),
          hasLength(1),
        );

        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'sidebar.changed',
          'params': <String, dynamic>{},
        });
        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'hosts.changed',
          'params': <String, dynamic>{'bad': true},
        });
        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'hosts.changed',
          'params': Map<String, dynamic>.from(_sampleCatalogJson('connected')),
        });
        await Future<void>.delayed(Duration.zero);

        expect(received, hasLength(1));
        expect(
          received.single.hostById('host-b')?.status,
          MobileHostStatus.connected,
        );
        expect(client.latest, received.single);

        final snap = await client.snapshot('host-b');
        expect(snap.hostId, 'host-b');
        expect(snap.projects.single.name, 'Backend');
        expect(snap.threads.single.title, '离线快照会话');
        await expectLater(client.snapshot(''), throwsArgumentError);

        await client.dispose();
        await client.dispose();

        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'hosts.changed',
          'params': Map<String, dynamic>.from(_sampleCatalogJson('revoked')),
        });
        await Future<void>.delayed(Duration.zero);
        expect(received, hasLength(1));
      },
    );

    test(
      'MobileHostsClient coalesces concurrent subscribe calls on failure and success',
      () async {
        final root = _FakeRootRpc();
        addTearDown(root.close);

        final firstAttempt = Completer<Object?>();
        final secondAttempt = Completer<Object?>();
        var subscribeCalls = 0;

        root.onCall = (method, params) {
          expect(method, 'hosts.subscribe');
          subscribeCalls++;
          return subscribeCalls == 1
              ? firstAttempt.future
              : secondAttempt.future;
        };

        final client = MobileHostsClient(root, supported: true);
        addTearDown(client.dispose);

        final f1 = client.subscribe();
        final f2 = client.subscribe();
        expect(subscribeCalls, 1);

        firstAttempt.completeError(const ConnectionFailure('timeout'));
        await expectLater(f1, throwsA(isA<ConnectionFailure>()));
        await expectLater(f2, throwsA(isA<ConnectionFailure>()));

        final received = <MobileHostCatalog>[];
        final sub = client.updates.listen(received.add);
        addTearDown(sub.cancel);

        // 失败回滚后，并发重试合并为一次 RPC 并在成功后正常接收推送
        final f3 = client.subscribe();
        final f4 = client.subscribe();
        expect(subscribeCalls, 2);
        secondAttempt.complete(const <String, Object?>{});
        await Future.wait([f3, f4]);

        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'hosts.changed',
          'params': Map<String, dynamic>.from(_sampleCatalogJson('connected')),
        });
        await Future<void>.delayed(Duration.zero);
        expect(received, hasLength(1));
      },
    );

    test(
      'MobileHostsClient guards subscribe, list and snapshot against mid-flight and post-dispose calls',
      () async {
        final root = _FakeRootRpc();
        addTearDown(root.close);

        final subCompleter = Completer<Object?>();
        final listCompleter = Completer<Object?>();
        root.onCall = (method, params) {
          if (method == 'hosts.subscribe') return subCompleter.future;
          if (method == 'hosts.list') return listCompleter.future;
          return const <String, Object?>{};
        };

        final client = MobileHostsClient(root, supported: true);
        final subFuture = client.subscribe();
        final listFuture = client.list();
        final expectSub = expectLater(
          subFuture,
          throwsA(
            isA<ConnectionFailure>().having((e) => e.code, 'code', 'closed'),
          ),
        );
        final expectList = expectLater(
          listFuture,
          throwsA(
            isA<ConnectionFailure>().having((e) => e.code, 'code', 'closed'),
          ),
        );

        await client.dispose();
        subCompleter.complete(const <String, Object?>{});
        listCompleter.complete(_sampleCatalogJson('connected'));

        await Future.wait([expectSub, expectList]);
        expect(client.latest, isNull);

        for (final future in [
          client.list(),
          client.subscribe(),
          client.snapshot('host-b'),
        ]) {
          await expectLater(
            future,
            throwsA(
              isA<ConnectionFailure>().having((e) => e.code, 'code', 'closed'),
            ),
          );
        }
      },
    );

    test(
      'MobileHostsClient throws MobileRpcFailure METHOD_NOT_AVAILABLE when unsupported',
      () async {
        final root = _FakeRootRpc();
        addTearDown(root.close);

        final client = MobileHostsClient(root, supported: false);
        for (final future in [
          client.list(),
          client.subscribe(),
          client.snapshot('host-b'),
        ]) {
          await expectLater(
            future,
            throwsA(
              isA<MobileRpcFailure>().having(
                (e) => e.problem.code,
                'code',
                'METHOD_NOT_AVAILABLE',
              ),
            ),
          );
        }
        expect(root.calls, isEmpty);
        await client.dispose();
      },
    );
  });

  group('MobileSummaryItem multi-host fields', () {
    const baseTime = '2026-11-29T12:00:00.000Z';

    test(
      'round-trips optional hostId, hostName and badgeColor and omits them when absent',
      () {
        const legacyItem = MobileSummaryItem(
          threadId: 'th_1',
          projectId: 'pr_1',
          projectName: 'Pigcode',
          title: '本地任务',
          updatedAt: baseTime,
          status: MobileThreadStatus.completed,
          unread: true,
          pinned: false,
        );
        final legacyJson = legacyItem.toJson();
        expect(legacyJson.containsKey('hostId'), isFalse);
        expect(legacyJson.containsKey('hostName'), isFalse);
        expect(legacyJson.containsKey('badgeColor'), isFalse);
        expect(
          MobileSummaryItem.fromJson(Map<String, dynamic>.from(legacyJson)),
          legacyItem,
        );

        const hostedItem = MobileSummaryItem(
          threadId: 'th_2',
          projectId: 'pr_2',
          projectName: 'Cluster',
          title: '远端审批',
          updatedAt: baseTime,
          status: MobileThreadStatus.waitingApproval,
          pendingKind: MobileThreadPendingKind.approval,
          pendingPreview: '执行部署脚本',
          unread: true,
          pinned: true,
          agentName: 'Codex',
          hostId: 'host-b',
          hostName: 'GPU Server',
          badgeColor: MobileHostBadgeColor.slate,
        );
        final hostedJson = hostedItem.toJson();
        expect(hostedJson['hostId'], 'host-b');
        expect(hostedJson['hostName'], 'GPU Server');
        expect(hostedJson['badgeColor'], 'slate');
        final decoded = MobileSummaryItem.fromJson(
          Map<String, dynamic>.from(hostedJson),
        );
        expect(decoded, hostedItem);
        expect(decoded.hashCode, hostedItem.hashCode);
        expect(decoded, isNot(legacyItem));

        expect(
          () =>
              MobileSummaryItem.fromJson({...legacyJson, 'badgeColor': 'neon'}),
          throwsFormatException,
        );
        expect(
          () => MobileSummaryItem.fromJson({...legacyJson, 'hostId': ''}),
          throwsFormatException,
        );
      },
    );
  });

  group('MobileHostScope routing and isolation', () {
    test(
      'routes all domain clients through host.rpc for remote host',
      () async {
        final root = _FakeRootRpc();
        addTearDown(root.close);

        final routed = <({String hostId, String method})>[];
        root.onCall = (method, params) {
          expect(method, 'host.rpc');
          final hostId = params['hostId'] as String;
          final innerMethod = params['method'] as String;
          final innerParams = Map<String, Object?>.from(
            params['params'] as Map<dynamic, dynamic>,
          );
          routed.add((hostId: hostId, method: innerMethod));
          switch (innerMethod) {
            case 'thread.setPinned':
              return const <String, Object?>{};
            case 'run.interrupt':
              return {
                'commandId': innerParams['commandId'],
                'method': 'run.interrupt',
                'threadId': innerParams['threadId'],
                'runId': innerParams['runId'],
              };
            case 'mobile.project.list':
              return {'projects': const <Object?>[]};
            case 'mobile.project.worktree.options':
              return {
                'displayPath': '/srv/repo',
                'isGitRepo': true,
                'currentBranch': 'main',
                'defaultBaseRef': 'main',
                'baseRefs': ['main'],
                'worktrees': const <Object?>[],
                'truncated': false,
              };
            case 'mobile.summary':
              return {
                'computerId': 'b' * 64,
                'computerName': 'GPU Server',
                'syncedAt': '2026-11-29T12:00:00.000Z',
                'counts': {
                  'attention': 0,
                  'error': 0,
                  'unread': 0,
                  'working': 0,
                  'total': 1,
                },
                'items': const <Object?>[],
                'truncated': false,
              };
            case 'mobile.schedule.list':
              return {'schedules': const <Object?>[], 'truncated': false};
            case 'mobile.agent.list':
              return {
                'defaultAgentId': 'claude',
                'defaultInstanceId': null,
                'agents': const <Object?>[],
              };
            case 'mobile.plugin.list':
              return {'plugins': const <Object?>[], 'truncated': false};
            case 'mobile.workspace.list':
              return {
                'path': '',
                'entries': const <Object?>[],
                'truncated': false,
              };
            case 'mobile.terminal.list':
              return {'terminals': const <Object?>[]};
            default:
              throw StateError('Unexpected remote method: $innerMethod');
          }
        };

        final remoteScope = MobileHostScope(hostId: 'host-b', rootRpc: root);
        addTearDown(remoteScope.dispose);

        await remoteScope.sidebarCommands.setPinned('th_b', true);
        await remoteScope.runCommands.interrupt(
          const MobileInterruptRunParams(
            commandId: '11111111-1111-4111-8111-111111111111',
            threadId: 'th_b',
            runId: 'run_b',
          ),
        );
        await remoteScope.projects.list();
        await remoteScope.projectWorktrees.options('pr_b');
        await remoteScope.summary.fetch();
        await remoteScope.schedules.list();
        await remoteScope.agents.list();
        await remoteScope.plugins.list();
        await remoteScope.listDirectory(threadId: 'th_b');
        await remoteScope.terminal.list(threadId: 'th_b');

        expect(routed.every((entry) => entry.hostId == 'host-b'), isTrue);
        expect(
          routed.map((entry) => entry.method).toSet(),
          containsAll(<String>[
            'thread.setPinned',
            'run.interrupt',
            'mobile.project.list',
            'mobile.project.worktree.options',
            'mobile.summary',
            'mobile.schedule.list',
            'mobile.agent.list',
            'mobile.plugin.list',
            'mobile.workspace.list',
            'mobile.terminal.list',
          ]),
        );
      },
    );

    test(
      'isolates sidebar and terminal notifications per host and supports closeSidebar + reopen',
      () async {
        final root = _FakeRootRpc();
        addTearDown(root.close);

        var localLoads = 0;
        var remoteLoads = 0;

        Object? handleSidebar(
          String hostId,
          String method,
          Map<String, Object?> params,
        ) {
          switch (method) {
            case 'sidebar.subscribe':
              return const <String, Object?>{};
            case 'project.list':
              if ((params['offset'] as int? ?? 0) > 0) return const <Object?>[];
              if (hostId == 'local') {
                localLoads++;
                return [
                  {'id': 'pr_local', 'name': 'Local #$localLoads'},
                ];
              }
              remoteLoads++;
              return [
                {'id': 'pr_b', 'name': 'Remote #$remoteLoads'},
              ];
            case 'thread.list':
              return const <Object?>[];
            default:
              throw StateError('Unhandled $hostId -> $method');
          }
        }

        root.onCall = (method, params) {
          if (method == 'host.rpc') {
            return handleSidebar(
              params['hostId'] as String,
              params['method'] as String,
              Map<String, Object?>.from(
                params['params'] as Map<dynamic, dynamic>,
              ),
            );
          }
          return handleSidebar('local', method, params);
        };

        final localScope = MobileHostScope(
          hostId: localHostId,
          rootRpc: root,
          computerId: 'a' * 64,
          computerName: 'Mac Studio',
        );
        final remoteScope = MobileHostScope(hostId: 'host-b', rootRpc: root);
        addTearDown(() async {
          await localScope.dispose();
          await remoteScope.dispose();
        });

        final localSidebar = await localScope.openSidebar();
        final remoteSidebar = await remoteScope.openSidebar();
        expect(localSidebar.snapshot?.projects.single.name, 'Local #1');
        expect(remoteSidebar.snapshot?.projects.single.name, 'Remote #1');

        // host-b 的 sidebar.changed 仅触发远端刷新
        final remoteUpdated = remoteSidebar.updates.first;
        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'host.event',
          'params': <String, dynamic>{
            'hostId': 'host-b',
            'method': 'sidebar.changed',
            'params': <String, dynamic>{},
          },
        });
        expect((await remoteUpdated).projects.single.name, 'Remote #2');
        expect(localLoads, 1);

        // host-c 的 sidebar.changed 不应影响 local 或 host-b
        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'host.event',
          'params': <String, dynamic>{
            'hostId': 'host-c',
            'method': 'sidebar.changed',
            'params': <String, dynamic>{},
          },
        });
        await Future<void>.delayed(Duration.zero);
        expect(localLoads, 1);
        expect(remoteLoads, 2);

        // 本地 sidebar.changed 仅触发本地刷新
        final localUpdated = localSidebar.updates.first;
        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'sidebar.changed',
          'params': <String, dynamic>{},
        });
        expect((await localUpdated).projects.single.name, 'Local #2');
        expect(remoteLoads, 2);

        // terminal 输出通知隔离
        final remoteOutputs = <MobileTerminalOutputEvent>[];
        final localOutputs = <MobileTerminalOutputEvent>[];
        final subRemoteOut = remoteScope.terminal.outputs.listen(
          remoteOutputs.add,
        );
        final subLocalOut = localScope.terminal.outputs.listen(
          localOutputs.add,
        );
        addTearDown(() async {
          await subRemoteOut.cancel();
          await subLocalOut.cancel();
        });
        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'host.event',
          'params': <String, dynamic>{
            'hostId': 'host-b',
            'method': 'mobile.terminal.output',
            'params': <String, dynamic>{
              'terminalId': 'term_b',
              'dataBase64': 'aGVsbG8=',
              'cursor': 5,
            },
          },
        });
        await Future<void>.delayed(Duration.zero);
        expect(remoteOutputs.single.data, 'hello');
        expect(localOutputs, isEmpty);

        // closeSidebar() 后允许重连重新打开全新侧边栏
        await remoteScope.closeSidebar();
        final reopened = await remoteScope.openSidebar();
        expect(identical(reopened, remoteSidebar), isFalse);
        expect(reopened.snapshot?.projects.single.name, 'Remote #3');
      },
    );

    test(
      'isolates timeline open/refresh/close and thread.event notifications per host',
      () async {
        final root = _FakeRootRpc();
        addTearDown(root.close);

        root.onCall = (method, params) {
          final innerMethod = method == 'host.rpc'
              ? params['method'] as String
              : method;
          switch (innerMethod) {
            case 'thread.subscribe':
              return {
                'page': {'events': const <Object?>[], 'through': 1},
                'live': null,
              };
            case 'thread.unsubscribe':
              return const <String, Object?>{};
            default:
              throw StateError('Unexpected $innerMethod');
          }
        };

        final localScope = MobileHostScope(hostId: localHostId, rootRpc: root);
        final remoteScope = MobileHostScope(hostId: 'host-b', rootRpc: root);
        addTearDown(() async {
          await localScope.dispose();
          await remoteScope.dispose();
        });

        final localTimeline = await localScope.openTimeline('th_shared');
        final remoteTimeline = await remoteScope.openTimeline('th_shared');

        final remoteUpdated = remoteTimeline.updates.first;
        root.emitNotification({
          'jsonrpc': '2.0',
          'method': 'host.event',
          'params': <String, dynamic>{
            'hostId': 'host-b',
            'method': 'thread.event',
            'params': <String, dynamic>{
              'threadId': 'th_shared',
              'previousSeq': 1,
              'event': <String, dynamic>{
                'seq': 2,
                'kind': 'message.user',
                'createdAt': '2026-11-29T12:01:00.000Z',
                'text': '来自 host-b 的消息',
                'truncated': false,
              },
            },
          },
        });
        expect((await remoteUpdated).cursor, 2);
        expect(localTimeline.snapshot?.cursor, 1);

        await remoteScope.refreshTimeline();
        await remoteScope.closeTimeline();
        await localScope.closeTimeline();
      },
    );
  });

  group('Lifecycle and concurrency hardening', () {
    test(
      'openSidebar and openTimeline return async Future errors when unsupported or disposed',
      () async {
        final root = _FakeRootRpc();
        addTearDown(root.close);

        final unsupported = MobileHostScope(
          hostId: 'host-b',
          rootRpc: root,
          supportsSidebar: false,
          supportsTimeline: false,
        );
        // 必须返回 rejected Future，而非同步抛出
        final sidebarFuture = unsupported.openSidebar();
        final timelineFuture = unsupported.openTimeline('th_1');
        await expectLater(
          sidebarFuture,
          throwsA(
            isA<ConnectionFailure>().having(
              (e) => e.code,
              'code',
              'update-desktop',
            ),
          ),
        );
        await expectLater(
          timelineFuture,
          throwsA(
            isA<ConnectionFailure>().having(
              (e) => e.code,
              'code',
              'update-desktop',
            ),
          ),
        );

        final disposedScope = MobileHostScope(hostId: 'host-b', rootRpc: root);
        await disposedScope.dispose();
        final closedSidebar = disposedScope.openSidebar();
        final closedTimeline = disposedScope.openTimeline('th_1');
        await expectLater(
          closedSidebar,
          throwsA(
            isA<ConnectionFailure>().having((e) => e.code, 'code', 'closed'),
          ),
        );
        await expectLater(
          closedTimeline,
          throwsA(
            isA<ConnectionFailure>().having((e) => e.code, 'code', 'closed'),
          ),
        );
      },
    );

    test(
      'dispose mid-openSidebar and mid-openTimeline does not deadlock and closes late resources',
      () async {
        final root = _FakeRootRpc();
        addTearDown(root.close);

        final sidebarSubCompleter = Completer<Object?>();
        final timelineSubCompleter = Completer<Object?>();
        final unsubscribedThreads = <String>[];

        root.onCall = (method, params) {
          final innerMethod = params['method'] as String;
          final innerParams = Map<String, Object?>.from(
            params['params'] as Map<dynamic, dynamic>,
          );
          switch (innerMethod) {
            case 'sidebar.subscribe':
              return sidebarSubCompleter.future;
            case 'project.list':
            case 'thread.list':
              return const <Object?>[];
            case 'thread.subscribe':
              return timelineSubCompleter.future;
            case 'thread.unsubscribe':
              unsubscribedThreads.add(innerParams['threadId'] as String);
              return const <String, Object?>{};
            default:
              return const <String, Object?>{};
          }
        };

        final scope = MobileHostScope(hostId: 'host-b', rootRpc: root);
        final openSidebarFuture = scope.openSidebar();
        final openTimelineFuture = scope.openTimeline('th_late');
        final expectSidebar = expectLater(
          openSidebarFuture,
          throwsA(
            isA<ConnectionFailure>().having((e) => e.code, 'code', 'closed'),
          ),
        );
        final expectTimeline = expectLater(
          openTimelineFuture,
          throwsA(
            isA<ConnectionFailure>().having((e) => e.code, 'code', 'closed'),
          ),
        );

        // 确认两条 subscribe RPC 已发出并在途，此时 dispose 不得死锁
        expect(root.calls, hasLength(2));
        await scope.dispose();

        sidebarSubCompleter.complete(const <String, Object?>{});
        timelineSubCompleter.complete({
          'page': {'events': const <Object?>[], 'through': 1},
          'live': null,
        });

        await Future.wait([expectSidebar, expectTimeline]);
        expect(unsubscribedThreads, ['th_late']);
      },
    );

    test(
      'rapid openTimeline switches cancel intermediate epoch before calling thread.subscribe',
      () async {
        final root = _FakeRootRpc();
        addTearDown(root.close);

        final unsubTh1 = Completer<Object?>();
        final subscribedThreads = <String>[];
        final unsubscribedThreads = <String>[];

        root.onCall = (method, params) {
          final innerMethod = params['method'] as String;
          final innerParams = Map<String, Object?>.from(
            params['params'] as Map<dynamic, dynamic>,
          );
          switch (innerMethod) {
            case 'thread.subscribe':
              subscribedThreads.add(innerParams['threadId'] as String);
              return {
                'page': {'events': const <Object?>[], 'through': 1},
                'live': null,
              };
            case 'thread.unsubscribe':
              final threadId = innerParams['threadId'] as String;
              unsubscribedThreads.add(threadId);
              if (threadId == 'th_1') return unsubTh1.future;
              return const <String, Object?>{};
            default:
              throw StateError('Unexpected $innerMethod');
          }
        };

        final scope = MobileHostScope(hostId: 'host-b', rootRpc: root);
        addTearDown(scope.dispose);

        final t1 = await scope.openTimeline('th_1');
        expect(t1.threadId, 'th_1');
        expect(subscribedThreads, ['th_1']);

        // 切到 th_2 时会阻塞等待 th_1 的 unsubscribe；期间立刻切到 th_3
        final f2 = scope.openTimeline('th_2');
        final f3 = scope.openTimeline('th_3');

        unsubTh1.complete(const <String, Object?>{});

        await expectLater(
          f2,
          throwsA(
            isA<ConnectionFailure>().having((e) => e.code, 'code', 'closed'),
          ),
        );
        final t3 = await f3;
        expect(t3.threadId, 'th_3');

        // th_2 被 epoch 门控直接取消，绝不发出僵尸 thread.subscribe('th_2')
        expect(subscribedThreads, ['th_1', 'th_3']);
        expect(unsubscribedThreads, ['th_1']);
      },
    );

    test('MobileSidebar.close short-circuits ongoing pagination', () async {
      final root = _FakeRootRpc();
      addTearDown(root.close);

      final page1Completer = Completer<Object?>();
      var projectCalls = 0;
      var threadCalls = 0;
      var initialDone = false;

      root.onCall = (method, params) {
        switch (method) {
          case 'sidebar.subscribe':
            return const <String, Object?>{};
          case 'project.list':
            projectCalls++;
            if (!initialDone) {
              return (params['offset'] as int? ?? 0) == 0
                  ? [
                      {'id': 'pr_1', 'name': 'Repo 1'},
                    ]
                  : const <Object?>[];
            }
            return page1Completer.future;
          case 'thread.list':
            threadCalls++;
            return const <Object?>[];
          default:
            return const <String, Object?>{};
        }
      };

      final sidebar = await MobileSidebar.open(root);
      initialDone = true;
      projectCalls = 0;
      threadCalls = 0;

      // 触发刷新并在第 1 页 project.list 在途时关闭 sidebar
      final refreshFuture = sidebar.refresh();
      expect(projectCalls, 1);

      await sidebar.close();
      page1Completer.complete([
        {'id': 'pr_2', 'name': 'Repo 2'},
      ]);
      await refreshFuture;

      // 关闭后应立刻短路，不再请求第 2 页 project.list，也不再请求 thread.list
      expect(projectCalls, 1);
      expect(threadCalls, 0);
    });

    test(
      'MobileConnection manages forHost caching, remote empty identity, disposeHost and coalesced close',
      () async {
        final link = _FakeSecureLink();
        final connection = MobileConnection.fromLink(
          link: link,
          computerId: 'a' * 64,
          computerName: 'Mac Studio',
          computer: _sampleProfile(),
          deviceId: 'd' * 64,
          supportsHostProxy: true,
        );

        final localScope = connection.forHost(localHostId);
        expect(localScope.computerId, 'a' * 64);
        expect(localScope.computerName, 'Mac Studio');

        final remoteScope1 = connection.forHost('host-b');
        expect(remoteScope1.computerId, isEmpty);
        expect(remoteScope1.computerName, isEmpty);
        expect(identical(connection.forHost('host-b'), remoteScope1), isTrue);

        // disposeHost 对 localHostId 或不存在的主机安全无操作
        await connection.disposeHost(localHostId);
        await connection.disposeHost('missing');
        expect(localScope.isDisposed, isFalse);

        // disposeHost 移除并释放远端作用域，随后 forHost 创建新作用域
        await connection.disposeHost('host-b');
        expect(remoteScope1.isDisposed, isTrue);
        final remoteScope2 = connection.forHost('host-b');
        expect(identical(remoteScope2, remoteScope1), isFalse);
        expect(remoteScope2.isDisposed, isFalse);

        // 直接 dispose 作用域后，连接未关闭时 forHost 也会替换为新实例
        await remoteScope2.dispose();
        final remoteScope3 = connection.forHost('host-b');
        expect(identical(remoteScope3, remoteScope2), isFalse);
        expect(remoteScope3.isDisposed, isFalse);

        // 并发 close() 合并为一次 _link.close()，且未访问过 hosts 不会异常
        await Future.wait([connection.close(), connection.close()]);
        expect(link.closeCount, 1);
        expect(localScope.isDisposed, isTrue);
        expect(remoteScope3.isDisposed, isTrue);

        // close() 后访问 forHost / openSidebar / openTimeline / hosts 均报错
        expect(
          () => connection.forHost('host-c'),
          throwsA(
            isA<ConnectionFailure>().having((e) => e.code, 'code', 'closed'),
          ),
        );
        await expectLater(
          connection.openSidebar(),
          throwsA(
            isA<ConnectionFailure>().having((e) => e.code, 'code', 'closed'),
          ),
        );
        await expectLater(
          connection.openTimeline('th_1'),
          throwsA(
            isA<ConnectionFailure>().having((e) => e.code, 'code', 'closed'),
          ),
        );
        await expectLater(
          connection.hosts.list(),
          throwsA(
            isA<ConnectionFailure>().having((e) => e.code, 'code', 'closed'),
          ),
        );
      },
    );
  });
}
