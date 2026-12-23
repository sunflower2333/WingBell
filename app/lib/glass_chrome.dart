import 'package:flutter/material.dart';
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
    this.tab = 0,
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
  final int tab;
  final ValueChanged<int>? onSelect;
  final VoidCallback? onSearch;
  final Widget? reply;

  @override
  State<GlassChrome> createState() => _GlassChromeState();
}

class _GlassChromeState extends State<GlassChrome> {
  final _backdrop = mx.MiuixLayerBackdrop();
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
                    material: _frostedGlass,
                    shape: const mx.MiuixGlassShape(cornerRadius: 28),
                    stroke: mx.MiuixGlassStrokes.forTheme(dark),
                    shadow: mx.MiuixGlassShadows.floating,
                    child: SingleChildScrollView(
                      primary: false,
                      reverse: true,
                      child: reply,
                    ),
                  )
                : mx.MiuixGlassNavigationBar(
                    backdrop: _backdrop,
                    selectedIndex: widget.tab,
                    onSelect: select!,
                    height: 60,
                    selectedColor: cs.primary,
                    unselectedColor: cs.onSurfaceVariant,
                    indicatorColor: cs.primary.withValues(
                      alpha: dark ? .20 : .12,
                    ),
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
                    trailingAction: mx.MiuixGlassIconButton(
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
    return mx.MiuixTheme(
      data: _theme,
      child: mx.MiuixScaffold(
        containerColor: bg,
        topBar: widget.hideHeader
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
                  mx.MiuixGlassTopAppBar(
                    title: widget.searchField == null ? widget.title : '',
                    scrollBehavior: _compact,
                    backdrop: _backdrop,
                    // Use the masked panel as the only background.
                    backgroundAlpha: 0,
                    isContentScrolled: true,
                    navigationIcon: widget.leading,
                    actions: [
                      ...widget.actions,
                      if (widget.onSelect == null && widget.onSearch != null)
                        chromeButton(
                          Icons.search_rounded,
                          '搜索消息',
                          widget.onSearch!,
                        ),
                    ],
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
        content: (insets) => mx.MiuixLayerBackdropCapture(
          backdrop: _backdrop,
          child: ColoredBox(
            color: bg,
            child: _PageMotion(
              page: widget.page,
              section: widget.section,
              child: widget.content(insets),
            ),
          ),
        ),
      ),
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

class ConversationMenu extends StatelessWidget {
  const ConversationMenu({super.key, required this.onSearch, this.onReadAll});

  static const _width = 160.0;
  final VoidCallback onSearch;
  final VoidCallback? onReadAll;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    consumeOutsideTap: true,
    alignmentOffset: const Offset(-_width - 4, 6),
    style: MenuStyle(
      alignment: AlignmentDirectional.bottomEnd,
      minimumSize: const WidgetStatePropertyAll(Size(_width, 0)),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
    ),
    builder: (context, controller, _) => chromeButton(
      Icons.more_horiz_rounded,
      '会话菜单',
      () => controller.isOpen ? controller.close() : controller.open(),
    ),
    menuChildren: [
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
          child: child,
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

// Keep the backdrop and dock mounted while the content changes direction.
class _PageMotion extends StatefulWidget {
  const _PageMotion({required this.page, this.section, required this.child});
  final String? section;
  final int page;
  final Widget child;
  @override
  State<_PageMotion> createState() => _PageMotionState();
}

class _PageMotionState extends State<_PageMotion> {
  double direction = 1;
  @override
  void didUpdateWidget(_PageMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.page != widget.page) {
      direction = widget.page > oldWidget.page ? 1 : -1;
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = ValueKey((widget.page, widget.section));
    final motion = !MediaQuery.disableAnimationsOf(context);
    final offset = (MediaQuery.sizeOf(context).width * .095).clamp(26.0, 68.0);
    return ClipRect(
      child: AnimatedSwitcher(
        duration: motion ? const Duration(milliseconds: 290) : Duration.zero,
        reverseDuration: motion
            ? const Duration(milliseconds: 165)
            : Duration.zero,
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        layoutBuilder: (incoming, outgoing) => Stack(
          fit: StackFit.expand,
          children: [...outgoing, if (incoming != null) incoming],
        ),
        transitionBuilder: (child, progress) {
          final leaving = child.key != current;
          final travel = direction * (leaving ? -.62 : 1) * offset;
          return IgnorePointer(
            ignoring: leaving,
            child: ExcludeSemantics(
              excluding: leaving,
              child: AnimatedBuilder(
                animation: progress,
                child: FadeTransition(opacity: progress, child: child),
                builder: (_, content) => Transform.translate(
                  offset: Offset(travel * (1 - progress.value), 0),
                  child: content,
                ),
              ),
            ),
          );
        },
        child: KeyedSubtree(key: current, child: widget.child),
      ),
    );
  }
}
