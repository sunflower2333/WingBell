import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:permission_handler/permission_handler.dart';

import 'about.dart';
import 'app_update.dart';
import 'chat_composer.dart';
import 'conversation.dart';
import 'conversation_avatar.dart';
import 'device_manager.dart';
import 'feather_bell.dart';
import 'glass_chrome.dart';
import 'inbox.dart';
import 'key_manager.dart';
import 'live.dart';
import 'message_markdown.dart';
import 'message_thread.dart';
import 'pairing_scanner.dart';
import 'peer_groups.dart';
import 'reply_bar.dart';
import 'server_update.dart';
import 'user_manager.dart';

class SystemPalette {
  const SystemPalette(this.tones);
  final List<int> tones;

  static Future<SystemPalette?> read() async {
    if (!Platform.isAndroid) return null;
    try {
      final values = await const MethodChannel(
        'wingbell/theme',
      ).invokeListMethod<int>('tones');
      if (values != null && values.length == 12) return SystemPalette(values);
    } on PlatformException {
      // Use the default theme when system colors are unavailable.
    } on MissingPluginException {
      return null;
    }
    return null;
  }

  ColorScheme scheme(Brightness brightness) {
    // Each Android accent family supplies tones 40, 80, 90 and 30.
    final dark = brightness == Brightness.dark;
    Color tone(int family, int light, int night) =>
        Color(tones[family * 4 + (dark ? night : light)]);
    return ColorScheme.fromSeed(
      seedColor: Color(tones.first),
      brightness: brightness,
      primary: tone(0, 0, 1),
      primaryContainer: tone(0, 2, 3),
      secondary: tone(1, 0, 1),
      secondaryContainer: tone(1, 2, 3),
      tertiary: tone(2, 0, 1),
      tertiaryContainer: tone(2, 2, 3),
    );
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  Inbox? box;
  try {
    box = await Inbox.restore();
  } on Object {
    /* The user can pair again if the local key was lost. */
  }
  runApp(
    WingBell(
      initial: box,
      showSetup: await needsSetup(box),
      palette: await SystemPalette.read(),
    ),
  );
}

// Existing sessions include unpaired inboxes retained for offline reading.
Future<bool> needsSetup(Inbox? existing) async {
  if (existing != null) return false;
  try {
    return await storage.read(key: 'setupSkipped') != 'yes';
  } on Object {
    return true;
  }
}

class WingBell extends StatefulWidget {
  const WingBell({
    super.key,
    this.initial,
    this.palette,
    this.showSetup = false,
    this.updates,
  });
  final AppUpdates? updates;
  final bool showSetup;
  final SystemPalette? palette;
  final Inbox? initial;
  @override
  State<WingBell> createState() => _WingBellState();
}

class _WingBellState extends State<WingBell> with WidgetsBindingObserver {
  late Inbox? box;
  late final updates = widget.updates ?? AppUpdates();
  late bool setup = widget.showSetup && widget.initial == null;

  void acceptDevice(Inbox next) {
    final previous = box;
    setState(() {
      box = next;
      setup = false;
    });
    previous?.dispose();
    next.start(first: true);
  }

  Future<void> skipSetup() async {
    setState(() => setup = false);
    try {
      await storage.write(key: 'setupSkipped', value: 'yes');
    } on Object {
      // The inbox remains available even if storage is temporarily locked.
    }
  }

  static const taps = MethodChannel('wingbell/notificationTap');
  final navigator = GlobalKey<NavigatorState>();
  final mail = GlobalKey<_MailState>();
  late SystemPalette? palette = widget.palette;

  Future<void> refreshPalette() async {
    final colors = await SystemPalette.read();
    if (mounted &&
        colors != null &&
        !listEquals(colors.tones, palette?.tones)) {
      setState(() => palette = colors);
    }
  }

  Future<void> openQuestion() async {
    final target = await taps.invokeMethod<String>('takeQuestion');
    final nav = navigator.currentState;
    if (target == null || nav == null || !mounted) return;
    final parts = target.split('/');
    if (parts.length != 2) return;
    final inbox = box;
    if (inbox == null || !inbox.connectedDevice || parts.first != inbox.id) {
      return;
    }
    final id = int.tryParse(parts.last);
    if (id == null) return;
    final item = inbox.items
        .where(
          (m) =>
              m['display'] == 'question' && m['id'] == id && m['expires'] > now,
        )
        .firstOrNull;
    nav.popUntil((route) => route.isFirst);
    mail.currentState?.showQuestion(item);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    box = widget.initial ?? Inbox.empty();
    final visible =
        !Platform.isAndroid ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    box?.start(foreground: visible);
    if ((Platform.isAndroid && visible) ||
        Platform.isIOS ||
        widget.updates != null) {
      updates.check();
    }
    if (Platform.isAndroid) {
      taps.setMethodCallHandler((call) async {
        if (call.method == 'open') await openQuestion();
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) openQuestion();
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (Platform.isAndroid) taps.setMethodCallHandler(null);
    updates.dispose();
    box?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      refreshPalette();
      if (Platform.isAndroid || Platform.isIOS || widget.updates != null) {
        updates.check();
      }
      box?.start();
      if (Platform.isAndroid) openQuestion();
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      box?.background();
    }
  }

  ThemeData theme(Brightness b) {
    final cs =
        palette?.scheme(b) ??
        ColorScheme.fromSeed(seedColor: const Color(0xff6251cd), brightness: b);
    return ThemeData(
      colorScheme: cs,
      useMaterial3: true,
      scaffoldBackgroundColor: cs.surface,
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: cs.surfaceContainerLow,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: cs.surface,
        scrolledUnderElevation: 0,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    navigatorKey: navigator,
    builder: (_, child) => UpdateScope(notifier: updates, child: child!),
    title: '羽铃',
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    debugShowCheckedModeBanner: false,
    theme: theme(Brightness.light),
    darkTheme: theme(Brightness.dark),
    home: setup
        ? PairView(previous: box!, onSkip: skipSetup, onPaired: acceptDevice)
        : Mail(key: mail, box: box!, onPair: acceptDevice),
  );
}

class PairView extends StatefulWidget {
  const PairView({
    super.key,
    required this.previous,
    this.confirmReplacement,
    this.onSkip,
    this.onPaired,
  });
  final VoidCallback? onSkip;
  final ValueChanged<Inbox>? onPaired;
  final Inbox previous;
  final Future<bool> Function()? confirmReplacement;
  @override
  State<PairView> createState() => _PairViewState();
}

class _PairViewState extends State<PairView> {
  final server = TextEditingController(), code = TextEditingController();
  bool busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    if (widget.onSkip != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && Theme.of(context).platform == TargetPlatform.android) {
          _showBatteryReminder();
        }
      });
    }
  }

  Future<void> _showBatteryReminder() async {
    const key = 'batteryReminderShown';
    try {
      if (await storage.read(key: key) == 'yes') return;
    } on Object {
      // Leave setup usable if secure storage is temporarily unavailable.
      return;
    }
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final choice = showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.battery_saver_outlined),
        title: const Text('避免错过消息'),
        content: const Text(
          '请在羽铃的「耗电管理」或「电池」中选择「完全允许后台行为」或「不受限制」。'
          '这有助于及时收到消息和任务进度，但可能会增加耗电。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('暂不设置'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('去设置'),
          ),
        ],
      ),
    );
    try {
      await storage.write(key: key, value: 'yes');
    } on Object {
      // The user's choice still works if the reminder cannot be saved.
    }
    if (await choice != true || !mounted) return;
    // Vendor background controls are on the app details page.
    try {
      if (await openAppSettings()) return;
    } on PlatformException {
      // Show the manual route below.
    }
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请长按羽铃图标，进入「应用详情」设置后台运行权限')));
    }
  }

  @override
  void dispose() {
    server.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> scan() async {
    FocusScope.of(context).unfocus();
    final invite = await Navigator.push<PairingInvite>(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => const ScanView(),
      ),
    );
    if (invite == null || !mounted) return;
    server.text = invite.server.toString();
    code.text = invite.code;
    setState(() => error = null);
  }

  Future<void> submit() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (widget.previous.paired) {
        // Opening the scanner or canceling photo selection must keep the session.
        serverUri(server.text);
        if (!validPairingCode(code.text.trim())) throw const FormatException();
        final confirmed = await widget.confirmReplacement?.call();
        if (!mounted) return;
        if (confirmed != true) {
          setState(() => busy = false);
          return;
        }
      }
      final b = await Inbox.pair(server.text, code.text, widget.previous);
      if (widget.previous.paired) {
        // A replacement invitation may already have revoked this session.
        try {
          await widget.previous.unlink(replaced: true);
        } on Object {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('已完成新配对。旧配对可能仍然有效，请在原账号的设备列表中核对。')),
            );
          }
        }
      }
      if (!mounted) {
        b.dispose();
        return;
      }
      if (widget.onPaired != null) {
        widget.onPaired!(b);
      } else {
        Navigator.pop(context, b);
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = e is FormatException
              ? '请检查 HTTPS 地址和配对码'
              : e is ApiError && e.status == 403
              ? '配对码无效或已过期'
              : e is ApiError && e.status == 429
              ? '请求过于频繁，请稍后重试'
              : e is ApiError && e.status >= 500
              ? '服务器或临时通道不可用（${e.status}）'
              : '无法配对，请检查网络和服务器地址';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) =>
      PopScope(canPop: !busy, child: pairingForm(context));

  Widget pairingForm(BuildContext context) {
    final t = Theme.of(context), cs = t.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.onSkip == null ? '连接服务器' : '配对设备'),
        actions: [
          if (widget.onSkip != null)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: TextButton(
                onPressed: busy ? null : widget.onSkip,
                child: const Text('跳过'),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Center(child: FeatherBell(size: 88)),
                  const SizedBox(height: 8),
                  Text(
                    '羽铃',
                    textAlign: TextAlign.center,
                    style: t.textTheme.headlineLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                      letterSpacing: -1,
                    ),
                  ),
                  const SizedBox(height: 24),
                  OutlinedButton.icon(
                    onPressed: busy ? null : scan,
                    icon: const Icon(Icons.qr_code_scanner),
                    label: const Text('扫描配对二维码'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(52),
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 18),
                    child: Row(
                      children: [
                        Expanded(child: Divider()),
                        Padding(
                          padding: EdgeInsets.symmetric(horizontal: 14),
                          child: Text('或手动填写'),
                        ),
                        Expanded(child: Divider()),
                      ],
                    ),
                  ),
                  TextField(
                    controller: server,
                    autocorrect: false,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                      labelText: '服务器地址',
                      hintText: 'https://push.example.com',
                      prefixIcon: Icon(Icons.dns_outlined),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: code,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    autocorrect: false,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: '配对码',
                      prefixIcon: Icon(Icons.key_rounded),
                    ),
                  ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(error!, style: TextStyle(color: cs.error)),
                    ),
                  const SizedBox(height: 20),
                  FilledButton(
                    onPressed: busy ? null : submit,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(54),
                    ),
                    child: Text(busy ? '正在配对…' : '确认配对'),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '请先核对服务器地址。配对成功后自动识别权限。',
                    textAlign: TextAlign.center,
                    style: t.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class Mail extends StatefulWidget {
  const Mail({
    super.key,
    required this.box,
    this.onPair,
    this.archived = false,
  });
  final Inbox box;
  final ValueChanged<Inbox>? onPair;
  final bool archived;
  @override
  State<Mail> createState() => _MailState();
}

class _MailState extends State<Mail> {
  int tab = 0;

  void switchTab(int value) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      tab = value;
      session = null;
      replying = anchor = null;
      _selected.clear();
      _sessions.clear();
      _resetSearch();
    });
  }

  void endSearch() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(_resetSearch);
  }

  void _resetSearch() {
    _reading = null;
    search = false;
    query = '';
    _searchDay = null;
    _searchText.clear();
  }

  Future<void> _pickDay(List<Json> items) async {
    if (items.isEmpty) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final days = items.map(messageDay).toSet();
    final current = (session, tab, box);
    final picked = await showDatePicker(
      context: context,
      helpText: '按日期查找',
      cancelText: '取消',
      confirmText: '确定',
      firstDate: messageDay(items.last),
      lastDate: messageDay(items.first),
      initialDate: days.contains(_searchDay)
          ? _searchDay
          : messageDay(items.first),
      selectableDayPredicate: days.contains,
    );
    if (!mounted ||
        !search ||
        picked == null ||
        current != (session, tab, box)) {
      return;
    }
    setState(() => _searchDay = picked);
  }

  String? session;
  String query = '';
  DateTime? _searchDay;
  bool search = false;
  Inbox get box => widget.box;
  final _selected = <int>{};
  final _sessions = <String>{};
  final _drafts = <String, ChatDraft>{};
  final _searchText = TextEditingController();
  Timer? _undoTimer;
  VoidCallback? _undo;
  String _undoLabel = '';
  int? replying;
  int? anchor;
  int? _reading;

  @override
  void didUpdateWidget(Mail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.box != box) {
      _drafts.clear();
      _undoTimer?.cancel();
      _undo = null;
      tab = 0;
      _selected.clear();
      _sessions.clear();
      session = null;
      anchor = replying = null;
      _resetSearch();
    }
  }

  void showQuestion(Json? item, {bool fromList = false}) {
    if (item == null || item['expires'] <= now) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('消息已删除或已过期')));
      return;
    }
    if (fromList) {
      if (search) FocusManager.instance.primaryFocus?.unfocus();
      setState(() {
        replying = item['answered'] == true ? null : item['id'];
      });
      box.read(item);
      return;
    }
    box.read(item);
    setState(() {
      _selected.clear();
      _sessions.clear();
      _resetSearch();
      tab = 0;
      session = sessionIdOf(item);
      anchor = item['id'];
      replying = item['answered'] == true ? null : anchor;
    });
  }

  @override
  void dispose() {
    _undoTimer?.cancel();
    _searchText.dispose();
    super.dispose();
  }

  void toggle(Json message) {
    FocusScope.of(context).unfocus();
    replying = null;
    final id = message['id'] as int;
    setState(() {
      if (!_selected.add(id)) _selected.remove(id);
    });
  }

  String _roomTitle(String key, List<Json> rows) =>
      box.chatGroups[key]?['name'] ?? sessionLabel(channelOf(rows.first));

  Future<void> _group([Json? group]) async {
    final source = box;
    final result = await editGroup(
      context,
      source,
      selected: _sessions.toSet(),
      group: group,
    );
    if (!mounted || source != box || result == null) return;
    if (result.isEmpty) {
      switchTab(0);
    } else {
      selectSession(result);
    }
  }

  void toggleSession(String name) {
    setState(() {
      if (!_sessions.add(name)) _sessions.remove(name);
    });
  }

  void clearSelection() => setState(() {
    _selected.clear();
    _sessions.clear();
  });

  Future<void> deleteSelected() async {
    final ids = Set<int>.of(_selected);
    clearSelection();
    await deleteMessages(ids);
  }

  Future<void> deleteSessions(Map<String, List<Json>> groups) async {
    final names = _sessions.toSet();
    final source = box;
    // Take a snapshot before confirmation. Never include a newer delivery.
    final ids = {
      for (final name in names)
        for (final m in groups[name]!) m['id'] as int,
    };
    final description = names.length == 1
        ? '「${_roomTitle(names.single, groups[names.single]!)}」'
        : '这 ${names.length} 个会话';
    final cs = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('删除会话？'),
        content: Text('将从本机删除$description中的 ${ids.length} 条消息。服务器上的记录会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: cs.error,
              foregroundColor: cs.onError,
            ),
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('删除会话'),
          ),
        ],
      ),
    );
    if (!mounted || box != source || confirmed != true) return;
    clearSelection();
    await deleteMessages(ids, sessions: names.length);
  }

  void _hideUndo() {
    _undoTimer?.cancel();
    if (_undo != null) setState(() => _undo = null);
  }

  Future<void> deleteMessages(Set<int> ids, {int? sessions}) async {
    final source = box;
    final previous = session;
    final messenger = ScaffoldMessenger.of(context);
    _hideUndo();
    try {
      final removed = await source.removeLocal(ids);
      if (!mounted || box != source) return;
      final groups = sessionGroups(box.items, box.chatGroups);
      final fallback = groups.containsKey(previous) ? previous : null;
      if (removed.isEmpty) {
        messenger.showSnackBar(const SnackBar(content: Text('消息已更新或已移除')));
        return;
      }
      Future<void> restore() async {
        if (!mounted || box != source || _undo != restore) return;
        _hideUndo();
        try {
          final restored = await source.restoreLocal(removed);
          if (!mounted || box != source) return;
          if (restored > 0 &&
              previous != fallback &&
              tab == 0 &&
              session == fallback &&
              !search &&
              _selected.isEmpty &&
              sessionGroups(box.items, box.chatGroups).containsKey(previous)) {
            setState(() => session = previous);
          }
          if (restored < removed.length) {
            messenger.showSnackBar(
              const SnackBar(content: Text('部分消息已过期或已有新进度')),
            );
          }
        } on FileSystemException {
          if (mounted && box == source) {
            messenger.showSnackBar(
              const SnackBar(content: Text('恢复失败，请检查存储空间')),
            );
          }
        }
      }

      _undoTimer?.cancel();
      setState(() {
        _undo = restore;
        _undoLabel = sessions == null
            ? '已删除 ${removed.length} 条消息'
            : '已删除 $sessions 个会话';
      });
      if (!MediaQuery.accessibleNavigationOf(context)) {
        _undoTimer = Timer(const Duration(seconds: 4), _hideUndo);
      }
    } on FileSystemException {
      if (mounted && box == source) {
        messenger.showSnackBar(const SnackBar(content: Text('删除失败，请检查存储空间')));
      }
    }
  }

  Widget? _undoNotice(ColorScheme colors) {
    final undo = _undo;
    if (undo == null) return null;
    final pill = Material(
      color: colors.inverseSurface,
      elevation: 3,
      shape: const StadiumBorder(),
      child: Padding(
        padding: const EdgeInsets.only(left: 16, right: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                _undoLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: colors.onInverseSurface),
              ),
            ),
            TextButton(
              onPressed: undo,
              style: TextButton.styleFrom(
                foregroundColor: colors.inversePrimary,
              ),
              child: const Text('撤销'),
            ),
          ],
        ),
      ),
    );
    return Dismissible(
      key: ObjectKey(undo),
      resizeDuration: null,
      onDismissed: (_) {
        if (_undo == undo) _hideUndo();
      },
      child: Semantics(
        liveRegion: true,
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          builder: (_, t, child) => Opacity(opacity: t, child: child),
          child: pill,
        ),
      ),
    );
  }

  void open(Json m) {
    if (box.connectedDevice && m['display'] == 'question') {
      showQuestion(m, fromList: true);
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _reading = m['id']);
    box.read(m);
  }

  void _closeMessage() => setState(() => _reading = null);

  Widget _messageBody(
    BuildContext context,
    Json m,
    EdgeInsets insets,
  ) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 760),
      child: ListView(
        key: ValueKey(m['id']),
        primary: false,
        padding: insets + const EdgeInsets.fromLTRB(22, 18, 22, 32),
        children: [
          if (m['peer_from'] != null) PeerMessageHeader(box: box, message: m),
          Text(
            m['peer_subject'] ?? m['title'],
            style: Theme.of(
              context,
            ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 10),
          Text(
            timeLabel(m['created']),
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const Divider(height: 36),
          if (m['mentions'] case final List names when names.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                names.map((name) => '@$name').join('  '),
                style: TextStyle(color: Theme.of(context).colorScheme.primary),
              ),
            ),
          if (m['quote'] case final Json quote)
            QuotePreview(
              author: quote['author'] == 'user' ? '我' : quote['author'],
              text: quote['text'],
            ),
          MessageMarkdown(m['body'], image: m['image_base64']),
        ],
      ),
    ),
  );

  Future<void> pairDevice() async {
    final next = await Navigator.push<Inbox>(
      context,
      MaterialPageRoute(
        builder: (_) => PairView(
          previous: box,
          confirmReplacement: () => unlink(replacing: true),
        ),
      ),
    );
    if (next != null && mounted) {
      Navigator.popUntil(context, (route) => route.isFirst);
      widget.onPair?.call(next);
    }
  }

  Future<void> openArchive(Json info) async {
    final archive = await Inbox.fromSession(info);
    if (!mounted) {
      archive.dispose();
      return;
    }
    final route = MaterialPageRoute<void>(
      builder: (_) => Mail(box: archive, archived: true),
    );
    await Navigator.push(context, route);
    await route.completed;
    archive.dispose();
  }

  Future<bool> unlink({bool replacing = false}) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(replacing ? '重新配对？' : '解除配对？'),
        content: Text(
          replacing
              ? '新配对成功后将解除本机原有配对，历史消息会保留。'
              : '将停止接收新消息。已保存在本机的消息仍可查看、搜索和删除。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(replacing ? '继续配对' : '解除配对'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return false;
    if (replacing) return true;
    try {
      await box.unlink();
    } on Object {
      if (!mounted) return false;
      final local = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('无法联系服务器'),
          content: const Text('仅在本机解除会保留历史消息。服务器上的设备凭据可能仍然有效。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('仅在本机解除'),
            ),
          ],
        ),
      );
      if (local != true || !mounted) return false;
      try {
        await box.unlink(localOnly: true);
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('保存失败，请稍后重试')));
        }
        return false;
      }
    }
    if (mounted) switchTab(0);
    return true;
  }

  Widget settings(BuildContext context, EdgeInsets insets) {
    final theme = Theme.of(context);
    Widget group(String title, List<Widget> items) => Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
            child: Text(
              title,
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
          ),
          Material(
            color: theme.brightness == Brightness.dark
                ? theme.colorScheme.surfaceContainerHigh
                : theme.colorScheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(22),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final (index, item) in items.indexed) ...[
                  if (index > 0)
                    Divider(
                      height: 1,
                      indent: 56,
                      endIndent: 16,
                      color: theme.colorScheme.outlineVariant.withValues(
                        alpha: 0.5,
                      ),
                    ),
                  item,
                ],
              ],
            ),
          ),
        ],
      ),
    );
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView(
          key: const PageStorageKey('settings'),
          padding: insets + const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            group('设备配对', [
              ListTile(
                leading: const Icon(Icons.link_rounded),
                title: Text(box.paired ? '重新配对' : '配对设备'),
                subtitle: Text(
                  box.paired ? '保留本机记录并更换连接' : '扫描二维码或输入服务器地址和配对码',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: pairDevice,
              ),

              if (box.paired)
                ListTile(
                  leading: const Icon(Icons.link_off),
                  title: const Text('解除配对'),
                  onTap: () => unlink(),
                ),
            ]),
            if (box.connectedDevice)
              group('账号与访问', [
                ListTile(
                  leading: const Icon(Icons.devices_outlined),
                  title: const Text('我的设备'),
                  subtitle: const Text('查看已配对设备，移除旧设备'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => MyDevices(box: box),
                    ),
                  ),
                ),
                if (box.admin)
                  ListTile(
                    leading: const Icon(Icons.manage_accounts_outlined),
                    title: const Text('用户管理'),
                    subtitle: const Text('管理用户、设备和配对码'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => UserManager(box: box),
                      ),
                    ),
                  ),

                ListTile(
                  leading: const Icon(Icons.key_rounded),
                  title: const Text('MCP 密钥管理'),
                  subtitle: const Text('创建和撤销我的密钥'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => KeyManager(box: box),
                    ),
                  ),
                ),
              ]),
            if (box.paired) ...[
              group('消息与通知', [
                ListTile(
                  leading: const Icon(Icons.notifications_outlined),
                  title: Text(box.push.allowed ? '系统通知已允许' : '系统通知未授权'),
                  subtitle: Text(
                    box.routes.isEmpty
                        ? Platform.isAndroid
                              ? '通过羽铃后台服务接收消息'
                              : '暂无可用系统推送通道，打开应用时可同步'
                        : box.routes.map((v) => v.toUpperCase()).join(' → '),
                  ),
                  onTap: () => openAppSettings(),
                ),
                if (Platform.isAndroid) ...[
                  ListTile(
                    leading: const Icon(Icons.track_changes_outlined),
                    title: const Text('实时更新设置'),
                    onTap: () =>
                        LiveBridge.channel.invokeMethod<void>('settings'),
                  ),
                  ListTile(
                    leading: const Icon(Icons.quickreply_outlined),
                    title: const Text('横幅与快捷回复设置'),
                    onTap: () =>
                        LiveBridge.channel.invokeMethod<void>('alertSettings'),
                  ),
                ],
                SwitchListTile(
                  secondary: const Icon(Icons.visibility_off_outlined),
                  title: const Text('隐藏通知正文'),
                  subtitle: const Text('只在收件箱显示消息内容'),
                  value: box.private,
                  onChanged: (v) async {
                    setState(() => box.private = v);
                    await box.configure();
                  },
                ),

                ListTile(
                  leading: const Icon(Icons.sync),
                  title: const Text('重新检测推送通道'),
                  onTap: () => box.push.register(prompt: true),
                ),
                if (Platform.isAndroid)
                  ListTile(
                    leading: const Icon(Icons.battery_saver_outlined),
                    title: const Text('忽略电池优化'),
                    subtitle: const Text('在系统设置中允许羽铃在后台接收消息'),
                    trailing: const Icon(Icons.open_in_new_rounded, size: 20),
                    onTap: () async {
                      try {
                        await LiveBridge.channel.invokeMethod<void>(
                          'batterySettings',
                        );
                      } on PlatformException {
                        await openAppSettings();
                      }
                    },
                  ),
              ]),
              group('服务器', [
                if (box.admin)
                  ListTile(
                    leading: const Icon(Icons.system_update_alt_rounded),
                    title: const Text('后端更新'),
                    subtitle: const Text('检查并安装最新正式版'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => ServerUpdate(box: box),
                      ),
                    ),
                  ),

                ListTile(
                  leading: const Icon(Icons.dns_outlined),
                  title: Text(box.api.base.toString()),
                  subtitle: SelectableText(box.id),
                ),
                ListTile(
                  leading: const Icon(Icons.hub_outlined),
                  title: Text(box.online ? '实时连接正常' : '实时连接已断开'),
                  subtitle: Text(box.revoked ? '设备权限已撤销' : 'WebSocket · HTTPS'),
                ),
              ]),
            ],
            if (box.archives.isNotEmpty)
              group('本机历史', [
                for (final info in box.archives)
                  ListTile(
                    leading: const Icon(Icons.history_rounded),
                    title: Text(Uri.parse(info['url']).host),
                    subtitle: Text(info['id']),
                    onTap: () => openArchive(info),
                  ),
              ]),
            group('应用', [
              ListTile(
                leading: const Icon(Icons.info_outline_rounded),
                title: const Text('关于'),
                trailing: const UpdateHint(chevron: true),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => const AboutFeatherBell(),
                  ),
                ),
              ),
            ]),
          ],
        ),
      ),
    );
  }

  void selectSession(String name) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      tab = 0;
      _sessions.clear();
      _selected.clear();
      _resetSearch();
      session = name;
      replying = anchor = null;
    });
  }

  Widget conversations(
    BuildContext context,
    Map<String, List<Json>> groups,
    EdgeInsets insets,
  ) {
    if (groups.isEmpty) return timeline(context, const [], insets);
    final cs = Theme.of(context).colorScheme;
    final names = groups.keys.toList();
    bool highlighted(int index) => _sessions.isEmpty
        ? names[index] == session
        : _sessions.contains(names[index]);
    bool joined(int index) =>
        index >= 0 &&
        index + 1 < names.length &&
        highlighted(index) &&
        highlighted(index + 1);

    final list = ListView.separated(
      key: const PageStorageKey('conversations'),
      padding: insets + const EdgeInsets.fromLTRB(8, 6, 8, 14),
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: names.length,
      separatorBuilder: (_, index) {
        // Preserve row positions as selection changes. The outer rounded
        // edges of a highlighted block don't need an inset rule.
        if (highlighted(index) != highlighted(index + 1)) {
          return const SizedBox(height: 1);
        }
        if (highlighted(index)) {
          return Divider(
            height: 1,
            thickness: 1,
            color: Color.alphaBlend(
              cs.onSecondaryContainer.withValues(alpha: .12),
              ConversationRow.selectionColor(cs),
            ),
          );
        }
        return Divider(
          height: 1,
          indent: 82,
          endIndent: 16,
          color: cs.outlineVariant.withValues(alpha: .55),
        );
      },
      itemBuilder: (context, index) {
        final name = names[index];
        final rows = groups[name]!;
        final last = rows.firstOrNull;
        final chat = box.chatGroups[name];
        final isGroup = name.startsWith('peer/');
        final members = chat?['members'] as List? ?? const [];
        return ConversationRow(
          key: ValueKey(name),
          name: _roomTitle(name, rows),
          avatar: isGroup ? box.groupAvatar(chat) : box.avatarFor(last!),
          title: last?['title'] ?? '${members.length} 位成员',
          body: last?['body'] ?? members.map((e) => e['channel']).join('、'),
          time: timeLabel(last?['created'] ?? chat!['created']),
          unread: rows.where((m) => m['read'] != true).length,
          selected: _sessions.contains(name),
          active: session == name && _sessions.isEmpty,
          joinPrevious: joined(index - 1),
          joinNext: joined(index),
          onTap: () =>
              _sessions.isEmpty ? selectSession(name) : toggleSession(name),
          onLongPress: () => toggleSession(name),
        );
      },
    );
    return Material(
      color: cs.brightness == Brightness.dark
          ? cs.surface
          : cs.surfaceContainerLowest,
      child: box.connectedDevice && !widget.archived
          ? RefreshIndicator(
              onRefresh: box.sync,
              edgeOffset: insets.top,
              child: list,
            )
          : list,
    );
  }

  Widget timeline(
    BuildContext context,
    List<Json> found,
    EdgeInsets insets, {
    bool pendingPreview = false,
  }) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final cardColor = cs.brightness == Brightness.dark
        ? cs.surfaceContainerHigh
        : cs.surfaceContainerLowest;
    final inRoom = !pendingPreview && session != null;
    final pageTab = pendingPreview ? 1 : tab;
    final showOrigin = !inRoom;
    final activeGroup = box.chatGroups[session];
    final today = DateUtils.dateOnly(DateTime.now());
    final connected = box.connectedDevice && !widget.archived;
    final hasComposer =
        inRoom &&
        connected &&
        !search &&
        (!session!.startsWith('peer/') || activeGroup != null);
    Widget refreshable(Widget child) {
      if (!connected) return child;
      if (!inRoom) {
        return RefreshIndicator(
          onRefresh: box.sync,
          edgeOffset: insets.top,
          child: child,
        );
      }
      if (search) return child;
      return ThreadRefresh(
        key: ValueKey(session),
        onRefresh: box.sync,
        bottom: insets.bottom,
        child: child,
      );
    }

    if (found.isEmpty) {
      final filtering =
          !pendingPreview && (query.isNotEmpty || _searchDay != null);
      final hint = filtering
          ? (_searchDay == null ? '换个关键词试试' : '更换日期或清除日期筛选')
          : widget.archived
          ? null
          : activeGroup != null
          ? (activeGroup['members'] as List).map((m) => m['channel']).join('、')
          : box.connectedDevice
          ? (inRoom ? null : '下拉刷新')
          : '配对设备以获取消息';
      final empty = CustomScrollView(
        key: ValueKey('empty/$pageTab'),
        physics: const AlwaysScrollableScrollPhysics(),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Align(
              alignment: const Alignment(0, -0.18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    filtering
                        ? Icons.search_off_rounded
                        : pageTab == 1
                        ? Icons.done_all_rounded
                        : Icons.inbox_outlined,
                    size: 56,
                    color: cs.primary,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    filtering
                        ? '没有找到匹配的消息'
                        : pageTab == 1
                        ? '暂无待回复的消息'
                        : activeGroup != null
                        ? '群聊已创建'
                        : '暂无会话',
                    style: theme.textTheme.titleMedium,
                  ),
                  if (hint != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      hint,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (inRoom) ThreadRefresh.footer,
        ],
      );
      return refreshable(empty);
    }

    Widget row(BuildContext context, int i) {
      final m = found[i], isNew = m['read'] != true;
      final mine = m['from_user'] == true;
      final mentions = (m['mentions'] as List?) ?? const [];
      final selected = _selected.contains(m['id']);
      final focused = replying == m['id'];
      final expanded = m['display'] == 'question';
      final highlighted = selected || focused;
      final date = messageDay(m);
      final time = DateTime.fromMillisecondsSinceEpoch(
        m['created'] * 1000,
      ).toString().substring(11, 16);
      return ReplyVisibility(
        key: ValueKey(m['id']),
        active: focused,
        insets: insets,
        keyboard: MediaQuery.viewInsetsOf(context).bottom,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (inRoom
                ? i == found.length - 1 || messageDay(found[i + 1]) != date
                : i == 0 || messageDay(found[i - 1]) != date)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 16, 4, 12),
                child: Row(
                  children: [
                    Text(
                      messageDayLabel(date, today),
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Divider(
                        height: 1,
                        color: cs.outlineVariant.withValues(alpha: .6),
                      ),
                    ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: SizedBox(
                width: double.infinity,
                child: Material(
                  color: highlighted
                      ? cs.secondaryContainer
                      : m['from_user'] == true
                      ? Color.alphaBlend(
                          cs.primary.withValues(alpha: .09),
                          cardColor,
                        )
                      : inRoom && cs.brightness == Brightness.dark
                      ? cs.surfaceContainerHighest
                      : cardColor,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: highlighted
                        ? BorderSide(color: cs.primary)
                        : inRoom
                        ? BorderSide(
                            color: cs.onSurface.withValues(alpha: .065),
                          )
                        : BorderSide(color: cs.outlineVariant),
                  ),
                  elevation: 0,
                  animationDuration: const Duration(milliseconds: 180),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onLongPress: () => toggle(m),
                    onTap: () => _selected.isEmpty ? open(m) : toggle(m),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(15, 12, 15, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (m['peer_from'] != null)
                            PeerMessageHeader(box: box, message: m)
                          else if (showOrigin)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Row(
                                children: [
                                  ConversationAvatar(
                                    sessionLabel(channelOf(m)),
                                    avatar: box.avatarFor(m),
                                    size: 26,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      sessionLabel(channelOf(m)),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelLarge
                                          ?.copyWith(
                                            color: cs.primary,
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          Row(
                            crossAxisAlignment: mine
                                ? CrossAxisAlignment.center
                                : CrossAxisAlignment.start,
                            children: [
                              if (_selected.isNotEmpty) ...[
                                Icon(
                                  selected
                                      ? Icons.check_circle_rounded
                                      : Icons.radio_button_unchecked_rounded,
                                  size: 22,
                                  color: selected ? cs.primary : cs.outline,
                                  semanticLabel: selected ? '已选中' : '未选中',
                                ),
                                const SizedBox(width: 10),
                              ],
                              Expanded(
                                child: Text(
                                  m['peer_subject'] ?? m['title'],
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    letterSpacing: 0,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (mine) ...[
                                Icon(
                                  m['peer_received'] == true
                                      ? Icons.done_all_rounded
                                      : Icons.schedule_rounded,
                                  size: 15,
                                  color: cs.onSurfaceVariant,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  m['peer_received'] == true ? '已收到' : '待接收',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ] else
                                const SizedBox(width: 18),
                              if (isNew && _selected.isEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(
                                    top: 8,
                                    right: 5,
                                  ),
                                  child: Icon(
                                    Icons.circle,
                                    size: 8,
                                    color: cs.primary,
                                    semanticLabel: '未读',
                                  ),
                                ),
                              if (!isNew || _selected.isNotEmpty)
                                const SizedBox(width: 13),
                              Padding(
                                padding: EdgeInsets.only(top: mine ? 0 : 4),
                                child: Text(
                                  time,
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (mentions.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                mentions.map((name) => '@$name').join('  '),
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: cs.primary,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          if (m['quote'] case final Json quote)
                            QuotePreview(
                              author: quote['author'] == 'user'
                                  ? '我'
                                  : quote['author'],
                              text: quote['text'],
                            ),
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: m['image_base64'] != null
                                ? ImageSnippet(
                                    body: m['body'],
                                    image: m['image_base64'],
                                    expanded: expanded,
                                  )
                                : Text(
                                    messagePreview(m['body']),
                                    maxLines: expanded
                                        ? null
                                        : inRoom
                                        ? 5
                                        : 3,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      height: 1.5,
                                      color: cs.onSurfaceVariant,
                                    ),
                                  ),
                          ),
                          if (m['display'] == 'live')
                            Padding(
                              padding: const EdgeInsets.only(
                                top: 14,
                                right: 14,
                              ),
                              child: LinearProgressIndicator(
                                value: (m['progress'] ?? 0) / 100,
                              ),
                            ),
                          if (m['display'] == 'question' ||
                              m['priority'] == 'urgent' ||
                              m['priority'] == 'high')
                            Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: Text(
                                m['display'] == 'question'
                                    ? (m['answered'] == true
                                          ? '已回复'
                                          : !box.connectedDevice
                                          ? '历史问题'
                                          : focused
                                          ? '正在回复'
                                          : '点击回复')
                                    : m['priority'] == 'urgent'
                                    ? '紧急'
                                    : '重要',
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: m['priority'] == 'urgent'
                                      ? cs.error
                                      : cs.primary,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return refreshable(
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: inRoom
            ? MessageThread(
                key: ValueKey((session, search, query, _searchDay, anchor)),
                items: found,
                linked: anchor,
                composing: replying != null,
                hasComposer: hasComposer,
                filtering: search,
                insets: insets,
                row: row,
              )
            : CustomScrollView(
                key: PageStorageKey(
                  pendingPreview || (pageTab == 1 && !search && anchor == null)
                      ? 'inbox/pending'
                      : 'inbox/$session/$pageTab/$search/$_searchDay/$anchor',
                ),
                primary: false,
                physics: const AlwaysScrollableScrollPhysics(),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  SliverToBoxAdapter(child: SizedBox(height: insets.top)),
                  SliverList.builder(itemCount: found.length, itemBuilder: row),
                  SliverToBoxAdapter(
                    child: TimelineTail(height: insets.bottom + 12),
                  ),
                ],
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: box,
    builder: (context, _) {
      final groups = sessionGroups(box.items, box.chatGroups);
      final colors = Theme.of(context).colorScheme;
      final background = colors.brightness == Brightness.dark
          ? colors.surface
          : colors.surfaceContainerLow;
      if (session != null && !groups.containsKey(session)) {
        session = null;
        _resetSearch();
      }
      final inRoom = session != null;
      final canCompose =
          inRoom &&
          box.connectedDevice &&
          !widget.archived &&
          (!session!.startsWith('peer/') ||
              box.chatGroups.containsKey(session));
      final overview = tab == 0 && !inRoom && !search;
      final size = MediaQuery.sizeOf(context);
      final wide = size.width >= 840 && size.width > size.height;
      if (!wide && !overview) _sessions.clear();
      bool needsReply(Json m) =>
          m['display'] == 'question' &&
          m['answered'] != true &&
          m['expires'] > now;
      final pending = widget.archived || !box.connectedDevice
          ? const <Json>[]
          : box.items.where(needsReply).toList();
      final items = inRoom
          ? groups[session]!
          : tab == 1
          ? ([...pending]..sort(recentFirst))
          : search
          ? ([...box.items]..sort(recentFirst))
          : const <Json>[];
      final found = items.where((m) {
        if (_searchDay != null && messageDay(m) != _searchDay) return false;
        return query.isEmpty ||
            (!inRoom &&
                sessionLabel(channelOf(m)).toLowerCase().contains(query)) ||
            '${m['title']} ${m['body']}'.toLowerCase().contains(query);
      }).toList();
      final reading = _reading == null
          ? null
          : found.where((item) => item['id'] == _reading).firstOrNull;
      if (reading == null) _reading = null;
      if (anchor != null && !found.any((m) => m['id'] == anchor)) anchor = null;
      final target = found
          .where(
            (m) =>
                box.connectedDevice &&
                m['id'] == replying &&
                m['answered'] != true &&
                m['expires'] > now,
          )
          .firstOrNull;
      if (target == null) replying = null;
      final visible = found.map((m) => m['id'] as int).toSet();
      _selected.retainAll(visible);
      _sessions.retainAll(groups.keys.toSet());
      final choosingSessions = _sessions.isNotEmpty;
      final count = choosingSessions ? _sessions.length : _selected.length;
      final selecting = count > 0;
      final all = count == (choosingSessions ? groups.length : visible.length);
      void toggleAll() {
        setState(() {
          if (all) {
            _sessions.clear();
            _selected.clear();
          } else if (choosingSessions) {
            _sessions.addAll(groups.keys);
          } else {
            _selected.addAll(visible);
          }
        });
      }

      final sessionMessages = _sessions.expand((name) => groups[name]!);
      final selectionActions = choosingSessions
          ? <Widget>[
              SessionSelectionMenu(
                all: all,
                onToggleAll: toggleAll,
                onDelete: () => deleteSessions(groups),
                onCreateGroup:
                    !widget.archived &&
                        box.connectedDevice &&
                        _sessions.every((s) => !s.startsWith('peer/'))
                    ? () => _group()
                    : null,
                onMarkRead: sessionMessages.any((m) => m['read'] != true)
                    ? () {
                        box.readAll(sessionMessages);
                        clearSelection();
                      }
                    : null,
              ),
            ]
          : <Widget>[
              if (canCompose && _selected.length == 1)
                chromeButton(Icons.format_quote_rounded, '引用消息', () {
                  final selected = items.firstWhere(
                    (m) => m['id'] == _selected.single,
                  );
                  setState(() {
                    final draft = _drafts.putIfAbsent(session!, ChatDraft.new);
                    draft.quote = selected;
                    replying = null;
                    _selected.clear();
                    _resetSearch();
                  });
                }),
              chromeButton(
                all ? Icons.deselect_rounded : Icons.select_all_rounded,
                all ? '取消全选' : '全选',
                toggleAll,
              ),
              chromeButton(
                Icons.delete_outline_rounded,
                '删除所选消息',
                deleteSelected,
              ),
            ];
      final closeSelection = chromeButton(
        Icons.close_rounded,
        '退出选择',
        clearSelection,
      );
      final backToSettings = widget.archived
          ? chromeButton(
              Icons.arrow_back_rounded,
              '返回设置',
              () => Navigator.pop(context),
            )
          : null;
      final title = widget.archived ? '本机历史' : '会话';
      final selectInPanel = selecting && !(wide && choosingSessions);

      void startSearch({bool global = false}) {
        setState(() {
          replying = anchor = null;
          if (global || tab == 2) {
            tab = 0;
            session = null;
          }
          _resetSearch();
          search = true;
        });
      }

      final undoNotice = _undoNotice(colors);
      // Share the title slot when possible. Leave selection and search controls
      // available while undo is still active.
      final headerBusy = wide ? choosingSessions : selecting || search;
      final detail = GlassChrome(
        notice: !wide && !headerBusy ? undoNotice : null,
        key: const ValueKey('reader'),
        hideHeader: wide && overview,
        title: reading != null && !inRoom
            ? sessionLabel(channelOf(reading))
            : selectInPanel
            ? (choosingSessions ? '已选 $count 个会话' : '已选 $count 条')
            : tab == 2
            ? '设置'
            : tab == 1
            ? '待回复'
            : inRoom
            ? _roomTitle(session!, items)
            : title,
        leading: reading != null
            ? chromeButton(Icons.arrow_back_rounded, '返回', _closeMessage)
            : selectInPanel
            ? closeSelection
            : search
            ? chromeButton(Icons.arrow_back_rounded, '关闭搜索', endSearch)
            : wide
            ? null
            : inRoom
            ? chromeButton(Icons.arrow_back_rounded, '返回会话', () => switchTab(0))
            : backToSettings,
        tab: tab,
        pending: pending.length,
        middleTab: (insets) => ColoredBox(
          color: background,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: timeline(
                context,
                [...pending]..sort(recentFirst),
                insets,
                pendingPreview: true,
              ),
            ),
          ),
        ),
        page: inRoom ? 1 : 0,
        section: session,
        onSelect:
            wide ||
                widget.archived ||
                inRoom ||
                selecting ||
                search ||
                reading != null
            ? null
            : switchTab,
        onSearch:
            reading != null ||
                inRoom ||
                selecting ||
                search ||
                (wide && (overview || tab == 2))
            ? null
            : () => startSearch(),
        actions: selectInPanel
            ? selectionActions
            : [
                if (inRoom && !search && reading == null)
                  ConversationMenu(
                    onGroup:
                        !widget.archived &&
                            box.connectedDevice &&
                            box.chatGroups.containsKey(session)
                        ? () => _group(box.chatGroups[session])
                        : null,
                    onSearch: () => startSearch(),
                    onReadAll: items.any((m) => m['read'] != true)
                        ? () => box.readAll(items)
                        : null,
                  ),
              ],
        searchField: search && !selecting && reading == null
            ? MessageSearchField(
                controller: _searchText,
                hint: inRoom
                    ? '搜索当前会话'
                    : tab == 1
                    ? '搜索待回复消息'
                    : '搜索会话或消息',
                day: _searchDay,
                onPickDay: items.isEmpty ? null : () => _pickDay(items),
                onClearDay: () => setState(() => _searchDay = null),
                onChanged: (v) =>
                    setState(() => query = v.trim().toLowerCase()),
              )
            : null,

        reply: reading != null
            ? null
            : target != null
            ? ReplyBar(
                key: ValueKey(target['id']),
                box: box,
                message: target,
                onClose: () => setState(() => replying = null),
              )
            : canCompose && !search && !selecting
            ? ChatComposer(
                key: ValueKey('compose/$session'),
                box: box,
                source: items.firstOrNull?['id'],
                draft: _drafts.putIfAbsent(session!, ChatDraft.new),
                group: box.chatGroups[session],
              )
            : null,
        content: (insets) {
          if (tab == 2) return settings(context, insets);
          if (wide && overview) {
            return const ConversationCanvas(
              child: Center(
                child: Opacity(opacity: .09, child: FeatherBell(size: 104)),
              ),
            );
          }
          final list = Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: overview
                  ? conversations(context, groups, insets)
                  : timeline(context, found, insets),
            ),
          );
          final pane = overview
              ? list
              : ReaderPane(
                  key: ValueKey((session, tab, search)),
                  article: reading == null
                      ? null
                      : _messageBody(context, reading, insets),
                  child: list,
                );
          if (inRoom) return ConversationCanvas(child: pane);
          return ColoredBox(
            color: overview && colors.brightness == Brightness.light
                ? colors.surfaceContainerLowest
                : background,
            child: pane,
          );
        },
      );
      final leftWidth = (size.width * .35).clamp(320.0, 440.0);
      return PopScope(
        canPop:
            reading == null &&
            !selecting &&
            !search &&
            target == null &&
            tab == 0 &&
            !inRoom,
        onPopInvokedWithResult: (popped, _) {
          if (popped || !mounted) return;
          if (selecting) {
            clearSelection();
          } else if (reading != null) {
            _closeMessage();
          } else if (target != null) {
            setState(() => replying = null);
          } else if (search) {
            endSearch();
          } else if (inRoom || tab != 0) {
            switchTab(0);
          }
        },
        child: Scaffold(
          backgroundColor: background,
          body: Stack(
            fit: StackFit.expand,
            children: [
              Row(
                children: [
                  if (wide) ...[
                    SizedBox(
                      width: leftWidth,
                      child: IgnorePointer(
                        ignoring: _selected.isNotEmpty,
                        child: GlassChrome(
                          key: const ValueKey('session-list'),
                          notice: !headerBusy ? undoNotice : null,
                          title: choosingSessions ? '已选 $count 个会话' : title,
                          leading: choosingSessions
                              ? closeSelection
                              : backToSettings,
                          actions: choosingSessions
                              ? selectionActions
                              : const [],
                          tab: tab,
                          pending: pending.length,
                          onSelect: widget.archived || choosingSessions
                              ? null
                              : switchTab,
                          onSearch: choosingSessions
                              ? null
                              : () => startSearch(global: true),
                          content: (insets) =>
                              conversations(context, groups, insets),
                        ),
                      ),
                    ),
                    VerticalDivider(
                      width: 1,
                      thickness: 1,
                      color: colors.outlineVariant.withValues(alpha: .6),
                    ),
                  ],
                  Expanded(
                    key: const ValueKey('reading-pane'),
                    child: IgnorePointer(
                      ignoring: wide && choosingSessions,
                      child: detail,
                    ),
                  ),
                ],
              ),
              if (headerBusy && undoNotice != null)
                Positioned(
                  top: 0,
                  left: 0,
                  right: wide ? size.width - leftWidth : 0,
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 64, 12, 0),
                      child: Center(child: undoNotice),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}
