import 'dart:io';
import 'package:flutter/services.dart';

typedef Event = Map<String, dynamic>;
typedef DeliveryStatus =
    ({String connection, int read, int unread, int pending});

class LiveBridge {
  static const channel = MethodChannel('wingbell/live');

  static Future<void> receive(DeliveryStatus? status) async {
    if (!Platform.isAndroid) return;
    try {
      await channel.invokeMethod<void>(
        'receiving',
        status == null
            ? null
            : {
              'connection': status.connection,
              'read': status.read,
              'unread': status.unread,
              'pending': status.pending,
            },
      );
    } on PlatformException {
      // Delivery in the visible inbox remains usable if Android denies start.
    }
  }

  static String tag(String device, Event m) {
    final task = m['task_id'];
    return task == null
        ? '$device/message/${m['id']}'
        : '$device/task/${Uri.encodeComponent(m['channel'] ?? 'general')}/${Uri.encodeComponent(task)}';
  }

  static Event? payload(
    String device,
    Event m,
    bool hide,
    int now, {
    bool background = false,
  }) {
    final display = m['display'];
    final ordinary = display == null || display == '';
    if (ordinary && !background) return null;
    if (!ordinary &&
        !const ['live', 'alert', 'question', 'done'].contains(display)) {
      return null;
    }
    final kind = ordinary ? 'message' : display;
    final int expires = m['expires'];
    if (expires <= now) return null;
    final progress = m['progress'] ?? 0;
    final state = switch (kind) {
      'message' => '收到一条新消息',
      'live' => '正在执行 · $progress%',
      'question' => '需要回复',
      'done' => '任务已结束',
      _ => '收到一条提醒',
    };
    return {
      'device': device,
      'tag': tag(device, m),
      'id': m['id'],
      'title': hide ? '羽铃 · $state' : m['title'],
      'text': hide ? '打开羽铃查看详情' : m['body'],
      'display': kind,
      if (ordinary) 'priority': m['priority'] ?? 'normal',
      'activeTask': m['task_id'] != null,
      if (!hide && kind == 'question' && m['choices'] != null)
        'choices': m['choices'],
      'progress': progress,
      'expires': expires,
    };
  }

  static Future<void> showBatch(
    String device,
    List<Event> batch,
    bool hide, {
    required bool background,
  }) async {
    if (!Platform.isAndroid) return;
    final time = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final newest = <String, Event>{};
    for (final m in batch) {
      final data = payload(device, m, hide, time, background: background);
      if (data != null) newest[data['tag']] = data;
    }
    for (final data in newest.values) {
      try {
        await channel.invokeMethod<void>('show', data);
      } on PlatformException {
        // Notification settings must not block durable inbox sync.
      }
    }
  }
}
