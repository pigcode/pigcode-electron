import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:pigcode_client/pigcode_client.dart';

/// 某台主机上的具体项目绑定（用于跨主机逻辑项目归并）。
@immutable
final class HostProjectBinding {
  const HostProjectBinding({required this.host, required this.project});

  final MobileHostDescriptor host;
  final MobileProjectSummary project;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HostProjectBinding &&
          other.host == host &&
          other.project.id == project.id &&
          other.project.name == project.name;

  @override
  int get hashCode => Object.hash(host, project.id, project.name);

  @override
  String toString() =>
      'HostProjectBinding(host: ${host.id}, project: ${project.id})';
}

/// 跨主机逻辑项目分组：将不同主机上归一化名称相同的项目归并为统一入口。
@immutable
final class LogicalProjectGroup {
  LogicalProjectGroup({
    required this.key,
    required this.name,
    required this.primary,
    required Map<String, HostProjectBinding> bindings,
    required List<MobileHostDescriptor> hosts,
  }) : bindings = Map<String, HostProjectBinding>.unmodifiable(bindings),
       hosts = List<MobileHostDescriptor>.unmodifiable(hosts);

  /// 逻辑项目标识（归一化项目名，名称为空时回退至项目 id）。
  final String key;

  /// 显示名称（跟随主落点 [primary] 的项目名）。
  final String name;

  /// 默认落点绑定（优先级：本机 > 在线可交互 > 在线 > 首个绑定）。
  final HostProjectBinding primary;

  /// 按 `hostId` 索引的各主机实际项目绑定。
  final Map<String, HostProjectBinding> bindings;

  /// 拥有该项目的有序主机列表（与输入顺序一致且按 `hostId` 去重）。
  final List<MobileHostDescriptor> hosts;

  bool get isMultiHost => hosts.length > 1;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LogicalProjectGroup &&
          other.key == key &&
          other.name == name &&
          other.primary == primary &&
          mapEquals(other.bindings, bindings) &&
          listEquals(other.hosts, hosts);

  @override
  int get hashCode => Object.hash(
    key,
    name,
    primary,
    Object.hashAllUnordered(
      bindings.entries.map((entry) => Object.hash(entry.key, entry.value)),
    ),
    Object.hashAll(hosts),
  );

  @override
  String toString() =>
      'LogicalProjectGroup(key: $key, name: $name, hosts: ${hosts.length})';
}

/// 归一化项目名：去除首尾空白并转小写，用于跨主机同名项目归并。
String normalizeLogicalProjectKey(String name) => name.trim().toLowerCase();

int _primaryPriority(MobileHostDescriptor host) {
  if (host.id == localHostId) return 3;
  if (host.isInteractive) return 2;
  if (host.status.isOnline) return 1;
  return 0;
}

final class _MutableLogicalProjectGroup {
  _MutableLogicalProjectGroup({
    required this.key,
    required HostProjectBinding initial,
  }) : name = initial.project.name,
       primary = initial,
       bindings = <String, HostProjectBinding>{initial.host.id: initial},
       hosts = <MobileHostDescriptor>[initial.host];

  final String key;
  String name;
  HostProjectBinding primary;
  final Map<String, HostProjectBinding> bindings;
  final List<MobileHostDescriptor> hosts;

  LogicalProjectGroup build() => LogicalProjectGroup(
    key: key,
    name: name,
    primary: primary,
    bindings: bindings,
    hosts: hosts,
  );
}

/// 将多台主机上的项目列表按归一化名称归并为跨主机逻辑项目列表。
///
/// 保持分组与组内主机的首次出现顺序；同一主机在同一分组内重复出现时仅保留首个绑定；
/// 默认主落点优先级为：本机 > 在线可交互（connected && proxySupported）> 在线（connected）> 既有主落点。
List<LogicalProjectGroup> groupLogicalProjects(
  Iterable<HostProjectBinding> entries,
) {
  final groups = <String, _MutableLogicalProjectGroup>{};
  final ordered = <_MutableLogicalProjectGroup>[];

  for (final entry in entries) {
    final normalized = normalizeLogicalProjectKey(entry.project.name);
    final key = normalized.isEmpty ? entry.project.id : normalized;
    final existing = groups[key];
    if (existing == null) {
      final created = _MutableLogicalProjectGroup(key: key, initial: entry);
      groups[key] = created;
      ordered.add(created);
      continue;
    }

    if (existing.bindings.containsKey(entry.host.id)) {
      continue;
    }

    existing.bindings[entry.host.id] = entry;
    existing.hosts.add(entry.host);

    if (_primaryPriority(entry.host) >
        _primaryPriority(existing.primary.host)) {
      existing.primary = entry;
      existing.name = entry.project.name;
    }
  }

  return ordered.map((group) => group.build()).toList(growable: false);
}

/// 返回与桌面端 `tokens.css` 对齐的 6 色主机识别主色（用于圆点与强调色）。
Color hostBadgeDisplayColor(MobileHostBadgeColor color, Brightness brightness) {
  final isDark = brightness == Brightness.dark;
  return switch (color) {
    MobileHostBadgeColor.blue =>
      isDark ? const Color(0xFF60A5FA) : const Color(0xFF2563EB),
    MobileHostBadgeColor.green =>
      isDark ? const Color(0xFF4ADE80) : const Color(0xFF16A34A),
    MobileHostBadgeColor.amber =>
      isDark ? const Color(0xFFFBBF24) : const Color(0xFFD97706),
    MobileHostBadgeColor.violet =>
      isDark ? const Color(0xFFA78BFA) : const Color(0xFF7C3AED),
    MobileHostBadgeColor.rose =>
      isDark ? const Color(0xFFFB7185) : const Color(0xFFE11D48),
    MobileHostBadgeColor.slate =>
      isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569),
  };
}

/// 返回与桌面端 `--host-*-soft` 对齐的主机胶囊浅底色。
Color hostBadgeSoftBackgroundColor(
  MobileHostBadgeColor color,
  Brightness brightness,
) {
  final isDark = brightness == Brightness.dark;
  final alpha = switch (color) {
    MobileHostBadgeColor.amber => isDark ? 0.18 : 0.14,
    MobileHostBadgeColor.green ||
    MobileHostBadgeColor.slate => isDark ? 0.16 : 0.12,
    MobileHostBadgeColor.blue ||
    MobileHostBadgeColor.violet ||
    MobileHostBadgeColor.rose => isDark ? 0.18 : 0.12,
  };
  return hostBadgeDisplayColor(color, brightness).withValues(alpha: alpha);
}
