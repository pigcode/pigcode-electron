import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_transport/pigcode_transport.dart';

/// 仅供 `apps/host/src/mobile/hosts-proxy-dart-e2e.test.ts` 调用的真实 Dart 多主机代理驱动：
/// 使用真实 `NoiseIdentity` + `SecureLink.connectDirect` 经由 LAN Noise IK 接入 Host A，
/// 并端到端驱动 `MobileConnection` / `MobileHostsClient` / `MobileHostScope` / `ScopedHostRequests`。
void _replyCmd(
  String cmdId, {
  Object? data,
  String? error,
  String? code,
  bool? retryable,
}) {
  stdout.writeln(
    jsonEncode({
      'dir': 'cmd_res',
      'cmdId': cmdId,
      'ok': error == null,
      'data': ?data,
      'error': ?error,
      'code': ?code,
      'retryable': ?retryable,
    }),
  );
}

Map<String, Object?> _serializeSidebar(SidebarSnapshot snapshot) => {
  'projects': snapshot.projects.map((p) => p.toJson()).toList(growable: false),
  'threads': snapshot.threads.map((t) => t.toJson()).toList(growable: false),
  'syncedAt': snapshot.syncedAt.toUtc().toIso8601String(),
};

class _HostsProxyDriver {
  _HostsProxyDriver(this.identity);

  final NoiseIdentity identity;
  MobileConnection? _connection;

  final _hostUpdates = <MobileHostCatalog>[];
  final _hostWaiters = <Completer<void>>[];
  StreamSubscription<MobileHostCatalog>? _hostsSub;
  Object? _hostError;

  final _sidebars = <String, MobileSidebar>{};
  final _sidebarUpdates = <String, List<SidebarSnapshot>>{};
  final _sidebarErrors = <String, Object>{};
  final _sidebarSubs = <String, StreamSubscription<SidebarSnapshot>>{};
  final _sidebarWaiters = <Completer<void>>[];

  MobileConnection get _conn {
    final conn = _connection;
    if (conn == null) throw StateError('not connected');
    return conn;
  }

  void _wakeAll(List<Completer<void>> waiters) {
    final copy = List<Completer<void>>.of(waiters);
    waiters.clear();
    for (final waiter in copy) {
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  void _failAll(List<Completer<void>> waiters, Object error) {
    final copy = List<Completer<void>>.of(waiters);
    waiters.clear();
    for (final waiter in copy) {
      if (!waiter.isCompleted) waiter.completeError(error);
    }
  }

  Future<void> _waitSignal(
    List<Completer<void>> waiters,
    Duration timeout,
    String timeoutMessage,
  ) {
    final completer = Completer<void>();
    waiters.add(completer);
    return completer.future
        .timeout(
          timeout,
          onTimeout: () => throw TimeoutException(timeoutMessage),
        )
        .whenComplete(() {
          waiters.remove(completer);
        });
  }

  Future<Map<String, Object?>> connect(Map<String, dynamic> args) async {
    final lanUrl = args['lanUrl'] as String;
    final computerKey = args['computerKey'] as String;
    final link = await SecureLink.connectDirect(
      [lanUrl],
      computerKey: computerKey,
      identity: identity,
      handshake: const {'type': 'device.connect', 'revocationNotice': true},
      timeout: const Duration(seconds: 10),
    );
    try {
      await link.send({
        'type': 'mobile.hello',
        'minVersion': mobileProtocolVersion,
        'maxVersion': mobileProtocolVersion,
        'features': mobileClientFeatures,
      });
      final welcome = await link.receive();
      if (welcome['type'] != 'mobile.welcome' ||
          welcome['version'] != mobileProtocolVersion) {
        throw const ConnectionFailure('incompatible');
      }
      final features = (welcome['features'] as List).cast<String>();

      await link.send({
        'jsonrpc': '2.0',
        'id': 'status',
        'method': MobileSidebarMethods.status,
        'params': const MobileStatusParams().toJson(),
      });
      final statusReply = await link.receive();
      if (statusReply['id'] != 'status') {
        throw const ConnectionFailure('authentication-failed');
      }
      final status = MobileStatus.fromJson(
        statusReply['result'] as Map<String, dynamic>,
      );

      final profile = ComputerProfile(
        address: 'wss://relay.example.invalid/ws/v1/connect',
        token: 'e2e-direct-only',
        computerKey: computerKey,
        name: status.computerName,
        lanAddresses: [lanUrl],
      );
      final connection = MobileConnection.fromLink(
        link: link,
        computerId: status.computerId,
        computerName: status.computerName,
        computer: profile,
        deviceId: status.deviceId,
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
      );
      _connection = connection;
      return {
        'computerId': status.computerId,
        'computerName': status.computerName,
        'deviceId': status.deviceId,
        'supportsHostProxy': connection.supportsHostProxy,
        'isDirect': connection.isDirect,
        'features': features,
      };
    } catch (_) {
      await link.close();
      rethrow;
    }
  }

  Future<Map<String, Object?>> hostsListAndSubscribe() async {
    _hostError = null;
    _hostsSub ??= _conn.hosts.updates.listen(
      (catalog) {
        _hostUpdates.add(catalog);
        _wakeAll(_hostWaiters);
      },
      onError: (Object error, StackTrace _) {
        _hostError = error;
        _wakeAll(_hostWaiters);
      },
    );
    await _conn.hosts.subscribe();
    final catalog = await _conn.hosts.list();
    return {'catalog': catalog.toJson()};
  }

  Future<Map<String, Object?>> hostsWaitUpdate(
    Map<String, dynamic> args,
  ) async {
    final hostId = args['hostId'] as String;
    final expectedStatus = args['expectedStatus'] as String?;
    final expectedName = args['expectedName'] as String?;
    final deadline = DateTime.now().add(const Duration(seconds: 8));
    final timeoutMessage =
        'Timed out waiting for hosts.changed '
        '($hostId, status=$expectedStatus, name=$expectedName)';

    while (true) {
      for (var i = _hostUpdates.length - 1; i >= 0; i--) {
        final catalog = _hostUpdates[i];
        final host = catalog.hostById(hostId);
        if (host == null) continue;
        if (expectedStatus != null && host.status.wire != expectedStatus) {
          continue;
        }
        if (expectedName != null && host.name != expectedName) continue;
        return {
          'catalog': catalog.toJson(),
          'updateCount': _hostUpdates.length,
          'latestMatches': _conn.hosts.latest == catalog,
        };
      }
      final streamError = _hostError;
      if (streamError != null) {
        _hostError = null;
        throw streamError;
      }
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw TimeoutException(timeoutMessage);
      }
      await _waitSignal(_hostWaiters, remaining, timeoutMessage);
    }
  }

  Future<Map<String, Object?>> hostsSnapshot(Map<String, dynamic> args) async {
    final hostId = args['hostId'] as String;
    final snapshot = await _conn.hosts.snapshot(hostId);
    final sidebarSnapshot = snapshot.toSidebarSnapshot();
    return {
      'snapshot': snapshot.toJson(),
      'sidebarSnapshot': _serializeSidebar(sidebarSnapshot),
    };
  }

  Future<Map<String, Object?>> sidebarOpenConcurrent(
    Map<String, dynamic> args,
  ) async {
    final hostIds = (args['hostIds'] as List).cast<String>();
    final opened = await Future.wait(
      hostIds.map((id) => _conn.forHost(id).openSidebar()),
    );
    final snapshots = <String, Object?>{};
    for (var i = 0; i < hostIds.length; i++) {
      final hostId = hostIds[i];
      final sidebar = opened[i];
      _sidebars[hostId] = sidebar;
      _sidebarUpdates[hostId] = <SidebarSnapshot>[];
      _sidebarErrors.remove(hostId);
      await _sidebarSubs.remove(hostId)?.cancel();
      _sidebarSubs[hostId] = sidebar.updates.listen(
        (snap) {
          _sidebarUpdates[hostId]?.add(snap);
          _wakeAll(_sidebarWaiters);
        },
        onError: (Object error, StackTrace _) {
          _sidebarErrors[hostId] = error;
          _wakeAll(_sidebarWaiters);
        },
      );
      snapshots[hostId] = _serializeSidebar(sidebar.snapshot!);
    }
    return {'snapshots': snapshots};
  }

  Future<Map<String, Object?>> sidebarOpenOne(Map<String, dynamic> args) async {
    final hostId = args['hostId'] as String;
    final disposeFirst = (args['disposeFirst'] as bool?) ?? false;
    if (disposeFirst) {
      await _sidebarSubs.remove(hostId)?.cancel();
      _sidebars.remove(hostId);
      _sidebarErrors.remove(hostId);
      await _conn.disposeHost(hostId);
    }
    final sidebar = await _conn.forHost(hostId).openSidebar();
    return {'snapshot': _serializeSidebar(sidebar.snapshot!)};
  }

  Future<Map<String, Object?>> sidebarWaitUpdate(
    Map<String, dynamic> args,
  ) async {
    final hostId = args['hostId'] as String;
    final expectedThreadId = args['expectedThreadId'] as String;
    final deadline = DateTime.now().add(const Duration(seconds: 8));
    final timeoutMessage =
        'Timed out waiting for sidebar update on $hostId for thread $expectedThreadId';

    while (true) {
      final list = _sidebarUpdates[hostId] ?? const <SidebarSnapshot>[];
      for (var i = list.length - 1; i >= 0; i--) {
        final snap = list[i];
        if (snap.threads.any((t) => t.id == expectedThreadId)) {
          return {
            'snapshot': _serializeSidebar(snap),
            'updateCounts': {
              for (final entry in _sidebarUpdates.entries)
                entry.key: entry.value.length,
            },
            'localThreadIds':
                _sidebars[localHostId]?.snapshot?.threads
                    .map((t) => t.id)
                    .toList(growable: false) ??
                const <String>[],
          };
        }
      }
      final streamError = _sidebarErrors.remove(hostId);
      if (streamError != null) throw streamError;
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw TimeoutException(timeoutMessage);
      }
      await _waitSignal(_sidebarWaiters, remaining, timeoutMessage);
    }
  }

  Future<Map<String, Object?>> sidebarSetPinned(
    Map<String, dynamic> args,
  ) async {
    final hostId = args['hostId'] as String;
    final threadId = args['threadId'] as String;
    final pinned = args['pinned'] as bool;
    await _conn.forHost(hostId).sidebarCommands.setPinned(threadId, pinned);
    return {'pinned': pinned};
  }

  Future<Map<String, Object?>> workbenchInspect(
    Map<String, dynamic> args,
  ) async {
    final hostId = args['hostId'] as String;
    final threadId = args['threadId'] as String;
    final filePath = args['filePath'] as String;
    final scope = _conn.forHost(hostId);
    final listing = await scope.workbench.listDirectory(threadId: threadId);
    final file = await scope.workbench.readFile(
      threadId: threadId,
      path: filePath,
      mode: 'text',
    );
    return {'listing': listing.toJson(), 'file': file.toJson()};
  }

  Future<Map<String, Object?>> workbenchListDirectory(
    Map<String, dynamic> args,
  ) async {
    final hostId = args['hostId'] as String;
    final threadId = args['threadId'] as String;
    final listing = await _conn
        .forHost(hostId)
        .workbench
        .listDirectory(threadId: threadId);
    return {'listing': listing.toJson()};
  }

  Future<Map<String, Object?>> timelineOpen(Map<String, dynamic> args) async {
    final hostId = args['hostId'] as String;
    final threadId = args['threadId'] as String;
    final timeline = await _conn.forHost(hostId).openTimeline(threadId);
    final snap = timeline.snapshot!;
    return {
      'threadId': timeline.threadId,
      'through': snap.through,
      'cursor': snap.cursor,
      'events': snap.events
          .map(
            (e) => {
              'seq': e.seq,
              'runId': e.runId,
              'kind': e.kind.wire,
              'text': e.text,
            },
          )
          .toList(growable: false),
    };
  }

  Future<Map<String, Object?>> summaryFetch() async {
    final summary = await _conn.summary.fetch();
    return summary.toJson();
  }

  Future<void> dispose() async {
    _failAll(_hostWaiters, const ConnectionFailure('closed'));
    _failAll(_sidebarWaiters, const ConnectionFailure('closed'));
    await _hostsSub?.cancel();
    _hostsSub = null;
    for (final sub in _sidebarSubs.values) {
      await sub.cancel();
    }
    _sidebarSubs.clear();
    _sidebars.clear();
    _sidebarErrors.clear();
    await _connection?.close();
    _connection = null;
  }
}

Future<void> main() async {
  final identity = await NoiseIdentity.create();
  final driver = _HostsProxyDriver(identity);
  final publicKey = base64Url.encode(identity.publicKey).replaceAll('=', '');
  stdout.writeln(jsonEncode({'dir': 'ready', 'publicKey': publicKey}));

  Future<void> runCommand(Map<String, dynamic> msg) async {
    final cmdId = msg['cmdId'] as String;
    final action = msg['action'] as String;
    final args = (msg['args'] as Map<String, dynamic>?) ?? const {};
    try {
      final Map<String, Object?> data = switch (action) {
        'connect' => await driver.connect(args),
        'hosts.listAndSubscribe' => await driver.hostsListAndSubscribe(),
        'hosts.waitUpdate' => await driver.hostsWaitUpdate(args),
        'hosts.snapshot' => await driver.hostsSnapshot(args),
        'sidebar.openConcurrent' => await driver.sidebarOpenConcurrent(args),
        'sidebar.openOne' => await driver.sidebarOpenOne(args),
        'sidebar.waitUpdate' => await driver.sidebarWaitUpdate(args),
        'sidebar.setPinned' => await driver.sidebarSetPinned(args),
        'workbench.inspect' => await driver.workbenchInspect(args),
        'workbench.listDirectory' => await driver.workbenchListDirectory(args),
        'timeline.open' => await driver.timelineOpen(args),
        'summary.fetch' => await driver.summaryFetch(),
        _ => throw UnsupportedError('unknown action: $action'),
      };
      _replyCmd(cmdId, data: data);
    } on MobileRpcFailure catch (failure) {
      _replyCmd(
        cmdId,
        error: failure.problem.message,
        code: failure.problem.code,
        retryable: failure.problem.retryable,
      );
    } on ConnectionFailure catch (failure) {
      _replyCmd(cmdId, error: failure.code, code: failure.code);
    } catch (error) {
      _replyCmd(cmdId, error: error.toString());
    }
  }

  try {
    final lines = stdin.transform(utf8.decoder).transform(const LineSplitter());
    await for (final line in lines) {
      if (line.trim().isEmpty) continue;
      final msg = jsonDecode(line) as Map<String, dynamic>;
      final dir = msg['dir'] as String?;
      if (dir == 'cmd') {
        unawaited(runCommand(msg));
      } else if (dir == 'shutdown') {
        break;
      }
    }
  } finally {
    await driver.dispose();
    await stdout.flush();
    exit(0);
  }
}
