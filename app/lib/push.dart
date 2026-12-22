import 'dart:async';
import 'dart:io';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/services.dart';
import 'package:honor_push/honor_push.dart';
import 'package:mi_push/mi_push.dart';
import 'package:oppo_push/oppo_push.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:vivo_push/vivo_push.dart';

String vendor(String brand) {
  final b = brand.toLowerCase();
  if (['xiaomi', 'redmi', 'poco'].contains(b)) return 'xiaomi';
  if (['oneplus', 'oppo', 'realme'].contains(b)) return 'oppo';
  if (['vivo', 'iqoo'].contains(b)) return 'vivo';
  if (['huawei', 'honor'].contains(b)) return b;
  return '';
}

class PushBridge {
  final void Function() refresh;
  final void Function() changed;
  PushBridge(this.refresh, this.changed);
  final Map<String, String> tokens = {};
  final _subs = <StreamSubscription<dynamic>>[];
  bool allowed = false, busy = false, disposed = false;
  bool _firebase = false;

  Future<void> register({bool prompt = false}) async {
    if (busy || disposed) return;
    busy = true;
    try {
      final permission =
          prompt
              ? await Permission.notification.request()
              : await Permission.notification.status;
      allowed = permission.isGranted || permission.isProvisional;
      if (!allowed) {
        tokens.clear();
        return;
      }
      await Future.wait([
        _protect(_google),
        if (Platform.isAndroid) _protect(_native),
      ]);
    } finally {
      busy = false;
      if (!disposed) changed();
    }
  }

  Future<void> _protect(Future<void> Function() work) async {
    try {
      await work().timeout(const Duration(seconds: 30));
    } on Object {
      /* A missing mobile service must not block other transports. */
    }
  }

  void _token(String channel, String? t) {
    if (disposed ||
        !allowed ||
        t == null ||
        t.isEmpty ||
        t == 'null' ||
        tokens[channel] == t) {
      return;
    }
    tokens[channel] = t;
    changed();
  }

  Future<void> _google() async {
    const project = String.fromEnvironment('FIREBASE_PROJECT_ID');
    const sender = String.fromEnvironment('FIREBASE_SENDER_ID');
    final app =
        Platform.isIOS
            ? const String.fromEnvironment('FIREBASE_IOS_APP_ID')
            : const String.fromEnvironment('FIREBASE_ANDROID_APP_ID');
    final key =
        Platform.isIOS
            ? const String.fromEnvironment('FIREBASE_IOS_API_KEY')
            : const String.fromEnvironment('FIREBASE_ANDROID_API_KEY');
    if ([project, sender, app, key].any((s) => s.isEmpty)) return;
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(
        options: FirebaseOptions(
          apiKey: key,
          appId: app,
          messagingSenderId: sender,
          projectId: project,
          iosBundleId: Platform.isIOS ? 'life.kancy.wingbell' : null,
        ),
      );
    }
    if (disposed) return;
    final messaging = FirebaseMessaging.instance;
    if (!_firebase) {
      _firebase = true;
      _subs.add(
        messaging.onTokenRefresh.listen(
          (t) => _token('fcm', t),
          onError: (_) {},
        ),
      );
      _subs.add(FirebaseMessaging.onMessage.listen((_) => refresh()));
      _subs.add(FirebaseMessaging.onMessageOpenedApp.listen((_) => refresh()));
    }
    if (Platform.isIOS) {
      for (int i = 0; i < 8 && await messaging.getAPNSToken() == null; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
    _token('fcm', await messaging.getToken());
  }

  Future<void> _native() async {
    final info = await DeviceInfoPlugin().androidInfo;
    final channel =
        vendor(info.brand).isEmpty
            ? vendor(info.manufacturer)
            : vendor(info.brand);
    Future<String?> Function()? read;
    switch (channel) {
      case 'xiaomi':
        const id = String.fromEnvironment('MI_APP_ID');
        const key = String.fromEnvironment('MI_APP_KEY');
        if (id.isEmpty || key.isEmpty) return;
        final mi = MiPush();
        await mi.registerPush(id, key);
        read = mi.getRegId;
      case 'oppo':
        const key = String.fromEnvironment('OPPO_APP_KEY');
        const client = String.fromEnvironment('OPPO_CLIENT_SECRET');
        if (key.isEmpty || client.isEmpty) return;
        final oppo = OppoPush();
        await oppo.initialize();
        if (!await oppo.isSupport()) return;
        await oppo.registerToken(appKey: key, appSecret: client);
        read = oppo.getRegId;
      case 'vivo':
        if (const String.fromEnvironment('VIVO_APP_ID').isEmpty ||
            const String.fromEnvironment('VIVO_APP_KEY').isEmpty) {
          return;
        }
        final vivo = VivoPush();
        await vivo.initialize();
        if (!await vivo.isSupport()) return;
        await vivo.openPush();
        read = () async => (await vivo.getRegId()).token;
      case 'honor':
        if (const String.fromEnvironment('HONOR_APP_ID').isEmpty) return;
        final honor = HonorPush();
        await honor.initialize();
        if (!await honor.isPushSupport()) return;
        read = () async => (await honor.getToken()).token;
      case 'huawei':
        const id = String.fromEnvironment('HUAWEI_APP_ID');
        if (id.isEmpty) return;
        read =
            () => const MethodChannel(
              'wingbell/hms',
            ).invokeMethod<String>('token', id);
      default:
        return;
    }
    for (int i = 0; i < 10 && !disposed; i++) {
      String? value;
      try {
        value = await read();
      } on PlatformException {
        value = null;
      }
      if (value != null && value.isNotEmpty && value != 'null') {
        _token(channel, value);
        break;
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
  }

  void dispose() {
    disposed = true;
    for (final sub in _subs) {
      sub.cancel();
    }
  }
}
