import 'dart:convert';

import 'package:flutter/material.dart';

import 'inbox.dart';

class MyDevices extends StatelessWidget {
  const MyDevices({super.key, required this.box});
  final Inbox box;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('我的设备')),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListenableBuilder(
            listenable: box,
            builder:
                (context, _) =>
                    !box.connectedDevice
                        ? const Center(child: Text('本机配对已失效。'))
                        : ListView(
                          padding: const EdgeInsets.fromLTRB(18, 10, 18, 32),
                          children: [DevicePanel(box: box)],
                        ),
          ),
        ),
      ),
    ),
  );
}

class DevicePanel extends StatefulWidget {
  const DevicePanel({
    super.key,
    required this.box,
    this.userId,
    this.onReplace,
    this.onRemoved,
  });
  final Inbox box;
  final String? userId;
  final Future<void> Function(String)? onReplace;
  final ValueChanged<String>? onRemoved;

  @override
  State<DevicePanel> createState() => DevicePanelState();
}

enum _Action { rename, replace, revoke }

class DevicePanelState extends State<DevicePanel> {
  List<Json>? devices;
  Map<String, String> notes = {};
  String? error;
  bool busy = false;

  // Each viewer's labels stay on this installation and are scoped to the pairing.
  String get notesKey => 'devices-${widget.box.id}-${widget.userId ?? 'me'}';

  @override
  void initState() {
    super.initState();
    reload();
  }

  Future<void> reload() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final rows = await widget.box.listDevices(userId: widget.userId);
      if (!mounted) return;
      final labels = <String, String>{};
      try {
        final raw = await storage.read(key: notesKey);
        if (raw != null) {
          final saved = jsonDecode(raw) as Json;
          for (final row in rows) {
            final id = row['id'] as String;
            if (saved[id] is String) labels[id] = saved[id];
          }
        }
      } on Object {
        // Optional labels must never prevent account access.
      }
      if (mounted) {
        setState(() {
          devices = rows;
          notes = labels;
        });
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          devices = null;
          error =
              e is ApiError && e.status == 404
                  ? '设备列表不可用，请确认后端已更新。'
                  : '无法加载设备，请刷新重试。';
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> rename(String id) async {
    var value = notes[id] ?? '';
    final name = await showDialog<String>(
      context: context,
      builder:
          (dialog) => AlertDialog(
            title: const Text('设备备注'),
            content: TextFormField(
              autofocus: true,
              initialValue: value,
              maxLength: 24,
              decoration: const InputDecoration(
                labelText: '备注名',
                helperText: '仅保存在本机，留空可清除。',
              ),
              onChanged: (v) => value = v,
              onFieldSubmitted: (v) => Navigator.pop(dialog, v.trim()),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, value.trim()),
                child: const Text('保存'),
              ),
            ],
          ),
    );
    if (!mounted || name == null || busy) return;
    final updated = {...notes, id: name}..removeWhere((_, v) => v.isEmpty);
    setState(() => busy = true);
    try {
      await storage.write(key: notesKey, value: jsonEncode(updated));
      if (mounted) setState(() => notes = updated);
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('无法保存本机备注。')));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _act(String id, _Action action) async {
    if (busy) return;
    if (action == _Action.rename) return rename(id);
    final replace = action == _Action.replace;
    final label = notes[id] == null ? id : '${notes[id]}（$id）';
    final yes = await showDialog<bool>(
      context: context,
      builder:
          (dialog) => AlertDialog(
            title: Text(replace ? '替换设备？' : '移除设备？'),
            content: Text(
              replace
                  ? '为 $label 生成一次性替换码。新设备配对成功后，原设备才会失效。再次生成将作废之前的替换码。'
                  : '移除 $label 后，该设备将无法继续收信，对应的替换码也会失效。已保存的本机消息不会被远程删除。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: Text(replace ? '生成替换码' : '确认移除'),
              ),
            ],
          ),
    );
    if (!mounted || yes != true || busy) return;
    setState(() => busy = true);
    try {
      if (replace) {
        await widget.onReplace!(id);
      } else {
        await widget.box.revokeDevice(id, userId: widget.userId);
        if (!mounted) return;
        setState(() {
          devices = devices!.where((d) => d['id'] != id).toList();
          notes.remove(id);
        });
        widget.onRemoved?.call(id);
      }
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('操作未完成，请刷新设备列表后重试。')));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget row(Json device) {
    final id = device['id'] as String;
    final current = id == widget.box.id;
    final created = device['created_at'] as int;
    final date =
        created == 0
            ? '配对时间未知'
            : '配对于 ${DateTime.fromMillisecondsSinceEpoch(created * 1000).toString().substring(0, 16)}';
    final theme = Theme.of(context);
    return Card.filled(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
        title: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          children: [
            Text(
              notes[id] ?? id,
              style:
                  notes[id] == null
                      ? const TextStyle(fontFamily: 'monospace', fontSize: 15)
                      : null,
            ),
            if (current)
              Text(
                '本机',
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (notes.containsKey(id))
              Text(id, style: const TextStyle(fontFamily: 'monospace')),
            Text(date),
          ],
        ),
        trailing: PopupMenuButton<_Action>(
          enabled: !busy,
          tooltip: '管理设备 $id',
          onSelected: (action) => _act(id, action),
          itemBuilder:
              (_) => [
                const PopupMenuItem(value: _Action.rename, child: Text('编辑备注')),
                if (!current && widget.onReplace != null)
                  const PopupMenuItem(
                    value: _Action.replace,
                    child: Text('替换设备'),
                  ),
                if (!current)
                  PopupMenuItem(
                    value: _Action.revoke,
                    child: Text(
                      '移除设备',
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
              ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              devices == null ? '已配对设备' : '已配对设备（${devices!.length} 台）',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          IconButton(
            tooltip: '刷新设备',
            onPressed: busy ? null : reload,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      if (busy && devices == null) const LinearProgressIndicator(),
      if (error != null)
        Text(
          error!,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      for (final device in devices ?? const <Json>[]) row(device),
      if (widget.userId == null && devices != null)
        Text(
          '如需移除本机，请在设置中选择「解除配对」。',
          style: Theme.of(context).textTheme.bodySmall,
        ),
    ],
  );
}
