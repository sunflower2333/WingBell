import 'dart:convert';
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
  bool codes = false;
  String get kind => codes ? '配对码' : '密钥';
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
      final rows = await widget.box.manageKeys('GET', codes: codes) as List;
      if (mounted) setState(() => keys = rows.cast<Json>());
    } on Object {
      if (mounted) setState(() => error = '无法读取$kind，请检查连接。');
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
                  title: Text(codes ? '创建一次性配对码' : '创建 MCP 密钥'),
                  content: TextField(
                    autofocus: true,
                    maxLength: 64,
                    decoration: InputDecoration(
                      labelText: '$kind名称',
                      hintText: codes ? '例如，备用手机' : '例如，工作电脑',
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
      final result =
          await widget.box.manageKeys('POST', name: value, codes: codes)
              as Json;
      if (!mounted) return;
      final secret = result[codes ? 'code' : 'key'] as String;
      setState(() => busy = false);
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder:
            (dialog) => AlertDialog(
              scrollable: true,
              title: Text('$kind已创建'),
              content: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    codes
                        ? '10 分钟内有效，配对一次即失效。此码仅授予普通设备权限。'
                        : '仅显示这一次。请复制到对应客户端并妥善保存。',
                  ),
                  if (codes && result['qr'] is String)
                    Image.memory(
                      base64Decode(result['qr']),
                      width: 240,
                      height: 240,
                      semanticLabel: '一次性配对二维码',
                    ),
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
                  label: Text('复制$kind'),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: secret));
                    if (dialog.mounted) Navigator.pop(dialog);
                    if (mounted) {
                      ScaffoldMessenger.of(
                        context,
                      ).showSnackBar(SnackBar(content: Text('已复制$kind')));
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
        ).showSnackBar(SnackBar(content: Text('未能获取$kind，请先检查列表再重试。')));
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
            title: Text('撤销$kind？'),
            content: Text(
              codes
                  ? '撤销后，「${key['name']}」的配对码会立即失效。'
                  : '使用「${key['name']}」的客户端将立即失去访问权限。此操作无法撤销。',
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
                child: const Text('确认撤销'),
              ),
            ],
          ),
    );
    if (confirmed != true || !mounted || busy) return;
    setState(() => busy = true);
    try {
      await widget.box.manageKeys('DELETE', keyId: key['id'], codes: codes);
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
              title: const Text('用户管理'),
              actions: [
                if (widget.box.admin)
                  IconButton(
                    onPressed: busy ? null : load,
                    tooltip: '刷新列表',
                    icon: const Icon(Icons.refresh_rounded),
                  ),
              ],
            ),
            body:
                !widget.box.admin
                    ? const Center(child: Text('管理权限已失效，请重新配对。'))
                    : SafeArea(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 680),
                          child: ListView(
                            padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                            children: [
                              SegmentedButton<bool>(
                                showSelectedIcon: false,
                                segments: const [
                                  ButtonSegment(
                                    value: false,
                                    label: Text('MCP 密钥'),
                                  ),
                                  ButtonSegment(
                                    value: true,
                                    label: Text('一次性配对码'),
                                  ),
                                ],
                                selected: {codes},
                                onSelectionChanged:
                                    busy
                                        ? null
                                        : (selection) {
                                          setState(() {
                                            codes = selection.single;
                                            keys = null;
                                          });
                                          load();
                                        },
                              ),
                              const SizedBox(height: 16),
                              Text(
                                codes
                                    ? '用于连接普通设备。配对码有效期为 10 分钟，使用后自动失效。'
                                    : '为每个客户端单独创建密钥。密钥同时适用于 MCP 和 HTTP 接口。',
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
                                label: Text('创建$kind'),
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
                                  child: Center(child: Text('暂无可用$kind')),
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
                                      codes
                                          ? Icons.qr_code_rounded
                                          : Icons.key_rounded,
                                      color: cs.primary,
                                    ),
                                    title: Text(
                                      key['name'],
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    subtitle: Text(
                                      codes
                                          ? '${key['admin'] == true ? '管理员' : '普通设备'} · ${DateTime.fromMillisecondsSinceEpoch(key['expires'] * 1000).toString().substring(11, 16)} 到期'
                                          : '${key['legacy'] == true ? '环境变量' : DateTime.fromMillisecondsSinceEpoch(key['created'] * 1000).toString().substring(0, 16)} · ${(key['id'] as String).substring(key['id'].length - 8)}',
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
