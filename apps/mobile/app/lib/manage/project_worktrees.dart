import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_transport/pigcode_transport.dart';

import '../mobile_sheet.dart';
import '../multi_computer_summary.dart';
import 'manage_form_widgets.dart';
import 'manage_utils.dart';

final projectWorktreeOptionsProvider = FutureProvider.autoDispose
    .family<MobileProjectWorktreeOptions, (MobileConnection, String)>(
      (_, target) => target.$1.projectWorktrees.options(target.$2),
    );

bool sameLogicalProject(String first, String second) =>
    first.trim().toLowerCase() == second.trim().toLowerCase();

Future<String?> pickWorkspaceHost(
  BuildContext context,
  List<ComputerSummaryEntry> hosts,
  String selectedKey,
) => ManageSelectSheet.show<String>(
  context,
  title: '选择运行主机',
  selected: selectedKey,
  options: [
    for (final entry in hosts)
      ManageSelectOption(
        value: entry.profile.computerKey,
        label: entry.profile.name,
        subtitle: entry.isRevoked
            ? '配对已失效'
            : entry.activeConnected || entry.isOnline
            ? '在线'
            : '等待连接',
        enabled: !entry.isRevoked,
      ),
  ],
);

String worktreeBaseLabel(MobileProjectWorktreeOptions options, String ref) {
  if (ref == 'HEAD') {
    return options.currentBranch == null
        ? '当前 HEAD'
        : '当前 HEAD（${options.currentBranch}）';
  }
  return ref.replaceFirst(RegExp(r'^refs/(heads|remotes)/'), '');
}

Future<MobileDraftWorktreeStart?> showWorktreeStart(
  BuildContext context,
  MobileProjectWorktreeOptions options, {
  MobileDraftWorktreeStart? initial,
}) => showMobileSheet<MobileDraftWorktreeStart>(
  context,
  title: '新建 worktree',
  content: (sheet) => SliverToBoxAdapter(
    child: _WorktreeStartEditor(
      options: options,
      initial: initial,
      onSave: (start) => Navigator.of(sheet).pop(start),
    ),
  ),
);

class _WorktreeStartEditor extends StatefulWidget {
  const _WorktreeStartEditor({
    required this.options,
    required this.initial,
    required this.onSave,
  });

  final MobileProjectWorktreeOptions options;
  final MobileDraftWorktreeStart? initial;
  final ValueChanged<MobileDraftWorktreeStart> onSave;

  @override
  State<_WorktreeStartEditor> createState() => _WorktreeStartEditorState();
}

class _WorktreeStartEditorState extends State<_WorktreeStartEditor> {
  static const _commitChoice = ':commit';
  static final _sha = RegExp(r'^[0-9a-fA-F]{7,64}$');
  late String? _base =
      widget.initial?.baseRef ??
      widget.options.defaultBaseRef ??
      widget.options.baseRefs.firstOrNull;
  late final _commit = TextEditingController(
    text: _sha.hasMatch(_base ?? '') ? _base! : '',
  );
  late bool _usesCommit = _commit.text.isNotEmpty;
  late final _branch = TextEditingController(
    text: widget.initial?.branch ?? '',
  );

  @override
  void dispose() {
    _branch.dispose();
    _commit.dispose();
    super.dispose();
  }

  Future<void> _pickBase() async {
    final selected = await ManageSelectSheet.show<String>(
      context,
      title: '选择 worktree 起点',
      selected: _usesCommit ? _commitChoice : _base,
      options: [
        for (final ref in widget.options.baseRefs)
          ManageSelectOption(
            value: ref,
            label: worktreeBaseLabel(widget.options, ref),
          ),
        const ManageSelectOption(value: _commitChoice, label: '输入提交 SHA'),
      ],
    );
    if (!mounted || selected == null) return;
    setState(() {
      _usesCommit = selected == _commitChoice;
      if (!_usesCommit) _base = selected;
    });
  }

  @override
  Widget build(BuildContext context) {
    final commit = _commit.text.trim();
    final branch = _branch.text.trim();
    final base = _usesCommit ? (_sha.hasMatch(commit) ? commit : null) : _base;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          ManageSurfaceCard(
            children: [
              ManagePickerRow(
                title: '起点',
                value: _usesCommit
                    ? '指定提交'
                    : _base == null
                    ? '选择分支或提交'
                    : worktreeBaseLabel(widget.options, _base!),
                onTap: () => unawaited(_pickBase()),
              ),
            ],
          ),
          if (_usesCommit)
            ManageFilledTextField(
              label: '提交 SHA',
              errorText: commit.isNotEmpty && !_sha.hasMatch(commit)
                  ? '请输入有效的提交 SHA。'
                  : null,
              controller: _commit,
              onChanged: (_) => setState(() {}),
            ),
          ManageFilledTextField(
            label: '新分支名（可选）',
            hintText: '例如 feature/search',
            controller: _branch,
            errorText: branch.length > 240 ? '分支名最多 240 个字符。' : null,
            onChanged: (_) => setState(() {}),
          ),
          FilledButton(
            onPressed: base == null || branch.length > 240
                ? null
                : () => widget.onSave(
                    MobileDraftWorktreeStart(
                      baseRef: base,
                      branch: branch.isEmpty ? null : branch,
                    ),
                  ),
            child: const Text('确认'),
          ),
        ],
      ),
    );
  }
}

Future<void> showProjectWorktrees(
  BuildContext context, {
  required ValueListenable<MobileConnection?> connectionListenable,
  required String projectId,
  required String projectName,
  required String computerName,
  String? computerKey,
  List<ComputerSummaryEntry> hosts = const [],
  Future<MobileConnection> Function(ComputerProfile)? connectHost,
}) => showMobileSheet<void>(
  context,
  title: '管理 worktree',
  content: (_) => SliverToBoxAdapter(
    child: _ProjectWorktreeManager(
      connectionListenable: connectionListenable,
      projectId: projectId,
      projectName: projectName,
      computerName: computerName,
      computerKey: computerKey,
      hosts: hosts,
      connectHost: connectHost,
    ),
  ),
);

class _ProjectWorktreeManager extends ConsumerStatefulWidget {
  const _ProjectWorktreeManager({
    required this.connectionListenable,
    required this.projectId,
    required this.projectName,
    required this.computerName,
    required this.computerKey,
    required this.hosts,
    required this.connectHost,
  });

  final ValueListenable<MobileConnection?> connectionListenable;
  final String projectId;
  final String projectName;
  final String computerName;
  final String? computerKey;
  final List<ComputerSummaryEntry> hosts;
  final Future<MobileConnection> Function(ComputerProfile)? connectHost;

  @override
  ConsumerState<_ProjectWorktreeManager> createState() =>
      _ProjectWorktreeManagerState();
}

class _ProjectWorktreeManagerState
    extends ConsumerState<_ProjectWorktreeManager> {
  bool _working = false;
  String? _notice;
  int _hostRequest = 0;
  bool _connecting = false;
  ComputerProfile? _selectedHost;
  MobileConnection? _remote;
  String? _remoteProjectId;

  MobileConnection? get _connection =>
      _selectedHost == null ? widget.connectionListenable.value : _remote;
  String? get _projectId =>
      _selectedHost == null ? widget.projectId : _remoteProjectId;

  @override
  void initState() {
    super.initState();
    widget.connectionListenable.addListener(_connectionChanged);
  }

  void _connectionChanged() {
    if (_selectedHost == null) setState(() => _notice = null);
  }

  @override
  void dispose() {
    widget.connectionListenable.removeListener(_connectionChanged);
    unawaited(_remote?.close());
    super.dispose();
  }

  Future<void> _pickHost() async {
    final selected = _selectedHost?.computerKey ?? widget.computerKey;
    if (selected == null) return;
    final key = await pickWorkspaceHost(context, widget.hosts, selected);
    if (!mounted || _working || key == null || key == selected) return;
    final host = widget.hosts
        .where((entry) => entry.profile.computerKey == key)
        .firstOrNull;
    if (host == null || host.isRevoked) return;
    await _selectHost(key == widget.computerKey ? null : host.profile);
  }

  Future<void> _selectHost(ComputerProfile? host) async {
    final request = ++_hostRequest;
    final previous = _remote;
    setState(() {
      _selectedHost = host;
      _remote = null;
      _remoteProjectId = null;
      _connecting = host != null;
      _notice = null;
    });
    unawaited(previous?.close());
    if (host == null) return;

    MobileConnection? connection;
    try {
      connection = await widget.connectHost!(host);
      if (!mounted || request != _hostRequest) return;
      if (!connectionSupportsProjectWorktrees(connection) ||
          !connectionSupportsProjectManage(connection)) {
        setState(() => _notice = '当前主机版本暂不支持项目 worktree 管理。');
        return;
      }
      final matches = (await connection.projects.list())
          .where(
            (project) => sameLogicalProject(project.name, widget.projectName),
          )
          .toList();
      if (!mounted || request != _hostRequest) return;
      if (matches.length != 1) {
        setState(
          () => _notice = matches.isEmpty
              ? '此主机还未绑定「${widget.projectName}」。'
              : '此主机有多个同名项目，请从对应项目打开管理。',
        );
        return;
      }
      final active = connection;
      setState(() {
        _remote = active;
        _remoteProjectId = matches.single.id;
      });
      unawaited(
        active.done.then((_) {
          if (mounted && identical(_remote, active)) {
            setState(() {
              _remote = null;
              _remoteProjectId = null;
              _notice = '目标主机连接已断开。';
            });
          }
        }),
      );
      connection = null;
    } catch (error) {
      if (mounted && request == _hostRequest) {
        setState(() => _notice = manageErrorMessage(error));
      }
    } finally {
      await connection?.close();
      if (mounted && request == _hostRequest) {
        setState(() => _connecting = false);
      }
    }
  }

  Future<void> _mutate(
    MobileConnection expected,
    String projectId,
    Future<void> Function(MobileProjectWorktreesClient) operation,
  ) async {
    if (!mounted ||
        !identical(expected, _connection) ||
        projectId != _projectId ||
        _working) {
      return;
    }
    setState(() {
      _working = true;
      _notice = null;
    });
    try {
      await operation(expected.projectWorktrees);
    } catch (error) {
      if (mounted) setState(() => _notice = manageErrorMessage(error));
    } finally {
      if (mounted) {
        setState(() => _working = false);
        if (identical(expected, _connection)) {
          ref.invalidate(projectWorktreeOptionsProvider((expected, projectId)));
        }
      }
    }
  }

  Future<void> _add(
    MobileConnection conn,
    String projectId,
    MobileProjectWorktreeOptions options,
  ) async {
    final start = await showWorktreeStart(context, options);
    if (start == null) return;
    await _mutate(conn, projectId, (client) async {
      await client.create(projectId, start);
    });
  }

  Future<void> _remove(
    MobileConnection conn,
    String projectId,
    MobileProjectWorktree item,
  ) async {
    final confirmed = await showMobileSheet<bool>(
      context,
      title: '移除「${item.name}」',
      content: (sheet) => SliverList.list(
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('将移除工作目录，Git 分支会保留。'),
          ),
          MobileSheetAction(
            label: '确认移除',
            destructive: true,
            dividerAbove: true,
            onTap: () => Navigator.of(sheet).pop(true),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _mutate(
      conn,
      projectId,
      (client) => client.remove(projectId, item.id),
    );
  }

  @override
  Widget build(BuildContext context) {
    final conn = _connection;
    final projectId = _projectId;
    final provider =
        conn != null &&
            projectId != null &&
            connectionSupportsProjectWorktrees(conn)
        ? projectWorktreeOptionsProvider((conn, projectId))
        : null;
    final state = provider == null ? null : ref.watch(provider);
    final options = state?.value;
    final canCreate =
        !_working &&
        (options?.isGitRepo ?? false) &&
        (options?.baseRefs.isNotEmpty ?? false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        if (widget.connectHost != null && widget.hosts.length > 1) ...[
          ManageSectionHeader(title: widget.projectName),
          ManageSurfaceCard(
            children: [
              ManagePickerRow(
                title: '运行主机',
                value: _selectedHost?.name ?? widget.computerName,
                subtitle: options?.displayPath,
                onTap: _working ? null : () => unawaited(_pickHost()),
              ),
            ],
          ),
        ] else ...[
          Text('${widget.projectName} · ${widget.computerName}'),
          if (options != null) Text(options.displayPath),
        ],
        if (conn == null && _selectedHost == null) const ManageOfflineBanner(),
        if (_connecting || (state?.isLoading == true && options == null))
          const Center(child: CircularProgressIndicator.adaptive()),
        if (state?.hasError == true && provider != null)
          MobileSheetAction(
            label: '读取 worktree 失败，点按重试',
            onTap: () => ref.invalidate(provider),
          ),
        if (conn != null && provider == null)
          const Text('当前主机暂不支持项目 worktree 管理。'),
        if (_notice != null)
          Semantics(
            liveRegion: true,
            child: Text(
              _notice!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (conn == null && _selectedHost != null && !_connecting)
          MobileSheetAction(
            label: '重新读取目标主机',
            onTap: () => unawaited(_selectHost(_selectedHost)),
          ),
        if (options != null) ...[
          if (!options.isGitRepo)
            const Text('项目目录需要是 Git 仓库才能管理 worktree。')
          else if (options.worktrees.isEmpty)
            const Text('还没有 worktree'),
          if (options.worktrees.isNotEmpty)
            ManageSurfaceCard(
              children: [
                for (final item in options.worktrees)
                  ManagePickerRow(
                    key: ValueKey('project-worktree-${item.id}'),
                    title: item.name,
                    subtitle: item.displayPath,
                    value: item.external
                        ? '外部 worktree'
                        : item.threadCount > 0
                        ? '${item.threadCount} 个会话在使用'
                        : '移除',
                    showChevron: false,
                    onTap:
                        _working ||
                            item.external ||
                            item.threadCount > 0 ||
                            conn == null ||
                            projectId == null
                        ? null
                        : () => unawaited(_remove(conn, projectId, item)),
                  ),
              ],
            ),
          if (options.truncated) const Text('列表还有更多 worktree 或分支。'),
          if (options.isGitRepo)
            FilledButton(
              onPressed: canCreate && conn != null && projectId != null
                  ? () => unawaited(_add(conn, projectId, options))
                  : null,
              child: Text(_working ? '正在处理…' : '新建 worktree'),
            ),
        ],
      ],
    );
  }
}
