import 'package:flutter/material.dart';
import 'package:pigcode_client/pigcode_client.dart';

import 'logical_projects.dart';
import 'mobile_sheet.dart';
import 'multi_host_workspace.dart';
import 'theme_colors.dart';
import 'timeline/timeline_tokens.dart';
import 'workspace_icon.dart';

/// 返回主机类型对应的中文短标签。
String hostKindLabel(MobileHostKind kind) => switch (kind) {
  MobileHostKind.local => '本机',
  MobileHostKind.desktop => '桌面',
  MobileHostKind.headless => '无界面',
};

/// 返回主机状态对应的中文短标签。
String hostStatusLabel(MobileHostDescriptor host) {
  if (host.status == MobileHostStatus.connected) {
    return host.proxySupported ? '在线' : '需更新';
  }
  return switch (host.status) {
    MobileHostStatus.connected => '在线',
    MobileHostStatus.connecting => '连接中',
    MobileHostStatus.offline => '离线',
    MobileHostStatus.authFailed => '认证失败',
    MobileHostStatus.revoked => '已撤销',
    MobileHostStatus.incompatible => '需更新',
  };
}

/// 格式化主机的最近在线时间戳（毫秒 epoch）。
String formatHostLastConnectedAt(BuildContext context, int millis) {
  final seen = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
  final format = MaterialLocalizations.of(context);
  final time = format.formatTimeOfDay(TimeOfDay.fromDateTime(seen));
  final stamp = DateUtils.isSameDay(seen, DateTime.now())
      ? time
      : '${format.formatShortDate(seen)} $time';
  return '最后在线 $stamp';
}

/// 生成侧栏顶部多主机状态汇总文案。
String multiHostStatusSummaryLabel(
  MultiHostWorkspaceData data, {
  required bool online,
}) {
  final total = data.catalog.hosts.length;
  if (!online) {
    return '$total 台主机 · 离线缓存';
  }
  final offline = data.offlineCount;
  final updateRequired = data.updateRequiredCount;
  if (offline == 0 && updateRequired == 0) {
    return '$total 台主机全部在线';
  }
  final parts = <String>[
    '$total 台主机',
    if (offline > 0) '$offline 台离线',
    if (updateRequired > 0) '$updateRequired 台需更新',
  ];
  return parts.join(' · ');
}

/// 侧栏顶部主机状态汇总胶囊：仅在多主机模式展示，点击打开全部主机状态弹层。
class SidebarHostsStatusPill extends StatelessWidget {
  const SidebarHostsStatusPill({
    super.key,
    required this.data,
    required this.online,
    required this.onTap,
  });

  final MultiHostWorkspaceData data;
  final bool online;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final colors = brightness == Brightness.dark ? pigcodeDark : pigcodeLight;
    final label = multiHostStatusSummaryLabel(data, online: online);
    final hosts = data.catalog.hosts;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
      child: Semantics(
        button: true,
        label: '$label，点击查看全部主机状态',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(12),
            child: Ink(
              decoration: BoxDecoration(
                color: colors.panel,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: colors.divider),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 36),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      for (var i = 0; i < hosts.length && i < 6; i++) ...[
                        if (i > 0) const SizedBox(width: 4),
                        _HostColorDot(
                          color: hostBadgeDisplayColor(
                            hosts[i].badgeColor,
                            brightness,
                          ),
                          dimmed: !online || !hosts[i].isInteractive,
                          size: 6,
                        ),
                      ],
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: colors.secondaryText,
                            height: 1.35,
                            leadingDistribution: TextLeadingDistribution.even,
                            locale: const Locale('zh', 'CN'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 16,
                        color: colors.faint,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 逻辑项目标题旁的各绑定主机色点组。
class SidebarProjectHostDots extends StatelessWidget {
  const SidebarProjectHostDots({
    super.key,
    required this.hosts,
    required this.online,
  });

  final List<MobileHostDescriptor> hosts;
  final bool online;

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < hosts.length && i < 5; i++) ...[
          if (i > 0) const SizedBox(width: 3),
          _HostColorDot(
            color: hostBadgeDisplayColor(hosts[i].badgeColor, brightness),
            dimmed: !online || !hosts[i].isInteractive,
            size: 6,
          ),
        ],
      ],
    );
  }
}

/// 混排会话行内的紧凑主机徽章（色点 + 主机名 + 离线/需更新弱标签）。
class SidebarThreadHostMeta extends StatelessWidget {
  const SidebarThreadHostMeta({
    super.key,
    required this.host,
    required this.online,
    this.prefixText,
  });

  final MobileHostDescriptor host;
  final bool online;
  final String? prefixText;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final brightness = theme.brightness;
    final colors = brightness == Brightness.dark ? pigcodeDark : pigcodeLight;
    final dotColor = hostBadgeDisplayColor(host.badgeColor, brightness);
    final interactive = host.isInteractive;
    final badgeText = interactive
        ? host.name
        : '${host.name} · ${hostStatusLabel(host)}';
    final metaStyle = theme.textTheme.bodySmall?.copyWith(
      fontSize: 11.5,
      color: colors.muted,
      height: 1.35,
      leadingDistribution: TextLeadingDistribution.even,
      locale: const Locale('zh', 'CN'),
    );

    return Row(
      key: ValueKey('sidebar-host-badge-${host.id}'),
      mainAxisSize: MainAxisSize.min,
      children: [
        if (prefixText != null && prefixText!.isNotEmpty) ...[
          Flexible(
            child: Text(
              prefixText!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: metaStyle,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5),
            child: Text('·', style: metaStyle),
          ),
        ],
        _HostColorDot(
          color: dotColor,
          dimmed: !online || !interactive,
          size: 5.5,
        ),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            badgeText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: metaStyle?.copyWith(
              color: interactive ? colors.muted : colors.faint,
            ),
          ),
        ),
      ],
    );
  }
}

class _HostColorDot extends StatelessWidget {
  const _HostColorDot({
    required this.color,
    required this.dimmed,
    required this.size,
  });

  final Color color;
  final bool dimmed;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: dimmed ? color.withValues(alpha: 0.4) : color,
      ),
    ),
  );
}

class _HostStatusPill extends StatelessWidget {
  const _HostStatusPill({
    required this.label,
    required this.background,
    required this.foreground,
    this.horizontalPadding = 9,
  });

  final String label;
  final Color background;
  final Color foreground;
  final double horizontalPadding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: horizontalPadding,
          vertical: 3,
        ),
        child: Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            fontSize: 11.5,
            fontWeight: FontWeight.w500,
            color: foreground,
            height: 1.3,
            leadingDistribution: TextLeadingDistribution.even,
            locale: const Locale('zh', 'CN'),
          ),
        ),
      ),
    );
  }
}

/// 展示全部已配置主机及连接状态的底部弹层。
Future<void> showMultiHostStatusSheet(
  BuildContext context, {
  required MobileHostCatalog catalog,
  required Map<String, MultiHostSidebarEntry> entriesByHost,
  required bool online,
}) {
  final brightness = Theme.of(context).brightness;
  final colors = brightness == Brightness.dark ? pigcodeDark : pigcodeLight;
  final hosts = catalog.hosts;

  return showMobileSheet<void>(
    context,
    title: '主机状态',
    content: (sheet) => SliverList.separated(
      itemCount: hosts.length,
      separatorBuilder: (_, _) => Divider(height: 1, color: colors.divider),
      itemBuilder: (context, index) {
        final host = hosts[index];
        final entry = entriesByHost[host.id];
        final hasError = online && entry?.error != null && entry?.live != true;
        final String statusText;
        if (!online) {
          statusText = entry?.snapshot != null ? '只读快照' : '离线缓存';
        } else if (hasError) {
          statusText = '连接异常';
        } else {
          statusText = hostStatusLabel(host);
        }
        final dotColor = online
            ? hostBadgeDisplayColor(host.badgeColor, brightness)
            : colors.faint;
        final subtitleParts = <String>[
          hostKindLabel(host.kind),
          if (host.lastConnectedAt case final seen?)
            formatHostLastConnectedAt(context, seen),
          if (!online)
            '离线缓存'
          else if (hasError)
            entry!.error!
          else if (!host.isInteractive && entry?.snapshot != null)
            '只读快照',
        ];
        final (pillBg, pillFg) = _statusPillColors(
          host,
          brightness,
          online: online,
          hasError: hasError,
        );

        return ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              children: [
                _HostColorDot(
                  color: dotColor,
                  dimmed: !online || !host.isInteractive || hasError,
                  size: 8,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        host.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TimelineType.contentStyle(
                          colors.foreground,
                          weight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitleParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TimelineType.smallStyle(colors.muted),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                _HostStatusPill(
                  label: statusText,
                  background: pillBg,
                  foreground: pillFg,
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// 当逻辑项目同时绑定了 2 台及以上主机时，让用户显式选择目标主机。
Future<HostProjectBinding?> showLogicalProjectHostPicker(
  BuildContext context, {
  required LogicalProjectGroup group,
  bool requireInteractive = true,
}) {
  final brightness = Theme.of(context).brightness;
  final colors = brightness == Brightness.dark ? pigcodeDark : pigcodeLight;
  final hosts = group.hosts;

  return showMobileSheet<HostProjectBinding>(
    context,
    title: '选择目标主机',
    content: (sheet) => SliverList.separated(
      itemCount: hosts.length,
      separatorBuilder: (_, _) => Divider(height: 1, color: colors.divider),
      itemBuilder: (context, index) {
        final host = hosts[index];
        final binding = group.bindings[host.id];
        if (binding == null) return const SizedBox.shrink();
        final enabled = !requireInteractive || host.isInteractive;
        final statusText = hostStatusLabel(host);
        final dotColor = hostBadgeDisplayColor(host.badgeColor, brightness);
        final (pillBg, pillFg) = _statusPillColors(host, brightness);

        return Semantics(
          button: true,
          enabled: enabled,
          child: Opacity(
            opacity: enabled ? 1.0 : 0.48,
            child: InkWell(
              key: ValueKey('logical-project-host-${host.id}'),
              borderRadius: BorderRadius.circular(12),
              onTap: enabled ? () => Navigator.pop(sheet, binding) : null,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 54),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      _HostColorDot(
                        color: dotColor,
                        dimmed: !host.isInteractive,
                        size: 8,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              host.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TimelineType.contentStyle(
                                colors.foreground,
                                weight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              hostKindLabel(host.kind),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TimelineType.smallStyle(colors.muted),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      _HostStatusPill(
                        label: statusText,
                        background: pillBg,
                        foreground: pillFg,
                        horizontalPadding: 8,
                      ),
                      if (enabled) ...[
                        const SizedBox(width: 6),
                        IconTheme(
                          data: IconThemeData(color: colors.faint),
                          child: const RotatedBox(
                            quarterTurns: 3,
                            child: WorkspaceIcon(
                              WorkspaceGlyph.chevronDown,
                              size: 13,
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
        );
      },
    ),
  );
}

(Color, Color) _statusPillColors(
  MobileHostDescriptor host,
  Brightness brightness, {
  bool online = true,
  bool hasError = false,
}) {
  final colors = brightness == Brightness.dark ? pigcodeDark : pigcodeLight;
  if (!online) {
    return (colors.field, colors.muted);
  }
  if (hasError) {
    return (colors.errorTint, colors.error);
  }
  if (host.isInteractive) {
    return (colors.readyMark.withValues(alpha: 0.14), colors.online);
  }
  if ((host.status.isOnline && !host.proxySupported) ||
      host.status == MobileHostStatus.incompatible) {
    return (colors.attentionTint, colors.attention);
  }
  if (host.status == MobileHostStatus.authFailed ||
      host.status == MobileHostStatus.revoked) {
    return (colors.errorTint, colors.error);
  }
  if (host.status == MobileHostStatus.connecting) {
    return (colors.running.withValues(alpha: 0.12), colors.running);
  }
  return (colors.field, colors.muted);
}
