import 'dart:io';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:permission_handler/permission_handler.dart';
import 'inbox.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'key_manager.dart';
import 'device_manager.dart';
import 'user_manager.dart';
import 'about.dart';
import 'app_update.dart';
import 'feather_bell.dart';
import 'pairing_scanner.dart';
import 'server_update.dart';
import 'live.dart';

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
    final item =
        inbox.items
            .where(
              (m) =>
                  m['display'] == 'question' &&
                  m['id'] == id &&
                  m['expires'] > now,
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
    home:
        setup
            ? PairView(
              previous: box!,
              onSkip: skipSetup,
              onPaired: acceptDevice,
            )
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
      builder:
          (context) => AlertDialog(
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
          error =
              e is FormatException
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

String timeLabel(int ts) {
  final d = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
  final v = d.toString();
  return DateUtils.isSameDay(d, DateTime.now())
      ? v.substring(11, 16)
      : v.substring(5, 16);
}

String sessionLabel(String name) => name == 'general' ? '默认会话' : name;

Map<String, List<Json>> sessionGroups(List<Json> items) {
  final sorted = [...items]..sort((a, b) {
    final order = (b['created'] as int).compareTo(a['created'] as int);
    return order != 0 ? order : (b['id'] as int).compareTo(a['id'] as int);
  });
  final groups = <String, List<Json>>{};
  for (final m in sorted) {
    final name = (m['channel'] as String?)?.trim() ?? '';
    groups.putIfAbsent(name.isEmpty ? 'general' : name, () => []).add(m);
  }
  return groups;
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
  String? session;
  String query = '';
  bool search = false;
  Inbox get box => widget.box;
  final _selected = <int>{};
  final _searchText = TextEditingController();
  final _scaffold = GlobalKey<ScaffoldState>();
  int? replying;
  int? anchor;

  @override
  void didUpdateWidget(Mail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.box != box) {
      _selected.clear();
      session = null;
      anchor = replying = null;
      search = false;
      query = '';
      _searchText.clear();
    }
  }

  void showQuestion(Json? item) {
    _scaffold.currentState?.closeDrawer();
    if (item == null || item['expires'] <= now) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('消息已删除或已过期')));
      return;
    }
    box.read(item);
    setState(() {
      _selected.clear();
      search = false;
      _searchText.clear();
      query = '';
      session = sessionGroups([item]).keys.single;
      anchor = item['id'];
      replying = item['answered'] == true ? null : anchor;
    });
  }

  @override
  void dispose() {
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

  void clearSelection() => setState(_selected.clear);

  Future<void> deleteSelected() async {
    final ids = Set<int>.of(_selected);
    clearSelection();
    await deleteMessages(ids);
  }

  Future<void> deleteSession(String name, List<Json> rows) async {
    // Only remove messages included in the confirmation, even if new ones arrive.
    final ids = rows.map((m) => m['id'] as int).toSet();
    final cs = Theme.of(context).colorScheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (dialog) => AlertDialog(
            title: const Text('删除会话？'),
            content: Text(
              '将从本机删除「${sessionLabel(name)}」中的 ${ids.length} 条消息。服务器上的记录会保留。',
            ),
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
    if (!mounted || confirmed != true) return;
    Navigator.pop(context);
    await deleteMessages(ids);
  }

  Future<void> deleteMessages(Set<int> ids) async {
    final previous = session;
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    try {
      final removed = await box.removeLocal(ids);
      if (!mounted) return;
      final groups = sessionGroups(box.items);
      final fallback =
          groups.containsKey(previous) ? previous : groups.keys.firstOrNull;
      if (removed.isEmpty) {
        messenger.showSnackBar(const SnackBar(content: Text('消息已更新或已移除')));
        return;
      }
      messenger.showSnackBar(
        SnackBar(
          content: Text('已从本机删除 ${removed.length} 条消息'),
          duration: const Duration(seconds: 6),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () async {
              if (!mounted) return;
              try {
                final restored = await box.restoreLocal(removed);
                if (mounted &&
                    restored > 0 &&
                    previous != fallback &&
                    session == fallback &&
                    !search &&
                    _selected.isEmpty &&
                    sessionGroups(box.items).containsKey(previous)) {
                  setState(() => session = previous);
                }
                if (mounted && restored < removed.length) {
                  messenger.showSnackBar(
                    const SnackBar(content: Text('部分消息已过期或已有新进度')),
                  );
                }
              } on FileSystemException {
                if (mounted) {
                  messenger.showSnackBar(
                    const SnackBar(content: Text('恢复失败，请检查存储空间')),
                  );
                }
              }
            },
          ),
        ),
      );
    } on FileSystemException {
      if (mounted) {
        messenger.showSnackBar(const SnackBar(content: Text('删除失败，请检查存储空间')));
      }
    }
  }

  void open(Json m) {
    if (box.connectedDevice && m['display'] == 'question') {
      showQuestion(m);
      return;
    }
    box.read(m);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder:
            (context) => Scaffold(
              appBar: AppBar(title: Text(sessionLabel(m['channel']))),
              body: SafeArea(
                child: ListView(
                  padding: const EdgeInsets.all(22),
                  children: [
                    Text(
                      m['title'],
                      style: Theme.of(context).textTheme.headlineSmall
                          ?.copyWith(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 12),
                    Text(timeLabel(m['created'])),
                    const Divider(height: 36),
                    MarkdownBody(
                      data: m['body'],
                      selectable: true,
                      sizedImageBuilder: (_) => const Text('[图片]'),
                      onTapLink: (_, _, _) {},
                    ),
                  ],
                ),
              ),
            ),
      ),
    );
  }

  Future<void> pairDevice() async {
    final next = await Navigator.push<Inbox>(
      context,
      MaterialPageRoute(
        builder:
            (_) => PairView(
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
      builder:
          (c) => AlertDialog(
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
        builder:
            (dialog) => AlertDialog(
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
    if (mounted) Navigator.pop(context);
    return true;
  }

  void openSettings() {
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder:
            (ctx) => Scaffold(
              appBar: AppBar(title: const Text('设置')),
              body: SafeArea(
                child: ListenableBuilder(
                  listenable: box,
                  builder: (context, _) => settings(context),
                ),
              ),
            ),
      ),
    );
  }

  Widget settings(BuildContext context) {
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
            color: theme.colorScheme.surfaceContainerLow,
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
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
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
                  onTap:
                      () => Navigator.push(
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
                    onTap:
                        () => Navigator.push(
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
                  onTap:
                      () => Navigator.push(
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
                    onTap:
                        () => LiveBridge.channel.invokeMethod<void>('settings'),
                  ),
                  ListTile(
                    leading: const Icon(Icons.quickreply_outlined),
                    title: const Text('横幅与快捷回复设置'),
                    onTap:
                        () => LiveBridge.channel.invokeMethod<void>(
                          'alertSettings',
                        ),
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
                    onTap:
                        () => Navigator.push(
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
                onTap:
                    () => Navigator.push(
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
    Navigator.pop(context);
    setState(() {
      replying = anchor = null;
      session = name;
      search = false;
      _searchText.clear();
      query = '';
    });
  }

  Widget avatar(String name, ColorScheme cs) {
    final alternate = name.runes.fold<int>(0, (a, b) => a + b).isOdd;
    return CircleAvatar(
      backgroundColor: alternate ? cs.tertiaryContainer : cs.primaryContainer,
      foregroundColor:
          alternate ? cs.onTertiaryContainer : cs.onPrimaryContainer,
      child: Text(
        name.characters.first.toUpperCase(),
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget sidebar(BuildContext context, Map<String, List<Json>> groups) {
    final cs = Theme.of(context).colorScheme;
    return Drawer(
      backgroundColor: cs.surfaceContainerLow,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 26, 20, 22),
              child: Row(
                children: [
                  const FeatherBell(size: 40),
                  const SizedBox(width: 12),
                  Text(
                    '羽铃',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 4, 16, 8),
              child: Text(
                '会话',
                style: TextStyle(
                  color: cs.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  if (groups.isEmpty) const ListTile(title: Text('暂无消息')),
                  for (final entry in groups.entries)
                    Builder(
                      builder: (context) {
                        final name = entry.key, rows = entry.value;
                        final unseen =
                            rows.where((m) => m['read'] != true).length;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: ListTile(
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(20),
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 4,
                            ),
                            selected: name == session,
                            selectedTileColor: cs.secondaryContainer,
                            selectedColor: cs.onSecondaryContainer,
                            leading: avatar(sessionLabel(name), cs),
                            title: Text(
                              sessionLabel(name),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              rows.first['title'],
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing:
                                unseen == 0
                                    ? null
                                    : Badge.count(
                                      count: unseen,
                                      backgroundColor: cs.primary,
                                      textColor: cs.onPrimary,
                                    ),
                            onTap: () => selectSession(name),
                            onLongPress: () => deleteSession(name, rows),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
            const Divider(indent: 22, endIndent: 22),
            if (widget.archived)
              ListTile(
                leading: const Icon(Icons.arrow_back),
                title: const Text('返回设置'),
                onTap: () {
                  Navigator.pop(context);
                  Navigator.pop(context);
                },
              )
            else
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 6,
                ),
                leading: const Icon(Icons.tune_rounded),
                title: const Text('设置'),
                trailing: const UpdateHint(),
                subtitle: Text(
                  !box.paired
                      ? '未配对'
                      : box.revoked
                      ? '设备已撤销'
                      : box.online
                      ? '实时在线'
                      : '等待连接',
                ),
                onTap: () {
                  Navigator.pop(context);
                  openSettings();
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget timeline(BuildContext context, List<Json> found) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final today = DateUtils.dateOnly(DateTime.now());
    DateTime day(Json m) => DateUtils.dateOnly(
      DateTime.fromMillisecondsSinceEpoch(m['created'] * 1000),
    );
    String label(DateTime d) {
      if (d == today) return '今天';
      if (d == DateTime(today.year, today.month, today.day - 1)) return '昨天';
      return '${d.year == today.year ? '' : '${d.year}年'}${d.month}月${d.day}日';
    }

    if (found.isEmpty) {
      final filtering = query.isNotEmpty;
      final hint =
          filtering
              ? '换个关键词试试'
              : widget.archived
              ? null
              : box.connectedDevice
              ? '下拉刷新'
              : '配对设备以获取消息';
      final empty = CustomScrollView(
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
                    filtering ? Icons.search_off_rounded : Icons.inbox_outlined,
                    size: 56,
                    color: cs.primary,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    filtering ? '没有找到匹配的消息' : '收件箱为空',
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
        ],
      );
      return box.connectedDevice && !widget.archived
          ? RefreshIndicator(onRefresh: box.sync, child: empty)
          : empty;
    }

    Widget row(BuildContext context, int i) {
      final m = found[i], isNew = m['read'] != true;
      final selected = _selected.contains(m['id']);
      final focused = replying == m['id'];
      final date = day(m);
      final time = DateTime.fromMillisecondsSinceEpoch(
        m['created'] * 1000,
      ).toString().substring(11, 16);
      return Column(
        key: ValueKey(m['id']),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (i == 0 || day(found[i - 1]) != date)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 16, 0, 10),
              child: Text(
                label(date),
                style: theme.textTheme.labelLarge?.copyWith(
                  color: cs.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          Card.filled(
            margin: const EdgeInsets.only(bottom: 10),
            color:
                selected || focused
                    ? cs.secondaryContainer
                    : isNew
                    ? cs.primaryContainer.withValues(alpha: .43)
                    : cs.surfaceContainerLow,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onLongPress: () => toggle(m),
              onTap: () => _selected.isEmpty ? open(m) : toggle(m),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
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
                        ] else if (isNew) ...[
                          Icon(
                            Icons.circle,
                            size: 8,
                            color: cs.primary,
                            semanticLabel: '未读',
                          ),
                          const SizedBox(width: 8),
                        ],
                        Expanded(
                          child: Text(
                            m['title'],
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight:
                                  isNew ? FontWeight.bold : FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          time,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        m['body'],
                        maxLines: focused || anchor == m['id'] ? null : 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          height: 1.5,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (m['display'] == 'live')
                      Padding(
                        padding: const EdgeInsets.only(top: 14, right: 14),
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
                            color:
                                m['priority'] == 'urgent'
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
        ],
      );
    }

    // Start at the linked message, even when newer messages are off screen.
    final index = found.indexWhere((m) => m['id'] == anchor);
    final split = index < 0 ? 0 : index;
    const center = ValueKey('linked-message');
    return RefreshIndicator(
      onRefresh: box.sync,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: CustomScrollView(
          key: PageStorageKey('inbox/$session/$search/$anchor'),
          center: center,
          physics: const AlwaysScrollableScrollPhysics(),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            if (split > 0)
              SliverList.builder(
                itemCount: split,
                itemBuilder: (context, i) => row(context, split - i - 1),
              ),
            SliverList.builder(
              key: center,
              itemCount: found.length - split,
              itemBuilder: (context, i) => row(context, split + i),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 20)),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: box,
    builder: (context, _) {
      final groups = sessionGroups(box.items);
      if (!groups.containsKey(session)) {
        session = groups.keys.firstOrNull;
        if (search) {
          search = false;
          _searchText.clear();
          query = '';
        }
      }
      final current = groups[session] ?? const <Json>[];
      if (anchor != null && !current.any((m) => m['id'] == anchor)) {
        anchor = null;
      }
      final target =
          current
              .where(
                (m) =>
                    box.connectedDevice &&
                    m['id'] == replying &&
                    m['answered'] != true &&
                    m['expires'] > now,
              )
              .firstOrNull;
      if (target == null) replying = null;
      final found =
          current
              .where(
                (m) =>
                    query.isEmpty ||
                    '${m['title']}\n${m['body']}'.toLowerCase().contains(query),
              )
              .toList();
      final visible = found.map((m) => m['id'] as int).toSet();
      _selected.retainAll(visible);
      final selecting = _selected.isNotEmpty;
      final all = _selected.length == visible.length;
      final elsewhere = groups.entries.any(
        (e) => e.key != session && e.value.any((m) => m['read'] != true),
      );
      return PopScope(
        canPop: !selecting && !search && target == null,
        onPopInvokedWithResult: (popped, _) {
          if (popped || !mounted) return;
          if (selecting) {
            clearSelection();
          } else if (target != null) {
            setState(() => replying = null);
          } else if (search) {
            setState(() {
              search = false;
              _searchText.clear();
              query = '';
            });
          }
        },
        child: Scaffold(
          key: _scaffold,
          drawer: selecting ? null : sidebar(context, groups),
          drawerEdgeDragWidth: 42,
          appBar:
              selecting
                  ? AppBar(
                    backgroundColor:
                        Theme.of(context).colorScheme.secondaryContainer,
                    leading: IconButton(
                      icon: const Icon(Icons.close_rounded),
                      tooltip: '退出选择',
                      onPressed: clearSelection,
                    ),
                    title: Text('已选 ${_selected.length} 条'),
                    actions: [
                      TextButton(
                        onPressed:
                            () => setState(() {
                              if (all) {
                                _selected.clear();
                              } else {
                                _selected.addAll(visible);
                              }
                            }),
                        child: Text(all ? '取消全选' : '全选'),
                      ),
                      IconButton(
                        tooltip: '删除所选消息',
                        onPressed: deleteSelected,
                        icon: const Icon(Icons.delete_outline_rounded),
                      ),
                    ],
                  )
                  : AppBar(
                    leading: Builder(
                      builder:
                          (ctx) => IconButton(
                            tooltip: '切换会话',
                            onPressed: () => Scaffold.of(ctx).openDrawer(),
                            icon: Badge(
                              isLabelVisible: elsewhere,
                              child: const Icon(Icons.menu_rounded),
                            ),
                          ),
                    ),
                    title:
                        search
                            ? TextField(
                              controller: _searchText,
                              autofocus: _searchText.text.isEmpty,
                              decoration: InputDecoration(
                                hintText: '搜索当前会话',
                                border: InputBorder.none,
                                filled: false,
                              ),
                              onChanged:
                                  (v) => setState(
                                    () => query = v.trim().toLowerCase(),
                                  ),
                            )
                            : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  session == null
                                      ? '收件箱'
                                      : sessionLabel(session!),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  '${box.connectedDevice ? '' : '本机 · '}${current.length} 条消息',
                                  style:
                                      Theme.of(context).textTheme.labelMedium,
                                ),
                              ],
                            ),
                    actions: [
                      if (widget.archived)
                        IconButton(
                          tooltip: '返回设置',
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.close),
                        ),
                      IconButton(
                        tooltip: search ? '关闭搜索' : '搜索消息',
                        onPressed:
                            () => setState(() {
                              replying = anchor = null;
                              search = !search;
                              _searchText.clear();
                              query = '';
                            }),
                        icon: Icon(search ? Icons.close : Icons.search_rounded),
                      ),
                    ],
                  ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: LayoutBuilder(
                  builder:
                      (context, bounds) => Column(
                        children: [
                          Expanded(child: timeline(context, found)),
                          if (target != null)
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxHeight: bounds.maxHeight * .8,
                              ),
                              child: SingleChildScrollView(
                                reverse: true,
                                child: ReplyBar(
                                  key: ValueKey(target['id']),
                                  box: box,
                                  message: target,
                                  onClose:
                                      () => setState(() => replying = null),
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
      );
    },
  );
}

class ReplyBar extends StatefulWidget {
  const ReplyBar({
    super.key,
    required this.box,
    required this.message,
    required this.onClose,
  });
  final Inbox box;
  final Json message;
  final VoidCallback onClose;

  @override
  State<ReplyBar> createState() => _ReplyBarState();
}

class _ReplyBarState extends State<ReplyBar> {
  final text = TextEditingController();
  bool busy = false;
  String? error;

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  Future<void> send() async {
    if (busy) return;
    if (text.text.trim().isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      error = null;
    });
    final inbox = widget.box;
    try {
      await inbox.reply(widget.message['id'], text.text);
      if (Platform.isAndroid) {
        final tag = LiveBridge.tag(inbox.id, widget.message);
        await LiveBridge.channel.invokeMethod<void>('cancel', tag);
      }
    } on Object catch (e) {
      error =
          e is ApiError && [404, 409, 410].contains(e.status)
              ? '此问题已失效或已回复'
              : '发送失败，请检查网络后重试';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final choices =
        (widget.message['choices'] as List?)?.cast<String>() ??
        const <String>[];
    return Material(
      color: cs.surfaceContainerLow,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 12, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.reply_rounded, size: 19, color: cs.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.message['title'],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: cs.primary,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '关闭回复',
                  onPressed: busy ? null : widget.onClose,
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ),
            if (choices.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    spacing: 8,
                    children: [
                      for (final choice in choices)
                        ActionChip(
                          label: Text(choice),
                          backgroundColor: cs.secondaryContainer,
                          labelStyle: TextStyle(color: cs.onSecondaryContainer),
                          side: BorderSide.none,
                          onPressed:
                              busy
                                  ? null
                                  : () {
                                    text.value = TextEditingValue(
                                      text: choice,
                                      selection: TextSelection.collapsed(
                                        offset: choice.length,
                                      ),
                                    );
                                  },
                        ),
                    ],
                  ),
                ),
              ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    controller: text,
                    autofocus: true,
                    minLines: 1,
                    maxLines: 3,
                    maxLength: 1000,
                    enabled: !busy,
                    decoration: InputDecoration(
                      hintText: '回复这条消息…',
                      counterText: '',
                      filled: true,
                      fillColor: cs.surfaceContainerLowest,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 14,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(26),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: text,
                  builder:
                      (context, value, _) => IconButton.filled(
                        tooltip: '发送回复',
                        icon:
                            busy
                                ? const SizedBox.square(
                                  dimension: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                                : const Icon(Icons.send_rounded),
                        style: IconButton.styleFrom(
                          minimumSize: const Size.square(50),
                        ),
                        onPressed:
                            busy || value.text.trim().isEmpty ? null : send,
                      ),
                ),
              ],
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(error!, style: TextStyle(color: cs.error)),
              ),
          ],
        ),
      ),
    );
  }
}
