package life.kancy.wingbell

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.*
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import org.intellij.markdown.IElementType
import org.intellij.markdown.MarkdownElementTypes as Block
import org.intellij.markdown.MarkdownTokenTypes as Token
import org.intellij.markdown.ast.ASTNode
import org.intellij.markdown.ast.getTextInNode
import org.intellij.markdown.flavours.gfm.GFMElementTypes
import org.intellij.markdown.flavours.gfm.GFMFlavourDescriptor
import org.intellij.markdown.flavours.gfm.GFMTokenTypes
import org.intellij.markdown.parser.MarkdownParser

private val embeddedImage = Regex("""!\[([^\]\n]*)]\(cid:image\)""")

/** Full message body: GitHub-flavored Markdown with opt-in remote images. */
@Composable
fun Body(message: Row) {
    val body = message.str("body")
    val encoded = message.str("image_base64")
    // A message carries one attachment; later references stay textual so it is decoded once.
    val source = remember(body, encoded, AppLanguage.current) {
        val marker = embeddedImage.find(body)
        if (marker == null) {
            if (encoded.isEmpty()) body else "$body\n\n!${UiText.imageLabel}(cid:image)"
        } else {
            body.substring(0, marker.range.last + 1) +
                body.substring(marker.range.last + 1).replace(embeddedImage, UiText.imageLabel)
        }
    }
    val tree = remember(source) { MarkdownParser(GFMFlavourDescriptor()).buildMarkdownTreeFromString(source) }
    CompositionLocalProvider(LocalMarkdown provides MarkdownSource(source, encoded)) {
        Blocks(tree.children)
    }
}

private class MarkdownSource(val text: String, val attachment: String) {
    fun of(node: ASTNode) = node.getTextInNode(text).toString()
}
private val LocalMarkdown = staticCompositionLocalOf<MarkdownSource> { error("No markdown source") }

@Composable
private fun Blocks(nodes: List<ASTNode>) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        nodes.forEach { if (it.type != Token.EOL && it.type != Token.WHITE_SPACE && it.type != Token.BLOCK_QUOTE) Node(it) }
    }
}

private val headings = listOf(Block.ATX_1, Block.ATX_2, Block.ATX_3, Block.ATX_4, Block.ATX_5, Block.ATX_6)

@Composable
private fun Node(node: ASTNode) {
    val md = LocalMarkdown.current
    val body = MaterialTheme.typography.bodyMedium.copy(lineHeight = 22.sp)
    when (node.type) {
        Block.PARAGRAPH -> Inline(node.children, body)
        in headings, Block.SETEXT_1, Block.SETEXT_2 -> {
            val level = headings.indexOf(node.type).takeIf { it >= 0 } ?: if (node.type == Block.SETEXT_1) 0 else 1
            val content = node.children.firstOrNull { it.type == Token.ATX_CONTENT || it.type == Token.SETEXT_CONTENT }
            val style = when (level) {
                0 -> MaterialTheme.typography.headlineSmall
                1 -> MaterialTheme.typography.titleLarge
                else -> MaterialTheme.typography.titleMedium
            }
            if (content != null) Inline(content.children.dropWhile { it.type == Token.WHITE_SPACE }, style.copy(fontWeight = FontWeight.Bold))
        }
        Block.BLOCK_QUOTE -> Row(
            Modifier.fillMaxWidth().height(IntrinsicSize.Min)
                .clip(RoundedCornerShape(topEnd = 12.dp, bottomEnd = 12.dp)).background(palette.surfaceContainer)
        ) {
            Box(Modifier.width(3.dp).fillMaxHeight().background(palette.primary))
            Box(Modifier.padding(horizontal = 14.dp, vertical = 10.dp)) { Blocks(node.children) }
        }
        Block.UNORDERED_LIST, Block.ORDERED_LIST -> Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            val ordered = node.type == Block.ORDERED_LIST
            var number = 1
            node.children.filter { it.type == Block.LIST_ITEM }.forEachIndexed { index, item ->
                val marker = item.children.firstOrNull { it.type == Token.LIST_NUMBER }
                if (index == 0 && marker != null) number = md.of(marker).trim().dropLast(1).toIntOrNull() ?: 1
                val checkbox = item.children.firstOrNull { it.type == GFMTokenTypes.CHECK_BOX }
                Row {
                    Text(
                        when {
                            checkbox != null -> if ('x' in md.of(checkbox).lowercase()) "☑" else "☐"
                            ordered -> "${number + index}."
                            else -> "•"
                        },
                        Modifier.widthIn(min = 24.dp).padding(end = 4.dp), style = body
                    )
                    Blocks(item.children.filterNot {
                        it.type == Token.LIST_BULLET || it.type == Token.LIST_NUMBER || it.type == GFMTokenTypes.CHECK_BOX
                    })
                }
            }
        }
        Block.CODE_FENCE, Block.CODE_BLOCK -> {
            val code = node.children
                .filter { it.type == Token.CODE_FENCE_CONTENT || it.type == Token.CODE_LINE || it.type == Token.EOL }
                .joinToString("") { if (it.type == Token.EOL) "\n" else md.of(it) }
                .let { if (node.type == Block.CODE_BLOCK) it.trimIndent() else it }.trim('\n')
            Text(
                code, Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(palette.surfaceContainerHighest).padding(10.dp),
                style = body.copy(fontFamily = FontFamily.Monospace)
            )
        }
        GFMElementTypes.TABLE -> Table(node)
        Token.HORIZONTAL_RULE -> HorizontalDivider()
        Block.LINK_DEFINITION -> Unit
        else -> Inline(listOf(node), body)
    }
}

@Composable
private fun Table(node: ASTNode) {
    val rows = node.children.filter { it.type == GFMElementTypes.HEADER || it.type == GFMElementTypes.ROW }
    Column(Modifier.fillMaxWidth().border(1.dp, palette.outlineVariant, RoundedCornerShape(8.dp))) {
        rows.forEachIndexed { index, row ->
            if (index > 0) HorizontalDivider(color = palette.outlineVariant)
            Row {
                row.children.filter { it.type == GFMTokenTypes.CELL }.forEach { cell ->
                    Box(Modifier.weight(1f).padding(8.dp)) {
                        Inline(
                            cell.children.dropWhile { it.type == Token.WHITE_SPACE }.dropLastWhile { it.type == Token.WHITE_SPACE },
                            MaterialTheme.typography.bodySmall.copy(fontWeight = if (index == 0) FontWeight.Bold else FontWeight.Normal)
                        )
                    }
                }
            }
        }
    }
}

/** Opens a link from a message and reports links that cannot be opened. */
internal val LocalLinks = staticCompositionLocalOf<(String) -> Unit> { {} }

/** Splits images out of a run of inline nodes because they need their own composables. */
@Composable
private fun Inline(nodes: List<ASTNode>, style: TextStyle) {
    val md = LocalMarkdown.current
    val link = palette.primary
    val codeBackground = palette.surfaceContainerHighest
    val links = LocalLinks.current
    val pieces = remember(md, nodes, link, codeBackground, links) {
        val result = mutableListOf<Any>()
        var text = AnnotatedString.Builder()
        fun flush() {
            val value = text.toAnnotatedString()
            if (value.text.isNotBlank()) result.add(value)
            text = AnnotatedString.Builder()
        }
        fun open(url: String, label: AnnotatedString.Builder.() -> Unit) {
            if (url.isEmpty()) return text.label()
            val annotation = LinkAnnotation.Clickable(
                url, TextLinkStyles(SpanStyle(color = link, textDecoration = TextDecoration.Underline)),
                linkInteractionListener = { links(url) }
            )
            val index = text.pushLink(annotation)
            text.label()
            text.pop(index)
        }
        fun walk(node: ASTNode) {
            fun styled(span: SpanStyle, delimiters: Set<IElementType>) {
                val index = text.pushStyle(span)
                node.children.filterNot { it.type in delimiters }.forEach(::walk)
                text.pop(index)
            }
            fun destination(container: ASTNode) =
                container.children.firstOrNull { it.type == Block.LINK_DESTINATION }?.let { md.of(it).trim('<', '>') }.orEmpty()
            when (node.type) {
                Block.STRONG -> styled(SpanStyle(fontWeight = FontWeight.Bold), setOf(Token.EMPH))
                Block.EMPH -> styled(SpanStyle(fontStyle = FontStyle.Italic), setOf(Token.EMPH))
                GFMElementTypes.STRIKETHROUGH -> styled(SpanStyle(textDecoration = TextDecoration.LineThrough), setOf(GFMTokenTypes.TILDE))
                Block.CODE_SPAN -> {
                    val index = text.pushStyle(SpanStyle(fontFamily = FontFamily.Monospace, background = codeBackground))
                    text.append(md.of(node).trim('`'))
                    text.pop(index)
                }
                Block.IMAGE -> {
                    val inner = node.children.firstOrNull { it.type == Block.INLINE_LINK }
                    if (inner == null) text.append(md.of(node)) else {
                        flush()
                        val alt = inner.children.firstOrNull { it.type == Block.LINK_TEXT }?.let { md.of(it).removeSurrounding("[", "]") }.orEmpty()
                        result.add(alt to destination(inner))
                    }
                }
                Block.INLINE_LINK -> {
                    val label = node.children.firstOrNull { it.type == Block.LINK_TEXT }
                    open(destination(node)) {
                        label?.children?.drop(1)?.dropLast(1)?.forEach(::walk)
                    }
                }
                Block.AUTOLINK, Token.AUTOLINK, GFMTokenTypes.GFM_AUTOLINK -> {
                    val url = md.of(node).trim('<', '>')
                    open(url) { append(url) }
                }
                Token.EOL -> text.append(" ")
                Token.HARD_LINE_BREAK -> text.append("\n")
                else -> if (node.children.isEmpty()) {
                    val raw = md.of(node)
                    text.append(if (raw.length == 2 && raw[0] == '\\') raw.drop(1) else raw)
                } else node.children.forEach(::walk)
            }
        }
        nodes.forEach(::walk)
        flush()
        result
    }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        pieces.forEach { piece ->
            if (piece is AnnotatedString) Text(piece, style = style, color = palette.onSurface)
            else {
                val (alt, url) = piece as Pair<*, *>
                if (url == "cid:image") {
                    if (md.attachment.isEmpty()) Text(UiText.imageLabel) else Attachment(md.attachment, alt as String, false)
                } else RemoteImage(alt as String, url as String)
            }
        }
    }
}
