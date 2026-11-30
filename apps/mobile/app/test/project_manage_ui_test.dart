import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_mobile/app_theme.dart';
import 'package:pigcode_mobile/manage/host_scope_bar.dart';
import 'package:pigcode_mobile/manage/manage_utils.dart';
import 'package:pigcode_mobile/manage/project_directory_picker_screen.dart';
import 'package:pigcode_mobile/manage/project_manage_screen.dart';
import 'package:pigcode_mobile/manage/settings_hub_screen.dart';
import 'package:pigcode_mobile/sidebar_menu.dart';

class _ManageHost implements HostRequests {
  final List<({String method, Map<String, Object?> params})> calls = [];
  Completer<void>? listGate;
  List<MobileManagedProject> projects = [
    const MobileManagedProject(
      id: 'pr_1',
      name: 'Pigcode',
      displayPath: '~/Documents/workspace/pigcode',
      createdAt: '2026-11-26T00:00:00.000Z',
      threadCount: 2,
    ),
  ];

  @override
  Stream<Map<String, dynamic>> get notifications => const Stream.empty();

  @override
  Future<Object?> call(String method, Map<String, Object?> params) async {
    calls.add((method: method, params: Map<String, Object?>.from(params)));
    switch (method) {
      case MobileProjectMethods.list:
        final gate = listGate;
        if (gate != null && !gate.isCompleted) {
          await gate.future;
        }
        return {'projects': projects.map((p) => p.toJson()).toList()};
      case MobileProjectMethods.browseDirs:
        final rel = (params['relPath'] as String?) ?? '';
        if (rel.isEmpty) {
          return const MobileProjectBrowseDirsResult(
            currentRelPath: '',
            displayPath: '~',
            parentRelPath: null,
            shortcuts: [
              MobileProjectShortcut(
                label: '主目录',
                relPath: '',
                displayPath: '~',
              ),
              MobileProjectShortcut(
                label: 'workspace',
                relPath: 'Documents/workspace',
                displayPath: '~/Documents/workspace',
              ),
            ],
            entries: [
              MobileProjectDirEntry(
                name: 'Documents',
                relPath: 'Documents',
                isGitRepo: false,
                alreadyAddedProjectId: null,
                hasChildren: true,
              ),
            ],
            truncated: false,
          ).toJson();
        }
        return MobileProjectBrowseDirsResult(
          currentRelPath: rel,
          displayPath: '~/$rel',
          parentRelPath: '',
          shortcuts: const [
            MobileProjectShortcut(label: '主目录', relPath: '', displayPath: '~'),
            MobileProjectShortcut(
              label: 'workspace',
              relPath: 'Documents/workspace',
              displayPath: '~/Documents/workspace',
            ),
          ],
          entries: [
            const MobileProjectDirEntry(
              name: 'pigcode',
              relPath: 'Documents/workspace/pigcode',
              isGitRepo: true,
              alreadyAddedProjectId: 'pr_1',
              hasChildren: true,
            ),
            const MobileProjectDirEntry(
              name: 'new-repo',
              relPath: 'Documents/workspace/new-repo',
              isGitRepo: true,
              alreadyAddedProjectId: null,
              hasChildren: false,
            ),
          ],
          truncated: false,
        ).toJson();
      case MobileProjectMethods.createDir:
        final parent = (params['parentRelPath'] as String?) ?? '';
        final name = params['name'] as String;
        final rel = parent.isEmpty ? name : '$parent/$name';
        return {
          'entry': {
            'name': name,
            'relPath': rel,
            'isGitRepo': false,
            'alreadyAddedProjectId': null,
            'hasChildren': false,
          },
        };
      case MobileProjectMethods.add:
        final rel = params['relPath'] as String;
        final name = (params['name'] as String?) ?? rel.split('/').last;
        final created = MobileManagedProject(
          id: 'pr_2',
          name: name,
          displayPath: '~/$rel',
          createdAt: '2026-11-26T02:00:00.000Z',
          threadCount: 0,
        );
        projects = [...projects, created];
        return {'project': created.toJson()};
      case MobileProjectMethods.rename:
        final id = params['projectId'] as String;
        final name = params['name'] as String;
        projects = [
          for (final p in projects)
            if (p.id == id)
              MobileManagedProject(
                id: p.id,
                name: name,
                displayPath: p.displayPath,
                createdAt: p.createdAt,
                threadCount: p.threadCount,
              )
            else
              p,
        ];
        return {'project': projects.firstWhere((p) => p.id == id).toJson()};
      case MobileProjectMethods.remove:
        final id = params['projectId'] as String;
        projects = projects.where((p) => p.id != id).toList();
        return {'removed': true, 'projectId': id};
      case MobileProjectWorktreeMethods.options:
        return {
          'projectId': params['projectId'] as String,
          'projectName': 'RemoteStudioApp',
          'isGitRepo': true,
          'currentBranch': 'main',
          'defaultBaseRef': 'HEAD',
          'refs': [
            {'ref': 'HEAD', 'label': '当前 HEAD', 'kind': 'head'},
          ],
          'worktrees': <Object>[],
        };
      default:
        throw StateError('Unexpected method: $method');
    }
  }
}

class _ScopedProxyRpc implements HostRequests {
  _ScopedProxyRpc(this.hostsById, {this.catalog});

  final Map<String, _ManageHost> hostsById;
  MobileHostCatalog? catalog;
  final _notifications = StreamController<Map<String, dynamic>>.broadcast();

  void emitCatalog(MobileHostCatalog next) {
    catalog = next;
    _notifications.add({
      'jsonrpc': '2.0',
      'method': MobileHostsMethods.changed,
      'params': next.toJson(),
    });
  }

  Future<void> dispose() => _notifications.close();

  @override
  Stream<Map<String, dynamic>> get notifications => _notifications.stream;

  @override
  Future<Object?> call(String method, Map<String, Object?> params) async {
    if (method == MobileHostsMethods.list && catalog != null) {
      return catalog!.toJson();
    }
    if (method == MobileHostsMethods.subscribe) {
      return const <String, dynamic>{};
    }
    if (method == MobileHostsMethods.rpc) {
      final hostId = params['hostId'] as String;
      final innerMethod = params['method'] as String;
      final innerParams =
          (params['params'] as Map<Object?, Object?>?)
              ?.cast<String, Object?>() ??
          const <String, Object?>{};
      return hostsById[hostId]!.call(innerMethod, innerParams);
    }
    return hostsById[localHostId]!.call(method, params);
  }
}

class _MultiHostManageConnection implements MobileConnection {
  _MultiHostManageConnection(
    Map<String, _ManageHost> hostsById, {
    MobileHostCatalog? catalog,
  }) : _rootRpc = _ScopedProxyRpc(hostsById, catalog: catalog),
       projects = MobileProjectManageClient(
         hostsById[localHostId]!,
         supportsProjectManage: true,
       ),
       projectWorktrees = MobileProjectWorktreesClient(
         hostsById[localHostId]!,
         supported: true,
       ),
       agents = MobileAgentManageClient(
         hostsById[localHostId]!,
         supportsAgentManage: true,
       ) {
    hosts = MobileHostsClient(_rootRpc, supported: true);
  }

  final _ScopedProxyRpc _rootRpc;
  final Map<String, MobileHostScope> _scopes = {};

  @override
  late final MobileHostsClient hosts;

  void emitCatalog(MobileHostCatalog next) => _rootRpc.emitCatalog(next);

  Future<void> dispose() async {
    await hosts.dispose();
    await _rootRpc.dispose();
  }

  @override
  String get computerName => 'MacBook Pro';
  @override
  bool get supportsProjectManage => true;
  @override
  bool get supportsProjectWorktrees => true;
  @override
  bool get supportsAgentManage => true;
  @override
  bool get supportsHostProxy => true;
  @override
  final MobileProjectManageClient projects;
  @override
  final MobileProjectWorktreesClient projectWorktrees;
  @override
  final MobileAgentManageClient agents;

  @override
  MobileHostScope forHost(String hostId) => _scopes.putIfAbsent(
    hostId,
    () => MobileHostScope(
      hostId: hostId,
      rootRpc: _rootRpc,
      computerName: hostId == localHostId ? 'MacBook Pro' : 'Mac Studio',
    ),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeManageConnection implements MobileConnection {
  _FakeManageConnection(
    HostRequests host, {
    this.supportsProjectManage = true,
    this.supportsAgentManage = true,
  }) : projects = MobileProjectManageClient(
         host,
         supportsProjectManage: supportsProjectManage,
       ),
       agents = MobileAgentManageClient(
         host,
         supportsAgentManage: supportsAgentManage,
       );

  @override
  String get computerName => 'TestMac';
  @override
  final bool supportsProjectManage;
  @override
  final bool supportsAgentManage;
  @override
  final MobileProjectManageClient projects;
  @override
  final MobileAgentManageClient agents;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _app(Widget home) =>
    MaterialApp(theme: pigcodeTheme(Brightness.light), home: home);

void main() {
  testWidgets(
    'SettingsHubScreen focuses on phone settings while ProjectManageScreen adds, renames, removes, and survives reconnect',
    (tester) async {
      final host1 = _ManageHost();
      final host2 = _ManageHost();
      final conn1 = _FakeManageConnection(host1);
      final conn2 = _FakeManageConnection(host2);
      final notifier = ValueNotifier<MobileConnection?>(conn1);
      addTearDown(notifier.dispose);

      var remindersOpened = false;
      var computersOpened = false;
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => SettingsHubScreen.open(
                  context,
                  connectionListenable: notifier,
                  computerName: 'TestMac',
                  onOpenReminders: () => remindersOpened = true,
                  onComputers: () => computersOpened = true,
                ),
                child: const Text('打开手机设置'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开手机设置'));
      await tester.pumpAndSettle();

      // SettingsHubScreen exposes phone-local settings & computers summary only.
      expect(find.text('手机设置'), findsOneWidget);
      expect(find.text('定时任务'), findsNothing);
      await tester.tap(find.byKey(SettingsHubScreen.remindersTileKey));
      expect(remindersOpened, isTrue);
      await tester.tap(find.byKey(SettingsHubScreen.computersTileKey));
      await tester.pumpAndSettle();
      expect(computersOpened, isTrue);

      // Navigate into ProjectManageScreen from ProjectManageScreen.open / Workspace.
      await tester.pumpWidget(
        _app(
          ProjectManageScreen(
            connectionListenable: notifier,
            computerName: 'TestMac',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Pigcode'), findsOneWidget);
      expect(find.text('TestMac'), findsOneWidget);
      expect(
        find.textContaining('~/Documents/workspace/pigcode'),
        findsOneWidget,
      );

      // Open directory picker, tap shortcut, quick-add new-repo with custom name.
      await tester.tap(find.byKey(ProjectManageScreen.addButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          ProjectDirectoryPickerScreen.shortcutKey('Documents/workspace'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Git'), findsWidgets);
      expect(find.text('已添加'), findsOneWidget);

      await tester.tap(
        find.byKey(
          ProjectDirectoryPickerScreen.quickAddKey(
            'Documents/workspace/new-repo',
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('project-add-name-input')),
        '新仓库',
      );
      await tester.tap(find.byKey(const ValueKey('project-add-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('新仓库'), findsOneWidget);

      // Rename the added project.
      await tester.tap(find.byKey(ProjectManageScreen.projectTileKey('pr_2')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名项目'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('project-rename-input')),
        '新仓库改名',
      );
      await tester.tap(find.byKey(const ValueKey('project-rename-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('新仓库改名'), findsOneWidget);

      // Remove project with confirmation.
      await tester.tap(find.byKey(ProjectManageScreen.projectTileKey('pr_2')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('从列表移除'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('project-remove-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('新仓库改名'), findsNothing);

      // Disconnect -> offline banner appears; reconnect -> clears & reloads via host2.
      notifier.value = null;
      await tester.pump();
      expect(find.byKey(ManageOfflineBanner.bannerKey), findsOneWidget);
      notifier.value = conn2;
      await tester.pumpAndSettle();
      expect(find.byKey(ManageOfflineBanner.bannerKey), findsNothing);
      expect(
        host2.calls.any((c) => c.method == MobileProjectMethods.list),
        isTrue,
      );
    },
  );

  testWidgets(
    'ProjectDirectoryPickerScreen supports breadcrumbs, filtering, and creating a new folder as project',
    (tester) async {
      final host = _ManageHost();
      final conn = _FakeManageConnection(host);
      final notifier = ValueNotifier<MobileConnection?>(conn);
      addTearDown(notifier.dispose);

      MobileManagedProject? result;
      await tester.pumpWidget(
        _app(
          Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () async {
                    result = await ProjectDirectoryPickerScreen.open(
                      context,
                      connectionListenable: notifier,
                    );
                  },
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      // 进入 workspace 快捷路径后搜索过滤
      await tester.tap(
        find.byKey(
          ProjectDirectoryPickerScreen.shortcutKey('Documents/workspace'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ProjectDirectoryPickerScreen.searchToggleButtonKey),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(ProjectDirectoryPickerScreen.searchInputKey),
        'new-repo',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          ProjectDirectoryPickerScreen.entryKey('Documents/workspace/new-repo'),
        ),
        findsOneWidget,
      );
      expect(find.text('pigcode'), findsNothing);

      // 关闭筛选并点击新建文件夹，一步新建并添加为项目
      await tester.tap(
        find.byKey(ProjectDirectoryPickerScreen.searchToggleButtonKey),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ProjectDirectoryPickerScreen.createFolderButtonKey),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('project-create-dir-input')),
        'my-new-app',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('project-create-dir-confirm')),
      );
      await tester.pumpAndSettle();

      expect(
        host.calls.any(
          (c) =>
              c.method == MobileProjectMethods.createDir &&
              c.params['parentRelPath'] == 'Documents/workspace' &&
              c.params['name'] == 'my-new-app',
        ),
        isTrue,
      );
      expect(
        host.calls.any(
          (c) =>
              c.method == MobileProjectMethods.add &&
              c.params['relPath'] == 'Documents/workspace/my-new-app',
        ),
        isTrue,
      );
      expect(result?.displayPath, '~/Documents/workspace/my-new-app');
    },
  );

  testWidgets(
    'SidebarMenu exposes add-project button and long-press project actions',
    (tester) async {
      var addedTapped = false;
      String? renamedId;
      String? removedId;
      final focus = FocusNode();
      addTearDown(focus.dispose);

      const project = MobileProjectSummary(id: 'pr_1', name: 'AlphaRepo');
      final snapshot = SidebarSnapshot(
        projects: const [project],
        threads: const [],
        syncedAt: DateTime(2026, 11, 26),
      );

      await tester.pumpWidget(
        _app(
          SidebarMenu(
            snapshot: snapshot,
            selectedId: null,
            computerName: 'TestMac',
            online: true,
            onSelect: (_) {},
            onComputers: () {},
            focusNode: focus,
            onNewThread: (_) {},
            onAddProject: () => addedTapped = true,
            onRenameProject: (p) => renamedId = p.id,
            onRemoveProject: (p) => removedId = p.id,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(SidebarMenu.addProjectButtonKey));
      expect(addedTapped, isTrue);

      await tester.longPress(find.text('AlphaRepo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名项目'));
      await tester.pumpAndSettle();
      expect(renamedId, 'pr_1');

      await tester.longPress(find.text('AlphaRepo'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('从列表移除'));
      await tester.pumpAndSettle();
      expect(removedId, 'pr_1');
    },
  );

  testWidgets(
    'ProjectManageScreen hides HostScopeBar in single-host mode, switches hosts to route directory picker & worktrees to Host B, and blocks offline/legacy hosts',
    (tester) async {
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

      final rpcA = _ManageHost();
      final rpcB = _ManageHost()
        ..projects = [
          const MobileManagedProject(
            id: 'pr_b1',
            name: 'RemoteStudioApp',
            displayPath: '~/remote/studio-app',
            createdAt: '2026-11-29T00:00:00.000Z',
            threadCount: 5,
          ),
        ];
      final conn = _MultiHostManageConnection({
        localHostId: rpcA,
        'host-b': rpcB,
      });
      final connNotifier = ValueNotifier<MobileConnection?>(conn);
      final hostsNotifier = ValueNotifier<MobileHostCatalog?>(
        MobileHostCatalog(defaultTargetHostId: localHostId, hosts: [hostA]),
      );
      addTearDown(() async {
        connNotifier.dispose();
        hostsNotifier.dispose();
        await conn.dispose();
      });

      await tester.pumpWidget(
        ProviderScope(
          child: _app(
            ProjectManageScreen(
              connectionListenable: connNotifier,
              hostsListenable: hostsNotifier,
              computerName: 'MacBook Pro',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Single-host mode: zero noise, HostScopeBar hidden.
      expect(find.byKey(HostScopeBar.barKey), findsNothing);
      expect(find.text('Pigcode'), findsOneWidget);

      // Multi-host catalog arrives -> HostScopeBar renders chips.
      hostsNotifier.value = MobileHostCatalog(
        defaultTargetHostId: localHostId,
        hosts: [hostA, hostB, hostCOffline, hostDLegacy],
      );
      await tester.pumpAndSettle();
      expect(find.byKey(HostScopeBar.barKey), findsOneWidget);
      expect(find.byKey(HostScopeBar.chipKey('host-b')), findsOneWidget);

      // Switch to Host B -> loads Host B projects.
      await tester.tap(find.byKey(HostScopeBar.chipKey('host-b')));
      await tester.pumpAndSettle();
      expect(find.text('RemoteStudioApp'), findsOneWidget);
      expect(find.text('Pigcode'), findsNothing);
      expect(
        rpcB.calls.any((c) => c.method == MobileProjectMethods.list),
        isTrue,
      );

      // Add project via ProjectDirectoryPickerScreen routes to Host B, not Host A.
      rpcA.calls.clear();
      rpcB.calls.clear();
      await tester.tap(find.byKey(ProjectManageScreen.addButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          ProjectDirectoryPickerScreen.shortcutKey('Documents/workspace'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          ProjectDirectoryPickerScreen.quickAddKey(
            'Documents/workspace/new-repo',
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('project-add-confirm')));
      await tester.pumpAndSettle();
      expect(
        rpcB.calls.any((c) => c.method == MobileProjectMethods.add),
        isTrue,
      );
      expect(
        rpcA.calls.any((c) => c.method == MobileProjectMethods.add),
        isFalse,
      );

      // Open worktrees sheet for Host B project -> routes worktrees options RPC to Host B.
      rpcA.calls.clear();
      rpcB.calls.clear();
      await tester.tap(find.byKey(ProjectManageScreen.projectTileKey('pr_b1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('管理 worktree'));
      await tester.pumpAndSettle();
      expect(
        rpcB.calls.any(
          (c) =>
              c.method == MobileProjectWorktreeMethods.options &&
              c.params['projectId'] == 'pr_b1',
        ),
        isTrue,
      );
      expect(
        rpcA.calls.any((c) => c.method == MobileProjectWorktreeMethods.options),
        isFalse,
      );
      await tester.tap(find.byTooltip('关闭弹层'));
      await tester.pumpAndSettle();

      // Switch to offline Host C -> HostUnavailableNoticeCard + disabled add button.
      await tester.tap(find.byKey(HostScopeBar.chipKey('host-c')));
      await tester.pumpAndSettle();
      expect(find.byKey(HostUnavailableNoticeCard.cardKey), findsOneWidget);
      expect(find.text('主机「Linux Rig」当前离线'), findsOneWidget);
      expect(find.text('请确认这台主机在线且已连接到桌面端后重试。'), findsOneWidget);
      final addBtnOffline = tester.widget<IconButton>(
        find.byKey(ProjectManageScreen.addButtonKey),
      );
      expect(addBtnOffline.onPressed, isNull);

      // Switch to legacy Host D (online, !proxySupported) -> upgrade notice + disabled add button.
      await tester.tap(find.byKey(HostScopeBar.chipKey('host-d')));
      await tester.pumpAndSettle();
      expect(find.byKey(HostUnavailableNoticeCard.cardKey), findsOneWidget);
      expect(find.text('需更新远程主机「Old Mini」'), findsOneWidget);
      expect(find.text('请先将该主机上的 Pigcode 更新至支持多主机代理的版本。'), findsOneWidget);
      final addBtnLegacy = tester.widget<IconButton>(
        find.byKey(ProjectManageScreen.addButtonKey),
      );
      expect(addBtnLegacy.onPressed, isNull);

      // Switch back to Host B, then Host B becomes incompatible in live catalog -> immediate notice & disabled writes.
      await tester.tap(find.byKey(HostScopeBar.chipKey('host-b')));
      await tester.pumpAndSettle();
      expect(find.text('RemoteStudioApp'), findsOneWidget);
      hostsNotifier.value = MobileHostCatalog(
        defaultTargetHostId: localHostId,
        hosts: [
          hostA,
          const MobileHostDescriptor(
            id: 'host-b',
            name: 'Mac Studio',
            kind: MobileHostKind.desktop,
            badgeColor: MobileHostBadgeColor.green,
            status: MobileHostStatus.incompatible,
            proxySupported: false,
          ),
        ],
      );
      await tester.pumpAndSettle();
      expect(find.byKey(HostUnavailableNoticeCard.cardKey), findsOneWidget);
      expect(find.text('需更新远程主机「Mac Studio」'), findsOneWidget);
      expect(find.text('主机协议版本不兼容，请更新该主机上的 Pigcode'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(find.byKey(ProjectManageScreen.addButtonKey))
            .onPressed,
        isNull,
      );

      // Connecting status renders connecting title & subtitle cleanly.
      hostsNotifier.value = MobileHostCatalog(
        defaultTargetHostId: localHostId,
        hosts: [
          hostA,
          const MobileHostDescriptor(
            id: 'host-b',
            name: 'Mac Studio',
            kind: MobileHostKind.desktop,
            badgeColor: MobileHostBadgeColor.green,
            status: MobileHostStatus.connecting,
            proxySupported: true,
          ),
        ],
      );
      await tester.pumpAndSettle();
      expect(find.byKey(HostUnavailableNoticeCard.cardKey), findsOneWidget);
      expect(find.text('正在连接主机「Mac Studio」'), findsOneWidget);
      expect(find.text('正在建立连接，连接恢复后将自动刷新。'), findsOneWidget);
    },
  );

  testWidgets(
    'HostScopeConnectionBridge auto-subscribes connection.hosts when hostsListenable is omitted and falls back to local on host removal',
    (tester) async {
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

      final rpcA = _ManageHost();
      final rpcB = _ManageHost()
        ..projects = [
          const MobileManagedProject(
            id: 'pr_b1',
            name: 'FallbackHostBApp',
            displayPath: '~/remote/fallback',
            createdAt: '2026-11-29T00:00:00.000Z',
            threadCount: 1,
          ),
        ];
      final conn = _MultiHostManageConnection(
        {localHostId: rpcA, 'host-b': rpcB},
        catalog: MobileHostCatalog(
          defaultTargetHostId: localHostId,
          hosts: const [hostA, hostB],
        ),
      );
      final connNotifier = ValueNotifier<MobileConnection?>(conn);
      addTearDown(() async {
        connNotifier.dispose();
        await conn.dispose();
      });

      await tester.pumpWidget(
        _app(
          ProjectManageScreen(
            connectionListenable: connNotifier,
            computerName: 'MacBook Pro',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Catalog loaded & subscribed directly via connection.hosts -> HostScopeBar visible.
      expect(find.byKey(HostScopeBar.barKey), findsOneWidget);
      await tester.tap(find.byKey(HostScopeBar.chipKey('host-b')));
      await tester.pumpAndSettle();
      expect(find.text('FallbackHostBApp'), findsOneWidget);

      // Host B removed via live hosts.changed push (shrinking to single-host [hostA]):
      // Bridge auto-falls back to localHostId, hides HostScopeBar, reloads local projects,
      // and never traps the screen on HostUnavailableNoticeCard.
      rpcA.calls.clear();
      conn.emitCatalog(
        MobileHostCatalog(
          defaultTargetHostId: localHostId,
          hosts: const [hostA],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(HostScopeBar.barKey), findsNothing);
      expect(find.byKey(HostUnavailableNoticeCard.cardKey), findsNothing);
      expect(find.text('Pigcode'), findsOneWidget);
      expect(find.text('FallbackHostBApp'), findsNothing);
      expect(
        rpcA.calls.any((c) => c.method == MobileProjectMethods.list),
        isTrue,
      );
      expect(
        tester
            .widget<IconButton>(find.byKey(ProjectManageScreen.addButtonKey))
            .onPressed,
        isNotNull,
      );
    },
  );

  testWidgets('宿主断连时不会永久卡在加载态，且离线切换主机展示断连提示而非误导性空态', (tester) async {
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

    final listGateA = Completer<void>();
    final rpcA = _ManageHost()..listGate = listGateA;
    final rpcB = _ManageHost();
    final conn = _MultiHostManageConnection({
      localHostId: rpcA,
      'host-b': rpcB,
    });
    final connNotifier = ValueNotifier<MobileConnection?>(conn);
    final hostsNotifier = ValueNotifier<MobileHostCatalog?>(
      MobileHostCatalog(
        defaultTargetHostId: localHostId,
        hosts: const [hostA, hostB],
      ),
    );
    addTearDown(() async {
      if (!listGateA.isCompleted) listGateA.complete();
      connNotifier.dispose();
      hostsNotifier.dispose();
      await conn.dispose();
    });

    await tester.pumpWidget(
      _app(
        ProjectManageScreen(
          connectionListenable: connNotifier,
          hostsListenable: hostsNotifier,
          computerName: 'MacBook Pro',
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    // Root disconnects while initial _load() is still suspended.
    connNotifier.value = null;
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('电脑连接已断开，重连后将自动刷新。'), findsOneWidget);

    // Switching host chips while root is offline must show disconnected copy,
    // NOT misleading empty-state text.
    await tester.tap(find.byKey(HostScopeBar.chipKey('host-b')));
    await tester.pump();
    expect(find.text('电脑连接已断开，重连后将自动刷新。'), findsOneWidget);
    expect(find.text('这台电脑还没有添加项目'), findsNothing);
  });

  testWidgets('仅主机元数据变化（改名/改色）时更新展示名而不触发多余的列表重载', (tester) async {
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

    final rpcA = _ManageHost();
    final rpcB = _ManageHost()
      ..projects = [
        const MobileManagedProject(
          id: 'pr_b1',
          name: 'RemoteApp',
          displayPath: '~/remote/app',
          createdAt: '2026-11-29T00:00:00.000Z',
          threadCount: 1,
        ),
      ];
    final conn = _MultiHostManageConnection({
      localHostId: rpcA,
      'host-b': rpcB,
    });
    final connNotifier = ValueNotifier<MobileConnection?>(conn);
    final hostsNotifier = ValueNotifier<MobileHostCatalog?>(
      MobileHostCatalog(
        defaultTargetHostId: localHostId,
        hosts: const [hostA, hostB],
      ),
    );
    addTearDown(() async {
      connNotifier.dispose();
      hostsNotifier.dispose();
      await conn.dispose();
    });

    await tester.pumpWidget(
      _app(
        ProjectManageScreen(
          connectionListenable: connNotifier,
          hostsListenable: hostsNotifier,
          computerName: 'MacBook Pro',
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(HostScopeBar.chipKey('host-b')));
    await tester.pumpAndSettle();
    expect(find.text('RemoteApp'), findsOneWidget);

    rpcB.calls.clear();
    hostsNotifier.value = MobileHostCatalog(
      defaultTargetHostId: localHostId,
      hosts: const [
        hostA,
        MobileHostDescriptor(
          id: 'host-b',
          name: 'Studio M4',
          kind: MobileHostKind.desktop,
          badgeColor: MobileHostBadgeColor.violet,
          status: MobileHostStatus.connected,
          proxySupported: true,
          lastConnectedAt: 1732900000000,
        ),
      ],
    );
    await tester.pumpAndSettle();

    expect(find.text('Studio M4'), findsWidgets);
    expect(rpcB.calls, isEmpty);
  });
}
