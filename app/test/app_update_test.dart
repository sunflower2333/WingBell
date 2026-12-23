import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:wingbell/app_update.dart';
import 'package:wingbell/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  void install(String version) {
    PackageInfo.setMockInitialValues(
      appName: '羽铃',
      packageName: 'life.kancy.wingbell',
      version: version,
      buildNumber: '3',
      buildSignature: '',
    );
  }

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    install('0.1.1');
  });

  test('Only accept stable releases from the project, compare numerically', () {
    expect(releaseVersion('$projectUrl/releases/tag/v0.10.3'), '0.10.3');
    for (final location in [
      null,
      'https://unrelated.invalid/releases/tag/v0.2.1',
      '$projectUrl/releases/tag/v0.2.1-rc1',
      '$projectUrl/releases/tag/v0.2.1?download=1',
    ]) {
      expect(() => releaseVersion(location), throwsFormatException);
    }
    expect(isNewerVersion('0.10.0', '0.9.99'), isTrue);
    expect(isNewerVersion('1.0.0', '0.9.99'), isTrue);
    expect(isNewerVersion('0.1.1', '0.1.1'), isFalse);
    expect(isNewerVersion('0.1.1', '0.1.2'), isFalse);
  });

  test('Android browser downloads use the correct lowercase, pinned APK', () {
    const root = '$projectUrl/releases/download/v0.2.1';
    String url(List<String>? abis) =>
        releaseLink('0.2.1', androidAbis: abis).toString();
    expect(url(['arm64-v8a', 'armeabi-v7a']), '$root/wingbell_arm64.apk');
    expect(url(['x86_64', 'arm64-v8a']), '$root/wingbell_x86-64.apk');
    expect(url([]), '$root/wingbell_generic.apk');
    for (final abis in [
      null,
      ['armeabi-v7a'],
      ['riscv64'],
    ]) {
      expect(url(abis), '$projectUrl/releases/tag/v0.2.1');
    }
    expect(() => releaseLink('bad/path'), throwsFormatException);
  });

  test(
    'One automatic request per local date, even after restart or upgrade',
    () async {
      var day = DateTime(2026, 12, 23, 23, 59);
      var count = 0;
      AppUpdates launch() => AppUpdates(
        now: () => day,
        fetch: () async {
          count++;
          return '0.1.2';
        },
      );
      final first = launch();
      await Future.wait([first.check(), first.check()]);
      await first.check();
      expect(first.available, isTrue);
      first.dispose();
      final second = launch();
      await second.check();
      expect(second.available, isTrue);
      expect(count, 1);
      second.dispose();
      install('0.1.2');
      final upgraded = launch();
      await upgraded.check();
      expect(upgraded.available, isFalse);
      expect(count, 1);
      day = day.add(const Duration(minutes: 1));
      await upgraded.check();
      expect(count, 2);
      upgraded.dispose();
    },
  );

  test(
    'A failed check does not loop, manual retry works and preserves known updates',
    () async {
      var requests = 0;
      final updates = AppUpdates(
        fetch: () async {
          if (++requests != 2) throw TimeoutException('offline');
          return '0.2.0';
        },
      );
      await updates.check();
      await updates.check();
      expect(updates.failed, isTrue);
      expect(requests, 1);
      await updates.check(manual: true);
      expect(updates.failed, isFalse);
      expect(updates.available, isTrue);
      await updates.check(manual: true);
      expect(updates.failed, isTrue);
      expect(updates.available, isTrue);
      updates.dispose();
    },
  );

  testWidgets('Settings and About guide the user to an update before pairing', (
    tester,
  ) async {
    var requests = 0;
    final updates = AppUpdates(
      fetch: () async {
        requests++;
        return '0.1.2';
      },
    );
    await tester.pumpWidget(WingBell(updates: updates));
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Badge>(
            find
                .ancestor(
                  of: find.byIcon(Icons.tune_rounded),
                  matching: find.byType(Badge),
                )
                .first,
          )
          .isLabelVisible,
      isTrue,
    );
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('关于'));
    expect(find.text('有新版本'), findsOneWidget);
    await tester.tap(find.text('关于'));
    await tester.pumpAndSettle();
    expect(find.text('下载更新'), findsOneWidget);
    expect(find.text('当前 0.1.1 · 最新 0.1.2'), findsOneWidget);
    expect(requests, 1);
  });
}
