import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wingbell/message_markdown.dart';

void main() {
  const launcher = MethodChannel('plugins.flutter.io/url_launcher');

  for (final brightness in Brightness.values) {
    testWidgets('Embedded raster stays local in $brightness', (tester) async {
      const png =
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
      Widget report(String message, String data) => MaterialApp(
        theme: ThemeData(brightness: brightness),
        home: Scaffold(body: MessageMarkdown(message, image: data)),
      );
      for (final body in ['报告\n\n![图表](cid:image)\n\n已完成', '报告']) {
        await tester.pumpWidget(report(body, png));
        await tester.pump();
        expect(find.byType(EmbeddedImage), findsOneWidget);
        expect(find.textContaining('点按加载图片'), findsNothing);
        expect(messagePreview(body), isNot(contains('cid:')));
      }
      await tester.pumpWidget(
        report('报告', 'https://invalid.example/image.png'),
      );
      await tester.pumpAndSettle();
      expect(find.text('内嵌图片不可用'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });
  }

  test('Inbox snippets collapse blank lines and preserve the bullet list', () {
    expect(
      messagePreview('构建完成\r\n  \n- 测试通过\n\n* 已交付\n'),
      '构建完成\n• 测试通过\n• 已交付',
    );
    expect(messagePreview(' -42.6% '), '-42.6%');
    expect(messagePreview('### **构建完成**\n\n> 已验证 `arm64`'), '构建完成\n已验证 arm64');
  });

  Widget page(String body, {Brightness brightness = Brightness.light}) {
    return MaterialApp(
      theme: ThemeData(
        colorSchemeSeed: Colors.deepPurple,
        brightness: brightness,
      ),
      themeAnimationDuration: Duration.zero,
      home: Scaffold(body: ListView(children: [MessageMarkdown(body)])),
    );
  }

  for (final mode in Brightness.values) {
    testWidgets('Quotes and links follow the $mode color scheme', (
      tester,
    ) async {
      await tester.pumpWidget(
        page('> 引用 **提示** 和 [文档](https://example.org)', brightness: mode),
      );
      final context = tester.element(find.byType(MessageMarkdown));
      final colors = Theme.of(context).colorScheme;
      final sheet = tester
          .widget<MarkdownBody>(find.byType(MarkdownBody))
          .styleSheet!;
      final quote = sheet.blockquoteDecoration! as BoxDecoration;
      expect(quote.color, colors.surfaceContainer);
      expect(sheet.blockquote!.color, colors.onSurface);
      expect(sheet.a!.color, colors.primary);
      expect(sheet.a!.decoration, TextDecoration.underline);
      final background = quote.color!.computeLuminance();
      for (final color in [sheet.blockquote!.color!, sheet.a!.color!]) {
        final pair = [background, color.computeLuminance()]..sort();
        expect(
          (pair.last + .05) / (pair.first + .05),
          greaterThanOrEqualTo(4.5),
        );
      }
      expect(find.byType(SelectionArea), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Tapping a link launches the full web address externally', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(launcher, (call) async {
      calls.add(call);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
    const url = 'https://example.org/view?a=b&n=3#part';
    await tester.pumpWidget(page('> [查看详情]($url)'));
    expect(calls, isEmpty);
    await tester.tap(find.text('查看详情', findRichText: true).first);
    await tester.pumpAndSettle();
    expect(calls.single.method, 'launch');
    expect(calls.single.arguments['url'], url);
    expect(calls.single.arguments['useWebView'], isFalse);
    expect(calls.single.arguments['useSafariVC'], isFalse);
  });

  testWidgets('Unsupported links and local images do not leave the app', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      launcher,
      (call) async => fail('Unexpected launch'),
    );
    addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
    await tester.pumpWidget(
      page('[打开](file:///etc/hosts)\n\n![附件](file:///tmp/sample.png)'),
    );
    expect(find.byType(Image), findsNothing);
    expect(find.textContaining('仅支持 HTTPS 图片'), findsOneWidget);
    await tester.tap(find.text('打开', findRichText: true).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('仅支持 HTTP 和 HTTPS'), findsOneWidget);
  });

  testWidgets('Missing browser offers to copy the web address', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(launcher, (call) async => false);
    addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
    await tester.pumpWidget(page('[文档](https://example.org)'));
    await tester.tap(find.text('文档', findRichText: true).first);
    await tester.pumpAndSettle();
    expect(find.text('复制链接'), findsOneWidget);
  });

  testWidgets('Images only load on request and offer a retry on failure', (
    tester,
  ) async {
    await tester.pumpWidget(
      page('![图片说明](https://example.invalid/test.png?key=secret)'),
    );
    expect(find.byType(Image), findsNothing);
    expect(find.textContaining('图片说明'), findsOneWidget);
    expect(find.textContaining('secret'), findsNothing);
    await tester.tap(find.textContaining('点按加载图片'));
    await tester.pumpAndSettle();
    expect(find.textContaining('加载失败，点按重试'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Duplicate images stay independent and changed URLs need a tap', (
    tester,
  ) async {
    const picture = '![图](https://example.org/image.png)';
    await tester.pumpWidget(page('$picture $picture'));
    expect(find.textContaining('点按加载图片'), findsNWidgets(2));
    await tester.tap(find.textContaining('点按加载图片').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('点按加载图片'), findsOneWidget);
    await tester.pumpWidget(page('![图](https://example.org/new.png) $picture'));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNothing);
    expect(find.textContaining('点按加载图片'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });
}
