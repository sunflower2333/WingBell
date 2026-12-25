import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wingbell/inbox.dart';
import 'package:wingbell/live.dart';

class _Socket extends Stream<dynamic> implements WebSocket {
  final events = StreamController<dynamic>();

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => events.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  Duration? pingInterval;

  @override
  Future<void> close([int? code, String? reason]) => events.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Api extends Api {
  _Api() : super(Uri.https('unit.invalid'));
  final sockets = <_Socket>[];
  final messages = <Json>[];
  final received = <int>[];
  final pages = <Json>[];
  final cursors = <String?>[];
  final peerPending = <String?>[];
  bool revoked = false;
  int failures = 0;

  @override
  Future<WebSocket> openLive() async {
    final socket = _Socket();
    sockets.add(socket);
    return socket;
  }

  @override
  Future<dynamic> call(String method, String path, [Json? body]) async {
    if (revoked) throw ApiError(401);
    if (method == 'POST' && path == '/v1/reply') return null;
    if (method == 'GET' && path.startsWith('/v1/messages?after=')) {
      cursors.add(Uri.parse(path).queryParameters['avatar_after']);
      peerPending.add(Uri.parse(path).queryParameters['peer_pending']);
      if (pages.isNotEmpty) return pages.removeAt(0);
      if (failures > 0) {
        failures--;
        throw ApiError(503);
      }
      // Include overlapping pages to exercise the client's cursor guard.
      return List<Json>.of(messages);
    }
    if (method == 'POST' && path == '/v1/ack') {
      received.addAll(body!['ids'] as List<int>);
      return null;
    }
    throw StateError('Unexpected request');
  }
}

class _Box extends Inbox {
  _Box(Api api) : super('device', api, File('unused'));
  String cache = '';
  int writes = 0;
  @override
  Future<void> writeCache(String encoded) async {
    writes++;
    cache = encoded;
  }
}

void main() {
  test('Manual refresh waits for all pages of an in-flight sync', () async {
    final api = _Api();
    final box = _Box(api);
    addTearDown(box.dispose);
    api.pages.add({'messages': [], 'avatars': []});
    api.failures = 1;
    final background = box.sync();
    final manual = box.sync();
    expect(await manual, isFalse);
    expect(await background, isFalse);
    expect(api.cursors, hasLength(2));
    expect(await box.sync(), isTrue);
  });

  testWidgets(
    'Peer pickup syncs without reading or replaying a phone message',
    (tester) async {
      final api = _Api();
      final box = _Box(api);
      try {
        api.pages.add({
          'messages': [
            {
              'id': 1,
              'expires': now + 900,
              'peer_thread': 'team',
              'peer_to_ref': 'target',
              'peer_to_avatar': 'owl',
            },
            {'id': 2, 'expires': now + 900},
          ],
          'avatars': [],
        });
        box.start(foreground: false);
        await tester.pump();
        final m = box.items.last;
        expect(box.recipientAvatarFor(m), 'owl');
        api.pages.add({
          'messages': [],
          'avatars': [
            {'ref': 'target', 'revision': 1, 'avatar': 'fox'},
          ],
          'peer_received_ids': [1, 2],
        });
        api.sockets.single.events.add('sync');
        await tester.pump();
        expect(api.peerPending.last, '1');
        expect(box.recipientAvatarFor(m), 'fox');
        expect(m['peer_received'], isTrue);
        expect(m['read'], isNot(true));
        expect(box.items.first.containsKey('peer_received'), isFalse);
        expect(box.cache, contains('"peer_received":true'));
        api.sockets.single.events.add('sync');
        await tester.pump();
        expect(api.peerPending.last, isNull);
        expect(api.received, unorderedEquals([1, 2]));
        expect(box.items.length, 2);
      } finally {
        box.dispose();
      }
    },
  );

  testWidgets('Avatar updates backfill cached messages without a new receipt', (
    tester,
  ) async {
    final api = _Api();
    final box = _Box(api);
    try {
      api.messages.add({'id': 1, 'expires': now + 900, 'avatar': 'owl'});
      box.start(foreground: false);
      await tester.pump();
      expect(box.avatarFor(box.items.single), 'owl');
      api.cursors.clear();
      api.pages.addAll([
        {
          'messages': [],
          'avatars': [
            {'ref': 'a', 'revision': 3, 'avatar': 'fox'},
          ],
          'refs': {'1': 'a'},
          'more_avatars': true,
        },
        {
          'messages': [],
          'avatars': [
            {'ref': 'b', 'revision': 4, 'avatar': 'robot'},
          ],
        },
      ]);
      api.sockets.single.events.add('sync');
      await tester.pump();
      expect(box.avatarFor(box.items.single), 'fox');
      expect(box.avatarFor({'avatar_ref': 'b'}), 'robot');
      expect(box.cache, contains('"avatar_cursor":4'));
      expect(api.cursors, ['0', '3']);
      // A legacy response replaying an old page must not rewrite the cache.
      final writes = box.writes;
      api.sockets.single.events.add('sync');
      await tester.pump();
      expect(api.cursors.last, '4');
      expect(box.writes, writes);
      expect(api.received, [1]);
    } finally {
      box.dispose();
    }
  });

  testWidgets('Live progress catches up without another socket event', (
    tester,
  ) async {
    final api = _Api();
    final box = _Box(api);
    try {
      final task = <String, dynamic>{
        'channel': 'Deploy',
        'task_id': 'publish',
        'expires': now + 900,
      };
      api.messages.add({...task, 'id': 1, 'display': 'live', 'progress': 50});
      box.start(foreground: false);
      await tester.pump();
      api.messages.add({...task, 'id': 2, 'display': 'done'});
      await tester.pump(const Duration(minutes: 1));
      expect(box.items.single['display'], 'done');
      expect(api.received, [1, 2]);
      // A quiet inbox no longer needs the extra background fetch.
      api.messages.add({'id': 3, 'expires': now + 900});
      await tester.pump(const Duration(minutes: 1));
      expect(api.received, [1, 2]);
      api.sockets.single.events.add('sync');
      await tester.pump();
      expect(api.received, [1, 2, 3]);
    } finally {
      box.dispose();
    }
  });

  testWidgets(
    'A missed task completion recovers while the socket stays connected',
    (tester) async {
      final api = _Api();
      final box = _Box(api);
      try {
        final task = <String, dynamic>{
          'channel': 'Build',
          'task_id': 'compile',
          'expires': now + 900,
        };
        api.messages.add({...task, 'id': 1, 'display': 'live', 'progress': 25});
        box.start(foreground: false);
        await tester.pump();
        expect(api.received, [1]);
        api.messages.add({...task, 'id': 2, 'display': 'done'});
        api.failures = 1;
        api.sockets.single.events.add('sync');
        await tester.pump();
        expect(box.online, isTrue);
        expect(box.items.single['display'], 'live');
        await tester.pump(const Duration(seconds: 5));
        expect(box.items.single['display'], 'done');
        expect(api.received, [1, 2]);
        expect(api.sockets, hasLength(1));
      } finally {
        box.dispose();
      }
    },
  );

  testWidgets('Delivery counts track reading, replies, removal and exit', (
    tester,
  ) async {
    final api = _Api();
    final box = _Box(api);
    try {
      final question = <String, dynamic>{
        'id': 1,
        'expires': now + 600,
        'display': 'question',
      };
      box.items.addAll([
        question,
        {'id': 2, 'expires': now + 600, 'read': true},
        {'id': 3, 'expires': now - 1, 'display': 'question'},
      ]);
      expect(box.deliveryStatus, isNull);
      box.start(foreground: false);
      expect(box.deliveryStatus?.connection, 'disconnected');
      await tester.pump();
      expect(box.deliveryStatus, (
        connection: 'connected',
        read: 1,
        unread: 1,
        pending: 1,
      ));
      box.read(question);
      await tester.pump();
      expect(box.deliveryStatus, (
        connection: 'connected',
        read: 2,
        unread: 0,
        pending: 1,
      ));
      await box.reply(1, 'Confirmed');
      expect(box.deliveryStatus?.pending, 0);
      final removed = await box.removeLocal({1});
      expect(box.deliveryStatus?.read, 1);
      await box.restoreLocal(removed);
      expect(box.deliveryStatus?.read, 2);
      box.exitInbox();
      await tester.pump(const Duration(minutes: 2));
      expect(box.deliveryStatus, isNull);
      expect(box.connectedDevice, isTrue);
      expect(api.sockets.single.events.isClosed, isTrue);
      box.start(foreground: false);
      await tester.pump();
      expect(api.sockets, hasLength(2));
      expect(box.deliveryStatus, (
        connection: 'connected',
        read: 2,
        unread: 0,
        pending: 0,
      ));
    } finally {
      box.dispose();
    }
  });

  test(
    'Ordinary background notifications respect privacy, priority and expiry',
    () {
      final event = <String, dynamic>{
        'id': 34,
        'title': 'Job 1',
        'body': 'Build output',
        'priority': 'urgent',
        'expires': 200,
      };
      expect(LiveBridge.payload('d', event, false, 100), isNull);
      final full = LiveBridge.payload(
        'd',
        event,
        false,
        100,
        background: true,
      )!;
      expect(full['display'], 'message');
      expect(full['tag'], 'd/message/34');
      expect(full['text'], 'Build output');
      expect(full['priority'], 'urgent');
      final hidden = LiveBridge.payload(
        'd',
        {...event, 'display': ''},
        true,
        100,
        background: true,
      )!;
      expect(hidden['title'], '羽铃 · 收到一条新消息');
      expect(hidden['text'], '打开羽铃查看详情');
      expect(
        LiveBridge.payload('d', event, false, 200, background: true),
        isNull,
      );
      expect(
        LiveBridge.payload(
          'd',
          {...event, 'display': 'bad'},
          false,
          100,
          background: true,
        ),
        isNull,
      );
    },
  );

  testWidgets(
    'One socket survives idle time, catches up on reconnect and stops on revocation',
    (tester) async {
      final api = _Api();
      final box = _Box(api);
      try {
        box.start(foreground: false);
        await tester.pump();
        await tester.pump(const Duration(minutes: 20));
        expect(box.online, isTrue);
        expect(api.sockets, hasLength(1));
        api.messages.add({'id': 1, 'expires': now + 4000});
        api.sockets.single.events.add('refresh');
        await tester.pump();
        expect(api.received, [1]);
        unawaited(api.sockets.single.close());
        await tester.pump();
        expect(box.online, isFalse);
        expect(box.deliveryStatus?.connection, 'reconnecting');
        api.messages.add({'id': 2, 'expires': now + 4000});
        await tester.pump(const Duration(seconds: 2));
        expect(api.sockets, hasLength(2));
        expect(box.deliveryStatus?.connection, 'connected');
        expect(api.received, [1, 2]);
        expect(box.cursor, 2);
        box.start(foreground: false);
        await tester.pump();
        expect(api.sockets, hasLength(2));
        expect(api.received, [1, 2]);
        api.revoked = true;
        api.sockets.last.events.add('refresh');
        await tester.pump();
        expect(box.revoked, isTrue);
        expect(box.deliveryStatus, isNull);
        expect(api.sockets.last.events.isClosed, isTrue);
        await tester.pump(const Duration(minutes: 2));
        expect(api.sockets, hasLength(2));
      } finally {
        box.dispose();
      }
    },
  );
}
