import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'inbox.dart';

class ServerUpdate extends StatefulWidget {
  const ServerUpdate({super.key, required this.box});
  final Inbox box;
  @override
  State<ServerUpdate> createState() => _ServerUpdateState();
}

class _ServerUpdateState extends State<ServerUpdate> {
  Json info = {};
  String? error;
  String? target;
  bool busy = false;
  bool updated = false;

  @override
  void initState() {
    super.initState();
    run();
  }

  Future<void> run({bool install = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
      updated = false;
      target = install ? info['latest'] : null;
    });
    try {
      final deadline = DateTime.now().add(const Duration(minutes: 3));
      var first = true;
      while (mounted && DateTime.now().isBefore(deadline)) {
        try {
          final result = await widget.box.serverUpdate(
            check: first && !install,
            install: first ? target : null,
          );
          if (!mounted) return;
          setState(() => info = result);
          final state = info['state'];
          if (state == 'failed' ||
              state == 'rolled_back' ||
              state == 'unsupported') {
            return;
          }
          if (state == 'downloading' || state == 'restarting') {
            target ??= info['latest'];
          } else if (state != 'checking') {
            if (target == null) return;
            if (info['current'] == target) {
              updated = true;
              return;
            }
            if (state != 'idle') return;
          }
        } on ApiError catch (e) {
          if (target == null || ![502, 503, 504].contains(e.status)) rethrow;
        } on IOException {
          if (target == null) rethrow;
        } on TimeoutException {
          if (target == null) rethrow;
        }
        // A dropped response may mean the server already restarted.
        // Poll status only, never submit the installation twice.
        first = false;
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      error = '暂时无法确认新版本，请稍后重新检查。';
    } on ApiError catch (e) {
      error = switch (e.status) {
        401 || 403 => '需要管理员设备权限。',
        404 => '此后端还不支持在线更新，请先手动安装支持更新的版本。',
        409 => '版本或安装状态已变化，请重新检查。',
        _ => '无法获取发布信息，请稍后重试。',
      };
    } on Object {
      error = '无法连接服务器，请检查网络后重试。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final available = info['state'] == 'available' && error == null;
    final message =
        error ??
        (updated
            ? '更新完成，服务已重新连接。'
            : switch (info['state']) {
              'unsupported' => '此服务器未启用在线更新。',
              'rolled_back' => '新版启动失败，已恢复上一个版本。',
              'failed' => '下载或校验失败，已保留当前版本。',
              'available' => '安装时服务会短暂重启，完成后自动重连。',
              'current' => '已是最新正式版。',
              'no_release' => '还没有可用的正式版。',
              'downloading' => '正在下载并校验安装包…',
              'restarting' || 'idle' => '正在等待服务重新连接…',
              _ => '正在检查 GitHub 正式版…',
            });
    return Scaffold(
      appBar: AppBar(title: const Text('后端更新')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Card.filled(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          updated
                              ? Icons.check_circle_rounded
                              : Icons.dns_rounded,
                          color: theme.colorScheme.primary,
                          size: 34,
                        ),
                        const SizedBox(height: 18),
                        Text(
                          'WingBell Server',
                          style: theme.textTheme.titleLarge,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          '当前版本  ${info['current'] ?? '—'}    ${info['arch'] ?? ''}',
                        ),
                        if (info['latest'] != null)
                          Text('最新版本  ${info['latest']}'),
                        if (busy) ...[
                          const SizedBox(height: 20),
                          const LinearProgressIndicator(),
                        ],
                        const SizedBox(height: 18),
                        Text(
                          message,
                          style: theme.textTheme.bodyMedium,
                          semanticsLabel: message,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                if (!busy)
                  FilledButton.icon(
                    icon: Icon(
                      available
                          ? Icons.system_update_alt_rounded
                          : Icons.refresh_rounded,
                    ),
                    onPressed: () => run(install: available),
                    label: Text(available ? '更新到 ${info['latest']}' : '重新检查'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
