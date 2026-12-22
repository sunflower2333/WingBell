import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';
import 'inbox.dart';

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
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    box = widget.initial;
    box?.start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    box?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      box?.start();
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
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
                  const SizedBox(height: 32),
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

class Mail extends StatefulWidget {
  const Mail({super.key, required this.box, required this.unlink});
  final Inbox box;
  final VoidCallback unlink;
  @override
  State<Mail> createState() => _MailState();
}

class _MailState extends State<Mail> {
  String? agent, channel;
  bool unread = false;
  int tab = 0;
  Inbox get box => widget.box;
  void open(Json m) {
    box.read(m);
    Navigator.push(
      context,
      MaterialPageRoute(
        builder:
            (context) => Scaffold(
              appBar: AppBar(title: Text(m['channel'])),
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
                    Text('${m['agent']}  ·  ${timeLabel(m['created'])}'),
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
      if (mounted) widget.unlink();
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
  Widget list(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final found =
        box.items
            .where(
              (m) =>
                  (!unread || m['read'] != true) &&
                  (agent == null || m['agent'] == agent) &&
                  (channel == null || m['channel'] == channel),
            )
            .toList();
    final agents = box.items.map((m) => m['agent'] as String).toSet();
    final channels = box.items.map((m) => m['channel'] as String).toSet();
    return Column(
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
          child: Row(
            spacing: 8,
            children: [
              ChoiceChip(
                label: const Text('全部'),
                selected: !unread && agent == null && channel == null,
                onSelected:
                    (_) => setState(() {
                      unread = false;
                      agent = channel = null;
                    }),
              ),
              FilterChip(
                label: const Text('未读'),
                selected: unread,
                onSelected: (v) => setState(() => unread = v),
              ),
              for (final a in agents)
                FilterChip(
                  label: Text(a),
                  selected: a == agent,
                  onSelected: (v) => setState(() => agent = v ? a : null),
                ),
              for (final c in channels)
                FilterChip(
                  label: Text('# $c'),
                  selected: c == channel,
                  onSelected: (v) => setState(() => channel = v ? c : null),
                ),
            ],
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: box.sync,
            child: ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: found.isEmpty ? 1 : found.length,
              itemBuilder: (context, i) {
                if (found.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.only(top: 90),
                    child: Column(
                      children: [
                        Icon(Icons.inbox_outlined, size: 58, color: cs.primary),
                        const SizedBox(height: 15),
                        Text(
                          box.items.isEmpty ? '等待第一条消息' : '没有符合条件的消息',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '下拉同步收件箱',
                          style: TextStyle(color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                  );
                }
                final m = found[i], isNew = m['read'] != true;
                return Card.filled(
                  margin: const EdgeInsets.only(bottom: 10),
                  color:
                      isNew
                          ? cs.primaryContainer.withValues(alpha: .48)
                          : cs.surfaceContainerLow,
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => open(m),
                    child: Padding(
                      padding: const EdgeInsets.all(17),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              if (isNew) ...[
                                Icon(Icons.circle, size: 9, color: cs.primary),
                                const SizedBox(width: 7),
                              ],
                              Expanded(
                                child: Text(
                                  '${m['agent']}  /  ${m['channel']}',
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: cs.primary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (m['priority'] != 'normal')
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: Text(
                                    m['priority'] == 'urgent' ? '紧急' : '重要',
                                    style: TextStyle(
                                      color: cs.error,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              Text(
                                timeLabel(m['created']),
                                style: Theme.of(context).textTheme.labelMedium,
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Text(
                            m['title'],
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            m['body'],
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: cs.onSurfaceVariant,
                              height: 1.4,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: box,
    builder: (context, _) {
      final count = box.items.where((e) => e['read'] != true).length;
      return Scaffold(
        appBar: AppBar(
          title: Text(
            tab == 0 ? '收件箱' : '设备设置',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          actions: [
            Text(
              box.revoked
                  ? '已撤销'
                  : box.online
                  ? '实时在线'
                  : '等待连接',
            ),
            IconButton(
              onPressed: box.sync,
              tooltip: '同步',
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: tab == 0 ? list(context) : settings(context),
            ),
          ),
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: tab,
          onDestinationSelected: (v) => setState(() => tab = v),
          destinations: [
            NavigationDestination(
              icon: Badge.count(
                count: count,
                isLabelVisible: count > 0,
                child: const Icon(Icons.inbox_outlined),
              ),
              label: '消息',
            ),
            const NavigationDestination(icon: Icon(Icons.tune), label: '设置'),
          ],
        ),
      );
    },
  );
}
