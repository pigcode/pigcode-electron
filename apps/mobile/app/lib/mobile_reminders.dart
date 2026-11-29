import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_transport/pigcode_transport.dart';

import 'host_scoped_id.dart';

final mobileReminderBridgeProvider = Provider<MobileReminderBridge>(
  (_) => const MobileReminderBridge(),
);

class MobileReminderBridge {
  const MobileReminderBridge();

  static const _channel = MethodChannel('pigcode/mobile-reminders');

  void watch({VoidCallback? onTap, VoidCallback? onSettingsChanged}) {
    _channel.setMethodCallHandler(
      onTap == null && onSettingsChanged == null
          ? null
          : (call) async {
              if (call.method == 'tapReady') onTap?.call();
              if (call.method == 'settingsChanged') onSettingsChanged?.call();
            },
    );
  }

  Future<MobileReminder?> takeTap() async {
    try {
      final data = await _channel.invokeMapMethod<String, dynamic>('takeTap');
      return data == null ? null : MobileReminder.fromJson(data);
    } on Exception {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<MobileReminderSettings> settings() => _settings('settings');
  Future<MobileReminderSettings> requestPermission() =>
      _settings('requestPermission');
  Future<MobileReminderSettings> setEnabled(bool enabled) =>
      _settings('setEnabled', enabled);

  Future<void> openSystemSettings() =>
      _channel.invokeMethod<void>('openSystemSettings');

  Future<MobileReminderSettings> _settings(
    String method, [
    Object? arguments,
  ]) async {
    try {
      final data = (await _channel.invokeMapMethod<String, dynamic>(
        method,
        arguments,
      ))!;
      if (data['apns'] case final Map registration) {
        data['apns'] = Map<String, dynamic>.from(registration);
      }
      return MobileReminderSettings.fromJson(data);
    } on MissingPluginException {
      return const MobileReminderSettings(
        enabled: true,
        permission: MobileReminderPermission.undetermined,
      );
    }
  }

  /// 通知原生侧当前前台正在查看的电脑与会话。
  ///
  /// [threadId] 需传入与 APNs payload 一致的线上传输标识（[HostScopedId.wireThreadId]：
  /// 本地会话为纯 `<threadId>`，远程主机为 `host:<hostId>:<threadId>`），
  /// 以便原生通知静默过滤与跨主机点击跳转准确匹配。
  Future<void> setVisible(String? computerId, String? threadId) async {
    try {
      await _channel.invokeMethod<void>('setVisible', {
        'computerId': computerId,
        'threadId': threadId,
      });
    } on MissingPluginException {
      // This app surface is only available on the native phone platforms.
    }
  }

  /// 使用 [HostScopedId] 向原生侧上报当前可见会话，自动编码为 [HostScopedId.wireThreadId]。
  Future<void> setVisibleScoped(String? computerId, HostScopedId? thread) =>
      setVisible(computerId, thread?.wireThreadId);
}

/// 从 APNs 提醒 payload 中解析目标主机与会话标识。
HostScopedId reminderTargetThread(MobileReminder reminder) =>
    HostScopedId.parseWireThreadId(reminder.threadId);

Future<String> reminderComputerId(ComputerProfile computer) =>
    publicKeyFingerprint(
      base64Url.decode(base64Url.normalize(computer.computerKey)),
    );

Future<ComputerProfile?> findReminderComputer(
  MobileReminder reminder,
  List<ComputerProfile> computers,
) async {
  for (final computer in computers) {
    if (await reminderComputerId(computer) == reminder.computerId) {
      return computer;
    }
  }
  return null;
}
