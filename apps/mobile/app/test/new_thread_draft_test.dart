import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_mobile/attachments/attachment_cache.dart';
import 'package:pigcode_mobile/attachments/composer_attachments_controller.dart';
import 'package:pigcode_mobile/attachments/draft_attachment.dart';
import 'package:pigcode_mobile/attachments/image_compressor.dart';
import 'package:pigcode_mobile/host_scoped_id.dart';
import 'package:pigcode_mobile/local_drafts.dart';
import 'package:pigcode_mobile/mobile_secure_storage.dart';
import 'package:pigcode_mobile/multi_host_workspace.dart';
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
      case MobileMentionMethods.searchPaths:
        return const {'entries': <Object?>[], 'truncated': false};
      case MobileMentionMethods.agentCommands:
        return const {'commands': <Object?>[], 'truncated': false};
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

  group('Multi-host proxy draft selection', () {
    const hostA = MobileHostDescriptor(
      id: localHostId,
      name: 'MacBook Pro',
      kind: MobileHostKind.local,
      badgeColor: MobileHostBadgeColor.blue,
      status: MobileHostStatus.connected,
      proxySupported: true,
    );
    const hostB = MobileHostDescriptor(
      id: 'host-b',
      name: 'Mac Studio',
      kind: MobileHostKind.desktop,
      badgeColor: MobileHostBadgeColor.green,
      status: MobileHostStatus.connected,
      proxySupported: true,
    );
    const hostCOffline = MobileHostDescriptor(
      id: 'host-c',
      name: 'Linux Rig',
      kind: MobileHostKind.headless,
      badgeColor: MobileHostBadgeColor.amber,
      status: MobileHostStatus.offline,
      proxySupported: true,
    );
    const hostDLegacy = MobileHostDescriptor(
      id: 'host-d',
      name: 'Old Mini',
      kind: MobileHostKind.desktop,
      badgeColor: MobileHostBadgeColor.slate,
      status: MobileHostStatus.connected,
      proxySupported: false,
    );
    const hostERevoked = MobileHostDescriptor(
      id: 'host-e',
      name: 'Revoked Box',
      kind: MobileHostKind.headless,
      badgeColor: MobileHostBadgeColor.rose,
      status: MobileHostStatus.revoked,
      proxySupported: true,
    );

    const projectsA = [
      MobileProjectSummary(id: 'proj-a1', name: '本地项目甲'),
      MobileProjectSummary(id: 'proj-a2', name: '本地项目乙'),
    ];
    const projectsB = [
      MobileProjectSummary(id: 'proj-b1', name: '远端工程一号'),
      MobileProjectSummary(id: 'proj-b2', name: '远端工程二号'),
    ];

    MultiHostWorkspaceData buildMultiHost({
      String defaultTargetHostId = localHostId,
      List<MobileHostDescriptor> hosts = const [
        hostA,
        hostB,
        hostCOffline,
        hostDLegacy,
        hostERevoked,
      ],
    }) => MultiHostWorkspaceData(
      catalog: MobileHostCatalog(
        defaultTargetHostId: defaultTargetHostId,
        hosts: hosts,
      ),
      entriesByHost: {
        for (final host in hosts)
          host.id: MultiHostSidebarEntry(
            host: host,
            snapshot: SidebarSnapshot(
              projects: host.id == 'host-b' ? projectsB : projectsA,
              threads: const [],
              syncedAt: DateTime.utc(2026, 11, 29),
            ),
            live: host.isInteractive,
          ),
      },
      online: true,
    );

    test('NewThreadForm JSON round-trips hostId and defaults legacy JSON', () {
      const form = NewThreadForm(
        hostId: 'host-b',
        text: '在远端运行',
        projectId: 'proj-b1',
        instanceId: 'inst-b',
        modelId: 'model-b',
        permissionMode: MobileDraftPermission.autoAcceptEdits,
        planMode: true,
      );
      final encoded = form.toJson();
      expect(encoded['hostId'], 'host-b');
      final decoded = NewThreadForm.fromJson(encoded);
      expect(decoded.hostId, 'host-b');
      expect(decoded.text, '在远端运行');
      expect(decoded.projectId, 'proj-b1');

      // Legacy JSON without hostId must default cleanly to localHostId.
      final legacy = NewThreadForm.fromJson(const {
        'text': '旧版草稿',
        'projectId': 'one',
      });
      expect(legacy.hostId, localHostId);
      expect(legacy.text, '旧版草稿');

      final emptyHost = NewThreadForm.fromJson(const {
        'hostId': '',
        'text': '空主机草稿',
      });
      expect(emptyHost.hostId, localHostId);
    });

    test(
      'resolveInitialDraftHostId prefers interactive initial -> default -> local -> first interactive',
      () {
        expect(
          resolveInitialDraftHostId(
            hosts: const [hostA, hostB, hostCOffline],
            initialHostId: 'host-b',
            defaultTargetHostId: localHostId,
          ),
          'host-b',
        );
        // Offline initialHostId falls back to interactive defaultTargetHostId.
        expect(
          resolveInitialDraftHostId(
            hosts: const [hostA, hostB, hostCOffline],
            initialHostId: 'host-c',
            defaultTargetHostId: 'host-b',
          ),
          'host-b',
        );
        // Offline initialHostId & legacy defaultTargetHostId fall back to interactive localHostId.
        expect(
          resolveInitialDraftHostId(
            hosts: const [hostA, hostB, hostCOffline, hostDLegacy],
            initialHostId: 'host-c',
            defaultTargetHostId: 'host-d',
          ),
          localHostId,
        );
        // When local is also non-interactive, picks first interactive remote host.
        const hostAOffline = MobileHostDescriptor(
          id: localHostId,
          name: 'MacBook Pro',
          kind: MobileHostKind.local,
          badgeColor: MobileHostBadgeColor.blue,
          status: MobileHostStatus.offline,
          proxySupported: true,
        );
        expect(
          resolveInitialDraftHostId(
            hosts: const [hostAOffline, hostCOffline, hostB],
            initialHostId: 'host-c',
            defaultTargetHostId: localHostId,
          ),
          'host-b',
        );
      },
    );

    testWidgets('single-host multiHost hides draft-host-selector completely', (
      tester,
    ) async {
      final localRpc = _DraftHost();
      final conn = _MultiHostDraftConnection(
        localRpc: localRpc,
        remoteRpcs: const {},
      );
      final singleHostData = buildMultiHost(hosts: const [hostA]);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: NewThreadDraft(
                connection: conn,
                computerKey: conn.computer.computerKey,
                deviceId: conn.deviceId,
                multiHost: singleHostData,
                projects: projectsA,
                online: true,
                onAccepted: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('draft-host-selector')), findsNothing);
      expect(_choiceLabel('草稿项目', '本地项目甲'), findsOneWidget);
    });

    testWidgets(
      'multi-host draft defaults to defaultTargetHostId, lists interactive & disabled hosts, switches host reloading options/projects, and emits HostScopedId on submit',
      (tester) async {
        final localRpc = _DraftHost()
          ..projectId = 'proj-a1'
          ..branch = 'local-main'
          ..worktreeId = 'wt-local';
        final remoteRpc = _ProxyRemoteDraftHost(
          createdThreadId: 'created-on-b',
          instanceId: 'remote-inst',
          instanceLabel: '远端 Agent',
          modelId: 'remote-model',
          modelLabel: '远端模型 Pro',
          branch: 'studio-main',
          worktreeId: 'wt-studio',
        );
        final conn = _MultiHostDraftConnection(
          localRpc: localRpc,
          remoteRpcs: {'host-b': remoteRpc},
          supportsProjectWorktrees: true,
        );
        final createdRefs = <HostScopedId>[];

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: NewThreadDraft(
                  connection: conn,
                  computerKey: conn.computer.computerKey,
                  deviceId: conn.deviceId,
                  multiHost: buildMultiHost(defaultTargetHostId: 'host-b'),
                  projects: projectsA,
                  online: true,
                  onAccepted: (_) {},
                  onCreatedScoped: createdRefs.add,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Defaults to catalog.defaultTargetHostId ('host-b' -> Mac Studio).
        final hostSelector = find.byKey(const ValueKey('draft-host-selector'));
        expect(hostSelector, findsOneWidget);
        expect(
          find.descendant(of: hostSelector, matching: find.text('Mac Studio')),
          findsOneWidget,
        );
        expect(_choiceLabel('草稿项目', '远端工程一号'), findsOneWidget);
        expect(
          _choiceLabel('草稿 Agent 实例', '远端 Agent · Remote'),
          findsOneWidget,
        );
        expect(_choiceLabel('草稿模型', '远端模型 Pro'), findsOneWidget);

        // Open host selector sheet: interactive & disabled hosts with status labels.
        await tester.tap(hostSelector);
        await tester.pumpAndSettle();
        final sheet = find.byType(BottomSheet);
        expect(sheet, findsOneWidget);
        expect(
          find.descendant(of: sheet, matching: find.text('MacBook Pro')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('Mac Studio')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('离线')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('需更新')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('已撤销')),
          findsOneWidget,
        );

        // Tapping offline / legacy / revoked host must NOT switch or dismiss sheet.
        await tester.tap(
          find.byKey(const ValueKey('draft-host-option-host-c')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('draft-host-option-host-d')),
          warnIfMissed: false,
        );
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsOneWidget);

        // Switch to local host ('MacBook Pro') -> reloads local projects/agents/models.
        await tester.tap(find.byKey(const ValueKey('draft-host-option-local')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: hostSelector, matching: find.text('MacBook Pro')),
          findsOneWidget,
        );
        expect(_choiceLabel('草稿项目', '本地项目甲'), findsOneWidget);
        expect(_choiceLabel('草稿 Agent 实例', '默认实例 · Fake'), findsOneWidget);
        expect(_choiceLabel('草稿模型', 'Sage 模型'), findsOneWidget);

        // Pick non-default local project + enter text, then switch back to host-b.
        await _pick(tester, '草稿项目', '本地项目乙');
        await tester.enterText(_input, '在远端构建并测试');
        await tester.pumpAndSettle();

        await tester.tap(hostSelector);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('draft-host-option-host-b')),
        );
        await tester.pumpAndSettle();

        // Previous local projectId is cleared, text preserved, remote catalog reloaded.
        expect(
          find.descendant(of: hostSelector, matching: find.text('Mac Studio')),
          findsOneWidget,
        );
        expect(_choiceLabel('草稿项目', '远端工程一号'), findsOneWidget);
        expect(
          _choiceLabel('草稿 Agent 实例', '远端 Agent · Remote'),
          findsOneWidget,
        );
        expect(_choiceLabel('草稿模型', '远端模型 Pro'), findsOneWidget);
        expect(find.text('在远端构建并测试'), findsOneWidget);
        expect(remoteRpc.workspaceReads, contains('proj-b1'));

        // Submit -> routes to forHost('host-b').drafts (NOT local) and emits HostScopedId.
        await tester.tap(_send);
        await tester.pumpAndSettle();
        expect(localRpc.writes, isEmpty);
        expect(remoteRpc.writes, hasLength(1));
        expect(remoteRpc.writes.single, containsPair('projectId', 'proj-b1'));
        expect(
          remoteRpc.writes.single,
          containsPair('instanceId', 'remote-inst'),
        );
        expect(
          remoteRpc.writes.single,
          containsPair('modelId', 'remote-model'),
        );
        expect(remoteRpc.writes.single, containsPair('text', '在远端构建并测试'));
        expect(createdRefs, [const HostScopedId('host-b', 'created-on-b')]);
      },
    );

    testWidgets(
      'shows inline offline notice and disables send when selected host goes offline while draft is open',
      (tester) async {
        final localRpc = _DraftHost();
        final remoteRpc = _ProxyRemoteDraftHost(
          createdThreadId: 'created-on-b',
          instanceId: 'remote-inst',
          instanceLabel: '远端 Agent',
          modelId: 'remote-model',
          modelLabel: '远端模型 Pro',
          branch: 'studio-main',
          worktreeId: 'wt-studio',
        );
        final conn = _MultiHostDraftConnection(
          localRpc: localRpc,
          remoteRpcs: {'host-b': remoteRpc},
        );
        final multiHostNotifier = ValueNotifier<MultiHostWorkspaceData>(
          buildMultiHost(defaultTargetHostId: 'host-b'),
        );
        addTearDown(multiHostNotifier.dispose);

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: ValueListenableBuilder<MultiHostWorkspaceData>(
                  valueListenable: multiHostNotifier,
                  builder: (_, data, _) => NewThreadDraft(
                    connection: conn,
                    computerKey: conn.computer.computerKey,
                    deviceId: conn.deviceId,
                    multiHost: data,
                    projects: projectsA,
                    online: true,
                    onAccepted: (_) {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(_input, '主机即将离线');
        await tester.pumpAndSettle();
        expect(tester.widget<IconButton>(_send).onPressed, isNotNull);

        // Host B goes offline while draft is open.
        const hostBOffline = MobileHostDescriptor(
          id: 'host-b',
          name: 'Mac Studio',
          kind: MobileHostKind.desktop,
          badgeColor: MobileHostBadgeColor.green,
          status: MobileHostStatus.offline,
          proxySupported: true,
        );
        multiHostNotifier.value = buildMultiHost(
          defaultTargetHostId: 'host-b',
          hosts: const [hostA, hostBOffline],
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('draft-host-offline-notice')),
          findsOneWidget,
        );
        expect(tester.widget<IconButton>(_send).onPressed, isNull);
      },
    );

    testWidgets(
      'shows draft-host-update-notice and disables send when selected host becomes legacy (!proxySupported)',
      (tester) async {
        final localRpc = _DraftHost();
        final remoteRpc = _ProxyRemoteDraftHost(
          createdThreadId: 'created-on-b',
          instanceId: 'remote-inst',
          instanceLabel: '远端 Agent',
          modelId: 'remote-model',
          modelLabel: '远端模型 Pro',
          branch: 'studio-main',
          worktreeId: 'wt-studio',
        );
        final conn = _MultiHostDraftConnection(
          localRpc: localRpc,
          remoteRpcs: {'host-b': remoteRpc},
        );
        final multiHostNotifier = ValueNotifier<MultiHostWorkspaceData>(
          buildMultiHost(defaultTargetHostId: 'host-b'),
        );
        addTearDown(multiHostNotifier.dispose);

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: ValueListenableBuilder<MultiHostWorkspaceData>(
                  valueListenable: multiHostNotifier,
                  builder: (_, data, _) => NewThreadDraft(
                    connection: conn,
                    computerKey: conn.computer.computerKey,
                    deviceId: conn.deviceId,
                    multiHost: data,
                    projects: projectsA,
                    online: true,
                    onAccepted: (_) {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(_input, '旧版主机草稿');
        await tester.pumpAndSettle();
        expect(tester.widget<IconButton>(_send).onPressed, isNotNull);

        // Host B stays connected but proxySupported drops to false.
        const hostBLegacy = MobileHostDescriptor(
          id: 'host-b',
          name: 'Mac Studio',
          kind: MobileHostKind.desktop,
          badgeColor: MobileHostBadgeColor.green,
          status: MobileHostStatus.connected,
          proxySupported: false,
        );
        multiHostNotifier.value = buildMultiHost(
          defaultTargetHostId: 'host-b',
          hosts: const [hostA, hostBLegacy],
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('draft-host-update-notice')),
          findsOneWidget,
        );
        expect(tester.widget<IconButton>(_send).onPressed, isNull);
      },
    );

    testWidgets(
      'switching host preserves local draft attachment, clears old host remoteRef, uploads via forHost(newHostId), and clears @thread references',
      (tester) async {
        final localRpc = _DraftHost();
        final remoteRpc = _ProxyRemoteDraftHost(
          createdThreadId: 'created-b-att',
          instanceId: 'remote-inst',
          instanceLabel: '远端 Agent',
          modelId: 'remote-model',
          modelLabel: '远端模型 Pro',
          branch: 'studio-main',
          worktreeId: 'wt-studio',
        );
        final localUploads = <String>[];
        final remoteUploads = <String>[];
        final conn = _MultiHostDraftConnection(
          localRpc: localRpc,
          remoteRpcs: {'host-b': remoteRpc},
          supportsComposerControls: true,
          supportsComposerMentions: true,
          supportsAttachments: true,
          onLocalUpload: (fileName) {
            localUploads.add(fileName);
            return MobileAttachmentRef(
              id: 'att-host-a',
              fileName: fileName,
              mimeType: 'image/png',
              sizeBytes: 64,
              width: 10,
              height: 10,
            );
          },
          onRemoteUpload: (hostId, fileName) {
            remoteUploads.add('$hostId:$fileName');
            return MobileAttachmentRef(
              id: 'att-host-b',
              fileName: fileName,
              mimeType: 'image/png',
              sizeBytes: 64,
              width: 10,
              height: 10,
            );
          },
        );
        final attachmentCache = AttachmentCacheStore.inMemory();
        final samplePng = Uint8List.fromList(const [
          0x89,
          0x50,
          0x4E,
          0x47,
          0x0D,
          0x0A,
          0x1A,
          0x0A,
          0x00,
          0x00,
          0x00,
          0x0D,
        ]);
        final draftFileName = await attachmentCache.writeDraftFile(
          conn.computer.computerKey,
          'local-att-1',
          'png',
          samplePng,
        );
        // Seed a persisted draft on local host with an attachment already uploaded to Host A.
        final draftStorageKey =
            '$newThreadDraftPrefix${conn.computer.computerKey}.${conn.deviceId}';
        await mobileSecureStorage.write(
          key: draftStorageKey,
          value: jsonEncode({
            'form': NewThreadForm(
              hostId: localHostId,
              text: '',
              projectId: 'proj-a1',
              attachments: [
                DraftAttachmentRecord(
                  localId: 'local-att-1',
                  fileName: 'shot.png',
                  mimeType: 'image/png',
                  sizeBytes: samplePng.length,
                  width: 10,
                  height: 10,
                  draftFileName: draftFileName,
                  remoteRef: const MobileAttachmentRef(
                    id: 'att-host-a',
                    fileName: 'shot.png',
                    mimeType: 'image/png',
                    sizeBytes: 12,
                    width: 10,
                    height: 10,
                  ),
                  status: 'uploaded',
                ),
              ],
            ).toJson(),
            'pending': null,
            'hostExplicit': true,
          }),
        );

        final multiHostData = MultiHostWorkspaceData(
          catalog: MobileHostCatalog(
            defaultTargetHostId: localHostId,
            hosts: const [hostA, hostB],
          ),
          entriesByHost: {
            hostA.id: MultiHostSidebarEntry(
              host: hostA,
              snapshot: SidebarSnapshot(
                projects: projectsA,
                threads: const [
                  MobileThreadSummary(
                    id: 'local-th-1',
                    projectId: 'proj-a1',
                    title: '本地排查会话',
                    updatedAt: '2026-11-29T10:00:00.000Z',
                    archived: false,
                    pinned: false,
                    status: MobileThreadStatus.idle,
                    unread: false,
                  ),
                ],
                syncedAt: DateTime.utc(2026, 11, 29),
              ),
              live: true,
            ),
            hostB.id: MultiHostSidebarEntry(
              host: hostB,
              snapshot: SidebarSnapshot(
                projects: projectsB,
                threads: const [],
                syncedAt: DateTime.utc(2026, 11, 29),
              ),
              live: true,
            ),
          },
          online: true,
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              attachmentCacheProvider.overrideWithValue(attachmentCache),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: NewThreadDraft(
                  connection: conn,
                  computerKey: conn.computer.computerKey,
                  deviceId: conn.deviceId,
                  multiHost: multiHostData,
                  projects: projectsA,
                  online: true,
                  onAccepted: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Add an @thread mention referencing Host A's thread.
        await tester.enterText(_input, '@');
        await tester.pumpAndSettle();
        await tester.tap(find.text('本地排查会话'));
        await tester.pumpAndSettle();
        expect(localUploads, isEmpty);

        // Switch host to Host B -> clears Host A's @thread reference, clears Host A's remoteRef,
        // preserves local attachment file, and uploads via forHost('host-b').
        await tester.tap(find.byKey(const ValueKey('draft-host-selector')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('draft-host-option-host-b')),
        );
        await tester.pumpAndSettle();

        expect(remoteUploads, ['host-b:shot.png']);
        expect(localUploads, isEmpty);

        // Submit -> sends Host B's attachmentId ('att-host-b') and ZERO Host A @thread references!
        await tester.tap(_send);
        await tester.pumpAndSettle();

        expect(localRpc.writes, isEmpty);
        expect(remoteRpc.writes, hasLength(1));
        expect(remoteRpc.writes.single['attachmentIds'], ['att-host-b']);
        expect(remoteRpc.writes.single.containsKey('references'), isFalse);
      },
    );

    test(
      'ComposerAttachmentsController.resetRemoteRefsForHostSwitch preserves preparing entries and uploads them to new host once ready',
      () async {
        final cache = AttachmentCacheStore.inMemory();
        final prepareGate = Completer<ProcessedImage>();
        final compressor = _GatedImageCompressor(prepareGate.future);
        final uploadsA = <String>[];
        final uploadsB = <String>[];
        final connA = _MultiHostDraftConnection(
          localRpc: _DraftHost(),
          remoteRpcs: const {},
          supportsAttachments: true,
          onLocalUpload: (name) {
            uploadsA.add(name);
            return MobileAttachmentRef(
              id: 'a-$name',
              fileName: name,
              mimeType: 'image/png',
              sizeBytes: 10,
            );
          },
        );
        final connB = _MultiHostDraftConnection(
          localRpc: _DraftHost(),
          remoteRpcs: const {},
          supportsAttachments: true,
          onLocalUpload: (name) {
            uploadsB.add(name);
            return MobileAttachmentRef(
              id: 'b-$name',
              fileName: name,
              mimeType: 'image/png',
              sizeBytes: 10,
            );
          },
        );
        final controller = ComposerAttachmentsController(
          computerKey: connA.computer.computerKey,
          cache: cache,
          compressor: compressor,
          connection: connA,
          online: true,
        );
        addTearDown(controller.dispose);

        final addFuture = controller.addImageBytes([
          (bytes: Uint8List.fromList(const [1, 2, 3]), fileName: 'pending.png'),
        ]);
        expect(
          controller.items.single.status,
          ComposerAttachmentStatus.preparing,
        );

        // Switch host while image is still preparing -> entry MUST NOT be dropped!
        controller.resetRemoteRefsForHostSwitch(connB, online: true);
        expect(controller.items, hasLength(1));
        expect(
          controller.items.single.status,
          ComposerAttachmentStatus.preparing,
        );

        // Finish preparing -> uploads to connB (NOT connA)!
        prepareGate.complete(
          ProcessedImage(
            bytes: Uint8List.fromList(const [0x89, 0x50, 0x4E, 0x47]),
            mimeType: 'image/png',
            fileName: 'pending.png',
            width: 4,
            height: 4,
          ),
        );
        await addFuture;
        final ids = await controller.ensureAllUploaded();
        expect(ids, ['b-pending.png']);
        expect(uploadsA, isEmpty);
        expect(uploadsB, ['pending.png']);
      },
    );

    testWidgets(
      'switching from an attachment-capable host to a non-capable host immediately hides attachment UI even with no attachments',
      (tester) async {
        final localRpc = _DraftHost();
        final remoteRpc = _ProxyRemoteDraftHost(
          createdThreadId: 'created-b-no-att',
          instanceId: 'remote-inst',
          instanceLabel: '远端 Agent',
          modelId: 'remote-model',
          modelLabel: '远端模型 Pro',
          branch: 'studio-main',
          worktreeId: 'wt-studio',
        );
        final conn = _MultiHostDraftConnection(
          localRpc: localRpc,
          remoteRpcs: {'host-b': remoteRpc},
          supportsAttachments: true,
          supportsAttachmentsByHost: const {'host-b': false},
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              attachmentCacheProvider.overrideWithValue(
                AttachmentCacheStore.inMemory(),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: NewThreadDraft(
                  connection: conn,
                  computerKey: conn.computer.computerKey,
                  deviceId: conn.deviceId,
                  multiHost: buildMultiHost(
                    defaultTargetHostId: localHostId,
                    hosts: const [hostA, hostB],
                  ),
                  projects: projectsA,
                  online: true,
                  onAccepted: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byTooltip('添加内容'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('draft-host-selector')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('draft-host-option-host-b')),
        );
        await tester.pumpAndSettle();

        expect(find.byTooltip('添加内容'), findsNothing);
      },
    );

    test(
      'switching host mid-upload never lets cancelled Host A finally wipe Host B uploadTask, uploads once to Host B, and clears bannerError even when unchanged',
      () async {
        final cache = AttachmentCacheStore.inMemory();
        final uploadGateA = Completer<MobileAttachmentRef>();
        final uploadGateB = Completer<MobileAttachmentRef>();
        var uploadsA = 0;
        var uploadsB = 0;
        MobileAttachmentCancelToken? tokenA;
        final connA = _MultiHostDraftConnection(
          localRpc: _DraftHost(),
          remoteRpcs: const {},
          supportsAttachments: true,
          onLocalUploadAsync: (name, token) {
            uploadsA++;
            tokenA = token;
            return uploadGateA.future;
          },
        );
        final connB = _MultiHostDraftConnection(
          localRpc: _DraftHost(),
          remoteRpcs: const {},
          supportsAttachments: true,
          onLocalUploadAsync: (name, token) {
            uploadsB++;
            return uploadGateB.future;
          },
        );
        final controller = ComposerAttachmentsController(
          computerKey: connA.computer.computerKey,
          cache: cache,
          compressor: _ImmediateImageCompressor(),
          connection: connA,
          online: true,
        );
        addTearDown(controller.dispose);

        await controller.addImageBytes([
          (bytes: Uint8List.fromList(const [1, 2, 3, 4]), fileName: 'mid.png'),
        ]);
        expect(
          controller.items.single.status,
          ComposerAttachmentStatus.uploading,
        );
        expect(uploadsA, 1);

        // Switch host while Host A upload is still in flight -> cancels Host A and starts Host B upload.
        controller.resetRemoteRefsForHostSwitch(connB, online: true);
        expect(tokenA?.isCancelled, isTrue);
        expect(uploadsB, 1);
        expect(
          controller.items.single.status,
          ComposerAttachmentStatus.uploading,
        );

        // Now complete Host A's cancelled future so its finally block runs while Host B is still uploading!
        uploadGateA.completeError(const MobileAttachmentUploadCancelled());
        await Future<void>.delayed(Duration.zero);

        // Immediately invoke ensureAllUploaded -> MUST await Host B's active uploadTask (NOT start a 2nd upload or return null)!
        final ensureFuture = controller.ensureAllUploaded();
        await Future<void>.delayed(Duration.zero);
        expect(uploadsB, 1);

        // Finish Host B upload -> ensureAllUploaded succeeds with Host B's ref ID and exact count == 1.
        uploadGateB.complete(
          const MobileAttachmentRef(
            id: 'att-host-b-mid',
            fileName: 'mid.png',
            mimeType: 'image/png',
            sizeBytes: 4,
          ),
        );
        final ids = await ensureFuture;
        expect(ids, ['att-host-b-mid']);
        expect(uploadsB, 1);

        // Minor #10: resetRemoteRefsForHostSwitch clears bannerError and notifies listeners even with no entry mutations.
        await controller.clear(deleteDraftFiles: true);
        await controller.addImageBytes([
          for (var i = 0; i < mobileMaxMessageAttachments + 1; i++)
            (bytes: Uint8List.fromList([i, 1, 2, 3]), fileName: 'img-$i.png'),
        ]);
        expect(controller.bannerError, isNotNull);
        await controller.clear(deleteDraftFiles: true);
        // Trigger a bannerError with empty entries (e.g. via failed-free host switch after overflow notice).
        await controller.addLocalFiles(const ['/nonexistent-host-a-path.png']);
        expect(controller.bannerError, isNotNull);
        expect(controller.items, isEmpty);
        var notified = 0;
        controller.addListener(() => notified++);
        controller.resetRemoteRefsForHostSwitch(connB, online: true);
        expect(controller.bannerError, isNull);
        expect(notified, 1);
      },
    );

    testWidgets(
      'removed remote host with single remaining host renders unavailable chip (never local name) and allows switching back to local host',
      (tester) async {
        final localRpc = _DraftHost();
        final remoteRpc = _ProxyRemoteDraftHost(
          createdThreadId: 'created-b-gone',
          instanceId: 'remote-inst',
          instanceLabel: '远端 Agent',
          modelId: 'remote-model',
          modelLabel: '远端模型 Pro',
          branch: 'studio-main',
          worktreeId: 'wt-studio',
        );
        final conn = _MultiHostDraftConnection(
          localRpc: localRpc,
          remoteRpcs: {'host-b': remoteRpc},
        );
        final multiHostNotifier = ValueNotifier<MultiHostWorkspaceData>(
          buildMultiHost(
            defaultTargetHostId: 'host-b',
            hosts: const [hostA, hostB],
          ),
        );
        addTearDown(multiHostNotifier.dispose);

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: ValueListenableBuilder<MultiHostWorkspaceData>(
                  valueListenable: multiHostNotifier,
                  builder: (_, multiHost, _) => NewThreadDraft(
                    connection: conn,
                    computerKey: conn.computer.computerKey,
                    deviceId: conn.deviceId,
                    multiHost: multiHost,
                    projects: projectsA,
                    online: true,
                    onAccepted: (_) {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(_input, '准备发送但远端被移除');
        await tester.pumpAndSettle();
        expect(tester.widget<IconButton>(_send).onPressed, isNotNull);

        // Shrink catalog to ONLY local host (proxyHosts.length == 1) while draft is on host-b!
        multiHostNotifier.value = buildMultiHost(
          defaultTargetHostId: localHostId,
          hosts: const [hostA],
        );
        await tester.pumpAndSettle();

        // Chip MUST remain visible and show '不可用主机' (NEVER local host's name 'MacBook Pro'!).
        final selector = find.byKey(const ValueKey('draft-host-selector'));
        expect(selector, findsOneWidget);
        expect(
          find.descendant(of: selector, matching: find.text('不可用主机')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: selector, matching: find.text('MacBook Pro')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('draft-host-offline-notice')),
          findsOneWidget,
        );
        expect(tester.widget<IconButton>(_send).onPressed, isNull);

        // User can tap the chip (or '切换主机') and recover by selecting local host!
        await tester.tap(selector);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('draft-host-option-local')));
        await tester.pumpAndSettle();

        // Now back on local host: single-host selector hides cleanly, notice gone, Send re-enabled!
        expect(find.byKey(const ValueKey('draft-host-selector')), findsNothing);
        expect(
          find.byKey(const ValueKey('draft-host-offline-notice')),
          findsNothing,
        );
        expect(tester.widget<IconButton>(_send).onPressed, isNotNull);
      },
    );

    testWidgets(
      'pending command buttons track pendingHostId online state and route receipt check / retry to that remote host',
      (tester) async {
        final localRpc = _DraftHost();
        final remoteRpc = _ProxyRemoteDraftHost(
          createdThreadId: 'created-b-pending',
          instanceId: 'remote-inst',
          instanceLabel: '远端 Agent',
          modelId: 'remote-model',
          modelLabel: '远端模型 Pro',
          branch: 'studio-main',
          worktreeId: 'wt-studio',
        );
        final conn = _MultiHostDraftConnection(
          localRpc: localRpc,
          remoteRpcs: {'host-b': remoteRpc},
        );
        const pendingCommandId = '11111111-1111-4111-8111-111111111111';
        final draftKey =
            '$newThreadDraftPrefix${conn.computer.computerKey}.${conn.deviceId}';
        await mobileSecureStorage.write(
          key: draftKey,
          value: jsonEncode({
            'form': const NewThreadForm(
              hostId: localHostId,
              text: '待确认的远端首发',
            ).toJson(),
            'pending': const MobileDraftCreateParams(
              commandId: pendingCommandId,
              projectId: 'proj-b1',
              instanceId: 'remote-inst',
              permissionMode: MobileDraftPermission.approvalRequired,
              text: '待确认的远端首发',
            ).toJson(),
            'pendingHostId': 'host-b',
            'hostExplicit': true,
          }),
        );

        const hostBOffline = MobileHostDescriptor(
          id: 'host-b',
          name: 'Mac Studio',
          kind: MobileHostKind.desktop,
          badgeColor: MobileHostBadgeColor.green,
          status: MobileHostStatus.offline,
          proxySupported: true,
        );
        final multiHostNotifier = ValueNotifier<MultiHostWorkspaceData>(
          buildMultiHost(
            defaultTargetHostId: localHostId,
            hosts: const [hostA, hostBOffline],
          ),
        );
        addTearDown(multiHostNotifier.dispose);
        HostScopedId? acceptedRef;

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: ValueListenableBuilder<MultiHostWorkspaceData>(
                  valueListenable: multiHostNotifier,
                  builder: (_, multiHost, _) => NewThreadDraft(
                    connection: conn,
                    computerKey: conn.computer.computerKey,
                    deviceId: conn.deviceId,
                    multiHost: multiHost,
                    projects: projectsA,
                    online: true,
                    onAccepted: (_) {},
                    onAcceptedScoped: (ref, _) => acceptedRef = ref,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // While host-b is offline (even though form.hostId == local is online!),
        // pending receipt check / retry buttons MUST be disabled!
        expect(find.text('首发结果待确认'), findsOneWidget);
        final checkBtn = find.widgetWithText(TextButton, '查回执');
        final retryBtn = find.widgetWithText(TextButton, '用原编号重试');
        expect(tester.widget<TextButton>(checkBtn).onPressed, isNull);
        expect(tester.widget<TextButton>(retryBtn).onPressed, isNull);

        // Once host-b comes back online, buttons enable and check routes to host-b!
        remoteRpc.receiptResult = const MobileDraftReceipt(
          method: MobileDraftMethods.create,
          commandId: pendingCommandId,
          projectId: 'proj-b1',
          threadId: 'created-b-pending',
          title: '待确认的远端首发',
          runId: 'remote-run-1',
        );
        multiHostNotifier.value = buildMultiHost(
          defaultTargetHostId: localHostId,
          hosts: const [hostA, hostB],
        );
        await tester.pumpAndSettle();
        expect(tester.widget<TextButton>(checkBtn).onPressed, isNotNull);
        expect(tester.widget<TextButton>(retryBtn).onPressed, isNotNull);

        await tester.tap(checkBtn);
        await tester.pumpAndSettle();
        expect(remoteRpc.receiptLookups, [pendingCommandId]);
        expect(localRpc.lookups, isEmpty);
        expect(acceptedRef, const HostScopedId('host-b', 'created-b-pending'));
      },
    );

    testWidgets(
      'opening draft with initialProjectId and null initialHostId does not overwrite persisted remote draft project or worktree',
      (tester) async {
        final localRpc = _DraftHost();
        final remoteRpc = _ProxyRemoteDraftHost(
          createdThreadId: 'created-b-keep',
          instanceId: 'remote-inst',
          instanceLabel: '远端 Agent',
          modelId: 'remote-model',
          modelLabel: '远端模型 Pro',
          branch: 'studio-main',
          worktreeId: 'wt-studio',
        );
        final conn = _MultiHostDraftConnection(
          localRpc: localRpc,
          remoteRpcs: {'host-b': remoteRpc},
          supportsProjectWorktrees: true,
        );
        final draftKey =
            '$newThreadDraftPrefix${conn.computer.computerKey}.${conn.deviceId}';
        await mobileSecureStorage.write(
          key: draftKey,
          value: jsonEncode({
            'form': const NewThreadForm(
              hostId: 'host-b',
              text: '保留远端项目与工作区',
              projectId: 'proj-b1',
              worktreeId: 'wt-studio',
            ).toJson(),
            'pending': null,
            'hostExplicit': true,
          }),
        );

        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              home: Scaffold(
                body: NewThreadDraft(
                  connection: conn,
                  computerKey: conn.computer.computerKey,
                  deviceId: conn.deviceId,
                  multiHost: buildMultiHost(
                    defaultTargetHostId: localHostId,
                    hosts: const [hostA, hostB],
                  ),
                  projectId: 'proj-a1',
                  projects: projectsA,
                  online: true,
                  onAccepted: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byTooltip('草稿项目'),
            matching: find.text('远端工程一号'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byTooltip('会话工作区'),
            matching: find.text('feature/wt-studio'),
          ),
          findsOneWidget,
        );
      },
    );

    test(
      'retainLocalDraft preserves pendingHostId when evicting a new-thread draft with a pending command',
      () async {
        final key = '${newThreadDraftPrefix}comp-evict.phone-1';
        await mobileSecureStorage.write(
          key: key,
          value: jsonEncode({
            'form': const NewThreadForm(hostId: 'host-b', text: '旧草稿').toJson(),
            'pending': const MobileDraftCreateParams(
              commandId: 'cmd-remote-1',
              projectId: 'proj-b1',
              instanceId: 'remote-inst',
              permissionMode: MobileDraftPermission.approvalRequired,
              text: '旧草稿',
            ).toJson(),
            'pendingHostId': 'host-b',
            'hostExplicit': true,
          }),
        );
        await withLocalDrafts(() async {
          await retainLocalDraft(key, hasDraft: true);
          for (var i = 0; i < localDraftLimit + 2; i++) {
            await retainLocalDraft(
              'pigcode.mobile.thread-draft.v1.comp-evict.other-$i',
              hasDraft: true,
            );
          }
        });
        final raw = await mobileSecureStorage.read(key: key);
        expect(raw, isNotNull);
        final decoded = jsonDecode(raw!) as Map<String, dynamic>;
        expect(decoded['pending'], isNotNull);
        expect(decoded['pendingHostId'], 'host-b');
        expect(decoded.containsKey('form'), isFalse);
      },
    );
  });
}

class _ProxyRemoteDraftHost implements HostRequests {
  _ProxyRemoteDraftHost({
    required this.createdThreadId,
    required this.instanceId,
    required this.instanceLabel,
    required this.modelId,
    required this.modelLabel,
    required this.branch,
    required this.worktreeId,
  });

  final String createdThreadId;
  final String instanceId;
  final String instanceLabel;
  final String modelId;
  final String modelLabel;
  final String branch;
  final String worktreeId;
  final writes = <Map<String, Object?>>[];
  final workspaceReads = <String>[];
  final receiptLookups = <String>[];
  MobileDraftReceipt? receiptResult;
  int optionsCalls = 0;

  @override
  Stream<Map<String, dynamic>> get notifications => const Stream.empty();

  @override
  Future<Object?> call(String method, Map<String, Object?> params) async {
    switch (method) {
      case MobileDraftMethods.options:
        optionsCalls++;
        return MobileDraftOptions(
          defaultInstanceId: instanceId,
          instances: [
            MobileDraftInstance(
              instanceId: instanceId,
              label: instanceLabel,
              agentName: 'Remote',
              permissionModes: const [
                MobileDraftPermission.approvalRequired,
                MobileDraftPermission.autoAcceptEdits,
              ],
              defaultPermissionMode: MobileDraftPermission.approvalRequired,
            ),
          ],
        ).toJson();
      case MobileDraftMethods.models:
        return MobileDraftModels(
          models: [MobileDraftModel(id: modelId, label: modelLabel)],
          defaultModelId: modelId,
        ).toJson();
      case MobileProjectWorktreeMethods.options:
        workspaceReads.add(params['projectId'] as String);
        return MobileProjectWorktreeOptions(
          displayPath: '~/remote/proj',
          isGitRepo: true,
          currentBranch: branch,
          defaultBaseRef: 'HEAD',
          baseRefs: const ['HEAD'],
          worktrees: [
            MobileProjectWorktree(
              id: worktreeId,
              name: 'feature/$worktreeId',
              displayPath: '~/remote/proj-wt',
              external: false,
              threadCount: 0,
            ),
          ],
        ).toJson();
      case MobileDraftMethods.create:
        writes.add(params);
        final created = MobileDraftReceipt(
          method: MobileDraftMethods.create,
          commandId: params['commandId'] as String,
          projectId: params['projectId'] as String,
          threadId: createdThreadId,
          title: params['text'] as String,
          runId: 'remote-run-1',
        );
        receiptResult = created;
        return created.toJson();
      case MobileCommandMethods.receipt:
        receiptLookups.add(params['commandId'] as String);
        return MobileDraftReceiptResult(receipt: receiptResult).toJson();
      case MobileMentionMethods.searchPaths:
        return const {'entries': <Object?>[], 'truncated': false};
      case MobileMentionMethods.agentCommands:
        return const {'commands': <Object?>[], 'truncated': false};
      default:
        throw StateError('Unexpected remote draft method: $method');
    }
  }
}

class _GatedImageCompressor extends ImageCompressor {
  const _GatedImageCompressor(this._result);

  final Future<ProcessedImage> _result;

  @override
  Future<ProcessedImage> compressBytes(
    Uint8List rawBytes, {
    String? fileName,
  }) => _result;
}

class _ImmediateImageCompressor extends ImageCompressor {
  const _ImmediateImageCompressor();

  @override
  Future<ProcessedImage> compressBytes(
    Uint8List rawBytes, {
    String? fileName,
  }) async => ProcessedImage(
    bytes: rawBytes,
    mimeType: 'image/png',
    fileName: fileName ?? 'image.png',
    width: 4,
    height: 4,
  );
}

class _UploadableHostScope extends MobileHostScope {
  _UploadableHostScope({
    required super.hostId,
    required super.rootRpc,
    super.supportsProjectWorktrees,
    super.supportsComposerControls,
    super.supportsComposerMentions,
    super.supportsAttachments,
    this.onUpload,
    this.onUploadAsync,
  });

  final MobileAttachmentRef Function(String fileName)? onUpload;
  final Future<MobileAttachmentRef> Function(
    String fileName,
    MobileAttachmentCancelToken? cancelToken,
  )?
  onUploadAsync;

  @override
  Future<MobileAttachmentRef> uploadAttachment({
    required Uint8List bytes,
    required String mimeType,
    String? fileName,
    int? width,
    int? height,
    void Function(MobileAttachmentUploadProgress)? onProgress,
    MobileAttachmentCancelToken? cancelToken,
  }) async {
    final asyncHandler = onUploadAsync;
    if (asyncHandler != null) {
      return asyncHandler(fileName ?? 'image.png', cancelToken);
    }
    final handler = onUpload;
    if (handler != null) {
      return handler(fileName ?? 'image.png');
    }
    return super.uploadAttachment(
      bytes: bytes,
      mimeType: mimeType,
      fileName: fileName,
      width: width,
      height: height,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }
}

class _MultiHostDraftConnection implements MobileConnection {
  _MultiHostDraftConnection({
    required _DraftHost localRpc,
    required Map<String, HostRequests> remoteRpcs,
    this.supportsProjectWorktrees = false,
    this.supportsComposerControls = false,
    this.supportsComposerMentions = false,
    this.supportsAttachments = false,
    Map<String, bool> supportsAttachmentsByHost = const {},
    MobileAttachmentRef Function(String fileName)? onLocalUpload,
    Future<MobileAttachmentRef> Function(
      String fileName,
      MobileAttachmentCancelToken? cancelToken,
    )?
    onLocalUploadAsync,
    MobileAttachmentRef Function(String hostId, String fileName)?
    onRemoteUpload,
  }) : drafts = MobileDraftCommands(localRpc),
       mentions = MobileMentionCommands(localRpc),
       projects = MobileProjectManageClient(
         localRpc,
         supportsProjectManage: true,
       ),
       projectWorktrees = MobileProjectWorktreesClient(
         localRpc,
         supported: supportsProjectWorktrees,
       ),
       computer = _profile(9, 'MacBook Pro'),
       _onLocalUpload = onLocalUpload,
       _onLocalUploadAsync = onLocalUploadAsync,
       _scopes = {
         localHostId: _UploadableHostScope(
           hostId: localHostId,
           rootRpc: localRpc,
           supportsProjectWorktrees: supportsProjectWorktrees,
           supportsComposerControls: supportsComposerControls,
           supportsComposerMentions: supportsComposerMentions,
           supportsAttachments:
               supportsAttachmentsByHost[localHostId] ?? supportsAttachments,
           onUpload: onLocalUpload,
           onUploadAsync: onLocalUploadAsync,
         ),
         for (final entry in remoteRpcs.entries)
           entry.key: _UploadableHostScope(
             hostId: entry.key,
             rootRpc: _DirectHostRpc(entry.value),
             supportsProjectWorktrees: supportsProjectWorktrees,
             supportsComposerControls: supportsComposerControls,
             supportsComposerMentions: supportsComposerMentions,
             supportsAttachments:
                 supportsAttachmentsByHost[entry.key] ?? supportsAttachments,
             onUpload: onRemoteUpload == null
                 ? null
                 : (name) => onRemoteUpload(entry.key, name),
           ),
       };

  final Map<String, MobileHostScope> _scopes;
  final MobileAttachmentRef Function(String fileName)? _onLocalUpload;
  final Future<MobileAttachmentRef> Function(
    String fileName,
    MobileAttachmentCancelToken? cancelToken,
  )?
  _onLocalUploadAsync;

  @override
  final MobileDraftCommands drafts;
  @override
  final MobileMentionCommands mentions;
  @override
  final MobileProjectManageClient projects;
  @override
  final MobileProjectWorktreesClient projectWorktrees;
  @override
  final bool supportsProjectWorktrees;
  @override
  bool get supportsProjectManage => true;
  @override
  bool get supportsDraftCommands => true;
  @override
  final bool supportsComposerControls;
  @override
  final bool supportsComposerMentions;
  @override
  final bool supportsAttachments;
  @override
  bool get supportsHostProxy => true;
  @override
  final ComputerProfile computer;
  @override
  String get deviceId => 'fixture-phone';
  @override
  String get computerName => computer.name;
  @override
  MobileHostScope forHost(String hostId) =>
      _scopes[hostId] ?? (throw StateError('Unknown host: $hostId'));
  @override
  Future<MobileAttachmentRef> uploadAttachment({
    required Uint8List bytes,
    required String mimeType,
    String? fileName,
    int? width,
    int? height,
    void Function(MobileAttachmentUploadProgress)? onProgress,
    MobileAttachmentCancelToken? cancelToken,
  }) async {
    final asyncHandler = _onLocalUploadAsync;
    if (asyncHandler != null) {
      return asyncHandler(fileName ?? 'image.png', cancelToken);
    }
    final handler = _onLocalUpload;
    if (handler != null) return handler(fileName ?? 'image.png');
    return _scopes[localHostId]!.uploadAttachment(
      bytes: bytes,
      mimeType: mimeType,
      fileName: fileName,
      width: width,
      height: height,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  @override
  Future<void> get done => Completer<void>().future;
  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 拦截 ScopedHostRequests 发送的 `host.rpc`，直接转发给对应远端 RPC 桩。
class _DirectHostRpc implements HostRequests {
  _DirectHostRpc(this._inner);
  final HostRequests _inner;

  @override
  Stream<Map<String, dynamic>> get notifications => _inner.notifications;

  @override
  Future<Object?> call(String method, Map<String, Object?> params) {
    if (method == MobileHostsMethods.rpc) {
      final innerMethod = params['method'] as String;
      final innerParams =
          (params['params'] as Map<Object?, Object?>?)
              ?.cast<String, Object?>() ??
          const <String, Object?>{};
      return _inner.call(innerMethod, innerParams);
    }
    return _inner.call(method, params);
  }
}
