package be.cobaltfilms.alphanote.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckBox
import androidx.compose.material.icons.filled.CheckBoxOutlineBlank
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import be.cobaltfilms.alphanote.domain.NoteMarkdown
import be.cobaltfilms.alphanote.domain.NoteMarkdown.Kind
import be.cobaltfilms.alphanote.ui.theme.AlphaPalette
import be.cobaltfilms.alphanote.ui.theme.LocalAlphaPalette

/** « Brut | Interprété » : le même texte, tel qu'écrit ou mis en forme. */
@Composable
fun MarkdownSwitch(interpreted: Boolean, enabled: Boolean, onChange: (Boolean) -> Unit, modifier: Modifier = Modifier) {
    val palette = LocalAlphaPalette.current
    val pill = RoundedCornerShape(50)
    Row(
        modifier = modifier.alpha(if (enabled) 1f else 0.4f).background(palette.field, pill).border(1.dp, palette.line, pill).padding(2.dp)
    ) {
        for ((title, value) in listOf("Brut" to false, "Interprété" to true)) {
            val chosen = interpreted == value
            Box(
                modifier = Modifier.clip(pill).background(if (chosen) palette.accent2Pastel else Color.Transparent)
                    .clickable(enabled = enabled, role = Role.Tab) { onChange(value) }
                    .semantics { selected = chosen; contentDescription = if (value) "Markdown interprété" else "Texte brut" }
                    .heightIn(min = 30.dp).padding(horizontal = 11.dp),
                contentAlignment = Alignment.Center
            ) {
                Text(title, color = if (chosen) palette.onPastel else palette.secondary, fontSize = 12.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
            }
        }
    }
}

/** Une note de texte, son Markdown interprété. Lecture seule, sauf les cases ([onToggle] : la ligne du texte). */
@Composable
fun MarkdownNoteView(text: String, fontSize: Float, onToggle: (Int) -> Unit, modifier: Modifier = Modifier) {
    val blocks = remember(text) { NoteMarkdown.blocks(text) }
    SelectionContainer(modifier) {
        Column(modifier = Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 14.dp)) {
            blocks.forEachIndexed { index, block ->
                val gap = if (index == 0) 0f else gap(blocks[index - 1], block) * fontSize
                Box(Modifier.padding(top = gap.dp)) { BlockRow(block, fontSize, onToggle) }
            }
        }
    }
}

private fun gap(before: NoteMarkdown.Block, block: NoteMarkdown.Block): Float = when {
    before.isListItem && block.isListItem -> 0.3f
    block.kind == Kind.HEADING -> 1.3f
    before.kind == Kind.HEADING -> 0.45f
    else -> 0.75f
}

private val HEADING_SIZES = listOf(1.65f, 1.35f, 1.15f, 1.05f, 1f, 1f)

@Composable
private fun BlockRow(block: NoteMarkdown.Block, fontSize: Float, onToggle: (Int) -> Unit) {
    val palette = LocalAlphaPalette.current
    when (block.kind) {
        Kind.HEADING -> StyledText(block.text, fontSize * HEADING_SIZES[block.level.coerceIn(1, 6) - 1], weight = FontWeight.Bold, modifier = Modifier.semantics { heading() })
        Kind.PARAGRAPH -> StyledText(block.text, fontSize)
        Kind.BULLET -> Item(block, fontSize) {
            // Un rond plein, puis un cercle pour les sous-listes, centré sur la première ligne.
            val lineHeight = with(LocalDensity.current) { (fontSize * LINE_HEIGHT).sp.toDp() }
            Box(Modifier.width(fontSize.dp).height(lineHeight), contentAlignment = Alignment.Center) {
                val dot = Modifier.size((fontSize * 0.36f).dp)
                Box(if (block.level % 2 == 0) dot.background(palette.accent, CircleShape) else dot.border(1.2.dp, palette.accent, CircleShape))
            }
        }
        Kind.ORDERED -> Item(block, fontSize) { StyledText(block.marker, fontSize, color = palette.accent) }
        Kind.TASK -> Item(block, fontSize) {
            Icon(
                if (block.checked) Icons.Default.CheckBox else Icons.Default.CheckBoxOutlineBlank, contentDescription = block.text,
                tint = if (block.checked) palette.accent2 else palette.secondary,
                modifier = Modifier.clip(RoundedCornerShape(6.dp))
                    .clickable(role = Role.Checkbox) { onToggle(block.line) }
                    .semantics { stateDescription = if (block.checked) "Coché" else "À faire" }
                    .padding(4.dp).size((fontSize * 1.35f).dp)
            )
        }
        Kind.QUOTE -> Row(modifier = Modifier.height(IntrinsicSize.Min), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            repeat(block.level.coerceAtMost(4)) { Box(Modifier.width(3.dp).fillMaxHeight().background(palette.accent2Pastel, RoundedCornerShape(2.dp))) }
            StyledText(block.text, fontSize, color = palette.secondary)
        }
        Kind.CODE -> Text(
            block.text, color = palette.text, fontFamily = FontFamily.Monospace, fontSize = (fontSize * 0.9f).sp, lineHeight = (fontSize * 1.35f).sp,
            modifier = Modifier.fillMaxWidth().background(palette.sidebar, RoundedCornerShape(8.dp)).padding(10.dp)
        )
        Kind.RULE -> Box(Modifier.fillMaxWidth().height(1.dp).background(palette.line))
        Kind.TABLE -> Table(block, fontSize)
    }
}

@Composable
private fun Item(block: NoteMarkdown.Block, fontSize: Float, marker: @Composable () -> Unit) {
    val palette = LocalAlphaPalette.current
    Row(
        modifier = Modifier.padding(start = (block.level.coerceAtMost(6) * fontSize * 1.4f).dp),
        verticalAlignment = if (block.kind == Kind.TASK) Alignment.CenterVertically else Alignment.Top, horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Box(Modifier.widthIn(min = fontSize.dp)) { marker() }
        StyledText(block.text, fontSize, color = if (block.checked) palette.secondary else palette.text, strike = block.checked)
    }
}

/** Colonnes de même largeur que leur plus longue cellule ; un large tableau défile de côté. */
@Composable
private fun Table(block: NoteMarkdown.Block, fontSize: Float) {
    val palette = LocalAlphaPalette.current
    androidx.compose.ui.layout.Layout(
        modifier = Modifier.horizontalScroll(rememberScrollState()),
        content = {
            block.rows.forEachIndexed { row, cells ->
                cells.forEachIndexed { column, cell ->
                    StyledText(
                        cell, fontSize, weight = if (row == 0) FontWeight.SemiBold else FontWeight.Normal,
                        align = when (block.alignments[column]) {
                            NoteMarkdown.Alignment.CENTER -> TextAlign.Center
                            NoteMarkdown.Alignment.TRAILING -> TextAlign.End
                            NoteMarkdown.Alignment.LEADING -> TextAlign.Start
                        },
                        modifier = Modifier.widthIn(max = 220.dp)
                    )
                }
            }
            repeat(block.rows.size) { Box(Modifier.background(palette.line)) }
        }
    ) { measurables, _ ->
        val columns = block.alignments.size
        val rows = block.rows.size
        val gap = 16.dp.roundToPx()
        val padding = 6.dp.roundToPx()
        val limit = 220.dp.roundToPx()
        val cells = measurables.take(rows * columns)
        val widths = (0 until columns).map { column ->
            (0 until rows).maxOf { row -> cells[row * columns + column].maxIntrinsicWidth(androidx.compose.ui.unit.Constraints.Infinity) }.coerceAtMost(limit)
        }
        val placed = cells.mapIndexed { index, cell -> cell.measure(androidx.compose.ui.unit.Constraints.fixedWidth(widths[index % columns])) }
        val heights = (0 until rows).map { row -> (0 until columns).maxOf { placed[row * columns + it].height } }
        val width = widths.sum() + gap * (columns - 1)
        val lines = measurables.drop(rows * columns).mapIndexed { row, line ->
            line.measure(androidx.compose.ui.unit.Constraints.fixed(width, (if (row == 0) 1.5.dp else 0.5.dp).roundToPx().coerceAtLeast(1)))
        }
        layout(width, heights.sum() + rows * (2 * padding) + lines.sumOf { it.height }) {
            var y = 0
            for (row in 0 until rows) {
                var x = 0
                for (column in 0 until columns) {
                    placed[row * columns + column].place(x, y + padding)
                    x += widths[column] + gap
                }
                y += heights[row] + 2 * padding
                lines[row].place(0, y)
                y += lines[row].height
            }
        }
    }
}

private const val LINK = "link"
private const val LINE_HEIGHT = 1.45f

private fun annotated(text: String, size: Float, strike: Boolean, palette: AlphaPalette): AnnotatedString = buildAnnotatedString {
    for ((words, style) in NoteMarkdown.spans(text)) {
        val lines = listOfNotNull(
            TextDecoration.LineThrough.takeIf { strike || style.strike }, TextDecoration.Underline.takeIf { style.link != null }
        )
        val span = SpanStyle(
            fontWeight = if (style.bold) FontWeight.Bold else null, fontStyle = if (style.italic) FontStyle.Italic else null,
            fontFamily = if (style.code) FontFamily.Monospace else null, fontSize = (if (style.code) size * 0.92f else size).sp,
            background = if (style.code) palette.sidebar else Color.Unspecified,
            color = if (style.link != null) palette.accent2 else Color.Unspecified,
            textDecoration = if (lines.isEmpty()) null else TextDecoration.combine(lines)
        )
        style.link?.let { pushStringAnnotation(LINK, it) }
        withStyle(span) { append(words) }
        if (style.link != null) pop()
    }
}

@Composable
private fun StyledText(
    text: String, size: Float, modifier: Modifier = Modifier, weight: FontWeight = FontWeight.Normal,
    color: Color = LocalAlphaPalette.current.text, strike: Boolean = false, align: TextAlign = TextAlign.Start
) {
    val palette = LocalAlphaPalette.current
    val content = remember(text, size, strike, palette) { annotated(text, size, strike, palette) }
    val uriHandler = LocalUriHandler.current
    var layout by remember { mutableStateOf<TextLayoutResult?>(null) }
    val hasLinks = content.getStringAnnotations(LINK, 0, content.length).isNotEmpty()
    Text(
        content, color = color, style = TextStyle(fontSize = size.sp, lineHeight = (size * LINE_HEIGHT).sp, fontWeight = weight, textAlign = align),
        onTextLayout = { layout = it },
        // Un toucher ouvre le lien ; un appui long sélectionne, comme dans le reste du texte.
        modifier = if (!hasLinks) modifier else modifier.pointerInput(content) {
            awaitEachGesture {
                val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                val up = withTimeoutOrNull(viewConfiguration.longPressTimeoutMillis) { waitForUpOrCancellation(PointerEventPass.Initial) } ?: return@awaitEachGesture
                if ((up.position - down.position).getDistance() > viewConfiguration.touchSlop) return@awaitEachGesture
                val result = layout ?: return@awaitEachGesture
                val line = result.getLineForVerticalPosition(up.position.y)
                // Hors du texte (à droite d'une ligne courte) : aucun lien.
                if (up.position.x > result.getLineRight(line) || up.position.x < result.getLineLeft(line)) return@awaitEachGesture
                val offset = result.getOffsetForPosition(up.position)
                val url = content.getStringAnnotations(LINK, offset, offset).firstOrNull()?.item ?: return@awaitEachGesture
                up.consume()
                runCatching { uriHandler.openUri(url) }
            }
        }
    )
}
