import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'live.dart';
import 'push.dart';

typedef Json = Map<String, dynamic>;
const storage = FlutterSecureStorage();
// Validate the original path before Uri.parse normalizes dot segments.
final _serverUrl = RegExp(
  r'^https://[^/\\?#@\s]+(/([a-z0-9_-]+/)*)?$',
  caseSensitive: false,
);

Uri serverUri(String raw) {
  final value = raw.trim();
  if (value.length > 512 || !_serverUrl.hasMatch(value)) {
    throw const FormatException('Use an HTTPS base URL');
  }
  final u = Uri.parse(value);
  if (u.scheme != 'https' ||
      u.host.isEmpty ||
      u.hasQuery ||
      u.hasFragment ||
      u.userInfo.isNotEmpty) {
    throw const FormatException('Use an HTTPS base URL');
  }
  return u;
}

bool validPairingCode(String code) => RegExp(r'^[a-f0-9]{32}$').hasMatch(code);

class ApiError implements Exception {
  final int status;
  ApiError(this.status);
}

class Api {
  final Uri base;
  final String token;
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8);
  Api(this.base, [this.token = '']);
  Uri endpoint(String path) => base.resolve('.$path');
  Uri get liveUri => endpoint('/v1/live').replace(scheme: 'wss');

  Map<String, String> get headers => {
    if (token.isNotEmpty) 'Authorization': 'Bearer $token',
  };

  Future<WebSocket> openLive() => WebSocket.connect(
    liveUri.toString(),
    headers: headers,
    customClient: _client,
  ).timeout(const Duration(seconds: 15));

  Future<dynamic> call(String method, String path, [Json? body]) async {
    final req = await _client
        .openUrl(method, endpoint(path))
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
  late Api api;
  late final File file;
  bool paired = true;
  bool get connectedDevice => paired && !revoked && !closed;
  final archives = <Json>[];
  Json get archive => {'id': id, 'url': api.base.toString()};
  Inbox.empty() : id = '', paired = false {
    push = PushBridge(sync, configure);
  }
  bool _admin = false;
  bool get admin => _admin && connectedDevice;

  late final PushBridge push;
  final List<Json> items = [];
  final _pending = <int, String>{};
  final _avatars = <String, String>{};
  int _avatarCursor = 0;
  final chatGroups = <String, Json>{};
  int _groupRevision = 0;
  void _replaceGroups(List rows) {
    chatGroups.clear();
    for (final Json row in rows) {
      chatGroups['peer/${row['id']}'] = row;
    }
  }

  Object? avatarFor(Json message) =>
      _avatars[message['avatar_ref']] ?? message['avatar'];

  Object? groupAvatar(Json? group) {
    final value = group == null ? null : avatarFor(group);
    return value == null || value == 'initial' ? 'group' : value;
  }

  Future<void> compose(Json payload) async {
    await _memberCall('POST', '/v1/compose', payload);
    // Fetch the canonical copy in cursor order, including any intervening mail.
    await sync();
  }

  Object? recipientAvatarFor(Json message) {
    var ref = message['peer_to_ref'];
    if (ref == null) {
      // Older cached envelopes have only a name. Never guess between
      // identically named participants or search outside this group.
      final group = chatGroups['peer/${message['peer_thread']}'];
      final matches = (group?['members'] as List? ?? const []).where(
        (m) => m['channel'] == message['peer_to'],
      );
      if (matches.length == 1) ref = matches.first['ref'];
    }
    if (ref == null) return message['peer_to_avatar'];
    return _avatars[ref] ??
        message['peer_to_avatar'] ??
        items.where((m) => m['avatar_ref'] == ref).firstOrNull?['avatar'];
  }

  int cursor = 0;
  bool online = false,
      active = false,
      private = true,
      closed = false,
      revoked = false;
  Future<bool>? _syncing;
  bool _repeat = false, _registering = false, _dirty = false;
  bool _flushing = false, _moreReplies = false;
  bool _background = false;
  bool _exited = false;
  bool _reconnecting = false;
  DeliveryStatus? _lastStatus;
  List<String> routes = [];
  WebSocket? _socket;
  Timer? _retry, _refresh, _syncRetry;
  int _generation = 0, _attempt = 0, _syncAttempt = 0;
  Future<void> _writing = Future.value();
  Inbox(this.id, this.api, this.file) {
    push = PushBridge(sync, configure);
  }

  static Future<Inbox?> restore() async {
    final data = await storage.read(key: 'session');
    if (data == null) return null;
    return fromSession(jsonDecode(data));
  }

  static Future<Inbox> fromSession(Json s, {Directory? directory}) async {
    final id = s['id'] as String;
    if (!RegExp(r'^[a-f0-9]{16}$').hasMatch(id)) throw const FormatException();
    final dir = directory ?? await getApplicationSupportDirectory();
    final box = Inbox(
      id,
      Api(serverUri(s['url']), s['token'] ?? ''),
      File('${dir.path}/$id.json'),
    );
    box.paired = s['token'] != null;
    box._admin = box.paired && s['admin'] == true;
    box.archives.addAll((s['archives'] as List? ?? []).cast<Json>());
    final cacheFile = box.file;
    if (await cacheFile.exists()) {
      try {
        final cache = jsonDecode(await cacheFile.readAsString());
        box.private = cache['private'] != false;
        box.cursor = cache['cursor'];
        box._avatarCursor = cache['avatar_cursor'] ?? 0;
        if (cache['avatars'] is Map) {
          box._avatars.addAll(Map<String, String>.from(cache['avatars']));
        }
        box._replaceGroups(cache['groups'] ?? []);
        box.items.addAll((cache['items'] as List).cast<Json>());
        if (box.paired) {
          for (final row in (cache['pending'] as Map).entries) {
            box._pending[int.parse(row.key)] = row.value;
          }
        }
      } on Object {
        box.items.clear();
        box._avatars.clear();
        box.chatGroups.clear();
        box._avatarCursor = 0;
        box.cursor = 0;
        box.private = true;
      }
    }
    box._prune();
    return box;
  }

  static Future<Inbox> pair(String url, String code, Inbox previous) async {
    final api = Api(serverUri(url));
    try {
      if (!validPairingCode(code.trim())) {
        throw const FormatException();
      }
      final Json s = await api.call('POST', '/v1/pair', {
        'code': code.trim(),
        // Older servers require these two fields. Never send the hardware model.
        'name': 'WingBell',
        'platform': Platform.operatingSystem,
      });
      if (!RegExp(r'^[a-f0-9]{16}$').hasMatch(s['id']) ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(s['token'])) {
        throw const FormatException();
      }
      final session = <String, dynamic>{
        'url': api.base.toString(),
        'id': s['id'],
        'token': s['token'],
        'admin': s['admin'] == true,
        'archives': [
          if (previous.id.isNotEmpty && previous.items.isNotEmpty)
            previous.archive,
          ...previous.archives,
        ],
      };
      final next = await fromSession(session);
      await storage.write(key: 'session', value: jsonEncode(session));
      return next;
    } finally {
      api.close();
    }
  }

  Future<Json> serverUpdate({bool check = false, String? install}) async {
    final path = Uri(
      path: '/v1/admin/update',
      queryParameters: install != null
          ? {'version': install}
          : check
          ? {'check': '1'}
          : null,
    );
    return await _adminCall(install == null ? 'GET' : 'POST', path.toString())
        as Json;
  }

  Future<dynamic> manageKeys(
    String method, {
    String? name,
    String? keyId,
  }) async {
    final path = keyId == null
        ? '/v1/keys'
        : '/v1/keys/${Uri.encodeComponent(keyId)}';
    return _memberCall(method, path, name == null ? null : {'name': name});
  }

  Future<String> changeChatGroup(String? id, Json? body) async {
    final method = id == null
        ? 'POST'
        : body == null
        ? 'DELETE'
        : 'PUT';
    final path = id == null
        ? '/v1/peer-groups'
        : '/v1/peer-groups/${Uri.encodeComponent(id)}';
    final row = await _memberCall(method, path, body);
    if (!connectedDevice) throw ApiError(401);
    _groupRevision++;
    if (body == null) {
      chatGroups.remove('peer/$id');
    } else {
      id = row['id'];
      chatGroups['peer/$id'] = row;
    }
    _update();
    await _save();
    if (body?['avatar'] != null || body?['image_base64'] != null) {
      unawaited(sync());
    }
    return 'peer/$id';
  }

  Future<dynamic> _memberCall(String method, String path, [Json? body]) async {
    if (!connectedDevice) throw ApiError(401);
    try {
      return await api.call(method, path, body);
    } on ApiError catch (e) {
      _checkError(e);
      rethrow;
    }
  }

  Future<dynamic> _devices(
    String method,
    String? userId, [
    String? deviceId,
    bool replace = false,
  ]) {
    final path = [
      if (userId == null)
        '/v1/me'
      else
        '/v1/admin/users/${Uri.encodeComponent(userId)}',
      'devices',
      if (deviceId != null) Uri.encodeComponent(deviceId),
      if (replace) 'replacement-code',
    ].join('/');
    return userId == null
        ? _memberCall(method, path)
        : _adminCall(method, path);
  }

  Future<List<Json>> listDevices({String? userId}) async =>
      (await _devices('GET', userId) as List).cast<Json>();

  Future<void> revokeDevice(String deviceId, {String? userId}) async {
    if (deviceId == id) throw ApiError(409);
    await _devices('DELETE', userId, deviceId);
  }

  Future<Json> replacementCode(String userId, String deviceId) async =>
      await _devices('POST', userId, deviceId, true) as Json;

  Future<dynamic> manageUsers(
    String method, {
    String? name,
    String? userId,
    bool codes = false,
    String? codeId,
  }) {
    final path = [
      '/v1/admin/users',
      if (userId != null) Uri.encodeComponent(userId),
      if (codes) 'codes',
      if (codeId != null) Uri.encodeComponent(codeId),
    ].join('/');
    return _adminCall(method, path, name == null ? null : {'name': name});
  }

  Future<dynamic> _adminCall(String method, String path, [Json? body]) async {
    if (!admin) throw ApiError(403);
    try {
      return await api.call(method, path, body);
    } on ApiError catch (e) {
      if (e.status == 403 || e.status == 401) {
        _admin = false;
        _checkError(e);
      }
      rethrow;
    }
  }

  void _prune() {
    if (paired) items.removeWhere((m) => m['expires'] <= now);
    if (items.length > 300) items.removeRange(300, items.length);
  }

  Future<void> _save() {
    if (closed || id.isEmpty) return Future.value();
    final encoded = jsonEncode({
      'items': items,
      'cursor': cursor,
      'avatar_cursor': _avatarCursor,
      'avatars': _avatars,
      'groups': chatGroups.values.toList(),
      'private': private,
      'pending': _pending.map((k, v) => MapEntry('$k', v)),
    });
    final task = _writing.then((_) => writeCache(encoded));
    _writing = task.catchError((_) {});
    return task;
  }

  Future<void> writeCache(String encoded) async {
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(encoded, flush: true);
    await temp.rename(file.path);
  }

  DeliveryStatus? get deliveryStatus {
    if (!connectedDevice || !active) return null;
    var read = 0, unread = 0, pending = 0;
    final time = now;
    for (final m in items) {
      if (m['expires'] <= time) continue;
      if (m['read'] == true) {
        read++;
      } else {
        unread++;
      }
      if (m['display'] == 'question' && m['answered'] != true) pending++;
    }
    return (
      connection: online
          ? 'connected'
          : _reconnecting
          ? 'reconnecting'
          : 'disconnected',
      read: read,
      unread: unread,
      pending: pending,
    );
  }

  void _update() {
    if (closed) return;
    if (Platform.isAndroid && active) {
      final status = deliveryStatus;
      if (status != _lastStatus) {
        _lastStatus = status;
        unawaited(LiveBridge.receive(status));
      }
    }
    notifyListeners();
  }

  void _checkError(Object e) {
    if (e is ApiError && e.status == 401) {
      revoked = true;
      pause();
      unawaited(LiveBridge.receive(null));
    }
    _update();
  }

  void start({bool first = false, bool foreground = true}) {
    _exited = false;
    _background = !foreground;
    if (!connectedDevice) {
      unawaited(LiveBridge.receive(null));
      return;
    }
    if (Platform.isAndroid) {
      LiveBridge.channel.setMethodCallHandler((call) async {
        if (call.method == 'exit') exitInbox();
        if (_exited) return;
        if (call.method == 'replyReady') await _flushReplies();
        if (call.method == 'networkChanged') _reconnect();
      });
      _flushReplies();
    }
    if (foreground) push.register(prompt: first);
    if (active) {
      sync();
      if (!online && _retry?.isActive == true) _reconnect();
      return;
    }
    active = true;
    _reconnecting = false;
    _lastStatus = deliveryStatus;
    unawaited(LiveBridge.receive(_lastStatus));
    _connect(++_generation);
    sync();
    _refresh = Timer.periodic(const Duration(minutes: 1), (_) {
      final previousCount = items.length;
      _prune();
      if (previousCount != items.length) _update();
      // A connected socket can miss an invalidation. Bound stale progress
      // without polling idle inboxes in the background.
      if (!_background ||
          !online ||
          _pending.isNotEmpty ||
          items.any((m) => m['display'] == 'live')) {
        sync();
      }
      if (Platform.isAndroid) _flushReplies();
      if (_dirty) configure();
    });
  }

  void background() {
    _background = true;
    if (!Platform.isAndroid) pause();
  }

  void exitInbox() {
    _exited = true;
    pause();
  }

  void _reconnect() {
    if (!connectedDevice || !active) return;
    _retry?.cancel();
    _socket?.close();
    _socket = null;
    online = false;
    _reconnecting = true;
    _attempt = 0;
    _connect(++_generation);
    _update();
  }

  Future<void> reply(int message, String text) async {
    if (!connectedDevice) throw ApiError(401);
    await api.call('POST', '/v1/reply', {'id': message, 'text': text.trim()});
    if (closed) return;
    for (final m in items) {
      if (m['id'] == message) {
        m['answered'] = true;
        m['read'] = true;
      }
    }
    _update();
    await _save();
  }

  Future<void> _flushReplies() async {
    if (!connectedDevice) return;
    if (_flushing) {
      _moreReplies = true;
      return;
    }
    _flushing = true;
    try {
      do {
        _moreReplies = false;
        final entries = await LiveBridge.channel.invokeListMethod(
          'pending',
          id,
        );
        for (final entry in entries ?? const []) {
          if (!connectedDevice) return;
          var sent = true;
          try {
            await reply(entry['id'], entry['text']);
          } on ApiError catch (e) {
            if (![400, 404, 409, 410].contains(e.status)) rethrow;
            sent = false;
          }
          if (closed) return;
          await LiveBridge.channel.invokeMethod<void>('resolve', {
            'key': entry['key'],
            'sent': sent,
          });
        }
      } while (_moreReplies && !closed);
    } on Object catch (e) {
      // The receiver retains the reply until the device can reach the server.
      _checkError(e);
    } finally {
      _flushing = false;
    }
  }

  void pause() {
    active = false;
    online = false;
    ++_generation;
    _retry?.cancel();
    _syncRetry?.cancel();
    _syncAttempt = 0;
    _refresh?.cancel();
    _socket?.close();
    _socket = null;
  }

  Future<void> _connect(int generation) async {
    try {
      final sock = await api.openLive();
      if (generation != _generation) {
        await sock.close();
        return;
      }
      _socket = sock..pingInterval = const Duration(seconds: 30);
      _attempt = 0;
      online = true;
      _update();
      // Recover the gap between the last sync and the new subscription.
      sync();
      await for (final _ in sock) {
        if (generation == _generation) sync();
      }
    } on Object {
      /* Back off while the network or server is unreachable. */
    }
    if (generation != _generation || !active) return;
    online = false;
    _reconnecting = true;
    _update();
    _retry = Timer(
      Duration(seconds: 1 << (_attempt++).clamp(0, 5)),
      () => _connect(generation),
    );
  }

  Future<void> configure() async {
    if (!connectedDevice) return;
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
        _admin = config['admin'] == true;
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

  bool _applyAvatars(Json page) {
    final changes = (page['avatars'] as List).cast<Json>();
    if (changes.isEmpty) return false;

    // The first sync after upgrading also links previously cached messages.
    final refs = page['refs'] as Json?;
    if (refs != null) {
      for (final item in items) {
        final ref = refs['${item['id']}'];
        if (ref != null) item['avatar_ref'] ??= ref;
      }
    }
    for (final change in changes) {
      _avatars[change['ref']] = change['avatar'];
      _avatarCursor = change['revision'];
    }
    if (page['more_avatars'] == true) _repeat = true;
    return true;
  }

  Future<void> _flushReceipts() async {
    for (final state in ['received', 'read']) {
      while (connectedDevice) {
        final ids = _pending.keys
            .where((id) => _pending[id] == state)
            .take(100)
            .toList();
        if (ids.isEmpty) break;
        await api.call('POST', '/v1/ack', {'ids': ids, 'state': state});
        for (final id in ids) {
          // A message may have been opened while its receipt was in flight.
          if (_pending[id] == state) _pending.remove(id);
        }
      }
    }
  }

  // A manual refresh joining a live sync must wait for the last page too.
  Future<bool> sync() {
    if (!connectedDevice || _exited || closed) return Future.value(false);
    final running = _syncing;
    if (running != null) {
      _repeat = true;
      return running;
    }
    _syncRetry?.cancel();
    return _syncing = _fetchMessages().whenComplete(() {
      _syncing = null;
    });
  }

  Future<bool> _fetchMessages() async {
    try {
      do {
        _repeat = false;
        _prune();
        final groupRevision = _groupRevision;
        final pendingPeers = items
            .where(
              (m) =>
                  (m['peer_thread'] != null || m['from_user'] == true) &&
                  m['peer_received'] != true,
            )
            .map((m) => m['id'])
            .join(',');
        final page = await api.call(
          'GET',
          '/v1/messages?after=$cursor&avatar_after=$_avatarCursor'
              '${pendingPeers.isEmpty ? '' : '&peer_pending=$pendingPeers'}',
        );
        if (!connectedDevice || _exited || closed) return false;
        // Older servers ignore avatar_after and return the original array.
        final List events = page is List ? page : page['messages'];
        final avatarsChanged = page is Json && _applyAvatars(page);
        var receiptsChanged = false;
        if (page is Json && page['peer_received_ids'] is List) {
          final ids = (page['peer_received_ids'] as List).toSet();
          for (final m in items) {
            if ((m['peer_thread'] != null || m['from_user'] == true) &&
                ids.contains(m['id']) &&
                m['peer_received'] != true) {
              m['peer_received'] = true;
              receiptsChanged = true;
            }
          }
        }
        final groupsChanged =
            page is Json &&
            page['groups'] is List &&
            groupRevision == _groupRevision &&
            jsonEncode(chatGroups.values.toList()) !=
                jsonEncode(page['groups']);
        if (groupsChanged) _replaceGroups(page['groups']);
        final fresh = <Json>[];
        for (final Json m in events) {
          final int next = m['id'];
          if (next <= cursor) continue;
          if (m['task_id'] != null) {
            items.removeWhere(
              (old) =>
                  old['channel'] == m['channel'] &&
                  old['peer_thread'] == m['peer_thread'] &&
                  old['task_id'] == m['task_id'],
            );
          }
          items.insert(0, m);
          fresh.add(m);
          cursor = next;
          if (m['from_user'] == true) {
            m['read'] = true;
          } else {
            _pending[next] = 'received';
          }
        }
        if (events.length == 50) _repeat = true;
        _prune();
        _update();
        if (groupsChanged ||
            receiptsChanged ||
            avatarsChanged ||
            fresh.isNotEmpty ||
            _pending.isNotEmpty) {
          await _save();
        }
        final incoming = fresh.where((m) => m['from_user'] != true).toList();
        if (connectedDevice && !_exited && incoming.isNotEmpty) {
          await LiveBridge.showBatch(
            id,
            incoming,
            private,
            background: _background,
          );
        }
        if (_pending.isNotEmpty) {
          await _flushReceipts();
          await _save();
        }
      } while (_repeat && !closed);
      _syncAttempt = 0;
      return connectedDevice && !_exited && !closed;
    } on Object catch (e) {
      _checkError(e);
      // A successful WebSocket hint does not guarantee the HTTP fetch worked.
      // Retry independently of the next hint or foreground transition.
      if (active && connectedDevice && !_exited) {
        final delay = 2 << (_syncAttempt++).clamp(0, 5);
        _syncRetry = Timer(Duration(seconds: delay), sync);
      }
      return false;
    }
  }

  void read(Json m) => readAll([m]);

  void readAll(Iterable<Json> messages) {
    var changed = false;
    for (final m in messages) {
      if (m['read'] == true) continue;
      m['read'] = true;
      if (connectedDevice) _pending[m['id']] = 'read';
      changed = true;
    }
    if (!changed) return;
    _update();
    sync();
    _save();
  }

  // Retain the sync cursor and pending receipts to prevent redelivery.
  Future<List<Json>> removeLocal(Set<int> ids) async {
    if (closed) return [];
    final removed = items.where((m) => ids.contains(m['id'])).toList();
    if (removed.isEmpty) return [];
    items.removeWhere((m) => ids.contains(m['id']));
    _update();
    try {
      await _save();
    } on FileSystemException {
      _insertLocal(removed);
      rethrow;
    }
    if (connectedDevice && Platform.isAndroid) {
      for (final m in removed) {
        final tag = LiveBridge.tag(id, m);
        if (items.any((row) => LiveBridge.tag(id, row) == tag)) continue;
        try {
          await LiveBridge.channel.invokeMethod<void>('cancel', tag);
        } on Exception {
          // Local deletion is durable even if Android is unavailable.
        }
      }
    }
    return removed;
  }

  List<Json> _insertLocal(List<Json> messages) {
    if (closed) return [];
    final tags = items.map((m) => LiveBridge.tag(id, m)).toSet();
    final restored = messages
        .where(
          (m) =>
              (!paired || m['expires'] > now) &&
              tags.add(LiveBridge.tag(id, m)),
        )
        .toList();
    items.addAll(restored);
    items.sort((a, b) => (b['id'] as int).compareTo(a['id']));
    _prune();
    _update();
    return restored.where(items.contains).toList();
  }

  Future<int> restoreLocal(List<Json> messages) async {
    final restored = _insertLocal(messages);
    if (restored.isEmpty) return 0;
    try {
      await _save();
    } on FileSystemException {
      items.removeWhere(restored.contains);
      _update();
      rethrow;
    }
    return restored.length;
  }

  Future<void> unlink({bool localOnly = false, bool replaced = false}) async {
    if (!paired) return;
    await _save();
    if (!localOnly && !revoked) {
      try {
        await api.call('DELETE', '/v1/device');
      } on ApiError catch (e) {
        if (e.status != 401) rethrow;
      }
    }
    // A successful re-pair already persisted the new session and its archives.
    if (!replaced) {
      await storage.write(
        key: 'session',
        value: jsonEncode({...archive, 'archives': archives}),
      );
    }
    paired = false;
    _admin = false;
    pause();
    await LiveBridge.receive(null);
    api.close();
    api = Api(api.base);
    routes.clear();
    _pending.clear();
    await _save();
    if (Platform.isAndroid) {
      LiveBridge.channel.setMethodCallHandler(null);
      try {
        await LiveBridge.channel.invokeMethod<void>('clear');
      } on PlatformException {
        // Expired notifications cannot act on this detached inbox.
      }
    }
    _update();
  }

  @override
  void dispose() {
    if (closed) return;
    closed = true;
    if (paired && Platform.isAndroid) {
      LiveBridge.channel.setMethodCallHandler(null);
    }
    pause();
    push.dispose();
    if (id.isNotEmpty) api.close();
    super.dispose();
  }
}
