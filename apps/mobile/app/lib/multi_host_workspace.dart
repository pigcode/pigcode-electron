import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_transport/pigcode_transport.dart';

import 'host_scoped_id.dart';
import 'logical_projects.dart';
import 'offline_cache.dart';

export 'host_scoped_connection.dart';

/// 读取 `connection.supportsHostProxy`；在未覆写该属性的旧版桩连接上安全降级为 `false`。
bool connectionSupportsHostProxy(MobileConnection? connection) {
  if (connection == null) return false;
  try {
    return connection.supportsHostProxy;
  } on NoSuchMethodError {
    return false;
  }
}

/// 安全解析指定 `hostId` 对应的 [MobileHostScope]；旧版桩连接或连接已关闭时返回 `null`。
MobileHostScope? hostScopeFor(MobileConnection? connection, String hostId) {
  if (connection == null || hostId.isEmpty) return null;
  try {
    return connection.forHost(hostId);
  } on NoSuchMethodError {
    return null;
  } on ConnectionFailure {
    return null;
  }
}

/// 安全获取指定 `hostId` 的 [MobileSidebarCommands]；本地主机在旧版测试桩上自动回退至 `connection.sidebarCommands`。
MobileSidebarCommands? sidebarCommandsForHost(
  MobileConnection? connection,
  String hostId,
) {
  if (connection == null || hostId.isEmpty) return null;
  final bool supported;
  try {
    supported = connection.supportsSidebarCommands;
  } on NoSuchMethodError {
    return null;
  }
  if (!supported) return null;
  final scope = hostScopeFor(connection, hostId);
  if (scope != null) return scope.sidebarCommands;
  if (hostId == localHostId) {
    try {
      return connection.sidebarCommands;
    } on NoSuchMethodError {
      return null;
    }
  }
  return null;
}

/// 单台主机在多主机汇聚侧栏中的实时或快照状态条目。
@immutable
final class MultiHostSidebarEntry {
  const MultiHostSidebarEntry({
    required this.host,
    required this.snapshot,
    required this.live,
    this.loading = false,
    this.error,
  });

  final MobileHostDescriptor host;
  final SidebarSnapshot? snapshot;
  final bool live;
  final bool loading;
  final String? error;

  MultiHostSidebarEntry copyWith({
    MobileHostDescriptor? host,
    SidebarSnapshot? snapshot,
    bool clearSnapshot = false,
    bool? live,
    bool? loading,
    String? error,
    bool clearError = false,
  }) => MultiHostSidebarEntry(
    host: host ?? this.host,
    snapshot: clearSnapshot ? null : (snapshot ?? this.snapshot),
    live: live ?? this.live,
    loading: loading ?? this.loading,
    error: clearError ? null : (error ?? this.error),
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MultiHostSidebarEntry &&
          other.host == host &&
          other.snapshot == snapshot &&
          other.live == live &&
          other.loading == loading &&
          other.error == error;

  @override
  int get hashCode => Object.hash(host, snapshot, live, loading, error);
}

/// 多主机工作区汇聚状态：持有主机目录、各主机侧栏快照以及整体连接活性。
@immutable
final class MultiHostWorkspaceData {
  MultiHostWorkspaceData({
    required this.catalog,
    required Map<String, MultiHostSidebarEntry> entriesByHost,
    required this.online,
    this.error,
  }) : entriesByHost = Map<String, MultiHostSidebarEntry>.unmodifiable(
         entriesByHost,
       );

  final MobileHostCatalog catalog;
  final Map<String, MultiHostSidebarEntry> entriesByHost;
  final bool online;
  final String? error;

  bool get isMultiHost => catalog.hosts.length > 1;

  int get offlineCount => catalog.hosts
      .where(
        (host) =>
            !host.status.isOnline &&
            host.status != MobileHostStatus.incompatible,
      )
      .length;

  int get updateRequiredCount => catalog.hosts
      .where(
        (host) =>
            host.status == MobileHostStatus.incompatible ||
            (host.status.isOnline && !host.proxySupported),
      )
      .length;

  SidebarSnapshot? get localSnapshot => entriesByHost[localHostId]?.snapshot;

  bool get hasAnySnapshot =>
      entriesByHost.values.any((entry) => entry.snapshot != null);

  List<HostProjectBinding> get allProjectBindings => [
    for (final host in catalog.hosts)
      for (final project
          in entriesByHost[host.id]?.snapshot?.projects ??
              const <MobileProjectSummary>[])
        HostProjectBinding(host: host, project: project),
  ];

  List<({MobileHostDescriptor host, MobileThreadSummary thread})>
  get allThreads => [
    for (final host in catalog.hosts)
      for (final thread
          in entriesByHost[host.id]?.snapshot?.threads ??
              const <MobileThreadSummary>[])
        (host: host, thread: thread),
  ];

  MobileHostDescriptor? hostOf(String hostId) => catalog.hostById(hostId);

  MultiHostSidebarEntry? entryOf(String hostId) => entriesByHost[hostId];

  /// 按复合主键 [HostScopedId] 查找对应主机描述与会话摘要。
  ({MobileHostDescriptor host, MobileThreadSummary thread})? findThread(
    HostScopedId ref, {
    bool excludeArchived = false,
  }) {
    final host = hostOf(ref.hostId);
    final snapshot = entriesByHost[ref.hostId]?.snapshot;
    if (host == null || snapshot == null) return null;
    for (final thread in snapshot.threads) {
      if (thread.id == ref.id && (!excludeArchived || !thread.archived)) {
        return (host: host, thread: thread);
      }
    }
    return null;
  }

  /// 按主机目录顺序返回首个非归档会话引用。
  HostScopedId? firstActiveThreadRef() {
    for (final host in catalog.hosts) {
      final threads = entriesByHost[host.id]?.snapshot?.threads;
      if (threads == null) continue;
      for (final thread in threads) {
        if (!thread.archived) {
          return HostScopedId(host.id, thread.id);
        }
      }
    }
    return null;
  }

  /// 生成断线只读副本：保留全部最近快照，同时将整体与单主机活性与加载态置为 `false`。
  MultiHostWorkspaceData asOffline({String? error}) => MultiHostWorkspaceData(
    catalog: catalog,
    entriesByHost: {
      for (final entry in entriesByHost.entries)
        entry.key: entry.value.copyWith(live: false, loading: false),
    },
    online: false,
    error: error ?? this.error,
  );

  MultiHostWorkspaceData copyWith({
    MobileHostCatalog? catalog,
    Map<String, MultiHostSidebarEntry>? entriesByHost,
    bool? online,
    String? error,
    bool clearError = false,
  }) => MultiHostWorkspaceData(
    catalog: catalog ?? this.catalog,
    entriesByHost: entriesByHost ?? this.entriesByHost,
    online: online ?? this.online,
    error: clearError ? null : (error ?? this.error),
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MultiHostWorkspaceData &&
          other.catalog == catalog &&
          mapEquals(other.entriesByHost, entriesByHost) &&
          other.online == online &&
          other.error == error;

  @override
  int get hashCode => Object.hash(
    catalog,
    Object.hashAllUnordered(
      entriesByHost.entries.map((entry) => Object.hash(entry.key, entry.value)),
    ),
    online,
    error,
  );
}

/// 离线冷启动时从本地加密缓存恢复多主机目录与各主机侧栏快照；
/// 若缓存来自旧版本单主机，自动包装为仅含 `local` 的单主机状态。
Future<MultiHostWorkspaceData?> loadCachedMultiHostWorkspace(
  ComputerOfflineCache cache, {
  required String fallbackComputerName,
}) async {
  final catalog = await _safeLoadHostCatalog(cache);
  if (catalog != null && catalog.hosts.isNotEmpty) {
    final loadedEntries = await Future.wait(
      catalog.hosts.map((host) async {
        final snapshot = await _safeLoadHostSidebar(cache, host.id);
        return MapEntry(
          host.id,
          MultiHostSidebarEntry(host: host, snapshot: snapshot, live: false),
        );
      }),
    );
    final entriesByHost = Map<String, MultiHostSidebarEntry>.fromEntries(
      loadedEntries,
    );
    return MultiHostWorkspaceData(
      catalog: catalog,
      entriesByHost: entriesByHost,
      online: false,
    );
  }

  final localSnapshot = await _safeLoadHostSidebar(cache, localHostId);
  if (localSnapshot == null) return null;
  final localHost = MobileHostDescriptor(
    id: localHostId,
    name: fallbackComputerName,
    kind: MobileHostKind.local,
    badgeColor: MobileHostBadgeColor.blue,
    status: MobileHostStatus.connected,
    proxySupported: true,
  );
  return MultiHostWorkspaceData(
    catalog: MobileHostCatalog(
      defaultTargetHostId: localHostId,
      hosts: [localHost],
    ),
    entriesByHost: {
      localHostId: MultiHostSidebarEntry(
        host: localHost,
        snapshot: localSnapshot,
        live: false,
      ),
    },
    online: false,
  );
}

typedef MultiHostWorkspaceKey = ({
  MobileConnection connection,
  ComputerOfflineCache? cache,
});

final multiHostWorkspaceProvider = NotifierProvider.autoDispose
    .family<
      MultiHostWorkspaceController,
      MultiHostWorkspaceData?,
      MultiHostWorkspaceKey
    >(MultiHostWorkspaceController.new);

/// 汇聚桌面宿主（`local`）及其下辖所有远端主机的侧栏流、离线快照与加密缓存。
class MultiHostWorkspaceController extends Notifier<MultiHostWorkspaceData?> {
  MultiHostWorkspaceController(this.key);

  final MultiHostWorkspaceKey key;

  MobileConnection get connection => key.connection;
  ComputerOfflineCache? get cache => key.cache;

  StreamSubscription<MobileHostCatalog>? _hostsSubscription;
  final Map<String, MobileSidebar> _hostSidebars = {};
  final Map<String, StreamSubscription<SidebarSnapshot>> _hostSubscriptions =
      {};
  final Set<String> _openingHosts = {};
  final Set<String> _openedHostIds = {};
  final Set<String> _desiredInteractiveHostIds = {};
  final Set<String> _reconciledSnapshotHostIds = {};
  final Map<String, int> _hostEpochs = {};

  int _catalogVersion = 0;
  bool _connectionAlive = true;
  Future<void>? _inFlightRefresh;
  bool _disposed = false;

  @override
  MultiHostWorkspaceData? build() {
    ref.onDispose(_dispose);
    unawaited(Future<void>.microtask(refresh));
    unawaited(
      connection.done.then((_) {
        _handleConnectionDone();
      }),
    );
    return null;
  }

  MobileHostCatalog _singleHostCatalog() {
    String name;
    try {
      name = connection.computerName;
    } on NoSuchMethodError {
      name = '电脑';
    }
    return MobileHostCatalog(
      defaultTargetHostId: localHostId,
      hosts: [
        MobileHostDescriptor(
          id: localHostId,
          name: name,
          kind: MobileHostKind.local,
          badgeColor: MobileHostBadgeColor.blue,
          status: MobileHostStatus.connected,
          proxySupported: true,
        ),
      ],
    );
  }

  int _bumpHostEpoch(String hostId) {
    final next = (_hostEpochs[hostId] ?? 0) + 1;
    _hostEpochs[hostId] = next;
    return next;
  }

  Future<void> refresh() {
    if (_disposed || !ref.mounted) return Future<void>.value();
    final existing = _inFlightRefresh;
    if (existing != null) return existing;
    late final Future<void> pending;
    pending = _performRefresh().whenComplete(() {
      if (identical(_inFlightRefresh, pending)) {
        _inFlightRefresh = null;
      }
    });
    return _inFlightRefresh = pending;
  }

  Future<void> _performRefresh() async {
    if (_disposed || !ref.mounted) return;
    if (state case final current?) {
      state = current.copyWith(clearError: true);
    }
    try {
      if (!connectionSupportsHostProxy(connection)) {
        await _refreshSingleHost();
      } else {
        await _refreshMultiHost();
      }
    } catch (error) {
      _failed(error);
    }
  }

  Future<void> _refreshSingleHost() async {
    final catalog = state?.catalog ?? _singleHostCatalog();
    final localHost = catalog.hosts.first;
    final existing = _hostSidebars[localHostId];
    if (existing != null) {
      await existing.refresh();
      return;
    }
    final epoch = _bumpHostEpoch(localHostId);
    _openedHostIds.add(localHostId);
    final sidebar = await _openHostSidebar(connection, localHostId);
    if (_disposed || !ref.mounted || _hostEpochs[localHostId] != epoch) {
      return;
    }
    final prevSub = _hostSubscriptions.remove(localHostId);
    if (prevSub != null) {
      await prevSub.cancel();
      if (_disposed || !ref.mounted || _hostEpochs[localHostId] != epoch) {
        return;
      }
    }
    _hostSidebars[localHostId] = sidebar;
    _hostSubscriptions[localHostId] = sidebar.updates.listen((snapshot) {
      if (_disposed || !ref.mounted || _hostEpochs[localHostId] != epoch) {
        return;
      }
      _setSingleHostSnapshot(catalog, localHost, snapshot);
      _persistHostSidebar(localHostId, snapshot);
    }, onError: _failed);
    if (sidebar.snapshot case final snapshot?) {
      _setSingleHostSnapshot(catalog, localHost, snapshot);
      _persistHostSidebar(localHostId, snapshot);
    } else {
      state = MultiHostWorkspaceData(
        catalog: catalog,
        entriesByHost: {
          localHostId: MultiHostSidebarEntry(
            host: localHost,
            snapshot: state?.localSnapshot,
            live: _connectionAlive,
          ),
        },
        online: _connectionAlive,
      );
    }
  }

  void _setSingleHostSnapshot(
    MobileHostCatalog catalog,
    MobileHostDescriptor localHost,
    SidebarSnapshot snapshot,
  ) {
    state = MultiHostWorkspaceData(
      catalog: catalog,
      entriesByHost: {
        localHostId: MultiHostSidebarEntry(
          host: localHost,
          snapshot: snapshot,
          live: _connectionAlive,
        ),
      },
      online: _connectionAlive,
    );
  }

  Future<void> _refreshMultiHost() async {
    final hostsClient = connection.hosts;
    _hostsSubscription ??= hostsClient.updates.listen((updated) {
      _catalogVersion++;
      unawaited(_reconcileCatalog(updated, forceRefresh: false));
    }, onError: _failed);

    await hostsClient.subscribe();
    if (_disposed || !ref.mounted) return;
    final versionBeforeList = _catalogVersion;
    final catalog = await hostsClient.list();
    if (_disposed || !ref.mounted) return;

    if (_catalogVersion == versionBeforeList) {
      await _reconcileCatalog(catalog, forceRefresh: true);
    } else {
      // 显式刷新期间若已有较新的 hosts.changed 推送抵达，仍刷新当前活跃侧栏。
      await Future.wait(
        _hostSidebars.entries.toList().map(
          (entry) => _refreshExistingSidebar(entry.key, entry.value),
        ),
      );
    }
  }

  Future<void> _refreshExistingSidebar(
    String hostId,
    MobileSidebar existing,
  ) async {
    final epoch = _hostEpochs[hostId];
    try {
      await existing.refresh();
    } catch (error) {
      if (_disposed || !ref.mounted || _hostEpochs[hostId] != epoch) return;
      _updateHostEntry(hostId, loading: false, error: _formatError(error));
    }
  }

  Future<void> _reconcileCatalog(
    MobileHostCatalog catalog, {
    required bool forceRefresh,
  }) async {
    if (_disposed || !ref.mounted) return;
    if (cache case final offlineCache?) {
      unawaited(_safeSaveHostCatalog(offlineCache, catalog));
    }

    final activeHostIds = catalog.hosts.map((host) => host.id).toSet();
    _desiredInteractiveHostIds
      ..clear()
      ..addAll(
        catalog.hosts
            .where((host) => host.isInteractive)
            .map((host) => host.id),
      );

    final trackedHostIds = <String>{
      ..._hostSubscriptions.keys,
      ..._hostSidebars.keys,
      ..._openingHosts,
      ..._openedHostIds,
      ..._reconciledSnapshotHostIds,
      ...?state?.entriesByHost.keys,
    };

    final removedHostIds = trackedHostIds.difference(activeHostIds);
    for (final removedId in removedHostIds) {
      _bumpHostEpoch(removedId);
      unawaited(_hostSubscriptions.remove(removedId)?.cancel());
      _hostSidebars.remove(removedId);
      _openingHosts.remove(removedId);
      _openedHostIds.remove(removedId);
      _reconciledSnapshotHostIds.remove(removedId);
      unawaited(_safeDisposeHost(connection, removedId));
    }

    final previousEntries =
        state?.entriesByHost ?? const <String, MultiHostSidebarEntry>{};
    final nextEntries = <String, MultiHostSidebarEntry>{};
    for (final host in catalog.hosts) {
      final prev = previousEntries[host.id];
      final willOpenLive =
          host.isInteractive && !_hostSidebars.containsKey(host.id);
      final willFetchSnapshot =
          !host.isInteractive &&
          (_openingHosts.contains(host.id) ||
              _openedHostIds.contains(host.id) ||
              _hostSidebars.containsKey(host.id) ||
              forceRefresh ||
              !_reconciledSnapshotHostIds.contains(host.id) ||
              prev?.snapshot == null);
      nextEntries[host.id] = MultiHostSidebarEntry(
        host: host,
        snapshot: prev?.snapshot,
        live: _connectionAlive && host.isInteractive && (prev?.live ?? false),
        loading:
            _connectionAlive &&
            (willOpenLive ||
                willFetchSnapshot ||
                _openingHosts.contains(host.id) ||
                (prev?.loading ?? false)),
        error: prev?.error,
      );
    }
    state = MultiHostWorkspaceData(
      catalog: catalog,
      entriesByHost: nextEntries,
      online: _connectionAlive,
    );

    await Future.wait(
      catalog.hosts.map(
        (host) => _reconcileHost(host, forceRefresh: forceRefresh),
      ),
    );
  }

  Future<void> _reconcileHost(
    MobileHostDescriptor host, {
    required bool forceRefresh,
  }) async {
    if (_disposed || !ref.mounted) return;

    if (host.isInteractive) {
      _reconciledSnapshotHostIds.remove(host.id);
      final existing = _hostSidebars[host.id];
      if (existing != null) {
        if (forceRefresh) {
          await _refreshExistingSidebar(host.id, existing);
        }
        return;
      }
      if (_openingHosts.contains(host.id)) {
        return;
      }

      final epoch = _bumpHostEpoch(host.id);
      _openingHosts.add(host.id);
      _openedHostIds.add(host.id);
      _updateHostEntry(host.id, loading: true, clearError: true);
      try {
        final sidebar = await _openHostSidebar(connection, host.id);
        if (_disposed || !ref.mounted || _hostEpochs[host.id] != epoch) {
          if (!_disposed && !_desiredInteractiveHostIds.contains(host.id)) {
            unawaited(_safeCloseHostSidebar(connection, host.id));
          }
          return;
        }
        final prevSub = _hostSubscriptions.remove(host.id);
        if (prevSub != null) {
          await prevSub.cancel();
          if (_disposed || !ref.mounted || _hostEpochs[host.id] != epoch) {
            if (!_disposed && !_desiredInteractiveHostIds.contains(host.id)) {
              unawaited(_safeCloseHostSidebar(connection, host.id));
            }
            return;
          }
        }
        _hostSidebars[host.id] = sidebar;
        _hostSubscriptions[host.id] = sidebar.updates.listen(
          (snapshot) {
            if (_disposed || !ref.mounted || _hostEpochs[host.id] != epoch) {
              return;
            }
            _updateHostEntry(
              host.id,
              snapshot: snapshot,
              live: _connectionAlive,
              loading: false,
              clearError: true,
            );
            _persistHostSidebar(host.id, snapshot);
          },
          onError: (Object error) {
            if (_disposed || !ref.mounted || _hostEpochs[host.id] != epoch) {
              return;
            }
            _updateHostEntry(
              host.id,
              loading: false,
              error: _formatError(error),
            );
          },
        );
        if (sidebar.snapshot case final snapshot?) {
          _updateHostEntry(
            host.id,
            snapshot: snapshot,
            live: _connectionAlive,
            loading: false,
            clearError: true,
          );
          _persistHostSidebar(host.id, snapshot);
        } else {
          _updateHostEntry(
            host.id,
            live: _connectionAlive,
            loading: false,
            clearError: true,
          );
        }
      } catch (error) {
        if (_disposed || !ref.mounted || _hostEpochs[host.id] != epoch) return;
        _openedHostIds.remove(host.id);
        SidebarSnapshot? fallbackSnapshot = state?.entryOf(host.id)?.snapshot;
        if (fallbackSnapshot == null && cache != null) {
          fallbackSnapshot = await _safeLoadHostSidebar(cache!, host.id);
          if (_disposed || !ref.mounted || _hostEpochs[host.id] != epoch) {
            return;
          }
        }
        _updateHostEntry(
          host.id,
          snapshot: fallbackSnapshot,
          live: false,
          loading: false,
          error: _formatError(error),
        );
      } finally {
        if (_hostEpochs[host.id] == epoch) {
          _openingHosts.remove(host.id);
        }
      }
      return;
    }

    // 离线或旧版本不支持代理的主机：释放实时侧栏与远端时间线订阅，回退读取宿主快照与本地加密缓存。
    final wasOpening = _openingHosts.remove(host.id);
    final wasOpened = _openedHostIds.remove(host.id);
    final existingSidebar = _hostSidebars.remove(host.id);
    final existingSub = _hostSubscriptions.remove(host.id);
    if (existingSub != null) {
      unawaited(existingSub.cancel());
    }

    final shouldFetchSnapshot =
        wasOpening ||
        wasOpened ||
        existingSidebar != null ||
        forceRefresh ||
        !_reconciledSnapshotHostIds.contains(host.id) ||
        state?.entryOf(host.id)?.snapshot == null;

    // 仅在释放实时订阅前递增一次 epoch，避免 await 期间主机迅速重连时被第二次递增破坏新 epoch。
    final epoch = _bumpHostEpoch(host.id);
    if (shouldFetchSnapshot) {
      _updateHostEntry(host.id, live: false, loading: true);
    }

    if (wasOpening || wasOpened || existingSidebar != null) {
      await _safeCloseHostSidebar(connection, host.id);
      if (_disposed || !ref.mounted || _hostEpochs[host.id] != epoch) return;
      if (!host.isLocal) {
        await _safeCloseHostTimeline(connection, host.id);
        if (_disposed || !ref.mounted || _hostEpochs[host.id] != epoch) return;
      }
    }

    if (!shouldFetchSnapshot || _disposed || !ref.mounted) {
      if (!_disposed &&
          ref.mounted &&
          _hostEpochs[host.id] == epoch &&
          state?.entryOf(host.id)?.loading == true) {
        _updateHostEntry(host.id, live: false, loading: false);
      }
      return;
    }

    _reconciledSnapshotHostIds.add(host.id);

    SidebarSnapshot? resolved;
    try {
      final serverSnapshot = await connection.hosts.snapshot(host.id);
      if (_disposed || !ref.mounted || _hostEpochs[host.id] != epoch) return;
      final hasServerData =
          serverSnapshot.projects.isNotEmpty ||
          serverSnapshot.threads.isNotEmpty ||
          serverSnapshot.syncedAt != null;
      if (hasServerData) {
        resolved = serverSnapshot.toSidebarSnapshot();
        _persistHostSidebar(host.id, resolved);
      }
    } catch (_) {
      // 宿主快照读取失败时静默降级至本地加密缓存或内存最近快照。
    }

    if (_disposed || !ref.mounted || _hostEpochs[host.id] != epoch) return;

    if (resolved == null) {
      final inMemory = state?.entryOf(host.id)?.snapshot;
      if (inMemory != null) {
        resolved = inMemory;
      } else if (cache case final offlineCache?) {
        resolved = await _safeLoadHostSidebar(offlineCache, host.id);
      }
    }

    if (_disposed || !ref.mounted || _hostEpochs[host.id] != epoch) return;

    _updateHostEntry(
      host.id,
      snapshot: resolved,
      live: false,
      loading: false,
      clearError: true,
    );
  }

  void _updateHostEntry(
    String hostId, {
    SidebarSnapshot? snapshot,
    bool? live,
    bool? loading,
    String? error,
    bool clearError = false,
  }) {
    final current = state;
    if (current == null || _disposed || !ref.mounted) return;
    final host = current.hostOf(hostId);
    if (host == null) return;
    final prev = current.entryOf(hostId);
    final updatedEntry =
        (prev ?? MultiHostSidebarEntry(host: host, snapshot: null, live: false))
            .copyWith(
              host: host,
              snapshot: snapshot,
              live: live,
              loading: loading,
              error: error,
              clearError: clearError,
            );
    state = current.copyWith(
      entriesByHost: {...current.entriesByHost, hostId: updatedEntry},
    );
  }

  void _persistHostSidebar(String hostId, SidebarSnapshot snapshot) {
    final offlineCache = cache;
    if (offlineCache == null || !_connectionAlive) return;
    unawaited(_safeSaveHostSidebar(offlineCache, hostId, snapshot));
  }

  void _handleConnectionDone() {
    _connectionAlive = false;
    if (_disposed || !ref.mounted) return;
    if (state case final current?) {
      state = current.asOffline();
    } else {
      state = MultiHostWorkspaceData(
        catalog: _singleHostCatalog(),
        entriesByHost: const {},
        online: false,
      );
    }
  }

  void _failed(Object error) {
    if (_disposed || !ref.mounted) return;
    final message = _formatError(error);
    if (state case final current?) {
      state = current.copyWith(error: message);
    } else {
      final catalog = _singleHostCatalog();
      state = MultiHostWorkspaceData(
        catalog: catalog,
        entriesByHost: {
          localHostId: MultiHostSidebarEntry(
            host: catalog.hosts.first,
            snapshot: null,
            live: false,
            error: message,
          ),
        },
        online: _connectionAlive,
        error: message,
      );
    }
  }

  String _formatError(Object error) => switch (error) {
    MobileRpcFailure(:final problem) => problem.message,
    ConnectionFailure(code: 'update-desktop') => '请更新电脑上的 Pigcode 后查看会话。',
    _ => '暂时无法读取电脑上的会话。',
  };

  void _dispose() {
    _disposed = true;
    unawaited(_hostsSubscription?.cancel());
    _hostsSubscription = null;
    for (final subscription in _hostSubscriptions.values) {
      unawaited(subscription.cancel());
    }
    _hostSubscriptions.clear();
    _hostSidebars.clear();
    _openingHosts.clear();
    _openedHostIds.clear();
    _desiredInteractiveHostIds.clear();
    _reconciledSnapshotHostIds.clear();
    _hostEpochs.clear();
  }
}

Future<MobileSidebar> _openHostSidebar(
  MobileConnection connection,
  String hostId,
) {
  try {
    return connection.forHost(hostId).openSidebar();
  } on NoSuchMethodError {
    if (hostId == localHostId) {
      return connection.openSidebar();
    }
    rethrow;
  }
}

Future<void> _safeCloseHostSidebar(
  MobileConnection connection,
  String hostId,
) async {
  try {
    await connection.forHost(hostId).closeSidebar();
  } on NoSuchMethodError {
    // 旧版测试桩无 forHost / closeSidebar。
  } on ConnectionFailure {
    // 连接已断开时忽略关闭错误。
  } catch (_) {}
}

Future<void> _safeCloseHostTimeline(
  MobileConnection connection,
  String hostId,
) async {
  try {
    await connection.forHost(hostId).closeTimeline();
  } on NoSuchMethodError {
    // 旧版测试桩无 forHost / closeTimeline。
  } on ConnectionFailure {
    // 连接已断开时忽略关闭错误。
  } catch (_) {}
}

Future<void> _safeDisposeHost(
  MobileConnection connection,
  String hostId,
) async {
  try {
    await connection.disposeHost(hostId);
  } on NoSuchMethodError {
    // 旧版测试桩无 disposeHost。
  } on ConnectionFailure {
    // 连接已断开时忽略清理错误。
  } catch (_) {}
}

Future<MobileHostCatalog?> _safeLoadHostCatalog(
  ComputerOfflineCache cache,
) async {
  try {
    return await cache.loadHostCatalog();
  } on NoSuchMethodError {
    return null;
  } catch (_) {
    return null;
  }
}

Future<void> _safeSaveHostCatalog(
  ComputerOfflineCache cache,
  MobileHostCatalog catalog,
) async {
  try {
    await cache.saveHostCatalog(catalog);
  } on NoSuchMethodError {
    // 旧版缓存桩未实现多主机目录持久化。
  } catch (_) {}
}

Future<SidebarSnapshot?> _safeLoadHostSidebar(
  ComputerOfflineCache cache,
  String hostId,
) async {
  try {
    return await cache.loadHostSidebar(hostId);
  } on NoSuchMethodError {
    if (hostId == localHostId) {
      try {
        return await cache.readSidebar();
      } catch (_) {
        return null;
      }
    }
    return null;
  } catch (_) {
    return null;
  }
}

Future<void> _safeSaveHostSidebar(
  ComputerOfflineCache cache,
  String hostId,
  SidebarSnapshot snapshot,
) async {
  try {
    await cache.saveHostSidebar(hostId, snapshot);
  } on NoSuchMethodError {
    if (hostId == localHostId) {
      try {
        await cache.saveSidebar(snapshot);
      } catch (_) {}
    }
  } catch (_) {}
}
