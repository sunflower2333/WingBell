import 'package:flutter/material.dart';

// Resolve only bundled presets. Never interpret a message as a URI, file,
// markup, or a font identifier.
const _symbols = <String, String>{
  'robot': '🤖',
  'fox': '🦊',
  'cat': '🐱',
  'panda': '🐼',
  'owl': '🦉',
  'penguin': '🐧',
  'whale': '🐳',
  'rocket': '🚀',
  'planet': '🪐',
  'star': '⭐',
  'leaf': '🌿',
  'bell': '🔔',
  'books': '📚',
  'palette': '🎨',
  'gear': '⚙️',
  'satellite': '🛰️',
};

class ConversationAvatar extends StatelessWidget {
  const ConversationAvatar(this.name, {super.key, this.avatar, this.size = 52});
  final String name;
  final Object? avatar;
  final double size;

  @override
  Widget build(BuildContext context) {
    final preset = _symbols[avatar];
    final seed = name.runes.fold<int>(0, (hash, c) => (hash * 31 + c) & 0xffff);
    final primary = HSLColor.fromColor(Theme.of(context).colorScheme.primary);
    final hue =
        (primary.hue + const [0, 41, -54, 95, -19, 140, -88, 62][seed % 8]) %
        360;
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              HSLColor.fromAHSL(
                1,
                (hue + 14) % 360,
                .74,
                preset == null ? .64 : .83,
              ).toColor(),
              HSLColor.fromAHSL(
                1,
                hue,
                .63,
                preset == null ? .39 : .60,
              ).toColor(),
            ],
          ),
        ),
        child: Text(
          preset ?? (name.isEmpty ? '?' : name.characters.first.toUpperCase()),
          textScaler: TextScaler.noScaling,
          style: TextStyle(
            color: Colors.white,
            fontWeight: preset == null ? FontWeight.w600 : FontWeight.normal,
            fontSize: size * (preset == null ? .415 : .56),
            height: 1.15,
          ),
        ),
      ),
    );
  }
}
