import 'dart:convert';
import 'dart:io';

// Only public SDK fields in the template may enter the application binary.
void main() {
  final env = Platform.environment;
  final template =
      jsonDecode(File('config.example.json').readAsStringSync()) as Map;
  final raw = env['WINGBELL_CLIENT_JSON'] ?? '';
  final legacy = raw.isEmpty ? <String, dynamic>{} : jsonDecode(raw) as Map;
  final settings = <String, String>{};
  for (final String name in template.keys) {
    final value = env[name] ?? '';
    settings[name] = value.isNotEmpty ? value : legacy[name] ?? '';
  }
  if (settings['OPPO_APP_KEY']!.isEmpty !=
      settings['OPPO_CLIENT_SECRET']!.isEmpty) {
    throw StateError(
      'Set both OPPO_APP_KEY and OPPO_CLIENT_SECRET or omit both',
    );
  }
  File('client.json').writeAsStringSync(jsonEncode(settings));
}
