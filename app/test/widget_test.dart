import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:wingbell/about.dart';
import 'package:wingbell/chat_composer.dart';
import 'package:wingbell/device_manager.dart';
import 'package:wingbell/user_manager.dart';
import 'package:wingbell/feather_bell.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:wingbell/main.dart';
import 'package:wingbell/conversation.dart';
import 'package:wingbell/reply_bar.dart';
import 'package:wingbell/inbox.dart';
import 'package:wingbell/live.dart';
import 'package:wingbell/push.dart';

class _Api extends Api {
  _Api() : super(Uri.https('unit.invalid'));
  Json? sent;
  Completer<void>? replyGate;
  final devices = <Json>[];
  final groups = <Json>[];
  bool supportsGroups = true;
  final calls = <String>[];

  @override
  Future<dynamic> call(String method, String path, [Json? body]) async {
    calls.add('$method $path');
    if (path == '/v1/peer-groups' || path == '/v1/peer-groups/g1') {
      if (!supportsGroups) throw ApiError(404);
      if (method == 'GET') return List<Json>.of(groups);
      groups.clear();
      if (method == 'DELETE') return null;
      groups.add({
        'id': 'g1',
        'name': body!['name'],
        'created': now,
        'members': [
          for (final id in body['message_ids'])
            {'message_id': id, 'channel': 'Session $id', 'ref': 'ref-$id'},
        ],
      });
      return groups.single;
    }
    if (method == 'GET' &&
        (path == '/v1/me/devices' || path == '/v1/admin/users/user/devices')) {
      return List<Json>.of(devices);
    }
    if (method == 'DELETE' && path == '/v1/me/devices/0123456789abcdef') {
      devices.removeWhere((d) => d['id'] == '0123456789abcdef');
      return null;
    }
    if (method == 'POST' &&
        path ==
            '/v1/admin/users/user/devices/0123456789abcdef/replacement-code') {
      return {
        'id': 'replacement',
        'code': 'fedcba9876543210fedcba9876543210',
        'expires': now + 600,
        'replaces_device': '0123456789abcdef',
      };
    }
    if (method == 'DELETE' && path == '/v1/device') throw ApiError(401);
    if (method != 'POST' || path != '/v1/reply') throw StateError(path);
    sent = body;
    await replyGate?.future;
    return null;
  }
}

class _Inbox extends Inbox {
  _Inbox() : super('device', _Api(), File('unused'));
  Json? cache;

  @override
  Future<void> writeCache(String encoded) async {
    cache = jsonDecode(encoded);
  }
}

class _RefreshInbox extends _Inbox {
  int refreshes = 0;
  Completer<bool>? gate;
  @override
  Future<bool> sync() async {
    refreshes++;
    if (gate != null) return gate!.future;
    return true;
  }
}

class _MemberInbox extends _Inbox {
  final keys = <Json>[];
  @override
  Future<dynamic> manageKeys(
    String method, {
    String? name,
    String? keyId,
  }) async {
    if (method == 'GET') return List<Json>.of(keys);
    if (method == 'POST') {
      keys.add({
        'name': name,
        'id': '1234567890abcdef',
        'created': 1234567890,
        'legacy': false,
      });
      return {'key': 'once-only-secret'};
    }
    if (method == 'DELETE') keys.removeWhere((k) => k['id'] == keyId);
  }
}

class _AdminInbox extends _MemberInbox {
  var requests = 0;
  @override
  Future<Json> serverUpdate({bool check = false, String? install}) async {
    if (check) {
      return {'state': 'available', 'current': 'v0.1.0', 'latest': 'v0.2.0'};
    }
    if (install != null) {
      expect(install, 'v0.2.0');
      requests++;
      return {'state': 'downloading', 'current': 'v0.1.0', 'latest': 'v0.2.0'};
    }
    return {'state': 'idle', 'current': 'v0.2.0'};
  }

  @override
  bool get admin => true;
  final users = <Json>[];
  final invites = <Json>[];
  @override
  Future<dynamic> manageUsers(
    String method, {
    String? name,
    String? userId,
    bool codes = false,
    String? codeId,
  }) async {
    if (method == 'GET') return List<Json>.of(codes ? invites : users);
    if (method == 'POST') {
      if (codes) {
        final invite = {
          'id': 'one',
          'code': '0123456789abcdef0123456789abcdef',
          'expires': now + 600,
        };
        invites.add(invite);
        return invite;
      }
      final user = {'name': name, 'id': 'user', 'devices': 0, 'codes': 0};
      users.add(user);
      return user;
    }
    if (method == 'DELETE') (codes ? invites : users).clear();
  }
}

void main() {
  testWidgets(
    'Create, open, rename and dissolve a chat from selected sessions',
    (tester) async {
      final box = _Inbox();
      final api = box.api as _Api;
      for (final id in [1, 2, 3]) {
        box.items.add({
          'id': id,
          'title': 'Message $id',
          'channel': 'Session $id',
          'body': 'Ready',
          'created': now - id,
          'expires': now + 100,
          'avatar_ref': 'ref-$id',
        });
      }
      await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
      await tester.pumpAndSettle();
      Future<void> tap(Finder item) async {
        await tester.ensureVisible(item.last);
        await tester.tap(item.last);
        await tester.pumpAndSettle();
      }

      await tester.longPress(find.text('Session 1'));
      await tester.pumpAndSettle();
      await tap(find.text('Session 2'));
      await tap(find.byTooltip('所选会话菜单'));
      await tap(find.text('创建群聊'));
      expect(find.text('群成员 · 已选 2'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), ' Build ');
      await tester.pumpAndSettle();
      await tap(find.text('创建'));
      expect(
        api.groups.single['members'].map((m) => m['message_id']),
        unorderedEquals([1, 2]),
      );
      expect(find.text('Build'), findsWidgets);
      expect(find.text('群聊已创建'), findsOneWidget);
      await tap(find.byTooltip('会话菜单'));
      await tap(find.text('管理群聊'));
      await tester.enterText(find.byType(TextFormField), 'Review');
      await tap(find.text('Session 3'));
      await tap(find.text('保存'));
      expect(api.groups.single['members'], hasLength(3));
      expect(find.text('Review'), findsWidgets);
      await tap(find.byTooltip('会话菜单'));
      await tap(find.text('管理群聊'));
      await tap(find.text('解散群聊'));
      await tap(find.text('确认解散'));
      expect(api.groups, isEmpty);
      expect(find.text('Session 1'), findsOneWidget);
      expect(
        api.calls,
        containsAllInOrder([
          'POST /v1/peer-groups',
          'PUT /v1/peer-groups/g1',
          'DELETE /v1/peer-groups/g1',
        ]),
      );
    },
  );

  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Retiring a replaced pairing cannot overwrite the new session',
    () async {
      FlutterSecureStorage.setMockInitialValues({'session': 'new-session'});
      final old = _Inbox();
      addTearDown(old.dispose);
      await old.unlink(replaced: true);
      expect(old.paired, isFalse);
      expect(await storage.read(key: 'session'), 'new-session');
    },
  );

  testWidgets('Members can identify, label and revoke their other devices', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final box = _MemberInbox();
    addTearDown(box.dispose);
    final api = box.api as _Api;
    api.devices.addAll([
      {'id': box.id, 'created_at': now},
      {'id': '0123456789abcdef', 'created_at': 0},
    ]);
    await tester.pumpWidget(MaterialApp(home: MyDevices(box: box)));
    await tester.pumpAndSettle();
    expect(find.text('已配对设备（2 台）'), findsOneWidget);
    expect(find.text('本机'), findsOneWidget);
    expect(find.text('配对时间未知'), findsOneWidget);
    expect(api.calls, ['GET /v1/me/devices']);
    await expectLater(
      box.listDevices(userId: 'user'),
      throwsA(isA<ApiError>()),
    );
    await expectLater(box.revokeDevice(box.id), throwsA(isA<ApiError>()));
    await tester.tap(find.byTooltip('管理设备 device'));
    await tester.pumpAndSettle();
    expect(find.text('移除设备'), findsNothing);
    await tester.tap(find.text('编辑备注'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '常用设备');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('刷新设备'));
    await tester.pumpAndSettle();
    expect(find.text('常用设备'), findsOneWidget);
    expect(find.text('device'), findsOneWidget);
    expect(api.calls, ['GET /v1/me/devices', 'GET /v1/me/devices']);
    for (final confirm in [false, true]) {
      await tester.tap(find.byTooltip('管理设备 0123456789abcdef'));
      await tester.pumpAndSettle();
      expect(find.text('替换设备'), findsNothing);
      await tester.tap(find.text('移除设备'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(confirm ? '确认移除' : '取消'));
      await tester.pumpAndSettle();
      expect(find.text('已配对设备（${confirm ? 1 : 2} 台）'), findsOneWidget);
    }
    expect(api.calls.where((call) => call.startsWith('DELETE')), [
      'DELETE /v1/me/devices/0123456789abcdef',
    ]);
  });

  testWidgets(
    'Admin issues a targeted replacement and sees the new pairing after redemption',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      final box = _AdminInbox();
      addTearDown(box.dispose);
      box.users.add({'name': '小林', 'id': 'user', 'devices': 1, 'codes': 0});
      final api = box.api as _Api;
      api.devices.add({'id': '0123456789abcdef', 'created_at': now});
      await tester.pumpWidget(MaterialApp(home: UserManager(box: box)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('小林'));
      await tester.pumpAndSettle();
      expect(find.text('已配对设备（1 台）'), findsOneWidget);
      await tester.tap(find.byTooltip('管理设备 0123456789abcdef'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('替换设备'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('生成替换码'));
      await tester.pumpAndSettle();
      expect(find.text('替换设备 · 0123456789abcdef'), findsOneWidget);
      expect(find.text('fedcba9876543210fedcba9876543210'), findsOneWidget);
      api.devices.single['id'] = 'fedcba9876543210';
      await tester.pump(const Duration(seconds: 11));
      await tester.pumpAndSettle();
      expect(find.text('fedcba9876543210'), findsOneWidget);
      expect(find.text('已配对设备（1 台）'), findsOneWidget);
      expect(find.text('替换设备 · 0123456789abcdef'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
    },
  );
  test(
    'Unpair and restart preserve history without device credentials',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final dir = await Directory.systemTemp.createTemp('wingbell-history');
      addTearDown(() => dir.delete(recursive: true));
      final box = await Inbox.fromSession({
        'id': '0123456789abcdef',
        'token': 'test-device-token',
        'url': 'https://unit.invalid',
        'admin': true,
      }, directory: dir);
      addTearDown(box.dispose);
      expect(box.admin, isTrue);
      box.items.add({'id': 1, 'expires': now - 10, 'body': 'saved'});
      await box.unlink(localOnly: true);
      final session = jsonDecode((await storage.read(key: 'session'))!) as Json;
      expect(session.containsKey('token'), isFalse);
      expect(session.containsKey('admin'), isFalse);
      final old = await Inbox.fromSession(session, directory: dir);
      addTearDown(old.dispose);
      expect(old.connectedDevice, isFalse);
      expect(old.admin, isFalse);
      expect(old.items.single['body'], 'saved');
      await old.removeLocal({1});
      expect(old.items, isEmpty);
    },
  );
  testWidgets(
    'Users manage their keys and only administrators manage users and updates',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1950);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final ordinary = _MemberInbox();
      final admin = _AdminInbox();
      addTearDown(ordinary.dispose);
      addTearDown(admin.dispose);
      Future<void> showSettings(Inbox b) async {
        await tester.pumpWidget(
          MaterialApp(
            key: ObjectKey(b),
            home: Mail(box: b),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('用户管理'), findsNothing);
        await tester.tap(find.text('设置').last);
        await tester.pumpAndSettle();
      }

      await showSettings(ordinary);
      expect(find.text('我的设备'), findsOneWidget);
      await tester.tap(find.text('重新配对'));
      await tester.pumpAndSettle();
      expect(find.text('扫描配对二维码'), findsOneWidget);
      expect(find.text('重新配对？'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(ordinary.paired, isTrue);
      expect(find.text('后端更新'), findsNothing);
      await expectLater(ordinary.serverUpdate(), throwsA(isA<ApiError>()));
      expect(find.text('用户管理'), findsNothing);
      await expectLater(ordinary.manageUsers('GET'), throwsA(isA<ApiError>()));
      await tester.tap(find.text('MCP 密钥管理'));
      await tester.pumpAndSettle();
      expect(find.text('创建密钥'), findsOneWidget);
      expect(find.text('添加配对码'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await showSettings(admin);
      await tester.ensureVisible(find.text('后端更新'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('后端更新'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('更新到 v0.2.0'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text('更新完成，服务已重新连接。'), findsOneWidget);
      expect(admin.requests, 1);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('MCP 密钥管理'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('MCP 密钥管理'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('创建密钥'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Laptop');
      await tester.pumpAndSettle();
      await tester.tap(find.text('创建'));
      await tester.pumpAndSettle();
      expect(find.text('once-only-secret'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(find.text('once-only-secret'), findsNothing);
      expect(find.text('Laptop'), findsOneWidget);
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认撤销'));
      await tester.pumpAndSettle();
      expect(find.text('暂无可用密钥'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('用户管理'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('用户管理'));
      await tester.pumpAndSettle();
      expect(find.text('创建密钥'), findsNothing);
      await tester.tap(find.text('创建用户'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '小林');
      await tester.pumpAndSettle();
      await tester.tap(find.text('创建'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加配对码'));
      await tester.pumpAndSettle();
      const code = '0123456789abcdef0123456789abcdef';
      expect(find.text(code), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('小林'));
      await tester.pumpAndSettle();
      expect(find.text(code), findsOneWidget);
      await tester.ensureVisible(find.text('撤销此配对码'));
      await tester.tap(find.text('撤销此配对码'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认撤销'));
      await tester.pumpAndSettle();
      expect(find.text(code), findsNothing);
      await tester.tap(find.text('删除用户'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认删除'));
      await tester.pumpAndSettle();
      expect(find.text('小林'), findsNothing);
    },
  );

  testWidgets(
    'Tapping a question opens an inline composer with a visible send action',
    (tester) async {
      final box = _Inbox();
      addTearDown(box.dispose);
      final question = <String, dynamic>{
        'id': 1,
        'title': 'Title',
        'body': 'Continue?',
        'channel': 'QA',
        'display': 'question',
        'created': now,
        'expires': now + 1200,
        'read': true,
        'choices': ['Yes', 'No'],
      };
      box.items.add(question);
      await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('QA'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue?'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('返回会话'), findsOneWidget);
      expect(find.byType(ReplyBar), findsOneWidget);
      tester.view.viewInsets = const FakeViewPadding(bottom: 1250);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byTooltip('发送回复').hitTestable(), findsOneWidget);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).autofocus,
        isFalse,
      );
      expect(
        tester
            .widget<IconButton>(
              find.widgetWithIcon(IconButton, Icons.send_rounded),
            )
            .onPressed,
        isNull,
      );
      ChoiceChip choice(String label) =>
          tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, label));
      final api = box.api as _Api;
      await tester.tap(find.text('No'));
      await tester.pumpAndSettle();
      expect(choice('No').selected, isTrue);
      await tester.tap(find.text('Yes'));
      await tester.pumpAndSettle();
      expect(choice('Yes').selected, isTrue);
      expect(choice('No').selected, isFalse);
      expect(api.sent, isNull);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Yes',
      );
      await tester.enterText(find.byType(TextField), '测试通知');
      await tester.pumpAndSettle();
      expect(choice('Yes').selected, isFalse);
      api.replyGate = Completer<void>();
      final send = find.byTooltip('发送回复');
      final center = tester.getCenter(send);
      final gesture = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 120));
      final scale = find.descendant(
        of: send,
        matching: find.byType(AnimatedScale),
      );
      expect(tester.widget<AnimatedScale>(scale).scale, lessThan(1));
      expect(tester.getCenter(send), center);
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 210));
      expect(find.byTooltip('正在发送'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.tapAt(center);
      expect(api.calls.where((c) => c == 'POST /v1/reply'), hasLength(1));
      api.replyGate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('已回复'), findsOneWidget);
      expect(find.byType(ReplyBar), findsNothing);
      expect((box.api as _Api).sent, {'id': 1, 'text': '测试通知'});
      expect(box.cache!['items'].single['answered'], isTrue);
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
      expect(groups.values.map((rows) => channelOf(rows.first)), ['APK', 'FA']);
      expect(groups.values.first.map((e) => e['id']), [5, 1]);
      expect(groups.values.last.length, 1);
    },
  );

  test(
    'Peer threads group both directions separately from same-name channels',
    () {
      const base = {'channel': 'Builder ↔ Reviewer', 'created': 10};
      final groups = sessionGroups([
        {...base, 'id': 1, 'peer_thread': 'one', 'title': 'Builder → Reviewer'},
        {...base, 'id': 2, 'peer_thread': 'one', 'title': 'Reviewer → Builder'},
        {...base, 'id': 3, 'peer_thread': 'two'},
        {...base, 'id': 4},
      ]);
      expect(groups, hasLength(3));
      expect(groups.values.last.map((row) => row['id']), [2, 1]);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'Chat bubbles distinguish read and unread messages in $brightness',
      (tester) async {
        final box = _Inbox();
        addTearDown(box.dispose);
        for (final id in [1, 2]) {
          box.items.add({
            'id': id,
            'created': now - 60 * id,
            'expires': now + 3600,
            'channel': 'Build',
            'title': 'Build $id',
            'body': 'Report $id\n\n- First result\n- Second result',
            'read': id == 1,
          });
        }
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Mail(box: box),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Build'));
        await tester.pumpAndSettle();
        expect(find.byType(Drawer), findsNothing);
        expect(find.byIcon(Icons.circle), findsOneWidget);
        for (final number in [1, 2]) {
          final card = tester.widget<Material>(
            find
                .ancestor(
                  of: find.text('Build $number'),
                  matching: find.byType(Material),
                )
                .first,
          );
          expect(card.color, isNotNull);
          expect(card.shape, isA<RoundedRectangleBorder>());
        }
        final snippet = tester.widget<Text>(find.textContaining('Report 1'));
        expect(snippet.maxLines, 5);
        expect(snippet.data, 'Report 1\n• First result\n• Second result');
        expect(box.items.first['body'], contains('\n\n- First result'));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Mark all read batches only the open conversation and leaves questions pending',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1080, 740);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final box = _RefreshInbox();
      addTearDown(box.dispose);
      for (var i = 1; i <= 4; i++) {
        box.items.add({
          'id': i,
          'created': now - i,
          'expires': now + 3600,
          'channel': i == 4 ? 'Other' : 'Build',
          'title': 'Message $i',
          'body': 'Summary',
          'read': i == 3,
          if (i == 1) 'display': 'question',
        });
      }
      await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Build'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('会话菜单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部已读'));
      await tester.pumpAndSettle();
      expect(box.items.map((m) => m['read']), [true, true, true, false]);
      expect(box.items.first['answered'], isNot(true));
      expect(box.refreshes, 1);
      expect(box.cache!['pending'], {'1': 'read', '2': 'read'});
      expect(tester.takeException(), isNull);
    },
  );

  for (final size in [const Size(360, 800), const Size(1080, 740)]) {
    testWidgets('Mark selected conversations read from the list at $size', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final box = _RefreshInbox();
      addTearDown(box.dispose);
      for (var i = 1; i <= 5; i++) {
        box.items.add({
          'id': i,
          'created': now - i,
          'expires': now + 3600,
          'channel': i == 4 ? 'Team' : 'Build',
          if (i == 4) 'peer_thread': 'team',
          if (i != 4) 'avatar_ref': i == 5 ? 'other' : 'builder',
          'title': 'Message $i',
          'body': 'Summary',
          'read': i == 3,
          if (i == 1) 'display': 'question',
        });
      }
      await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
      await tester.pumpAndSettle();
      Future<void> tap(Finder target) async {
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      final menu = find.byTooltip('所选会话菜单');
      final builder = find.byKey(const ValueKey('ref/builder'));
      final other = find.byKey(const ValueKey('ref/other'));
      await tester.longPress(builder);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.more_vert_rounded), findsOneWidget);
      expect(find.byTooltip('全选'), findsNothing);
      await tap(find.text('Team'));
      await tap(menu);
      expect(find.text('创建群聊'), findsNothing);
      await tap(find.text('标为已读'));
      expect(menu, findsNothing);
      expect(find.byType(ConversationRow), findsNWidgets(3));
      expect(tester.widget<ConversationRow>(builder).unread, 0);
      expect(tester.widget<ConversationRow>(other).unread, 1);
      expect(box.items.map((m) => m['read']), [true, true, true, true, false]);
      expect(box.items.first['answered'], isNot(true));
      expect(box.cache!['pending'], {'1': 'read', '2': 'read', '4': 'read'});
      expect(box.refreshes, 1);

      await tester.longPress(builder);
      await tester.pumpAndSettle();
      await tap(menu);
      expect(find.text('创建群聊'), findsOneWidget);
      expect(
        tester
            .widget<MenuItemButton>(find.widgetWithText(MenuItemButton, '标为已读'))
            .onPressed,
        isNull,
      );
      await tap(find.text('全选'));
      await tap(menu);
      await tap(find.text('取消全选'));
      expect(menu, findsNothing);
      await tester.longPress(other);
      await tester.pumpAndSettle();
      await tap(menu);
      await tap(find.text('标为已读'));
      expect(box.items.every((m) => m['read'] == true), isTrue);
      expect(box.refreshes, 2);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Switch sessions, search, delete and undo inside a session', (
    tester,
  ) async {
    final box = _Inbox();
    for (var i = 0; i < 7; i++) {
      box.items.add({
        'id': 7 - i,
        'created': now - 60 * i,
        'expires': now + 3600,
        'channel': i.isEven ? 'Session A' : 'Session B',
        'title': 'Message $i',
        'body': 'Body',
        'priority': 'normal',
        'read': true,
      });
    }
    addTearDown(box.dispose);
    await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
    await tester.pumpAndSettle();
    expect(find.text('Session A'), findsOneWidget);
    expect(find.text('Message 1'), findsNothing);

    await tester.tap(find.text('Session B'));
    await tester.pumpAndSettle();
    expect(find.text('Message 1'), findsOneWidget);
    expect(find.text('Message 0'), findsNothing);
    await tester.tap(find.byTooltip('会话菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('搜索'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'age 1');
    await tester.pumpAndSettle();
    expect(find.text('Message 3'), findsNothing);
    expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);
    await tester.longPress(find.text('Message 1'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 条'), findsWidgets);
    await tester.tap(find.byTooltip('删除所选消息'));
    await tester.pumpAndSettle();
    expect(find.text('Message 1'), findsNothing);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(find.text('Message 1'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭搜索'));
    await tester.pumpAndSettle();
    await tester.longPress(find.text('Message 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Message 3'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 条'), findsWidgets);
    await tester.tap(find.byTooltip('全选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 3 条'), findsWidgets);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.delete_outline_rounded), findsNothing);
    await tester.longPress(find.text('Message 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('全选'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('删除所选消息'));
    await tester.pumpAndSettle();
    expect(find.text('Message 1'), findsNothing);
    expect(box.items.length, 4);
    expect(box.items.every((m) => m['channel'] == 'Session A'), isTrue);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(box.items.length, 7);
    expect(find.text('Message 1'), findsOneWidget);
  });

  testWidgets('Long press a session to cancel, remove, switch and undo', (
    tester,
  ) async {
    final box = _Inbox();
    addTearDown(box.dispose);
    for (var id = 3; id > 0; id--) {
      box.items.add({
        'id': id,
        'created': now + id,
        'expires': now + 3600,
        'channel': id == 1 ? 'Other' : 'Current',
        'title': 'Row $id',
        'body': 'Body',
        'priority': 'normal',
        'read': true,
      });
    }
    await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
    await tester.pumpAndSettle();

    Future<void> selectConversation(String name) async {
      await tester.longPress(find.text(name));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(AppBar), findsNothing);
      expect(find.byTooltip('所选会话菜单'), findsOneWidget);
      expect(find.text('删除'), findsNothing);
    }

    Future<void> requestDeletion() async {
      await tester.tap(find.byTooltip('所选会话菜单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
    }

    Future<void> confirm(String action) async {
      await requestDeletion();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
    }

    await selectConversation('Current');
    await confirm('取消');
    expect(box.items, hasLength(3));
    await confirm('删除会话');
    expect(box.items.single['channel'], 'Other');
    expect(box.cache!['items'], hasLength(1));
    expect(find.text('Other'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('已删除 1 个会话'), findsOneWidget);
    expect(
      tester.getBottomLeft(find.text('撤销')).dy,
      lessThan(tester.getTopLeft(find.text('Other')).dy),
    );
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(find.text('Current'), findsOneWidget);
    expect(box.items, hasLength(3));
    await selectConversation('Other');
    await tester.tap(find.text('Current'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 个会话'), findsWidgets);
    await confirm('删除会话');
    expect(box.items, isEmpty);
    expect(box.cache!['items'], isEmpty);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(box.items, hasLength(3));
    await selectConversation('Current');
    await requestDeletion();
    box.items.insert(0, {
      ...box.items.first,
      'id': 4,
      'channel': 'Current',
      'title': 'New message',
    });
    await tester.tap(find.text('删除会话'));
    await tester.pumpAndSettle();
    expect(box.items.map((m) => m['id']), unorderedEquals([4, 1]));
    await tester.drag(find.text('已删除 1 个会话'), const Offset(240, 0));
    await tester.pumpAndSettle();
    expect(find.text('撤销'), findsNothing);
    expect(box.items.map((m) => m['id']), unorderedEquals([4, 1]));
    await selectConversation('Other');
    await confirm('删除会话');
    final position = tester.getCenter(find.text('Current'));
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('撤销'), findsNothing);
    expect(tester.getCenter(find.text('Current')), position);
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

  testWidgets('About shows the installed version and licenses before pairing', (
    tester,
  ) async {
    PackageInfo.setMockInitialValues(
      appName: '羽铃',
      packageName: 'life.kancy.wingbell',
      version: '1.2.3',
      buildNumber: '47',
      buildSignature: '',
    );
    await tester.pumpWidget(const WingBell());
    await tester.pumpAndSettle();

    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('设备配对'), findsOneWidget);
    expect(find.text('MCP 密钥管理'), findsNothing);
    await tester.ensureVisible(find.text('关于'));
    await tester.tap(find.text('关于'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining(RegExp(r'^1\.2\.3-([a-f0-9]{7,}(-dirty)?|local)$')),
      findsOneWidget,
    );
    expect(find.textContaining('构建'), findsNothing);
    expect(find.text('检查更新'), findsOneWidget);
    expect(find.text('项目地址'), findsOneWidget);
    expect(find.text(projectUrl), findsNothing);
    expect(find.byType(FeatherBell), findsOneWidget);
    expect(find.text('Powered by Flutter'), findsOneWidget);
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.ensureVisible(find.text('项目地址'));
    await tester.longPress(find.text('项目地址'));
    await tester.pumpAndSettle();
    expect(copied, projectUrl);
    expect(find.text('链接已复制'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    LicenseRegistry.addLicense(() async* {
      yield const LicenseEntryWithLineBreaks(['AAA Test'], 'License text');
    });
    await tester.ensureVisible(find.text('开源许可'));
    await tester.tap(find.text('开源许可'));
    await tester.pumpAndSettle();
    expect(find.text('羽铃'), findsNothing);
    expect(find.textContaining('版本'), findsNothing);
    expect(find.text('Powered by Flutter'), findsNothing);
    expect(find.text('AAA Test'), findsOneWidget);
    await tester.tap(find.text('AAA Test'));
    await tester.pumpAndSettle();
    expect(find.text('License text'), findsOneWidget);
  });

  testWidgets('Battery reminder opens app details only on explicit consent', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    const permissions = MethodChannel(
      'flutter.baseflow.com/permissions/methods',
    );
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(permissions, (call) async {
      calls.add(call.method);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(permissions, null));

    await tester.pumpWidget(const WingBell(showSetup: true));
    await tester.pumpAndSettle();
    expect(find.text('避免错过消息'), findsOneWidget);
    expect(calls, isEmpty);
    await tester.tap(find.text('去设置'));
    await tester.pumpAndSettle();
    expect(calls, ['openAppSettings']);
    expect(find.text('配对设备'), findsOneWidget);

    // A fresh launch before pairing must not repeat the reminder.
    await tester.pumpWidget(const SizedBox.shrink());
    expect(await needsSetup(null), isTrue);
    await tester.pumpWidget(const WingBell(showSetup: true));
    await tester.pumpAndSettle();
    expect(find.text('避免错过消息'), findsNothing);
    expect(find.text('跳过'), findsOneWidget);
  });

  testWidgets(
    'iOS setup skips the Android battery reminder',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      await tester.pumpWidget(const WingBell(showSetup: true));
      await tester.pumpAndSettle();
      expect(find.text('避免错过消息'), findsNothing);
      expect(find.text('配对设备'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets('First launch can skip pairing once and return from Settings', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final archive = Inbox.empty();
    addTearDown(archive.dispose);
    expect(await needsSetup(archive), isFalse);
    expect(await needsSetup(null), isTrue);
    await tester.pumpWidget(const WingBell(showSetup: true));
    await tester.pumpAndSettle();
    await tester.tap(find.text('暂不设置'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(const WingBell(showSetup: true));
    await tester.pumpAndSettle();
    expect(find.text('避免错过消息'), findsNothing);
    expect(find.text('配对设备'), findsOneWidget);
    expect(find.byType(FeatherBell), findsOneWidget);
    expect(find.text('会话'), findsNothing);
    await tester.tap(find.text('跳过'));
    await tester.pumpAndSettle();
    expect(find.text('会话'), findsWidgets);
    expect(await needsSetup(null), isFalse);

    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('配对设备'));
    await tester.pumpAndSettle();
    expect(find.text('连接服务器'), findsOneWidget);
    expect(find.text('跳过'), findsNothing);
    expect(find.byType(FeatherBell), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('配对设备'), findsOneWidget);
  });

  testWidgets('Empty paired inbox can pull to refresh while offline', (
    tester,
  ) async {
    final box = _RefreshInbox();
    addTearDown(box.dispose);
    await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.inbox_outlined), findsOneWidget);
    expect(find.text('暂无会话'), findsOneWidget);
    expect(find.text('下拉刷新'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    await tester.drag(find.text('暂无会话'), const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(box.refreshes, 1);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('Pull up at the latest message to refresh on $platform', (
      tester,
    ) async {
      final box = _RefreshInbox()..gate = Completer<bool>();
      addTearDown(box.dispose);
      box.items.add({
        'id': 1,
        'channel': 'Build',
        'title': 'Ready',
        'body': 'The build passed.',
        'created': now,
        'expires': now + 600,
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: Mail(box: box),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Build'));
      await tester.pumpAndSettle();
      final latest = find.text('Ready');
      final position = tester.getCenter(latest);
      Future<void> settleSpring() => tester.pumpAndSettle(
        const Duration(milliseconds: 50),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 4),
      );
      final card = find
          .ancestor(of: latest, matching: find.byType(Material))
          .first;
      final composer = find.byType(ChatComposer);
      final dockTop = tester.getTopLeft(composer).dy;
      double gap() => dockTop - tester.getBottomLeft(card).dy;
      final idle = gap();
      expect(idle, inInclusiveRange(10, 24));
      expect(find.text('已到最新'), findsNothing);
      await tester.drag(latest, const Offset(0, 260));
      await settleSpring();
      await tester.drag(latest, const Offset(0, -32));
      await settleSpring();
      expect(box.refreshes, 0);
      final gesture = await tester.startGesture(position);
      await gesture.moveBy(const Offset(0, -25));
      await gesture.moveBy(const Offset(0, -185));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(find.text('松开刷新'), findsOneWidget);
      expect(gap(), greaterThan(idle + 48));
      expect(tester.getTopLeft(composer).dy, closeTo(dockTop, 0.5));
      final hint = tester.getRect(find.text('松开刷新'));
      expect(hint.top, greaterThan(tester.getBottomLeft(card).dy));
      expect(hint.bottom, lessThan(dockTop));
      final extended = gap();
      expect(box.refreshes, 0);
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      expect(gap(), inExclusiveRange(idle, extended));
      await tester.pump(const Duration(milliseconds: 600));
      expect(box.refreshes, 1);
      // The first bounce stops at a dedicated refresh row, even on slow sync.
      final held = gap();
      expect(held, inExclusiveRange(idle + 30, extended));
      expect(tester.getTopLeft(composer).dy, closeTo(dockTop, 0.5));
      expect(find.text('正在刷新'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      final loading = tester.getRect(find.text('正在刷新'));
      expect(loading.top, greaterThan(tester.getBottomLeft(card).dy + 10));
      expect(loading.bottom, lessThan(dockTop - 10));
      await tester.pump(const Duration(seconds: 2));
      expect(gap(), closeTo(held, 1));
      await tester.drag(latest, const Offset(0, -220));
      await tester.pump();
      expect(box.refreshes, 1);
      await tester.pump(const Duration(milliseconds: 600));
      box.gate!.complete(true);
      await tester.pump();
      await tester.pump();
      expect(find.text('已到最新'), findsOneWidget);
      expect(find.text('正在刷新'), findsNothing);
      expect(gap(), closeTo(held, 1));
      await tester.pump(const Duration(milliseconds: 850));
      await tester.pump(const Duration(milliseconds: 80));
      expect(gap(), closeTo(held, 1));
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump();
      expect(find.text('已到最新'), findsNothing);
      await tester.pump(const Duration(milliseconds: 65));
      expect(gap(), inExclusiveRange(idle, held));
      await settleSpring();
      expect(find.text('已到最新'), findsNothing);
      expect(gap(), closeTo(idle, 1));
      expect(tester.getCenter(latest).dy, closeTo(position.dy, 1));
      box.gate = Completer<bool>()..complete(false);
      await tester.drag(latest, const Offset(0, -220));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await settleSpring();
      expect(find.text('刷新失败，请重试'), findsOneWidget);
      expect(find.text('已到最新'), findsNothing);
      expect(gap(), closeTo(held, 1));
      await tester.pump(const Duration(seconds: 2));
      await settleSpring();
      expect(find.text('刷新失败，请重试'), findsNothing);
      expect(gap(), closeTo(idle, 1));
    });
  }

  testWidgets('Start on inbox and pair from settings with a single form', (
    tester,
  ) async {
    await tester.pumpWidget(const WingBell());
    await tester.pumpAndSettle();
    expect(find.text('会话'), findsWidgets);
    expect(find.text('扫描配对二维码'), findsNothing);
    expect(find.text('暂无会话'), findsOneWidget);
    expect(find.text('配对设备以获取消息'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);

    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('用户管理'), findsNothing);
    await tester.tap(find.text('配对设备'));
    await tester.pumpAndSettle();
    expect(find.text('配对码'), findsOneWidget);
    expect(find.text('扫描配对二维码'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(find.text('管理员登录'), findsNothing);
  });

  testWidgets(
    'Offline archive opens questions read-only and allows local search',
    (tester) async {
      final box = _Inbox()..paired = false;
      addTearDown(box.dispose);
      box.items.add({
        'id': 9,
        'created': now - 500,
        'expires': now - 1,
        'display': 'question',
        'channel': 'Archive',
        'title': 'Old question',
        'body': 'Details',
        'read': false,
        'priority': 'normal',
      });
      await tester.pumpWidget(MaterialApp(home: Mail(box: box)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Archive'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Old question'));
      await tester.pumpAndSettle();
      expect(find.text('Old question'), findsOneWidget);
      expect(find.byType(ReplyBar), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('会话菜单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('搜索'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Old');
      await tester.pumpAndSettle();
      expect(find.text('Old question'), findsOneWidget);
      expect(box.cache!['pending'], isEmpty);
      expect((box.api as _Api).sent, isNull);
    },
  );

  testWidgets('Use Android system accents in light and dark themes', (
    tester,
  ) async {
    const colors = SystemPalette([
      0xff814420,
      0xffffbb9b,
      0xffffddcc,
      0xff653012,
      0xff675048,
      0xffe5bfb0,
      0xffffddcf,
      0xff4f3830,
      0xff506536,
      0xffb4ce95,
      0xffd0eab0,
      0xff394e21,
    ]);
    await tester.pumpWidget(const WingBell(palette: colors));
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.themeMode, ThemeMode.system);
    expect(app.theme!.colorScheme.primary, const Color(0xff814420));
    expect(app.darkTheme!.colorScheme.primary, const Color(0xffffbb9b));
    expect(
      app.darkTheme!.colorScheme.secondaryContainer,
      const Color(0xff4f3830),
    );
    for (final theme in [app.theme!, app.darkTheme!]) {
      await tester.pumpWidget(
        Theme(
          data: theme,
          child: const Center(child: FeatherBell(size: 40)),
        ),
      );
      await tester.pumpAndSettle();
      final tile = tester.widget<DecoratedBox>(find.byType(DecoratedBox));
      expect(
        (tile.decoration as BoxDecoration).color,
        theme.colorScheme.primary,
      );
      final mark = tester.widget<SvgPicture>(find.byType(SvgPicture));
      expect(
        mark.colorFilter,
        ColorFilter.mode(theme.colorScheme.onPrimary, BlendMode.srcIn),
      );
      expect(tester.getSize(find.byType(FeatherBell)), const Size.square(40));
    }
  });
  test('Preserve the proxy directory for pairing, sync and WebSocket', () {
    for (final prefix in ['', '/', '/wb/', '/team-1/push_api/']) {
      final base = 'https://example.org:4443$prefix';
      final api = Api(serverUri(base));
      addTearDown(api.close);
      final directory = prefix.isEmpty ? '/' : prefix;
      expect(api.base.toString(), base);
      expect(
        api.endpoint('/v1/pair').toString(),
        'https://example.org:4443${directory}v1/pair',
      );
      expect(
        api.endpoint('/v1/messages?after=123').toString(),
        'https://example.org:4443${directory}v1/messages?after=123',
      );
      expect(
        api.liveUri.toString(),
        'wss://example.org:4443${directory}v1/live',
      );
    }
  });
  test('Reject unsafe URLs and paths without a trailing slash', () {
    expect(serverUri('https://push.example.com/').host, 'push.example.com');
    for (final v in [
      'http://example.org',
      'https://foo@bar',
      'https://example.org/mcp',
      'https://example.org/wb/../',
      'https://example.org/wb%2f/',
      'https://example.org//',
      'https://example.org/wb/#fragment',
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
