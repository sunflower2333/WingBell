import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:url_launcher/url_launcher.dart';

final _bullet = RegExp(r'^[-*+] +');
final _blockMarker = RegExp(r'^(?:>{1,6}|#{1,6}) +');
final _inlineMarkup = RegExp(r'`([^`]+)`|\*\*([^*]+)\*\*');
final _embedded = RegExp(r'!\[([^\]\n]*)\]\(cid:image\)');

// Compact blank lines in the snippet without changing the stored Markdown.
String messagePreview(String body) => body
    .replaceAllMapped(_embedded, (m) => m[1]!.isEmpty ? '[图片]' : '[图片] ${m[1]}')
    .split('\n')
    .map((line) => line.trim())
    .where((line) => line.isNotEmpty)
    .map(
      (line) => line
          .replaceFirst(_blockMarker, '')
          .replaceFirst(_bullet, '• ')
          .replaceAllMapped(_inlineMarkup, (match) => match[1] ?? match[2]!),
    )
    .join('\n');

bool _webAddress(Uri uri) =>
    (uri.isScheme('https') || uri.isScheme('http')) &&
    uri.host.isNotEmpty &&
    uri.userInfo.isEmpty;

Future<void> _openLink(BuildContext context, String? href) async {
  final uri = Uri.tryParse(href ?? '');
  final messenger = ScaffoldMessenger.of(context);
  if (uri == null || !_webAddress(uri)) {
    messenger.showSnackBar(
      const SnackBar(content: Text('仅支持 HTTP 和 HTTPS 网页链接')),
    );
    return;
  }
  try {
    if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
  } on Exception {
    // Keep the address available when there is no browser.
  }
  if (!context.mounted) return;
  messenger.showSnackBar(
    SnackBar(
      content: const Text('无法打开链接'),
      action: SnackBarAction(
        label: '复制链接',
        onPressed: () => Clipboard.setData(ClipboardData(text: uri.toString())),
      ),
    ),
  );
}

class MessageMarkdown extends StatelessWidget {
  const MessageMarkdown(this.body, {super.key, this.image});
  final String body;
  final Object? image;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final paragraph = theme.textTheme.bodyMedium!.copyWith(
      height: 1.55,
      color: colors.onSurface,
    );
    // A message can carry one attachment. Avoid decoding the same image
    // repeatedly if untrusted Markdown references it more than once.
    final marker = _embedded.firstMatch(body);
    final markdown = marker == null
        ? image == null
              ? body
              : '$body\n\n![图片](cid:image)'
        : body.substring(0, marker.end) +
              body.substring(marker.end).replaceAll(_embedded, '[图片]');
    // Select across paragraphs without intercepting taps on inline links.
    return SelectionArea(
      child: MarkdownBody(
        key: ObjectKey(image),
        data: markdown,
        styleSheet: MarkdownStyleSheet(
          p: paragraph,
          blockquote: paragraph,
          blockquotePadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 10,
          ),
          blockquoteDecoration: BoxDecoration(
            color: colors.surfaceContainer,
            border: Border(left: BorderSide(color: colors.primary, width: 3)),
            borderRadius: const BorderRadius.horizontal(
              right: Radius.circular(12),
            ),
          ),
          a: TextStyle(
            color: colors.primary,
            decoration: TextDecoration.underline,
            decorationColor: colors.primary,
          ),
        ),
        onTapLink: (_, href, _) => _openLink(context, href),
        sizedImageBuilder: (image) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: image.uri.toString() == 'cid:image'
              ? EmbeddedImage(this.image, alt: image.alt)
              : _MessageImage(
                  key: ValueKey(image.uri),
                  uri: image.uri,
                  alt: image.alt?.trim() ?? '',
                ),
        ),
      ),
    );
  }
}

class ImageSnippet extends StatelessWidget {
  const ImageSnippet({
    super.key,
    required this.body,
    required this.image,
    required this.expanded,
  });
  final String body;
  final Object image;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final marker = _embedded.firstMatch(body);
    final before = messagePreview(body.substring(0, marker?.start));
    final after = marker == null
        ? ''
        : messagePreview(body.substring(marker.end).replaceAll(_embedded, ''));
    final style = TextStyle(
      height: 1.5,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    Widget text(String s) => Text(
      s,
      maxLines: expanded ? null : 3,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (before.isNotEmpty) ...[text(before), const SizedBox(height: 9)],
        EmbeddedImage(image, thumbnail: true, alt: marker?[1]),
        if (after.isNotEmpty) ...[const SizedBox(height: 9), text(after)],
      ],
    );
  }
}

// Validate media received from a custom server before allocating a pixel buffer.
class EmbeddedImage extends StatefulWidget {
  const EmbeddedImage(
    this.encoded, {
    super.key,
    this.alt,
    this.thumbnail = false,
  });
  final Object? encoded;
  final String? alt;
  final bool thumbnail;

  @override
  State<EmbeddedImage> createState() => _EmbeddedImageState();
}

class _EmbeddedImageState extends State<EmbeddedImage> {
  late Future<Uint8List?> bytes = decode(widget.encoded);

  static Future<Uint8List?> decode(Object? value) async {
    if (value is! String ||
        value.isEmpty ||
        value.length > 174764 ||
        !(value.startsWith('iVBORw0KGgo') || value.startsWith('/9j/'))) {
      return null;
    }
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    try {
      final data = base64Decode(value);
      if (data.length > 128 * 1024) return null;
      buffer = await ui.ImmutableBuffer.fromUint8List(data);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      if (descriptor.width > 2048 ||
          descriptor.height > 2048 ||
          descriptor.width * descriptor.height > 2097152) {
        return null;
      }
      return data;
    } on Exception {
      return null;
    } finally {
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  @override
  void didUpdateWidget(EmbeddedImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.encoded != oldWidget.encoded) bytes = decode(widget.encoded);
  }

  @override
  Widget build(BuildContext context) {
    const error = Text('内嵌图片不可用');
    return FutureBuilder<Uint8List?>(
      future: bytes,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const SizedBox(height: 36);
        }
        final data = snapshot.data;
        if (data == null) return error;
        final bound = widget.thumbnail ? 720 : 2048;
        return ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: widget.thumbnail ? 190 : 600,
              maxWidth: widget.thumbnail ? 320 : 720,
            ),
            child: Image(
              image: ResizeImage(
                MemoryImage(data),
                width: bound,
                height: bound,
                policy: ResizeImagePolicy.fit,
              ),
              fit: BoxFit.contain,
              semanticLabel: widget.alt ?? '内嵌图片',
              errorBuilder: (_, _, _) => error,
            ),
          ),
        );
      },
    );
  }
}

// Opening a message must not contact an image host until the reader opts in.
class _MessageImage extends StatefulWidget {
  const _MessageImage({super.key, required this.uri, required this.alt});
  final Uri uri;
  final String alt;

  @override
  State<_MessageImage> createState() => _MessageImageState();
}

class _MessageImageState extends State<_MessageImage> {
  int attempt = 0;

  Widget prompt({bool failed = false}) => TextButton.icon(
    icon: Icon(failed ? Icons.refresh_rounded : Icons.image_outlined),
    label: Text(
      [
        if (widget.alt.isNotEmpty) widget.alt,
        '${failed ? '加载失败，点按重试' : '点按加载图片'} · ${widget.uri.host}',
      ].join('\n'),
    ),
    onPressed: () => setState(() => attempt++),
  );

  @override
  Widget build(BuildContext context) {
    final uri = widget.uri;
    if (!uri.isScheme('https') || !_webAddress(uri)) {
      return Text('${widget.alt.isEmpty ? '图片' : widget.alt}（仅支持 HTTPS 图片）');
    }
    if (attempt == 0) return prompt();
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 360),
      child: Image(
        key: ValueKey(attempt),
        image: ResizeImage(
          NetworkImage(uri.toString()),
          width: 1600,
          height: 1600,
          policy: ResizeImagePolicy.fit,
        ),
        fit: BoxFit.contain,
        semanticLabel: widget.alt.isEmpty ? '图片' : widget.alt,
        frameBuilder: (_, child, frame, _) => frame == null
            ? const Padding(
                padding: EdgeInsets.all(12),
                child: SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(),
                ),
              )
            : child,
        errorBuilder: (_, _, _) => prompt(failed: true),
      ),
    );
  }
}
