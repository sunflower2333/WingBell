import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;

import 'conversation.dart';
import 'inbox.dart';

// Pin the initial message to the bottom. Older messages grow upwards and
// new deliveries grow below that boundary, preserving the reader's position.
class MessageThread extends StatefulWidget {
  const MessageThread({
    super.key,
    required this.items,
    required this.linked,
    required this.composing,
    required this.insets,
    required this.row,
  });
  final List<Json> items;
  final int? linked;
  final bool composing;
  final EdgeInsets insets;
  final IndexedWidgetBuilder row;
  @override
  State<MessageThread> createState() => _ThreadState();
}

class _ThreadState extends State<MessageThread> {
  final scroll = ScrollController(keepScrollOffset: false);
  late final Json boundary;
  @override
  void initState() {
    super.initState();
    final first = widget.items.firstWhere(
      (m) => m['id'] == widget.linked,
      orElse: () => widget.items.first,
    );
    boundary = {'created': first['created'], 'id': first['id']};
  }

  @override
  void didUpdateWidget(MessageThread oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.composing ||
        !scroll.hasClients ||
        scroll.position.extentAfter > 2 ||
        recentFirst(widget.items.first, oldWidget.items.first) >= 0) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.composing || !scroll.hasClients) return;
      final end = scroll.position.maxScrollExtent;
      if (MediaQuery.disableAnimationsOf(context)) {
        scroll.jumpTo(end);
      } else {
        scroll.animateTo(
          end,
          duration: const Duration(milliseconds: 215),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final newer = widget.items
        .takeWhile((item) => recentFirst(item, boundary) < 0)
        .length;
    const center = ValueKey('thread-end');
    final safe = MediaQuery.viewPaddingOf(context).bottom;
    return CustomScrollView(
      controller: scroll,
      anchor: 1,
      center: center,
      physics: const AlwaysScrollableScrollPhysics(),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverToBoxAdapter(child: SizedBox(height: widget.insets.top)),
        SliverList.builder(
          itemCount: widget.items.length - newer,
          itemBuilder: (context, i) => widget.row(context, i + newer),
        ),
        SliverToBoxAdapter(child: SizedBox(height: safe)),
        const SliverToBoxAdapter(key: center, child: SizedBox.shrink()),
        if (newer > 0)
          SliverList.builder(
            itemCount: newer,
            itemBuilder: (context, i) => widget.row(context, newer - 1 - i),
          ),
        SliverToBoxAdapter(
          child: TimelineTail(
            height: (widget.insets.bottom - safe).clamp(0.0, double.infinity),
          ),
        ),
      ],
    );
  }
}

// Only scroll the distance hidden by the composer. A tap inside the list
// must never create a new scroll position or turn the row into its center.
class ReplyVisibility extends StatefulWidget {
  const ReplyVisibility({
    super.key,
    required this.active,
    required this.insets,
    required this.keyboard,
    required this.child,
  });
  final bool active;
  final EdgeInsets insets;
  final double keyboard;
  final Widget child;

  @override
  State<ReplyVisibility> createState() => _ReplyVisibilityState();
}

class _ReplyVisibilityState extends State<ReplyVisibility> {
  @override
  void initState() {
    super.initState();
    if (widget.active) reveal();
  }

  @override
  void didUpdateWidget(ReplyVisibility old) {
    super.didUpdateWidget(old);
    if (widget.active &&
        (!old.active ||
            widget.insets.bottom > old.insets.bottom ||
            widget.keyboard > old.keyboard)) {
      reveal();
    }
  }

  void reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.active) return;
      final box = context.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) return;
      final viewport = RenderAbstractViewport.of(box) as RenderBox;
      final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
      final overlap =
          top + box.size.height + widget.insets.bottom - viewport.size.height;
      final amount = overlap.clamp(
        0.0,
        (top - widget.insets.top).clamp(0.0, double.infinity),
      );
      if (amount < 1 || top >= viewport.size.height) return;
      final position = Scrollable.of(context).position;
      final target = (position.pixels + amount).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if (MediaQuery.disableAnimationsOf(context)) {
        position.jumpTo(target);
      } else {
        position.animateTo(
          target,
          duration: const Duration(milliseconds: 225),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// Reserve space immediately on open and release it gently at the end of a list.
class TimelineTail extends StatefulWidget {
  const TimelineTail({super.key, required this.height});
  final double height;
  @override
  State<TimelineTail> createState() => _TimelineTailState();
}

class _TimelineTailState extends State<TimelineTail> {
  bool shrinking = false;

  @override
  void didUpdateWidget(TimelineTail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.height != oldWidget.height) {
      shrinking = widget.height < oldWidget.height;
    }
  }

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(end: widget.height),
    duration: shrinking && !MediaQuery.disableAnimationsOf(context)
        ? const Duration(milliseconds: 180)
        : Duration.zero,
    curve: Curves.easeOutCubic,
    builder: (_, value, _) => SizedBox(height: value),
  );
}
