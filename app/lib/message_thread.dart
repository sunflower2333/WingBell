import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;

import 'conversation.dart';
import 'inbox.dart';

/// Swap content inside the current glass pane. Keep the thread mounted so
/// returning from a message restores its exact scroll position and draft.
class ReaderPane extends StatefulWidget {
  const ReaderPane({super.key, required this.child, this.article});
  final Widget child;
  final Widget? article;

  @override
  State<ReaderPane> createState() => _ReaderPaneState();
}

class _ReaderPaneState extends State<ReaderPane>
    with SingleTickerProviderStateMixin {
  late Widget? _article = widget.article;
  late final _progress =
      AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 160),
        value: _article == null ? 0 : 1,
      )..addStatusListener((status) {
        if (status == AnimationStatus.dismissed) _article = null;
      });

  @override
  void didUpdateWidget(ReaderPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    _article = widget.article ?? oldWidget.article ?? _article;
    if ((widget.article == null) == (oldWidget.article == null)) return;
    final opening = widget.article != null;
    if (MediaQuery.disableAnimationsOf(context)) {
      _progress.value = opening ? 1 : 0;
    } else if (opening) {
      _progress.forward();
    } else {
      _progress.reverse();
    }
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _progress,
    child: widget.child,
    builder: (context, child) {
      final t = _progress.value;
      return Stack(
        fit: StackFit.expand,
        children: [
          Visibility(
            visible: t < 1,
            maintainState: true,
            child: IgnorePointer(
              ignoring: widget.article != null,
              child: Opacity(
                opacity: 1 - const Interval(0, .55).transform(t),
                child: child,
              ),
            ),
          ),
          if (_article != null)
            IgnorePointer(
              ignoring: widget.article == null,
              child: Opacity(
                opacity: const Interval(.35, 1).transform(t),
                child: _article,
              ),
            ),
        ],
      );
    },
  );
}

// Pin the initial message to the bottom. Older messages grow upwards and
// new deliveries grow below that boundary, preserving the reader's position.
class MessageThread extends StatefulWidget {
  const MessageThread({
    super.key,
    required this.items,
    required this.linked,
    required this.composing,
    this.hasComposer = false,
    required this.filtering,
    required this.insets,
    required this.row,
  });
  final List<Json> items;
  final int? linked;
  final bool composing;
  final bool hasComposer;
  final bool filtering;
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
      _toEnd();
    });
  }

  void _toEnd() {
    if (!scroll.hasClients) return;
    final end = scroll.position.maxScrollExtent;
    if (MediaQuery.disableAnimationsOf(context)) {
      scroll.jumpTo(end);
    } else {
      scroll.animateTo(
        end,
        duration: const Duration(milliseconds: 245),
        curve: Curves.easeOutCubic,
      );
    }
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
    return LayoutBuilder(
      builder: (context, constraints) {
        final height = constraints.maxHeight;
        // The card and composer already have facing margins. Only a thread
        // without a composer needs a separate footer above the gesture area.
        final gap = widget.hasComposer ? 0.0 : (height < 480 ? 40.0 : 60.0);
        // Keep the initial anchor stable through reply/selection transitions.
        final base = safe + (widget.hasComposer ? 84 : 0);
        final bottom = widget.hasComposer && !widget.composing
            ? widget.insets.bottom.clamp(base, double.infinity)
            : base;
        final tail = gap + bottom;
        return Stack(
          alignment: Alignment.bottomCenter,
          children: [
            CustomScrollView(
              controller: scroll,
              // Reserve space below the initial boundary, never between
              // the existing messages and new arrivals.
              anchor: height > tail ? 1 - tail / height : 0,
              center: center,
              physics: const AlwaysScrollableScrollPhysics(),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                SliverToBoxAdapter(child: SizedBox(height: widget.insets.top)),
                SliverList.builder(
                  itemCount: widget.items.length - newer,
                  itemBuilder: (context, i) => widget.row(context, i + newer),
                ),
                const SliverToBoxAdapter(key: center, child: SizedBox.shrink()),
                if (newer > 0)
                  SliverList.builder(
                    itemCount: newer,
                    itemBuilder: (context, i) =>
                        widget.row(context, newer - 1 - i),
                  ),
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: tail,
                    child: widget.filtering && !widget.composing
                        ? Padding(
                            padding: EdgeInsets.only(bottom: bottom + 8),
                            child: _ThreadEnd(
                              label: '共 ${widget.items.length} 条结果',
                            ),
                          )
                        : null,
                  ),
                ),
                SliverToBoxAdapter(
                  child: TimelineTail(
                    height: (widget.insets.bottom - tail).clamp(
                      0.0,
                      double.infinity,
                    ),
                  ),
                ),
                ThreadRefresh.footer,
              ],
            ),
            if (!widget.composing)
              Padding(
                padding: EdgeInsets.only(bottom: bottom + 12),
                child: ListenableBuilder(
                  listenable: scroll,
                  child: FilledButton.tonalIcon(
                    onPressed: _toEnd,
                    icon: const Icon(Icons.arrow_downward_rounded, size: 18),
                    label: Text(widget.filtering ? '回到末条' : '回到最新'),
                  ),
                  builder: (context, child) {
                    final show =
                        scroll.hasClients &&
                        scroll.position.hasContentDimensions &&
                        scroll.position.extentAfter > gap + 40;
                    return AnimatedSwitcher(
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : const Duration(milliseconds: 160),
                      child: show ? child : null,
                    );
                  },
                ),
              ),
          ],
        );
      },
    );
  }
}

// Let the viewport itself open the gap. The further the finger pulls beyond
// the last message, the more resistance it feels. Release uses Flutter's
// spring without carrying the upward fling past the refresh indicator.
class _ThreadPhysics extends BouncingScrollPhysics {
  const _ThreadPhysics({super.parent});

  @override
  _ThreadPhysics applyTo(ScrollPhysics? ancestor) =>
      _ThreadPhysics(parent: buildParent(ancestor));

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    if (offset >= 0 || -offset <= position.extentAfter) {
      return super.applyPhysicsToUserOffset(position, offset);
    }
    const limit = 96.0;
    final extra = -offset - position.extentAfter;
    final pulled = (position.pixels - position.maxScrollExtent).clamp(
      0.0,
      limit,
    );
    return -position.extentAfter - (limit - pulled) * extra / (limit + extra);
  }

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) => super.createBallisticSimulation(
    position,
    position.pixels > position.maxScrollExtent ? 0 : velocity,
  );
}

/// Keep the indicator between the newest message and the fixed composer.
class ThreadRefresh extends StatefulWidget {
  const ThreadRefresh({
    super.key,
    required this.onRefresh,
    required this.bottom,
    required this.child,
  });

  final Future<bool> Function() onRefresh;
  final double bottom;
  final Widget child;

  // Extending the list during the first bounce gives the spring a closer
  // stopping point. Removing this space after the fade starts a second bounce.
  static const footer = SliverToBoxAdapter(child: Builder(builder: _footer));

  static Widget _footer(BuildContext context) {
    final space = context.dependOnInheritedWidgetOfExactType<_RefreshSpace>();
    return SizedBox(height: space?.extent ?? 0);
  }

  @override
  State<ThreadRefresh> createState() => _ThreadRefreshState();
}

class _RefreshSpace extends InheritedWidget {
  const _RefreshSpace({required this.extent, required super.child});
  final double extent;

  @override
  bool updateShouldNotify(_RefreshSpace oldWidget) =>
      extent != oldWidget.extent;
}

enum _Stage { idle, pulling, armed, loading, done, failed }

class _ThreadRefreshState extends State<ThreadRefresh> {
  static const _holdExtent = 36.0;
  _Stage stage = _Stage.idle;
  double gap = 0;
  bool fading = false;
  Timer? hide;

  bool get holding =>
      stage == _Stage.loading || stage == _Stage.done || stage == _Stage.failed;

  void _show(_Stage next) {
    if (next == stage) return;
    hide?.cancel();
    setState(() => stage = next);
  }

  bool _scroll(ScrollNotification event) {
    if (event is! ScrollUpdateNotification ||
        event.depth != 0 ||
        event.metrics.axis != Axis.vertical) {
      return false;
    }
    final distance =
        event.metrics.pixels -
        event.metrics.maxScrollExtent +
        (holding ? _holdExtent : 0);
    final next = distance.clamp(-20.0, double.infinity);
    if (next != gap) setState(() => gap = next);
    if (!holding && event.dragDetails != null) {
      _show(
        gap >= 48
            ? _Stage.armed
            : gap > 0
            ? _Stage.pulling
            : _Stage.idle,
      );
    }
    return false;
  }

  void _release({bool cancel = false}) {
    // Install the footer before the first spring frame. Scroll end can arrive
    // during viewport layout and a fast rebound can skip the threshold.
    if (!cancel && stage == _Stage.armed) {
      unawaited(_refresh());
    } else if (!holding) {
      _show(_Stage.idle);
    }
  }

  Future<void> _refresh() async {
    _show(_Stage.loading);
    final (success, _) = await (
      widget.onRefresh(),
      Future<void>.delayed(const Duration(milliseconds: 350)),
    ).wait;
    if (!mounted) return;
    _show(success ? _Stage.done : _Stage.failed);
    hide = Timer(Duration(milliseconds: success ? 850 : 1300), () {
      setState(() => fading = true);
    });
  }

  void _finishFade() {
    if (!fading) return;
    setState(() {
      stage = _Stage.idle;
      fading = false;
    });
  }

  @override
  void dispose() {
    hide?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final label = switch (stage) {
      _Stage.idle => null,
      _Stage.pulling => '上拉刷新',
      _Stage.armed => '松开刷新',
      _Stage.loading => '正在刷新',
      _Stage.done => '已到最新',
      _Stage.failed => '刷新失败，请重试',
    };
    return NotificationListener<ScrollNotification>(
      onNotification: _scroll,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ScrollConfiguration(
            behavior: ScrollConfiguration.of(
              context,
            ).copyWith(physics: const _ThreadPhysics(), overscroll: false),
            child: Listener(
              onPointerUp: (_) => _release(),
              onPointerCancel: (_) => _release(cancel: true),
              child: _RefreshSpace(
                extent: holding ? _holdExtent : 0,
                child: widget.child,
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            // 12 logical pixels below the card and 8 above the composer.
            bottom: (widget.bottom - 8).clamp(0.0, double.infinity),
            height: gap + 20,
            child: IgnorePointer(
              child: ClipRect(
                child: Center(
                  child: AnimatedOpacity(
                    opacity: fading ? 0 : 1,
                    onEnd: _finishFade,
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 140),
                    child: label == null || gap < 0
                        ? null
                        : Semantics(
                            liveRegion: true,
                            child: _ThreadEnd(
                              label: label,
                              busy: stage == _Stage.loading,
                            ),
                          ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ThreadEnd extends StatelessWidget {
  const _ThreadEnd({required this.label, this.busy = false});
  final String label;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rule = SizedBox(
      width: 28,
      child: Divider(height: 1, color: theme.colorScheme.outlineVariant),
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        rule,
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (busy) ...[
                const SizedBox(width: 8),
                const SizedBox.square(
                  dimension: 13,
                  child: CircularProgressIndicator(strokeWidth: 1.6),
                ),
              ],
            ],
          ),
        ),
        rule,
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
