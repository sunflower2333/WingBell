import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'inbox.dart' show storage;

const projectUrl = 'https://github.com/sunflower2333/WingBell';
final _stable = RegExp(
  r'^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$',
);

bool isNewerVersion(String latest, String installed) {
  if (!_stable.hasMatch(latest) || !_stable.hasMatch(installed)) return false;
  final a = latest.split('.').map(int.parse).toList();
  final b = installed.split('.').map(int.parse).toList();
  for (var i = 0; i < 3; i++) {
    if (a[i] != b[i]) return a[i] > b[i];
  }
  return false;
}

String releaseVersion(String? location) {
  const prefix = '$projectUrl/releases/tag/v';
  if (location == null || !location.startsWith(prefix)) {
    throw const FormatException();
  }
  final version = location.substring(prefix.length);
  if (!_stable.hasMatch(version)) throw const FormatException();
  return version;
}

// Read GitHub's redirect without following it or downloading release assets.
Future<String> _fetchLatest() async {
  final client = HttpClient()..userAgent = 'WingBell-update-check';
  Future<String> fetch() async {
    final url = Uri.parse('$projectUrl/releases/latest');
    final request = await client.headUrl(url);
    request.followRedirects = false;
    final response = await request.close();
    await response.drain<void>();
    if (!response.isRedirect) {
      throw HttpException(
        'Unexpected release response: ${response.statusCode}',
      );
    }
    final location = response.headers.value(HttpHeaders.locationHeader);
    return releaseVersion(
      location == null ? null : url.resolve(location).toString(),
    );
  }

  try {
    return await fetch().timeout(const Duration(seconds: 12));
  } finally {
    client.close(force: true);
  }
}

Uri releaseLink(String version, {List<String>? androidAbis}) {
  if (!_stable.hasMatch(version)) throw const FormatException();
  final page = Uri.parse('$projectUrl/releases/tag/v$version');
  if (androidAbis == null) return page;
  String? arch;
  for (final abi in androidAbis) {
    if (abi == 'arm64-v8a') arch = 'arm64';
    if (abi == 'x86_64') arch = 'x86-64';
    if (arch != null) break;
  }
  if (androidAbis.isEmpty) arch = 'generic';
  if (arch == null) return page;
  return Uri.parse(
    '$projectUrl/releases/download/v$version/wingbell_$arch.apk',
  );
}

Future<Uri> deviceReleaseLink(String version) async {
  if (!Platform.isAndroid) return releaseLink(version);
  List<String> abis;
  try {
    abis = (await DeviceInfoPlugin().androidInfo).supportedAbis;
  } on Exception {
    abis = const [];
  }
  return releaseLink(version, androidAbis: abis);
}

class AppUpdates extends ChangeNotifier {
  AppUpdates({this.fetch = _fetchLatest, this.now = DateTime.now});
  final Future<String> Function() fetch;
  final DateTime Function() now;
  static const _key = 'appReleaseCheck';
  String? _day;
  String? installed;
  String? latest;
  bool checking = false;
  bool failed = false;
  bool _disposed = false;

  bool get available => isNewerVersion(latest ?? '', installed ?? '');

  Future<void> check({bool manual = false}) async {
    final today = now().toLocal().toIso8601String().split('T').first;
    if (_disposed || checking || (!manual && _day == today)) return;
    checking = true;
    notifyListeners();
    try {
      installed ??= (await PackageInfo.fromPlatform()).version;
      if (_day == null) await _restore();
      if (!manual && _day == today) return;
      _day = today;
      try {
        final version = await fetch();
        if (!_stable.hasMatch(version)) throw const FormatException();
        latest = version;
        failed = false;
      } on Exception {
        // Keep a previously confirmed update visible even while offline.
        failed = true;
      }
      await storage.write(
        key: _key,
        value: jsonEncode({'day': today, 'latest': latest, 'failed': failed}),
      );
    } on Exception {
      failed = true;
    } finally {
      checking = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _restore() async {
    try {
      final raw = await storage.read(key: _key);
      if (raw == null) return;
      final data = jsonDecode(raw);
      if (data case {
        'day': String day,
        'latest': final latest,
        'failed': bool error,
      }) {
        if (latest is String && _stable.hasMatch(latest)) {
          this.latest = latest;
        } else if (!error) {
          return;
        }
        _day = day;
        failed = error;
      }
    } on Exception {
      // A missing or corrupt cache must not prevent a fresh check.
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
