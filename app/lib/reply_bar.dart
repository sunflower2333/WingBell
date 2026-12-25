import 'dart:io';

import 'package:flutter/material.dart';

import 'inbox.dart';
import 'live.dart';

class ReplyBar extends StatefulWidget {
  const ReplyBar({
    super.key,
    required this.box,
    required this.message,
    required this.onClose,
  });
  final Inbox box;
  final Json message;
  final VoidCallback onClose;

  @override
  State<ReplyBar> createState() => _ReplyBarState();
}

class _ReplyBarState extends State<ReplyBar> {
  final text = TextEditingController();
  int? selectedChoice;
  bool busy = false;
  String? error;

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  void choose(int index, String choice) {
    text.value = TextEditingValue(
      text: choice,
      selection: TextSelection.collapsed(offset: choice.length),
    );
    setState(() => selectedChoice = index);
  }

  Future<void> send() async {
    if (busy) return;
    if (text.text.trim().isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      error = null;
    });
    final inbox = widget.box;
    try {
      await inbox.reply(widget.message['id'], text.text);
      if (Platform.isAndroid) {
        final tag = LiveBridge.tag(inbox.id, widget.message);
        await LiveBridge.channel.invokeMethod<void>('cancel', tag);
      }
    } on Object catch (e) {
      error = e is ApiError && [404, 409, 410].contains(e.status)
          ? '此问题已失效或已回复'
          : '发送失败，请检查网络后重试';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final choices =
        (widget.message['choices'] as List?)?.cast<String>() ??
        const <String>[];
    final dark = cs.brightness == Brightness.dark;
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    final chipAnimation = ChipAnimationStyle(
      selectAnimation: AnimationStyle(
        duration: reducedMotion
            ? Duration.zero
            : const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
      ),
    );
    return Material(
      type: MaterialType.transparency,
      clipBehavior: Clip.antiAlias,
      borderRadius: BorderRadius.circular(28),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 14, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 3,
                  height: 17,
                  decoration: BoxDecoration(
                    color: cs.primary,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.message['title'],
                    semanticsLabel: '正在回复「${widget.message['title']}」',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: cs.primary,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '关闭回复',
                  onPressed: busy ? null : widget.onClose,
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ),
            if (choices.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    spacing: 8,
                    children: [
                      for (final (index, choice) in choices.indexed)
                        ChoiceChip(
                          selected: selectedChoice == index,
                          showCheckmark: false,
                          chipAnimationStyle: chipAnimation,
                          shape: const StadiumBorder(),
                          side: BorderSide.none,
                          backgroundColor: cs.primary.withValues(
                            alpha: dark ? .16 : .09,
                          ),
                          selectedColor: cs.primary,
                          label: Text(choice),
                          labelStyle: TextStyle(
                            color: selectedChoice == index
                                ? cs.onPrimary
                                : cs.primary,
                          ),
                          onSelected: busy
                              ? null
                              : (_) => choose(index, choice),
                        ),
                    ],
                  ),
                ),
              ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: TextField(
                    controller: text,
                    autofocus: false,
                    minLines: 1,
                    maxLines: 3,
                    maxLength: 1000,
                    enabled: !busy,
                    onChanged: (_) {
                      if (selectedChoice != null) {
                        setState(() => selectedChoice = null);
                      }
                    },
                    decoration: InputDecoration(
                      hintText: '回复这条消息…',
                      counterText: '',
                      filled: true,
                      fillColor: cs.surfaceContainerLowest.withValues(
                        alpha: dark ? .64 : .57,
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 14,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(26),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: text,
                  builder: (context, value, _) => MessageSendButton(
                    busy: busy,
                    onPressed: busy || value.text.trim().isEmpty ? null : send,
                  ),
                ),
              ],
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(error!, style: TextStyle(color: cs.error)),
              ),
          ],
        ),
      ),
    );
  }
}

class MessageSendButton extends StatelessWidget {
  const MessageSendButton({
    super.key,
    required this.busy,
    required this.onPressed,
    this.label = '发送回复',
  });

  final String label;
  final bool busy;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final active = busy || onPressed != null;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 150);
    return IconButton(
      tooltip: busy ? '正在发送' : label,
      onPressed: onPressed,
      style: ButtonStyle(
        fixedSize: const WidgetStatePropertyAll(Size.square(50)),
        shape: const WidgetStatePropertyAll(CircleBorder()),
        // Scale the painted button while keeping its tap target fixed.
        backgroundBuilder: (_, states, child) => AnimatedScale(
          scale: states.contains(WidgetState.pressed) ? .90 : 1,
          duration: duration,
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: duration,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active ? cs.primary : cs.onSurface.withValues(alpha: .10),
            ),
            child: child,
          ),
        ),
      ),
      icon: AnimatedSwitcher(
        duration: duration,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: ScaleTransition(scale: animation, child: child),
        ),
        child: busy
            ? SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: cs.onPrimary,
                ),
              )
            : Icon(
                Icons.send_rounded,
                color: active
                    ? cs.onPrimary
                    : cs.onSurface.withValues(alpha: .38),
              ),
      ),
    );
  }
}
