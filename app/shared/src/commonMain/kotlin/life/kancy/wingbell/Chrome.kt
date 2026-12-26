package life.kancy.wingbell

import androidx.compose.animation.*
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.*
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import top.yukonga.miuix.kmp.blur.*
import top.yukonga.miuix.kmp.glass.*
import top.yukonga.miuix.kmp.material.GlassShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.text.input.ImeAction

internal val LocalGlass = staticCompositionLocalOf { true }
private val LocalHeaderBackdrop = compositionLocalOf<Backdrop?> { null }
/** The undo notice of the current pane. It takes the place of the title while that is free. */
internal val LocalUndo = compositionLocalOf<(@Composable () -> Unit)?> { null }
internal val LocalSplit = compositionLocalOf { false }

internal val darkSurface @Composable get() = palette.surface.luminance() < .5f
internal val pageColor @Composable get() = if (darkSurface) palette.surface else palette.surfaceContainerLow
internal val cardColor @Composable get() = if (darkSurface) palette.surfaceContainerHigh else palette.surfaceContainerLowest

@Composable
internal fun conversationWash(): Brush {
    val dark = darkSurface
    return Brush.linearGradient(listOf(
        palette.primary.copy(alpha = if (dark) .08f else .07f).compositeOver(palette.surface),
        palette.surfaceContainerLow,
        palette.tertiary.copy(alpha = if (dark) .05f else .04f).compositeOver(palette.surface)
    ))
}

@Composable
internal fun ConversationCanvas(content: @Composable BoxScope.() -> Unit) {
    Box(Modifier.fillMaxSize().background(conversationWash()), contentAlignment = Alignment.Center, content = content)
}

@Composable
internal fun BoxScope.Dock(
    backdrop: Backdrop?, page: Int, count: Int, select: (Int) -> Unit, searchLabel: String, search: () -> Unit,
    hasUpdate: Boolean
) {
    val tabs = listOf(
        GlassNavigationItem(Glyph.ForumOutlined, UiText.chats),
        GlassNavigationItem(Glyph.ReplyRounded, UiText.pending, badge = if (count > 0) {{
            Badge(containerColor = palette.primary, contentColor = palette.onPrimary) { Text(count.toString()) }
        }} else null),
        GlassNavigationItem(Glyph.TuneRounded, UiText.settings, badge = if (hasUpdate) {{ Badge() }} else null)
    )
    GlassNavigationBar(
        tabs, page, select, backdrop,
        modifier = Modifier.align(Alignment.BottomCenter).navigationBarsPadding()
            .padding(horizontal = 14.dp, vertical = 12.dp).widthIn(max = 404.dp).fillMaxWidth(),
        defaultWindowInsetsPadding = false,
        height = 58.dp,
        selectedColor = palette.primary,
        unselectedColor = palette.onSurfaceVariant,
        indicatorColor = palette.primary.copy(alpha = if (darkSurface) .24f else .12f),
        indicatorPressedColor = palette.primary.copy(alpha = .28f),
        trailingAction = {
            GlassIconButton(search, backdrop = backdrop, size = 58.dp) {
                Icon(Icons.Default.Search, searchLabel, Modifier.size(27.dp), tint = palette.onSurface)
            }
        }
    )
}

// Fade through the pane background, so old and new text never compete.
// Sizes follow the IME directly rather than running a second resize animation.
internal fun AnimatedContentTransitionScope<*>.searchMotion(
    opening: Boolean, distance: Int, horizontal: Boolean
): ContentTransform {
    val offset = if (opening) distance else -distance
    val enter = tween<IntOffset>(230, easing = FastOutSlowInEasing)
    val leave = tween<IntOffset>(125)
    val arrive = if (horizontal) slideInHorizontally(enter) { offset } else slideInVertically(enter) { offset }
    val depart = if (horizontal) slideOutHorizontally(leave) { -offset / 2 } else slideOutVertically(leave) { -offset / 2 }
    return ((fadeIn(tween(155, delayMillis = 65)) + arrive) togetherWith
        (fadeOut(tween(105)) + depart)).using(null)
}

@Composable
internal fun SearchPane(searching: Boolean, content: @Composable (Boolean) -> Unit) {
    val distance = with(LocalDensity.current) { 20.dp.roundToPx() }
    AnimatedContent(
        targetState = searching,
        modifier = Modifier.fillMaxSize().clipToBounds().background(pageColor),
        transitionSpec = { searchMotion(targetState, distance, horizontal = false) },
        label = "Inbox search"
    ) { showingResults -> content(showingResults) }
}

private val headerMask = Brush.verticalGradient(
    0f to Color.White, .64f to Color.White, .72f to Color(0xdfffffff),
    .82f to Color(0x80ffffff), .92f to Color(0x20ffffff), .97f to Color(0x04ffffff), 1f to Color.Transparent
)

// Sample only the scrolling layer. The mask fades the blur, not the title or controls.
@Composable
internal fun GlassPage(
    title: String,
    back: (() -> Unit)? = null,
    actions: List<Pair<String, () -> Unit>> = emptyList(),
    search: (() -> Unit)? = null,
    field: (@Composable () -> Unit)? = null,
    background: Brush = SolidColor(pageColor),
    source: LayerBackdrop = rememberLayerBackdrop(),
    selecting: Boolean = false,
    inline: Boolean = false,
    content: @Composable BoxScope.(Dp) -> Unit
) {
    val glass = if (LocalGlass.current) source else null
    val top = WindowInsets.statusBars.asPaddingValues().calculateTopPadding() + 60.dp
    val tint = palette.primary.copy(alpha = if (darkSurface) .07f else .045f)
    val surface = pageColor
    Box(Modifier.fillMaxSize()) {
        Box(Modifier.fillMaxSize().then(if (glass != null) Modifier.layerBackdrop(source) else Modifier).background(background)) {
            content(top)
        }
        Box(Modifier.fillMaxWidth().height(top + 12.dp)
            .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
            .drawWithContent {
                drawContent()
                drawRect(headerMask, blendMode = BlendMode.DstIn)
            }
            .then(if (glass == null) Modifier.background(surface.copy(alpha = .96f)) else
                Modifier.textureBlur(glass, RectangleShape, blurRadius = 26f, noiseCoefficient = 0f)
                    .background(surface.copy(alpha = if (darkSurface) .22f else .13f)))
            .background(tint))
        val distance = with(LocalDensity.current) { 28.dp.roundToPx() }
        AnimatedContent(
            targetState = field,
            contentKey = { it != null },
            modifier = Modifier.fillMaxWidth().clipToBounds(),
            transitionSpec = { searchMotion(targetState != null, distance, horizontal = true) },
            label = "Search toolbar"
        ) { input ->
            if (input == null) {
                Bar(title, back, actions, backdrop = glass, search = search, selecting = selecting, inline = inline)
            } else CompositionLocalProvider(LocalHeaderBackdrop provides glass) {
                Box(Modifier.statusBarsPadding().height(60.dp), contentAlignment = Alignment.Center) { input() }
            }
        }
        if (field != null || selecting) LocalUndo.current?.let {
            Box(Modifier.align(Alignment.TopCenter).padding(start = 16.dp, end = 16.dp, top = top + 8.dp)) { it() }
        }
    }
}

private fun menuIcon(label: String): ImageVector = when (label) {
    UiText.selectAll -> Glyph.SelectAllRounded
    UiText.deselectAll -> Glyph.DeselectRounded
    UiText.markRead, UiText.markAllRead -> Glyph.DoneAllRounded
    UiText.createGroup -> Glyph.GroupAddOutlined
    UiText.manageGroup -> Glyph.GroupsRounded
    UiText.delete -> Glyph.DeleteOutlineRounded
    UiText.quote -> Glyph.FormatQuoteRounded
    else -> Icons.Default.Search
}


@Composable
internal fun Bar(
    title: String,
    back: (() -> Unit)? = null,
    actions: List<Pair<String, () -> Unit>> = emptyList(),
    backdrop: Backdrop? = null,
    search: (() -> Unit)? = null,
    selecting: Boolean = false,
    inline: Boolean = false
) {
    var expanded by remember(title) { mutableStateOf(false) }
    val undo = LocalUndo.current.takeUnless { selecting }
    Row(Modifier.fillMaxWidth().statusBarsPadding().height(60.dp).padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
            if (back != null) GlassIconButton(back, backdrop = backdrop, size = 42.dp) {
                Icon(if (selecting) Icons.Default.Close else Icons.AutoMirrored.Filled.ArrowBack,
                    if (selecting) UiText.exitSelection else UiText.back, tint = palette.onSurface)
            }
        }
        Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
            if (undo != null) undo() else Text(title, fontSize = 19.sp, fontWeight = FontWeight.SemiBold,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (inline) Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            actions.forEach { (label, action) ->
                GlassIconButton(action, backdrop = backdrop, size = 42.dp) {
                    Icon(menuIcon(label), label, tint = palette.onSurface)
                }
            }
        } else Box(Modifier.size(48.dp), contentAlignment = Alignment.Center) {
            when {
                search != null -> GlassIconButton(search, backdrop = backdrop, size = 42.dp) {
                    Icon(Icons.Default.Search, UiText.searchMessages, tint = palette.onSurface)
                }
                actions.isNotEmpty() -> {
                    GlassIconButton({ expanded = true }, backdrop = backdrop, size = 42.dp) {
                        Icon(Icons.Default.MoreVert, UiText.more, tint = palette.onSurface)
                    }
                    DropdownMenu(expanded, { expanded = false }, modifier = Modifier.widthIn(min = 176.dp),
                        offset = DpOffset(0.dp, 6.dp), shape = RoundedCornerShape(20.dp)) {
                        actions.forEach { (label, action) ->
                            val destructive = label == UiText.delete
                            if (destructive) HorizontalDivider(Modifier.padding(horizontal = 14.dp))
                            val color = if (destructive) palette.error else palette.onSurface
                            DropdownMenuItem(text = { Text(label, color = color) },
                                leadingIcon = { Icon(menuIcon(label), null, tint = color) },
                                onClick = { expanded = false; action() })
                        }
                    }
                }
            }
        }
    }
}

/** The plain app bar of pages opened from the settings. */
@Composable
internal fun PageBar(title: String, back: (() -> Unit)?, action: (@Composable () -> Unit)? = null) {
    Row(Modifier.fillMaxWidth().statusBarsPadding().height(56.dp).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        if (back != null) IconButton(back, Modifier.padding(end = 4.dp)) { Icon(Icons.AutoMirrored.Filled.ArrowBack, UiText.back) }
        Text(title, Modifier.weight(1f).padding(horizontal = 12.dp), style = MaterialTheme.typography.titleLarge,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
        action?.invoke()
    }
}

@Composable
internal fun Empty(title: String, hint: String, icon: ImageVector = Glyph.InboxOutlined) {
    Box(Modifier.fillMaxSize(), contentAlignment = BiasAlignment(0f, -.18f)) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Icon(icon, null, Modifier.size(56.dp), tint = palette.primary)
            Spacer(Modifier.height(16.dp))
            Text(title, style = MaterialTheme.typography.titleMedium)
            if (hint.isNotEmpty()) Text(hint, Modifier.padding(top = 6.dp),
                color = palette.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
        }
    }
}

/** The original tile artwork: a primary squircle with the feather bell cut out in onPrimary. */
@Composable
internal fun BellLogo(size: Dp, modifier: Modifier = Modifier) {
    Box(modifier.size(size).clip(RoundedCornerShape(size * .27f)).background(palette.primary), contentAlignment = Alignment.Center) {
        Icon(Glyph.FeatherBell, null, Modifier.size(size * .82f), tint = palette.onPrimary)
    }
}

@Composable
internal fun SearchBox(
    text: String, update: (String) -> Unit, close: () -> Unit,
    hint: String, trailing: (@Composable () -> Unit)? = null
) {
    val backdrop = LocalHeaderBackdrop.current
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { focus.requestFocus() }
    Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        GlassIconButton(close, backdrop = backdrop, size = 42.dp) {
            Icon(Icons.AutoMirrored.Filled.ArrowBack, UiText.closeSearch, tint = palette.onSurface)
        }
        Spacer(Modifier.width(10.dp))
        Row(
            Modifier.weight(1f).height(48.dp).glassPanel(
                backdrop, GlassShape(24.dp), shading = false,
                material = GlassNavigationBarDefaults.material(), stroke = GlassNavigationBarDefaults.stroke(),
                fallback = Modifier.clip(CircleShape).background(palette.surfaceContainerHigh)
            ).padding(start = 16.dp, end = 4.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            BasicTextField(
                text, update, Modifier.weight(1f).focusRequester(focus), singleLine = true,
                textStyle = MaterialTheme.typography.bodyLarge.copy(color = palette.onSurface),
                cursorBrush = SolidColor(palette.primary),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                decorationBox = { field ->
                    if (text.isEmpty()) Text(hint, color = palette.onSurfaceVariant,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    field()
                }
            )
            if (trailing != null) trailing()
            else if (text.isNotEmpty()) IconButton({ update(""); focus.requestFocus() }) {
                Icon(Icons.Default.Close, UiText.clear, Modifier.size(20.dp))
            }
        }
    }
}

@Composable
internal fun DateFilter(date: String?, pickDate: (() -> Unit)?, clearDate: () -> Unit) {
    if (date == null) IconButton({ pickDate?.invoke() }, enabled = pickDate != null) {
        Icon(Glyph.CalendarMonthRounded, UiText.findByDate)
    } else {
        Text(date, Modifier.clip(CircleShape).background(palette.primary.copy(alpha = .10f))
            .clickable(enabled = pickDate != null) { pickDate?.invoke() }.padding(horizontal = 10.dp, vertical = 7.dp),
            color = palette.primary, style = MaterialTheme.typography.labelLarge)
        IconButton(clearDate) { Icon(Icons.Default.Close, UiText.clearDate, Modifier.size(20.dp)) }
    }
}
