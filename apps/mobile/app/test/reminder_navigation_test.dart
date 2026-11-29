import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_mobile/host_scoped_id.dart';
import 'package:pigcode_mobile/mobile_command_journal.dart';
import 'package:pigcode_mobile/mobile_reminders.dart';
import 'package:pigcode_mobile/workspace.dart';
import 'package:pigcode_transport/pigcode_transport.dart';

const first = MobileThreadSummary(
  id: 'recent',
  projectId: 'project',
  title: '最近打开的会话',
  updatedAt: '2026-11-23T08:00:00.000Z',
  archived: false,
  pinned: false,
  status: MobileThreadStatus.idle,
  unread: false,
);
const wanted = MobileThreadSummary(
  id: 'wanted',
  projectId: 'project',
  title: '通知目标会话',
  updatedAt: '2026-11-23T07:00:00.000Z',
  archived: false,
  pinned: false,
  status: MobileThreadStatus.waitingApproval,
  unread: false,
);
const target = MobileReminder(
  version: 1,
  eventId: 'request:req_one',
  threadId: 'wanted',
  kind: ReminderKind.approval,
  computerId:
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
);

Widget workspace({
  required bool online,
  required List<MobileThreadSummary> threads,
  MobileReminder? reminder,
  String? error,
  VoidCallback? onRetry,
  ValueChanged<String?>? onVisibleThread,
  ValueChanged<ValueChanged<bool>>? captureSyncCallback,
}) => MaterialApp(
  home: WorkspaceView(
    snapshot: SidebarSnapshot(
      projects: const [MobileProjectSummary(id: 'project', name: '测试项目')],
      threads: threads,
      syncedAt: DateTime.utc(2026, 11, 23),
    ),
    online: online,
    computerName: '目标电脑',
    openReminder: reminder,
    onComputers: () {},
    error: error,
    onRetry: onRetry,
    onVisibleThread: onVisibleThread,
    timeline: (thread, online, onSynced, _) {
      captureSyncCallback?.call(onSynced);
      return Text('会话内容 ${thread.id} ${online ? "已同步" : "缓存"}');
    },
  ),
);

void main() {
  testWidgets(
    'opens the notified conversation from cache and reconciles with Host',
    (tester) async {
      await tester.pumpWidget(
        workspace(online: false, threads: [first, wanted], reminder: target),
      );
      expect(find.text('会话内容 wanted 缓存'), findsOneWidget);
      await tester.pumpWidget(
        workspace(online: true, threads: [first, wanted], reminder: target),
      );
      expect(find.text('会话内容 wanted 已同步'), findsOneWidget);
    },
  );

  testWidgets(
    'waits for Host when the notified conversation is absent from cache',
    (tester) async {
      await tester.pumpWidget(
        workspace(online: false, threads: [first], reminder: target),
      );
      expect(find.text('连接电脑后打开通知里的会话。'), findsOneWidget);
      expect(find.text('会话内容 recent 缓存'), findsNothing);
      await tester.pumpWidget(
        workspace(online: true, threads: [first], reminder: target),
      );
      expect(find.text('通知对应的会话已不可用。'), findsOneWidget);
      expect(find.text('会话内容 recent 已同步'), findsNothing);
    },
  );

  testWidgets('retries a failed sidebar read while preserving the target', (
    tester,
  ) async {
    var retries = 0;
    await tester.pumpWidget(
      workspace(
        online: false,
        threads: [first],
        reminder: target,
        error: '暂时无法读取电脑上的会话。',
        onRetry: () => retries++,
      ),
    );
    await tester.tap(find.text('重试'));
    expect(retries, 1);
    await tester.pumpWidget(
      workspace(online: true, threads: [first, wanted], reminder: target),
    );
    expect(find.text('会话内容 wanted 已同步'), findsOneWidget);
  });

  testWidgets('reports the target as visible after its timeline syncs', (
    tester,
  ) async {
    final seen = <String?>[];
    late ValueChanged<bool> sync;
    await tester.pumpWidget(
      workspace(
        online: true,
        threads: [first, wanted],
        reminder: target,
        onVisibleThread: seen.add,
        captureSyncCallback: (callback) => sync = callback,
      ),
    );
    expect(seen, isEmpty);
    sync(true);
    await tester.pump();
    expect(seen, ['wanted']);
    sync(false);
    await tester.pump();
    expect(seen, ['wanted', null]);
  });

  test(
    'the computer reference selects the matching paired public key',
    () async {
      ComputerProfile pc(int seed) => ComputerProfile(
        address: 'wss://localhost/ws/v1/connect',
        token: 'fixture',
        computerKey: base64Url
            .encode(List<int>.filled(32, seed))
            .replaceAll('=', ''),
        name: '电脑 $seed',
      );
      final known = pc(2);
      final tap = MobileReminder.fromJson({
        ...target.toJson(),
        'computerId': await reminderComputerId(known),
      });
      expect(await findReminderComputer(tap, [pc(1), known]), same(known));
      expect(await findReminderComputer(tap, [pc(1)]), isNull);
    },
  );

  test(
    'reminderTargetThread resolves local and remote host-prefixed wire thread IDs',
    () {
      MobileReminder withThread(String threadId) => MobileReminder(
        version: target.version,
        eventId: target.eventId,
        threadId: threadId,
        kind: target.kind,
        computerId: target.computerId,
      );

      expect(
        reminderTargetThread(withThread('th-1')),
        const HostScopedId.local('th-1'),
      );
      expect(
        reminderTargetThread(withThread('host:0123456789abcdef:th-remote')),
        const HostScopedId('0123456789abcdef', 'th-remote'),
      );
      expect(
        reminderTargetThread(withThread('host:local:th-1')),
        const HostScopedId.local('th-1'),
      );
      expect(
        reminderTargetThread(
          withThread('host:0123456789abcdef:session:with:colon'),
        ),
        const HostScopedId('0123456789abcdef', 'session:with:colon'),
      );
    },
  );

  test(
    'MobileReminderBridge.setVisibleScoped sends wireThreadId over the native channel',
    () async {
      const channel = MethodChannel('pigcode/mobile-reminders');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <Map<Object?, Object?>>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'setVisible') {
          calls.add(Map<Object?, Object?>.from(call.arguments as Map));
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      const bridge = MobileReminderBridge();
      await bridge.setVisibleScoped(
        target.computerId,
        const HostScopedId.local('th-1'),
      );
      await bridge.setVisibleScoped(
        target.computerId,
        const HostScopedId('0123456789abcdef', 'th-remote'),
      );
      await bridge.setVisibleScoped(null, null);

      expect(calls, [
        {'computerId': target.computerId, 'threadId': 'th-1'},
        {
          'computerId': target.computerId,
          'threadId': 'host:0123456789abcdef:th-remote',
        },
        {'computerId': null, 'threadId': null},
      ]);
    },
  );

  test(
    'MobileCommandJournal.scoped isolates local and remote commands and clearForComputer wipes both',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final first = _FakeJournalConnection(1);
      final second = _FakeJournalConnection(2);

      const localRef = HostScopedId.local('th-1');
      const remoteRef = HostScopedId('0123456789abcdef', 'th-1');

      final localJournal = MobileCommandJournal.scoped(
        first,
        localRef,
        _TestJournalCommand.decode,
      );
      final legacyLocalJournal = MobileCommandJournal(
        first,
        'th-1',
        _TestJournalCommand.decode,
      );
      final remoteJournal = MobileCommandJournal.scoped(
        first,
        remoteRef,
        _TestJournalCommand.decode,
      );
      final otherComputerRemote = MobileCommandJournal.scoped(
        second,
        remoteRef,
        _TestJournalCommand.decode,
      );

      const localCmd = _TestJournalCommand(
        commandId: 'cmd-local',
        slot: 'req:1',
        payload: '本地命令',
      );
      const remoteCmd = _TestJournalCommand(
        commandId: 'cmd-remote',
        slot: 'req:1',
        payload: '远程命令',
      );
      const otherCmd = _TestJournalCommand(
        commandId: 'cmd-other',
        slot: 'req:1',
        payload: '乙电脑远程命令',
      );

      await localJournal.reserve(localCmd);
      await remoteJournal.reserve(remoteCmd);
      await otherComputerRemote.reserve(otherCmd);

      // 本地 scoped 与既有纯 threadId 共享同一槽位且不与远程冲突
      expect((await legacyLocalJournal.read('req:1'))?.commandId, 'cmd-local');
      expect((await localJournal.read('req:1'))?.payload, '本地命令');
      expect((await remoteJournal.read('req:1'))?.payload, '远程命令');
      expect(
        (await localJournal.readMatching('req:')).map((c) => c.commandId),
        ['cmd-local'],
      );
      expect(
        (await remoteJournal.readMatching('req:')).map((c) => c.commandId),
        ['cmd-remote'],
      );

      // clearForComputer 同时清除本地和远程主机日志并使租约失效，且不影响其他电脑
      await MobileCommandJournal.clearForComputer(first.computer.computerKey);
      expect(await localJournal.read('req:1'), isNull);
      expect(await remoteJournal.read('req:1'), isNull);
      expect(await localJournal.readMatching('req:'), isEmpty);
      expect(await remoteJournal.readMatching('req:'), isEmpty);
      await expectLater(localJournal.reserve(localCmd), throwsStateError);
      await expectLater(remoteJournal.reserve(remoteCmd), throwsStateError);

      expect((await otherComputerRemote.read('req:1'))?.commandId, 'cmd-other');
    },
  );
}

class _TestJournalCommand implements JournalCommand {
  const _TestJournalCommand({
    required this.commandId,
    required this.slot,
    required this.payload,
  });

  @override
  final String commandId;
  @override
  final String slot;
  final String payload;

  @override
  Map<String, Object?> toJson() => {'commandId': commandId, 'payload': payload};

  static _TestJournalCommand decode(String slot, Map<String, dynamic> data) =>
      _TestJournalCommand(
        commandId: data['commandId'] as String,
        slot: slot,
        payload: data['payload'] as String,
      );
}

class _FakeJournalConnection implements MobileConnection {
  _FakeJournalConnection(int seed)
    : computer = ComputerProfile(
        address: 'wss://localhost/ws/v1/connect',
        token: 'fixture',
        computerKey: base64Url
            .encode(List<int>.filled(32, seed))
            .replaceAll('=', ''),
        name: '电脑 $seed',
      );

  @override
  final ComputerProfile computer;

  @override
  String get deviceId => 'device-test';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
