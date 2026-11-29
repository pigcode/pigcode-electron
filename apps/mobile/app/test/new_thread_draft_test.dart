import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pigcode_client/host_rpc.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_mobile/new_thread_draft.dart';
import 'package:pigcode_mobile/new_thread_draft_state.dart';
import 'package:pigcode_mobile/manage/project_worktrees.dart';
import 'package:pigcode_mobile/multi_computer_summary.dart';
import 'package:pigcode_mobile/workspace.dart';
import 'package:pigcode_transport/pigcode_transport.dart';

final _input = find.byKey(const ValueKey('first-message-input'));
final _send = find.byWidgetPredicate(
  (widget) => widget is IconButton && widget.tooltip == '发送首条消息',
);

Finder _choiceLabel(String option, String label) =>
    find.descendant(of: find.byTooltip(option), matching: find.text(label));

Finder _pickerOption(String label) =>
    find.descendant(of: find.byType(BottomSheet), matching: find.text(label));

const _projects = [
  MobileProjectSummary(id: 'one', name: '主项目'),
  MobileProjectSummary(id: 'two', name: '次要项目'),
];
const _threads = [
  MobileThreadSummary(
    id: 'existing',
    projectId: 'one',
    title: '原来的会话',
    updatedAt: '2026-11-23T00:00:00.000Z',
    archived: false,
    pinned: false,
    status: MobileThreadStatus.idle,
    unread: false,
  ),
  MobileThreadSummary(
    id: 'existing-two',
    projectId: 'two',
    title: '次要项目的会话',
    updatedAt: '2026-11-22T22:00:00.000Z',
    archived: false,
    pinned: false,
    status: MobileThreadStatus.idle,
    unread: false,
  ),
];

class _DraftHost implements HostRequests {
  final writes = <Map<String, Object?>>[];
  final lookups = <String>[];
  final workspaceReads = <String>[];
  bool reject = false;
  bool loseReply = false;
  bool receiptUnavailable = false;
  String defaultInstance = 'default';
  String defaultModel = 'sage';
  MobileDraftReceipt? accepted;
  String projectId = 'one';
  String projectPath = '~/local/shared';
  String branch = 'main';
  String worktreeId = 'local-wt';

  @override
  Stream<Map<String, dynamic>> get notifications => const Stream.empty();

  @override
  Future<Object?> call(String method, Map<String, Object?> params) async {
    switch (method) {
      case MobileProjectMethods.list:
        return {
          'projects': [
            {
              'id': projectId,
              'name': '主项目',
              'displayPath': projectPath,
              'createdAt': '2026-11-23T00:00:00.000Z',
              'threadCount': 0,
            },
          ],
        };
      case MobileProjectWorktreeMethods.options:
        workspaceReads.add(params['projectId'] as String);
        return MobileProjectWorktreeOptions(
          displayPath: projectPath,
          isGitRepo: true,
          currentBranch: branch,
          defaultBaseRef: 'HEAD',
          baseRefs: const ['HEAD'],
          worktrees: [
            MobileProjectWorktree(
              id: worktreeId,
              name: 'feature/$worktreeId',
              displayPath: '$projectPath-worktree',
              external: false,
              threadCount: 0,
            ),
          ],
        ).toJson();
      case MobileDraftMethods.options:
        return MobileDraftOptions(
          defaultInstanceId: defaultInstance,
          instances: const [
            MobileDraftInstance(
              instanceId: 'default',
              label: '默认实例',
              agentName: 'Fake',
              permissionModes: [MobileDraftPermission.approvalRequired],
              defaultPermissionMode: MobileDraftPermission.approvalRequired,
            ),
            MobileDraftInstance(
              instanceId: 'other',
              label: '团队实例',
              agentName: 'Fake',
              permissionModes: [
                MobileDraftPermission.approvalRequired,
                MobileDraftPermission.autoAcceptEdits,
              ],
              defaultPermissionMode: MobileDraftPermission.approvalRequired,
            ),
          ],
        ).toJson();
      case MobileDraftMethods.models:
        return MobileDraftModels(
          models: const [
            MobileDraftModel(id: 'sage', label: 'Sage 模型'),
            MobileDraftModel(id: 'swift', label: 'Swift 模型'),
          ],
          defaultModelId: defaultModel,
        ).toJson();
      case MobileDraftMethods.create:
        writes.add(params);
        if (reject) {
          throw const MobileRpcFailure(
            MobileRpcProblem(
              code: 'DRAFT_SELECTION_UNAVAILABLE',
              message: '草稿选中的设置已不可用。',
              retryable: false,
            ),
          );
        }
        if (loseReply) throw const ConnectionFailure('closed');
        final result = MobileDraftReceipt(
          method: MobileDraftMethods.create,
          commandId: params['commandId'] as String,
          projectId: params['projectId'] as String,
          threadId: 'created',
          title: params['text'] as String,
          runId: 'first-run',
        );
        accepted = result;
        return result.toJson();
      case MobileCommandMethods.receipt:
        lookups.add(params['commandId'] as String);
        if (receiptUnavailable) {
          throw const MobileRpcFailure(
            MobileRpcProblem(
              code: 'RESOURCE_NOT_AVAILABLE',
              message: '原会话已不可访问。',
              retryable: false,
            ),
          );
        }
        return MobileDraftReceiptResult(receipt: accepted).toJson();
      default:
        throw StateError('Unexpected method: $method');
    }
  }
}

class _Connection implements MobileConnection {
  _Connection(
    _DraftHost host, {
    ComputerProfile? profile,
    this.supportsProjectWorktrees = false,
  }) : drafts = MobileDraftCommands(host),
       projects = MobileProjectManageClient(host, supportsProjectManage: true),
       projectWorktrees = MobileProjectWorktreesClient(
         host,
         supported: supportsProjectWorktrees,
       ),
       computer = profile ?? _profile(3, '测试电脑');

  @override
  final MobileDraftCommands drafts;
  @override
  final MobileProjectManageClient projects;
  @override
  final MobileProjectWorktreesClient projectWorktrees;
  @override
  final bool supportsProjectWorktrees;
  @override
  bool get supportsProjectManage => true;
  @override
  final ComputerProfile computer;
  @override
  String get deviceId => 'fixture-phone';
  final _closed = Completer<void>();
  @override
  Future<void> get done => _closed.future;
  bool get closed => _closed.isCompleted;
  @override
  Future<void> close() async {
    if (!closed) _closed.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ComputerProfile _profile(int byte, String name) => ComputerProfile(
  address: 'wss://localhost/ws/v1/connect',
  token: 'fixture',
  computerKey: base64Url.encode(List<int>.filled(32, byte)).replaceAll('=', ''),
  name: name,
);

Widget _page(_Connection phone) => ProviderScope(
  child: MaterialApp(
    home: WorkspaceView(
      computerName: '测试电脑',
      online: true,
      onComputers: () {},
      snapshot: SidebarSnapshot(
        projects: _projects,
        threads: _threads,
        syncedAt: DateTime.utc(2026, 11, 23),
      ),
      timeline: (thread, _, _, _) => Center(child: Text('已打开 ${thread.id}')),
      draft: (projectId, fallbackProjectId, onAccepted, onProjectNameChanged) =>
          NewThreadDraft(
            connection: phone,
            projects: _projects,
            projectId: projectId,
            fallbackProjectId: fallbackProjectId,
            online: true,
            onAccepted: onAccepted,
            onProjectNameChanged: onProjectNameChanged,
          ),
    ),
  ),
);

Future<void> _pick(WidgetTester tester, String field, String option) async {
  await tester.tap(find.byTooltip(field));
  await tester.pumpAndSettle();
  await tester.tap(_pickerOption(option));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('同名项目换主机后使用目标项目、Agent 和 worktree，重连保留所选目录', (tester) async {
    final local = _DraftHost();
    final remote = _DraftHost()
      ..projectId = 'remote-project'
      ..projectPath = '~/remote/shared'
      ..branch = 'remote-main'
      ..worktreeId = 'remote-wt'
      ..defaultInstance = 'other';
    final phone = _Connection(
      local,
      profile: _profile(3, '本机'),
      supportsProjectWorktrees: true,
    );
    final remotePhone = _Connection(
      remote,
      profile: _profile(4, '远端主机'),
      supportsProjectWorktrees: true,
    );
    final target = ValueNotifier((phone, true));
    addTearDown(target.dispose);
    DraftHostTransfer? transfer;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: target,
              builder: (_, selected, _) {
                final (connection, online) = selected;
                return NewThreadDraft(
                  key: ValueKey(connection.computer.computerKey),
                  connection: online ? connection : null,
                  computerKey: connection.computer.computerKey,
                  deviceId: connection.deviceId,
                  projects: connection == phone
                      ? _projects
                      : const [
                          MobileProjectSummary(id: 'unrelated', name: '另一项目'),
                          MobileProjectSummary(
                            id: 'remote-project',
                            name: '主项目',
                          ),
                        ],
                  online: online,
                  onAccepted: (_) {},
                  transfer: transfer,
                  hosts: [
                    for (final candidate in [phone, remotePhone])
                      ComputerSummaryEntry(
                        profile: candidate.computer,
                        isActive: candidate == connection,
                        activeConnected: candidate == connection && online,
                      ),
                  ],
                  onSelectHost: (entry, draft) {
                    transfer = draft;
                    target.value = (remotePhone, true);
                  },
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _pick(tester, '会话工作区', 'feature/local-wt');
    await tester.enterText(_input, '保留同一个项目的草稿');
    await tester.pumpAndSettle();
    await _pick(tester, '运行主机', '远端主机');
    expect(_choiceLabel('草稿项目', '主项目'), findsOneWidget);
    expect(_choiceLabel('草稿 Agent 实例', '团队实例 · Fake'), findsOneWidget);
    expect(_choiceLabel('会话工作区', 'remote-main'), findsOneWidget);
    expect(find.text('保留同一个项目的草稿'), findsOneWidget);
    expect(remote.workspaceReads, ['remote-project']);

    await _pick(tester, '会话工作区', 'feature/remote-wt');
    target.value = (remotePhone, false);
    await tester.pumpAndSettle();
    target.value = (remotePhone, true);
    await tester.pumpAndSettle();
    expect(_choiceLabel('会话工作区', 'feature/remote-wt'), findsOneWidget);
    await tester.tap(_send);
    await tester.pumpAndSettle();
    expect(local.writes, isEmpty);
    expect(remote.writes.single, containsPair('projectId', 'remote-project'));
    expect(remote.writes.single, containsPair('instanceId', 'other'));
    expect(remote.writes.single, containsPair('worktreeId', 'remote-wt'));
  });

  testWidgets('项目管理弹层切换主机时只读取目标绑定，关闭后释放该连接', (tester) async {
    final local = _DraftHost();
    final remote = _DraftHost()
      ..projectId = 'remote-project'
      ..projectPath = '~/remote/shared'
      ..worktreeId = 'remote-wt';
    final phone = _Connection(
      local,
      profile: _profile(5, '本机'),
      supportsProjectWorktrees: true,
    );
    final remotePhone = _Connection(
      remote,
      profile: _profile(6, '远端主机'),
      supportsProjectWorktrees: true,
    );
    final connection = ValueNotifier<MobileConnection?>(phone);
    addTearDown(connection.dispose);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showProjectWorktrees(
                  context,
                  connectionListenable: connection,
                  projectId: 'one',
                  projectName: '主项目',
                  computerName: phone.computer.name,
                  computerKey: phone.computer.computerKey,
                  hosts: [
                    ComputerSummaryEntry(
                      profile: phone.computer,
                      isActive: true,
                      activeConnected: true,
                    ),
                    ComputerSummaryEntry(
                      profile: remotePhone.computer,
                      isActive: false,
                      activeConnected: false,
                    ),
                  ],
                  connectHost: (_) async => remotePhone,
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('feature/local-wt'), findsOneWidget);
    await tester.tap(find.text('运行主机'));
    await tester.pumpAndSettle();
    await tester.tap(_pickerOption('远端主机'));
    await tester.pumpAndSettle();
    expect(find.text('feature/remote-wt'), findsOneWidget);
    expect(find.text('feature/local-wt'), findsNothing);
    expect(local.workspaceReads, ['one']);
    expect(remote.workspaceReads, ['remote-project']);
    await tester.tap(find.byTooltip('关闭弹层'));
    await tester.pumpAndSettle();
    expect(remotePhone.closed, isTrue);
    expect(phone.closed, isFalse);
  });

  testWidgets(
    'keeps the selected project and applies a picker result across reconnect',
    (tester) async {
      final phone = _Connection(_DraftHost());
      final online = ValueNotifier(false);
      addTearDown(online.dispose);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: online,
                builder: (_, connected, _) => NewThreadDraft(
                  connection: connected ? phone : null,
                  computerKey: phone.computer.computerKey,
                  deviceId: phone.deviceId,
                  projectId: 'one',
                  projects: _projects,
                  online: connected,
                  onAccepted: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _pick(tester, '草稿项目', '次要项目');
      online.value = true;
      await tester.pumpAndSettle();
      expect(find.text('次要项目'), findsOneWidget);

      await tester.tap(find.byTooltip('草稿项目'));
      await tester.pumpAndSettle();
      online.value = false;
      await tester.pumpAndSettle();
      await tester.tap(_pickerOption('主项目'));
      await tester.pumpAndSettle();
      expect(find.text('主项目'), findsOneWidget);
    },
  );

  testWidgets(
    'restores text and selected settings after rejection and leaving the draft',
    (tester) async {
      final host = _DraftHost()..reject = true;
      final phone = _Connection(host);
      await tester.pumpWidget(_page(phone));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('打开菜单'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('在次要项目新建会话'));
      await tester.pumpAndSettle();
      expect(host.writes, isEmpty);
      expect(_choiceLabel('草稿项目', '次要项目'), findsOneWidget);

      await _pick(tester, '草稿 Agent 实例', '团队实例 · Fake');
      await _pick(tester, '草稿模型', 'Swift 模型');
      await _pick(tester, '草稿权限', '接受编辑');
      await tester.enterText(_input, '保留我的第一条消息');
      await tester.pump();
      await tester.tap(_send);
      await tester.pumpAndSettle();
      expect(find.text('草稿选中的设置已不可用。'), findsOneWidget);
      expect(host.writes.single, containsPair('instanceId', 'other'));
      expect(
        host.writes.single,
        containsPair('permissionMode', 'auto-accept-edits'),
      );

      await tester.tap(find.byTooltip('返回会话'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('新会话'));
      await tester.pumpAndSettle();
      expect(find.text('保留我的第一条消息'), findsOneWidget);
      expect(_choiceLabel('草稿项目', '次要项目'), findsOneWidget);
      expect(_choiceLabel('草稿模型', 'Swift 模型'), findsOneWidget);
      expect(_choiceLabel('草稿权限', '接受编辑'), findsOneWidget);
      expect(host.writes, hasLength(1));

      host.reject = false;
      await tester.tap(_send);
      await tester.pumpAndSettle();
      expect(host.writes.last, containsPair('projectId', 'two'));
      expect(host.writes.last, containsPair('modelId', 'swift'));
      expect(find.text('已打开 created'), findsOneWidget);
      expect(_input, findsNothing);

      await tester.tap(find.byTooltip('新会话'));
      await tester.pumpAndSettle();
      expect(_choiceLabel('草稿 Agent 实例', '默认实例 · Fake'), findsOneWidget);
      expect(_choiceLabel('草稿模型', 'Sage 模型'), findsOneWidget);
      expect(_choiceLabel('草稿权限', '监督审批'), findsOneWidget);
      expect(find.text('保留我的第一条消息'), findsNothing);
    },
  );

  testWidgets(
    'checks a missing receipt and retries with the original settings and command ID',
    (tester) async {
      final host = _DraftHost()..loseReply = true;
      final phone = _Connection(host);
      await tester.pumpWidget(_page(phone));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('新会话'));
      await tester.pumpAndSettle();
      await tester.enterText(_input, '首发回执遗失');
      await tester.pump();
      await tester.tap(_send);
      await tester.pumpAndSettle();
      expect(find.text('首发结果待确认'), findsOneWidget);
      final original = host.writes.single;
      expect(tester.widget<IconButton>(_send).onPressed, isNull);
      await tester.enterText(_input, '另一份尚未发送的草稿');
      await tester.pumpAndSettle();

      host.loseReply = false;
      await tester.tap(find.text('用原编号重试'));
      await tester.pumpAndSettle();
      expect(host.lookups, [original['commandId']]);
      expect(host.writes, [original, original]);
      expect(find.text('已打开 created'), findsOneWidget);

      await tester.tap(find.byTooltip('新会话'));
      await tester.pumpAndSettle();
      expect(find.text('另一份尚未发送的草稿'), findsOneWidget);
      expect(host.writes, hasLength(2));
    },
  );

  testWidgets(
    'a project shortcut resolves a prior submission before preselecting another project',
    (tester) async {
      final host = _DraftHost()..loseReply = true;
      final phone = _Connection(host);
      await tester.pumpWidget(_page(phone));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('新会话'));
      await tester.pumpAndSettle();
      await tester.enterText(_input, '原项目的首条消息');
      await tester.pump();
      await tester.tap(_send);
      await tester.pumpAndSettle();
      final original = host.writes.single;
      expect(original['projectId'], 'one');
      host.accepted = MobileDraftReceipt(
        method: MobileDraftMethods.create,
        commandId: original['commandId'] as String,
        projectId: 'one',
        threadId: 'created',
        title: '原项目的首条消息',
        runId: 'first-run',
      );

      await tester.tap(find.byTooltip('返回会话'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('打开菜单'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('在次要项目新建会话'));
      await tester.pumpAndSettle();
      expect(find.text('已打开 created'), findsOneWidget);
      expect(host.writes, hasLength(1));
      expect(host.lookups, [original['commandId']]);

      await tester.tap(find.byTooltip('新会话'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<EditableText>(
              find.descendant(of: _input, matching: find.byType(EditableText)),
            )
            .controller
            .text,
        isEmpty,
      );
      expect(tester.widget<IconButton>(_send).onPressed, isNull);
    },
  );

  testWidgets(
    'keeps the displayed draft choices across a changed conversation and defaults',
    (tester) async {
      final host = _DraftHost();
      final phone = _Connection(host);
      await tester.pumpWidget(_page(phone));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('新会话'));
      await tester.pumpAndSettle();
      await tester.enterText(_input, '原有草稿');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('返回会话'));
      await tester.pumpAndSettle();
      host.defaultInstance = 'other';
      host.defaultModel = 'swift';

      await tester.tap(find.byTooltip('打开菜单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('次要项目的会话'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('新会话'));
      await tester.pumpAndSettle();
      expect(find.text('原有草稿'), findsOneWidget);
      expect(_choiceLabel('草稿项目', '主项目'), findsOneWidget);
      expect(_choiceLabel('草稿 Agent 实例', '默认实例 · Fake'), findsOneWidget);
      expect(_choiceLabel('草稿模型', 'Sage 模型'), findsOneWidget);
      expect(host.writes, isEmpty);
    },
  );

  testWidgets(
    'a stored receipt for a removed project releases the pending slot',
    (tester) async {
      final host = _DraftHost()..loseReply = true;
      final phone = _Connection(host);
      await tester.pumpWidget(_page(phone));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('新会话'));
      await tester.pumpAndSettle();
      await tester.enterText(_input, '已发送到原项目');
      await tester.pump();
      await tester.tap(_send);
      await tester.pumpAndSettle();
      expect(find.text('首发结果待确认'), findsOneWidget);

      host.receiptUnavailable = true;
      host.loseReply = false;
      await tester.tap(find.text('查回执'));
      await tester.pumpAndSettle();
      expect(find.text('首发已受理，原会话暂不可访问。'), findsOneWidget);
      expect(find.text('首发结果待确认'), findsNothing);
      expect(tester.widget<IconButton>(_send).onPressed, isNull);
      expect(host.writes, hasLength(1));

      await _pick(tester, '草稿项目', '次要项目');
      await tester.enterText(_input, '另一个项目的新消息');
      await tester.pump();
      await tester.tap(_send);
      await tester.pumpAndSettle();
      expect(host.writes, hasLength(2));
      expect(host.writes.last, containsPair('projectId', 'two'));
      expect(
        host.writes.last['commandId'],
        isNot(host.writes.first['commandId']),
      );
    },
  );
}
