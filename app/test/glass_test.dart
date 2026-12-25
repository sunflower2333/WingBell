import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wingbell/chat_composer.dart';
import 'package:wingbell/glass_chrome.dart';
import 'package:wingbell/inbox.dart';
import 'package:wingbell/conversation.dart';
import 'package:wingbell/conversation_avatar.dart';
import 'package:wingbell/peer_groups.dart';
import 'package:wingbell/main.dart';
import 'package:wingbell/message_thread.dart';
import 'package:wingbell/reply_bar.dart';
import 'package:flutter_miuix/miuix.dart' as mx;

class _LocalMail extends Inbox {
  final sent = <Json>[];
  @override
  Future<void> compose(Json payload) async {
    sent.add(payload);
  }

  _LocalMail() : super('local', Api(Uri.https('unit.invalid')), File('unused'));
  @override
  Future<void> writeCache(String encoded) async {}
  @override
  Future<bool> sync() async => true;
  void receive(Json item) {
    items.insert(0, item);
    notifyListeners();
  }
}

void main() {
  test('A retry keeps its direct session anchor', () {
    final draft = ChatDraft();
    final first = draft.request({'body': 'Ready'}, 1);
    final retry = draft.request({'body': 'Ready'}, 2);
    expect(retry, first);
    expect(retry['session_message_id'], 1);
  });

  testWidgets(
    'A group post can quote a message and mention a session without restricting delivery',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final box = _LocalMail();
      addTearDown(box.dispose);
      box.chatGroups['peer/team'] = {
        'id': 'team',
        'name': 'Team',
        'created': now,
        'members': [
          {'ref': 'a', 'channel': 'Builder', 'message_id': 1},
          {'ref': 'b', 'channel': 'Reviewer', 'message_id': 2},
        ],
      };
      box.items.add({
        'id': 3,
        'channel': 'Team',
        'peer_thread': 'team',
        'from_user': true,
        'title': '我',
        'body': 'Previous',
        'mentions': ['Builder'],
        'mention_refs': ['a'],
        'created': now,
        'expires': now + 90,
        'read': true,
      });
      await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(ConversationRow));
      await tester.pumpAndSettle();
      expect(find.text('全群'), findsNothing);
      expect(find.text('@Builder'), findsOneWidget);
      expect(find.text('发送消息…'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Everyone');
      await tester.pump();
      await tester.tap(find.byTooltip('发送消息'));
      await tester.pumpAndSettle();
      expect(box.sent.single['group_id'], 'team');
      expect(box.sent.single.containsKey('mentions'), isFalse);
      await tester.longPress(find.text('Previous'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('引用消息'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('取消引用'), findsOneWidget);
      await tester.tap(find.byTooltip('提及会话'));
      await tester.pumpAndSettle();
      expect(find.text('群成员都能看到消息和引用。'), findsOneWidget);
      await tester.tap(find.text('Reviewer'));
      await tester.pumpAndSettle();
      expect(find.text('@Reviewer'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Please review');
      await tester.pump();
      await tester.tap(find.byTooltip('发送消息'));
      await tester.pumpAndSettle();
      expect(box.sent.last['mentions'], ['b']);
      expect(box.sent.last['quote_id'], 3);
      expect(
        box.sent.last['idempotency_key'],
        isNot(box.sent.first['idempotency_key']),
      );
      expect(find.byTooltip('取消引用'), findsNothing);
      await tester.enterText(find.byType(TextField), '请核对@');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Builder'));
      await tester.pumpAndSettle();
      expect(find.text('@Builder'), findsNWidgets(2));
      await tester.tap(find.byTooltip('发送消息'));
      await tester.pumpAndSettle();
      expect(box.sent.last['mentions'], ['a']);
      expect(box.sent.last['body'], '请核对');
      expect(box.sent.last.containsKey('quote_id'), isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  for (final grouped in [false, true]) {
    testWidgets(
      'My posts show a receipt without a scope label (group: $grouped)',
      (tester) async {
        final box = _LocalMail();
        addTearDown(box.dispose);
        box.items.add({
          'id': 5,
          'channel': 'Build',
          if (grouped) 'peer_thread': 'team',
          'from_user': true,
          'title': '我',
          'body': 'Run tests',
          'created': now,
          'expires': now + 90,
          'read': true,
          'peer_received': true,
        });
        await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(ConversationRow));
        await tester.pumpAndSettle();
        expect(find.text('私信'), findsNothing);
        expect(find.text('全群'), findsNothing);
        expect(find.text('已收到'), findsOneWidget);
        expect(find.text('Run tests'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'Agent broadcasts show one sender, tagged names and group pickup',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 720);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final box = _LocalMail();
      addTearDown(box.dispose);
      box.items.add({
        'channel': 'Team',
        'id': 9,
        'created': now,
        'expires': now + 90,
        'peer_thread': 'group',
        'peer_from': 'Builder',
        'avatar': 'rocket',
        'title': 'Builder · Package',
        'peer_subject': 'Package',
        'mentions': ['Review', 'Publish'],
        'body': 'Ready',
      });
      await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(ConversationRow));
      await tester.pumpAndSettle();
      expect(find.text('发给'), findsNothing);
      expect(find.text('全群'), findsNothing);
      expect(find.text('待接收'), findsOneWidget);
      expect(find.text('Builder'), findsOneWidget);
      expect(find.text('@Review  @Publish'), findsOneWidget);
      await tester.tap(find.text('Package'));
      await tester.pumpAndSettle();
      expect(find.text('Builder'), findsOneWidget);
      expect(find.text('@Review  @Publish'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Group direction, agent pickup and my unread dot are independent',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 720);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final box = _LocalMail();
      addTearDown(box.dispose);
      box.items.add({
        'channel': 'Team',
        'id': 4,
        'created': now,
        'expires': now + 90,
        'peer_thread': 'group',
        'peer_from': 'Long builder name',
        'peer_to': 'Long reviewer name',
        'avatar': 'rocket',
        'peer_to_avatar': 'fox',
        'peer_received': true,
        'title': 'Builder → Reviewer · Package',
        'peer_subject': 'Package',
        'body': 'Ready',
      });
      await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(ConversationRow));
      await tester.pumpAndSettle();
      final avatars = find.descendant(
        of: find.byType(PeerMessageHeader),
        matching: find.byType(ConversationAvatar),
      );
      expect(
        tester.widgetList<ConversationAvatar>(avatars).map((a) => a.avatar),
        ['rocket', 'fox'],
      );
      expect(find.text('发给'), findsOneWidget);
      expect(find.text('已收到'), findsOneWidget);
      expect(find.byIcon(Icons.circle), findsOneWidget);
      final bar = find.byType(mx.MiuixGlassTopAppBar);
      final originalBar = tester.element(bar);
      final originalThread = tester.state(find.byType(MessageThread));
      final originalPosition = tester.getCenter(bar);
      await tester.tap(find.text('Package'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.element(bar), same(originalBar));
      expect(tester.getCenter(bar), originalPosition);
      expect(find.byTooltip('会话菜单'), findsNothing);
      await tester.pumpAndSettle();
      expect(find.text('已收到'), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(tester.element(bar), same(originalBar));
      expect(tester.state(find.byType(MessageThread)), same(originalThread));
      expect(find.byTooltip('会话菜单'), findsOneWidget);
      expect(find.byIcon(Icons.circle), findsNothing);
      expect(find.text('已收到'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Reversing a slide preserves position and live glass sampling', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final box = _LocalMail();
    addTearDown(box.dispose);
    box.items.add({
      'channel': 'Fast',
      'id': 1,
      'created': now,
      'expires': now + 60,
      'title': 'Task',
      'body': 'Ready',
      'read': true,
    });
    await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
    await tester.pumpAndSettle();
    final row = find.byType(ConversationRow);
    final start = tester.getCenter(row).dx;
    await tester.tap(row);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 95));
    final mid = tester.getCenter(row).dx;
    expect(mid, lessThan(start));
    final capture = find.byType(mx.MiuixLayerBackdropCapture);
    expect(capture, findsOneWidget);
    expect(find.descendant(of: capture, matching: row), findsOneWidget);
    final backdrop = tester
        .widget<mx.MiuixLayerBackdropCapture>(capture)
        .backdrop;
    final midImage = backdrop.snapshot;
    expect(midImage, isNotNull);
    await tester.tap(find.byTooltip('返回会话'));
    await tester.pump();
    expect(tester.getCenter(row).dx, closeTo(mid, .1));
    await tester.pump(const Duration(milliseconds: 36));
    expect(tester.getCenter(row).dx, greaterThan(mid));
    expect(backdrop.snapshot, isNot(same(midImage)));
    final reverseImage = backdrop.snapshot;
    await tester.pump(const Duration(milliseconds: 16));
    expect(backdrop.snapshot, isNotNull);
    expect(backdrop.snapshot, isNot(same(reverseImage)));
    await tester.pumpAndSettle();
    expect(tester.getCenter(row).dx, closeTo(start, .1));
  });

  testWidgets(
    'Changing the destination mid-slide preserves both outgoing layers',
    (tester) async {
      const names = ['A', 'B', 'C'];
      Future<void> go(int page) => tester.pumpWidget(
        MaterialApp(
          home: GlassChrome(
            title: '',
            page: page,
            content: (_) => Center(child: Text(names[page])),
          ),
        ),
      );
      double x(int index) => tester.getCenter(find.text(names[index])).dx;

      await go(0);
      await tester.pumpAndSettle();
      final center = x(0);
      await go(1);
      await tester.pump(const Duration(milliseconds: 80));
      final a = x(0), b = x(1);
      expect(a, lessThan(center));
      expect(b, greaterThan(center));
      await go(2);
      expect(x(0), closeTo(a, .1));
      expect(x(1), closeTo(b, .1));
      await tester.pump(const Duration(milliseconds: 60));
      final before = [x(0), x(1), x(2)];
      await go(0);
      for (var i = 0; i < 3; i++) {
        expect(x(i), closeTo(before[i], .1));
      }
      await tester.pumpAndSettle();
      expect(x(0), closeTo(center, .1));
      expect(find.text('B'), findsNothing);
      expect(find.text('C'), findsNothing);
    },
  );

  testWidgets('Tab taps pan adjacent pages together and preserve momentum', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    Widget pane(int index) => Center(child: Text('page $index'));
    Future<void> go(int target, {bool reduce = false}) => tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(360, 800),
            disableAnimations: reduce,
          ),
          child: GlassChrome(
            title: 'header $target',
            tab: target,
            middleTab: (_) => pane(1),
            content: (_) => pane(target),
          ),
        ),
      ),
    );
    double x(int index) => tester.getCenter(find.text('page $index')).dx;
    double headerX(int index) => tester
        .getCenter(
          find.byWidgetPredicate(
            (w) => w is mx.MiuixGlassTopAppBar && w.title == 'header $index',
          ),
        )
        .dx;
    await go(0);
    await tester.pumpAndSettle();
    await go(2);
    await tester.pump(const Duration(milliseconds: 50));
    expect(x(1) - x(0), closeTo(360, .01));
    expect(x(2) - x(1), closeTo(360, .01));
    expect(headerX(0), closeTo(x(0), .01));
    expect(headerX(2), closeTo(x(2), .01));
    final before = x(1);
    await go(1);
    expect(x(1), closeTo(before, .01));
    await tester.pump(const Duration(milliseconds: 8));
    expect(x(1), lessThan(before));
    expect(headerX(1), closeTo(x(1), .01));
    expect(x(2) - x(1), closeTo(360, .01));
    final mid = x(0);
    await go(0);
    expect(x(0), closeTo(mid, .01));
    await tester.pumpAndSettle();
    expect(x(0), closeTo(180, .01));
    expect(find.text('page 1'), findsNothing);
    await go(2, reduce: true);
    expect(x(2), closeTo(180, .01));
    expect(find.text('page 0'), findsNothing);
  });

  testWidgets(
    'A press previews, a shaky tap glides, and a drag keeps its anchor',
    (tester) async {
      final box = _LocalMail();
      addTearDown(box.dispose);
      await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
      await tester.pumpAndSettle();
      final bar = find.byType(GlassTabBar);
      Finder label(String title) =>
          find.descendant(of: bar, matching: find.text(title));
      final indicator = find.byKey(const ValueKey('tab-indicator'));
      double x() => tester.getCenter(indicator).dx;
      final origin = x();
      final restWidth = tester.getSize(indicator).width;
      int selected() => tester.widget<GlassTabBar>(bar).selectedIndex;
      final settings = tester.getCenter(label('设置'));
      final held = await tester.startGesture(settings);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(selected(), 0);
      expect(x(), inExclusiveRange(origin + 10, settings.dx - 10));
      expect(tester.getSize(indicator).width, greaterThan(restWidth + 2));
      final scale = find.ancestor(
        of: label('设置'),
        matching: find.byType(AnimatedScale),
      );
      expect(tester.widget<AnimatedScale>(scale).scale, lessThan(1));
      await held.cancel();
      await tester.pumpAndSettle();
      expect(x(), closeTo(origin, .1));
      expect(selected(), 0);
      expect(tester.widget<AnimatedScale>(scale).scale, 1);

      final tap = await tester.startGesture(settings);
      await tester.pump();
      await tap.moveBy(const Offset(4, 3));
      await tester.pump(const Duration(milliseconds: 50));
      final preview = x();
      expect(preview, inExclusiveRange(origin, settings.dx - 10));
      expect(selected(), 0);
      await tap.up();
      await tester.pump();
      expect(selected(), 2);
      expect(x(), closeTo(preview, .1));
      await tester.pump(const Duration(milliseconds: 65));
      final inFlight = x();
      expect(inFlight, greaterThan(origin + 10));
      expect(inFlight, lessThan(settings.dx - 10));
      await tester.tap(label('会话'));
      await tester.pump();
      expect(x(), closeTo(inFlight, .1));
      await tester.pumpAndSettle();
      expect(x(), closeTo(origin, .1));
      const offset = Offset(18, 0);
      final drag = await tester.startGesture(
        tester.getCenter(label('会话')) + offset,
      );
      await drag.moveBy(const Offset(32, 0));
      await tester.pump();
      await drag.moveTo(tester.getCenter(label('待回复')) + offset);
      await tester.pumpAndSettle();
      expect(selected(), 0);
      expect(x(), closeTo(tester.getCenter(label('待回复')).dx, 1));
      await drag.up();
      await tester.pumpAndSettle();
      expect(selected(), 1);

      // Even a down/up pair in one frame gives feedback on the active tab.
      final pendingScale = find.ancestor(
        of: label('待回复'),
        matching: find.byType(AnimatedScale),
      );
      await tester.tap(label('待回复'));
      await tester.pump();
      expect(tester.widget<AnimatedScale>(pendingScale).scale, lessThan(1));
      await tester.pumpAndSettle();
      expect(tester.widget<AnimatedScale>(pendingScale).scale, 1);
      expect(selected(), 1);
    },
  );

  test('Local day labels prefer yesterday even on New Year’s Day', () {
    final today = DateTime(2026, 1, 1, 9);
    expect(messageDayLabel(today, today), '今天');
    expect(messageDayLabel(DateTime(2025, 12, 31), today), '昨天');
    expect(messageDayLabel(DateTime(2025, 12, 30), today), '2025年12月30日');
    expect(messageDayLabel(today, DateTime(2026, 2, 1)), '1月1日');
  });

  testWidgets('Date filter combines with keywords and resets on exit', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final box = _LocalMail();
    addTearDown(box.dispose);
    for (final (id, day, title) in [
      (1, 10, 'Build A'),
      (2, 10, 'Deploy A'),
      (3, 12, 'Build B'),
    ]) {
      box.items.add({
        'channel': 'Actions',
        'id': id,
        'created': DateTime(2025, 2, day, id).millisecondsSinceEpoch ~/ 1000,
        'expires': now + 3600,
        'title': title,
        'body': 'Completed',
        'read': true,
      });
    }
    await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
    await tester.pumpAndSettle();
    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.text('Actions'));
    expect(find.byTooltip('搜索消息'), findsNothing);
    final menu = find.byTooltip('会话菜单');
    final button = tester.getRect(menu);
    expect(find.byIcon(Icons.more_vert_rounded), findsOneWidget);
    await tester.tap(menu);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pumpAndSettle();
    final firstItem = tester.getRect(find.widgetWithText(MenuItemButton, '搜索'));
    expect(firstItem.top, greaterThanOrEqualTo(button.bottom));
    expect(firstItem.top - button.bottom, lessThan(30));
    expect(firstItem.right, closeTo(button.right - 6, 2));
    expect(
      tester
          .widget<MenuItemButton>(find.widgetWithText(MenuItemButton, '全部已读'))
          .onPressed,
      isNull,
    );
    await tap(find.text('搜索'));
    expect(find.text('共 3 条结果'), findsOneWidget);
    await tap(find.byTooltip('按日期查找'));
    expect(find.byType(DatePickerDialog), findsOneWidget);
    await tap(find.text('10'));
    await tap(find.text('确定'));
    expect(find.text('2025-02-10'), findsOneWidget);
    expect(find.text('Build B'), findsNothing);
    expect(find.text('Deploy A'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'build');
    await tester.pumpAndSettle();
    expect(find.text('Build A'), findsOneWidget);
    expect(find.text('Deploy A'), findsNothing);
    expect(find.text('Build B'), findsNothing);
    await tap(find.byTooltip('清除日期'));
    expect(find.text('Build B'), findsOneWidget);
    expect(find.text('Deploy A'), findsNothing);
    await tap(find.byTooltip('按日期查找'));
    await tap(find.text('确定'));
    expect(find.text('Build A'), findsNothing);
    await tap(find.byTooltip('关闭搜索'));
    expect(find.text('Build A'), findsOneWidget);
    expect(find.text('Deploy A'), findsOneWidget);
    expect(find.text('Build B'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'The latest message clears the gesture area and the jump button follows new arrivals',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 850);
      tester.view.viewPadding = const FakeViewPadding(bottom: 24);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetViewPadding);
      final box = _LocalMail();
      addTearDown(box.dispose);
      final start = now;
      for (int i = 0; i < 18; i++) {
        box.items.add({
          'id': i + 1,
          'channel': 'Updates',
          'title': 'Update $i',
          'body': 'Done',
          'created': start - i,
          'expires': start + 900,
        });
      }
      await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Updates'));
      await tester.pumpAndSettle();
      final latest = find.text('Update 0');
      final end = find.text('已到最新');
      expect(tester.getBottomLeft(latest).dy, lessThan(850 - 24 - 60));
      expect(end, findsNothing);
      final spacing =
          tester.getTopLeft(latest).dy -
          tester.getTopLeft(find.text('Update 1')).dy;
      box.receive({
        ...box.items.first,
        'id': 19,
        'created': start + 1,
        'title': 'Incoming',
      });
      await tester.pumpAndSettle();
      final incoming = find.text('Incoming');
      expect(
        tester.getTopLeft(incoming).dy - tester.getTopLeft(latest).dy,
        closeTo(spacing, 1),
      );
      await tester.drag(find.text('Update 1'), const Offset(0, 350));
      await tester.pumpAndSettle();
      await tester.tap(find.text('回到最新'));
      await tester.pumpAndSettle();
      expect(find.text('回到最新'), findsNothing);
      expect(incoming.hitTestable(), findsOneWidget);
      expect(end, findsNothing);
    },
  );

  testWidgets(
    'Reply keeps the thread and scroll position across pane changes',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1080, 740);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final box = _LocalMail();
      addTearDown(box.dispose);
      for (var i = 0; i < 14; i++) {
        box.items.add({
          'id': i + 1,
          'channel': 'Review',
          'title': 'Step $i',
          'created': now - i * 45,
          'expires': now + 1200,
          'body': 'Details $i',
          'read': false,
          if (i == 5) ...{
            'display': 'question',
            'choices': ['确认', '稍后'],
          },
        });
      }
      await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
      await tester.pumpAndSettle();
      expect(find.text('Step 0'), findsNothing);
      await tester.tap(find.text('Review'));
      await tester.pumpAndSettle();
      final topBars = find.byType(mx.MiuixGlassTopAppBar);
      expect(topBars, findsNWidgets(2));
      for (final entry in [(topBars.first, '会话'), (topBars.last, 'Review')]) {
        final text = find.descendant(
          of: entry.$1,
          matching: find.text(entry.$2),
        );
        expect([
          for (var i = 0; i < text.evaluate().length; i++)
            tester.getCenter(text.at(i)).dx,
        ], contains(closeTo(tester.getCenter(entry.$1).dx, 3)));
      }
      expect(
        tester.getTopLeft(find.text('Step 1')).dy,
        lessThan(tester.getTopLeft(find.text('Step 0')).dy),
      );
      expect(find.text('Step 0').hitTestable(), findsOneWidget);
      final menu = find.byTooltip('会话菜单');
      final anchor = tester.getRect(menu);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      final action = tester.getRect(find.widgetWithText(MenuItemButton, '搜索'));
      expect(action.top - anchor.bottom, inInclusiveRange(0, 30));
      expect(action.right, closeTo(anchor.right - 6, 2));
      await tester.tapAt(const Offset(550, 350));
      await tester.pumpAndSettle();
      await tester.drag(find.text('Step 2'), const Offset(0, 215));
      await tester.pumpAndSettle();
      final question = find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.text('Step 5'),
          )
          .first;
      final previous = find.text('Step 4');
      final before = tester.getTopLeft(previous);
      final selected = tester.getTopLeft(question);
      box.receive({
        ...box.items.first,
        'created': now + 1,
        'id': 21,
        'title': 'Just arrived',
      });
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(previous), before);
      expect(tester.getTopLeft(question), selected);
      await tester.tap(question);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(previous), before);
      expect(tester.getTopLeft(question), selected);
      final reply = find.byType(ReplyBar);
      expect(
        tester.getTopLeft(reply).dx,
        greaterThan(tester.getRect(find.byType(ConversationRow)).right),
      );
      await tester.enterText(find.byType(TextField), '草稿');
      tester.view.physicalSize = const Size(740, 1080);
      await tester.pumpAndSettle();
      expect(find.byType(ConversationRow), findsNothing);
      expect(find.text('草稿'), findsOneWidget);
      expect(find.byTooltip('返回会话'), findsOneWidget);
      final rotated = tester.getTopLeft(previous);
      await tester.tap(find.byTooltip('关闭回复'));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(previous), rotated);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Adjacent selections form one block without moving rows', (
    tester,
  ) async {
    final box = _LocalMail();
    addTearDown(box.dispose);
    for (var i = 0; i < 4; i++) {
      box.items.add({
        'id': i + 1,
        'channel': 'Room $i',
        'title': 'Update',
        'body': 'Ready',
        'created': now - i,
        'expires': now + 900,
      });
    }
    await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
    await tester.pumpAndSettle();
    final rows = find.byType(ConversationRow);
    final rules = find.descendant(
      of: find.byKey(const PageStorageKey('conversations')),
      matching: find.byType(Divider),
    );
    BorderRadiusGeometry? corners(int index) => tester
        .widget<Material>(
          find
              .descendant(of: rows.at(index), matching: find.byType(Material))
              .first,
        )
        .borderRadius;
    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    final positions = List.generate(4, (i) => tester.getTopLeft(rows.at(i)));
    final rounded = corners(0);
    expect(rules, findsNWidgets(3));
    await tester.longPress(rows.at(1));
    await tester.pumpAndSettle();
    expect(corners(1), rounded);
    expect(rules, findsOneWidget);
    expect(tester.widget<Divider>(rules).indent, greaterThan(0));

    await tap(find.byTooltip('所选会话菜单'));
    await tap(find.text('全选'));
    expect(rules, findsNWidgets(3));
    for (final rule in tester.widgetList<Divider>(rules)) {
      expect(rule.indent ?? 0, 0);
      expect(rule.endIndent ?? 0, 0);
    }
    const radius = Radius.circular(18);
    expect(corners(0), const BorderRadius.vertical(top: radius));
    expect(corners(1), BorderRadius.zero);
    expect(corners(2), BorderRadius.zero);
    expect(corners(3), const BorderRadius.vertical(bottom: radius));

    await tap(rows.at(1));
    expect(corners(0), rounded);
    expect(corners(2), const BorderRadius.vertical(top: radius));
    expect(rules, findsOneWidget);
    expect(List.generate(4, (i) => tester.getTopLeft(rows.at(i))), positions);
    await tap(find.byTooltip('退出选择'));
    expect(rules, findsNWidgets(3));
    expect(List.generate(4, (i) => tester.getTopLeft(rows.at(i))), positions);
  });

  for (final size in [const Size(380, 814), const Size(1105, 692)]) {
    testWidgets('Glass inbox, navigation and replies at $size', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      final wide = size.width >= 840;
      final box = _LocalMail();
      for (var i = 1; i <= 12; i++) {
        box.items.add({
          'channel': '构建任务',
          'id': i,
          'created': now - i * 30,
          'expires': now + 3600,
          'title': '构建消息 $i',
          'body': '测试收件箱布局\n\n- 结果展示',
          'read': i % 2 == 0,
          'priority': 'normal',
          if (i == 1) ...{
            'display': 'question',
            'choices': ['确认', '稍后'],
          },
        });
      }
      box.items.add({
        'channel': '巡检',
        'id': 20,
        'created': now - 100,
        'expires': now + 3600,
        'title': '巡检完成',
        'body': '服务器状态',
        'read': false,
        'priority': 'normal',
        'display': 'question',
        'choices': ['确认', '稍后'],
      });
      addTearDown(box.dispose);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        MaterialApp(
          home: Mail(box: box),
          theme: ThemeData(colorSchemeSeed: Colors.deepPurple),
        ),
      );
      Future<void> tap(Finder target) async {
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(GlassTabBar), findsOneWidget);
      expect(find.byType(mx.MiuixGlassTopAppBar), findsOneWidget);
      expect(find.byType(Drawer), findsNothing);
      expect(find.byType(ConversationRow), findsNWidgets(2));
      await tester.longPress(find.text('巡检'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(mx.MiuixGlassTopAppBar), findsOneWidget);
      expect(find.byType(AppBar), findsNothing);
      expect(find.byTooltip('全选'), findsNothing);
      expect(find.byTooltip('创建群聊'), findsNothing);
      await tap(find.byTooltip('所选会话菜单'));
      await tap(find.text('全选'));
      await tap(find.byTooltip('所选会话菜单'));
      expect(find.text('取消全选'), findsOneWidget);
      await tap(find.text('删除'));
      expect(find.byType(AlertDialog), findsOneWidget);
      await tap(find.text('取消').last);
      await tap(find.byTooltip('退出选择'));
      expect(box.items, hasLength(13));
      await tap(find.byTooltip('搜索消息'));
      expect(find.byType(mx.MiuixGlassTopAppBar), findsNWidgets(wide ? 2 : 1));
      await tester.enterText(find.byType(TextField), '消息 3');
      await tester.pumpAndSettle();
      expect(find.text('构建消息 3').hitTestable(), findsOneWidget);
      await tap(find.byTooltip('关闭搜索'));
      await tap(find.text('构建任务').first);
      expect(find.byType(ReplyBar), findsNothing);
      expect(find.byType(GlassTabBar), wide ? findsOneWidget : findsNothing);
      if (wide) {
        final rail = tester.getRect(find.byType(ConversationRow).first);
        final message = tester.getRect(find.text('构建消息 1'));
        expect(rail.right, lessThan(message.left));
        await tap(find.text('巡检').first);
        expect(find.text('巡检完成'), findsOneWidget);
        await tap(find.text('构建任务').first);
      }
      await tester.longPress(find.text('构建消息 1'));
      await tester.pumpAndSettle();
      expect(find.byType(mx.MiuixGlassTopAppBar), findsNWidgets(wide ? 2 : 1));
      expect(find.byType(AppBar), findsNothing);
      expect(find.text('构建消息 2').hitTestable(), findsOneWidget);
      await tap(find.byTooltip('退出选择'));
      final before = tester.getTopLeft(find.text('构建消息 2'));
      final last = tester.getTopLeft(find.text('构建消息 1'));
      expect(last.dy, greaterThan(before.dy));
      await tester.tap(find.text('构建消息 1'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final during = tester.getTopLeft(find.byType(ReplyBar));
      await tester.pumpAndSettle();
      expect(find.byType(ReplyBar), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(ReplyBar),
          matching: find.byIcon(Icons.reply_rounded),
        ),
        findsNothing,
      );
      final subject = tester.widget<Text>(
        find.descendant(
          of: find.byType(ReplyBar),
          matching: find.text('构建消息 1'),
        ),
      );
      expect(subject.semanticsLabel, '正在回复「构建消息 1」');
      expect(tester.getTopLeft(find.byType(ReplyBar)).dy, lessThan(during.dy));
      final moved = tester.getTopLeft(find.text('构建消息 2'));
      expect(moved.dy, lessThan(before.dy));
      expect(
        tester.getTopLeft(find.text('构建消息 1').first).dy - moved.dy,
        closeTo(last.dy - before.dy, 1),
      );
      expect(
        tester.getBottomLeft(find.text('正在回复')).dy,
        lessThan(tester.getTopLeft(find.byType(ReplyBar)).dy),
      );
      expect(find.byType(mx.MiuixGlassPanel), findsWidgets);
      await tap(find.byTooltip('关闭回复'));
      expect(tester.getTopLeft(find.text('构建消息 2')), before);
      if (wide) {
        await tester.binding.handlePopRoute();
      } else {
        await tester.tap(find.byTooltip('返回会话'));
      }
      await tester.pumpAndSettle();
      await tester.tap(find.text('待回复').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      expect(find.byType(ConversationRow), findsWidgets);
      final start = tester.getCenter(find.text('巡检完成'));
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.text('巡检完成')).dx, lessThan(start.dx));
      expect(
        find.byType(ConversationRow),
        wide ? findsNWidgets(2) : findsNothing,
      );
      await tap(find.text('设置').last);
      expect(find.text('我的设备'), findsWidgets);
      await tap(find.text('待回复').last);
      expect(find.text('构建消息 1'), findsOneWidget);
      expect(find.text('构建消息 2'), findsNothing);
      expect(find.text('巡检完成'), findsOneWidget);
      final pendingRow = find.text('巡检完成');
      final pendingY = tester.getTopLeft(pendingRow).dy;
      await tester.tap(pendingRow);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final opening = tester.getTopLeft(find.byType(ReplyBar));
      await tester.pumpAndSettle();
      expect(find.byType(ReplyBar), findsOneWidget);
      expect(tester.getTopLeft(find.byType(ReplyBar)).dy, lessThan(opening.dy));
      expect(tester.getTopLeft(pendingRow.first).dy, closeTo(pendingY, 1));
      await tap(find.byTooltip('关闭回复'));
      await tap(find.text('会话').last);
      expect(find.byType(ConversationRow), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  }
}
