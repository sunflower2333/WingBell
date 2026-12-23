import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'inbox.dart';

class KeyManager extends StatefulWidget {
  const KeyManager({super.key, required this.box});
  final Inbox box;

  @override
  State<KeyManager> createState() => _KeyManagerState();
}

class _KeyManagerState extends State<KeyManager> {
  List<Json>? keys;
  bool busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    if (busy || !widget.box.connectedDevice) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final rows = await widget.box.manageKeys('GET') as List;
      if (mounted) setState(() => keys = rows.cast<Json>());
    } on Object {
      if (mounted) setState(() => error = '无法读取密钥，请检查连接。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> create() async {
    String name = '';
    final value = await showDialog<String>(
      context: context,
      builder:
          (dialog) => StatefulBuilder(
            builder:
                (context, update) => AlertDialog(
                  title: const Text('创建 MCP 密钥'),
                  content: TextField(
                    autofocus: true,
                    maxLength: 64,
                    decoration: const InputDecoration(
                      labelText: '密钥名称',
                      hintText: '例如，工作电脑',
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
      final result = await widget.box.manageKeys('POST', name: value) as Json;
      if (!mounted) return;
      final secret = result['key'] as String;
      setState(() => busy = false);
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder:
            (dialog) => AlertDialog(
              scrollable: true,
              title: const Text('密钥已创建'),
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('仅显示这一次。请复制到对应客户端并妥善保存。'),
                  const SizedBox(height: 16),
                  SelectableText(
                    secret,
                    style: const TextStyle(fontFamily: 'monospace'),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: const Text('关闭'),
                ),
                FilledButton.icon(
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  label: const Text('复制密钥'),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: secret));
                    if (dialog.mounted) Navigator.pop(dialog);
                    if (mounted) {
                      ScaffoldMessenger.of(
                        context,
                      ).showSnackBar(SnackBar(content: Text('已复制密钥')));
                    }
                  },
                ),
              ],
            ),
      );
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('未能获取密钥，请先检查列表再重试。')));
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
        await load();
      }
    }
  }

  Future<void> revoke(Json key) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (dialog) => AlertDialog(
            title: const Text('撤销密钥？'),
            content: Text('使用「${key['name']}」的客户端将立即失去访问权限。此操作无法撤销。'),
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
                child: const Text('确认撤销'),
              ),
            ],
          ),
    );
    if (confirmed != true || !mounted || busy) return;
    setState(() => busy = true);
    try {
      await widget.box.manageKeys('DELETE', keyId: key['id']);
      if (mounted) {
        setState(() => keys?.removeWhere((k) => k['id'] == key['id']));
      }
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('未能确认撤销结果，请刷新列表。')));
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
        await load();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: widget.box,
      builder:
          (context, _) => Scaffold(
            appBar: AppBar(
              title: const Text('MCP 密钥管理'),
              actions: [
                if (widget.box.connectedDevice)
                  IconButton(
                    onPressed: busy ? null : load,
                    tooltip: '刷新列表',
                    icon: const Icon(Icons.refresh_rounded),
                  ),
              ],
            ),
            body:
                !widget.box.connectedDevice
                    ? const Center(child: Text('设备配对已失效。'))
                    : SafeArea(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 680),
                          child: ListView(
                            padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                            children: [
                              Text(
                                '密钥仅属于当前用户，可用于 MCP 和 HTTP 接口。请为每个客户端单独创建。',
                                style: Theme.of(
                                  context,
                                ).textTheme.bodyMedium?.copyWith(
                                  color: cs.onSurfaceVariant,
                                  height: 1.5,
                                ),
                              ),
                              const SizedBox(height: 20),
                              FilledButton.icon(
                                onPressed: busy ? null : create,
                                icon: const Icon(Icons.add),
                                label: const Text('创建密钥'),
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size.fromHeight(50),
                                ),
                              ),
                              const SizedBox(height: 24),
                              if (busy) const LinearProgressIndicator(),
                              if (error != null)
                                Text(error!, style: TextStyle(color: cs.error)),
                              if (keys?.isEmpty == true)
                                Padding(
                                  padding: const EdgeInsets.only(top: 48),
                                  child: const Center(child: Text('暂无可用密钥')),
                                ),
                              for (final key in keys ?? const <Json>[])
                                Card.filled(
                                  margin: const EdgeInsets.only(bottom: 10),
                                  child: ListTile(
                                    contentPadding: const EdgeInsets.fromLTRB(
                                      16,
                                      8,
                                      8,
                                      8,
                                    ),
                                    leading: Icon(
                                      Icons.key_rounded,
                                      color: cs.primary,
                                    ),
                                    title: Text(
                                      key['name'],
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    subtitle: Text(
                                      '${key['legacy'] == true ? '环境变量' : DateTime.fromMillisecondsSinceEpoch(key['created'] * 1000).toString().substring(0, 16)} · ${(key['id'] as String).substring(key['id'].length - 8)}',
                                    ),
                                    trailing: TextButton(
                                      onPressed:
                                          busy ? null : () => revoke(key),
                                      style: TextButton.styleFrom(
                                        foregroundColor: cs.error,
                                      ),
                                      child: const Text('撤销'),
                                    ),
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
}
