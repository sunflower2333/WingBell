import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

// Avatars are bundled presets or bounded inline thumbnails, never URLs.
const avatarSymbols = <String, String>{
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

MemoryImage? _thumbnail(Object? value) {
  if (value is! String ||
      value.length > 96 * 1024 ||
      !value.startsWith('png:iVBORw0KGgo')) {
    return null;
  }
  try {
    final bytes = base64Decode(value.substring(4));
    if (bytes.length < 33) return null;
    final header = ByteData.sublistView(bytes);
    final size = header.getUint32(16);
    if (header.getUint32(12) != 0x49484452 ||
        size == 0 ||
        size > 128 ||
        header.getUint32(20) != size) {
      return null;
    }
    return MemoryImage(bytes);
  } on FormatException {
    return null;
  }
}

class ConversationAvatar extends StatefulWidget {
  const ConversationAvatar(this.name, {super.key, this.avatar, this.size = 52});
  final String name;
  final Object? avatar;
  final double size;

  @override
  State<ConversationAvatar> createState() => _ConversationAvatarState();
}

class _ConversationAvatarState extends State<ConversationAvatar> {
  late MemoryImage? image = _thumbnail(widget.avatar);

  @override
  void didUpdateWidget(ConversationAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.avatar != widget.avatar) image = _thumbnail(widget.avatar);
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size;
    final name = widget.name;
    final preset = avatarSymbols[widget.avatar];
    final seed = name.runes.fold<int>(0, (hash, c) => (hash * 31 + c) & 0xffff);
    final primary = HSLColor.fromColor(Theme.of(context).colorScheme.primary);
    final hue =
        (primary.hue + const [0, 41, -54, 95, -19, 140, -88, 62][seed % 8]) %
        360;
    final fallback = ExcludeSemantics(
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
    if (image == null) return fallback;
    return ClipOval(
      child: Image(
        image: image!,
        width: size,
        height: size,
        fit: BoxFit.cover,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}
