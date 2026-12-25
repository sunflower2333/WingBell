import 'package:flutter/material.dart';

import 'conversation_avatar.dart';
import 'inbox.dart';
import 'message_markdown.dart';

String timeLabel(int ts) {
  final d = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
  final v = d.toString();
  return DateUtils.isSameDay(d, DateTime.now())
      ? v.substring(11, 16)
      : v.substring(5, 16);
}

String sessionLabel(String name) => name == 'general' ? '默认会话' : name;

DateTime messageDay(Json message) => DateUtils.dateOnly(
  DateTime.fromMillisecondsSinceEpoch(message['created'] * 1000),
);

String messageDayLabel(DateTime day, DateTime today) {
  if (DateUtils.isSameDay(day, today)) return '今天';
  if (DateUtils.isSameDay(
    day,
    DateTime(today.year, today.month, today.day - 1),
  )) {
    return '昨天';
  }
  return '${day.year == today.year ? '' : '${day.year}年'}${day.month}月${day.day}日';
}

String channelOf(Json m) {
  final value = (m['channel'] as String?)?.trim() ?? '';
  return value.isEmpty ? 'general' : value;
}

// Server-assigned peer threads never merge with a user-named channel, even
// when two key pairs have identical display names.
String sessionIdOf(Json m) {
  final peer = m['peer_thread'];
  return peer is String && peer.isNotEmpty
      ? 'peer/$peer'
      : m['avatar_ref'] != null
      ? "ref/${m['avatar_ref']}"
      : 'channel/${channelOf(m)}';
}

int recentFirst(Json a, Json b) {
  final order = (b['created'] as int).compareTo(a['created'] as int);
  return order != 0 ? order : (b['id'] as int).compareTo(a['id'] as int);
}

Map<String, List<Json>> sessionGroups(
  List<Json> items, [
  Map<String, Json> chats = const {},
]) {
  final groups = <String, List<Json>>{};
  for (final m in [...items]..sort(recentFirst)) {
    (groups[sessionIdOf(m)] ??= []).add(m);
  }
  if (chats.isEmpty) return groups;
  for (final id in chats.keys) {
    groups.putIfAbsent(id, () => []);
  }
  int timestamp(String id) =>
      groups[id]!.firstOrNull?['created'] ?? chats[id]!['created'];
  final ids = groups.keys.toList()
    ..sort((a, b) {
      final order = timestamp(b).compareTo(timestamp(a));
      if (order != 0) return order;
      final first = groups[a]!.firstOrNull, second = groups[b]!.firstOrNull;
      if (first != null && second != null) return recentFirst(first, second);
      if (first == null && second == null) return a.compareTo(b);
      return first == null ? -1 : 1;
    });
  return {for (final id in ids) id: groups[id]!};
}

class ConversationRow extends StatelessWidget {
  const ConversationRow({
    super.key,
    required this.name,
    this.avatar,
    this.active = false,
    this.joinPrevious = false,
    this.joinNext = false,
    required this.time,
    required this.title,
    required this.body,
    required this.unread,
    required this.onTap,
    required this.selected,
    required this.onLongPress,
  });
  final String name, time, title, body;
  final int unread;
  final bool selected, active;
  final bool joinPrevious, joinNext;
  final Object? avatar;
  final VoidCallback onTap, onLongPress;

  static Color selectionColor(ColorScheme colors) =>
      colors.secondaryContainer.withValues(alpha: .72);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final preview = messagePreview(body).replaceAll('\n', ' ');
    return Semantics(
      selected: selected || active,
      child: Material(
        color: selected
            ? selectionColor(cs)
            : active
            ? cs.primaryContainer.withValues(alpha: .56)
            : Colors.transparent,
        borderRadius: BorderRadius.vertical(
          top: joinPrevious ? Radius.zero : const Radius.circular(18),
          bottom: joinNext ? Radius.zero : const Radius.circular(18),
        ),
        clipBehavior: Clip.antiAlias,
        animationDuration: const Duration(milliseconds: 150),
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
            child: Row(
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    if (avatar == 'group')
                      CircleAvatar(
                        radius: 26,
                        backgroundColor: theme.colorScheme.primaryContainer,
                        child: Icon(
                          Icons.groups_rounded,
                          size: 28,
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                      )
                    else
                      ConversationAvatar(name, avatar: avatar),
                    Positioned(
                      bottom: -2,
                      right: -2,
                      child: AnimatedScale(
                        scale: selected ? 1 : 0,
                        curve: Curves.easeOut,
                        duration: const Duration(milliseconds: 140),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: cs.primary,
                            shape: BoxShape.circle,
                            border: Border.all(color: cs.surface, width: 2),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Icon(
                              Icons.check_rounded,
                              size: 15,
                              color: cs.onPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            time,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: unread > 0
                                  ? cs.primary
                                  : cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              preview.isEmpty || title == preview
                                  ? title
                                  : '$title · $preview',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: cs.onSurfaceVariant,
                                height: 1.4,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (unread > 0) ...[
                            const SizedBox(width: 10),
                            Badge.count(
                              count: unread,
                              backgroundColor: cs.primary,
                              textColor: cs.onPrimary,
                              largeSize: 21,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class ConversationCanvas extends StatelessWidget {
  const ConversationCanvas({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = cs.brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.alphaBlend(
              cs.primary.withValues(alpha: dark ? .08 : .07),
              cs.surface,
            ),
            cs.surfaceContainerLow,
            Color.alphaBlend(
              cs.tertiary.withValues(alpha: dark ? .05 : .04),
              cs.surface,
            ),
          ],
        ),
      ),
      child: child,
    );
  }
}
