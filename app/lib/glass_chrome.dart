import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter_miuix/miuix.dart' as mx;
import 'about.dart';

class GlassChrome extends StatefulWidget {
  const GlassChrome({
    super.key,
    required this.title,
    required this.content,
    this.leading,
    this.page = 0,
    this.section,
    this.hideHeader = false,
    this.pending = 0,
    this.actions = const [],
    this.searchField,
    this.notice,
    this.tab = 0,
    this.middleTab,
    this.onSelect,
    this.onSearch,
    this.reply,
  });

  final String title;
  final Widget Function(EdgeInsets insets) content;
  final Widget? leading;
  final int page;
  final String? section;
  final bool hideHeader;
  final int pending;
  final List<Widget> actions;
  final Widget? searchField;
  final Widget? notice;
  final int tab;
  // Only the pane with tab content moves. The tablet's list owns the dock
  // but stays in place while its adjacent pane switches tabs.
  final Widget Function(EdgeInsets insets)? middleTab;
  final ValueChanged<int>? onSelect;
  final VoidCallback? onSearch;
  final Widget? reply;

  @override
  State<GlassChrome> createState() => _GlassChromeState();
}

class _GlassChromeState extends State<GlassChrome>
    with SingleTickerProviderStateMixin {
  final _backdrop = mx.MiuixLayerBackdrop();
  // The header and body share one spring. The glass and dock stay stationary.
  static final _spring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 700,
    ratio: .9,
  );
  late final AnimationController _position;
  late int _first, _last;

  @override
  void initState() {
    super.initState();
    _first = _last = widget.tab;
    _position =
        AnimationController.unbounded(vsync: this, value: widget.tab.toDouble())
          ..addStatusListener((status) {
            if (status == AnimationStatus.completed) {
              setState(() => _first = _last = widget.tab);
            }
          });
  }

  @override
  void didUpdateWidget(GlassChrome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tab == widget.tab) return;
    final target = widget.tab.toDouble();
    if (widget.middleTab == null || MediaQuery.disableAnimationsOf(context)) {
      _first = _last = widget.tab;
      _position.value = target;
      return;
    }
    _first = math.min(_first, widget.tab);
    _last = math.max(_last, widget.tab);
    _position.animateWith(
      SpringSimulation(
        _spring,
        _position.value,
        target,
        _position.velocity,
        tolerance: const Tolerance(distance: .0005, velocity: .02),
        snapToEnd: true,
      ),
    );
  }

  // Use the collapsed bar so the session name stays between the two actions.
  final _compact = mx.MiuixExitUntilCollapsedScrollBehavior(
    state: mx.MiuixTopAppBarState(
      initialHeightOffsetLimit: -160,
      initialHeightOffset: -160,
      initialContentOffset: -160,
    ),
  );
  ColorScheme? _source;
  late mx.MiuixThemeData _theme;
  late mx.MiuixGlassMaterial _frostedGlass;

  // Ease the blur out below the title so the first row stays sharp.
  static const _headerMask = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    stops: [0, .64, .72, .82, .92, .97, 1],
    colors: [
      Color(0xFFFFFFFF),
      Color(0xFFFFFFFF),
      Color(0xDFFFFFFF),
      Color(0x80FFFFFF),
      Color(0x20FFFFFF),
      Color(0x04FFFFFF),
      Color(0x00FFFFFF),
    ],
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cs = Theme.of(context).colorScheme;
    if (_source == cs) return;
    _source = cs;
    final dark = cs.brightness == Brightness.dark;
    final colors = mx.miuixColorsFromSeed(seed: cs.primary, dark: dark);
    _theme = dark
        ? mx.MiuixThemeData.dark(colors: colors)
        : mx.MiuixThemeData.light(colors: colors);
    // Tint the sampled backdrop once. Keep the text field on its own surface.
    _frostedGlass = mx.MiuixGlassMaterial(
      blurRadius: 26,
      first: mx.MiuixGlassColorLayer(
        cs.surface.withValues(alpha: dark ? .22 : .13),
        mx.MiuixGlassColorBlendMode.srcOver,
      ),
      second: mx.MiuixGlassColorLayer(
        cs.primary.withValues(alpha: dark ? .07 : .045),
        mx.MiuixGlassColorBlendMode.srcOver,
      ),
    );
  }

  @override
  void dispose() {
    _position.dispose();
    _compact.state.dispose();
    _backdrop.dispose();
    super.dispose();
  }

  Widget? dock(ColorScheme cs) {
    final dark = cs.brightness == Brightness.dark;
    final reply = widget.reply;
    final select = widget.onSelect;
    if (select == null && reply == null) return null;
    return SafeArea(
      key: reply?.key ?? const ValueKey("navigation"),
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: reply != null ? 620 : 404,
              maxHeight: MediaQuery.sizeOf(context).height * .55,
            ),
            child: reply != null
                ? mx.MiuixGlassPanel(
                    backdrop: _backdrop,
                    material: mx.MiuixGlassMaterials.puredThinGlass(dark),
                    shape: const mx.MiuixGlassShape(cornerRadius: 28),
                    stroke: mx.MiuixGlassStrokes.forTheme(dark),
                    shading: false,
                    shadow: mx.MiuixGlassShadows.floating,
                    child: SingleChildScrollView(
                      primary: false,
                      reverse: true,
                      child: reply,
                    ),
                  )
                : GlassTabBar(
                    backdrop: _backdrop,
                    selectedIndex: widget.tab,
                    onSelect: select!,
                    items: [
                      const mx.MiuixGlassNavigationItem(
                        icon: Icon(Icons.forum_outlined),
                        label: '会话',
                      ),
                      mx.MiuixGlassNavigationItem(
                        icon: Badge.count(
                          count: widget.pending,
                          isLabelVisible: widget.pending > 0,
                          backgroundColor: cs.primary,
                          textColor: cs.onPrimary,
                          child: const Icon(Icons.reply_rounded),
                        ),
                        label: '待回复',
                      ),
                      mx.MiuixGlassNavigationItem(
                        icon: Badge(
                          isLabelVisible:
                              UpdateScope.of(context)?.available == true,
                          child: const Icon(Icons.tune_rounded),
                        ),
                        label: '设置',
                      ),
                    ],
                    search: mx.MiuixGlassIconButton(
                      backdrop: _backdrop,
                      size: 60,
                      tooltip: '搜索消息',
                      shadow: mx.MiuixGlassShadows.floating,
                      onPressed: widget.onSearch,
                      child: const Icon(Icons.search_rounded, size: 27),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // The glass app bar centers its title using MediaQuery, even when it
    // occupies just one pane of a wider window.
    return LayoutBuilder(
      builder: (context, constraints) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            size: Size(constraints.maxWidth, media.size.height),
          ),
          child: _scaffold(context),
        );
      },
    );
  }

  Widget _scaffold(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = cs.brightness == Brightness.dark;
    final bg = dark ? cs.surface : cs.surfaceContainerLow;
    Widget strip(
      Widget child,
      Widget Function() middle, {
      bool header = false,
    }) {
      if (widget.middleTab == null) return child;
      return _TabStrip(
        position: _position,
        index: widget.tab,
        first: _first,
        last: _last,
        header: header,
        middle: middle,
        child: child,
      );
    }

    Widget titleBar({bool intermediate = false}) => mx.MiuixGlassTopAppBar(
      title: intermediate
          ? '待回复'
          : widget.hideHeader ||
                widget.searchField != null ||
                widget.notice != null
          ? ''
          : widget.title,
      scrollBehavior: _compact,
      backdrop: _backdrop,
      backgroundAlpha: 0,
      isContentScrolled: true,
      navigationIcon: intermediate ? null : widget.leading,
      actions: [
        if (!intermediate) ...widget.actions,
        if (widget.onSelect == null &&
            (intermediate || widget.onSearch != null))
          chromeButton(Icons.search_rounded, '搜索消息', widget.onSearch ?? () {}),
      ],
    );
    return mx.MiuixTheme(
      data: _theme,
      child: mx.MiuixScaffold(
        containerColor: bg,
        topBar: widget.hideHeader && !_position.isAnimating
            ? null
            : Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    bottom: -22,
                    child: IgnorePointer(
                      child: ShaderMask(
                        blendMode: BlendMode.dstIn,
                        shaderCallback: _headerMask.createShader,
                        child: mx.MiuixGlassPanel(
                          backdrop: _backdrop,
                          material: _frostedGlass,
                          shape: const mx.MiuixGlassShape(cornerRadius: 0),
                          // A floating panel's shadow would extend past the fade.
                          shadow: null,
                          shading: false,
                          child: const SizedBox.expand(),
                        ),
                      ),
                    ),
                  ),
                  strip(
                    titleBar(),
                    () => titleBar(intermediate: true),
                    header: true,
                  ),
                  if (widget.notice != null)
                    Positioned.fill(
                      child: SafeArea(
                        bottom: false,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 60),
                            child: widget.notice,
                          ),
                        ),
                      ),
                    ),
                  if (widget.searchField != null)
                    Positioned.fill(
                      child: SafeArea(
                        bottom: false,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 66, right: 14),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: mx.MiuixGlassPanel(
                              backdrop: _backdrop,
                              material: mx.MiuixGlassMaterials.puredThinGlass(
                                dark,
                              ),
                              shape: const mx.MiuixGlassShape(cornerRadius: 24),
                              stroke: mx.MiuixGlassStrokes.forTheme(dark),
                              child: Material(
                                type: MaterialType.transparency,
                                child: Padding(
                                  padding: const EdgeInsets.only(
                                    left: 16,
                                    right: 4,
                                  ),
                                  child: widget.searchField!,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
        bottomBar: _DockMotion(child: dock(cs)),
        content: (insets) {
          final page = _PageMotion(
            page: widget.page,
            section: widget.section,
            child: ColoredBox(color: bg, child: widget.content(insets)),
          );
          final middle = widget.middleTab;
          // Sample the composited view once, in the stationary pane's coordinates.
          return mx.MiuixLayerBackdropCapture(
            backdrop: _backdrop,
            pixelRatio: .45,
            child: strip(
              page,
              () => _PageMotion(
                page: 0,
                child: ColoredBox(color: bg, child: middle!(insets)),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Miuix's public glass, springs and drag geometry with Flutter's gesture
/// arena. In flutter_miuix 1.4.0 even a tiny move in GlassNavigationBar
/// snaps both edges to the pointer, interrupting the press animation.
class GlassTabBar extends StatefulWidget {
  const GlassTabBar({
    super.key,
    required this.backdrop,
    required this.selectedIndex,
    required this.onSelect,
    required this.items,
    required this.search,
  });

  final mx.MiuixLayerBackdrop backdrop;
  final int selectedIndex;
  final ValueChanged<int> onSelect;
  final List<mx.MiuixGlassNavigationItem> items;
  final Widget search;

  @override
  State<GlassTabBar> createState() => _GlassTabBarState();
}

class _GlassTabBarState extends State<GlassTabBar>
    with TickerProviderStateMixin {
  // Store both edges in slot units so resizing doesn't restart a transition.
  late final _start = AnimationController.unbounded(
    vsync: this,
    value: widget.selectedIndex.toDouble(),
  );
  late final _end = AnimationController.unbounded(
    vsync: this,
    value: widget.selectedIndex + 1.0,
  );
  late final _edges = Listenable.merge([_start, _end]);
  int? _pointer;
  int? _pressed;
  Timer? _pressFeedback;
  bool _dragging = false;
  double _anchor = 0;
  late int? _target = widget.selectedIndex;

  void _move(double start, double end, {bool follow = false}) {
    final forward = start > _start.value;
    void animate(AnimationController edge, double target, bool leading) {
      if (MediaQuery.disableAnimationsOf(context)) {
        edge.value = target;
        return;
      }
      edge.animateWith(
        SpringSimulation(
          follow
              ? mx.MiuixGlassMotion.navDragFollow
              : mx.MiuixGlassMotion.edgeSpring(leading),
          edge.value,
          target,
          edge.velocity,
          tolerance: const Tolerance(distance: .0005, velocity: .01),
          snapToEnd: true,
        ),
      );
    }

    animate(_start, start, !forward);
    animate(_end, end, forward);
  }

  void _preview(int index) {
    // Releasing a tap commits the preview without restarting its springs.
    if (_target == index) return;
    _target = index;
    _move(index.toDouble(), index + 1.0);
  }

  @override
  void didUpdateWidget(GlassTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_pointer == null && oldWidget.selectedIndex != widget.selectedIndex) {
      _preview(widget.selectedIndex);
    }
  }

  @override
  void dispose() {
    _pressFeedback?.cancel();
    _start.dispose();
    _end.dispose();
    super.dispose();
  }

  void _release({bool cancelled = false}) {
    if (_pointer == null) return;
    _pointer = null;
    _dragging = false;
    if (cancelled) _pressFeedback?.cancel();
    if (_pressFeedback?.isActive != true) setState(() => _pressed = null);
    // The button or drag recognizer commits after the raw pointer event.
    // A cancelled tap or an unchanged selection must return to the active tab.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _pointer == null) _preview(widget.selectedIndex);
    });
  }

  Widget _item(int index, ColorScheme colors) {
    final item = widget.items[index];
    final selected = index == widget.selectedIndex;
    final pressed = index == _pressed;
    final large = MediaQuery.textScalerOf(context).scale(1) >= 1.6;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : mx.MiuixGlassMotion.navContentDuration;
    return Expanded(
      child: Semantics(
        selected: selected,
        child: TextButton(
          style: TextButton.styleFrom(
            foregroundColor: selected
                ? colors.primary
                : colors.onSurfaceVariant,
            iconSize: 28,
            padding: const EdgeInsets.symmetric(vertical: 6),
            minimumSize: const Size(0, 60),
            splashFactory: NoSplash.splashFactory,
            overlayColor: Colors.transparent,
            textStyle: TextStyle(fontSize: large ? 16 : 11, height: 1.2),
          ),
          onPressed: () {
            if (!selected) widget.onSelect(index);
          },
          child: AnimatedOpacity(
            duration: duration,
            curve: mx.MiuixGlassMotion.navContentCurve,
            opacity: pressed
                ? mx.MiuixGlassNavigationBarDefaults.pressedAlpha
                : 1,
            child: AnimatedScale(
              duration: pressed ? duration ~/ 2 : duration,
              curve: Curves.easeOut,
              scale: pressed ? .92 : 1,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  item.icon,
                  if (item.label != null) Text(item.label!, maxLines: 2),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _capsule(BuildContext context, BoxConstraints constraints) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final width = constraints.maxWidth;
    const padding = mx.MiuixGlassNavigationBarDefaults.contentPaddingHorizontal;
    const inset =
        padding - mx.MiuixGlassNavigationBarDefaults.indicatorOverhang;
    final slot = (width - padding * 2) / widget.items.length;
    if (slot <= 0) return const SizedBox.shrink();
    double logicalX(Offset p) => rtl ? width - p.dx : p.dx;
    int indexAt(double x) =>
        ((x - padding) / slot).floor().clamp(0, widget.items.length - 1);
    final active = _pressed != null;
    return Listener(
      onPointerDown: (event) {
        if (_pointer != null) return;
        _pointer = event.pointer;
        // A quick tap can start and end between frames. Hold only the visual
        // feedback for one fade-in, never the selection or page change.
        _pressFeedback?.cancel();
        if (!MediaQuery.disableAnimationsOf(context)) {
          _pressFeedback = Timer(mx.MiuixGlassMotion.fadeIn, () {
            if (_pointer == null) setState(() => _pressed = null);
          });
        }
        final x = logicalX(event.localPosition);
        final index = indexAt(x);
        _anchor = x - index * slot - inset;
        setState(() => _pressed = index);
        _preview(index);
      },
      onPointerUp: (event) {
        if (event.pointer == _pointer && !_dragging) _release();
      },
      onPointerCancel: (event) {
        if (event.pointer == _pointer) _release(cancelled: true);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        dragStartBehavior: DragStartBehavior.down,
        excludeFromSemantics: true,
        onHorizontalDragStart: (_) => _dragging = true,
        onHorizontalDragUpdate: (event) {
          final x = logicalX(event.localPosition);
          final index = indexAt(x);
          final drag = mx.miuixGlassNavigationDragTarget(
            left: x - _anchor,
            width: slot + 2 * (padding - inset),
            containerWidth: width,
            delta: rtl ? -event.delta.dx : event.delta.dx,
            changedItem: index != _pressed,
            devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
          );
          if (index != _pressed) setState(() => _pressed = index);
          _target = null;
          _move(
            (drag.left - inset) / slot,
            (drag.right - padding * 2 + inset) / slot,
            follow: drag.following,
          );
        },
        onHorizontalDragEnd: (_) {
          final index = _pressed;
          _release();
          if (index != null && index != widget.selectedIndex) {
            widget.onSelect(index);
          }
        },
        onHorizontalDragCancel: () {
          if (_dragging) _release(cancelled: true);
        },
        child: Stack(
          children: [
            AnimatedBuilder(
              animation: _edges,
              child: AnimatedContainer(
                key: const ValueKey('tab-indicator'),
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : active
                    ? mx.MiuixGlassMotion.fadeIn
                    : mx.MiuixGlassMotion.fadeOut,
                curve: Curves.easeOut,
                decoration: ShapeDecoration(
                  color: colors.primary.withValues(
                    alpha: dark ? (active ? .35 : .22) : (active ? .24 : .14),
                  ),
                  shape: const StadiumBorder(),
                ),
              ),
              builder: (_, child) {
                final bounds = mx.miuixGlassNavigationIndicatorBounds(
                  inset + _start.value * slot,
                  padding * 2 - inset + _end.value * slot,
                  width,
                  inset,
                );
                return PositionedDirectional(
                  top: inset,
                  bottom: inset,
                  start: bounds.dx,
                  end: width - bounds.dy,
                  child: child!,
                );
              },
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: padding),
              child: Row(
                children: [
                  for (int i = 0; i < widget.items.length; i++)
                    _item(i, colors),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Row(
      children: [
        Expanded(
          child: mx.MiuixGlassPanel(
            backdrop: widget.backdrop,
            material: mx.MiuixGlassMaterials.puredThinGlass(dark),
            shape: const mx.MiuixGlassShape(cornerRadius: 999),
            stroke: mx.MiuixGlassStrokes.forTheme(dark),
            shadow: mx.MiuixGlassShadows.floating,
            shading: false,
            child: LayoutBuilder(builder: _capsule),
          ),
        ),
        const SizedBox(width: mx.MiuixGlassNavigationBarDefaults.actionSpacing),
        widget.search,
      ],
    );
  }
}

Widget chromeButton(IconData icon, String label, VoidCallback onPressed) {
  return mx.MiuixGlassIconButton(
    tooltip: label,
    onPressed: onPressed,
    child: Icon(icon),
  );
}

class _ChromeMenu extends StatelessWidget {
  const _ChromeMenu({required this.tooltip, required this.items});

  final String tooltip;
  final List<Widget> items;

  @override
  Widget build(BuildContext context) {
    // MenuAnchor positions the leading edge at the alignment point. Use the
    // panel's measured width to keep the trailing edge on the button.
    final width = (104 + MediaQuery.textScalerOf(context).scale(14) * 4).clamp(
      160.0,
      280.0,
    );
    return MenuAnchor(
      animated: !MediaQuery.disableAnimationsOf(context),
      // Measure and paint the same panel width, including at larger text sizes.
      crossAxisUnconstrained: false,
      consumeOutsideTap: true,
      alignmentOffset: Offset(-width, 8),
      reservedPadding: const EdgeInsets.all(12),
      style: MenuStyle(
        alignment: AlignmentDirectional.bottomEnd,
        fixedSize: WidgetStatePropertyAll(Size(width, double.infinity)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        ),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
      ),
      builder: (context, controller, _) => chromeButton(
        Icons.more_vert_rounded,
        tooltip,
        () => controller.isOpen ? controller.close() : controller.open(),
      ),
      menuChildren: items,
    );
  }
}

class ConversationMenu extends StatelessWidget {
  const ConversationMenu({
    super.key,
    required this.onSearch,
    this.onReadAll,
    this.onGroup,
  });

  final VoidCallback onSearch;
  final VoidCallback? onReadAll;
  final VoidCallback? onGroup;

  @override
  Widget build(BuildContext context) => _ChromeMenu(
    tooltip: '会话菜单',
    items: [
      if (onGroup != null)
        MenuItemButton(
          onPressed: onGroup,
          leadingIcon: const Icon(Icons.group_outlined),
          child: const Text('管理群聊'),
        ),
      MenuItemButton(
        onPressed: onSearch,
        leadingIcon: const Icon(Icons.search_rounded),
        child: const Text('搜索'),
      ),
      MenuItemButton(
        onPressed: onReadAll,
        leadingIcon: const Icon(Icons.done_all_rounded),
        child: const Text('全部已读'),
      ),
    ],
  );
}

class SessionSelectionMenu extends StatelessWidget {
  const SessionSelectionMenu({
    super.key,
    required this.all,
    required this.onToggleAll,
    required this.onDelete,
    this.onCreateGroup,
    this.onMarkRead,
  });

  final bool all;
  final VoidCallback onToggleAll;
  final VoidCallback onDelete;
  final VoidCallback? onCreateGroup;
  final VoidCallback? onMarkRead;

  @override
  Widget build(BuildContext context) {
    final error = Theme.of(context).colorScheme.error;
    return _ChromeMenu(
      tooltip: '所选会话菜单',
      items: [
        if (onCreateGroup != null)
          MenuItemButton(
            onPressed: onCreateGroup,
            leadingIcon: const Icon(Icons.group_add_outlined),
            child: const Text('创建群聊'),
          ),
        MenuItemButton(
          onPressed: onMarkRead,
          leadingIcon: const Icon(Icons.done_all_rounded),
          child: const Text('标为已读'),
        ),
        MenuItemButton(
          onPressed: onToggleAll,
          leadingIcon: Icon(
            all ? Icons.deselect_rounded : Icons.select_all_rounded,
          ),
          child: Text(all ? '取消全选' : '全选'),
        ),
        const Divider(height: 9, indent: 12, endIndent: 12),
        MenuItemButton(
          onPressed: onDelete,
          style: MenuItemButton.styleFrom(
            foregroundColor: error,
            iconColor: error,
          ),
          leadingIcon: const Icon(Icons.delete_outline_rounded),
          child: const Text('删除'),
        ),
      ],
    );
  }
}

class MessageSearchField extends StatelessWidget {
  const MessageSearchField({
    super.key,
    required this.controller,
    required this.hint,
    required this.day,
    required this.onPickDay,
    required this.onClearDay,
    required this.onChanged,
  });

  final TextEditingController controller;
  final String hint;
  final DateTime? day;
  final VoidCallback? onPickDay;
  final VoidCallback onClearDay;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: controller,
            autofocus: true,
            textInputAction: TextInputAction.search,
            style: theme.textTheme.bodyLarge,
            decoration: InputDecoration(
              hintText: day == null ? hint : '关键词',
              hintMaxLines: 1,
              border: InputBorder.none,
              isCollapsed: true,
              filled: false,
            ),
            onChanged: onChanged,
          ),
        ),
        if (day == null)
          IconButton(
            tooltip: '按日期查找',
            onPressed: onPickDay,
            icon: const Icon(Icons.calendar_month_rounded),
          )
        else ...[
          TextButton(
            onPressed: onPickDay,
            style: TextButton.styleFrom(
              backgroundColor: theme.colorScheme.primary.withValues(alpha: .10),
              padding: const EdgeInsets.symmetric(horizontal: 10),
            ),
            child: Text(day!.toIso8601String().split('T').first),
          ),
          IconButton(
            tooltip: '清除日期',
            onPressed: onClearDay,
            icon: const Icon(Icons.close_rounded, size: 20),
          ),
        ],
      ],
    );
  }
}

// Animate only the dock. The scroll view keeps a single viewport while the
// floating panel appears and its measured height becomes trailing padding.
class _DockMotion extends StatelessWidget {
  const _DockMotion({required this.child});
  final Widget? child;

  static Widget transition(Widget child, Animation<double> animation) {
    return FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, .36),
          end: Offset.zero,
        ).animate(animation),
        child: AnimatedBuilder(
          animation: animation,
          builder: (_, content) => IgnorePointer(
            ignoring: animation.status == AnimationStatus.reverse,
            child: content,
          ),
          // Moving the dock should not repaint its controls on every tick.
          child: RepaintBoundary(child: child),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    return AnimatedSwitcher(
      duration: reduce ? Duration.zero : const Duration(milliseconds: 245),
      reverseDuration: reduce
          ? Duration.zero
          : const Duration(milliseconds: 165),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInQuad,
      transitionBuilder: transition,
      layoutBuilder: (current, previous) => current == null && previous.isEmpty
          ? const SizedBox.shrink()
          : Stack(
              alignment: Alignment.bottomCenter,
              clipBehavior: Clip.none,
              children: [...previous, if (current != null) current],
            ),
      child: child,
    );
  }
}

// Keep only the pages that take part in the current transition. The middle
// tab is built on demand when crossing directly between the outer two.
class _TabStrip extends StatefulWidget {
  const _TabStrip({
    required this.position,
    required this.index,
    required this.first,
    required this.last,
    required this.header,
    required this.middle,
    required this.child,
  });

  final Animation<double> position;
  final int index, first, last;
  final bool header;
  final Widget Function() middle;
  final Widget child;

  @override
  State<_TabStrip> createState() => _TabStripState();
}

class _TabStripState extends State<_TabStrip> {
  final _outgoing = <int, Widget>{};
  bool _deferDestination = false;

  @override
  void didUpdateWidget(_TabStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.first == widget.last) {
      _deferDestination = false;
      _outgoing.clear();
    } else if (widget.index != oldWidget.index) {
      _outgoing[oldWidget.index] = oldWidget.child;
      _outgoing.remove(widget.index);
      // A two-page pan starts with the current and middle pages. Mount the
      // far page on the next frame, before it can enter the viewport.
      _deferDestination =
          !widget.header &&
          oldWidget.first == oldWidget.last &&
          (oldWidget.index - widget.index).abs() == 2;
      if (_deferDestination) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _deferDestination) {
            setState(() => _deferDestination = false);
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.first == 0 && widget.last == 2 && widget.index != 1) {
      _outgoing.putIfAbsent(1, widget.middle);
    }
    return ClipRect(
      child: Stack(
        fit: widget.header ? StackFit.passthrough : StackFit.expand,
        children: [
          for (final entry in {
            ..._outgoing,
            if (!_deferDestination) widget.index: widget.child,
          }.entries)
            IgnorePointer(
              key: ValueKey(entry.key),
              ignoring: entry.key != widget.index,
              child: ExcludeSemantics(
                excluding: entry.key != widget.index,
                child: AnimatedBuilder(
                  animation: widget.position,
                  builder: (_, child) => FractionalTranslation(
                    translation: Offset(
                      entry.key -
                          widget.position.value
                              .clamp(widget.first, widget.last)
                              .toDouble(),
                      0,
                    ),
                    child: child,
                  ),
                  child: RepaintBoundary(child: entry.value),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// A conversation opens above its own list, independently of the tab strip.
class _PageMotion extends StatefulWidget {
  const _PageMotion({required this.page, this.section, required this.child});
  final String? section;
  final int page;
  final Widget child;
  @override
  State<_PageMotion> createState() => _PageMotionState();
}

// Retarget from the positions on screen, including when a third page arrives
// mid-slide. Retain paint order so reversing doesn't swap the glass backdrop.
class _Slide {
  const _Slide(this.page, this.start, this.end);
  final _PageMotion page;
  final double start, end;

  double at(double progress) => start + (end - start) * progress;
}

class _PageMotionState extends State<_PageMotion>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 290),
  )..addStatusListener(_settled);

  List<_Slide> _slides = const [];
  // Ease into the first few vsyncs while the platform ramps refresh rate.
  // Fast initial displacement makes even one late frame look like a jump.
  static const _slideCurve = Cubic(.23, .08, .26, 1);
  double get _progress => _slideCurve.transform(_controller.value);

  static bool _same(_PageMotion a, _PageMotion b) =>
      a.page == b.page && a.section == b.section;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _settled(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      setState(() => _slides = const []);
    }
  }

  @override
  void didUpdateWidget(_PageMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_same(oldWidget, widget)) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
      _slides = const [];
      return;
    }
    final progress = _progress;
    final direction = widget.page >= oldWidget.page ? 1.0 : -1.0;
    if (_slides.isEmpty && direction < 0) {
      // Undo the entrance geometry even after its old list was unmounted.
      _slides = [_Slide(widget, -.28, 0), _Slide(oldWidget, 0, 1)];
      _controller.forward(from: 0);
      return;
    }
    final layers = _slides.isEmpty ? [_Slide(oldWidget, 0, 0)] : _slides;
    final index = layers.indexWhere((s) => _same(s.page, widget));
    final next = <_Slide>[];
    for (final (i, slide) in layers.indexed) {
      final page = _same(slide.page, oldWidget) ? oldWidget : slide.page;
      final x = slide.at(progress);
      if (i == index) {
        next.add(_Slide(widget, x, 0));
      } else if (index < 0) {
        // Shift the existing scene as one until the new page covers it.
        if (x.abs() < 1) next.add(_Slide(page, x, x - .28 * direction));
      } else if (i < index) {
        next.add(_Slide(page, x, x));
      } else {
        // Uncover the requested layer without replacing the ones above it.
        final edge = x >= layers[index].at(progress) ? 1.0 : -1.0;
        next.add(_Slide(page, x, edge));
      }
    }
    if (index < 0) next.add(_Slide(widget, direction, 0));
    _slides = next;
    _controller.forward(from: 0);
  }

  Widget _layer(_Slide slide) {
    final page = slide.page;
    final active = _same(page, widget);
    return IgnorePointer(
      key: ValueKey((page.page, page.section)),
      ignoring: !active,
      child: ExcludeSemantics(
        excluding: !active,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (_, child) => FractionalTranslation(
            translation: Offset(slide.at(_progress), 0),
            child: child,
          ),
          child: RepaintBoundary(child: active ? widget.child : page.child),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ClipRect(
    child: Stack(
      fit: StackFit.expand,
      children: [
        if (_slides.isEmpty) _layer(_Slide(widget, 0, 0)),
        for (final slide in _slides) _layer(slide),
      ],
    ),
  );
}
