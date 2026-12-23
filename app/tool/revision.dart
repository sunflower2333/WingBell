import 'dart:io';

// Run before Flutter assembles assets. Only the revision goes in the bundle.
void main() {
  final app = File.fromUri(Platform.script).parent.parent;
  String git(List<String> args) {
    final result = Process.runSync('git', args, workingDirectory: app.path);
    if (result.exitCode != 0) throw StateError('Git revision unavailable');
    return (result.stdout as String).trim();
  }

  var revision = 'local';
  try {
    final hash = git(['rev-parse', '--short=7', 'HEAD']);
    final changes = git([
      'status',
      '--porcelain=v1',
      '--untracked-files=normal',
    ]);
    revision = changes.isEmpty ? hash : '$hash-dirty';
  } on ProcessException {
    // An exported source archive may have no Git executable.
  } on StateError {
    // Never reuse an old revision when building without a .git directory.
  }
  // CI may create platform metadata (e.g. Podfile.lock) after checkout.
  final checkout = Platform.environment['WINGBELL_CHECKOUT_REVISION'];
  if (Platform.environment['GITHUB_ACTIONS'] == 'true' &&
      checkout != null &&
      RegExp(r'^[a-f0-9]{7,40}(-dirty)?$').hasMatch(checkout)) {
    revision = checkout;
  }
  final stamp = File('${app.path}/assets/ui/revision.txt');
  if (!stamp.existsSync() || stamp.readAsStringSync() != revision) {
    stamp.writeAsStringSync(revision);
  }
  stdout.writeln('WingBell revision $revision');
}
