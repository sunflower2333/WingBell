import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

typedef Event = Map<String, dynamic>;

class LiveBridge {
  static const channel = MethodChannel('wingbell/live');

  static String tag(String device, Event m) {
    final task = m['task_id'];
    return task == null
        ? '$device/message/${m['id']}'
        : '$device/task/${Uri.encodeComponent(m['channel'] ?? 'general')}/${Uri.encodeComponent(task)}';
  }

  static Event? payload(String device, Event m, bool hide, int now) {
    final kind = m['display'];
    if (!const ['live', 'alert', 'question', 'done'].contains(kind)) {
      return null;
    }
    final int expires = m['expires'];
    if (expires <= now) return null;
    final progress = m['progress'] ?? 0;
    final state = switch (kind) {
      'live' => '正在执行 · $progress%',
      'question' => '需要回复',
      'done' => '任务已结束',
      _ => '收到一条提醒',
    };
    return {
      'device': device,
      'tag': tag(device, m),
      'id': m['id'],
      'title': hide ? 'WingBell · $state' : m['title'],
      'text': hide ? '打开 WingBell 查看详情' : m['body'],
      'display': kind,
      'activeTask': m['task_id'] != null,
      if (!hide && kind == 'question' && m['choices'] != null)
        'choices': m['choices'],
      'progress': progress,
      'expires': expires,
    };
  }

  static Future<void> showBatch(
    String device,
    List<Event> batch,
    bool hide,
  ) async {
    if (!Platform.isAndroid) return;
    final time = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final newest = <String, Event>{};
    for (final m in batch) {
      final data = payload(device, m, hide, time);
      if (data != null) newest[data['tag']] = data;
    }
    for (final data in newest.values) {
      try {
        await channel.invokeMethod<void>('show', data);
      } on PlatformException {
        // Notification settings must not block durable inbox sync.
      }
    }
  }

  static Future<void> preview(BuildContext context) => Navigator.push(
    context,
    MaterialPageRoute<void>(builder: (_) => const LivePreview()),
  );
}

class LivePreview extends StatefulWidget {
  const LivePreview({super.key});
  @override
  State<LivePreview> createState() => _LivePreviewState();
}

class _LivePreviewState extends State<LivePreview> with WidgetsBindingObserver {
  static const bridge = LiveBridge.channel;
  Timer? tick;
  Map<String, bool> status = {};
  int? percent;
  String? message;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    refresh();
  }

  Future<void> refresh() async {
    final info = await bridge.invokeMapMethod<String, bool>('status');
    if (mounted && info != null) setState(() => status = info);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) refresh();
  }

  void cancelTask() {
    tick?.cancel();
    bridge.invokeMethod<void>('cancel', 'preview/live');
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (percent != null) cancelTask();
    super.dispose();
  }

  Future<void> post(
    String kind,
    String title,
    String body, [
    int progress = 0,
  ]) async {
    try {
      final delayed = kind == 'alert' || kind == 'question';
      await bridge.invokeMethod<void>(delayed ? 'previewAfterExit' : 'show', {
        'device': 'preview',
        'tag': 'preview/${kind == 'done' ? 'live' : kind}',
        'id': 0,
        'title': title,
        'text': body,
        'display': kind,
        'activeTask': delayed,
        if (kind == 'question') 'choices': ['单元测试', '全部测试'],
        'progress': progress,
        'expires':
            DateTime.now().millisecondsSinceEpoch ~/ 1000 +
            (kind == 'live' ? 240 : 120),
      });
    } on PlatformException {
      if (mounted) setState(() => message = '系统未能显示通知，请检查通知设置');
    }
  }

  Future<void> run(String kind) async {
    if (!(await Permission.notification.request()).isGranted) {
      if (mounted) setState(() => message = '请允许 WingBell 发送通知');
      await refresh();
      return;
    }
    if (!mounted) return;
    setState(() => message = null);
    if (kind == 'live') {
      if (percent != null) {
        cancelTask();
        setState(() => percent = null);
      } else {
        final watch = Stopwatch()..start();
        void advance() {
          final value = 1 + watch.elapsed.inSeconds ~/ 2;
          if (value >= 100) {
            tick?.cancel();
            setState(() => percent = null);
            post('done', '演示已完成', '实时任务已结束。');
          } else {
            setState(() => percent = value);
            final phase =
                value < 24
                    ? '准备构建环境'
                    : value < 76
                    ? '编译应用'
                    : '运行测试';
            post('live', '构建演示', '$phase  ·  $value%', value);
          }
        }

        tick = Timer.periodic(const Duration(seconds: 2), (_) => advance());
        advance();
      }
    } else if (kind == 'question') {
      await post(kind, '构建演示 · 等待确认', '下一步运行哪些测试？可直接选择，也可以点「回复」输入内容。');
    } else {
      await post(kind, '构建演示 · 校验中', '正在校验 Android 安装包，请留意任务进度。');
    }
    await Future<void>.delayed(const Duration(milliseconds: 800));
    if (mounted) await refresh();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final enabled = status['enabled'] == true;
    final supported = status['supported'] == true;
    final promoted = status['promoted'] == true;
    final allowed = status['allowed'] == true;
    return Scaffold(
      appBar: AppBar(title: const Text('实时通知体验')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(18),
          children: [
            Text(
              '本机演示，回复不会上传。点提醒或快捷回复后将自动返回桌面，3 秒后发出通知。',
              style: TextStyle(color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 18),
            Card.filled(
              color: cs.primaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.auto_awesome_rounded, color: cs.primary),
                        const SizedBox(width: 10),
                        Text(
                          '流体云 · 执行进度',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const Spacer(),
                        if (percent != null) Text('$percent%'),
                      ],
                    ),
                    const SizedBox(height: 18),
                    LinearProgressIndicator(
                      value: (percent ?? 0) / 100,
                      minHeight: 7,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      percent == null
                          ? '启动模拟构建，查看状态栏中的实时进度。'
                          : promoted
                          ? '系统已提升此通知。可返回桌面查看胶囊。'
                          : '进度通知已发出。可返回桌面查看系统展示效果。',
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: () => run('live'),
                      icon: Icon(
                        percent == null
                            ? Icons.play_arrow_rounded
                            : Icons.stop_rounded,
                      ),
                      label: Text(percent == null ? '开始演示' : '结束演示'),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            for (final item in [
              (
                'alert',
                Icons.notifications_active_outlined,
                '弹出提醒',
                '模拟安装包校验，查看流体云与系统横幅',
              ),
              (
                'question',
                Icons.quickreply_outlined,
                '快捷回复',
                '下拉通知栏并展开问题，选择答案或点「回复」输入',
              ),
            ])
              Card.filled(
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 6,
                  ),
                  leading: Icon(item.$2, color: cs.primary),
                  title: Text(item.$3),
                  subtitle: Text(item.$4),
                  trailing: const Icon(Icons.send_outlined),
                  onTap: () => run(item.$1),
                ),
              ),
            if (message != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(message!, style: TextStyle(color: cs.error)),
              ),
            const Divider(height: 32),
            ListTile(
              leading: const Icon(Icons.notifications_active_outlined),
              title: const Text('横幅与快捷回复设置'),
              subtitle: Text(
                status['banner'] == true ? '如未弹出，请检查系统横幅开关' : '请在系统设置中允许横幅和提醒',
              ),
              onTap: () => bridge.invokeMethod<void>('alertSettings'),
            ),
            ListTile(
              leading: const Icon(Icons.settings_outlined),
              title: Text(
                !enabled
                    ? '系统通知未开启'
                    : !supported
                    ? '使用标准进度通知'
                    : allowed
                    ? '已允许实时更新'
                    : '检查实时更新权限',
              ),
              subtitle: const Text('横幅与胶囊的显示由系统控制'),
              onTap: () async {
                if (!enabled || !supported) {
                  await openAppSettings();
                } else {
                  await bridge.invokeMethod<void>('settings');
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}
