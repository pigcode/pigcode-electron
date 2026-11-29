import 'dart:convert';

import 'package:pigcode_client/pigcode_client.dart';

import 'host_scoped_connection.dart';
import 'host_scoped_id.dart';
import 'mobile_secure_storage.dart';

abstract interface class JournalCommand {
  String get commandId;
  String get slot;
  Map<String, Object?> toJson();
}

/// Stores commands that the user submitted and whose result is still unknown.
///
/// 键结构包含 `computerKey`、`deviceId` 与 base64url 编码后的会话存储键；
/// 跨主机场景请使用 [MobileCommandJournal.scoped]，确保本地与远程同 `threadId` 互不冲突，
/// 且 [clearForComputer] 会一次性清理该电脑下所有本地与远程主机的未决命令。
class MobileCommandJournal<T extends JournalCommand> {
  MobileCommandJournal(
    MobileConnection connection,
    String threadId,
    T Function(String slot, Map<String, dynamic> data) decode,
  ) : this._(
        connection,
        HostScopedId(hostIdOfConnection(connection), threadId).storageKey,
        decode,
      );

  /// 按 [HostScopedId] 隔离跨主机命令日志；本地主机沿用既有纯 `threadId` 槽位保持兼容。
  MobileCommandJournal.scoped(
    MobileConnection connection,
    HostScopedId thread,
    T Function(String slot, Map<String, dynamic> data) decode,
  ) : this._(connection, thread.storageKey, decode);

  MobileCommandJournal._(
    MobileConnection connection,
    String storageKey,
    this.decode,
  ) : _computerKey = connection.computer.computerKey,
      _lease = ComputerStorageLease(connection.computer.computerKey),
      _threadPrefix =
          '${_computerPrefix(connection.computer.computerKey)}${connection.deviceId}.${base64Url.encode(utf8.encode(storageKey))}.';

  static const _prefix = 'pigcode.mobile.command.v1.';
  final String _computerKey;
  final ComputerStorageLease _lease;
  final String _threadPrefix;
  final T Function(String slot, Map<String, dynamic> data) decode;

  static String _computerPrefix(String computerKey) => '$_prefix$computerKey.';

  static Future<void> clearForComputer(String computerKey) {
    invalidateComputerStorage(computerKey);
    return withComputerStorage(
      computerKey,
      () => deleteSecurePrefix(_computerPrefix(computerKey)),
    );
  }

  static Future<void> clearOnInstall() => deleteSecurePrefix(_prefix);

  T _parse(String slot, String value) =>
      decode(slot, jsonDecode(value) as Map<String, dynamic>);

  Future<T?> _read(String slot) async {
    final raw = await mobileSecureStorage.read(key: '$_threadPrefix$slot');
    return raw == null ? null : _parse(slot, raw);
  }

  Future<T?> read(String slot) => withComputerStorage(_computerKey, () async {
    if (!_lease.valid) return null;
    final result = await _read(slot);
    return _lease.valid ? result : null;
  });

  Future<List<T>> readMatching(String prefix) =>
      withComputerStorage(_computerKey, () async {
        if (!_lease.valid) return [];
        final entries = await mobileSecureStorage.readAll();
        if (!_lease.valid) return [];
        return [
          for (final entry in entries.entries)
            if (entry.key.startsWith('$_threadPrefix$prefix'))
              _parse(entry.key.substring(_threadPrefix.length), entry.value),
        ];
      });

  Future<T> reserve(T command) => withComputerStorage(_computerKey, () async {
    if (!_lease.valid) throw StateError('Computer authorization changed');
    final existing = await _read(command.slot);
    if (!_lease.valid) throw StateError('Computer authorization changed');
    if (existing != null) return existing;
    await mobileSecureStorage.write(
      key: '$_threadPrefix${command.slot}',
      value: jsonEncode(command.toJson()),
    );
    return command;
  });

  Future<bool> remove(
    T command, {
    required bool Function() mounted,
    Future<void> Function()? beforeRemove,
  }) => withComputerStorage(_computerKey, () async {
    if (!_lease.valid) return false;
    final current = await _read(command.slot);
    if (current?.commandId == command.commandId && mounted() && _lease.valid) {
      final commit = beforeRemove;
      if (commit != null) await commit();
      if (!mounted() || !_lease.valid) return false;
      await mobileSecureStorage.delete(key: '$_threadPrefix${command.slot}');
      return true;
    }
    return false;
  });
}
