import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';
import 'inbox.dart';
import 'live.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  Inbox? box;
  try {
    box = await Inbox.restore();
  } on Object {
    /* The user can pair again if the local key was lost. */
  }
  runApp(WingBell(initial: box));
}

class WingBell extends StatefulWidget {
  const WingBell({super.key, this.initial});
  final Inbox? initial;
  @override
  State<WingBell> createState() => _WingBellState();
}

class _WingBellState extends State<WingBell> with WidgetsBindingObserver {
  late Inbox? box;
  static const taps = MethodChannel('wingbell/notificationTap');
  final navigator = GlobalKey<NavigatorState>();

  Future<void> openQuestion() async {
    final target = await taps.invokeMethod<String>('takeQuestion');
    final nav = navigator.currentState;
    if (target == null || nav == null || !mounted) return;
    final parts = target.split('/');
    if (parts.length != 2) return;
    final preview = target == 'preview/0';
    final inbox = preview ? null : box;
    Json? question;
    if (preview) {
      question = {
        'title': '构建演示 · 等待确认',
        'body': '构建已暂停。下一步要运行哪些测试？',
        'choices': ['单元测试', '全部测试'],
      };
    } else if (inbox != null &&
        !inbox.closed &&
        !inbox.revoked &&
        parts.first == inbox.id) {
      final id = int.tryParse(parts.last);
      question =
          inbox.items
              .where(
                (m) =>
                    m['display'] == 'question' &&
                    m['id'] == id &&
                    m['expires'] > now,
              )
              .firstOrNull;
      if (question != null) inbox.read(question);
    }
    final item = question;
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => QuestionPage(box: inbox, message: item),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    box = widget.initial;
    box?.start();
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
    box?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      box?.start();
    }
    if (state == AppLifecycleState.paused) box?.background();
    if (state == AppLifecycleState.detached) {
      box?.pause();
    }
  }

  ThemeData theme(Brightness b) {
    final cs = ColorScheme.fromSeed(
      seedColor: const Color(0xff6251cd),
      brightness: b,
    );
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
    title: 'WingBell',
    debugShowCheckedModeBanner: false,
    theme: theme(Brightness.light),
    darkTheme: theme(Brightness.dark),
    home:
        box == null
            ? PairView(
              onPair: (b) {
                setState(() => box = b);
                b.start(first: true);
              },
            )
            : Mail(box: box!, unlink: () => setState(() => box = null)),
  );
}

class PairView extends StatefulWidget {
  const PairView({super.key, required this.onPair});
  final ValueChanged<Inbox> onPair;
  @override
  State<PairView> createState() => _PairViewState();
}

class _PairViewState extends State<PairView> {
  final server = TextEditingController(),
      code = TextEditingController(),
      name = TextEditingController(text: Platform.isIOS ? 'iPhone' : 'Android');
  bool busy = false;
  String? error;
  @override
  void dispose() {
    server.dispose();
    name.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> scan() async {
    if (!await Permission.camera.request().isGranted) {
      if (mounted) setState(() => error = '请允许相机权限，或手动输入配对码');
      return;
    }
    if (!mounted) return;
    final raw = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const ScanView()),
    );
    if (raw == null || !mounted) return;
    try {
      final p = jsonDecode(raw);
      final host = serverUri(p['url']);
      if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(p['code'])) {
        throw const FormatException();
      }
      server.text = host.origin;
      code.text = p['code'];
      setState(() => error = null);
    } on Object {
      setState(() => error = '无法识别配对码');
    }
  }

  Future<void> submit() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (name.text.trim().isEmpty) throw const FormatException();
      final b = await Inbox.pair(server.text, code.text, name.text);
      if (mounted) widget.onPair(b);
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error =
              e is FormatException
                  ? '请检查 HTTPS 地址、设备名和 32 位配对码'
                  : e is ApiError && e.status == 403
                  ? '配对码已失效，请重新生成'
                  : '无法配对，请检查网络和服务器地址';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context), cs = t.colorScheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: cs.primary,
                        borderRadius: BorderRadius.circular(22),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(15),
                        child: Icon(
                          Icons.notifications_active_rounded,
                          size: 34,
                          color: cs.onPrimary,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 22),
                  Text(
                    'WingBell',
                    style: t.textTheme.headlineLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                      letterSpacing: -1,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    '连接你的 Agent 收件箱',
                    style: t.textTheme.titleMedium?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  Wrap(
                    children: [
                      TextButton.icon(
                        icon: const Icon(Icons.forum_outlined),
                        label: const Text('预览收件箱'),
                        onPressed: () async {
                          final sample = Inbox.preview();
                          await Navigator.push(
                            context,
                            MaterialPageRoute<void>(
                              builder: (_) => Mail(box: sample, unlink: () {}),
                            ),
                          );
                          sample.dispose();
                        },
                      ),
                      if (Platform.isAndroid)
                        TextButton.icon(
                          onPressed: () => LiveBridge.preview(context),
                          icon: const Icon(Icons.auto_awesome_outlined),
                          label: const Text('体验流体云与快捷回复'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),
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
                    autocorrect: false,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: '一次性配对码',
                      prefixIcon: Icon(Icons.key_rounded),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: name,
                    maxLength: 24,
                    decoration: const InputDecoration(
                      labelText: '设备名称',
                      counterText: '',
                      prefixIcon: Icon(Icons.smartphone),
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
                    child: Text(busy ? '正在配对…' : '确认并连接'),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    '仅连接你信任的服务器。手机无需填写 Agent 密钥。',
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

class ScanView extends StatefulWidget {
  const ScanView({super.key});
  @override
  State<ScanView> createState() => _ScanViewState();
}

class _ScanViewState extends State<ScanView> {
  bool done = false;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('扫描配对二维码')),
    body: MobileScanner(
      onDetect: (capture) {
        for (final bar in capture.barcodes) {
          if (!done &&
              bar.rawValue != null &&
              bar.format == BarcodeFormat.qrCode) {
            done = true;
            Navigator.pop(context, bar.rawValue);
            return;
          }
        }
      },
    ),
  );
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
  const Mail({super.key, required this.box, required this.unlink});
  final Inbox box;
  final VoidCallback unlink;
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

  @override
  void dispose() {
    _searchText.dispose();
    super.dispose();
  }

  void toggle(Json message) {
    FocusScope.of(context).unfocus();
    final id = message['id'] as int;
    setState(() {
      if (!_selected.add(id)) _selected.remove(id);
    });
  }

  void clearSelection() => setState(_selected.clear);

  Future<void> deleteSelected() async {
    final ids = Set<int>.of(_selected);
    clearSelection();
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    try {
      final removed = await box.removeLocal(ids);
      if (!mounted) return;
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
                    if (m['display'] == 'question')
                      ReplyForm(box: box, message: m),
                  ],
                ),
              ),
            ),
      ),
    );
  }

  Future<void> unlink() async {
    final yes = await showDialog<bool>(
      context: context,
      builder:
          (c) => AlertDialog(
            title: const Text('解除配对？'),
            content: const Text('将撤销此设备的接收权限并清空本机收件箱。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('解除配对'),
              ),
            ],
          ),
    );
    if (yes != true || !mounted) return;
    try {
      await box.unlink();
      if (mounted) {
        Navigator.pop(context);
        widget.unlink();
      }
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('暂时无法撤销设备，请联网后重试')));
      }
    }
  }

  Widget settings(BuildContext context) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      ListTile(
        leading: const Icon(Icons.dns_outlined),
        title: Text(box.api.base.host),
        subtitle: SelectableText(box.id),
      ),
      ListTile(
        leading: const Icon(Icons.hub_outlined),
        title: Text(box.online ? '实时连接正常' : '实时连接已断开'),
        subtitle: Text(box.revoked ? '设备权限已撤销' : 'WebSocket · HTTPS'),
      ),
      ListTile(
        leading: const Icon(Icons.notifications_outlined),
        title: Text(box.push.allowed ? '系统通知已允许' : '系统通知未授权'),
        subtitle: Text(
          box.routes.isEmpty
              ? '暂无可用系统推送通道，打开应用时可同步'
              : box.routes.map((v) => v.toUpperCase()).join(' → '),
        ),
        onTap: () => openAppSettings(),
      ),
      if (Platform.isAndroid)
        ListTile(
          leading: const Icon(Icons.auto_awesome_outlined),
          title: const Text('体验流体云与快捷回复'),
          onTap: () => LiveBridge.preview(context),
        ),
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
      const Divider(),
      ListTile(
        leading: const Icon(Icons.sync),
        title: const Text('重新检测推送通道'),
        onTap: () => box.push.register(prompt: true),
      ),
      ListTile(
        leading: const Icon(Icons.link_off),
        title: const Text('解除配对'),
        onTap: unlink,
      ),
    ],
  );
  void selectSession(String name) {
    Navigator.pop(context);
    setState(() {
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
                  Icon(Icons.notifications_active_rounded, color: cs.primary),
                  const SizedBox(width: 12),
                  Text(
                    'WingBell',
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
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
            const Divider(indent: 22, endIndent: 22),
            if (Platform.isAndroid)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                leading: const Icon(Icons.auto_awesome_outlined),
                title: const Text('实时通知体验'),
                onTap: () {
                  Navigator.pop(context);
                  LiveBridge.preview(context);
                },
              ),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 24,
                vertical: 6,
              ),
              leading: Icon(
                box.demo ? Icons.logout_rounded : Icons.tune_rounded,
              ),
              title: Text(box.demo ? '退出演示' : '设备设置'),
              subtitle:
                  box.demo
                      ? null
                      : Text(
                        box.revoked
                            ? '设备已撤销'
                            : box.online
                            ? '实时在线'
                            : '等待连接',
                      ),
              onTap: () {
                Navigator.pop(context);
                if (box.demo) {
                  Navigator.pop(context);
                  return;
                }
                Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder:
                        (context) => Scaffold(
                          appBar: AppBar(title: const Text('设备设置')),
                          body: SafeArea(
                            child: ListenableBuilder(
                              listenable: box,
                              builder: (context, _) => settings(context),
                            ),
                          ),
                        ),
                  ),
                );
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

    return RefreshIndicator(
      onRefresh: box.sync,
      child: ListView.builder(
        key: PageStorageKey('inbox/$session/$search'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        itemCount: found.isEmpty ? 1 : found.length,
        itemBuilder: (context, i) {
          if (found.isEmpty) {
            return Padding(
              padding: const EdgeInsets.only(top: 110),
              child: Column(
                children: [
                  Icon(
                    query.isNotEmpty
                        ? Icons.search_off_rounded
                        : Icons.inbox_outlined,
                    size: 52,
                    color: cs.primary,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    query.isNotEmpty
                        ? '没有找到匹配的消息'
                        : session == null
                        ? '等待第一条消息'
                        : '这个收件箱已清空',
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    query.isNotEmpty ? '换个关键词试试' : '从左边缘向右滑动，切换会话',
                    style: TextStyle(color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            );
          }
          final m = found[i], isNew = m['read'] != true;
          final selected = _selected.contains(m['id']);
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
                    selected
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
                            maxLines: 3,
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
                                  ? (m['answered'] == true ? '已回复' : '需要回复')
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
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: box,
    builder: (context, _) {
      final groups = sessionGroups(box.items);
      if (groups.isNotEmpty && session == null) {
        session = groups.keys.first;
      }
      final current = groups[session] ?? const <Json>[];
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
        canPop: !selecting && !search,
        onPopInvokedWithResult: (popped, _) {
          if (popped || !mounted) return;
          if (selecting) {
            clearSelection();
          } else if (search) {
            setState(() {
              search = false;
              _searchText.clear();
              query = '';
            });
          }
        },
        child: Scaffold(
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
                                  '${box.demo ? '本机演示 · ' : ''}${current.length} 条消息',
                                  style:
                                      Theme.of(context).textTheme.labelMedium,
                                ),
                              ],
                            ),
                    actions: [
                      IconButton(
                        tooltip: search ? '关闭搜索' : '搜索消息',
                        onPressed:
                            () => setState(() {
                              search = !search;
                              _searchText.clear();
                              query = '';
                            }),
                        icon: Icon(search ? Icons.close : Icons.search_rounded),
                      ),
                      if (box.demo)
                        IconButton(
                          tooltip: '退出演示',
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.logout_rounded),
                        ),
                    ],
                  ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: timeline(context, found),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class QuestionPage extends StatelessWidget {
  const QuestionPage({super.key, required this.box, required this.message});
  final Inbox? box;
  final Json? message;
  @override
  Widget build(BuildContext context) {
    final item = message;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('回复消息')),
      body: SafeArea(
        child:
            item == null
                ? const Center(child: Text('问题已过期、已删除或设备已解除配对'))
                : ListView(
                  padding: const EdgeInsets.fromLTRB(22, 12, 22, 28),
                  children: [
                    Text(
                      box == null
                          ? '本机演示 · 回复不会上传'
                          : sessionLabel(item['channel']),
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      item['title'],
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(item['body'], style: theme.textTheme.bodyLarge),
                    ReplyForm(box: box, message: item, autofocus: true),
                  ],
                ),
      ),
    );
  }
}

class ReplyForm extends StatefulWidget {
  const ReplyForm({
    super.key,
    required this.box,
    required this.message,
    this.autofocus = false,
  });
  final Inbox? box;
  final Json message;
  final bool autofocus;
  @override
  State<ReplyForm> createState() => _ReplyFormState();
}

class _ReplyFormState extends State<ReplyForm> {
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
    if (text.text.trim().isEmpty) {
      setState(() => error = '请先输入回复内容');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      error = null;
    });
    final inbox = widget.box;
    try {
      if (inbox == null) {
        widget.message['answered'] = true;
      } else {
        await inbox.reply(widget.message['id'], text.text);
      }
      if (Platform.isAndroid) {
        final tag =
            inbox == null
                ? 'preview/question'
                : LiveBridge.tag(inbox.id, widget.message);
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

  Widget form(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 20),
    child:
        widget.message['answered'] == true
            ? Text(widget.box == null ? '已收到演示回复，未上传' : '已回复')
            : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.message['choices'] is List)
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final String label in widget.message['choices'])
                        ActionChip(
                          label: Text(label),
                          onPressed:
                              busy
                                  ? null
                                  : () {
                                    text.text = label;
                                    text.selection = TextSelection.collapsed(
                                      offset: label.length,
                                    );
                                  },
                        ),
                    ],
                  ),
                TextField(
                  controller: text,
                  autofocus: widget.autofocus,
                  minLines: 2,
                  maxLines: 5,
                  maxLength: 1000,
                  enabled: !busy,
                  decoration: InputDecoration(
                    labelText: '输入回复',
                    hintText: '在这里输入内容',
                    errorText: error,
                  ),
                ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: busy ? null : send,
                  icon: const Icon(Icons.send_rounded, size: 19),
                  label: Text(busy ? '正在发送…' : '发送回复'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(50),
                  ),
                ),
              ],
            ),
  );

  @override
  Widget build(BuildContext context) =>
      widget.box == null
          ? form(context)
          : ListenableBuilder(
            listenable: widget.box!,
            builder: (context, _) => form(context),
          );
}
