import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_transport/pigcode_transport.dart';

import 'app_theme.dart';
import 'host_scoped_id.dart';
import 'logical_projects.dart';
import 'manage/agent_manage_screen.dart';
import 'manage/manage_utils.dart';
import 'manage/plugin_manage_screen.dart';
import 'manage/project_directory_picker_screen.dart';
import 'manage/project_manage_screen.dart';
import 'manage/project_worktrees.dart';
import 'manage/schedule_manage_screen.dart';
import 'manage/settings_hub_screen.dart';
import 'mobile_glass.dart';
import 'mobile_reminders.dart';
import 'mobile_sheet.dart';
import 'mobile_status_dot.dart';
import 'mobile_surfaces.dart';
import 'multi_computer_summary.dart';
import 'multi_host_workspace.dart';
import 'new_thread_draft.dart';
import 'new_thread_draft_state.dart';
import 'offline_cache.dart';
import 'preview/preview_tab.dart';
import 'preview/preview_webview_screen.dart';
import 'share/share_receiver.dart';
import 'sidebar_host_widgets.dart';
import 'sidebar_menu.dart';
import 'terminal/mobile_terminal_screen.dart';
import 'theme_colors.dart';
import 'thread_status.dart';
import 'timeline/timeline_tokens.dart';
import 'timeline_pane.dart';
import 'workbench/mobile_workbench_screen.dart';
import 'workbench/workbench_utils.dart';
import 'workspace_icon.dart';

/// 顶栏状态胶囊宽度紧凑（上限 118px），把完整提示句压缩成 4~6 字短标签，
/// 避免出现“连不上中继，请...”这类半句截断；完整文案仍保留在会话详情与电脑列表中。
@visibleForTesting
String compactConnectionBadgeLabel(String? connectionLabel) {
  final head = connectionLabel?.split(' · ').first.trim();
  if (head == null || head.isEmpty) return '电脑连接已断开';
  return switch (head) {
    '正在连接电脑…' => '连接中…',
    '正在重新连接电脑…' => '重连中…',
    '电脑上的 Pigcode 已退出' => '电脑已退出',
    '电脑上的 Pigcode 正在重启' => '电脑重启中',
    '连不上中继，请检查网络。' => '连不上中继',
    '这台电脑未连接中继。' => '电脑离线',
    '中继拒绝了访问令牌，请重新扫码。' => '令牌失效',
    '电脑或设备身份验证失败，请检查配对。' => '配对失效',
    '电脑的手机连接已满，请稍后重试。' => '连接已满',
    '请更新 Pigcode 手机端后重新连接。' => '需更新手机端',
    '请更新这台电脑上的 Pigcode 后重新连接。' => '需更新电脑端',
    '连接协议不兼容，请检查两端和中继的版本。' => '版本不兼容',
    '连接已关闭。请确认电脑上的配对未取消。' => '连接已断开',
    '电脑连接已断开' => '电脑连接已断开',
    '正在恢复会话…' => '恢复中…',
    _ => head.split(RegExp(r'[，。]')).first.trim(),
  };
}

typedef OpenThreadRequest = ({
  int id,
  String threadId,
  String? title,
  String? projectId,
});

class MobileWorkspace extends ConsumerStatefulWidget {
  const MobileWorkspace({
    super.key,
    required this.connection,
    required this.connected,
    required this.connectionLabel,
    required this.reconnect,
    required this.onComputers,
    this.onSettings,
    this.computer,
    this.deviceId,
    this.cache,
    this.openReminder,
    this.openShareTarget,
    this.openThreadRequest,
    this.openDraftTransfer,
    this.liveShare,
    this.initialThreadRef,
    this.initialThreadId,
    this.onVisibleThread,
    this.onVisibleThreadScoped,
    this.onActiveTargetChanged,
    this.onActiveHostChanged,
    this.onSidebarChanged,
    this.openExternalUrl,
    this.previewWebViewBuilder,
    this.presented = true,
    this.initialMenuOpen = false,
    this.otherComputersUrgentCount = 0,
    this.computers = const [],
    this.selectedComputerKey,
    this.onSelectComputer,
    this.onSelectDraftHost,
    this.connectWorktreeHost,
    this.onScanPair,
  });

  final MobileConnection? connection;
  final ComputerProfile? computer;
  final String? deviceId;
  final ComputerOfflineCache? cache;
  final MobileReminder? openReminder;
  final ShareNavigationRequest? openShareTarget;
  final OpenThreadRequest? openThreadRequest;
  final DraftHostTransfer? openDraftTransfer;
  final LiveShareInjection? liveShare;
  final HostScopedId? initialThreadRef;
  final String? initialThreadId;
  final ValueChanged<String?>? onVisibleThread;
  final ValueChanged<HostScopedId?>? onVisibleThreadScoped;
  final ValueChanged<({String? threadId, bool draftOpen})>?
  onActiveTargetChanged;
  final ValueChanged<({MobileHostDescriptor? host, MobileHostScope? scope})>?
  onActiveHostChanged;
  final ValueChanged<SidebarSnapshot?>? onSidebarChanged;
  final ExternalUrlOpener? openExternalUrl;
  final PreviewWebViewBuilder? previewWebViewBuilder;
  final bool presented;
  final bool initialMenuOpen;
  final bool connected;
  final String connectionLabel;
  final VoidCallback reconnect;
  final VoidCallback onComputers;
  final VoidCallback? onSettings;
  final int otherComputersUrgentCount;
  final List<ComputerSummaryEntry> computers;
  final String? selectedComputerKey;
  final ValueChanged<ComputerProfile>? onSelectComputer;
  final void Function(ComputerProfile, DraftHostTransfer)? onSelectDraftHost;
  final Future<MobileConnection> Function(ComputerProfile)? connectWorktreeHost;
  final VoidCallback? onScanPair;

  @override
  ConsumerState<MobileWorkspace> createState() => _MobileWorkspaceState();
}

class _MobileWorkspaceState extends ConsumerState<MobileWorkspace> {
  MultiHostWorkspaceData? _lastMultiHost;
  MobileHostCatalog? _latestLiveCatalog;
  MobileConnection? _latestLiveCatalogOwner;
  SidebarSnapshot? _reportedSidebar;
  final Map<String, List<String>> _timelinePreviewUrls = {};
  final Map<String, HostScopedConnection> _scopedConnections = {};
  final Set<VoidCallback> _hostScopedSyncCallbacks = {};
  MobileConnection? _scopedConnectionOwner;
  late final ValueNotifier<MobileConnection?> _connectionNotifier =
      ValueNotifier<MobileConnection?>(
        widget.connected ? widget.connection : null,
      );
  late final ValueNotifier<MobileHostCatalog?> _hostsNotifier =
      ValueNotifier<MobileHostCatalog?>(null);
  bool _loadingCache = false;
  int _openThreadSeq = 0;
  OpenThreadRequest? _pendingOpenThread;
  HostScopedId? _selectedThreadRef;
  ({MobileHostDescriptor? host, MobileHostScope? scope})? _reportedActiveHost;

  SidebarSnapshot? get _lastSidebar => _lastMultiHost?.localSnapshot;

  void _syncConnectionNotifier(MobileConnection? next) {
    if (identical(_connectionNotifier.value, next)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !identical(_connectionNotifier.value, next)) {
        _connectionNotifier.value = next;
      }
    });
  }

  void _syncHostsNotifier(MobileHostCatalog? next) {
    if (_hostsNotifier.value == next) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final latest = _latestLiveCatalog ?? _lastMultiHost?.catalog;
      if (_hostsNotifier.value != latest) {
        _hostsNotifier.value = latest;
      }
    });
  }

  void _syncHostScopedScreensNow() {
    if (!mounted || _hostScopedSyncCallbacks.isEmpty) return;
    for (final callback in List<VoidCallback>.of(_hostScopedSyncCallbacks)) {
      callback();
    }
  }

  void _scheduleSyncHostScopedScreens() {
    if (_hostScopedSyncCallbacks.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncHostScopedScreensNow();
    });
  }

  /// 为指定 `hostId` 打开依赖实时连接流的子页面（工作台、终端、Worktree、绑定目录等）：
  /// - 本地主机直接复用 `_connectionNotifier`；
  /// - 远端主机派生受控的 `ValueNotifier<MobileConnection?>`，同时追踪宿主断连重连
  ///   与远端主机在线/离线状态变化，关闭时安全解除监听并释放。
  Future<void> _openHostScopedScreen(
    String hostId,
    Future<void> Function(ValueListenable<MobileConnection?> scopedNotifier)
    open,
  ) async {
    if (hostId == localHostId) {
      await open(_connectionNotifier);
      return;
    }
    MobileConnection? resolve() {
      final liveConn = _connectionNotifier.value;
      if (liveConn == null) return null;
      final catalog = identical(_latestLiveCatalogOwner, liveConn)
          ? _latestLiveCatalog
          : null;
      if (catalog == null) {
        if (_lastMultiHost != null || liveConn.supportsHostProxy) {
          return null;
        }
        return _connectionForHost(liveConn, hostId, null);
      }
      final host = catalog.hosts.where((item) => item.id == hostId).firstOrNull;
      if (host == null || !host.isInteractive) return null;
      return _connectionForHost(liveConn, hostId, host);
    }

    final scopedNotifier = ValueNotifier<MobileConnection?>(resolve());
    void syncScopedConnection() {
      final next = resolve();
      if (!identical(scopedNotifier.value, next)) {
        scopedNotifier.value = next;
      }
    }

    _connectionNotifier.addListener(syncScopedConnection);
    _hostScopedSyncCallbacks.add(syncScopedConnection);
    try {
      await open(scopedNotifier);
    } finally {
      _hostScopedSyncCallbacks.remove(syncScopedConnection);
      if (mounted) {
        _connectionNotifier.removeListener(syncScopedConnection);
      }
      scopedNotifier.dispose();
    }
  }

  MobileConnection? _connectionForHost(
    MobileConnection? connection,
    String hostId,
    MobileHostDescriptor? host,
  ) {
    if (connection == null) return null;
    if (hostId == localHostId) return connection;
    if (!identical(_scopedConnectionOwner, connection)) {
      _scopedConnections.clear();
      _scopedConnectionOwner = connection;
    }
    final existing = _scopedConnections[hostId];
    if (existing != null && !existing.scope.isDisposed) {
      return existing;
    }
    final scope = hostScopeFor(connection, hostId);
    if (scope == null) return null;
    final wrapped = HostScopedConnection(
      parent: connection,
      scope: scope,
      host: host,
    );
    _scopedConnections[hostId] = wrapped;
    return wrapped;
  }

  void _reportActiveHostIfChanged(
    MobileConnection? connection,
    MultiHostWorkspaceData? multiHost,
  ) {
    if (widget.onActiveHostChanged == null) return;
    final hostId = _selectedThreadRef?.hostId ?? localHostId;
    final next = (
      host: multiHost?.hostOf(hostId),
      scope: hostScopeFor(connection, hostId),
    );
    if (_reportedActiveHost?.host == next.host &&
        identical(_reportedActiveHost?.scope, next.scope)) {
      return;
    }
    _reportedActiveHost = next;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _reportedActiveHost?.host == next.host &&
          identical(_reportedActiveHost?.scope, next.scope)) {
        widget.onActiveHostChanged?.call(next);
      }
    });
  }

  @override
  void dispose() {
    _hostScopedSyncCallbacks.clear();
    _scopedConnections.clear();
    _connectionNotifier.dispose();
    _hostsNotifier.dispose();
    super.dispose();
  }

  void _reportSidebarIfChanged() {
    final snapshot = _lastSidebar;
    if (identical(_reportedSidebar, snapshot) ||
        widget.onSidebarChanged == null) {
      return;
    }
    _reportedSidebar = snapshot;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(_reportedSidebar, snapshot)) {
        widget.onSidebarChanged?.call(snapshot);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _selectedThreadRef =
        widget.initialThreadRef ??
        (widget.openReminder != null
            ? reminderTargetThread(widget.openReminder!)
            : (widget.initialThreadId != null
                  ? HostScopedId.local(widget.initialThreadId!)
                  : null));
    if (widget.openThreadRequest case final req?) {
      _pendingOpenThread = (
        id: ++_openThreadSeq,
        threadId: req.threadId,
        title: req.title,
        projectId: req.projectId,
      );
    }
    _restoreSidebar();
  }

  @override
  void didUpdateWidget(covariant MobileWorkspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.connection, widget.connection)) {
      _scopedConnections.clear();
      _scopedConnectionOwner = widget.connection;
      _latestLiveCatalog = null;
      _latestLiveCatalogOwner = null;
    } else if (!widget.connected) {
      _latestLiveCatalog = null;
      _latestLiveCatalogOwner = null;
    }
    if (widget.initialThreadRef != oldWidget.initialThreadRef &&
        widget.initialThreadRef != null) {
      _selectedThreadRef = widget.initialThreadRef;
    } else if (!identical(oldWidget.openReminder, widget.openReminder) &&
        widget.openReminder != null) {
      _selectedThreadRef = reminderTargetThread(widget.openReminder!);
    }
    if (!identical(oldWidget.cache, widget.cache)) {
      _lastMultiHost = null;
      _restoreSidebar();
    }
    if (widget.openThreadRequest != null &&
        widget.openThreadRequest?.id != oldWidget.openThreadRequest?.id) {
      final req = widget.openThreadRequest!;
      _pendingOpenThread = (
        id: ++_openThreadSeq,
        threadId: req.threadId,
        title: req.title,
        projectId: req.projectId,
      );
    }
  }

  void _restoreSidebar() {
    final cache = widget.cache;
    _loadingCache = cache != null;
    if (cache == null) return;
    final fallbackName =
        widget.connection?.computerName ?? widget.computer?.name ?? '电脑';
    unawaited(
      loadCachedMultiHostWorkspace(
        cache,
        fallbackComputerName: fallbackName,
      ).catchError((Object _) => null).then((restored) {
        if (!mounted || !identical(widget.cache, cache)) return;
        setState(() {
          _lastMultiHost ??= restored;
          _loadingCache = false;
        });
      }),
    );
  }

  Future<void> _openSwitchComputerSheet(
    BuildContext context,
    String activeName,
  ) async {
    final entries = widget.computers;
    final selectedKey =
        widget.selectedComputerKey ?? widget.computer?.computerKey;
    final colors = Theme.of(context).brightness == Brightness.dark
        ? pigcodeDark
        : pigcodeLight;

    await showMobileSheet<void>(
      context,
      title: '切换电脑',
      content: (sheet) {
        final items = <Widget>[
          for (var i = 0; i < entries.length; i++) ...[
            if (i > 0) Divider(height: 1, color: colors.divider),
            Builder(
              builder: (_) {
                final entry = entries[i];
                final isSelected =
                    entry.isActive ||
                    (selectedKey != null &&
                        entry.profile.computerKey == selectedKey);
                final urgent =
                    entry.counts.attention +
                    entry.counts.error +
                    entry.counts.unread;
                final dotColor = entry.isOnline
                    ? colors.readyMark
                    : entry.isRevoked
                    ? colors.error
                    : colors.faint;
                final statusLabel = isSelected
                    ? (entry.activeConnected ? '当前 · 已连接' : '当前')
                    : entry.isOnline
                    ? '在线'
                    : entry.isRevoked
                    ? '配对已失效'
                    : '离线';
                return InkWell(
                  key: ValueKey('switch-computer-${entry.profile.computerKey}'),
                  borderRadius: BorderRadius.circular(12),
                  onTap: () {
                    Navigator.of(sheet).pop();
                    if (!isSelected) {
                      widget.onSelectComputer?.call(entry.profile);
                    } else if (!entry.activeConnected) {
                      widget.reconnect();
                    }
                  },
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 52),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          MobileStatusDot(color: dotColor),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  entry.profile.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TimelineType.contentStyle(
                                    colors.foreground,
                                    weight: isSelected
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  statusLabel,
                                  style: TimelineType.smallStyle(colors.muted),
                                ),
                              ],
                            ),
                          ),
                          if (!isSelected && urgent > 0) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: colors.attentionTint,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                urgent > 99 ? '99+' : '$urgent',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: colors.attention,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          if (isSelected)
                            Icon(
                              Icons.check_rounded,
                              size: 18,
                              color: colors.foreground,
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
          if (entries.isNotEmpty) Divider(height: 1, color: colors.divider),
          MobileSheetAction(
            glyph: WorkspaceGlyph.laptop,
            label: '全部电脑与多机汇总',
            onTap: () {
              Navigator.of(sheet).pop();
              widget.onComputers();
            },
          ),
          if (widget.onScanPair != null)
            MobileSheetAction(
              glyph: WorkspaceGlyph.plus,
              label: '扫码配对新电脑',
              dividerAbove: true,
              onTap: () {
                Navigator.of(sheet).pop();
                widget.onScanPair!();
              },
            ),
        ];
        return SliverList.list(children: items);
      },
    );
  }

  Future<void> _renameProjectOnHost(
    BuildContext viewContext, {
    required String hostId,
    required MobileProjectSummary project,
    required MobileConnection? activeConnection,
    required MobileHostDescriptor? host,
    required VoidCallback? refreshWorkspace,
  }) async {
    final targetConn = _connectionForHost(activeConnection, hostId, host);
    if (targetConn == null) return;
    final nextName = await showRenameProjectDialog(
      viewContext,
      currentName: project.name,
    );
    if (nextName == null || nextName == project.name || !viewContext.mounted) {
      return;
    }
    try {
      await targetConn.projects.rename(projectId: project.id, name: nextName);
      if (!viewContext.mounted) return;
      ScaffoldMessenger.maybeOf(
        viewContext,
      )?.showSnackBar(const SnackBar(content: Text('项目已重命名')));
      refreshWorkspace?.call();
    } catch (error) {
      if (!viewContext.mounted) return;
      ScaffoldMessenger.maybeOf(
        viewContext,
      )?.showSnackBar(SnackBar(content: Text(manageErrorMessage(error))));
    }
  }

  Future<void> _removeProjectOnHost(
    BuildContext viewContext, {
    required String hostId,
    required MobileProjectSummary project,
    required MobileConnection? activeConnection,
    required MobileHostDescriptor? host,
    required VoidCallback? refreshWorkspace,
  }) async {
    final targetConn = _connectionForHost(activeConnection, hostId, host);
    if (targetConn == null) return;
    final confirmed = await confirmRemoveProjectDialog(
      viewContext,
      projectName: project.name,
    );
    if (!confirmed || !viewContext.mounted) return;
    try {
      await targetConn.projects.remove(projectId: project.id);
      if (!viewContext.mounted) return;
      ScaffoldMessenger.maybeOf(
        viewContext,
      )?.showSnackBar(SnackBar(content: Text('已移除项目「${project.name}」')));
      refreshWorkspace?.call();
    } catch (error) {
      if (!viewContext.mounted) return;
      ScaffoldMessenger.maybeOf(
        viewContext,
      )?.showSnackBar(SnackBar(content: Text(manageErrorMessage(error))));
    }
  }

  Future<void> _manageWorktreesOnHost(
    BuildContext viewContext, {
    required String hostId,
    required MobileProjectSummary project,
    required MobileConnection? activeConnection,
    required MobileHostDescriptor? host,
    required String fallbackComputerName,
  }) async {
    final computer = widget.computer;
    _connectionNotifier.value = activeConnection;
    await _openHostScopedScreen(hostId, (scopedNotifier) {
      if (hostId != localHostId && scopedNotifier.value == null) {
        return Future<void>.value();
      }
      return showProjectWorktrees(
        viewContext,
        connectionListenable: scopedNotifier,
        projectId: project.id,
        projectName: project.name,
        computerName: hostId == localHostId
            ? fallbackComputerName
            : (host?.name ?? fallbackComputerName),
        computerKey: computer?.computerKey,
        hosts: widget.computers,
        connectHost: widget.connectWorktreeHost,
      );
    });
  }

  Future<MobileManagedProject?> _bindProjectOnHost(
    BuildContext viewContext, {
    required String hostId,
    required String projectName,
    required MobileConnection? activeConnection,
    required VoidCallback? refreshWorkspace,
  }) async {
    _connectionNotifier.value = activeConnection;
    MobileManagedProject? added;
    await _openHostScopedScreen(hostId, (scopedNotifier) async {
      if (scopedNotifier.value == null) return;
      added = await ProjectDirectoryPickerScreen.open(
        viewContext,
        connectionListenable: scopedNotifier,
        projectName: projectName,
      );
    });
    if (mounted && added != null) {
      refreshWorkspace?.call();
    }
    return added;
  }

  MultiHostWorkspaceData _mergeMultiHostPreservingLoading(
    MultiHostWorkspaceData live,
    MultiHostWorkspaceData? previous,
  ) {
    if (previous == null) return live;
    Map<String, MultiHostSidebarEntry>? merged;
    for (final entry in live.entriesByHost.entries) {
      final current = entry.value;
      if (current.loading && current.snapshot == null) {
        final prevSnapshot = previous.entryOf(entry.key)?.snapshot;
        if (prevSnapshot != null) {
          merged ??= Map<String, MultiHostSidebarEntry>.of(live.entriesByHost);
          merged[entry.key] = current.copyWith(snapshot: prevSnapshot);
        }
      }
    }
    return merged == null ? live : live.copyWith(entriesByHost: merged);
  }

  @override
  Widget build(BuildContext context) {
    final connection = widget.connection;
    final provider = connection == null
        ? null
        : multiHostWorkspaceProvider((
            connection: connection,
            cache: widget.cache,
          ));
    final data = provider == null ? null : ref.watch(provider);
    if (provider != null) {
      ref.listen(provider, (_, next) {
        if (next != null && widget.connected && next.online) {
          _latestLiveCatalog = next.catalog;
          _latestLiveCatalogOwner = connection;
          if (next.hasAnySnapshot) {
            _lastMultiHost = _mergeMultiHostPreservingLoading(
              next,
              _lastMultiHost,
            );
          }
        } else if (next == null || !next.online || !widget.connected) {
          _latestLiveCatalog = null;
          _latestLiveCatalogOwner = null;
          if (_connectionNotifier.value != null) {
            _connectionNotifier.value = null;
          }
        }
        final nextCatalog = _latestLiveCatalog ?? _lastMultiHost?.catalog;
        if (_hostsNotifier.value != nextCatalog) {
          _hostsNotifier.value = nextCatalog;
        }
        _syncHostScopedScreensNow();
      });
    }
    final connected = widget.connected && (data == null || data.online);
    if (!connected) {
      _latestLiveCatalog = null;
      _latestLiveCatalogOwner = null;
    } else if (data != null && data.online) {
      _latestLiveCatalog = data.catalog;
      _latestLiveCatalogOwner = connection;
    }
    final online = connected && data != null && data.hasAnySnapshot;
    final mergedLive = online
        ? _mergeMultiHostPreservingLoading(data, _lastMultiHost)
        : null;
    if (mergedLive != null) _lastMultiHost = mergedLive;
    final activeMultiHost =
        mergedLive ??
        _lastMultiHost?.asOffline(error: connected ? data?.error : null);
    _syncHostsNotifier(_latestLiveCatalog ?? _lastMultiHost?.catalog);
    _scheduleSyncHostScopedScreens();
    if (!widget.connected || mergedLive != null) {
      _reportSidebarIfChanged();
    }
    _reportActiveHostIfChanged(connected ? connection : null, activeMultiHost);
    final draftLink = online && connection?.supportsDraftCommands == true
        ? connection
        : null;
    final supportsWorkbench = connectionSupportsWorkbenchRead(connection);
    final supportsPreview = connectionSupportsPreviewTunnel(connection);
    final supportsTerminal = connectionSupportsTerminal(connection);
    final supportsProjectManage = connectionSupportsProjectManage(connection);
    final canOpenWorkbench = online && (supportsWorkbench || supportsPreview);
    final canOpenTerminal = online && supportsTerminal;
    final canManageProjects = online && supportsProjectManage;
    final canManageWorktrees =
        online && connectionSupportsProjectWorktrees(connection);
    _syncConnectionNotifier(connected ? connection : null);
    final computer = widget.computer;
    final computerName = connection?.computerName ?? computer?.name ?? '电脑';
    final localDrafts = computer != null && widget.deviceId != null;
    final refreshWorkspace = provider != null
        ? () => unawaited(ref.read(provider.notifier).refresh())
        : null;
    final manageWorktrees = canManageWorktrees
        ? (BuildContext viewContext, MobileProjectSummary project) =>
              _manageWorktreesOnHost(
                viewContext,
                hostId: localHostId,
                project: project,
                activeConnection: connection ?? _connectionNotifier.value,
                host: activeMultiHost?.hostOf(localHostId),
                fallbackComputerName: computerName,
              )
        : null;
    MobileSidebarCommands? resolveCommandsForHost(String hostId) {
      if (!online || connection == null) return null;
      if (activeMultiHost != null && activeMultiHost.isMultiHost) {
        final host = activeMultiHost.hostOf(hostId);
        if (host == null || !host.isInteractive) return null;
      }
      return sidebarCommandsForHost(connection, hostId);
    }

    bool isHostUnavailable(String hostId, MobileHostDescriptor? host) =>
        (hostId != localHostId &&
            activeMultiHost != null &&
            (host == null || !host.isInteractive)) ||
        (host != null && !host.isInteractive);

    bool canOpenTerminalOnHost(String hostId) {
      if (!online || connection == null) return false;
      final host = activeMultiHost?.hostOf(hostId);
      if (isHostUnavailable(hostId, host)) return false;
      final targetConn = _connectionForHost(connection, hostId, host);
      return connectionSupportsTerminal(targetConn);
    }

    bool canOpenWorkbenchOnHost(String hostId) {
      if (!online || connection == null) return false;
      final host = activeMultiHost?.hostOf(hostId);
      if (isHostUnavailable(hostId, host)) return false;
      final targetConn = _connectionForHost(connection, hostId, host);
      return connectionSupportsWorkbenchRead(targetConn) ||
          connectionSupportsPreviewTunnel(targetConn);
    }

    void openTerminalScoped(
      BuildContext viewContext,
      HostScopedId threadRef,
      MobileThreadSummary thread,
    ) {
      final active = connection;
      if (active == null) return;
      final host = activeMultiHost?.hostOf(threadRef.hostId);
      if (isHostUnavailable(threadRef.hostId, host)) return;
      _connectionNotifier.value = active;
      unawaited(
        _openHostScopedScreen(threadRef.hostId, (scopedNotifier) {
          if (scopedNotifier.value == null) return Future<void>.value();
          return MobileTerminalScreen.open(
            viewContext,
            connectionListenable: scopedNotifier,
            threadId: thread.id,
            threadTitle: thread.title,
          );
        }),
      );
    }

    void openWorkbenchScoped(
      BuildContext viewContext,
      HostScopedId threadRef,
      MobileThreadSummary thread,
    ) {
      final active = connection;
      if (active == null) return;
      final host = activeMultiHost?.hostOf(threadRef.hostId);
      if (isHostUnavailable(threadRef.hostId, host)) return;
      _connectionNotifier.value = active;
      final previewKey = threadRef.storageKey;
      final threadBusy =
          thread.status == MobileThreadStatus.running ||
          thread.status == MobileThreadStatus.queued ||
          thread.status == MobileThreadStatus.waitingApproval;
      unawaited(
        _openHostScopedScreen(threadRef.hostId, (scopedNotifier) {
          final scopedConn = scopedNotifier.value;
          if (scopedConn == null) return Future<void>.value();
          final hostSupportsWorkbench = connectionSupportsWorkbenchRead(
            scopedConn,
          );
          final hostSupportsPreview = connectionSupportsPreviewTunnel(
            scopedConn,
          );
          if (!hostSupportsWorkbench && !hostSupportsPreview) {
            return Future<void>.value();
          }
          return MobileWorkbenchScreen.open(
            viewContext,
            connection: scopedConn,
            connectionListenable: scopedNotifier,
            threadId: thread.id,
            title: thread.title,
            threadBusy: threadBusy,
            initialTab: hostSupportsWorkbench
                ? MobileWorkbenchTab.files
                : MobileWorkbenchTab.preview,
            openExternalUrl: widget.openExternalUrl,
            connectionPreviewTabBuilder: hostSupportsPreview
                ? (_, liveConnection) => PreviewTab(
                    connection: liveConnection,
                    threadId: thread.id,
                    computerKey: computer?.computerKey,
                    timelineUrls: _timelinePreviewUrls[previewKey] ?? const [],
                    timelineUrlsProvider: () =>
                        _timelinePreviewUrls[previewKey] ?? const [],
                    openExternalUrl: widget.openExternalUrl,
                    webViewBuilder: widget.previewWebViewBuilder,
                  )
                : null,
          );
        }),
      );
    }

    return WorkspaceView(
      snapshot: _lastSidebar,
      multiHost: activeMultiHost,
      initialThreadRef: widget.initialThreadRef,
      initialThreadId: widget.initialThreadId,
      online: online,
      loadingCache: _loadingCache,
      offlineDraftAvailable: localDrafts,
      connectionLabel: connected && !online
          ? data?.error ?? '正在恢复会话…'
          : widget.connectionLabel,
      computerName: computerName,
      error: connected ? data?.error : null,
      onRetry: connected
          ? (connection?.supportsSidebar == true && provider != null
                ? refreshWorkspace
                : null)
          : widget.reconnect,
      onComputers: widget.onComputers,
      onSwitchComputer:
          (widget.computers.isNotEmpty || widget.onScanPair != null)
          ? (viewContext) =>
                unawaited(_openSwitchComputerSheet(viewContext, computerName))
          : null,
      onOpenSchedules: () {
        final initialHostId = _selectedThreadRef?.hostId ?? localHostId;
        _connectionNotifier.value = connected ? connection : null;
        _hostsNotifier.value = _latestLiveCatalog ?? _lastMultiHost?.catalog;
        final initialProjects = initialHostId == localHostId
            ? (_lastSidebar?.projects ?? const <MobileProjectSummary>[])
            : (activeMultiHost?.entryOf(initialHostId)?.snapshot?.projects ??
                  const <MobileProjectSummary>[]);
        unawaited(
          ScheduleManageScreen.open(
            context,
            connectionListenable: _connectionNotifier,
            hostsListenable: _hostsNotifier,
            initialHostId: initialHostId,
            computerName: computerName,
            initialProjects: initialProjects,
            onOpenThread: (threadId) {
              if (mounted) {
                Navigator.of(context).popUntil((route) => route.isFirst);
              }
              setState(() {
                _pendingOpenThread = (
                  id: ++_openThreadSeq,
                  threadId: threadId,
                  title: null,
                  projectId: null,
                );
              });
              refreshWorkspace?.call();
            },
          ),
        );
      },
      onOpenPlugins: () {
        final initialHostId = _selectedThreadRef?.hostId ?? localHostId;
        _connectionNotifier.value = connected ? connection : null;
        _hostsNotifier.value = _latestLiveCatalog ?? _lastMultiHost?.catalog;
        unawaited(
          PluginManageScreen.open(
            context,
            connectionListenable: _connectionNotifier,
            hostsListenable: _hostsNotifier,
            initialHostId: initialHostId,
            computerName: computerName,
          ),
        );
      },
      onOpenAgents: () {
        final initialHostId = _selectedThreadRef?.hostId ?? localHostId;
        _connectionNotifier.value = connected ? connection : null;
        _hostsNotifier.value = _latestLiveCatalog ?? _lastMultiHost?.catalog;
        unawaited(
          AgentManageScreen.open(
            context,
            connectionListenable: _connectionNotifier,
            hostsListenable: _hostsNotifier,
            initialHostId: initialHostId,
            computerName: computerName,
          ),
        );
      },
      onOpenProjects: () {
        final initialHostId = _selectedThreadRef?.hostId ?? localHostId;
        _connectionNotifier.value = connected ? connection : null;
        _hostsNotifier.value = _latestLiveCatalog ?? _lastMultiHost?.catalog;
        unawaited(
          ProjectManageScreen.open(
            context,
            connectionListenable: _connectionNotifier,
            hostsListenable: _hostsNotifier,
            initialHostId: initialHostId,
            computerName: computerName,
          ),
        );
      },
      initialMenuOpen: widget.initialMenuOpen,
      initialDraftOpen: widget.openDraftTransfer != null,
      onSettings: () {
        unawaited(
          SettingsHubScreen.open(
            context,
            connectionListenable: _connectionNotifier,
            computerName: computerName,
            onOpenReminders: widget.onSettings,
            onComputers: widget.onComputers,
          ),
        );
      },
      openThreadRequest: _pendingOpenThread,
      otherComputersUrgentCount: widget.otherComputersUrgentCount,
      onAddProject: canManageProjects
          ? (viewContext) async {
              final active = connection;
              if (active == null) return;
              _connectionNotifier.value = active;
              final added = await ProjectDirectoryPickerScreen.open(
                viewContext,
                connectionListenable: _connectionNotifier,
              );
              if (added == null || !viewContext.mounted) return;
              ScaffoldMessenger.maybeOf(
                viewContext,
              )?.showSnackBar(SnackBar(content: Text('已添加项目「${added.name}」')));
              refreshWorkspace?.call();
            }
          : null,
      onRenameProject: canManageProjects
          ? (viewContext, project) => _renameProjectOnHost(
              viewContext,
              hostId: localHostId,
              project: project,
              activeConnection: connection ?? _connectionNotifier.value,
              host: activeMultiHost?.hostOf(localHostId),
              refreshWorkspace: refreshWorkspace,
            )
          : null,
      onRenameProjectOnHost: canManageProjects
          ? (viewContext, hostId, project) => _renameProjectOnHost(
              viewContext,
              hostId: hostId,
              project: project,
              activeConnection: connection ?? _connectionNotifier.value,
              host: activeMultiHost?.hostOf(hostId),
              refreshWorkspace: refreshWorkspace,
            )
          : null,
      onRemoveProject: canManageProjects
          ? (viewContext, project) => _removeProjectOnHost(
              viewContext,
              hostId: localHostId,
              project: project,
              activeConnection: connection ?? _connectionNotifier.value,
              host: activeMultiHost?.hostOf(localHostId),
              refreshWorkspace: refreshWorkspace,
            )
          : null,
      onRemoveProjectOnHost: canManageProjects
          ? (viewContext, hostId, project) => _removeProjectOnHost(
              viewContext,
              hostId: hostId,
              project: project,
              activeConnection: connection ?? _connectionNotifier.value,
              host: activeMultiHost?.hostOf(hostId),
              refreshWorkspace: refreshWorkspace,
            )
          : null,
      onManageWorktrees: manageWorktrees,
      onManageWorktreesOnHost: canManageWorktrees
          ? (viewContext, hostId, project) => _manageWorktreesOnHost(
              viewContext,
              hostId: hostId,
              project: project,
              activeConnection: connection ?? _connectionNotifier.value,
              host: activeMultiHost?.hostOf(hostId),
              fallbackComputerName: computerName,
            )
          : null,
      onOpenTerminal: canOpenTerminal
          ? (viewContext, thread) => openTerminalScoped(
              viewContext,
              HostScopedId.local(thread.id),
              thread,
            )
          : null,
      onOpenTerminalScoped: online && connection != null
          ? openTerminalScoped
          : null,
      canOpenTerminalOnHost: online && connection != null
          ? canOpenTerminalOnHost
          : null,
      onOpenWorkbench: canOpenWorkbench
          ? (viewContext, thread) => openWorkbenchScoped(
              viewContext,
              HostScopedId.local(thread.id),
              thread,
            )
          : null,
      onOpenWorkbenchScoped: online && connection != null
          ? openWorkbenchScoped
          : null,
      canOpenWorkbenchOnHost: online && connection != null
          ? canOpenWorkbenchOnHost
          : null,
      openReminder: widget.openReminder,
      openShareTarget: widget.openShareTarget,
      onVisibleThread: widget.onVisibleThread,
      onVisibleThreadScoped: widget.onVisibleThreadScoped,
      onSelectedThreadChanged: (ref) {
        if (_selectedThreadRef != ref) {
          _selectedThreadRef = ref;
          _reportActiveHostIfChanged(
            connected ? connection : null,
            activeMultiHost,
          );
        }
      },
      onActiveTargetChanged: widget.onActiveTargetChanged,
      presented: widget.presented,
      sidebarCommands: resolveCommandsForHost(localHostId),
      commandsForHost: online ? resolveCommandsForHost : null,
      scopedDraft: draftLink != null || localDrafts
          ? (
              initialHostId,
              projectId,
              fallbackProjectId,
              onAcceptedScoped,
              onProjectNameChanged,
            ) => NewThreadDraft(
              connection: draftLink,
              computerKey: computer?.computerKey,
              deviceId: widget.deviceId,
              multiHost: activeMultiHost,
              initialHostId: initialHostId,
              fallbackHostId: _selectedThreadRef?.hostId,
              projects: _lastSidebar?.projects ?? const [],
              threads: _lastSidebar?.threads ?? const [],
              online: draftLink != null,
              projectId: projectId,
              fallbackProjectId: fallbackProjectId,
              hosts: widget.computers,
              transfer: widget.openDraftTransfer,
              onSelectHost: widget.onSelectDraftHost == null
                  ? null
                  : (entry, transfer) =>
                        widget.onSelectDraftHost?.call(entry.profile, transfer),
              onManageWorktrees: manageWorktrees,
              onManageWorktreesOnHost: canManageWorktrees
                  ? (viewContext, hostId, project) => _manageWorktreesOnHost(
                      viewContext,
                      hostId: hostId,
                      project: project,
                      activeConnection: connection ?? _connectionNotifier.value,
                      host: activeMultiHost?.hostOf(hostId),
                      fallbackComputerName: computerName,
                    )
                  : null,
              onBindProject: canManageProjects
                  ? (viewContext, name) => _bindProjectOnHost(
                      viewContext,
                      hostId: localHostId,
                      projectName: name,
                      activeConnection: connection ?? _connectionNotifier.value,
                      refreshWorkspace: refreshWorkspace,
                    )
                  : null,
              onBindProjectOnHost: canManageProjects
                  ? (viewContext, hostId, name) => _bindProjectOnHost(
                      viewContext,
                      hostId: hostId,
                      projectName: name,
                      activeConnection: connection ?? _connectionNotifier.value,
                      refreshWorkspace: refreshWorkspace,
                    )
                  : null,
              onAccepted: (_) {},
              onAcceptedScoped: onAcceptedScoped,
              onProjectNameChanged: onProjectNameChanged,
              liveShare: widget.liveShare?.forNewThread == true
                  ? widget.liveShare
                  : null,
            )
          : null,
      scopedTimeline:
          (threadRef, host, thread, hostOnline, onSynced, presentation) {
            final hostConn = hostOnline
                ? _connectionForHost(connection, threadRef.hostId, host)
                : null;
            final hostSnapshot =
                activeMultiHost?.entryOf(threadRef.hostId)?.snapshot ??
                (threadRef.isLocal ? _lastSidebar : null);
            return TimelinePane(
              key: ValueKey(threadRef.storageKey),
              connection: hostConn,
              hostId: threadRef.hostId,
              hostDescriptor: host,
              threadId: thread.id,
              projectId: thread.projectId,
              projects: hostSnapshot?.projects ?? const [],
              threads: hostSnapshot?.threads ?? const [],
              online: hostOnline && hostConn != null,
              cache: widget.cache,
              computerKey: computer?.computerKey,
              onSynced: onSynced,
              onRunChangesChanged: presentation.onRunChangesChanged,
              onPreviewUrlsChanged: (urls) {
                _timelinePreviewUrls[threadRef.storageKey] = urls;
              },
              openExternalUrl: widget.openExternalUrl,
              previewWebViewBuilder: widget.previewWebViewBuilder,
              liveShare:
                  widget.liveShare != null &&
                      !widget.liveShare!.forNewThread &&
                      widget.liveShare!.threadId != null &&
                      HostScopedId.parseWireThreadId(
                            widget.liveShare!.threadId!,
                          ) ==
                          threadRef
                  ? widget.liveShare
                  : null,
              reading: (
                visible: presentation.visible,
                visit: presentation.visit,
                target: thread.readTarget,
                manualUnread: thread.manualUnread,
                unread: thread.unread,
              ),
            );
          },
    );
  }
}

class WorkspaceView extends StatefulWidget {
  const WorkspaceView({
    super.key,
    required this.snapshot,
    required this.online,
    required this.computerName,
    required this.onComputers,
    this.onSwitchComputer,
    this.onSettings,
    this.connectionLabel,
    this.error,
    this.onRetry,
    this.timeline,
    this.scopedTimeline,
    this.draft,
    this.scopedDraft,
    this.loadingCache = false,
    this.offlineDraftAvailable = false,
    this.openReminder,
    this.openShareTarget,
    this.openThreadRequest,
    this.initialThreadRef,
    this.initialThreadId,
    this.onVisibleThread,
    this.onVisibleThreadScoped,
    this.onSelectedThreadChanged,
    this.onActiveTargetChanged,
    this.presented = true,
    this.initialMenuOpen = false,
    this.initialDraftOpen = false,
    this.otherComputersUrgentCount = 0,
    this.sidebarCommands,
    this.commandsForHost,
    this.multiHost,
    this.onOpenTerminal,
    this.onOpenTerminalScoped,
    this.canOpenTerminalOnHost,
    this.onOpenWorkbench,
    this.onOpenWorkbenchScoped,
    this.canOpenWorkbenchOnHost,
    this.onOpenSchedules,
    this.onOpenPlugins,
    this.onOpenAgents,
    this.onOpenProjects,
    this.onAddProject,
    this.onRenameProject,
    this.onRenameProjectOnHost,
    this.onRemoveProject,
    this.onRemoveProjectOnHost,
    this.onManageWorktrees,
    this.onManageWorktreesOnHost,
  });

  static const drawerPanelKey = ValueKey('workspace-drawer-panel');

  final SidebarSnapshot? snapshot;
  final MultiHostWorkspaceData? multiHost;
  final bool online;
  final bool loadingCache;
  final bool offlineDraftAvailable;
  final MobileReminder? openReminder;
  final ShareNavigationRequest? openShareTarget;
  final OpenThreadRequest? openThreadRequest;
  final HostScopedId? initialThreadRef;
  final String? initialThreadId;
  final ValueChanged<String?>? onVisibleThread;
  final ValueChanged<HostScopedId?>? onVisibleThreadScoped;
  final ValueChanged<HostScopedId?>? onSelectedThreadChanged;
  final ValueChanged<({String? threadId, bool draftOpen})>?
  onActiveTargetChanged;
  final bool presented;
  final bool initialMenuOpen;
  final bool initialDraftOpen;
  final int otherComputersUrgentCount;
  final MobileSidebarCommands? sidebarCommands;
  final MobileSidebarCommands? Function(String hostId)? commandsForHost;
  final void Function(BuildContext context, MobileThreadSummary thread)?
  onOpenTerminal;
  final void Function(
    BuildContext context,
    HostScopedId threadRef,
    MobileThreadSummary thread,
  )?
  onOpenTerminalScoped;
  final bool Function(String hostId)? canOpenTerminalOnHost;
  final void Function(BuildContext context, MobileThreadSummary thread)?
  onOpenWorkbench;
  final void Function(
    BuildContext context,
    HostScopedId threadRef,
    MobileThreadSummary thread,
  )?
  onOpenWorkbenchScoped;
  final bool Function(String hostId)? canOpenWorkbenchOnHost;
  final VoidCallback? onOpenSchedules;
  final VoidCallback? onOpenPlugins;
  final VoidCallback? onOpenAgents;
  final VoidCallback? onOpenProjects;
  final Future<void> Function(BuildContext context)? onAddProject;
  final Future<void> Function(
    BuildContext context,
    MobileProjectSummary project,
  )?
  onRenameProject;
  final Future<void> Function(
    BuildContext context,
    String hostId,
    MobileProjectSummary project,
  )?
  onRenameProjectOnHost;
  final Future<void> Function(
    BuildContext context,
    MobileProjectSummary project,
  )?
  onRemoveProject;
  final Future<void> Function(
    BuildContext context,
    String hostId,
    MobileProjectSummary project,
  )?
  onRemoveProjectOnHost;
  final Future<void> Function(BuildContext, MobileProjectSummary)?
  onManageWorktrees;
  final Future<void> Function(
    BuildContext context,
    String hostId,
    MobileProjectSummary project,
  )?
  onManageWorktreesOnHost;
  final String computerName;
  final String? connectionLabel;
  final String? error;
  final VoidCallback? onRetry;
  final Widget Function(
    MobileThreadSummary thread,
    bool online,
    ValueChanged<bool> onSynced,
    ({
      bool visible,
      int visit,
      ValueChanged<RunChangesShortcut?> onRunChangesChanged,
    })
    presentation,
  )?
  timeline;
  final Widget Function(
    HostScopedId threadRef,
    MobileHostDescriptor? host,
    MobileThreadSummary thread,
    bool online,
    ValueChanged<bool> onSynced,
    ({
      bool visible,
      int visit,
      ValueChanged<RunChangesShortcut?> onRunChangesChanged,
    })
    presentation,
  )?
  scopedTimeline;
  final Widget Function(
    String? projectId,
    String? fallbackProjectId,
    ValueChanged<MobileDraftReceipt> onAccepted,
    ValueChanged<String?> onProjectNameChanged,
  )?
  draft;
  final Widget Function(
    String? hostId,
    String? projectId,
    String? fallbackProjectId,
    void Function(HostScopedId threadRef, MobileDraftReceipt receipt)
    onAcceptedScoped,
    ValueChanged<String?> onProjectNameChanged,
  )?
  scopedDraft;
  final VoidCallback onComputers;
  final ValueChanged<BuildContext>? onSwitchComputer;
  final VoidCallback? onSettings;

  @override
  State<WorkspaceView> createState() => _WorkspaceViewState();
}

enum _HeaderThreadAction { pin, read, archive }

class _WorkspaceViewState extends State<WorkspaceView>
    with SingleTickerProviderStateMixin {
  final _menuFocus = FocusNode();
  final _menuButton = FocusNode();
  late final AnimationController _drawerController;
  HostScopedId? _selectedThreadRef;
  HostScopedId? _acceptedThreadRef;
  MobileThreadSummary? _acceptedThread;
  String? _draftHostId;
  String? _draftProject;
  bool _draftOpen = false;
  bool _menuTargetOpen = false;
  bool _draggingDrawer = false;
  double _dragStartValue = 0;
  double _drawerWidth = 0;
  bool _updatingThread = false;
  HostScopedId? _reminderThreadRef;

  bool get _open => _menuTargetOpen || _drawerController.value >= 0.5;
  bool _reminderUnavailable = false;
  HostScopedId? _visibleThreadRef;
  HostScopedId? _reportedSelectedRef;
  ({String? threadId, bool draftOpen})? _reportedActiveTarget;
  HostScopedId? _syncedThreadRef;
  RunChangesShortcut? _runChanges;
  int _visit = 0;

  bool get _isMultiHost => widget.multiHost?.isMultiHost == true;

  ({HostScopedId ref, MobileHostDescriptor? host, MobileThreadSummary thread})?
  get _resolvedThread {
    final ref = _selectedThreadRef;
    if (ref == null) return null;
    if (widget.multiHost case final multiHost?) {
      final found = multiHost.findThread(
        ref,
        excludeArchived: _reminderThreadRef != null,
      );
      if (found != null) {
        return (ref: ref, host: found.host, thread: found.thread);
      }
      if (_acceptedThread != null && _acceptedThreadRef == ref) {
        return (
          ref: ref,
          host: multiHost.hostOf(ref.hostId),
          thread: _acceptedThread!,
        );
      }
      return null;
    }
    if (ref.isLocal) {
      final found = widget.snapshot?.threads
          .where(
            (item) =>
                item.id == ref.id &&
                (_reminderThreadRef == null || !item.archived),
          )
          .firstOrNull;
      if (found != null) {
        return (ref: ref, host: null, thread: found);
      }
    }
    if (_acceptedThread != null && _acceptedThreadRef == ref) {
      return (ref: ref, host: null, thread: _acceptedThread!);
    }
    return null;
  }

  MobileThreadSummary? get _thread => _resolvedThread?.thread;

  MobileHostDescriptor? get _selectedHost =>
      _resolvedThread?.host ??
      (_selectedThreadRef != null
          ? widget.multiHost?.hostOf(_selectedThreadRef!.hostId)
          : null);

  bool _isHostLoading(String hostId) {
    final multiHost = widget.multiHost;
    if (multiHost == null) return widget.snapshot == null;
    final entry = multiHost.entryOf(hostId);
    if (entry == null) return false;
    if (entry.loading) return true;
    return entry.host.isInteractive &&
        entry.snapshot == null &&
        entry.error == null;
  }

  MobileSidebarCommands? _commandsForHost(String hostId) {
    if (widget.commandsForHost case final resolve?) {
      return resolve(hostId);
    }
    return hostId == localHostId ? widget.sidebarCommands : null;
  }

  @override
  void initState() {
    super.initState();
    _draftOpen = widget.initialDraftOpen;
    _menuTargetOpen = widget.initialMenuOpen;
    _drawerController =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 320),
          value: widget.initialMenuOpen ? 1.0 : 0.0,
        )..addStatusListener((status) {
          if (mounted &&
              (status == AnimationStatus.completed ||
                  status == AnimationStatus.dismissed)) {
            setState(() {});
          }
        });
    if (widget.initialThreadRef case final ref?) {
      _selectThreadRef(ref);
    } else if (widget.initialThreadId case final id?) {
      _selectThreadRef(HostScopedId.local(id));
    }
    _openNotification(widget.openReminder);
    _applyShareTarget(widget.openShareTarget);
    _applyOpenThreadRequest(widget.openThreadRequest);
    _selectRecentIfNeeded();
  }

  @override
  void didUpdateWidget(covariant WorkspaceView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.presented && !oldWidget.presented) _visit++;
    if (!widget.online) {
      _syncedThreadRef = null;
      _runChanges = null;
    }
    if (widget.initialThreadRef != oldWidget.initialThreadRef &&
        widget.initialThreadRef != null) {
      _selectThreadRef(widget.initialThreadRef);
    }
    if (!identical(oldWidget.openReminder, widget.openReminder)) {
      _openNotification(widget.openReminder);
      _selectRecentIfNeeded();
    }
    if (oldWidget.openShareTarget?.id != widget.openShareTarget?.id) {
      _applyShareTarget(widget.openShareTarget);
      _selectRecentIfNeeded();
    }
    if (oldWidget.openThreadRequest?.id != widget.openThreadRequest?.id) {
      _applyOpenThreadRequest(widget.openThreadRequest);
      _selectRecentIfNeeded();
    }
    if (oldWidget.snapshot != widget.snapshot ||
        oldWidget.multiHost != widget.multiHost ||
        oldWidget.online != widget.online) {
      if (_acceptedThreadRef case final acceptedRef?) {
        final existsInMulti = widget.multiHost?.findThread(acceptedRef) != null;
        final existsInLocal =
            acceptedRef.isLocal &&
            widget.snapshot?.threads.any(
                  (thread) => thread.id == acceptedRef.id,
                ) ==
                true;
        if (existsInMulti || existsInLocal) {
          _acceptedThread = null;
          _acceptedThreadRef = null;
        }
      }
      _selectRecentIfNeeded();
    }
    if (_reminderThreadRef != null && widget.online) {
      if (_thread != null) {
        _reminderUnavailable = false;
        _reminderThreadRef = null;
      } else if (!_isHostLoading(_reminderThreadRef!.hostId)) {
        _reminderUnavailable = true;
      }
    }
  }

  void _snapMenuClosed() {
    _menuTargetOpen = false;
    _drawerController.value = 0.0;
  }

  void _applyOpenThreadRequest(OpenThreadRequest? request) {
    if (request == null) return;
    _reminderThreadRef = null;
    _reminderUnavailable = false;
    _snapMenuClosed();
    _draftOpen = false;
    _visit++;
    final ref = HostScopedId.parseWireThreadId(request.threadId);
    _selectThreadRef(ref);
    final inSnapshot =
        widget.multiHost?.findThread(ref) != null ||
        (ref.isLocal &&
            widget.snapshot?.threads.any((thread) => thread.id == ref.id) ==
                true);
    _acceptedThreadRef = inSnapshot ? null : ref;
    _acceptedThread = inSnapshot
        ? null
        : MobileThreadSummary(
            id: ref.id,
            projectId: request.projectId ?? '',
            title: request.title ?? '正在打开会话…',
            updatedAt: DateTime.now().toUtc().toIso8601String(),
            archived: false,
            pinned: false,
            status: MobileThreadStatus.idle,
            unread: false,
          );
  }

  void _applyShareTarget(ShareNavigationRequest? request) {
    if (request == null) return;
    _reminderThreadRef = null;
    _reminderUnavailable = false;
    _snapMenuClosed();
    if (request.openDraft) {
      _draftOpen = true;
      _draftHostId = null;
      _draftProject = null;
      _syncedThreadRef = null;
      _runChanges = null;
    } else if (request.threadId case final id?) {
      _draftOpen = false;
      _acceptedThread = null;
      _acceptedThreadRef = null;
      _visit++;
      _selectThreadRef(HostScopedId.parseWireThreadId(id));
    }
  }

  void _openNotification(MobileReminder? reminder) {
    final targetRef = reminder == null ? null : reminderTargetThread(reminder);
    _reminderThreadRef = targetRef;
    _reminderUnavailable = false;
    if (targetRef == null) return;
    _visit++;
    _selectThreadRef(targetRef);
    _acceptedThread = null;
    _acceptedThreadRef = null;
    _draftOpen = false;
    _snapMenuClosed();
    if (widget.online) {
      if (_thread != null) {
        _reminderUnavailable = false;
        _reminderThreadRef = null;
      } else if (!_isHostLoading(targetRef.hostId)) {
        _reminderUnavailable = true;
      }
    }
  }

  void _reportVisible(HostScopedId? ref) {
    if (_visibleThreadRef == ref) return;
    _visibleThreadRef = ref;
    if (widget.onVisibleThread == null &&
        widget.onVisibleThreadScoped == null) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _visibleThreadRef == ref) {
        widget.onVisibleThread?.call(ref?.wireThreadId);
        widget.onVisibleThreadScoped?.call(ref);
      }
    });
  }

  void _updateVisibleThread() {
    final resolved = _resolvedThread;
    final ref = resolved?.ref;
    final hostOnline =
        widget.online &&
        (resolved?.host == null || resolved!.host!.isInteractive);
    _reportVisible(
      hostOnline && !_open && !_draftOpen && _syncedThreadRef == ref
          ? ref
          : null,
    );
    if (_reportedSelectedRef != _selectedThreadRef &&
        widget.onSelectedThreadChanged != null) {
      final selected = _selectedThreadRef;
      _reportedSelectedRef = selected;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _reportedSelectedRef == selected) {
          widget.onSelectedThreadChanged?.call(selected);
        }
      });
    }
    final activeTarget = (
      threadId: _draftOpen
          ? null
          : (ref?.wireThreadId ?? _selectedThreadRef?.wireThreadId),
      draftOpen: _draftOpen,
    );
    if (_reportedActiveTarget != activeTarget &&
        widget.onActiveTargetChanged != null) {
      _reportedActiveTarget = activeTarget;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _reportedActiveTarget == activeTarget) {
          widget.onActiveTargetChanged?.call(activeTarget);
        }
      });
    }
  }

  void _selectThreadRef(HostScopedId? ref) {
    if (_selectedThreadRef != ref) {
      _syncedThreadRef = null;
      _runChanges = null;
    }
    _selectedThreadRef = ref;
  }

  void _openDraft(String? projectId) {
    _openDraftOnHost(null, projectId);
  }

  void _openDraftOnHost(String? hostId, String? projectId) {
    setState(() {
      _reminderThreadRef = null;
      _reminderUnavailable = false;
      _draftOpen = true;
      _draftHostId = hostId;
      _draftProject = projectId;
      _syncedThreadRef = null;
      _runChanges = null;
    });
    if (_open) _menu(false);
  }

  void _acceptDraft(MobileDraftReceipt receipt) {
    _acceptDraftScoped(HostScopedId.local(receipt.threadId), receipt);
  }

  void _acceptDraftScoped(HostScopedId ref, MobileDraftReceipt receipt) {
    setState(() {
      _draftOpen = false;
      _draftHostId = null;
      _draftProject = null;
      _selectThreadRef(ref);
      // A receipt can arrive before the sidebar publishes the new thread.
      final exists =
          widget.multiHost?.findThread(ref) != null ||
          (ref.isLocal &&
              widget.snapshot?.threads.any(
                    (thread) => thread.id == receipt.threadId,
                  ) ==
                  true);
      _acceptedThreadRef = exists ? null : ref;
      _acceptedThread = exists
          ? null
          : MobileThreadSummary(
              id: receipt.threadId,
              projectId: receipt.projectId,
              title: receipt.title,
              updatedAt: DateTime.now().toUtc().toIso8601String(),
              archived: false,
              pinned: false,
              status: MobileThreadStatus.queued,
              unread: false,
            );
    });
  }

  void _selectRecentIfNeeded() {
    if (_thread != null || _reminderThreadRef != null) return;
    if (_selectedThreadRef case final selected?) {
      if (!widget.online || _isHostLoading(selected.hostId)) {
        return;
      }
    }
    if (widget.multiHost case final multiHost?) {
      _selectThreadRef(multiHost.firstActiveThreadRef());
      return;
    }
    final localId = widget.snapshot?.threads
        .where((item) => !item.archived)
        .firstOrNull
        ?.id;
    _selectThreadRef(localId == null ? null : HostScopedId.local(localId));
  }

  void _menu(bool open) {
    if (_menuTargetOpen != open) {
      setState(() => _menuTargetOpen = open);
    }
    final disableAnimations =
        mounted && MediaQuery.disableAnimationsOf(context);
    if (disableAnimations) {
      _drawerController.value = open ? 1.0 : 0.0;
    } else {
      unawaited(
        _drawerController.animateTo(
          open ? 1.0 : 0.0,
          duration: const Duration(milliseconds: 320),
          curve: const Cubic(.2, .7, .2, 1),
        ),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _menuTargetOpen == open) {
        (open ? _menuFocus : _menuButton).requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _drawerController.dispose();
    _menuFocus.dispose();
    _menuButton.dispose();
    super.dispose();
  }

  Widget _headerControl(
    BuildContext context,
    double visualInset,
    Widget child,
  ) {
    return Padding(
      padding: EdgeInsets.all(visualInset),
      child: MobileGlassSurface(
        blurSigma: 16,
        child: Material(
          type: MaterialType.transparency,
          shape: const StadiumBorder(),
          child: child,
        ),
      ),
    );
  }

  Future<void> _runThreadAction(
    String hostId,
    Future<void> Function(MobileSidebarCommands) change,
  ) async {
    final commands = _commandsForHost(hostId);
    final host = widget.multiHost?.hostOf(hostId);
    if (!widget.online ||
        (host != null && !host.isInteractive) ||
        commands == null ||
        _updatingThread) {
      return;
    }
    setState(() => _updatingThread = true);
    try {
      await change(commands);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('暂时无法更新会话，请重试。')));
      }
    } finally {
      if (mounted) setState(() => _updatingThread = false);
    }
  }

  Future<void> _showThreadSheet(
    HostScopedId ref,
    MobileHostDescriptor? host,
    MobileThreadSummary thread, {
    required String? projectName,
  }) async {
    final theme = Theme.of(context);
    final colors = theme.brightness == Brightness.dark
        ? pigcodeDark
        : pigcodeLight;
    final hostInteractive = host == null || host.isInteractive;
    final canEdit =
        widget.online &&
        hostInteractive &&
        _commandsForHost(ref.hostId) != null &&
        !_updatingThread;
    final actions = canEdit
        ? [
            if (!thread.archived)
              (
                thread.pinned ? WorkspaceGlyph.pinOff : WorkspaceGlyph.pin,
                thread.pinned ? '取消置顶' : '置顶',
                _HeaderThreadAction.pin,
              ),
            if (thread.readTarget != null)
              (
                thread.unread ? WorkspaceGlyph.mailOpen : WorkspaceGlyph.mail,
                thread.unread ? '标为已读' : '标为未读',
                _HeaderThreadAction.read,
              ),
            (
              thread.archived
                  ? WorkspaceGlyph.archiveRestore
                  : WorkspaceGlyph.archive,
              thread.archived ? '取消归档' : '归档',
              _HeaderThreadAction.archive,
            ),
          ]
        : const <(WorkspaceGlyph, String, _HeaderThreadAction)>[];
    final metaParts = <String>[
      if (_isMultiHost && host != null) host.name,
      if (projectName != null && projectName.isNotEmpty) projectName,
      if (thread.agentName case final agent? when agent.isNotEmpty) agent,
      if (!widget.online)
        widget.connectionLabel ?? '电脑连接已断开'
      else if (host != null && !host.isInteractive)
        hostStatusLabel(host)
      else if (thread.status == MobileThreadStatus.waitingApproval)
        waitingThreadLabel(thread)
      else if (thread.status == MobileThreadStatus.running)
        '生成中'
      else if (thread.status == MobileThreadStatus.queued ||
          thread.status == MobileThreadStatus.failed)
        threadStatusText(thread.status),
    ];

    final action = await showMobileSheet<_HeaderThreadAction>(
      context,
      title: thread.title,
      content: (sheet) => SliverList(
        delegate: SliverChildListDelegate([
          if (metaParts.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(bottom: actions.isNotEmpty ? 12 : 0),
              child: Text(
                metaParts.join(' · '),
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 13,
                  color: colors.muted,
                  height: 1.45,
                  leadingDistribution: TextLeadingDistribution.even,
                ),
              ),
            ),
          for (var i = 0; i < actions.length; i++)
            MobileSheetAction(
              glyph: actions[i].$1,
              label: actions[i].$2,
              dividerAbove: i > 0 || metaParts.isNotEmpty,
              onTap: () => Navigator.pop(sheet, actions[i].$3),
            ),
        ]),
      ),
    );
    if (action == null || !mounted) return;
    await _runThreadAction(
      ref.hostId,
      (commands) => switch (action) {
        _HeaderThreadAction.pin => commands.setPinned(
          thread.id,
          !thread.pinned,
        ),
        _HeaderThreadAction.read => commands.markRead(thread.id, thread.unread),
        _HeaderThreadAction.archive => commands.archive(
          thread.id,
          !thread.archived,
        ),
      },
    );
  }

  Widget _headerStatusBadge(
    BuildContext context, {
    required String label,
    required Color background,
    required Color foreground,
    Color? dotColor,
  }) {
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 118),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              if (dotColor != null) MobileStatusDot(color: dotColor),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: foreground,
                    height: 1.25,
                    leadingDistribution: TextLeadingDistribution.even,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(
    BuildContext context,
    HostScopedId? threadRef,
    MobileHostDescriptor? host,
    MobileThreadSummary? thread, {
    required String? projectName,
    required bool canOpenDraft,
  }) {
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final colors = brightness == Brightness.dark ? pigcodeDark : pigcodeLight;
    final hit = theme.platform == TargetPlatform.android ? 48.0 : 44.0;
    final visualInset = (hit - 44) / 2;
    final attention =
        widget.online &&
        (_isMultiHost
            ? widget.multiHost!.allThreads.any(
                (entry) =>
                    entry.host.isInteractive &&
                    (widget.multiHost!.entryOf(entry.host.id)?.live ?? false) &&
                    !entry.thread.archived &&
                    needsAttention(entry.thread),
              )
            : (widget.snapshot?.threads.any(
                    (item) => !item.archived && needsAttention(item),
                  ) ??
                  false));
    final hostInteractive = host == null || host.isInteractive;
    final status = widget.online && hostInteractive && !_draftOpen
        ? thread?.status
        : null;
    final changes =
        widget.online && hostInteractive && !_draftOpen && thread != null
        ? _runChanges
        : null;
    final fileCount = changes?.fileCount ?? 0;
    final countLabel = changes?.hasMore == true ? '$fileCount+' : '$fileCount';

    final Widget? statusBadge;
    if (!widget.online) {
      final badge = _headerStatusBadge(
        context,
        label: compactConnectionBadgeLabel(widget.connectionLabel),
        background: colors.field,
        foreground: colors.muted,
        dotColor: colors.faint,
      );
      statusBadge = widget.onRetry == null
          ? badge
          : GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onRetry,
              child: badge,
            );
    } else if (_isMultiHost &&
        !_draftOpen &&
        host != null &&
        !host.isInteractive) {
      statusBadge = _headerStatusBadge(
        context,
        label: hostStatusLabel(host),
        background: colors.field,
        foreground: colors.muted,
        dotColor: colors.faint,
      );
    } else if (status == MobileThreadStatus.waitingApproval && thread != null) {
      statusBadge = _headerStatusBadge(
        context,
        label: waitingThreadLabel(thread),
        background: colors.attentionTint,
        foreground: colors.attention,
      );
    } else if (status == MobileThreadStatus.failed) {
      statusBadge = _headerStatusBadge(
        context,
        label: threadStatusText(status!),
        background: colors.errorTint,
        foreground: colors.error,
      );
    } else if (status == MobileThreadStatus.queued) {
      statusBadge = _headerStatusBadge(
        context,
        label: threadStatusText(status!),
        background: colors.field,
        foreground: colors.running,
        dotColor: colors.running,
      );
    } else {
      statusBadge = null;
    }

    final titleText = _draftOpen ? '新会话' : thread?.title ?? '会话';
    final canOpenThreadSheet =
        !_draftOpen && thread != null && threadRef != null;
    final showHeaderHostBadge = _isMultiHost && !_draftOpen && host != null;
    final titleLine = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (status == MobileThreadStatus.running) ...[
          Semantics(
            label: '生成中',
            child: TickerMode(
              enabled: widget.presented && !_open,
              child: MobileRunningDotMatrix(color: colors.statusAccent),
            ),
          ),
          const SizedBox(width: 6),
        ],
        Flexible(
          child: Text(
            titleText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleMedium?.copyWith(
              fontSize: showHeaderHostBadge ? 14.5 : 16,
              fontWeight: FontWeight.w500,
              height: showHeaderHostBadge ? 1.2 : 1.45,
              leadingDistribution: TextLeadingDistribution.even,
            ),
          ),
        ),
        if (canOpenThreadSheet) ...[
          const SizedBox(width: 4),
          IconTheme(
            data: IconThemeData(color: colors.faint),
            child: const WorkspaceIcon(WorkspaceGlyph.chevronDown, size: 12),
          ),
        ],
        if (statusBadge != null) ...[const SizedBox(width: 6), statusBadge],
      ],
    );
    final Widget titleContent = showHeaderHostBadge
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              titleLine,
              const SizedBox(height: 1),
              Row(
                key: const ValueKey('workspace-header-host-badge'),
                mainAxisSize: MainAxisSize.min,
                children: [
                  MobileStatusDot(
                    color: hostInteractive
                        ? hostBadgeDisplayColor(host.badgeColor, brightness)
                        : hostBadgeDisplayColor(
                            host.badgeColor,
                            brightness,
                          ).withValues(alpha: 0.45),
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      host.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w500,
                        color: colors.muted,
                        height: 1.2,
                        leadingDistribution: TextLeadingDistribution.even,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          )
        : titleLine;

    final showChanges = changes != null;
    final isLocalThread = threadRef == null || threadRef.isLocal;
    final hasTerminalHandler =
        widget.onOpenTerminalScoped != null ||
        (isLocalThread && widget.onOpenTerminal != null);
    final hostAllowsTerminal =
        threadRef == null ||
        (widget.canOpenTerminalOnHost?.call(threadRef.hostId) ?? true);
    final showTerminal =
        widget.online &&
        hostInteractive &&
        hostAllowsTerminal &&
        !_draftOpen &&
        thread != null &&
        hasTerminalHandler;
    final hasWorkbenchHandler =
        widget.onOpenWorkbenchScoped != null ||
        (isLocalThread && widget.onOpenWorkbench != null);
    final hostAllowsWorkbench =
        threadRef == null ||
        (widget.canOpenWorkbenchOnHost?.call(threadRef.hostId) ?? true);
    final showWorkbench =
        widget.online &&
        hostInteractive &&
        hostAllowsWorkbench &&
        !_draftOpen &&
        thread != null &&
        hasWorkbenchHandler;
    final showRightAction = _draftOpen || canOpenDraft;
    final rightActionCount =
        (showChanges ? 1 : 0) +
        (showTerminal ? 1 : 0) +
        (showWorkbench ? 1 : 0) +
        (showRightAction ? 1 : 0);
    final hasRightControl = rightActionCount > 0;

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 54),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 12 - visualInset,
          vertical: 5 - visualInset,
        ),
        child: Row(
          children: [
            _headerControl(
              context,
              visualInset,
              SizedBox.square(
                dimension: hit - visualInset * 2,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Semantics(
                      value: attention ? '有待处理会话' : null,
                      child: IconButton(
                        focusNode: _menuButton,
                        padding: EdgeInsets.zero,
                        onPressed: () => _menu(true),
                        tooltip: '打开菜单',
                        color: colors.foreground,
                        icon: const WorkspaceIcon(WorkspaceGlyph.menu),
                      ),
                    ),
                    if (attention)
                      Positioned(
                        right: 8,
                        top: 9,
                        child: IgnorePointer(
                          child: Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: colors.attentionMark,
                              border: Border.all(
                                color: colors.surface,
                                width: 1.5,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: _headerControl(
                  context,
                  visualInset,
                  canOpenThreadSheet
                      ? Tooltip(
                          message: '会话详情',
                          child: Semantics(
                            button: true,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(999),
                              onTap: () => _showThreadSheet(
                                threadRef,
                                host,
                                thread,
                                projectName: projectName,
                              ),
                              child: SizedBox(
                                height: hit - visualInset * 2,
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 13,
                                  ),
                                  child: titleContent,
                                ),
                              ),
                            ),
                          ),
                        )
                      : SizedBox(
                          height: hit - visualInset * 2,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 13),
                            child: titleContent,
                          ),
                        ),
                ),
              ),
            ),
            if (!widget.online &&
                widget.error != null &&
                widget.onRetry != null &&
                thread != null)
              IconButton(
                tooltip: '重试读取会话',
                onPressed: widget.onRetry,
                icon: const Icon(Icons.refresh, size: 20),
              ),
            if (hasRightControl) ...[
              const SizedBox(width: 8),
              _headerControl(
                context,
                visualInset,
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: rightActionCount > 1 ? 2 : 0,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (showChanges)
                        Semantics(
                          value: fileCount > 0 ? '$countLabel 个文件' : null,
                          child: IconButton(
                            tooltip: '改动',
                            style: IconButton.styleFrom(
                              minimumSize: Size.square(hit - visualInset * 2),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: changes.open,
                            color: colors.foreground,
                            disabledColor: colors.faint,
                            icon: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const WorkspaceIcon(
                                  WorkspaceGlyph.changes,
                                  size: 18,
                                ),
                                if (fileCount > 0) ...[
                                  const SizedBox(width: 3),
                                  Text(
                                    countLabel,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      fontSize: 13,
                                      height: 1.45,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      if (showTerminal)
                        SizedBox.square(
                          dimension: hit - visualInset * 2,
                          child: IconButton(
                            key: const ValueKey('workspace-terminal-button'),
                            tooltip: '终端',
                            padding: EdgeInsets.zero,
                            style: IconButton.styleFrom(
                              minimumSize: Size.square(hit - visualInset * 2),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () {
                              if (widget.onOpenTerminalScoped != null &&
                                  threadRef != null) {
                                widget.onOpenTerminalScoped!(
                                  context,
                                  threadRef,
                                  thread,
                                );
                              } else {
                                widget.onOpenTerminal!(context, thread);
                              }
                            },
                            color: colors.foreground,
                            icon: const WorkspaceIcon(
                              WorkspaceGlyph.terminal,
                              size: 18,
                            ),
                          ),
                        ),
                      if (showWorkbench)
                        SizedBox.square(
                          dimension: hit - visualInset * 2,
                          child: IconButton(
                            key: const ValueKey('workspace-workbench-button'),
                            tooltip: '工作台',
                            padding: EdgeInsets.zero,
                            style: IconButton.styleFrom(
                              minimumSize: Size.square(hit - visualInset * 2),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () {
                              if (widget.onOpenWorkbenchScoped != null &&
                                  threadRef != null) {
                                widget.onOpenWorkbenchScoped!(
                                  context,
                                  threadRef,
                                  thread,
                                );
                              } else {
                                widget.onOpenWorkbench!(context, thread);
                              }
                            },
                            color: colors.foreground,
                            icon: const WorkspaceIcon(
                              WorkspaceGlyph.folder,
                              size: 18,
                            ),
                          ),
                        ),
                      if (showRightAction)
                        SizedBox.square(
                          dimension: hit - visualInset * 2,
                          child: IconButton(
                            tooltip: _draftOpen ? '返回会话' : '新会话',
                            padding: EdgeInsets.zero,
                            onPressed: _draftOpen
                                ? () => setState(() {
                                    _draftOpen = false;
                                    _draftHostId = null;
                                    _draftProject = null;
                                  })
                                : () => _openDraft(null),
                            color: colors.foreground,
                            icon: WorkspaceIcon(
                              _draftOpen
                                  ? WorkspaceGlyph.close
                                  : WorkspaceGlyph.compose,
                              size: 18,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.brightness == Brightness.dark
        ? pigcodeDark
        : pigcodeLight;
    final resolved = _resolvedThread;
    final thread = resolved?.thread;
    final threadRef = resolved?.ref;
    final selectedHost = _selectedHost;
    _updateVisibleThread();
    final hostProjects = threadRef != null
        ? (widget.multiHost?.entryOf(threadRef.hostId)?.snapshot?.projects ??
              (threadRef.isLocal ? widget.snapshot?.projects : null))
        : widget.snapshot?.projects;
    final project = hostProjects
        ?.where((item) => item.id == thread?.projectId)
        .firstOrNull;
    final hasAnyProjects =
        widget.snapshot?.projects.isNotEmpty == true ||
        widget.multiHost?.allProjectBindings.isNotEmpty == true;
    final hasDraftBuilder = widget.scopedDraft != null || widget.draft != null;
    final canOpenDraft =
        hasDraftBuilder && (hasAnyProjects || widget.offlineDraftAvailable);

    final mainContent = Builder(
      builder: (context) {
        final topPadding = MediaQuery.paddingOf(context).top;
        const headerHeight = 54.0;
        final topInset = topPadding + headerHeight;
        final body = _draftOpen && hasDraftBuilder
            ? KeyedSubtree(
                key: ValueKey(('new-thread', _draftHostId, _draftProject)),
                child: widget.scopedDraft != null
                    ? widget.scopedDraft!(
                        _draftHostId,
                        _draftProject,
                        threadRef != null &&
                                (_draftHostId == null ||
                                    _draftHostId == threadRef.hostId)
                            ? thread?.projectId
                            : null,
                        _acceptDraftScoped,
                        (_) {},
                      )
                    : widget.draft!(
                        _draftProject,
                        threadRef?.isLocal == true ? thread?.projectId : null,
                        _acceptDraft,
                        (_) {},
                      ),
              )
            : _summary(resolved);
        return MobileChromeInsets(
          topInset: topInset,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(child: body),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: MobileTopGlassVeil(
                  height: topInset + 16,
                  statusBarHeight: topPadding,
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  bottom: false,
                  child: _header(
                    context,
                    threadRef,
                    selectedHost,
                    thread,
                    projectName: project?.name,
                    canOpenDraft: canOpenDraft,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );

    return PopScope(
      canPop: !_open && !_draftOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_open) {
          _menu(false);
        } else if (_draftOpen) {
          setState(() {
            _draftOpen = false;
            _draftHostId = null;
            _draftProject = null;
          });
        }
      },
      child: Scaffold(
        backgroundColor: colors.window,
        body: AnnotatedRegion(
          value: pigcodeSystemOverlay(theme.brightness),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth * .84;
              _drawerWidth = width;
              return GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragStart: (_) {
                  if (_drawerWidth <= 0 ||
                      ModalRoute.of(context)?.isCurrent == false) {
                    return;
                  }
                  _draggingDrawer = true;
                  _dragStartValue = _drawerController.value;
                  _drawerController.stop();
                },
                onHorizontalDragUpdate: (details) {
                  if (!_draggingDrawer || _drawerWidth <= 0) return;
                  final delta = details.delta.dx;
                  if (_drawerController.value == 0 && delta < 0) return;
                  final next = (_drawerController.value + delta / _drawerWidth)
                      .clamp(0.0, 1.0);
                  _drawerController.value = next;
                  final nextTarget = next >= 0.5;
                  if (nextTarget != _menuTargetOpen) {
                    setState(() => _menuTargetOpen = nextTarget);
                  }
                },
                onHorizontalDragEnd: (details) {
                  if (!_draggingDrawer) return;
                  _draggingDrawer = false;
                  final vx = details.velocity.pixelsPerSecond.dx;
                  final bool shouldOpen;
                  if (vx.abs() >= 300) {
                    shouldOpen = vx > 0;
                  } else if (_dragStartValue >= 0.5) {
                    shouldOpen = _drawerController.value > 0.72;
                  } else {
                    shouldOpen = _drawerController.value >= 0.35;
                  }
                  _menu(shouldOpen);
                },
                onHorizontalDragCancel: () {
                  if (!_draggingDrawer) return;
                  _draggingDrawer = false;
                  _menu(_drawerController.value >= 0.5);
                },
                child: AnimatedBuilder(
                  animation: _drawerController,
                  child: mainContent,
                  builder: (context, child) {
                    final t = _drawerController.value.clamp(0.0, 1.0);
                    final sidebarVisible = t > 0.001;
                    final sidebarInteractive = _menuTargetOpen || t >= 0.5;
                    final edge = BorderRadius.horizontal(
                      left: Radius.circular(34 * t),
                    );
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        Offstage(
                          offstage: !sidebarVisible,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: SizedBox(
                              width: width,
                              child: ExcludeSemantics(
                                excluding: !sidebarInteractive,
                                child: ExcludeFocus(
                                  excluding: !sidebarInteractive,
                                  child: IgnorePointer(
                                    ignoring: !sidebarInteractive,
                                    child: TickerMode(
                                      enabled: sidebarVisible,
                                      child: SidebarMenu(
                                        active: t >= 0.99,
                                        snapshot: widget.snapshot,
                                        multiHost: widget.multiHost,
                                        selectedId: _draftOpen
                                            ? null
                                            : (threadRef?.isLocal == true
                                                  ? thread?.id
                                                  : null),
                                        selectedThreadRef: _draftOpen
                                            ? null
                                            : threadRef,
                                        computerName: widget.computerName,
                                        online: widget.online,
                                        connectionLabel: widget.connectionLabel,
                                        commands: widget.sidebarCommands,
                                        commandsForHost: widget.commandsForHost,
                                        focusNode: _menuFocus,
                                        onSelect: (id) {
                                          _reminderThreadRef = null;
                                          _reminderUnavailable = false;
                                          _draftOpen = false;
                                          _visit++;
                                          _selectThreadRef(
                                            HostScopedId.local(id),
                                          );
                                          _menu(false);
                                        },
                                        onSelectScoped: (ref) {
                                          _reminderThreadRef = null;
                                          _reminderUnavailable = false;
                                          _draftOpen = false;
                                          _visit++;
                                          _selectThreadRef(ref);
                                          _menu(false);
                                        },
                                        onNewThread: canOpenDraft
                                            ? _openDraft
                                            : null,
                                        onNewThreadOnHost: canOpenDraft
                                            ? _openDraftOnHost
                                            : null,
                                        onOpenSchedules: widget.onOpenSchedules,
                                        onOpenPlugins: widget.onOpenPlugins,
                                        onOpenAgents: widget.onOpenAgents,
                                        onOpenProjects: widget.onOpenProjects,
                                        onAddProject:
                                            widget.onAddProject != null
                                            ? () => unawaited(
                                                widget.onAddProject!(context),
                                              )
                                            : null,
                                        onRenameProject:
                                            widget.onRenameProject != null
                                            ? (project) => unawaited(
                                                widget.onRenameProject!(
                                                  context,
                                                  project,
                                                ),
                                              )
                                            : null,
                                        onRenameProjectOnHost:
                                            widget.onRenameProjectOnHost != null
                                            ? (hostId, project) => unawaited(
                                                widget.onRenameProjectOnHost!(
                                                  context,
                                                  hostId,
                                                  project,
                                                ),
                                              )
                                            : null,
                                        onRemoveProject:
                                            widget.onRemoveProject != null
                                            ? (project) => unawaited(
                                                widget.onRemoveProject!(
                                                  context,
                                                  project,
                                                ),
                                              )
                                            : null,
                                        onRemoveProjectOnHost:
                                            widget.onRemoveProjectOnHost != null
                                            ? (hostId, project) => unawaited(
                                                widget.onRemoveProjectOnHost!(
                                                  context,
                                                  hostId,
                                                  project,
                                                ),
                                              )
                                            : null,
                                        onManageWorktrees:
                                            widget.onManageWorktrees != null
                                            ? (project) => unawaited(
                                                widget.onManageWorktrees!(
                                                  context,
                                                  project,
                                                ),
                                              )
                                            : null,
                                        onManageWorktreesOnHost:
                                            widget.onManageWorktreesOnHost !=
                                                null
                                            ? (hostId, project) => unawaited(
                                                widget.onManageWorktreesOnHost!(
                                                  context,
                                                  hostId,
                                                  project,
                                                ),
                                              )
                                            : null,
                                        onSettings: widget.onSettings,
                                        otherComputersUrgentCount:
                                            widget.otherComputersUrgentCount,
                                        onSwitchComputer:
                                            widget.onSwitchComputer != null
                                            ? () => widget.onSwitchComputer!(
                                                context,
                                              )
                                            : null,
                                        onComputers: () {
                                          _menu(false);
                                          widget.onComputers();
                                        },
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          key: WorkspaceView.drawerPanelKey,
                          top: 0,
                          bottom: 0,
                          left: width * t,
                          right: -width * t,
                          child: Container(
                            clipBehavior: Clip.antiAlias,
                            decoration: BoxDecoration(
                              color: colors.background,
                              borderRadius: edge,
                              boxShadow: t > 0.01
                                  ? [mobileDrawerShadow(theme.brightness)]
                                  : null,
                            ),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                ExcludeSemantics(
                                  excluding: sidebarInteractive,
                                  child: ExcludeFocus(
                                    excluding: sidebarInteractive,
                                    child: child!,
                                  ),
                                ),
                                if (sidebarVisible)
                                  IgnorePointer(
                                    ignoring: !sidebarInteractive,
                                    child: Semantics(
                                      button: true,
                                      label: '收起菜单',
                                      child: GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onTap: () => _menu(false),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _summary(
    ({
      HostScopedId ref,
      MobileHostDescriptor? host,
      MobileThreadSummary thread,
    })?
    resolved,
  ) {
    final thread = resolved?.thread;
    if (widget.error case final error? when thread == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(error),
              if (widget.onRetry != null)
                TextButton(onPressed: widget.onRetry, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    if (_reminderThreadRef != null && thread == null && !widget.loadingCache) {
      if (widget.online && _isHostLoading(_reminderThreadRef!.hostId)) {
        return const Center(child: CircularProgressIndicator.adaptive());
      }
      return Center(
        child: Text(_reminderUnavailable ? '通知对应的会话已不可用。' : '连接电脑后打开通知里的会话。'),
      );
    }
    final hasAnySnapshot =
        widget.snapshot != null || widget.multiHost?.hasAnySnapshot == true;
    if (!hasAnySnapshot) {
      return Center(
        child: widget.online || widget.loadingCache
            ? const CircularProgressIndicator.adaptive()
            : Text(widget.connectionLabel ?? '电脑连接已断开'),
      );
    }
    if (resolved == null || thread == null) {
      if (_selectedThreadRef != null &&
          (widget.loadingCache ||
              (widget.online && _isHostLoading(_selectedThreadRef!.hostId)))) {
        return const Center(child: CircularProgressIndicator.adaptive());
      }
      return const Center(child: Text('没有已打开的会话'));
    }
    final ref = resolved.ref;
    final host = resolved.host;
    final hostOnline = widget.online && (host == null || host.isInteractive);
    final presentation = (
      visible: widget.presented && !_open && !_draftOpen,
      visit: _visit,
      onRunChangesChanged: (RunChangesShortcut? changes) {
        if (!mounted ||
            _selectedThreadRef != ref ||
            _draftOpen ||
            !hostOnline) {
          return;
        }
        if (_runChanges != changes) setState(() => _runChanges = changes);
      },
    );
    void handleSynced(bool synced) {
      if (!mounted || _selectedThreadRef != ref || _draftOpen) return;
      final next = synced ? ref : null;
      if (_syncedThreadRef != next) setState(() => _syncedThreadRef = next);
    }

    if (widget.scopedTimeline case final build?) {
      return build(ref, host, thread, hostOnline, handleSynced, presentation);
    }
    if (widget.timeline case final build?) {
      return build(thread, hostOnline, handleSynced, presentation);
    }
    if (!hostOnline) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final topInset = MediaQuery.paddingOf(context).top + 54;
    return ListView(
      key: ValueKey(ref.storageKey),
      padding: EdgeInsets.fromLTRB(16, topInset + 20, 16, 16),
      children: [
        Text(
          threadStatusText(thread.status),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: thread.status == MobileThreadStatus.failed
                ? theme.colorScheme.error
                : theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
