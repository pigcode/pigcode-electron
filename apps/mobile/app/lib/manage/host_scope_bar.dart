import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:pigcode_client/pigcode_client.dart';

import '../logical_projects.dart';
import '../multi_host_workspace.dart';
import '../sidebar_host_widgets.dart';
import '../theme_colors.dart';
import '../timeline/timeline_tokens.dart';
import 'manage_form_widgets.dart';

/// 主机管理页顶部多主机切换条：
/// - 单主机（`hosts.length <= 1`）零渲染，保持原有界面零噪声；
/// - 多主机模式下展示带主机识别色点、主机名与离线/需更新弱状态的横向可滚动胶囊条。
class HostScopeBar extends StatelessWidget {
  const HostScopeBar({
    super.key,
    required this.hosts,
    required this.selectedHostId,
    required this.onSelected,
  });

  static const barKey = ValueKey('manage-host-scope-bar');
  static ValueKey<String> chipKey(String hostId) =>
      ValueKey('manage-host-chip-$hostId');

  final List<MobileHostDescriptor> hosts;
  final String selectedHostId;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    if (hosts.length <= 1) return const SizedBox.shrink();

    final brightness = Theme.of(context).brightness;
    final colors = brightness == Brightness.dark ? pigcodeDark : pigcodeLight;

    return DecoratedBox(
      key: barKey,
      decoration: BoxDecoration(
        color: colors.background,
        border: Border(bottom: BorderSide(color: colors.divider)),
      ),
      child: SizedBox(
        width: double.infinity,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            spacing: 8,
            children: [
              for (final host in hosts)
                _HostScopeChip(
                  host: host,
                  selected: host.id == selectedHostId,
                  brightness: brightness,
                  onTap: () => onSelected(host.id),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HostScopeChip extends StatelessWidget {
  const _HostScopeChip({
    required this.host,
    required this.selected,
    required this.brightness,
    required this.onTap,
  });

  final MobileHostDescriptor host;
  final bool selected;
  final Brightness brightness;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = brightness == Brightness.dark ? pigcodeDark : pigcodeLight;
    final interactive = host.isInteractive;
    final dotBrightness = selected
        ? (brightness == Brightness.dark ? Brightness.light : Brightness.dark)
        : brightness;
    final rawDot = hostBadgeDisplayColor(host.badgeColor, dotBrightness);
    final dotColor = interactive ? rawDot : rawDot.withValues(alpha: 0.45);
    final suffix = interactive ? null : hostStatusLabel(host);

    return Semantics(
      button: true,
      selected: selected,
      excludeSemantics: true,
      label: suffix == null ? host.name : '${host.name}（$suffix）',
      child: Material(
        key: HostScopeBar.chipKey(host.id),
        color: selected ? colors.primary : colors.surface,
        shape: StadiumBorder(
          side: BorderSide(color: selected ? colors.primary : colors.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox.square(
                  dimension: 7,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: dotColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 140),
                  child: Text(
                    host.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TimelineType.smallStyle(
                      selected
                          ? colors.onPrimary
                          : (interactive ? colors.foreground : colors.muted),
                      weight: selected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
                if (suffix != null) ...[
                  const SizedBox(width: 5),
                  Text(
                    suffix,
                    style: TimelineType.microStyle(
                      selected
                          ? colors.onPrimary.withValues(alpha: 0.78)
                          : colors.muted,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 当管理页切换到离线、授权失效或版本过旧不支持多主机代理的远程主机时展示的提示卡。
class HostUnavailableNoticeCard extends StatelessWidget {
  const HostUnavailableNoticeCard({super.key, required this.host});

  static const cardKey = ValueKey('manage-host-unavailable-card');

  final MobileHostDescriptor host;

  bool get _needsUpdate =>
      (host.status.isOnline && !host.proxySupported) ||
      host.status == MobileHostStatus.incompatible;

  String get _title {
    if (_needsUpdate) {
      return '需更新远程主机「${host.name}」';
    }
    return switch (host.status) {
      MobileHostStatus.connecting => '正在连接主机「${host.name}」',
      MobileHostStatus.revoked => '主机「${host.name}」授权已撤销',
      MobileHostStatus.authFailed => '主机「${host.name}」认证失败',
      _ => '主机「${host.name}」当前离线',
    };
  }

  String get _subtitle {
    if (host.status.isOnline && !host.proxySupported) {
      return '请先将该主机上的 Pigcode 更新至支持多主机代理的版本。';
    }
    return switch (host.status) {
      MobileHostStatus.connecting => '正在建立连接，连接恢复后将自动刷新。',
      MobileHostStatus.revoked => '桌面端对此主机的授权已撤销',
      MobileHostStatus.authFailed => '主机身份验证失败',
      MobileHostStatus.incompatible => '主机协议版本不兼容，请更新该主机上的 Pigcode',
      _ => '请确认这台主机在线且已连接到桌面端后重试。',
    };
  }

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final colors = brightness == Brightness.dark ? pigcodeDark : pigcodeLight;

    final IconData iconData;
    final Color iconColor;
    if (_needsUpdate) {
      iconData = Icons.system_update_alt_rounded;
      iconColor = colors.attention;
    } else if (host.status == MobileHostStatus.revoked ||
        host.status == MobileHostStatus.authFailed) {
      iconData = Icons.gpp_bad_outlined;
      iconColor = colors.error;
    } else if (host.status == MobileHostStatus.connecting) {
      iconData = Icons.sync_rounded;
      iconColor = colors.running;
    } else {
      iconData = Icons.cloud_off_rounded;
      iconColor = colors.muted;
    }

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: ManageSurfaceCard(
            key: cardKey,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
            children: [
              Icon(iconData, size: 32, color: iconColor),
              const SizedBox(height: 12),
              Text(
                _title,
                textAlign: TextAlign.center,
                style: TimelineType.contentStyle(
                  colors.foreground,
                  weight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _subtitle,
                textAlign: TextAlign.center,
                style: TimelineType.metaStyle(colors.muted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 统一管理四大主机管理页的多主机目录监听、目标主机切换与 [HostScopedConnection] 派生，
/// 同时通过 [runWithPinnedHostConnection] 向二级页面（目录选择器、Worktree、编辑器、运行记录、插件详情）
/// 提供锁定在打开时 `hostId` 的实时连接监听。
class HostScopeConnectionBridge extends ChangeNotifier {
  HostScopeConnectionBridge({
    required this._connectionListenable,
    this._hostsListenable,
    String initialHostId = localHostId,
  }) : _selectedHostId = initialHostId.isEmpty ? localHostId : initialHostId {
    _rootConnection = _connectionListenable.value;
    _rememberHosts(_hostsListenable?.value);
    _connectionListenable.addListener(_onConnectionListenableChanged);
    _hostsListenable?.addListener(_onHostsListenableChanged);
    _syncCatalogSubscription();
    _reconcileSelectedHost();
    _syncScopedConnection();
  }

  ValueListenable<MobileConnection?> _connectionListenable;
  ValueListenable<MobileHostCatalog?>? _hostsListenable;
  String _selectedHostId;
  MobileConnection? _rootConnection;
  MobileHostCatalog? _fetchedCatalog;
  StreamSubscription<MobileHostCatalog>? _hostsSub;
  MobileConnection? _hostsSubOwner;
  int _catalogSeq = 0;
  MobileConnection? _scopedOwner;
  final Map<String, HostScopedConnection> _scopedCache = {};
  final Map<String, MobileHostDescriptor> _knownHosts = {};
  final Set<VoidCallback> _disposeHooks = {};
  MobileConnection? _scopedConnection;
  bool _disposed = false;

  String get selectedHostId => _selectedHostId;

  MobileConnection? get rootConnection => _rootConnection;

  /// 桌面宿主自身连接已断开（区别于某台远端主机离线）。
  bool get isRootOffline => _rootConnection == null;

  MobileHostCatalog? get catalog => _hostsListenable?.value ?? _fetchedCatalog;

  List<MobileHostDescriptor> get hosts =>
      catalog?.hosts ?? const <MobileHostDescriptor>[];

  bool get isMultiHost => hosts.length > 1;

  MobileHostDescriptor? get selectedHost => catalog?.hostById(_selectedHostId);

  /// 当桌面宿主在线但所选主机离线、不兼容或版本过旧时返回不可用主机描述。
  MobileHostDescriptor? get unavailableHost {
    if (isRootOffline) return null;
    final host = selectedHost;
    if (host != null) {
      return host.isInteractive ? null : host;
    }
    return null;
  }

  MobileConnection? get scopedConnection => _scopedConnection;

  /// 为二级页面或底部抽屉提供锁定在打开时 `hostId` 的实时连接监听：
  /// - 即使父管理页在远端主机被移除后自动回退到 `localHostId`，二级页面也不会静默改绑到本地主机，
  ///   而是立即收到 `null` 连接进入只读/禁用态，防止误写入本地主机；
  /// - 若锁定的远端主机仍在目录中且短暂离线后重连，连接可平滑恢复；
  /// - 二级页面关闭时安全解除监听并释放临时 [ValueNotifier]。
  Future<T> runWithPinnedHostConnection<T>(
    Future<T> Function(ValueListenable<MobileConnection?> connectionListenable)
    action, {
    String? hostId,
  }) async {
    final pinnedHostId = (hostId == null || hostId.isEmpty)
        ? _selectedHostId
        : hostId;
    final pinnedNotifier = ValueNotifier<MobileConnection?>(
      _disposed ? null : _resolveConnectionForHost(pinnedHostId),
    );
    void sync() {
      final next = _disposed ? null : _resolveConnectionForHost(pinnedHostId);
      if (!identical(pinnedNotifier.value, next)) {
        pinnedNotifier.value = next;
      }
    }

    void onBridgeDisposed() {
      if (pinnedNotifier.value != null) {
        pinnedNotifier.value = null;
      }
    }

    if (!_disposed) {
      addListener(sync);
      _disposeHooks.add(onBridgeDisposed);
    }
    try {
      return await action(pinnedNotifier);
    } finally {
      _disposeHooks.remove(onBridgeDisposed);
      if (!_disposed) {
        removeListener(sync);
      }
      pinnedNotifier.dispose();
    }
  }

  String? displayHostName({String? fallback}) {
    if (isMultiHost) {
      return selectedHost?.name ??
          _knownHosts[_selectedHostId]?.name ??
          fallback ??
          _rootConnection?.computerName;
    }
    return fallback;
  }

  void selectHost(String hostId) {
    if (_disposed) return;
    final next = hostId.isEmpty ? localHostId : hostId;
    if (_selectedHostId == next) return;
    _selectedHostId = next;
    _syncScopedConnection();
    notifyListeners();
  }

  void updateSources({
    required ValueListenable<MobileConnection?> connectionListenable,
    required ValueListenable<MobileHostCatalog?>? hostsListenable,
  }) {
    if (_disposed) return;
    var changed = false;
    if (_connectionListenable != connectionListenable) {
      _connectionListenable.removeListener(_onConnectionListenableChanged);
      _connectionListenable = connectionListenable;
      _connectionListenable.addListener(_onConnectionListenableChanged);
      _rootConnection = _connectionListenable.value;
      changed = true;
    }
    if (_hostsListenable != hostsListenable) {
      _hostsListenable?.removeListener(_onHostsListenableChanged);
      _hostsListenable = hostsListenable;
      _hostsListenable?.addListener(_onHostsListenableChanged);
      _rememberHosts(_hostsListenable?.value);
      changed = true;
    }
    if (!changed) return;
    _syncCatalogSubscription();
    _reconcileSelectedHost();
    _syncScopedConnection();
    notifyListeners();
  }

  void _onConnectionListenableChanged() {
    if (_disposed) return;
    _rootConnection = _connectionListenable.value;
    _syncCatalogSubscription();
    _reconcileSelectedHost();
    _syncScopedConnection();
    notifyListeners();
  }

  void _onHostsListenableChanged() {
    if (_disposed) return;
    _rememberHosts(_hostsListenable?.value);
    _reconcileSelectedHost();
    _syncScopedConnection();
    notifyListeners();
  }

  /// 当所选远端主机已从目录中移除时自动回退至本地主机（或目录首个主机），
  /// 防止多主机退化为单主机后隐藏 [HostScopeBar] 导致页面死锁在不可用提示页。
  void _reconcileSelectedHost() {
    final currentCatalog = catalog;
    if (currentCatalog == null || currentCatalog.hosts.isEmpty) return;
    if (_selectedHostId == localHostId) return;
    if (currentCatalog.hostById(_selectedHostId) != null) return;
    final hasLocal = currentCatalog.hostById(localHostId) != null;
    _selectedHostId = hasLocal ? localHostId : currentCatalog.hosts.first.id;
  }

  void _rememberHosts(MobileHostCatalog? nextCatalog) {
    if (nextCatalog == null) return;
    for (final host in nextCatalog.hosts) {
      _knownHosts[host.id] = host;
    }
  }

  void _detachCatalogSubscription() {
    _catalogSeq++;
    _hostsSubOwner = null;
    final sub = _hostsSub;
    _hostsSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
  }

  void _syncCatalogSubscription() {
    if (_hostsListenable != null) {
      _detachCatalogSubscription();
      _fetchedCatalog = null;
      return;
    }
    final conn = _rootConnection;
    if (conn == null || !connectionSupportsHostProxy(conn)) {
      _detachCatalogSubscription();
      if (conn != null) {
        _fetchedCatalog = null;
      }
      return;
    }
    if (identical(_hostsSubOwner, conn)) return;
    _detachCatalogSubscription();
    _hostsSubOwner = conn;

    MobileHostsClient client;
    try {
      client = conn.hosts;
    } on NoSuchMethodError {
      return;
    }

    if (client.latest case final latest?) {
      _fetchedCatalog = latest;
      _rememberHosts(latest);
      _reconcileSelectedHost();
    }

    _hostsSub = client.updates.listen((updated) {
      if (_disposed || !identical(_hostsSubOwner, conn)) return;
      _fetchedCatalog = updated;
      _rememberHosts(updated);
      _reconcileSelectedHost();
      _syncScopedConnection();
      notifyListeners();
    }, onError: (Object _) {});

    unawaited(client.subscribe().catchError((Object _) {}));

    final seq = ++_catalogSeq;
    unawaited(
      client
          .list()
          .then((listed) {
            if (_disposed ||
                seq != _catalogSeq ||
                !identical(_hostsSubOwner, conn)) {
              return;
            }
            _fetchedCatalog = listed;
            _rememberHosts(listed);
            _reconcileSelectedHost();
            _syncScopedConnection();
            notifyListeners();
          })
          .catchError((Object _) {}),
    );
  }

  MobileConnection? _resolveConnectionForHost(String hostId) {
    final root = _rootConnection;
    if (root == null) return null;
    final currentCatalog = catalog;
    if (hostId == localHostId) {
      final localHost = currentCatalog?.hostById(localHostId);
      if (localHost != null && !localHost.isInteractive) return null;
      return root;
    }
    final host = currentCatalog?.hostById(hostId);
    if (currentCatalog != null) {
      if (host == null || !host.isInteractive) return null;
    } else if (_knownHosts.isNotEmpty) {
      return null;
    }
    if (!identical(_scopedOwner, root)) {
      _scopedCache.clear();
      _scopedOwner = root;
    }
    final existing = _scopedCache[hostId];
    if (existing != null && !existing.scope.isDisposed) {
      return existing;
    }
    final scope = hostScopeFor(root, hostId);
    if (scope == null) return null;
    final wrapped = HostScopedConnection(
      parent: root,
      scope: scope,
      host: host,
    );
    _scopedCache[hostId] = wrapped;
    return wrapped;
  }

  void _syncScopedConnection() {
    _scopedConnection = _resolveConnectionForHost(_selectedHostId);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final hook in List<VoidCallback>.of(_disposeHooks)) {
      hook();
    }
    _disposeHooks.clear();
    _connectionListenable.removeListener(_onConnectionListenableChanged);
    _hostsListenable?.removeListener(_onHostsListenableChanged);
    _detachCatalogSubscription();
    _scopedCache.clear();
    _scopedConnection = null;
    super.dispose();
  }
}
