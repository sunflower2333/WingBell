import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'inbox.dart';
import 'device_manager.dart';

class UserManager extends StatefulWidget {
  const UserManager({super.key, required this.box});
  final Inbox box;
  @override
  State<UserManager> createState() => _UserManagerState();
}

class _UserManagerState extends State<UserManager> {
  List<Json>? users;
  bool busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    if (busy || !widget.box.admin) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final list = await widget.box.manageUsers('GET') as List;
      if (mounted) setState(() => users = list.cast<Json>());
    } on Object catch (e) {
      if (mounted) {
        setState(
          () =>
              error =
                  e is ApiError && e.status == 404
                      ? '请先将后端更新到支持用户管理的版本。'
                      : '无法加载用户，请稍后重试。',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> open(Json user) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => _Invites(box: widget.box, user: user),
      ),
    );
    if (mounted) await load();
  }

  Future<void> create() async {
    String name = '';
    final value = await showDialog<String>(
      context: context,
      builder:
          (dialog) => StatefulBuilder(
            builder:
                (context, update) => AlertDialog(
                  title: const Text('创建用户'),
                  content: TextField(
                    autofocus: true,
                    maxLength: 64,
                    decoration: const InputDecoration(
                      labelText: '用户名',
                      hintText: '例如，小林',
                    ),
                    onChanged: (v) => update(() => name = v.trim()),
                    onSubmitted: (_) {
                      if (name.isNotEmpty) Navigator.pop(dialog, name);
                    },
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(dialog),
                      child: const Text('取消'),
                    ),
                    FilledButton(
                      onPressed:
                          name.isEmpty
                              ? null
                              : () => Navigator.pop(dialog, name),
                      child: const Text('创建'),
                    ),
                  ],
                ),
          ),
    );
    if (value == null || !mounted || busy) return;
    setState(() => busy = true);
    try {
      final user = await widget.box.manageUsers('POST', name: value) as Json;
      if (!mounted) return;
      setState(() => busy = false);
      await open(user);
    } on Object catch (e) {
      if (mounted) {
        setState(() => busy = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is ApiError && e.status == 409 ? '用户名已存在。' : '未能创建用户，请刷新后重试。',
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.box,
    builder:
        (context, _) => Scaffold(
          appBar: AppBar(
            title: const Text('用户管理'),
            actions: [
              IconButton(
                icon: const Icon(Icons.refresh_rounded),
                tooltip: '刷新用户',
                onPressed: busy ? null : load,
              ),
            ],
          ),
          body:
              !widget.box.admin
                  ? const Center(child: Text('管理员权限已失效。'))
                  : SafeArea(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 680),
                        child: ListView(
                          padding: const EdgeInsets.fromLTRB(18, 12, 18, 32),
                          children: [
                            FilledButton.icon(
                              icon: const Icon(Icons.person_add_alt_1_rounded),
                              onPressed: busy ? null : create,
                              label: const Text('创建用户'),
                              style: FilledButton.styleFrom(
                                minimumSize: const Size.fromHeight(50),
                              ),
                            ),
                            const SizedBox(height: 18),
                            if (busy) const LinearProgressIndicator(),
                            if (error != null)
                              Text(
                                error!,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            if (users?.isEmpty == true)
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 48),
                                child: Text(
                                  '还没有用户。创建用户后，可为其添加配对码。',
                                  textAlign: TextAlign.center,
                                ),
                              ),
                            for (final user in users ?? const <Json>[])
                              Card.filled(
                                margin: const EdgeInsets.only(bottom: 10),
                                child: ListTile(
                                  leading: const CircleAvatar(
                                    child: Icon(Icons.person_outline_rounded),
                                  ),
                                  title: Text(
                                    user['name'],
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: Text(
                                    '${user['devices']} 台设备 · ${user['codes']} 个有效配对码',
                                  ),
                                  trailing: const Icon(Icons.chevron_right),
                                  onTap: busy ? null : () => open(user),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
        ),
  );
}

class _Invites extends StatefulWidget {
  const _Invites({required this.box, required this.user});
  final Inbox box;
  final Json user;
  @override
  State<_Invites> createState() => _InvitesState();
}

class _InvitesState extends State<_Invites> {
  final panel = GlobalKey<DevicePanelState>();
  final scroll = ScrollController();
  String get id => widget.user['id'];
  String get name => widget.user['name'];
  List<Json>? codes;
  String? selected;
  bool busy = false;
  String? error;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    load();
    timer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (!busy &&
          widget.box.admin &&
          ModalRoute.of(context)?.isCurrent == true &&
          codes?.isNotEmpty == true) {
        load(silent: true);
      }
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    scroll.dispose();
    super.dispose();
  }

  Future<void> load({bool silent = false}) async {
    if (busy || !widget.box.admin) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final data =
          await widget.box.manageUsers('GET', userId: id, codes: true) as List;
      if (!mounted) return;
      if (!silent ||
          codes?.any((c) => !data.any((g) => g['id'] == c['id'])) == true) {
        panel.currentState?.reload();
      }
      setState(() {
        codes = data.cast<Json>();
        if (!codes!.any((c) => c['id'] == selected)) {
          selected = codes!.firstOrNull?['id'];
        }
      });
    } on Object {
      if (mounted) {
        setState(() {
          if (!silent || codes?.any((c) => c['expires'] <= now) == true) {
            codes = null;
          }
          error = '无法确认配对码是否有效，请刷新。';
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> add({String? replace}) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final code =
          replace == null
              ? await widget.box.manageUsers('POST', userId: id, codes: true)
                  as Json
              : await widget.box.replacementCode(id, replace);
      if (!mounted) return;
      setState(() {
        selected = code['id'];
        codes = [
          code,
          ...?codes?.where(
            (g) => replace == null || g['replaces_device'] != replace,
          ),
        ];
        error = null;
      });
      if (scroll.hasClients) scroll.jumpTo(0);
    } on Object {
      if (mounted) {
        setState(() => error = '未能确认配对码，请刷新后重试。');
        if (scroll.hasClients) scroll.jumpTo(0);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void deviceRemoved(String device) {
    setState(() {
      codes?.removeWhere((g) => g['replaces_device'] == device);
      if (codes?.any((g) => g['id'] == selected) != true) {
        selected = codes?.firstOrNull?['id'];
      }
    });
  }

  Future<void> remove({String? codeId}) async {
    final user = codeId == null;
    final yes = await showDialog<bool>(
      context: context,
      builder:
          (dialog) => AlertDialog(
            title: Text(user ? '删除用户？' : '撤销配对码？'),
            content: Text(
              user
                  ? '删除「$name」后，该用户的设备、配对码和 MCP 密钥将全部失效，无法撤销。'
                  : '此二维码和配对码将立即失效，不影响已经配对的设备。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                  foregroundColor: Theme.of(context).colorScheme.onError,
                ),
                child: Text(user ? '确认删除' : '确认撤销'),
              ),
            ],
          ),
    );
    if (yes != true || !mounted || busy) return;
    setState(() => busy = true);
    try {
      await widget.box.manageUsers(
        'DELETE',
        userId: id,
        codes: !user,
        codeId: codeId,
      );
      if (!mounted) return;
      if (user) {
        Navigator.pop(context);
        return;
      }
      setState(() {
        codes = codes!.where((c) => c['id'] != codeId).toList();
        selected = codes!.firstOrNull?['id'];
        error = null;
      });
    } on Object {
      if (mounted) setState(() => error = '操作未完成，请刷新后重试。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget card(Json grant) {
    final theme = Theme.of(context);
    final site = widget.box.api.base.toString();
    final code = grant['code'] as String;
    final expires = DateTime.fromMillisecondsSinceEpoch(
      grant['expires'] * 1000,
    ).toLocal().toString().substring(0, 16);
    final qr = ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: ColoredBox(
        color: Colors.white,
        child: QrImageView(
          data: jsonEncode({'url': site, 'code': code}),
          size: 248,
          padding: const EdgeInsets.all(20),
          semanticsLabel: '配对二维码',
          errorCorrectionLevel: QrErrorCorrectLevel.M,
        ),
      ),
    );
    final description = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '羽铃 · $name',
          textAlign: TextAlign.center,
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        if (grant['replaces_device'] != null)
          Text(
            '替换设备 · ${grant['replaces_device']}',
            textAlign: TextAlign.center,
          ),
        const SizedBox(height: 8),
        Text(
          site,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 14),
        Text(
          '仅限一次 · $expires 到期',
          textAlign: TextAlign.center,
          style: theme.textTheme.labelLarge?.copyWith(
            color: theme.colorScheme.primary,
          ),
        ),
        const SizedBox(height: 12),
        SelectableText(
          code,
          textAlign: TextAlign.center,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
        ),
        const SizedBox(height: 6),
        TextButton.icon(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: code));
            if (mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(const SnackBar(content: Text('已复制配对码')));
            }
          },
          icon: const Icon(Icons.copy_rounded, size: 18),
          label: const Text('复制配对码'),
        ),
      ],
    );
    return Card.filled(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: LayoutBuilder(
          builder:
              (context, constraints) =>
                  constraints.maxWidth >= 540
                      ? Row(
                        children: [
                          qr,
                          const SizedBox(width: 20),
                          Expanded(child: description),
                        ],
                      )
                      : Column(
                        children: [qr, const SizedBox(height: 16), description],
                      ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final grant = codes?.where((c) => c['id'] == selected).firstOrNull;
    return ListenableBuilder(
      listenable: widget.box,
      builder:
          (context, _) => Scaffold(
            appBar: AppBar(
              title: Text(name),
              actions: [
                IconButton(
                  icon: const Icon(Icons.refresh_rounded),
                  tooltip: '刷新配对码',
                  onPressed: busy ? null : () => load(),
                ),
              ],
            ),
            body:
                !widget.box.admin
                    ? const Center(child: Text('管理员权限已失效。'))
                    : SafeArea(
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 680),
                          child: ListView(
                            controller: scroll,
                            padding: const EdgeInsets.fromLTRB(18, 10, 18, 32),
                            children: [
                              if (codes == null && busy)
                                const LinearProgressIndicator(),
                              if (error != null)
                                Text(
                                  error!,
                                  style: TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                ),
                              if ((codes?.length ?? 0) > 1)
                                Wrap(
                                  spacing: 8,
                                  children: [
                                    for (final (i, g) in codes!.indexed)
                                      ChoiceChip(
                                        label: Text(
                                          '${g['replaces_device'] == null ? '配对码' : '替换码'} ${codes!.length - i}',
                                        ),
                                        selected: g['id'] == selected,
                                        onSelected:
                                            (_) => setState(
                                              () => selected = g['id'],
                                            ),
                                      ),
                                  ],
                                ),
                              if (grant != null) ...[
                                card(grant),
                                const SizedBox(height: 12),
                                Text(
                                  grant['replaces_device'] == null
                                      ? '可截图发给该用户。请勿公开分享。'
                                      : '扫码配对后将移除原设备，设备总数不变。请勿公开分享。',
                                  textAlign: TextAlign.center,
                                ),
                              ] else if (codes != null)
                                const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 32),
                                  child: Text(
                                    '暂无有效配对码。每台新设备需要一个配对码。',
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              const SizedBox(height: 18),
                              FilledButton.icon(
                                onPressed: busy ? null : add,
                                icon: const Icon(Icons.qr_code_rounded),
                                label: const Text('添加配对码'),
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size.fromHeight(50),
                                ),
                              ),
                              if (grant != null)
                                TextButton(
                                  onPressed:
                                      busy
                                          ? null
                                          : () => remove(codeId: grant['id']),
                                  child: const Text('撤销此配对码'),
                                ),
                              const SizedBox(height: 18),
                              DevicePanel(
                                key: panel,
                                box: widget.box,
                                userId: id,
                                onReplace: (device) => add(replace: device),
                                onRemoved: deviceRemoved,
                              ),
                              const SizedBox(height: 28),
                              TextButton.icon(
                                onPressed: busy ? null : () => remove(),
                                style: TextButton.styleFrom(
                                  foregroundColor:
                                      Theme.of(context).colorScheme.error,
                                ),
                                icon: const Icon(Icons.person_remove_outlined),
                                label: const Text('删除用户'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
          ),
    );
  }
}
