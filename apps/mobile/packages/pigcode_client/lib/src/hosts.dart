import 'dart:async';

import 'package:pigcode_transport/pigcode_transport.dart';

import '../host_rpc.dart';
import '../sidebar.dart';
import '../sidebar_models.dart';

/// 手机端经由桌面宿主汇聚多主机的 RPC 方法与通知名。
abstract final class MobileHostsMethods {
  static const list = 'hosts.list';
  static const subscribe = 'hosts.subscribe';
  static const changed = 'hosts.changed';
  static const snapshot = 'hosts.snapshot';
  static const rpc = 'host.rpc';
  static const event = 'host.event';
}

const _hostIdMaxLength = 64;
const _hostNameMaxLength = 80;
const _maxHostsPerCatalog = 64;

void _rejectUnknownKeys(
  Map<String, dynamic> json,
  Set<String> allowed,
  String model,
) {
  if (json.keys.any((key) => !allowed.contains(key))) {
    throw FormatException('$model contains an unknown field');
  }
}

String _reqString(Object? raw, String field, {int? maxLength}) {
  if (raw is! String || raw.isEmpty) {
    throw FormatException('Invalid $field');
  }
  if (maxLength != null && raw.length > maxLength) {
    throw FormatException('Invalid $field');
  }
  return raw;
}

bool _reqBool(Object? raw, String field) {
  if (raw is! bool) {
    throw FormatException('Invalid $field');
  }
  return raw;
}

int? _optInt(Object? raw, String field) {
  if (raw == null) return null;
  if (raw is! int) {
    throw FormatException('Invalid $field');
  }
  return raw;
}

enum MobileHostKind {
  local('local'),
  desktop('desktop'),
  headless('headless');

  const MobileHostKind(this.wire);
  final String wire;

  factory MobileHostKind.fromWire(String wire) {
    for (final value in values) {
      if (value.wire == wire) return value;
    }
    throw FormatException('Invalid MobileHostKind: $wire');
  }
}

enum MobileHostBadgeColor {
  blue('blue'),
  green('green'),
  amber('amber'),
  violet('violet'),
  rose('rose'),
  slate('slate');

  const MobileHostBadgeColor(this.wire);
  final String wire;

  factory MobileHostBadgeColor.fromWire(String wire) {
    for (final value in values) {
      if (value.wire == wire) return value;
    }
    throw FormatException('Invalid MobileHostBadgeColor: $wire');
  }
}

enum MobileHostStatus {
  connected('connected'),
  connecting('connecting'),
  offline('offline'),
  authFailed('auth-failed'),
  revoked('revoked'),
  incompatible('incompatible');

  const MobileHostStatus(this.wire);
  final String wire;

  bool get isOnline => this == MobileHostStatus.connected;

  factory MobileHostStatus.fromWire(String wire) {
    for (final value in values) {
      if (value.wire == wire) return value;
    }
    throw FormatException('Invalid MobileHostStatus: $wire');
  }
}

final class MobileHostDescriptor {
  const MobileHostDescriptor({
    required this.id,
    required this.name,
    required this.kind,
    required this.badgeColor,
    required this.status,
    required this.proxySupported,
    this.lastConnectedAt,
  });

  final String id;
  final String name;
  final MobileHostKind kind;
  final MobileHostBadgeColor badgeColor;
  final MobileHostStatus status;
  final bool proxySupported;
  final int? lastConnectedAt;

  bool get isLocal => id == localHostId;
  bool get isInteractive =>
      status == MobileHostStatus.connected && proxySupported;

  factory MobileHostDescriptor.fromJson(Map<String, dynamic> json) {
    _rejectUnknownKeys(json, const {
      'id',
      'name',
      'kind',
      'badgeColor',
      'status',
      'proxySupported',
      'lastConnectedAt',
    }, 'MobileHostDescriptor');
    return MobileHostDescriptor(
      id: _reqString(json['id'], 'id', maxLength: _hostIdMaxLength),
      name: _reqString(json['name'], 'name', maxLength: _hostNameMaxLength),
      kind: MobileHostKind.fromWire(_reqString(json['kind'], 'kind')),
      badgeColor: MobileHostBadgeColor.fromWire(
        _reqString(json['badgeColor'], 'badgeColor'),
      ),
      status: MobileHostStatus.fromWire(_reqString(json['status'], 'status')),
      proxySupported: _reqBool(json['proxySupported'], 'proxySupported'),
      lastConnectedAt: _optInt(json['lastConnectedAt'], 'lastConnectedAt'),
    );
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'kind': kind.wire,
    'badgeColor': badgeColor.wire,
    'status': status.wire,
    'proxySupported': proxySupported,
    'lastConnectedAt': lastConnectedAt,
  };

  @override
  bool operator ==(Object other) =>
      other is MobileHostDescriptor &&
      other.id == id &&
      other.name == name &&
      other.kind == kind &&
      other.badgeColor == badgeColor &&
      other.status == status &&
      other.proxySupported == proxySupported &&
      other.lastConnectedAt == lastConnectedAt;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    kind,
    badgeColor,
    status,
    proxySupported,
    lastConnectedAt,
  );

  @override
  String toString() =>
      'MobileHostDescriptor(id: $id, name: $name, kind: ${kind.wire}, '
      'status: ${status.wire}, proxySupported: $proxySupported)';
}

final class MobileHostCatalog {
  MobileHostCatalog({
    required this.defaultTargetHostId,
    required List<MobileHostDescriptor> hosts,
  }) : hosts = List<MobileHostDescriptor>.unmodifiable(hosts);

  final String defaultTargetHostId;
  final List<MobileHostDescriptor> hosts;

  bool get isMultiHost => hosts.length > 1;

  MobileHostDescriptor? hostById(String id) {
    for (final host in hosts) {
      if (host.id == id) return host;
    }
    return null;
  }

  factory MobileHostCatalog.fromJson(Map<String, dynamic> json) {
    _rejectUnknownKeys(json, const {
      'defaultTargetHostId',
      'hosts',
    }, 'MobileHostCatalog');
    final hostsRaw = json['hosts'];
    if (hostsRaw is! List || hostsRaw.length > _maxHostsPerCatalog) {
      throw const FormatException('Invalid hosts');
    }
    final hosts = hostsRaw
        .map((entry) {
          if (entry is! Map<String, dynamic>) {
            throw const FormatException('Invalid host descriptor');
          }
          return MobileHostDescriptor.fromJson(entry);
        })
        .toList(growable: false);
    return MobileHostCatalog(
      defaultTargetHostId: _reqString(
        json['defaultTargetHostId'],
        'defaultTargetHostId',
        maxLength: _hostIdMaxLength,
      ),
      hosts: hosts,
    );
  }

  Map<String, Object?> toJson() => {
    'defaultTargetHostId': defaultTargetHostId,
    'hosts': hosts.map((host) => host.toJson()).toList(growable: false),
  };

  @override
  bool operator ==(Object other) {
    if (other is! MobileHostCatalog) return false;
    if (other.defaultTargetHostId != defaultTargetHostId ||
        other.hosts.length != hosts.length) {
      return false;
    }
    for (var i = 0; i < hosts.length; i++) {
      if (other.hosts[i] != hosts[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(defaultTargetHostId, Object.hashAll(hosts));

  @override
  String toString() =>
      'MobileHostCatalog(defaultTargetHostId: $defaultTargetHostId, '
      'hosts: ${hosts.length})';
}

final class MobileHostSnapshot {
  MobileHostSnapshot({
    required this.hostId,
    required List<MobileProjectSummary> projects,
    required List<MobileThreadSummary> threads,
    this.syncedAt,
  }) : projects = List<MobileProjectSummary>.unmodifiable(projects),
       threads = List<MobileThreadSummary>.unmodifiable(threads);

  final String hostId;
  final List<MobileProjectSummary> projects;
  final List<MobileThreadSummary> threads;
  final int? syncedAt;

  SidebarSnapshot toSidebarSnapshot({DateTime? fallbackSyncedAt}) =>
      SidebarSnapshot(
        projects: projects,
        threads: threads,
        syncedAt: syncedAt != null
            ? DateTime.fromMillisecondsSinceEpoch(syncedAt!, isUtc: true)
            : (fallbackSyncedAt ??
                  DateTime.fromMillisecondsSinceEpoch(0, isUtc: true)),
      );

  factory MobileHostSnapshot.fromJson(Map<String, dynamic> json) {
    _rejectUnknownKeys(json, const {
      'hostId',
      'projects',
      'threads',
      'syncedAt',
    }, 'MobileHostSnapshot');
    final projectsRaw = json['projects'];
    final threadsRaw = json['threads'];
    if (projectsRaw is! List || threadsRaw is! List) {
      throw const FormatException('Invalid host snapshot payload');
    }
    return MobileHostSnapshot(
      hostId: _reqString(json['hostId'], 'hostId', maxLength: _hostIdMaxLength),
      projects: decodeMobileProjectList(projectsRaw),
      threads: decodeMobileThreadList(threadsRaw),
      syncedAt: _optInt(json['syncedAt'], 'syncedAt'),
    );
  }

  Map<String, Object?> toJson() => {
    'hostId': hostId,
    'projects': projects
        .map((project) => project.toJson())
        .toList(growable: false),
    'threads': threads.map((thread) => thread.toJson()).toList(growable: false),
    'syncedAt': syncedAt,
  };

  @override
  bool operator ==(Object other) {
    if (other is! MobileHostSnapshot) return false;
    if (other.hostId != hostId ||
        other.syncedAt != syncedAt ||
        other.projects.length != projects.length ||
        other.threads.length != threads.length) {
      return false;
    }
    for (var i = 0; i < projects.length; i++) {
      if (!_sameProject(other.projects[i], projects[i])) return false;
    }
    for (var i = 0; i < threads.length; i++) {
      if (!_sameThread(other.threads[i], threads[i])) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    hostId,
    syncedAt,
    Object.hashAll(projects.map(_hashProject)),
    Object.hashAll(threads.map(_hashThread)),
  );
}

bool _sameProject(MobileProjectSummary a, MobileProjectSummary b) =>
    a.id == b.id && a.name == b.name;

int _hashProject(MobileProjectSummary p) => Object.hash(p.id, p.name);

bool _sameReadTarget(MobileThreadReadTarget? a, MobileThreadReadTarget? b) {
  if (a == null && b == null) return true;
  if (a == null || b == null) return false;
  return a.runId == b.runId && a.revision == b.revision;
}

int _hashReadTarget(MobileThreadReadTarget? target) =>
    target == null ? 0 : Object.hash(target.runId, target.revision);

bool _sameThread(MobileThreadSummary a, MobileThreadSummary b) =>
    a.id == b.id &&
    a.projectId == b.projectId &&
    a.title == b.title &&
    a.updatedAt == b.updatedAt &&
    _sameReadTarget(a.readTarget, b.readTarget) &&
    _sameReadTarget(a.manualUnread, b.manualUnread) &&
    a.archived == b.archived &&
    a.pinned == b.pinned &&
    a.status == b.status &&
    a.unread == b.unread &&
    a.agentName == b.agentName &&
    a.pendingKind == b.pendingKind;

int _hashThread(MobileThreadSummary t) => Object.hash(
  t.id,
  t.projectId,
  t.title,
  t.updatedAt,
  _hashReadTarget(t.readTarget),
  _hashReadTarget(t.manualUnread),
  t.archived,
  t.pinned,
  t.status,
  t.unread,
  t.agentName,
  t.pendingKind,
);

/// 管理手机端与桌面宿主之间的多主机目录查询、变更订阅与离线快照读取。
class MobileHostsClient {
  MobileHostsClient(this._rpc, {required this.supported});

  final HostRequests _rpc;
  final bool supported;

  final _updates = StreamController<MobileHostCatalog>.broadcast();
  StreamSubscription<Map<String, dynamic>>? _subscription;
  MobileHostCatalog? _latest;
  Future<void>? _subscribing;
  bool _subscribed = false;
  bool _disposed = false;

  MobileHostCatalog? get latest => _latest;
  Stream<MobileHostCatalog> get updates => _updates.stream;
  bool get isDisposed => _disposed;

  void _ensureActive() {
    if (!supported) {
      throw const MobileRpcFailure(
        MobileRpcProblem(
          code: 'METHOD_NOT_AVAILABLE',
          message: '当前电脑版本不支持多主机代理，请升级电脑端 Pigcode。',
          retryable: false,
        ),
      );
    }
    if (_disposed) {
      throw const ConnectionFailure('closed');
    }
  }

  Future<MobileHostCatalog> list() async {
    _ensureActive();
    final raw = await _rpc.call(MobileHostsMethods.list, const {});
    if (_disposed) {
      throw const ConnectionFailure('closed');
    }
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('Invalid hosts.list response');
    }
    final catalog = MobileHostCatalog.fromJson(raw);
    _latest = catalog;
    return catalog;
  }

  Future<void> subscribe() {
    if (!supported) {
      return Future.error(
        const MobileRpcFailure(
          MobileRpcProblem(
            code: 'METHOD_NOT_AVAILABLE',
            message: '当前电脑版本不支持多主机代理，请升级电脑端 Pigcode。',
            retryable: false,
          ),
        ),
      );
    }
    if (_disposed) {
      return Future.error(const ConnectionFailure('closed'));
    }
    if (_subscribed) return Future.value();
    final inFlight = _subscribing;
    if (inFlight != null) return inFlight;
    late final Future<void> pending;
    pending = _performSubscribe().whenComplete(() {
      if (identical(_subscribing, pending)) _subscribing = null;
    });
    return _subscribing = pending;
  }

  Future<void> _performSubscribe() async {
    final createdSubscription = _subscription == null;
    _subscription ??= _rpc.notifications.listen(
      _onNotification,
      onDone: () {
        if (!_updates.isClosed) unawaited(_updates.close());
      },
    );
    try {
      await _rpc.call(MobileHostsMethods.subscribe, const {});
      if (_disposed) {
        throw const ConnectionFailure('closed');
      }
      _subscribed = true;
    } catch (_) {
      if (createdSubscription && !_subscribed) {
        final sub = _subscription;
        _subscription = null;
        await sub?.cancel();
      }
      rethrow;
    }
  }

  Future<MobileHostSnapshot> snapshot(String hostId) async {
    _ensureActive();
    if (hostId.isEmpty) {
      throw ArgumentError.value(hostId, 'hostId', 'must not be empty');
    }
    final raw = await _rpc.call(MobileHostsMethods.snapshot, {
      'hostId': hostId,
    });
    if (_disposed) {
      throw const ConnectionFailure('closed');
    }
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('Invalid hosts.snapshot response');
    }
    return MobileHostSnapshot.fromJson(raw);
  }

  void _onNotification(Map<String, dynamic> event) {
    if (_disposed || _updates.isClosed) return;
    if (event['method'] != MobileHostsMethods.changed) return;
    final params = event['params'];
    if (params is! Map<String, dynamic>) return;
    final MobileHostCatalog catalog;
    try {
      catalog = MobileHostCatalog.fromJson(params);
    } catch (_) {
      return;
    }
    _latest = catalog;
    _updates.add(catalog);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _subscribed = false;
    final sub = _subscription;
    _subscription = null;
    await sub?.cancel();
    if (!_updates.isClosed) {
      await _updates.close();
    }
  }
}
