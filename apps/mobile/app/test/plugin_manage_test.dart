import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_mobile/app_theme.dart';
import 'package:pigcode_mobile/manage/host_scope_bar.dart';
import 'package:pigcode_mobile/manage/manage_utils.dart';
import 'package:pigcode_mobile/manage/plugin_detail_sheet.dart';
import 'package:pigcode_mobile/manage/plugin_manage_screen.dart';

class _PluginManageHost implements HostRequests {
  final List<({String method, Map<String, Object?> params})> calls = [];
  bool failConflictOnEnable = false;
  Completer<void>? setEnabledGate;

  List<Map<String, dynamic>> plugins = [
    {
      'id': 'builtin.claude',
      'name': 'agent-claude',
      'displayName': 'Claude Code',
      'description': 'Anthropic 官方编码 Agent',
      'version': '1.0.0',
      'kind': 'agent',
      'enabled': true,
      'builtin': true,
      'apiVersion': 1,
      'permissions': <String>['process.spawn'],
      'provides': <String>['agent.claude'],
      'conflict': null,
      'error': null,
      'originKind': 'builtin',
      'marketplaceId': null,
      'marketplacePluginName': null,
      'originLabel': null,
      'canUpdate': false,
    },
    {
      'id': 'ui.demo',
      'name': 'demo-ui',
      'displayName': 'Demo UI',
      'description': 'English description',
      'version': '1.0.0',
      'kind': 'ui',
      'enabled': true,
      'builtin': false,
      'apiVersion': 1,
      'permissions': <String>['workspace.read', 'network.fetch'],
      'provides': <String>['ui.panel.demo'],
      'conflict': null,
      'error': null,
      'originKind': 'marketplace',
      'marketplaceId': 'pigcode',
      'marketplacePluginName': 'demo-ui',
      'originLabel': 'demo-ui@pigcode',
      'canUpdate': true,
    },
    {
      'id': 'cap.git-auth',
      'name': 'git-auth',
      'displayName': 'Git Auth Helper',
      'description': '凭据同步能力',
      'version': '0.8.0',
      'kind': 'capability',
      'enabled': false,
      'builtin': false,
      'apiVersion': 1,
      'permissions': <String>['keychain.read'],
      'provides': <String>['service.git-auth'],
      'conflict': '服务 service.git-auth 已被其他插件占用',
      'error': null,
      'originKind': 'npm',
      'marketplaceId': null,
      'marketplacePluginName': null,
      'originLabel': 'npm:git-auth',
      'canUpdate': true,
    },
    {
      'id': 'bundle.broken',
      'name': 'broken-pack',
      'displayName': 'Broken Bundle',
      'description': '组合扩展包',
      'version': '0.2.0',
      'kind': 'bundle',
      'enabled': true,
      'builtin': false,
      'apiVersion': 1,
      'permissions': <String>[],
      'provides': <String>[],
      'conflict': null,
      'error': '入口模块加载失败',
      'originKind': 'local',
      'marketplaceId': null,
      'marketplacePluginName': null,
      'originLabel': '本地目录',
      'canUpdate': false,
    },
  ];

  List<Map<String, dynamic>> marketplaces = [
    {
      'id': 'pigcode',
      'official': true,
      'displayName': 'Pigcode 官方市场',
      'description': '官方精选与社区插件',
      'owner': 'Pigcode',
      'sourceType': 'url',
      'sourceLabel': 'https://marketplace.pigcode.dev/marketplace.json',
      'sourceUrl': 'https://github.com/pigcode/marketplace',
      'enabled': true,
      'lastUpdated': '2026-11-26T00:00:00.000Z',
      'error': null,
      'plugins': [
        {
          'name': 'demo-ui',
          'displayName': 'Demo UI',
          'description': 'English description',
          'version': '1.2.0',
          'category': 'productivity',
          'iconUrl': null,
          'homepage': 'https://pigcode.dev',
          'author': 'Pigcode Team',
          'publisherType': 'official',
          'displayNameI18n': {'zh-CN': '演示界面插件', 'en': 'Demo UI'},
          'descriptionI18n': {'zh-CN': '官方界面增强工具', 'en': 'English description'},
          'sourceLabel': 'pigcode/demo-ui',
        },
        {
          'name': 'new-tool',
          'displayName': 'New Tool',
          'description': 'Useful official utility',
          'version': '2.0.0',
          'category': 'developer-tools',
          'iconUrl': null,
          'homepage': null,
          'author': 'Pigcode Team',
          'publisherType': 'official',
          'displayNameI18n': {'zh-CN': '官方效率工具', 'en': 'New Tool'},
          'descriptionI18n': {
            'zh-CN': '一键生成发布清单',
            'en': 'Useful official utility',
          },
          'sourceLabel': 'pigcode/new-tool',
        },
        {
          'name': 'community-theme',
          'displayName': 'Community Theme',
          'description': 'Community contributed theme pack',
          'version': '1.1.0',
          'category': 'ui',
          'iconUrl': null,
          'homepage': null,
          'author': 'Alice',
          'publisherType': 'community',
          'displayNameI18n': {'zh-CN': '社区配色主题'},
          'descriptionI18n': {'zh-CN': '社区维护的高对比主题'},
          'sourceLabel': 'community/theme',
        },
      ],
    },
    {
      'id': 'team-internal',
      'official': false,
      'displayName': '团队私有市场',
      'description': '内部工具集',
      'owner': 'Team',
      'sourceType': 'git',
      'sourceLabel': 'git@internal/plugins.git',
      'sourceUrl': null,
      'enabled': true,
      'lastUpdated': '2026-11-26T00:00:00.000Z',
      'error': null,
      'plugins': [
        {
          'name': 'deploy-bot',
          'displayName': '发布助手',
          'description': '内部灰度发布插件',
          'version': '3.0.1',
          'category': 'ops',
          'iconUrl': null,
          'homepage': null,
          'author': 'Infra',
          'publisherType': null,
          'sourceLabel': 'team-internal/deploy-bot',
        },
      ],
    },
    {
      'id': 'broken-personal',
      'official': false,
      'displayName': '离线私有源',
      'description': null,
      'owner': null,
      'sourceType': 'url',
      'sourceLabel': 'https://broken.example.com/market.json',
      'sourceUrl': null,
      'enabled': true,
      'lastUpdated': null,
      'error': '拉取索引超时',
      'plugins': <Map<String, dynamic>>[],
    },
  ];

  @override
  Stream<Map<String, dynamic>> get notifications => const Stream.empty();

  @override
  Future<Object?> call(String method, Map<String, Object?> params) async {
    calls.add((method: method, params: Map<String, Object?>.from(params)));
    switch (method) {
      case MobilePluginMethods.list:
        return {'plugins': plugins, 'truncated': false};
      case MobilePluginMethods.marketplaces:
      case MobilePluginMethods.refreshMarketplaces:
        return {'marketplaces': marketplaces, 'truncated': false};
      case MobilePluginMethods.setEnabled:
        final gate = setEnabledGate;
        if (gate != null && !gate.isCompleted) {
          await gate.future;
        }
        final id = params['id'] as String;
        final enabled = params['enabled'] as bool;
        if (failConflictOnEnable && id == 'cap.git-auth' && enabled) {
          throw const MobileRpcFailure(
            MobileRpcProblem(
              code: 'PLUGIN_CONFLICT',
              message: '服务 service.git-auth 已被其他插件占用',
              retryable: false,
            ),
          );
        }
        final idx = plugins.indexWhere((p) => p['id'] == id);
        final updated = Map<String, dynamic>.from(plugins[idx])
          ..['enabled'] = enabled;
        plugins = [
          for (var i = 0; i < plugins.length; i++)
            i == idx ? updated : plugins[i],
        ];
        return {'plugin': updated};
      case MobilePluginMethods.update:
        final id = params['id'] as String;
        final idx = plugins.indexWhere((p) => p['id'] == id);
        final updated = Map<String, dynamic>.from(plugins[idx])
          ..['version'] = '1.2.0';
        plugins = [
          for (var i = 0; i < plugins.length; i++)
            i == idx ? updated : plugins[i],
        ];
        return {'plugin': updated};
      case MobilePluginMethods.uninstall:
        final id = params['id'] as String;
        plugins = plugins.where((p) => p['id'] != id).toList();
        return {'uninstalled': true};
      case MobilePluginMethods.installFromMarketplace:
        final marketId = params['marketplace'] as String;
        final name = params['name'] as String;
        final market = marketplaces.firstWhere((m) => m['id'] == marketId);
        final entry = (market['plugins'] as List)
            .cast<Map<String, dynamic>>()
            .firstWhere((e) => e['name'] == name);
        final created = <String, dynamic>{
          'id': 'market.$name',
          'name': name,
          'displayName': entry['displayName'] ?? name,
          'description': entry['description'],
          'version': entry['version'] ?? '1.0.0',
          'kind': 'capability',
          'enabled': true,
          'builtin': false,
          'apiVersion': 1,
          'permissions': <String>['workspace.read'],
          'provides': <String>[],
          'conflict': null,
          'error': null,
          'originKind': 'marketplace',
          'marketplaceId': marketId,
          'marketplacePluginName': name,
          'originLabel': '$name@$marketId',
          'canUpdate': true,
        };
        plugins = [...plugins, created];
        return {'plugin': created};
      default:
        throw StateError('Unexpected method: $method');
    }
  }
}

class _FakePluginConnection implements MobileConnection {
  _FakePluginConnection(HostRequests host, {this.supportsPluginManage = true})
    : plugins = MobilePluginManageClient(
        host,
        supportsPluginManage: supportsPluginManage,
      );

  @override
  String get computerName => 'StudioMac';
  @override
  final bool supportsPluginManage;
  @override
  final MobilePluginManageClient plugins;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _wrap(Widget home, {Brightness brightness = Brightness.light}) =>
    MaterialApp(theme: pigcodeTheme(brightness), home: home);

void main() {
  testWidgets(
    'Installed tab groups by kind in order, shows badges/errors, filters by search, toggles switch, and reports PLUGIN_CONFLICT',
    (tester) async {
      final host = _PluginManageHost()..failConflictOnEnable = true;
      final conn = _FakePluginConnection(host);
      final notifier = ValueNotifier<MobileConnection?>(conn);
      addTearDown(notifier.dispose);

      await tester.pumpWidget(
        _wrap(PluginManageScreen(connectionListenable: notifier)),
      );
      await tester.pumpAndSettle();

      // Verify concurrent initial fetches.
      expect(
        host.calls.any((c) => c.method == MobilePluginMethods.list),
        isTrue,
      );
      expect(
        host.calls.any((c) => c.method == MobilePluginMethods.marketplaces),
        isTrue,
      );

      // Verify group headings appear in order: Agent -> 界面 -> 能力 -> 组合包.
      final agentY = tester.getTopLeft(find.text('Agent')).dy;
      final uiY = tester.getTopLeft(find.text('界面')).dy;
      expect(agentY, lessThan(uiY));

      // Verify badges, localized name from official marketplace, and update badge.
      expect(find.text('Claude Code'), findsOneWidget);
      expect(find.text('内置'), findsOneWidget);
      expect(find.text('演示界面插件'), findsOneWidget);
      expect(find.text('有更新'), findsOneWidget);

      // Scroll down to verify capability conflict and bundle error cards.
      final listScrollable = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('组合包'),
        200,
        scrollable: listScrollable,
      );
      await tester.pumpAndSettle();
      final capY = tester.getTopLeft(find.text('能力')).dy;
      final bundleY = tester.getTopLeft(find.text('组合包')).dy;
      expect(capY, lessThan(bundleY));
      expect(
        find.textContaining('服务 service.git-auth 已被其他插件占用'),
        findsOneWidget,
      );
      expect(find.textContaining('入口模块加载失败'), findsOneWidget);

      // Toggle conflicting capability plugin -> PLUGIN_CONFLICT SnackBar shown.
      await tester.ensureVisible(
        find.byKey(PluginManageScreen.pluginToggleKey('cap.git-auth')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(PluginManageScreen.pluginToggleKey('cap.git-auth')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('服务 service.git-auth 已被其他插件占用'), findsWidgets);

      // Refresh button in Installed tab refreshes list without refreshMarketplaces.
      host.calls.clear();
      await tester.tap(find.byKey(PluginManageScreen.refreshButtonKey));
      await tester.pumpAndSettle();
      expect(
        host.calls.any((c) => c.method == MobilePluginMethods.list),
        isTrue,
      );
      expect(
        host.calls.any(
          (c) => c.method == MobilePluginMethods.refreshMarketplaces,
        ),
        isFalse,
      );

      // Search filters by package name and description.
      await tester.enterText(
        find.byKey(PluginManageScreen.searchInputKey),
        'demo-ui',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(PluginManageScreen.pluginCardKey('ui.demo')),
        findsOneWidget,
      );
      expect(
        find.byKey(PluginManageScreen.pluginCardKey('builtin.claude')),
        findsNothing,
      );

      // Toggle UI plugin off.
      await tester.tap(
        find.byKey(PluginManageScreen.pluginToggleKey('ui.demo')),
      );
      await tester.pumpAndSettle();
      expect(
        host.calls.any(
          (c) =>
              c.method == MobilePluginMethods.setEnabled &&
              c.params['id'] == 'ui.demo' &&
              c.params['enabled'] == false,
        ),
        isTrue,
      );
      final switchWidget = tester.widget<Switch>(
        find.byKey(PluginManageScreen.pluginToggleKey('ui.demo')),
      );
      expect(switchWidget.value, isFalse);

      // Clear search restores full list.
      await tester.tap(find.byKey(PluginManageScreen.searchClearKey));
      await tester.pumpAndSettle();
      expect(
        find.byKey(PluginManageScreen.pluginCardKey('builtin.claude')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Installed detail sheet hides uninstall for builtin, updates & uninstalls third-party with confirmation',
    (tester) async {
      final host = _PluginManageHost();
      final conn = _FakePluginConnection(host);
      final notifier = ValueNotifier<MobileConnection?>(conn);
      addTearDown(notifier.dispose);

      await tester.pumpWidget(
        _wrap(PluginManageScreen(connectionListenable: notifier)),
      );
      await tester.pumpAndSettle();

      // 1. Open builtin plugin detail sheet.
      await tester.tap(
        find.byKey(PluginManageScreen.pluginCardKey('builtin.claude')),
      );
      await tester.pumpAndSettle();

      expect(find.text('process.spawn'), findsOneWidget);
      expect(find.text('agent.claude'), findsOneWidget);
      expect(find.byKey(PluginDetailSheet.uninstallButtonKey), findsNothing);
      expect(find.byKey(PluginDetailSheet.updateButtonKey), findsNothing);
      expect(find.text('内置插件不能卸载，如需关闭请在列表中停用'), findsOneWidget);

      // Dismiss sheet.
      await tester.tap(find.byTooltip('关闭弹层'));
      await tester.pumpAndSettle();

      // 2. Open third-party updatable plugin detail sheet -> update plugin.
      await tester.tap(find.byKey(PluginManageScreen.pluginCardKey('ui.demo')));
      await tester.pumpAndSettle();

      expect(find.text('workspace.read'), findsOneWidget);
      expect(find.text('network.fetch'), findsOneWidget);
      expect(find.text('ui.panel.demo'), findsOneWidget);
      expect(find.text('demo-ui@pigcode'), findsOneWidget);
      expect(find.byKey(PluginDetailSheet.updateButtonKey), findsOneWidget);
      expect(find.textContaining('v1.2.0'), findsWidgets);
      expect(find.byKey(PluginDetailSheet.uninstallButtonKey), findsOneWidget);

      await tester.ensureVisible(find.byKey(PluginDetailSheet.updateButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(PluginDetailSheet.updateButtonKey));
      await tester.pumpAndSettle();

      expect(
        host.calls.any(
          (c) =>
              c.method == MobilePluginMethods.update &&
              c.params['id'] == 'ui.demo',
        ),
        isTrue,
      );
      expect(find.text('有更新'), findsNothing);
      expect(find.text('v1.2.0'), findsOneWidget);

      // 3. Re-open third-party detail sheet -> uninstall with two-step dialog.
      await tester.tap(find.byKey(PluginManageScreen.pluginCardKey('ui.demo')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(PluginDetailSheet.uninstallButtonKey),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(PluginDetailSheet.uninstallButtonKey));
      await tester.pumpAndSettle();

      expect(find.text('卸载插件？'), findsOneWidget);
      expect(find.text('卸载后将移除插件文件；如果它是当前默认 Agent，将自动恢复为自动选择'), findsOneWidget);

      // Cancel first -> plugin still remains.
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.byKey(PluginDetailSheet.uninstallButtonKey), findsOneWidget);

      // Confirm uninstall -> removes plugin and closes sheet.
      await tester.tap(find.byKey(PluginDetailSheet.uninstallButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(PluginDetailSheet.uninstallConfirmKey));
      await tester.pumpAndSettle();

      expect(
        host.calls.any(
          (c) =>
              c.method == MobilePluginMethods.uninstall &&
              c.params['id'] == 'ui.demo',
        ),
        isTrue,
      );
      expect(
        find.byKey(PluginManageScreen.pluginCardKey('ui.demo')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Marketplace tab filters official/community/personal, handles per-market error, refreshes, and installs plugin',
    (tester) async {
      final host = _PluginManageHost();
      final conn = _FakePluginConnection(host);
      final notifier = ValueNotifier<MobileConnection?>(conn);
      addTearDown(notifier.dispose);

      await tester.pumpWidget(
        _wrap(PluginManageScreen(connectionListenable: notifier)),
      );
      await tester.pumpAndSettle();

      // Switch to Marketplace tab.
      await tester.tap(find.byKey(PluginManageScreen.marketplaceTabKey));
      await tester.pumpAndSettle();

      // Official filter active by default: official entries shown, community & personal hidden.
      expect(
        find.byKey(
          PluginManageScreen.marketPluginCardKey('pigcode', 'demo-ui'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(
          PluginManageScreen.marketPluginCardKey('pigcode', 'new-tool'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(
          PluginManageScreen.marketPluginCardKey('pigcode', 'community-theme'),
        ),
        findsNothing,
      );
      expect(find.text('添加自定义市场源或本地路径安装请在电脑端操作'), findsOneWidget);

      // Switch to Community filter.
      await tester.tap(find.byKey(PluginManageScreen.marketFilterCommunityKey));
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          PluginManageScreen.marketPluginCardKey('pigcode', 'community-theme'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(
          PluginManageScreen.marketPluginCardKey('pigcode', 'new-tool'),
        ),
        findsNothing,
      );

      // Switch to Personal market filter: shows healthy market and soft error on failing market.
      await tester.tap(find.byKey(PluginManageScreen.marketFilterPersonalKey));
      await tester.pumpAndSettle();
      expect(find.text('团队私有市场'), findsOneWidget);
      expect(
        find.byKey(
          PluginManageScreen.marketPluginCardKey('team-internal', 'deploy-bot'),
        ),
        findsOneWidget,
      );
      expect(find.text('离线私有源'), findsOneWidget);
      expect(find.textContaining('拉取索引超时'), findsOneWidget);

      // Refresh button in Marketplace tab triggers refreshMarketplaces + list.
      host.calls.clear();
      await tester.tap(find.byKey(PluginManageScreen.refreshButtonKey));
      await tester.pumpAndSettle();
      expect(
        host.calls.any(
          (c) => c.method == MobilePluginMethods.refreshMarketplaces,
        ),
        isTrue,
      );
      expect(
        host.calls.any((c) => c.method == MobilePluginMethods.list),
        isTrue,
      );

      // Back to Official filter and install 'new-tool'.
      await tester.tap(find.byKey(PluginManageScreen.marketFilterOfficialKey));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(PluginManageScreen.marketInstallButtonKey('new-tool')),
      );
      await tester.pumpAndSettle();

      expect(
        host.calls.any(
          (c) =>
              c.method == MobilePluginMethods.installFromMarketplace &&
              c.params['marketplace'] == 'pigcode' &&
              c.params['name'] == 'new-tool',
        ),
        isTrue,
      );
      expect(find.text('已安装 官方效率工具'), findsOneWidget);
      expect(
        find.byKey(PluginManageScreen.marketInstallButtonKey('new-tool')),
        findsNothing,
      );
      // Card now shows muted '已安装' badge.
      expect(
        find.descendant(
          of: find.byKey(
            PluginManageScreen.marketPluginCardKey('pigcode', 'new-tool'),
          ),
          matching: find.text('已安装'),
        ),
        findsOneWidget,
      );

      // Open marketplace detail sheet for a community plugin and install from sheet.
      await tester.tap(find.byKey(PluginManageScreen.marketFilterCommunityKey));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          PluginManageScreen.marketPluginCardKey('pigcode', 'community-theme'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(PluginDetailSheet),
          matching: find.text('Alice'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(PluginDetailSheet),
          matching: find.text('社区维护的高对比主题'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(PluginDetailSheet.installButtonKey), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(PluginDetailSheet.installButtonKey),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(PluginDetailSheet.installButtonKey));
      await tester.pumpAndSettle();
      expect(
        host.calls.any(
          (c) =>
              c.method == MobilePluginMethods.installFromMarketplace &&
              c.params['marketplace'] == 'pigcode' &&
              c.params['name'] == 'community-theme',
        ),
        isTrue,
      );
    },
  );

  testWidgets(
    'Offline state shows ManageOfflineBanner, disables all write controls, and recovers on reconnect',
    (tester) async {
      final host1 = _PluginManageHost();
      final host2 = _PluginManageHost();
      final conn1 = _FakePluginConnection(host1);
      final conn2 = _FakePluginConnection(host2);
      final notifier = ValueNotifier<MobileConnection?>(conn1);
      addTearDown(notifier.dispose);

      await tester.pumpWidget(
        _wrap(
          PluginManageScreen(connectionListenable: notifier),
          brightness: Brightness.dark,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(ManageOfflineBanner.bannerKey), findsNothing);

      // Go offline.
      notifier.value = null;
      await tester.pump();

      expect(find.byKey(ManageOfflineBanner.bannerKey), findsOneWidget);

      // Refresh button disabled.
      final refreshBtn = tester.widget<IconButton>(
        find.byKey(PluginManageScreen.refreshButtonKey),
      );
      expect(refreshBtn.onPressed, isNull);

      // Switch disabled.
      final toggleSwitch = tester.widget<Switch>(
        find.byKey(PluginManageScreen.pluginToggleKey('ui.demo')),
      );
      expect(toggleSwitch.onChanged, isNull);

      // Marketplace install/update buttons disabled.
      await tester.tap(find.byKey(PluginManageScreen.marketplaceTabKey));
      await tester.pumpAndSettle();
      final installBtn = tester.widget<FilledButton>(
        find.byKey(PluginManageScreen.marketInstallButtonKey('new-tool')),
      );
      expect(installBtn.onPressed, isNull);
      final updateBtn = tester.widget<FilledButton>(
        find.byKey(PluginManageScreen.marketUpdateButtonKey('demo-ui')),
      );
      expect(updateBtn.onPressed, isNull);

      // Reconnect with new connection -> banner clears, host2 reloads, controls re-enable.
      notifier.value = conn2;
      await tester.pumpAndSettle();

      expect(find.byKey(ManageOfflineBanner.bannerKey), findsNothing);
      expect(
        host2.calls.any((c) => c.method == MobilePluginMethods.list),
        isTrue,
      );
      expect(
        host2.calls.any((c) => c.method == MobilePluginMethods.marketplaces),
        isTrue,
      );
      final recoveredInstallBtn = tester.widget<FilledButton>(
        find.byKey(PluginManageScreen.marketInstallButtonKey('new-tool')),
      );
      expect(recoveredInstallBtn.onPressed, isNotNull);
    },
  );

  testWidgets(
    'PluginManageScreen switches to Host B to load/toggle/install plugins and blocks offline/legacy hosts',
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
        status: MobileHostStatus.authFailed,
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

      final rpcA = _PluginManageHost();
      final rpcB = _PluginManageHost()
        ..plugins = [
          {
            'id': 'remote.tool',
            'name': 'remote-tool',
            'displayName': '远端加速插件',
            'description': '仅安装在远端主机',
            'version': '2.0.0',
            'kind': 'capability',
            'enabled': true,
            'builtin': false,
            'apiVersion': 1,
            'permissions': <String>[],
            'provides': <String>[],
            'conflict': null,
            'error': null,
            'originKind': 'npm',
            'marketplaceId': null,
            'marketplacePluginName': null,
            'originLabel': 'npm:remote-tool',
            'canUpdate': false,
          },
        ];
      final conn = _MultiHostPluginConnection({
        localHostId: rpcA,
        'host-b': rpcB,
      });
      final connNotifier = ValueNotifier<MobileConnection?>(conn);
      final hostsNotifier = ValueNotifier<MobileHostCatalog?>(
        MobileHostCatalog(
          defaultTargetHostId: localHostId,
          hosts: [hostA, hostB, hostCOffline, hostDLegacy],
        ),
      );
      addTearDown(connNotifier.dispose);
      addTearDown(hostsNotifier.dispose);

      await tester.pumpWidget(
        _wrap(
          PluginManageScreen(
            connectionListenable: connNotifier,
            hostsListenable: hostsNotifier,
            computerName: 'MacBook Pro',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(HostScopeBar.barKey), findsOneWidget);
      expect(find.text('Claude Code'), findsOneWidget);

      // Switch to Host B -> loads Host B plugins.
      await tester.tap(find.byKey(HostScopeBar.chipKey('host-b')));
      await tester.pumpAndSettle();
      expect(find.text('远端加速插件'), findsOneWidget);
      expect(find.text('Claude Code'), findsNothing);

      // Toggle Host B plugin -> routes setEnabled to Host B only.
      rpcA.calls.clear();
      rpcB.calls.clear();
      await tester.tap(
        find.byKey(PluginManageScreen.pluginToggleKey('remote.tool')),
      );
      await tester.pumpAndSettle();
      expect(
        rpcB.calls.any(
          (c) =>
              c.method == MobilePluginMethods.setEnabled &&
              c.params['id'] == 'remote.tool' &&
              c.params['enabled'] == false,
        ),
        isTrue,
      );
      expect(
        rpcA.calls.any((c) => c.method == MobilePluginMethods.setEnabled),
        isFalse,
      );

      // Install from marketplace on Host B -> routes installFromMarketplace to Host B only.
      await tester.tap(find.byKey(PluginManageScreen.marketplaceTabKey));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(PluginManageScreen.marketInstallButtonKey('new-tool')),
      );
      await tester.pumpAndSettle();
      expect(
        rpcB.calls.any(
          (c) =>
              c.method == MobilePluginMethods.installFromMarketplace &&
              c.params['name'] == 'new-tool',
        ),
        isTrue,
      );
      expect(
        rpcA.calls.any(
          (c) => c.method == MobilePluginMethods.installFromMarketplace,
        ),
        isFalse,
      );

      // Switch to authFailed Host C -> renders HostUnavailableNoticeCard & disables mutations.
      await tester.tap(find.byKey(HostScopeBar.chipKey('host-c')));
      await tester.pumpAndSettle();
      expect(find.byKey(HostUnavailableNoticeCard.cardKey), findsOneWidget);
      expect(find.text('主机「Linux Rig」认证失败'), findsOneWidget);
      expect(find.text('主机身份验证失败'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(find.byKey(PluginManageScreen.refreshButtonKey))
            .onPressed,
        isNull,
      );
      expect(
        find.byKey(PluginManageScreen.pluginToggleKey('remote.tool')),
        findsNothing,
      );

      // Switch to legacy Host D -> renders upgrade notice & disables mutations.
      await tester.tap(find.byKey(HostScopeBar.chipKey('host-d')));
      await tester.pumpAndSettle();
      expect(find.byKey(HostUnavailableNoticeCard.cardKey), findsOneWidget);
      expect(find.text('需更新远程主机「Old Mini」'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(find.byKey(PluginManageScreen.refreshButtonKey))
            .onPressed,
        isNull,
      );
    },
  );

  testWidgets(
    'In-flight plugin toggle on Host A completing after switching to Host B does not pollute Host B list',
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

      final toggleGateA = Completer<void>();
      final rpcA = _PluginManageHost()..setEnabledGate = toggleGateA;
      final rpcB = _PluginManageHost()
        ..plugins = [
          {
            'id': 'remote.only',
            'name': 'remote-only',
            'displayName': '远端独占插件',
            'description': '仅在 Host B',
            'version': '1.0.0',
            'kind': 'capability',
            'enabled': true,
            'builtin': false,
            'apiVersion': 1,
            'permissions': <String>[],
            'provides': <String>[],
            'conflict': null,
            'error': null,
            'originKind': 'npm',
            'marketplaceId': null,
            'marketplacePluginName': null,
            'originLabel': 'npm:remote-only',
            'canUpdate': false,
          },
        ];
      final conn = _MultiHostPluginConnection({
        localHostId: rpcA,
        'host-b': rpcB,
      });
      final connNotifier = ValueNotifier<MobileConnection?>(conn);
      final hostsNotifier = ValueNotifier<MobileHostCatalog?>(
        MobileHostCatalog(
          defaultTargetHostId: localHostId,
          hosts: [hostA, hostB],
        ),
      );
      addTearDown(connNotifier.dispose);
      addTearDown(hostsNotifier.dispose);

      await tester.pumpWidget(
        _wrap(
          PluginManageScreen(
            connectionListenable: connNotifier,
            hostsListenable: hostsNotifier,
            computerName: 'MacBook Pro',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Start toggling 'ui.demo' on Host A (suspended by toggleGateA).
      await tester.tap(
        find.byKey(PluginManageScreen.pluginToggleKey('ui.demo')),
      );
      await tester.pump();

      // Rapidly switch to Host B before Host A's toggle finishes.
      await tester.tap(find.byKey(HostScopeBar.chipKey('host-b')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(PluginManageScreen.pluginCardKey('remote.only')),
        findsOneWidget,
      );
      expect(
        find.byKey(PluginManageScreen.pluginCardKey('ui.demo')),
        findsNothing,
      );

      // Complete Host A's in-flight toggle -> must NOT upsert 'ui.demo' into Host B or trigger Host B reload.
      rpcB.calls.clear();
      toggleGateA.complete();
      await tester.pumpAndSettle();

      expect(
        find.byKey(PluginManageScreen.pluginCardKey('remote.only')),
        findsOneWidget,
      );
      expect(
        find.byKey(PluginManageScreen.pluginCardKey('ui.demo')),
        findsNothing,
      );
      expect(rpcB.calls, isEmpty);
    },
  );

  testWidgets('远端主机插件详情抽屉打开期间若该主机被移除，详情页置为离线且不会向本地主机执行卸载', (tester) async {
    const hostA = MobileHostDescriptor(
      id: localHostId,
      name: 'MacBook Pro',
      kind: MobileHostKind.desktop,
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

    final rpcA = _PluginManageHost();
    final rpcB = _PluginManageHost()
      ..plugins = [
        {
          'id': 'ui.demo',
          'name': 'ui-demo',
          'displayName': '远端主题包',
          'description': '远端同名插件',
          'version': '2.0.0',
          'kind': 'ui',
          'enabled': true,
          'builtin': false,
          'apiVersion': 1,
          'permissions': <String>[],
          'provides': <String>[],
          'conflict': null,
          'error': null,
          'originKind': 'npm',
          'marketplaceId': null,
          'marketplacePluginName': null,
          'originLabel': 'npm:ui-demo',
          'canUpdate': false,
        },
      ];
    final conn = _MultiHostPluginConnection({
      localHostId: rpcA,
      'host-b': rpcB,
    });
    final connNotifier = ValueNotifier<MobileConnection?>(conn);
    final hostsNotifier = ValueNotifier<MobileHostCatalog?>(
      MobileHostCatalog(
        defaultTargetHostId: localHostId,
        hosts: [hostA, hostB],
      ),
    );
    addTearDown(connNotifier.dispose);
    addTearDown(hostsNotifier.dispose);

    await tester.pumpWidget(
      _wrap(
        PluginManageScreen(
          connectionListenable: connNotifier,
          hostsListenable: hostsNotifier,
          computerName: 'MacBook Pro',
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Switch to Host B and open installed plugin detail sheet for 'ui.demo'.
    await tester.tap(find.byKey(HostScopeBar.chipKey('host-b')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(PluginManageScreen.pluginCardKey('ui.demo')));
    await tester.pumpAndSettle();
    expect(find.byKey(PluginDetailSheet.uninstallButtonKey), findsOneWidget);

    // Remove Host B while the detail sheet is open.
    rpcA.calls.clear();
    rpcB.calls.clear();
    hostsNotifier.value = MobileHostCatalog(
      defaultTargetHostId: localHostId,
      hosts: [hostA],
    );
    await tester.pumpAndSettle();

    // Uninstall button must be disabled (pinned connection became null),
    // and tapping must NOT uninstall 'ui.demo' on Local Host A.
    final uninstallBtn = tester.widget<OutlinedButton>(
      find.byKey(PluginDetailSheet.uninstallButtonKey),
    );
    expect(uninstallBtn.onPressed, isNull);
    await tester.tap(
      find.byKey(PluginDetailSheet.uninstallButtonKey),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();
    expect(
      rpcA.calls.any((c) => c.method == MobilePluginMethods.uninstall),
      isFalse,
    );
    expect(
      rpcB.calls.any((c) => c.method == MobilePluginMethods.uninstall),
      isFalse,
    );
  });

  testWidgets('远端主机短暂离线恢复后，离线前遗留的在途写操作完成不会污染恢复后的状态或弹旧提示', (tester) async {
    const hostA = MobileHostDescriptor(
      id: localHostId,
      name: 'MacBook Pro',
      kind: MobileHostKind.desktop,
      badgeColor: MobileHostBadgeColor.blue,
      status: MobileHostStatus.connected,
      proxySupported: true,
    );
    const hostBOnline = MobileHostDescriptor(
      id: 'host-b',
      name: 'Mac Studio',
      kind: MobileHostKind.desktop,
      badgeColor: MobileHostBadgeColor.green,
      status: MobileHostStatus.connected,
      proxySupported: true,
    );
    const hostBOffline = MobileHostDescriptor(
      id: 'host-b',
      name: 'Mac Studio',
      kind: MobileHostKind.desktop,
      badgeColor: MobileHostBadgeColor.green,
      status: MobileHostStatus.offline,
      proxySupported: true,
    );

    final toggleGateB = Completer<void>();
    final rpcA = _PluginManageHost();
    final rpcB = _PluginManageHost()
      ..setEnabledGate = toggleGateB
      ..plugins = [
        {
          'id': 'remote.only',
          'name': 'remote-only',
          'displayName': '远端独占插件',
          'description': '仅在 Host B',
          'version': '1.0.0',
          'kind': 'capability',
          'enabled': true,
          'builtin': false,
          'apiVersion': 1,
          'permissions': <String>[],
          'provides': <String>[],
          'conflict': null,
          'error': null,
          'originKind': 'npm',
          'marketplaceId': null,
          'marketplacePluginName': null,
          'originLabel': 'npm:remote-only',
          'canUpdate': false,
        },
      ];
    final conn = _MultiHostPluginConnection({
      localHostId: rpcA,
      'host-b': rpcB,
    });
    final connNotifier = ValueNotifier<MobileConnection?>(conn);
    final hostsNotifier = ValueNotifier<MobileHostCatalog?>(
      MobileHostCatalog(
        defaultTargetHostId: localHostId,
        hosts: [hostA, hostBOnline],
      ),
    );
    addTearDown(connNotifier.dispose);
    addTearDown(hostsNotifier.dispose);

    await tester.pumpWidget(
      _wrap(
        PluginManageScreen(
          connectionListenable: connNotifier,
          hostsListenable: hostsNotifier,
          computerName: 'MacBook Pro',
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(HostScopeBar.chipKey('host-b')));
    await tester.pumpAndSettle();

    // Start toggling on Host B (suspended by toggleGateB).
    await tester.tap(
      find.byKey(PluginManageScreen.pluginToggleKey('remote.only')),
    );
    await tester.pump();

    // Host B drops offline -> unavailableHost != null must bump _hostEpoch and clear busy set.
    hostsNotifier.value = MobileHostCatalog(
      defaultTargetHostId: localHostId,
      hosts: [hostA, hostBOffline],
    );
    await tester.pumpAndSettle();
    expect(find.byKey(HostUnavailableNoticeCard.cardKey), findsOneWidget);

    // Host B quickly reconnects while the old toggle RPC is still pending.
    hostsNotifier.value = MobileHostCatalog(
      defaultTargetHostId: localHostId,
      hosts: [hostA, hostBOnline],
    );
    await tester.pumpAndSettle();
    final toggleAfterReconnect = tester.widget<Switch>(
      find.byKey(PluginManageScreen.pluginToggleKey('remote.only')),
    );
    expect(toggleAfterReconnect.value, isTrue);
    expect(toggleAfterReconnect.onChanged, isNotNull);

    // Now the stale pre-disconnect RPC finally resolves with enabled=false -> must be ignored!
    toggleGateB.complete();
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Switch>(
            find.byKey(PluginManageScreen.pluginToggleKey('remote.only')),
          )
          .value,
      isTrue,
    );
  });
}

class _ScopedPluginProxyRpc implements HostRequests {
  _ScopedPluginProxyRpc(this.hostsById);

  final Map<String, _PluginManageHost> hostsById;

  @override
  Stream<Map<String, dynamic>> get notifications => const Stream.empty();

  @override
  Future<Object?> call(String method, Map<String, Object?> params) {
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

class _MultiHostPluginConnection implements MobileConnection {
  _MultiHostPluginConnection(Map<String, _PluginManageHost> hostsById)
    : _rootRpc = _ScopedPluginProxyRpc(hostsById),
      plugins = MobilePluginManageClient(
        hostsById[localHostId]!,
        supportsPluginManage: true,
      );

  final _ScopedPluginProxyRpc _rootRpc;
  final Map<String, MobileHostScope> _scopes = {};

  @override
  String get computerName => 'MacBook Pro';
  @override
  bool get supportsPluginManage => true;
  @override
  bool get supportsHostProxy => true;
  @override
  final MobilePluginManageClient plugins;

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
