import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wingbell/main.dart';
import 'package:wingbell/inbox.dart';
import 'package:wingbell/live.dart';
import 'package:wingbell/push.dart';

void main() {
  testWidgets(
    'Tapping a question opens a focused composer with a visible send action',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: QuestionPage(
            box: null,
            message: {'title': '构建演示', 'body': '要运行哪些测试？'},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).autofocus,
        isTrue,
      );
      await tester.tap(find.text('发送回复'));
      await tester.pumpAndSettle();
      expect(find.text('请先输入回复内容'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '测试通知');
      await tester.tap(find.text('发送回复'));
      await tester.pumpAndSettle();
      expect(find.text('已收到演示回复，未上传'), findsOneWidget);
    },
  );

  test(
    'Channel alone groups messages, newest first, with stable tie breaks',
    () {
      final groups = sessionGroups([
        {'channel': 'FA', 'id': 3, 'created': 20},
        {'channel': 'APK', 'id': 1, 'created': 10},
        {'channel': 'APK', 'id': 5, 'created': 20},
      ]);
      expect(groups.keys.toList(), ['APK', 'FA']);
      expect(groups['APK']!.map((e) => e['id']), [5, 1]);
      expect(groups['FA']!.length, 1);
    },
  );

  testWidgets('Switch sessions, search, delete and undo inside a session', (
    tester,
  ) async {
    final box = Inbox.preview();
    addTearDown(box.dispose);
    await tester.pumpWidget(MaterialApp(home: Mail(box: box, unlink: () {})));
    await tester.pumpAndSettle();
    expect(find.text('APK 构建'), findsOneWidget);
    expect(find.text('复核数据中'), findsNothing);
    await tester.tap(find.byTooltip('切换会话'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('FA 进度'));
    await tester.pumpAndSettle();
    expect(find.text('复核数据中'), findsOneWidget);
    expect(find.text('测试包已生成'), findsNothing);
    await tester.tap(find.byTooltip('搜索消息'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '数据中');
    await tester.pumpAndSettle();
    expect(find.text('已收到新数据'), findsNothing);
    expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);
    await tester.longPress(find.text('复核数据中'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 条'), findsOneWidget);
    await tester.tap(find.byTooltip('删除所选消息'));
    await tester.pumpAndSettle();
    expect(find.text('复核数据中'), findsNothing);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(find.text('复核数据中'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭搜索'));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('复核数据中'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('已收到新数据'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 条'), findsOneWidget);
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 3 条'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);
    await tester.longPress(find.text('复核数据中'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('删除所选消息'));
    await tester.pumpAndSettle();
    expect(find.text('复核数据中'), findsNothing);
    expect(box.items.length, 4);
    expect(box.items.every((m) => m['channel'] == 'APK 构建'), isTrue);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(box.items.length, 7);
    expect(find.text('复核数据中'), findsOneWidget);
  });

  test('Live updates replace one task without leaking private content', () {
    final m = {
      'id': 3,
      'title': 'secret title',
      'body': 'secret content',
      'display': 'live',
      'task_id': 'build/7',
      'progress': 24,
      'expires': 300,
    };
    final live = LiveBridge.payload('device', m, true, 100)!;
    expect(live.toString(), isNot(contains('secret')));
    expect(live['progress'], 24);
    final question = {
      ...m,
      'display': 'question',
      'choices': ['One', 'Two'],
    };
    expect(
      LiveBridge.payload('device', question, true, 100)!.containsKey('choices'),
      isFalse,
    );
    expect(LiveBridge.payload('device', question, false, 100)!['choices'], [
      'One',
      'Two',
    ]);
    expect(
      LiveBridge.payload(
        'device',
        {...m, 'display': 'alert'},
        false,
        100,
      )!['activeTask'],
      isTrue,
    );
    expect(
      LiveBridge.payload(
        'device',
        {...m, 'display': 'question'},
        true,
        100,
      )!['activeTask'],
      isTrue,
    );
    expect(
      LiveBridge.payload(
        'device',
        {...m, 'display': 'question', 'task_id': null},
        true,
        100,
      )!['activeTask'],
      isFalse,
    );
    expect(LiveBridge.payload('device', m, false, 300), isNull);
    expect(
      LiveBridge.payload(
        'device',
        {...m, 'display': 'done', 'id': 4},
        false,
        200,
      )!['tag'],
      live['tag'],
    );
    expect(
      LiveBridge.tag('device', {...m, 'channel': 'other'}),
      isNot(live['tag']),
    );
    expect(LiveBridge.payload('device', {'id': 1}, false, 100), isNull);
  });

  testWidgets('A new installation offers both pairing methods', (tester) async {
    await tester.pumpWidget(const WingBell());
    expect(find.text('WingBell'), findsOneWidget);
    expect(find.text('扫描配对二维码'), findsOneWidget);
    expect(find.text('一次性配对码'), findsOneWidget);
  });
  test('Reject non-HTTPS origins, user info, paths and queries', () {
    expect(serverUri('https://push.example.com/').host, 'push.example.com');
    for (final v in [
      'http://example.org',
      'https://foo@bar',
      'https://example.org/mcp',
      'https://x?t=1',
    ]) {
      expect(() => serverUri(v), throwsFormatException);
    }
  });
  test('Map sub-brands and leave other devices eligible for FCM', () {
    expect(vendor('Redmi'), 'xiaomi');
    expect(vendor('OnePlus'), 'oppo');
    expect(vendor('iQOO'), 'vivo');
    expect(vendor('Honor'), 'honor');
    expect(vendor('HUAWEI'), 'huawei');
    expect(vendor('Google'), '');
  });
}
