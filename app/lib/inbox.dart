import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'push.dart';

typedef Json = Map<String, dynamic>;
const storage = FlutterSecureStorage();
Uri serverUri(String raw) {
  final u = Uri.parse(raw.trim());
  if (u.scheme != 'https' ||
      u.host.isEmpty ||
      u.hasQuery ||
      u.hasFragment ||
      u.userInfo.isNotEmpty ||
      !['', '/'].contains(u.path)) {
    throw const FormatException('Use an HTTPS origin');
  }
  return Uri.parse(u.origin);
}

class ApiError implements Exception {
  final int status;
  ApiError(this.status);
}

class Api {
  final Uri base;
  final String token;
  final HttpClient _client =
      HttpClient()..connectionTimeout = const Duration(seconds: 8);
  Api(this.base, [this.token = '']);
  Map<String, String> get headers => {
    if (token.isNotEmpty) 'Authorization': 'Bearer $token',
  };
  Future<dynamic> call(String method, String path, [Json? body]) async {
    final req = await _client
        .openUrl(method, base.resolve(path))
        .timeout(const Duration(seconds: 10));
    req.followRedirects = false;
    headers.forEach(req.headers.set);
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode(body)));
    }
    final res = await req.close().timeout(const Duration(seconds: 12));
    final text = await utf8.decoder
        .bind(res)
        .join()
        .timeout(const Duration(seconds: 12));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw ApiError(res.statusCode);
    }
    return text.isEmpty ? null : jsonDecode(text);
  }

  void close() => _client.close(force: true);
}

int get now => DateTime.now().millisecondsSinceEpoch ~/ 1000;

class Inbox extends ChangeNotifier {
  final String id;
  final Api api;
  final File file;
  late final PushBridge push;
  final List<Json> items = [];
  final _pending = <int, String>{};
  int cursor = 0;
  bool online = false,
      active = false,
      private = true,
      closed = false,
      revoked = false;
  bool _syncing = false, _repeat = false, _registering = false, _dirty = false;
  List<String> routes = [];
  WebSocket? _socket;
  Timer? _retry, _refresh;
  int _generation = 0, _attempt = 0;
  Future<void> _writing = Future.value();
  Inbox(this.id, this.api, this.file) {
    push = PushBridge(sync, configure);
  }

  static Future<Inbox?> restore() async {
    final data = await storage.read(key: 'session');
    if (data == null) return null;
    final s = jsonDecode(data);
    final id = s['id'] as String;
    if (!RegExp(r'^[a-f0-9]{16}$').hasMatch(id)) throw const FormatException();
    final dir = await getApplicationSupportDirectory();
    final box = Inbox(
      id,
      Api(serverUri(s['url']), s['token']),
      File('${dir.path}/$id.json'),
    );
    if (await box.file.exists()) {
      try {
        final cache = jsonDecode(await box.file.readAsString());
        box.private = cache['private'] != false;
        box.cursor = cache['cursor'];
        box.items.addAll((cache['items'] as List).cast<Json>());
        for (final row in (cache['pending'] as Map).entries) {
          box._pending[int.parse(row.key)] = row.value;
        }
      } on Object {
        box.items.clear();
        box.cursor = 0;
        box.private = true;
      }
    }
    box._prune();
    return box;
  }

  static Future<Inbox> pair(String url, String code, String name) async {
    final api = Api(serverUri(url));
    try {
      if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(code.trim())) {
        throw const FormatException();
      }
      final Json s = await api.call('POST', '/v1/pair', {
        'code': code.trim(),
        'name': name.trim(),
        'platform': Platform.operatingSystem,
      });
      if (!RegExp(r'^[a-f0-9]{16}$').hasMatch(s['id']) ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(s['token'])) {
        throw const FormatException();
      }
      await storage.write(
        key: 'session',
        value: jsonEncode({
          'url': api.base.origin,
          'id': s['id'],
          'token': s['token'],
        }),
      );
      return (await restore())!;
    } finally {
      api.close();
    }
  }

  void _prune() {
    items.removeWhere((m) => m['expires'] <= now);
    if (items.length > 300) items.removeRange(300, items.length);
  }

  Future<void> _save() {
    if (closed) return Future.value();
    final encoded = jsonEncode({
      'items': items,
      'cursor': cursor,
      'private': private,
      'pending': _pending.map((k, v) => MapEntry('$k', v)),
    });
    final task = _writing.then((_) async {
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(encoded, flush: true);
      await temp.rename(file.path);
    });
    _writing = task.catchError((_) {});
    return task;
  }

  void _update() {
    if (!closed) notifyListeners();
  }

  void _checkError(Object e) {
    if (e is ApiError && e.status == 401) {
      revoked = true;
      pause();
    }
    _update();
  }

  void start({bool first = false}) {
    if (closed || revoked || active) return;
    active = true;
    _connect(++_generation);
    sync();
    push.register(prompt: first);
    _refresh = Timer.periodic(const Duration(minutes: 1), (_) {
      sync();
      if (_dirty) configure();
    });
  }

  void pause() {
    active = false;
    online = false;
    ++_generation;
    _retry?.cancel();
    _refresh?.cancel();
    _socket?.close();
  }

  Future<void> _connect(int generation) async {
    try {
      final sock = await WebSocket.connect(
        api.base.resolve('/v1/live').replace(scheme: 'wss').toString(),
        headers: api.headers,
        customClient: api._client,
      ).timeout(const Duration(seconds: 15));
      if (generation != _generation) {
        await sock.close();
        return;
      }
      _socket = sock..pingInterval = const Duration(seconds: 30);
      _attempt = 0;
      online = true;
      _update();
      await for (final _ in sock) {
        if (generation == _generation) sync();
      }
    } on Object {
      /* Retry while the inbox is visible. */
    }
    if (generation != _generation || !active) return;
    online = false;
    _update();
    _retry = Timer(
      Duration(seconds: 1 << (_attempt++).clamp(0, 5)),
      () => _connect(generation),
    );
  }

  Future<void> configure() async {
    _dirty = true;
    if (_registering || closed || revoked) return;
    _registering = true;
    try {
      do {
        _dirty = false;
        final config = await api.call('PUT', '/v1/device', {
          'private': private,
          'tokens': push.tokens,
        });
        routes = List<String>.from(config['routes']);
        await _save();
      } while (_dirty && !closed);
    } on Object catch (e) {
      _dirty = true;
      _checkError(e);
    } finally {
      _registering = false;
      _update();
    }
  }

  Future<void> sync() async {
    if (closed || revoked) return;
    if (_syncing) {
      _repeat = true;
      return;
    }
    _syncing = true;
    try {
      do {
        _repeat = false;
        _prune();
        final List events = await api.call('GET', '/v1/messages?after=$cursor');
        if (closed) return;
        for (final Json m in events) {
          final int next = m['id'];
          if (next <= cursor) continue;
          items.insert(0, m);
          cursor = next;
          _pending[next] = 'received';
        }
        if (events.length == 50) _repeat = true;
        _prune();
        _update();
        if (events.isNotEmpty || _pending.isNotEmpty) {
          await _save();
          for (final state in ['received', 'read']) {
            while (!closed) {
              final ids =
                  _pending.keys
                      .where((id) => _pending[id] == state)
                      .take(100)
                      .toList();
              if (ids.isEmpty) break;
              await api.call('POST', '/v1/ack', {'ids': ids, 'state': state});
              for (final id in ids) {
                if (_pending[id] == state) _pending.remove(id);
              }
            }
          }
          await _save();
        }
      } while (_repeat && !closed);
    } on Object catch (e) {
      _checkError(e);
    } finally {
      _syncing = false;
    }
  }

  void read(Json m) {
    if (m['read'] == true) return;
    m['read'] = true;
    _pending[m['id']] = 'read';
    _update();
    sync();
    _save();
  }

  Future<void> unlink() async {
    if (!revoked) await api.call('DELETE', '/v1/device');
    dispose();
    await storage.delete(key: 'session');
    await _writing;
    if (await file.exists()) await file.delete();
  }

  @override
  void dispose() {
    if (closed) return;
    closed = true;
    pause();
    push.dispose();
    api.close();
    super.dispose();
  }
}
