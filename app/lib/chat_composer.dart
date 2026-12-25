import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';

import 'conversation_avatar.dart';
import 'inbox.dart';
import 'reply_bar.dart';

/// Drafts live only in the current signed-in mailbox. A failed request retains
/// its nonce so that retrying the same text never posts it twice.
class ChatDraft {
  String text = '';
  final mentions = <String, String>{};
  Json? quote;
  int? _source;
  String? lastRequest;
  String? nonce;
  bool sending = false;

  // Keep the same thread anchor when a new delivery arrives between retries.
  Json request(Json body, int? source) {
    final encoded = jsonEncode(body);
    if (lastRequest != encoded) {
      lastRequest = encoded;
      _source = source;
      final rng = Random.secure();
      nonce = base64UrlEncode(List.generate(18, (_) => rng.nextInt(256)));
    }
    return {
      ...body,
      if (_source != null) 'session_message_id': _source,
      'idempotency_key': nonce!,
    };
  }

  void clear() {
    text = '';
    mentions.clear();
    quote = null;
    _source = null;
    lastRequest = nonce = null;
  }
}

class ChatComposer extends StatefulWidget {
  const ChatComposer({
    super.key,
    required this.box,
    required this.draft,
    required this.source,
    required this.group,
  });
  final Inbox box;
  final ChatDraft draft;
  final int? source;
  final Json? group;

  @override
  State<ChatComposer> createState() => _ChatComposerState();
}

class _ChatComposerState extends State<ChatComposer> {
  // Allow a mention immediately after Chinese text without treating email
  // addresses as mentions.
  static final _mention = RegExp(r'(^|[^a-zA-Z0-9._%+\-])@');
  ChatDraft get draft => widget.draft;
  late final text = TextEditingController(text: draft.text);
  final focus = FocusNode();
  String? error;
  bool choosing = false;

  @override
  void dispose() {
    text.dispose();
    focus.dispose();
    super.dispose();
  }

  Future<void> mention({bool typed = false}) async {
    if (choosing || draft.sending || widget.group == null) return;
    choosing = true;
    final members = (widget.group!['members'] as List).cast<Json>();
    final selected = await showModalBottomSheet<Json>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (context) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(10, 0, 10, 20),
        children: [
          ListTile(
            title: Text(
              '选择要提醒的会话',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            subtitle: const Text('群成员都能看到消息和引用。'),
          ),
          for (final member in members)
            ListTile(
              leading: ConversationAvatar(
                member['channel'],
                size: 40,
                avatar: widget.box.recipientAvatarFor({
                  'peer_to_ref': member['ref'],
                }),
              ),
              title: Text(
                member['channel'],
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle:
                  members
                          .where((m) => m['channel'] == member['channel'])
                          .length >
                      1
                  ? Text(
                      '会话 · ${(member['ref'] as String).characters.takeLast(6)}',
                    )
                  : null,
              trailing: draft.mentions.containsKey(member['ref'])
                  ? const Icon(Icons.check_rounded)
                  : null,
              onTap: () => Navigator.pop(context, member),
            ),
        ],
      ),
    );
    if (!mounted) return;
    choosing = false;
    if (selected != null) {
      if (typed && text.text.endsWith('@')) {
        draft.text = text.text.substring(0, text.text.length - 1);
        text.value = TextEditingValue(
          text: draft.text,
          selection: TextSelection.collapsed(offset: draft.text.length),
        );
      }
      setState(() {
        draft.mentions[selected['ref']] = selected['channel'];
        error = null;
      });
      if (typed) focus.requestFocus();
    }
  }

  Future<void> send() async {
    if (draft.sending || text.text.trim().isEmpty) return;
    final group = widget.group;
    if (group != null &&
        draft.mentions.isEmpty &&
        _mention.hasMatch(text.text)) {
      setState(() => error = '请用 @ 选择要提醒的会话。');
      return;
    }
    final current = draft;
    final request = current.request({
      'body': text.text.trim(),
      if (group != null) 'group_id': group['id'],
      if (draft.mentions.isNotEmpty) 'mentions': draft.mentions.keys.toList(),
      if (draft.quote != null) 'quote_id': draft.quote!['id'],
    }, group == null ? widget.source : null);
    setState(() {
      current.sending = true;
      error = null;
    });
    try {
      await widget.box.compose(request);
      current.clear();
      if (mounted) text.clear();
    } catch (e) {
      error = switch (e) {
        ApiError(status: 404) => '会话已失效或服务器尚未支持发送。',
        ApiError(status: 409) => '群成员已变化，请重新选择要提醒的会话。',
        ApiError(status: 422) => '原消息已失效或无法分享给当前成员，请取消引用。',
        _ => '发送未确认，请重试。',
      };
    } finally {
      current.sending = false;
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final group = widget.group != null;
    final quote = draft.quote;
    final enabled = !draft.sending;
    return Material(
      type: MaterialType.transparency,
      child: Padding(
        padding: const EdgeInsets.all(7),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (quote != null)
              Row(
                children: [
                  const SizedBox(width: 10),
                  Expanded(
                    child: QuotePreview(
                      author: quote['from_user'] == true
                          ? '我'
                          : quote['peer_from'] ?? quote['channel'] ?? '会话',
                      text: quote['body'],
                    ),
                  ),
                  IconButton(
                    tooltip: '取消引用',
                    onPressed: enabled
                        ? () => setState(() => draft.quote = null)
                        : null,
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
            if (draft.mentions.isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.only(left: 6, bottom: 3),
                  child: Row(
                    spacing: 6,
                    children: [
                      for (final e in draft.mentions.entries)
                        InputChip(
                          avatar: ConversationAvatar(
                            e.value,
                            avatar: widget.box.recipientAvatarFor({
                              'peer_to_ref': e.key,
                            }),
                            size: 20,
                          ),
                          label: Text('@${e.value}'),
                          side: BorderSide.none,
                          backgroundColor: cs.primaryContainer,
                          onDeleted: enabled
                              ? () =>
                                    setState(() => draft.mentions.remove(e.key))
                              : null,
                        ),
                    ],
                  ),
                ),
              ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (group)
                  IconButton(
                    tooltip: '提及会话',
                    onPressed: enabled ? () => mention() : null,
                    icon: const Icon(Icons.alternate_email_rounded),
                  ),
                Expanded(
                  child: TextField(
                    controller: text,
                    focusNode: focus,
                    minLines: 1,
                    maxLines: 4,
                    maxLength: 1000,
                    enabled: enabled,
                    onChanged: (value) {
                      draft.text = value;
                      if (error != null) setState(() => error = null);
                      if (group &&
                          value.endsWith('@') &&
                          text.selection.extentOffset == value.length &&
                          _mention.hasMatch(
                            value.substring(max(0, value.length - 2)),
                          )) {
                        mention(typed: true);
                      }
                    },
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: cs.surfaceContainerLowest.withValues(
                        alpha: cs.brightness == Brightness.dark ? .64 : .57,
                      ),
                      hintText: '发送消息…',
                      hintMaxLines: 1,
                      hintStyle: theme.textTheme.bodyMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                      counterText: '',
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 13,
                      ),
                      border: const OutlineInputBorder(
                        borderRadius: BorderRadius.all(Radius.circular(25)),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: text,
                  builder: (_, value, _) => MessageSendButton(
                    label: '发送消息',
                    busy: !enabled,
                    onPressed: enabled && value.text.trim().isNotEmpty
                        ? send
                        : null,
                  ),
                ),
              ],
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.all(7),
                child: Text(
                  error!,
                  style: theme.textTheme.bodySmall?.copyWith(color: cs.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class QuotePreview extends StatelessWidget {
  const QuotePreview({super.key, required this.author, required this.text});
  final String author, text;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: cs.primary.withValues(alpha: .08),
        border: Border(left: BorderSide(color: cs.primary, width: 3)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            author,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelMedium?.copyWith(color: cs.primary),
          ),
          Text(
            text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
