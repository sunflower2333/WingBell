import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'conversation.dart';
import 'conversation_avatar.dart';
import 'inbox.dart';

class PeerMessageHeader extends StatelessWidget {
  const PeerMessageHeader({
    super.key,
    required this.box,
    required this.message,
  });

  final Inbox box;
  final Json message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final received = message['peer_received'] == true;
    final statusColor = received ? colors.primary : colors.onSurfaceVariant;
    final from = message['peer_from'] as String;
    final to = message['peer_to'] as String?;

    Widget member(String name, Object? avatar) => Flexible(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConversationAvatar(name, avatar: avatar, size: 23),
          const SizedBox(width: 5),
          Flexible(
            child: Tooltip(
              message: name,
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                member(from, box.avatarFor(message)),
                if (to != null) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 7),
                    child: Text(
                      '发给',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  member(to, box.recipientAvatarFor(message)),
                ],
              ],
            ),
          ),
          const SizedBox(width: 6),
          Tooltip(
            message: to == null
                ? (received ? '其他群成员均已拉取这条消息' : '仍有群成员未拉取这条消息')
                : (received ? '接收方已拉取这条消息' : '等待接收方拉取这条消息'),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  received ? Icons.done_all_rounded : Icons.schedule_rounded,
                  size: 15,
                  color: statusColor,
                ),
                const SizedBox(width: 3),
                Text(
                  received ? '已收到' : '待接收',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: statusColor,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The server derives membership from a delivered message, never a display name.
Future<String?> editGroup(
  BuildContext context,
  Inbox box, {
  Set<String> selected = const {},
  Json? group,
}) {
  final sessions = sessionGroups(box.items);
  final choices = <String, Json>{};
  final checked = <String>{};
  for (final member in group?['members'] ?? []) {
    final ref = member['ref'] as String;
    choices[ref] = {
      'id': member['message_id'],
      'channel': member['channel'],
      'avatar_ref': ref,
    };
    checked.add(ref);
  }
  for (final entry in sessions.entries) {
    final m = entry.value.first;
    if (m['peer_thread'] != null) continue;
    final ref = (m['avatar_ref'] as String?) ?? entry.key;
    choices[ref] = m;
    if (selected.contains(entry.key)) checked.add(ref);
  }
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _GroupDialog(
      box: box,
      group: group,
      choices: choices,
      checked: checked,
    ),
  );
}

class _GroupDialog extends StatefulWidget {
  const _GroupDialog({
    required this.box,
    required this.group,
    required this.choices,
    required this.checked,
  });
  final Inbox box;
  final Json? group;
  final Map<String, Json> choices;
  final Set<String> checked;
  @override
  State<_GroupDialog> createState() => _GroupDialogState();
}

class _GroupDialogState extends State<_GroupDialog> {
  String? picture;

  Future<void> choosePicture() async {
    final selected = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (context) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('群聊头像', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 16),
            Wrap(
              alignment: WrapAlignment.center,
              children: [
                for (final id in avatarSymbols.keys)
                  IconButton(
                    onPressed: () => Navigator.pop(context, id),
                    icon: ConversationAvatar(name, avatar: id, size: 40),
                  ),
              ],
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('从相册选择'),
              onTap: () => Navigator.pop(context, 'gallery'),
            ),
            ListTile(
              leading: const Icon(Icons.groups_rounded),
              title: const Text('恢复默认头像'),
              onTap: () => Navigator.pop(context, 'initial'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || selected == null) return;
    if (selected != 'gallery') {
      setState(() => picture = selected);
      return;
    }
    setState(() => busy = true);
    try {
      final file = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 512,
        maxHeight: 512,
        requestFullMetadata: false,
      );
      if (file == null) return;
      final image = await decodeImageFromList(await file.readAsBytes());
      try {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        const size = Size.square(128);
        paintImage(
          canvas: canvas,
          rect: Offset.zero & size,
          image: image,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
        );
        final frame = recorder.endRecording();
        try {
          final square = await frame.toImage(128, 128);
          try {
            final png = await square.toByteData(format: ui.ImageByteFormat.png);
            picture = 'png:${base64Encode(png!.buffer.asUint8List())}';
          } finally {
            square.dispose();
          }
        } finally {
          frame.dispose();
        }
      } finally {
        image.dispose();
      }
    } catch (_) {
      error = '无法读取图片，请重新选择。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  late String name = widget.group?['name'] ?? '';
  late final entries = widget.choices.entries.toList()
    ..sort(
      (a, b) =>
          (widget.checked.contains(b.key) ? 1 : 0) -
          (widget.checked.contains(a.key) ? 1 : 0),
    );
  bool busy = false;
  String? error;

  Future<void> save({bool dissolve = false}) async {
    final group = widget.group;
    if (dissolve) {
      final yes = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('解散群聊？'),
          content: const Text('成员将无法再通过此群互发消息。本机上的聊天记录会保留。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认解散'),
            ),
          ],
        ),
      );
      if (!mounted || yes != true) return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final id = await widget.box.changeChatGroup(
        group?['id'],
        dissolve
            ? null
            : {
                'name': name,
                if (picture != null)
                  if (picture!.startsWith('png:'))
                    'image_base64': picture!.substring(4)
                  else
                    'avatar': picture,
                'message_ids': [
                  for (final k in widget.checked) widget.choices[k]!['id'],
                ],
              },
      );
      if (mounted) Navigator.pop(context, dissolve ? '' : id);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        busy = false;
        error = switch (e) {
          ApiError(status: 404) =>
            group == null ? '服务器暂不支持群聊，请更新后端。' : '群聊已不存在，请刷新会话。',
          ApiError(status: 400) => '请从不同的 MCP 密钥各选一个有效会话。',
          ApiError(status: 422) => '无法保存头像，请换一张图片或使用预设头像。',
          _ => '无法确认保存结果，请刷新会话后再试。',
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final edit = widget.group != null;
    final avatar = picture ?? widget.box.groupAvatar(widget.group);
    final selected = widget.checked;
    final repeats = <String, int>{};
    for (final e in entries) {
      repeats.update(channelOf(e.value), (n) => n + 1, ifAbsent: () => 1);
    }
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: Text(edit ? '管理群聊' : '创建群聊'),
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        content: SizedBox(
          width: 440,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                onTap: busy ? null : choosePicture,
                contentPadding: EdgeInsets.zero,
                leading: avatar == 'group' || avatar == 'initial'
                    ? const CircleAvatar(child: Icon(Icons.groups_rounded))
                    : ConversationAvatar(name, avatar: avatar, size: 42),
                title: const Text('群聊头像'),
                trailing: const Icon(Icons.chevron_right_rounded),
              ),
              const SizedBox(height: 10),
              TextFormField(
                autofocus: !edit,
                enabled: !busy,
                initialValue: name,
                inputFormatters: [LengthLimitingTextInputFormatter(24)],
                decoration: const InputDecoration(
                  labelText: '群聊名称',
                  hintText: '例如，构建与审查',
                ),
                onChanged: (v) => setState(() => name = v.trim()),
              ),
              const SizedBox(height: 20),
              Text(
                '群成员 · 已选 ${selected.length}',
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 6),
              Text(
                '每把 MCP 密钥选一个会话。成员可互发消息，你可以在群里查看。',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              for (final e in entries)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: ConversationAvatar(
                    channelOf(e.value),
                    avatar: widget.box.avatarFor(e.value),
                    size: 36,
                  ),
                  title: Text(
                    sessionLabel(channelOf(e.value)),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: repeats[channelOf(e.value)]! > 1
                      ? Text('会话 · ${e.key.characters.takeLast(6)}')
                      : null,
                  value: selected.contains(e.key),
                  onChanged: busy
                      ? null
                      : (v) => setState(() {
                          error = null;
                          if (v == true) {
                            selected.add(e.key);
                          } else {
                            selected.remove(e.key);
                          }
                        }),
                ),
              if (edit)
                TextButton.icon(
                  onPressed: busy ? null : () => save(dissolve: true),
                  icon: const Icon(Icons.group_remove_outlined),
                  label: const Text('解散群聊'),
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.error,
                  ),
                ),
            ],
          ),
        ),
        actions: [
          if (error != null)
            Text(
              error!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: busy || name.isEmpty || selected.length < 2
                ? null
                : () => save(),
            child: Text(
              busy
                  ? '保存中…'
                  : edit
                  ? '保存'
                  : '创建',
            ),
          ),
        ],
      ),
    );
  }
}
