import 'dart:async';

import 'package:flutter/material.dart';
import 'package:pigcode_client/pigcode_client.dart';

import 'host_scoped_id.dart';
import 'logical_projects.dart';
import 'mobile_glass.dart';
import 'mobile_sheet.dart';
import 'mobile_status_dot.dart';
import 'multi_host_workspace.dart';
import 'sidebar_host_widgets.dart';
import 'sidebar_options.dart';
import 'theme_colors.dart';
import 'thread_status.dart';
import 'workspace_icon.dart';

enum _ThreadAction { pin, read, archive }

enum _ProjectAction { newThread, worktrees, rename, remove }

typedef _SidebarThreadItem = ({
  String hostId,
  MobileHostDescriptor? host,
  MobileThreadSummary thread,
  String? projectName,
  String groupKey,
});

const _timeGroups = ['今天', '昨天', '最近 7 天', '最近 30 天', '更早'];

SidebarCategory _category(MobileThreadSummary thread) =>
    switch (thread.status) {
      MobileThreadStatus.waitingApproval => SidebarCategory.attention,
      MobileThreadStatus.failed => SidebarCategory.error,
      MobileThreadStatus.running ||
      MobileThreadStatus.queued => SidebarCategory.working,
      _ => thread.unread ? SidebarCategory.unread : SidebarCategory.done,
    };

String _timeGroup(MobileThreadSummary thread, DateTime now) {
  final date = DateTime.parse(thread.updatedAt).toLocal();
  final start = DateTime.utc(now.year, now.month, now.day);
  final day = DateTime.utc(date.year, date.month, date.day);
  final days = start.difference(day).inDays;
  if (days <= 0) return _timeGroups[0];
  if (days == 1) return _timeGroups[1];
  if (days < 7) return _timeGroups[2];
  if (days < 30) return _timeGroups[3];
  return _timeGroups[4];
}

class SidebarMenu extends StatefulWidget {
  const SidebarMenu({
    super.key,
    required this.snapshot,
    required this.selectedId,
    required this.computerName,
    required this.online,
    this.connectionLabel,
    required this.onSelect,
    required this.onComputers,
    required this.focusNode,
    this.onSwitchComputer,
    this.onNewThread,
    this.onOpenSchedules,
    this.onOpenPlugins,
    this.onOpenAgents,
    this.onOpenProjects,
    this.onAddProject,
    this.onRenameProject,
    this.onRemoveProject,
    this.onManageWorktrees,
    this.onSettings,
    this.commands,
    this.active = true,
    this.otherComputersUrgentCount = 0,
    this.activeScheduleCount = 0,
    this.pluginUpdateCount = 0,
    this.multiHost,
    this.selectedThreadRef,
    this.onSelectScoped,
    this.onNewThreadOnHost,
    this.onRenameProjectOnHost,
    this.onRemoveProjectOnHost,
    this.onManageWorktreesOnHost,
    this.commandsForHost,
  });

  static const newThreadMenuKey = ValueKey('sidebar-menu-new-thread');
  static const schedulesMenuKey = ValueKey('sidebar-menu-schedules');
  static const pluginsMenuKey = ValueKey('sidebar-menu-plugins');
  static const agentsMenuKey = ValueKey('sidebar-menu-agents');
  static const manageProjectsButtonKey = ValueKey('sidebar-manage-projects');
  static const addProjectButtonKey = ValueKey('sidebar-add-project');
  static const otherComputersBadgeKey = ValueKey(
    'sidebar-other-computers-badge',
  );
  static const hostsStatusPillKey = ValueKey('sidebar-hosts-status-pill');

  final SidebarSnapshot? snapshot;
  final String? selectedId;
  final String computerName;
  final bool online;
  final String? connectionLabel;
  final ValueChanged<String> onSelect;
  final VoidCallback onComputers;
  final VoidCallback? onSwitchComputer;
  final FocusNode focusNode;
  final ValueChanged<String?>? onNewThread;
  final VoidCallback? onOpenSchedules;
  final VoidCallback? onOpenPlugins;
  final VoidCallback? onOpenAgents;
  final VoidCallback? onOpenProjects;
  final VoidCallback? onAddProject;
  final ValueChanged<MobileProjectSummary>? onRenameProject;
  final ValueChanged<MobileProjectSummary>? onRemoveProject;
  final ValueChanged<MobileProjectSummary>? onManageWorktrees;
  final VoidCallback? onSettings;
  final MobileSidebarCommands? commands;
  final bool active;
  final int otherComputersUrgentCount;
  final int activeScheduleCount;
  final int pluginUpdateCount;
  final MultiHostWorkspaceData? multiHost;
  final HostScopedId? selectedThreadRef;
  final ValueChanged<HostScopedId>? onSelectScoped;
  final void Function(String hostId, String? projectId)? onNewThreadOnHost;
  final void Function(String hostId, MobileProjectSummary project)?
  onRenameProjectOnHost;
  final void Function(String hostId, MobileProjectSummary project)?
  onRemoveProjectOnHost;
  final void Function(String hostId, MobileProjectSummary project)?
  onManageWorktreesOnHost;
  final MobileSidebarCommands? Function(String hostId)? commandsForHost;

  @override
  State<SidebarMenu> createState() => _SidebarMenuState();
}

class _SidebarMenuState extends State<SidebarMenu> {
  final _collapsed = <String>{};
  bool _searching = false;
  String _query = '';
  SidebarArrangement _arrangement = defaultSidebarArrangement;
  bool _updating = false;
  double _headerHeight = 0;
  double _footerHeight = 0;

  bool get _isMultiHost => widget.multiHost?.isMultiHost == true;
  bool get _canEdit => widget.online && widget.commands != null && !_updating;
  bool get _hasNewThreadAction =>
      widget.onNewThreadOnHost != null || widget.onNewThread != null;
  bool get _hasWorktreesAction =>
      widget.onManageWorktreesOnHost != null ||
      widget.onManageWorktrees != null;
  bool get _hasRenameAction =>
      widget.onRenameProjectOnHost != null || widget.onRenameProject != null;
  bool get _hasRemoveAction =>
      widget.onRemoveProjectOnHost != null || widget.onRemoveProject != null;
  bool get _all => _arrangement.filters.length == SidebarCategory.values.length;
  bool get _attention =>
      _arrangement.filters.length == 2 &&
      _arrangement.filters.containsAll({
        SidebarCategory.attention,
        SidebarCategory.unread,
      });

  MobileSidebarCommands? _commandsForHost(String hostId) {
    if (widget.commandsForHost case final resolve?) {
      return resolve(hostId);
    }
    return hostId == localHostId ? widget.commands : null;
  }

  bool _canEditHost(String hostId) {
    if (!widget.online || _updating) return false;
    if (_isMultiHost) {
      final host = widget.multiHost?.hostOf(hostId);
      if (host == null || !host.isInteractive) return false;
    }
    return _commandsForHost(hostId) != null;
  }

  Future<void> _runForHost(
    String hostId,
    Future<void> Function(MobileSidebarCommands) change,
  ) async {
    if (!_canEditHost(hostId)) return;
    final commands = _commandsForHost(hostId);
    if (commands == null) return;
    setState(() => _updating = true);
    try {
      await change(commands);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('暂时无法更新会话，请重试。')));
      }
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  Future<void> _runMarkAllRead() async {
    if (!_isMultiHost) {
      await _runForHost(localHostId, (commands) => commands.markAllRead());
      return;
    }
    if (!widget.online || _updating) return;
    final targets = <MobileSidebarCommands>[
      for (final host in widget.multiHost!.catalog.hosts)
        if (host.isInteractive) ?_commandsForHost(host.id),
    ];
    if (targets.isEmpty) return;
    setState(() => _updating = true);
    try {
      await Future.wait(targets.map((commands) => commands.markAllRead()));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('暂时无法更新会话，请重试。')));
      }
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  Future<void> _showActions(String hostId, MobileThreadSummary thread) async {
    final items = [
      if (!thread.archived)
        (
          thread.pinned ? WorkspaceGlyph.pinOff : WorkspaceGlyph.pin,
          thread.pinned ? '取消置顶' : '置顶',
          _ThreadAction.pin,
        ),
      if (thread.readTarget != null)
        (
          thread.unread ? WorkspaceGlyph.mailOpen : WorkspaceGlyph.mail,
          thread.unread ? '标为已读' : '标为未读',
          _ThreadAction.read,
        ),
      (
        thread.archived
            ? WorkspaceGlyph.archiveRestore
            : WorkspaceGlyph.archive,
        thread.archived ? '取消归档' : '归档',
        _ThreadAction.archive,
      ),
    ];
    final action = await showMobileSheet<_ThreadAction>(
      context,
      title: thread.title,
      content: (sheet) => SliverList.builder(
        itemCount: items.length,
        itemBuilder: (_, index) {
          final (glyph, label, value) = items[index];
          return MobileSheetAction(
            glyph: glyph,
            label: label,
            dividerAbove: index > 0,
            onTap: () => Navigator.pop(sheet, value),
          );
        },
      ),
    );
    if (action == null || !mounted) return;
    await _runForHost(
      hostId,
      (commands) => switch (action) {
        _ThreadAction.pin => commands.setPinned(thread.id, !thread.pinned),
        _ThreadAction.read => commands.markRead(thread.id, thread.unread),
        _ThreadAction.archive => commands.archive(thread.id, !thread.archived),
      },
    );
  }

  Future<void> _showProjectActions(MobileProjectSummary project) async {
    final items = [
      if (widget.onNewThread != null)
        (WorkspaceGlyph.compose, '新建会话', _ProjectAction.newThread),
      if (widget.onManageWorktrees != null)
        (WorkspaceGlyph.folderOpen, '管理 worktree', _ProjectAction.worktrees),
      if (widget.onRenameProject != null)
        (WorkspaceGlyph.pencil, '重命名项目', _ProjectAction.rename),
      if (widget.onRemoveProject != null)
        (WorkspaceGlyph.archive, '从列表移除', _ProjectAction.remove),
    ];
    if (items.isEmpty) return;
    final action = await showMobileSheet<_ProjectAction>(
      context,
      title: project.name,
      content: (sheet) => SliverList.builder(
        itemCount: items.length,
        itemBuilder: (_, index) {
          final (glyph, label, value) = items[index];
          return MobileSheetAction(
            glyph: glyph,
            label: label,
            dividerAbove: index > 0,
            onTap: () => Navigator.pop(sheet, value),
          );
        },
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _ProjectAction.newThread:
        widget.onNewThread?.call(project.id);
      case _ProjectAction.worktrees:
        widget.onManageWorktrees?.call(project);
      case _ProjectAction.rename:
        widget.onRenameProject?.call(project);
      case _ProjectAction.remove:
        widget.onRemoveProject?.call(project);
    }
  }

  Future<HostProjectBinding?> _pickBindingForGroup(
    LogicalProjectGroup group, {
    bool requireInteractive = true,
  }) async {
    if (group.bindings.length == 1) {
      final binding = group.primary;
      if (requireInteractive && !binding.host.isInteractive) return null;
      return binding;
    }
    return showLogicalProjectHostPicker(
      context,
      group: group,
      requireInteractive: requireInteractive,
    );
  }

  void _dispatchLogicalProjectAction(
    _ProjectAction action,
    HostProjectBinding binding,
  ) {
    final hostId = binding.host.id;
    final project = binding.project;
    switch (action) {
      case _ProjectAction.newThread:
        if (widget.onNewThreadOnHost case final callback?) {
          callback(hostId, project.id);
        } else if (binding.host.isLocal) {
          widget.onNewThread?.call(project.id);
        }
      case _ProjectAction.worktrees:
        if (widget.onManageWorktreesOnHost case final callback?) {
          callback(hostId, project);
        } else if (binding.host.isLocal) {
          widget.onManageWorktrees?.call(project);
        }
      case _ProjectAction.rename:
        if (widget.onRenameProjectOnHost case final callback?) {
          callback(hostId, project);
        } else if (binding.host.isLocal) {
          widget.onRenameProject?.call(project);
        }
      case _ProjectAction.remove:
        if (widget.onRemoveProjectOnHost case final callback?) {
          callback(hostId, project);
        } else if (binding.host.isLocal) {
          widget.onRemoveProject?.call(project);
        }
    }
  }

  Future<void> _handleLogicalProjectNewThread(LogicalProjectGroup group) async {
    final binding = await _pickBindingForGroup(group, requireInteractive: true);
    if (!mounted || binding == null) return;
    _dispatchLogicalProjectAction(_ProjectAction.newThread, binding);
  }

  Future<void> _showLogicalProjectActions(LogicalProjectGroup group) async {
    final items = [
      if (_hasNewThreadAction)
        (WorkspaceGlyph.compose, '新建会话', _ProjectAction.newThread),
      if (_hasWorktreesAction)
        (WorkspaceGlyph.folderOpen, '管理 worktree', _ProjectAction.worktrees),
      if (_hasRenameAction)
        (WorkspaceGlyph.pencil, '重命名项目', _ProjectAction.rename),
      if (_hasRemoveAction)
        (WorkspaceGlyph.archive, '从列表移除', _ProjectAction.remove),
    ];
    if (items.isEmpty) return;
    final action = await showMobileSheet<_ProjectAction>(
      context,
      title: group.name,
      content: (sheet) => SliverList.builder(
        itemCount: items.length,
        itemBuilder: (_, index) {
          final (glyph, label, value) = items[index];
          return MobileSheetAction(
            glyph: glyph,
            label: label,
            dividerAbove: index > 0,
            onTap: () => Navigator.pop(sheet, value),
          );
        },
      ),
    );
    if (!mounted || action == null) return;
    final binding = await _pickBindingForGroup(group, requireInteractive: true);
    if (!mounted || binding == null) return;
    _dispatchLogicalProjectAction(action, binding);
  }

  Future<void> _showOptions() async {
    final canMarkAllRead = _isMultiHost
        ? widget.multiHost!.allThreads.any(
            (item) =>
                item.thread.unread &&
                item.host.isInteractive &&
                _canEditHost(item.host.id),
          )
        : _canEdit &&
              (widget.snapshot?.threads.any((thread) => thread.unread) ??
                  false);
    final markAll = await showSidebarOptions(
      context,
      current: _arrangement,
      canMarkAllRead: canMarkAllRead,
      onChanged: (arrangement) {
        if (mounted) setState(() => _arrangement = arrangement);
      },
    );
    if (mounted && markAll == true) {
      await _runMarkAllRead();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isIOS = theme.platform == TargetPlatform.iOS;
    final isAndroid = theme.platform == TargetPlatform.android;
    final colors = theme.brightness == Brightness.dark
        ? pigcodeDark
        : pigcodeLight;
    final size = isAndroid ? 48.0 : 44.0;
    final headerInset = (56 - size) / 2;
    final textScaler = MediaQuery.textScalerOf(context);
    final pinnedHeadingTrim = isAndroid
        ? ((32 - textScaler.scale(13) * 1.45) / 2).clamp(0.0, 6.0)
        : 0.0;

    // 对齐系统字体的字形基线，点击区域仍由原来的按钮布局决定。
    Widget alignedLabel(Widget child, Offset offset) =>
        isIOS ? Transform.translate(offset: offset, child: child) : child;

    TextStyle labelStyle(
      double fontSize, {
      Color? color,
      FontWeight fontWeight = FontWeight.w400,
      double? letterSpacing,
    }) => theme.textTheme.bodyMedium!.copyWith(
      color: color,
      fontSize: fontSize,
      fontWeight: fontWeight,
      height: 1.45,
      letterSpacing: letterSpacing ?? (isIOS ? -.24 : 0),
      leadingDistribution: TextLeadingDistribution.even,
      locale: const Locale('zh', 'CN'),
    );

    Widget line(String text, TextStyle style) => SizedBox(
      height: textScaler.scale(style.fontSize!) * 1.45,
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Text(
          text,
          style: style,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );

    final connectionText = widget.online
        ? '已连接'
        : widget.connectionLabel?.split(' · ').first ?? '电脑离线';
    final isMultiHost = _isMultiHost;
    final multiHost = widget.multiHost;
    final snapshot = widget.snapshot;
    final projects = snapshot?.projects ?? const <MobileProjectSummary>[];
    final names = {for (final project in projects) project.id: project.name};
    final logicalGroups = isMultiHost
        ? groupLogicalProjects(multiHost!.allProjectBindings)
        : const <LogicalProjectGroup>[];
    final groupByHostProject = <(String, String), LogicalProjectGroup>{};
    final groupByKey = <String, LogicalProjectGroup>{};
    final rawProjectNames = <(String, String), String>{};
    if (isMultiHost) {
      for (final group in logicalGroups) {
        groupByKey[group.key] = group;
        for (final binding in group.bindings.values) {
          groupByHostProject[(binding.host.id, binding.project.id)] = group;
        }
      }
      for (final binding in multiHost!.allProjectBindings) {
        rawProjectNames[(binding.host.id, binding.project.id)] =
            binding.project.name;
      }
    }

    final allItems = <_SidebarThreadItem>[
      if (isMultiHost)
        for (final entry in multiHost!.allThreads)
          () {
            final hostId = entry.host.id;
            final thread = entry.thread;
            final rawName = rawProjectNames[(hostId, thread.projectId)];
            final directGroup = groupByHostProject[(hostId, thread.projectId)];
            final fallbackGroup =
                directGroup ??
                (rawName != null
                    ? groupByKey[normalizeLogicalProjectKey(rawName)]
                    : null);
            return (
              hostId: hostId,
              host: entry.host,
              thread: thread,
              projectName: fallbackGroup?.name ?? rawName,
              groupKey: fallbackGroup?.key ?? '$hostId:${thread.projectId}',
            );
          }()
      else
        for (final thread in snapshot?.threads ?? const <MobileThreadSummary>[])
          (
            hostId: localHostId,
            host: null,
            thread: thread,
            projectName: names[thread.projectId],
            groupKey: thread.projectId,
          ),
    ];

    final hasAnySnapshot = isMultiHost
        ? multiHost!.hasAnySnapshot
        : snapshot != null;

    final shown = allItems.where((item) {
      final thread = item.thread;
      if (thread.archived != _arrangement.archived) return false;
      if (!_arrangement.archived &&
          !_arrangement.filters.contains(_category(thread)) &&
          !(_arrangement.filters.contains(SidebarCategory.unread) &&
              thread.unread)) {
        return false;
      }
      if (_query.isEmpty) return true;
      return thread.title.toLowerCase().contains(_query) ||
          (item.projectName ?? '').toLowerCase().contains(_query) ||
          (item.host?.name.toLowerCase().contains(_query) ?? false);
    }).toList();
    shown.sort((a, b) {
      final rank = switch (_arrangement.sort) {
        SidebarSort.recent => 0,
        SidebarSort.title => a.thread.title.toLowerCase().compareTo(
          b.thread.title.toLowerCase(),
        ),
        SidebarSort.status => _category(
          a.thread,
        ).index.compareTo(_category(b.thread).index),
      };
      if (rank != 0) return rank;
      final updated = b.thread.updatedAt.compareTo(a.thread.updatedAt);
      if (updated != 0) return updated;
      final idCmp = a.thread.id.compareTo(b.thread.id);
      return idCmp == 0 ? a.hostId.compareTo(b.hostId) : idCmp;
    });
    final pinned = shown
        .where((item) => item.thread.pinned && !item.thread.archived)
        .toList();
    final matchingGroups = shown.map((item) => item.groupKey).toSet();
    final grouped = <String, List<_SidebarThreadItem>>{};
    final now = DateTime.now();
    for (final item in shown) {
      final thread = item.thread;
      if (!thread.pinned || thread.archived) {
        final group = switch (_arrangement.grouping) {
          SidebarGrouping.project => item.groupKey,
          SidebarGrouping.time => _timeGroup(thread, now),
          SidebarGrouping.status =>
            thread.unread && _category(thread) == SidebarCategory.unread
                ? '需要处理'
                : sidebarCategoryLabels[_category(thread)]!,
        };
        grouped.putIfAbsent(group, () => []).add(item);
      }
    }

    Widget row(_SidebarThreadItem item, {bool nested = false}) {
      final thread = item.thread;
      final host = item.host;
      final hostLive = isMultiHost
          ? (widget.online && (multiHost!.entryOf(item.hostId)?.live ?? false))
          : widget.online;
      final marker = hostLive ? threadMarker(thread) : null;
      final markerColor = switch (thread.status) {
        MobileThreadStatus.failed => colors.error,
        MobileThreadStatus.waitingApproval => colors.attention,
        MobileThreadStatus.running ||
        MobileThreadStatus.queued => colors.running,
        _ => colors.muted,
      };
      final selected = widget.selectedThreadRef != null
          ? widget.selectedThreadRef!.hostId == item.hostId &&
                widget.selectedThreadRef!.id == thread.id
          : item.hostId == localHostId && widget.selectedId == thread.id;
      final titleStyle = TextStyle(
        fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
        color: thread.archived ? colors.muted : colors.foreground,
        letterSpacing: isIOS ? -.29 : 0,
      );
      final canEditRow = _canEditHost(item.hostId);
      return Semantics(
        selected: selected,
        button: true,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              final ref = HostScopedId(item.hostId, thread.id);
              if (widget.onSelectScoped case final selectScoped?) {
                selectScoped(ref);
              } else {
                widget.onSelect(thread.id);
              }
            },
            onLongPress: canEditRow
                ? () => _showActions(item.hostId, thread)
                : null,
            child: Ink(
              decoration: BoxDecoration(
                color: selected ? colors.selected : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Padding(
                  padding: EdgeInsetsDirectional.fromSTEB(
                    nested ? 40 : 12,
                    4,
                    12,
                    4,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (nested)
                              alignedLabel(
                                Text(
                                  thread.title,
                                  style: titleStyle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const Offset(0, -1 / 3),
                              )
                            else
                              line(
                                thread.title,
                                labelStyle(15).merge(titleStyle),
                              ),
                            if (isMultiHost && host != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 1),
                                child: SidebarThreadHostMeta(
                                  host: host,
                                  online: widget.online,
                                  prefixText: nested ? null : item.projectName,
                                ),
                              )
                            else if (item.projectName case final project?
                                when !nested)
                              line(
                                project,
                                labelStyle(
                                  12,
                                  color: colors.muted,
                                  letterSpacing: isIOS ? -.039 : 0,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (marker != null) ...[
                        const SizedBox(width: 10),
                        if (thread.status == MobileThreadStatus.running)
                          Semantics(
                            label: marker,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              child: MobileRunningDotMatrix(
                                color: colors.statusAccent,
                              ),
                            ),
                          )
                        else if (marker == '未读')
                          Semantics(
                            label: marker,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              child: MobileStatusDot(color: colors.readyMark),
                            ),
                          )
                        else
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: switch (thread.status) {
                                MobileThreadStatus.failed => colors.errorTint,
                                MobileThreadStatus.waitingApproval =>
                                  colors.attentionTint,
                                _ => markerColor.withValues(alpha: .12),
                              },
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              child: line(
                                marker,
                                labelStyle(
                                  12,
                                  color: markerColor,
                                  fontWeight: FontWeight.w500,
                                  letterSpacing: isIOS ? -.24 : -.039,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget groupLabel(String label, {bool withOptions = false}) => Padding(
      padding: const EdgeInsetsDirectional.only(start: 12, end: 2),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          // 文字按 Android 的字形基线上移留出空间，块高仍按原型保留 40。
          minHeight: withOptions ? 46 : 40,
        ),
        child: Row(
          children: [
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(
                  top: withOptions ? 8 : 8 + pinnedHeadingTrim,
                ),
                child: withOptions
                    ? line(label, labelStyle(13, color: colors.muted))
                    : alignedLabel(
                        line(label, labelStyle(13, color: colors.muted)),
                        const Offset(0, 1 / 3),
                      ),
              ),
            ),
            if (withOptions &&
                widget.onOpenProjects != null &&
                !_arrangement.archived &&
                _arrangement.grouping == SidebarGrouping.project)
              Padding(
                padding: EdgeInsetsDirectional.only(
                  end: 2,
                  bottom: size == 48 ? 2 : 1,
                ),
                child: Align(
                  alignment: AlignmentDirectional.bottomCenter,
                  child: SizedBox(
                    height: size < 46 ? size : 46,
                    child: TextButton(
                      key: SidebarMenu.manageProjectsButtonKey,
                      style: TextButton.styleFrom(
                        minimumSize: Size(40, size < 46 ? size : 46),
                        padding: EdgeInsetsDirectional.only(
                          start: 6,
                          end: 6,
                          top: size == 48 ? 8 : 7,
                        ),
                        foregroundColor: colors.muted,
                        textStyle: labelStyle(
                          12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      onPressed: widget.onOpenProjects,
                      child: const Text('管理'),
                    ),
                  ),
                ),
              ),
            if (withOptions &&
                widget.online &&
                widget.onAddProject != null &&
                !_arrangement.archived &&
                _arrangement.grouping == SidebarGrouping.project)
              SizedBox.square(
                dimension: size < 46 ? size : 46,
                child: IconButton(
                  key: SidebarMenu.addProjectButtonKey,
                  tooltip: '添加项目',
                  color: colors.muted,
                  padding: EdgeInsetsDirectional.only(
                    end: 4,
                    bottom: size == 48 ? 10 : 9,
                  ),
                  alignment: AlignmentDirectional.bottomEnd,
                  icon: const WorkspaceIcon(WorkspaceGlyph.plus, size: 18),
                  onPressed: widget.onAddProject,
                ),
              ),
            if (withOptions)
              SizedBox.square(
                // 原型的分组标题高 46，图标保持原位置。
                dimension: size < 46 ? size : 46,
                child: IconButton(
                  tooltip: '分组和筛选',
                  color: !_all || _arrangement.archived
                      ? colors.running
                      : colors.muted,
                  padding: EdgeInsetsDirectional.only(
                    end: 8,
                    bottom: size == 48 ? 10 : 9,
                  ),
                  alignment: AlignmentDirectional.bottomEnd,
                  icon: const WorkspaceIcon(WorkspaceGlyph.sliders, size: 18),
                  onPressed: _showOptions,
                ),
              ),
          ],
        ),
      ),
    );

    final header = <Widget>[
      Padding(
        padding: EdgeInsetsDirectional.fromSTEB(
          20,
          headerInset + 3,
          8,
          headerInset - 3,
        ),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: alignedLabel(
                  Text(
                    'Pigcode',
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontSize: 22,
                      fontWeight: FontWeight.w500,
                      height: 1.45,
                      letterSpacing: isAndroid ? -.24 : null,
                      leadingDistribution: TextLeadingDistribution.even,
                    ),
                  ),
                  const Offset(1, -1),
                ),
              ),
            ),
            SizedBox.square(
              dimension: size,
              child: IconButton(
                tooltip: _searching ? '关闭搜索' : '搜索会话',
                padding: EdgeInsetsDirectional.only(
                  end: _searching ? 12 : 10.5,
                ),
                alignment: AlignmentDirectional.centerEnd,
                icon: _searching
                    ? const Icon(Icons.close, size: 18)
                    : const WorkspaceIcon(WorkspaceGlyph.search, size: 21),
                onPressed: () => setState(() {
                  _searching = !_searching;
                  if (!_searching) _query = '';
                }),
              ),
            ),
          ],
        ),
      ),
      if (isMultiHost)
        SidebarHostsStatusPill(
          key: SidebarMenu.hostsStatusPillKey,
          data: multiHost!,
          online: widget.online,
          onTap: () => unawaited(
            showMultiHostStatusSheet(
              context,
              catalog: multiHost.catalog,
              entriesByHost: multiHost.entriesByHost,
              online: widget.online,
            ),
          ),
        ),
      if (_searching)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: MobileGlassSurface(
            borderRadius: const BorderRadius.all(Radius.circular(14)),
            blurSigma: 14,
            useNativeGlass: widget.active,
            child: Material(
              type: MaterialType.transparency,
              child: TextField(
                autofocus: true,
                onChanged: (value) =>
                    setState(() => _query = value.trim().toLowerCase()),
                textInputAction: TextInputAction.search,
                decoration: const InputDecoration(
                  hintText: '搜索项目或会话',
                  prefixIcon: Icon(Icons.search, size: 20),
                  border: InputBorder.none,
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                ),
              ),
            ),
          ),
        ),
    ];
    Widget buildNavMenuRow({
      required Key itemKey,
      required Widget icon,
      required String label,
      required VoidCallback onTap,
      int countBadge = 0,
      bool muted = false,
      bool highlightDot = false,
    }) {
      final inkColor = muted ? colors.muted : colors.foreground;
      return Semantics(
        button: true,
        child: Material(
          key: itemKey,
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(12),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 20,
                      child: Center(
                        child: IconTheme(
                          data: IconThemeData(size: 19, color: inkColor),
                          child: icon,
                        ),
                      ),
                    ),
                    const SizedBox(width: 11),
                    Expanded(
                      child: alignedLabel(
                        Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: labelStyle(
                            15.5,
                            color: inkColor,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const Offset(0, -1 / 3),
                      ),
                    ),
                    if (countBadge > 0) ...[
                      const SizedBox(width: 8),
                      Container(
                        height: 20,
                        padding: const EdgeInsets.symmetric(horizontal: 7),
                        decoration: BoxDecoration(
                          color: highlightDot
                              ? colors.running.withValues(alpha: 0.14)
                              : colors.field,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          countBadge > 99 ? '99+' : '$countBadge',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: highlightDot ? colors.running : colors.muted,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ] else if (highlightDot) ...[
                      const SizedBox(width: 8),
                      MobileStatusDot(color: colors.running),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final hasNavMenu =
        _query.isEmpty &&
        (widget.onNewThread != null ||
            widget.onOpenSchedules != null ||
            widget.onOpenPlugins != null ||
            widget.onOpenAgents != null);

    final content = <Widget>[
      for (final item in <Widget>[
        if (hasNavMenu) ...[
          if (widget.onNewThread case final create?)
            buildNavMenuRow(
              itemKey: SidebarMenu.newThreadMenuKey,
              icon: const WorkspaceIcon(WorkspaceGlyph.compose, size: 19),
              label: '新会话',
              onTap: () => create(null),
            ),
          if (widget.onOpenSchedules case final openSchedules?)
            buildNavMenuRow(
              itemKey: SidebarMenu.schedulesMenuKey,
              icon: const Icon(Icons.schedule_outlined, size: 19),
              label: '定时任务',
              muted: !widget.online,
              countBadge: widget.activeScheduleCount,
              onTap: openSchedules,
            ),
          if (widget.onOpenPlugins case final openPlugins?)
            buildNavMenuRow(
              itemKey: SidebarMenu.pluginsMenuKey,
              icon: const Icon(Icons.extension_outlined, size: 19),
              label: '插件管理',
              muted: !widget.online,
              countBadge: widget.pluginUpdateCount,
              highlightDot: widget.pluginUpdateCount > 0,
              onTap: openPlugins,
            ),
          if (widget.onOpenAgents case final openAgents?)
            buildNavMenuRow(
              itemKey: SidebarMenu.agentsMenuKey,
              icon: const WorkspaceIcon(WorkspaceGlyph.bot, size: 19),
              label: 'Agent 实例',
              muted: !widget.online,
              onTap: openAgents,
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
            child: Divider(height: 1, color: colors.divider),
          ),
        ],
        if (pinned.isNotEmpty) ...[
          groupLabel('置顶'),
          for (final item in pinned) row(item),
        ],
        groupLabel(
          _arrangement.archived
              ? '已归档'
              : _arrangement.grouping == SidebarGrouping.project
              ? '项目'
              : '会话',
          withOptions: true,
        ),
        if (_arrangement.grouping == SidebarGrouping.project && isMultiHost)
          for (final group in logicalGroups)
            if (matchingGroups.contains(group.key) ||
                (!_arrangement.archived &&
                    _all &&
                    (group.name.toLowerCase().contains(_query) ||
                        group.hosts.any(
                          (h) => h.name.toLowerCase().contains(_query),
                        )))) ...[
              if (_arrangement.archived)
                ListTile(title: Text(group.name), dense: true)
              else
                Builder(
                  builder: (_) {
                    final hasInteractiveHost = group.hosts.any(
                      (host) => host.isInteractive,
                    );
                    final canManageGroup =
                        widget.online &&
                        hasInteractiveHost &&
                        (_hasWorktreesAction ||
                            _hasRenameAction ||
                            _hasRemoveAction);
                    final canNewThread =
                        widget.online &&
                        hasInteractiveHost &&
                        _hasNewThreadAction;
                    return Row(
                      children: [
                        Expanded(
                          child: InkWell(
                            onTap: () => setState(() {
                              if (!_collapsed.remove(group.key)) {
                                _collapsed.add(group.key);
                              }
                            }),
                            onLongPress: (canManageGroup || canNewThread)
                                ? () => _showLogicalProjectActions(group)
                                : null,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 44),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 7,
                                ),
                                child: Row(
                                  children: [
                                    IconTheme(
                                      data: IconThemeData(
                                        color: colors.secondaryText,
                                      ),
                                      child: WorkspaceIcon(
                                        _collapsed.contains(group.key)
                                            ? WorkspaceGlyph.folder
                                            : WorkspaceGlyph.folderOpen,
                                        size: 18,
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Flexible(
                                      child: alignedLabel(
                                        Text(
                                          group.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: labelStyle(15),
                                        ),
                                        const Offset(0, -1 / 3),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    SidebarProjectHostDots(
                                      hosts: group.hosts,
                                      online: widget.online,
                                    ),
                                    const SizedBox(width: 8),
                                    IconTheme(
                                      data: IconThemeData(color: colors.faint),
                                      child: RotatedBox(
                                        quarterTurns:
                                            _collapsed.contains(group.key)
                                            ? 3
                                            : 0,
                                        child: const WorkspaceIcon(
                                          WorkspaceGlyph.chevronDown,
                                          size: 14,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (canManageGroup)
                          SizedBox.square(
                            dimension: size < 40 ? size : 40,
                            child: IconButton(
                              key: ValueKey(
                                'sidebar-project-more-${group.key}',
                              ),
                              tooltip: '${group.name}更多操作',
                              onPressed: () =>
                                  _showLogicalProjectActions(group),
                              color: colors.muted,
                              padding: EdgeInsets.zero,
                              icon: const Icon(Icons.more_horiz, size: 18),
                            ),
                          ),
                        if (canNewThread)
                          SizedBox.square(
                            dimension: size < 44 ? size : 44,
                            child: IconButton(
                              key: ValueKey('sidebar-project-new-${group.key}'),
                              tooltip: '在${group.name}新建会话',
                              onPressed: () =>
                                  _handleLogicalProjectNewThread(group),
                              color: colors.muted,
                              padding: const EdgeInsetsDirectional.only(end: 9),
                              alignment: AlignmentDirectional.centerEnd,
                              icon: const WorkspaceIcon(
                                WorkspaceGlyph.plus,
                                size: 18,
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              if (_arrangement.archived ||
                  !_collapsed.contains(group.key) ||
                  _query.isNotEmpty)
                for (final item
                    in grouped[group.key] ?? const <_SidebarThreadItem>[])
                  row(item, nested: true),
            ],
        if (_arrangement.grouping == SidebarGrouping.project && !isMultiHost)
          for (final project in projects)
            if (matchingGroups.contains(project.id) ||
                (!_arrangement.archived &&
                    _all &&
                    project.name.toLowerCase().contains(_query))) ...[
              if (_arrangement.archived)
                ListTile(title: Text(project.name), dense: true)
              else
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => setState(() {
                          if (!_collapsed.remove(project.id)) {
                            _collapsed.add(project.id);
                          }
                        }),
                        onLongPress:
                            widget.online &&
                                (widget.onRenameProject != null ||
                                    widget.onRemoveProject != null ||
                                    widget.onManageWorktrees != null)
                            ? () => _showProjectActions(project)
                            : null,
                        child: ConstrainedBox(
                          // 原型项目行高 44；Android 的 48 触区由相邻留白承担。
                          constraints: const BoxConstraints(minHeight: 44),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 7,
                            ),
                            child: Row(
                              children: [
                                IconTheme(
                                  data: IconThemeData(
                                    color: colors.secondaryText,
                                  ),
                                  child: WorkspaceIcon(
                                    _collapsed.contains(project.id)
                                        ? WorkspaceGlyph.folder
                                        : WorkspaceGlyph.folderOpen,
                                    size: 18,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Flexible(
                                  child: alignedLabel(
                                    Text(
                                      project.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: labelStyle(15),
                                    ),
                                    const Offset(0, -1 / 3),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                IconTheme(
                                  data: IconThemeData(color: colors.faint),
                                  child: RotatedBox(
                                    quarterTurns:
                                        _collapsed.contains(project.id) ? 3 : 0,
                                    child: const WorkspaceIcon(
                                      WorkspaceGlyph.chevronDown,
                                      size: 14,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (widget.onNewThread case final create?)
                      SizedBox.square(
                        dimension: size < 44 ? size : 44,
                        child: IconButton(
                          tooltip: '在${project.name}新建会话',
                          onPressed: () => create(project.id),
                          color: colors.muted,
                          padding: const EdgeInsetsDirectional.only(end: 9),
                          alignment: AlignmentDirectional.centerEnd,
                          icon: const WorkspaceIcon(
                            WorkspaceGlyph.plus,
                            size: 18,
                          ),
                        ),
                      ),
                  ],
                ),
              if (_arrangement.archived ||
                  !_collapsed.contains(project.id) ||
                  _query.isNotEmpty)
                for (final item
                    in grouped[project.id] ?? const <_SidebarThreadItem>[])
                  row(item, nested: true),
            ],
        if (_arrangement.grouping != SidebarGrouping.project)
          for (final label
              in _arrangement.grouping == SidebarGrouping.time
                  ? _timeGroups
                  : const ['需要处理', '出错', '进行中', '已完成'])
            if (grouped[label] case final items?) ...[
              ListTile(title: Text(label), dense: true),
              for (final item in items) row(item),
            ],
        if (hasAnySnapshot && shown.isEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              _query.isNotEmpty
                  ? '没有匹配的会话'
                  : _arrangement.archived
                  ? '没有已归档的会话'
                  : _attention
                  ? '没有需要处理的会话'
                  : '没有会话',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.secondaryText,
              ),
            ),
          ),
      ])
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: item,
        ),
    ];
    final footer = Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              label: widget.onSwitchComputer != null ? '切换或管理电脑' : '管理电脑',
              child: MobileGlassSurface(
                blurSigma: 16,
                useNativeGlass: widget.active,
                child: Material(
                  type: MaterialType.transparency,
                  shape: const StadiumBorder(),
                  child: TextButton(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 50),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 6,
                      ),
                      foregroundColor: colors.foreground,
                      textStyle: labelStyle(14),
                    ),
                    onPressed: widget.onSwitchComputer ?? widget.onComputers,
                    child: Row(
                      children: [
                        IconTheme(
                          data: IconThemeData(color: colors.secondaryText),
                          child: const WorkspaceIcon(
                            WorkspaceGlyph.laptop,
                            size: 18,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: LayoutBuilder(
                            builder: (context, constraints) => Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 6,
                              children: [
                                MobileStatusDot(
                                  color: widget.online
                                      ? colors.readyMark
                                      : colors.faint,
                                ),
                                Flexible(
                                  child: Text(
                                    widget.computerName,
                                    overflow: TextOverflow.ellipsis,
                                    maxLines: 1,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w500,
                                      letterSpacing: isAndroid ? .2 : null,
                                    ),
                                  ),
                                ),
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: constraints.maxWidth * .55,
                                  ),
                                  child: Text(
                                    connectionText,
                                    style: TextStyle(color: colors.muted),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (widget.onSwitchComputer != null) ...[
                          const SizedBox(width: 2),
                          Icon(
                            Icons.unfold_more_rounded,
                            size: 16,
                            color: colors.muted,
                          ),
                        ],
                        if (widget.otherComputersUrgentCount > 0) ...[
                          const SizedBox(width: 8),
                          Semantics(
                            label:
                                '其他电脑有 ${widget.otherComputersUrgentCount} 项待处理',
                            child: Container(
                              key: SidebarMenu.otherComputersBadgeKey,
                              height: 22,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                              ),
                              decoration: BoxDecoration(
                                color: colors.attentionTint,
                                borderRadius: BorderRadius.circular(11),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  MobileStatusDot(color: colors.attentionMark),
                                  const SizedBox(width: 4),
                                  Text(
                                    widget.otherComputersUrgentCount > 99
                                        ? '99+'
                                        : '${widget.otherComputersUrgentCount}',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: colors.attention,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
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
                ),
              ),
            ),
          ),
          if (widget.onSettings case final open?) ...[
            const SizedBox(width: 10),
            MobileGlassSurface(
              blurSigma: 16,
              useNativeGlass: widget.active,
              child: Material(
                type: MaterialType.transparency,
                shape: const CircleBorder(),
                child: SizedBox.square(
                  dimension: 50,
                  child: IconButton(
                    tooltip: '设置',
                    onPressed: open,
                    icon: const WorkspaceIcon(WorkspaceGlyph.settings),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
    return Material(
      color: colors.window,
      child: Focus(
        focusNode: widget.focusNode,
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxHeight < 320 || textScaler.scale(22) > 44) {
              return SafeArea(
                child: ListView(children: [...header, ...content, footer]),
              );
            }
            final mediaPadding = MediaQuery.paddingOf(context);
            final topFallback =
                mediaPadding.top +
                56 +
                (isMultiHost ? 44 : 0) +
                (_searching ? 56 : 0);
            final bottomFallback = mediaPadding.bottom + 68;
            final listTop = _headerHeight > 0 ? _headerHeight : topFallback;
            final listBottom =
                (_footerHeight > 0 ? _footerHeight : bottomFallback) + 12;

            return Stack(
              fit: StackFit.expand,
              children: [
                Positioned.fill(
                  child: ListView(
                    padding: EdgeInsets.only(top: listTop, bottom: listBottom),
                    children: content,
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: MobileTopGlassVeil(
                    height: listTop + 14,
                    color: colors.window,
                    statusBarHeight: MediaQuery.paddingOf(context).top,
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: MobileMeasureSize(
                    onChange: (measured) {
                      if (!mounted) return;
                      if ((_headerHeight - measured.height).abs() > 0.5) {
                        setState(() => _headerHeight = measured.height);
                      }
                    },
                    child: SafeArea(
                      bottom: false,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: header,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: MobileBottomGlassVeil(
                    height: listBottom + 10,
                    color: colors.window,
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: MobileMeasureSize(
                    onChange: (measured) {
                      if (!mounted) return;
                      if ((_footerHeight - measured.height).abs() > 0.5) {
                        setState(() => _footerHeight = measured.height);
                      }
                    },
                    child: SafeArea(top: false, child: footer),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
