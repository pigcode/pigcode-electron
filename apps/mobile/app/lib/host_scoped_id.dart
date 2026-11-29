import 'package:flutter/foundation.dart';
import 'package:pigcode_client/pigcode_client.dart';

/// 跨主机复合主键：用 `(hostId, id)` 隔离多主机下可能冲突的会话、项目、草稿、缓存与 APNs 标识。
///
/// 本地主机（[localHostId]）在 [storageKey] / [wireThreadId] 中沿用纯 [id]，
/// 确保既有本地缓存、草稿与提醒路由完全向后兼容。
@immutable
final class HostScopedId {
  const HostScopedId(this.hostId, this.id);

  const HostScopedId.local(this.id) : hostId = localHostId;

  static const _wirePrefix = 'host:';

  final String hostId;
  final String id;

  bool get isLocal => hostId == localHostId;

  String get storageKey => isLocal ? id : '$_wirePrefix$hostId:$id';

  String get wireThreadId => storageKey;

  /// 解析 APNs / 代理协议中的线上传输标识（`host:<hostId>:<id>` 或本地纯 `<id>`）。
  ///
  /// 仅按 `host:` 之后的第一个 `:` 切分，从而无损保留 [id] 内部可能包含的冒号；
  /// 当 `hostId == localHostId` 时归一化为 [HostScopedId.local]。
  static HostScopedId parseWireThreadId(String raw) {
    if (raw.startsWith(_wirePrefix)) {
      final rest = raw.substring(_wirePrefix.length);
      final sep = rest.indexOf(':');
      if (sep > 0 && sep + 1 < rest.length) {
        final hostId = rest.substring(0, sep);
        final threadId = rest.substring(sep + 1);
        if (hostId == localHostId) {
          return HostScopedId.local(threadId);
        }
        return HostScopedId(hostId, threadId);
      }
    }
    return HostScopedId.local(raw);
  }

  static HostScopedId parseStorageKey(String raw) => parseWireThreadId(raw);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HostScopedId && other.hostId == hostId && other.id == id;

  @override
  int get hashCode => Object.hash(hostId, id);

  @override
  String toString() => storageKey;
}
