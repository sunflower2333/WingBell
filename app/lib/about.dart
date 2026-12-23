import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app_update.dart';
import 'feather_bell.dart';

export 'app_update.dart' show projectUrl;

class UpdateScope extends InheritedNotifier<AppUpdates> {
  const UpdateScope({super.key, required super.notifier, required super.child});

  static AppUpdates? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<UpdateScope>()?.notifier;
}

class UpdateHint extends StatelessWidget {
  const UpdateHint({super.key, this.chevron = false});
  final bool chevron;

  @override
  Widget build(BuildContext context) {
    final available = UpdateScope.of(context)?.available == true;
    if (!available && !chevron) return const SizedBox.shrink();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (available)
          Badge(
            backgroundColor: Theme.of(context).colorScheme.primary,
            textColor: Theme.of(context).colorScheme.onPrimary,
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
            label: const Text('有新版本'),
          ),
        if (chevron) const Icon(Icons.chevron_right),
      ],
    );
  }
}

Future<String> _version() async {
  final info = await PackageInfo.fromPlatform();
  var revision = 'local';
  try {
    revision = (await rootBundle.loadString('assets/ui/revision.txt')).trim();
  } on FlutterError {
    // A standalone Flutter widget test can run before platform build hooks.
  }
  return '${info.version}-$revision';
}

class AboutFeatherBell extends StatefulWidget {
  const AboutFeatherBell({super.key});
  @override
  State<AboutFeatherBell> createState() => _AboutFeatherBellState();
}

class _AboutFeatherBellState extends State<AboutFeatherBell> {
  late final version = _version();

  void notify(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> openProject() async {
    try {
      if (await launchUrl(
        Uri.parse(projectUrl),
        mode: LaunchMode.externalApplication,
      )) {
        return;
      }
    } on PlatformException {
      // Keep the link accessible even if there is no browser.
    }
    notify('无法打开浏览器，请长按复制链接');
  }

  Future<void> copyProject() async {
    await Clipboard.setData(const ClipboardData(text: projectUrl));
    notify('链接已复制');
  }

  Future<void> openRelease(String version) async {
    try {
      final uri = await deviceReleaseLink(version);
      if (!mounted) return;
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } on Exception {
      // The project link is also available by long press.
    }
    notify('无法打开浏览器，请从项目地址查看发布版本');
  }

  Widget updateTile(AppUpdates updates) {
    final available = updates.available;
    final busy = updates.checking;
    final label =
        busy
            ? '正在检查更新…'
            : available
            ? '下载更新'
            : '检查更新';
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      leading: Icon(
        available ? Icons.download_rounded : Icons.system_update_rounded,
      ),
      title: Text(label),
      subtitle:
          available
              ? Text('当前 ${updates.installed} · 最新 ${updates.latest}')
              : !busy && updates.failed
              ? const Text('检查失败，点按重试')
              : !busy && updates.latest != null
              ? const Text('已是最新版本')
              : null,
      trailing:
          busy
              ? const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
              : Icon(
                available ? Icons.open_in_new_rounded : Icons.refresh_rounded,
                size: 20,
              ),
      onTap:
          busy
              ? null
              : available
              ? () => openRelease(updates.latest!)
              : () => updates.check(manual: true),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final updates = UpdateScope.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('关于')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
                  sliver: SliverList.list(
                    children: [
                      const Center(child: FeatherBell(size: 116)),
                      const SizedBox(height: 10),
                      Text(
                        '羽铃',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      FutureBuilder<String>(
                        future: version,
                        builder:
                            (context, snapshot) => Text(
                              snapshot.data ??
                                  (snapshot.hasError ? '版本暂不可用' : ''),
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 24, 8, 28),
                        child: Text(
                          '羽铃是一款自托管的消息收件箱。你可以按会话查看 AI 助手发来的进度和提醒，直接回复提问。',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            height: 1.6,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (updates != null) ...[
                        updateTile(updates),
                        Divider(
                          height: 1,
                          indent: 48,
                          endIndent: 8,
                          color: colors.outlineVariant,
                        ),
                      ],
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                        ),
                        leading: const Icon(Icons.code_rounded),
                        title: const Text('项目地址'),
                        trailing: const Icon(
                          Icons.open_in_new_rounded,
                          size: 20,
                        ),
                        onTap: openProject,
                        onLongPress: copyProject,
                      ),
                      Divider(
                        height: 1,
                        indent: 48,
                        endIndent: 8,
                        color: colors.outlineVariant,
                      ),
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                        ),
                        leading: const Icon(Icons.description_outlined),
                        title: const Text('开源许可'),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap:
                            () => Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                builder: (_) => const OpenSourceLicenses(),
                              ),
                            ),
                      ),
                    ],
                  ),
                ),
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 26),
                      child: Text(
                        'Powered by Flutter',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

typedef Licenses = Map<String, List<LicenseEntry>>;

class OpenSourceLicenses extends StatefulWidget {
  const OpenSourceLicenses({super.key});
  @override
  State<OpenSourceLicenses> createState() => _OpenSourceLicensesState();
}

class _OpenSourceLicensesState extends State<OpenSourceLicenses> {
  late final packages = collect();

  Future<Licenses> collect() async {
    final result = <String, List<LicenseEntry>>{};
    await for (final entry in LicenseRegistry.licenses) {
      for (final name in entry.packages) {
        (result[name] ??= []).add(entry);
      }
    }
    return result;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('开源许可')),
    body: SafeArea(
      child: FutureBuilder<Licenses>(
        future: packages,
        builder: (context, snapshot) {
          if (snapshot.hasError) return const Center(child: Text('无法加载开源许可'));
          final licenses = snapshot.data;
          if (licenses == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (licenses.isEmpty) return const Center(child: Text('暂无开源许可'));
          final names =
              licenses.keys.toList()
                ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
          return Scrollbar(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              itemCount: names.length,
              itemBuilder: (context, index) {
                final name = names[index];
                return ListTile(
                  title: Text(name),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap:
                      () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder:
                              (_) => LicenseText(
                                name: name,
                                entries: licenses[name]!,
                              ),
                        ),
                      ),
                );
              },
            ),
          );
        },
      ),
    ),
  );
}

class LicenseText extends StatelessWidget {
  const LicenseText({super.key, required this.name, required this.entries});
  final String name;
  final List<LicenseEntry> entries;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(name)),
    body: SafeArea(
      child: SelectionArea(
        child: ListView.separated(
          padding: const EdgeInsets.all(20),
          itemCount: entries.length,
          separatorBuilder: (_, _) => const Divider(height: 36),
          itemBuilder:
              (context, index) => Text(
                entries[index].paragraphs.map((p) => p.text).join('\n\n'),
                style: const TextStyle(height: 1.55),
              ),
        ),
      ),
    ),
  );
}
