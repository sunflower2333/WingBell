import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wingbell/inbox.dart';
import 'package:wingbell/conversation.dart';
import 'package:wingbell/main.dart';
import 'package:wingbell/reply_bar.dart';
import 'package:flutter_miuix/miuix.dart' as mx;

class _LocalMail extends Inbox {
  _LocalMail() : super('local', Api(Uri.https('unit.invalid')), File('unused'));
  @override
  Future<void> writeCache(String encoded) async {}
  @override
  Future<void> sync() async {}
  void receive(Json item) {
    items.insert(0, item);
    notifyListeners();
  }
}

void main() {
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
    await tap(find.byTooltip('会话菜单'));
    expect(
      tester
          .widget<MenuItemButton>(find.widgetWithText(MenuItemButton, '全部已读'))
          .onPressed,
      isNull,
    );
    await tap(find.text('搜索'));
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
      expect(find.byType(mx.MiuixGlassNavigationBar), findsOneWidget);
      expect(find.byType(mx.MiuixGlassTopAppBar), findsOneWidget);
      expect(find.byType(Drawer), findsNothing);
      expect(find.byType(ConversationRow), findsNWidgets(2));
      await tester.longPress(find.text('巡检'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(mx.MiuixGlassTopAppBar), findsOneWidget);
      expect(find.byType(AppBar), findsNothing);
      await tap(find.text('构建任务').first);
      expect(find.byTooltip('取消全选'), findsOneWidget);
      await tap(find.byTooltip('删除所选会话'));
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
      expect(
        find.byType(mx.MiuixGlassNavigationBar),
        wide ? findsOneWidget : findsNothing,
      );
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
      await tap(find.text('巡检完成'));
      expect(find.byType(ReplyBar), findsOneWidget);
      await tap(find.byTooltip('关闭回复'));
      await tap(find.text('会话').last);
      expect(find.byType(ConversationRow), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  }
}
