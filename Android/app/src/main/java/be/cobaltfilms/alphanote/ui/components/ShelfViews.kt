package be.cobaltfilms.alphanote.ui.components

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Label
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.Snackbar
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarVisuals
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import be.cobaltfilms.alphanote.ai.BarToast
import be.cobaltfilms.alphanote.ai.BarToastAction
import be.cobaltfilms.alphanote.domain.ShelfBar
import be.cobaltfilms.alphanote.domain.ShelfChoice
import be.cobaltfilms.alphanote.domain.ShelfTint
import be.cobaltfilms.alphanote.ui.theme.LocalAlphaPalette
import be.cobaltfilms.alphanote.ui.theme.LocalShelfTints

private val pill = RoundedCornerShape(50)

/** Contour en pointillé : un rayon proposé, pas encore choisi. */
private fun Modifier.dashedPill(color: Color): Modifier = drawBehind {
    val width = 1.dp.toPx()
    drawRoundRect(
        color, cornerRadius = CornerRadius(size.height / 2),
        style = Stroke(width, pathEffect = PathEffect.dashPathEffect(floatArrayOf(3.dp.toPx(), 2.dp.toPx())))
    )
}

/** Rayon d'une note dans la liste : plein quand il est choisi, en pointillé avec « ? » quand il est proposé. */
@Composable
fun ShelfLabel(name: String, isChosen: Boolean, modifier: Modifier = Modifier) {
    val palette = LocalAlphaPalette.current
    val tint = ShelfTint.of(name, LocalShelfTints.current)
    Text(
        if (isChosen) name else "$name ?", maxLines = 1, overflow = TextOverflow.Ellipsis, fontSize = 11.sp, fontWeight = FontWeight.Medium,
        color = palette.ink(tint),
        modifier = modifier
            .then(if (isChosen) Modifier.background(palette.wash(tint), pill) else Modifier.dashedPill(palette.ink(tint).copy(alpha = 0.6f)))
            .padding(horizontal = 7.dp, vertical = 1.dp)
            .semantics { contentDescription = if (isChosen) "Rayon $name" else "Rayon proposé : $name" }
    )
}

/** Le rayon de la note ouverte, à toucher pour en changer. */
@Composable
fun ShelfTag(chosen: String?, proposed: String?, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val palette = LocalAlphaPalette.current
    // Sans rayon du tout : gris, comme « Sans rayon » dans la barre.
    val tint = (chosen ?: proposed)?.let { ShelfTint.of(it, LocalShelfTints.current) } ?: ShelfTint.GRIS
    val color = palette.ink(tint)
    Row(
        modifier = modifier.clip(pill).clickable(onClickLabel = "Ranger dans un rayon", onClick = onClick)
            .then(if (chosen != null) Modifier.background(palette.wash(tint), pill) else Modifier.dashedPill(color.copy(alpha = 0.6f)))
            .padding(horizontal = 10.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)
    ) {
        Icon(Icons.Default.Label, contentDescription = null, tint = color, modifier = Modifier.size(13.dp))
        Text(chosen ?: proposed?.let { "$it ?" } ?: "Ranger…", color = color, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

/** Toutes, les rayons, Sans rayon : toujours sous la recherche. La puce choisie reste à l'écran. */
@Composable
fun ShelfBarRow(entries: List<ShelfBar.Entry>, choice: ShelfChoice, total: Int, unsorted: Int, onChoose: (ShelfChoice) -> Unit, onTint: (String, ShelfTint?) -> Unit) {
    val palette = LocalAlphaPalette.current
    var showAll by remember { mutableStateOf(false) }
    val visible = ShelfBar.visible(entries, choice)
    val hasMore = entries.size > ShelfBar.MAX_VISIBLE
    val state = rememberLazyListState()
    val places: List<Triple<ShelfChoice, String, Int>> = buildList {
        add(Triple(ShelfChoice.All, "Toutes", total))
        visible.forEach { add(Triple(ShelfChoice.Shelf(it.name), it.name, it.count)) }
        add(Triple(ShelfChoice.Unsorted, ShelfBar.UNSORTED_TITLE, unsorted))
    }
    val selectedIndex = places.indexOfFirst { it.first.isSame(choice) }.coerceAtLeast(0)
    LaunchedEffect(choice, places.size) {
        // « Tous les rayons… » tient une place avant « Sans rayon ».
        val index = if (hasMore && selectedIndex == places.lastIndex) selectedIndex + 1 else selectedIndex
        val shown = state.layoutInfo.visibleItemsInfo.firstOrNull { it.index == index }
        val info = state.layoutInfo
        if (shown == null || shown.offset < info.viewportStartOffset || shown.offset + shown.size > info.viewportEndOffset) state.animateScrollToItem(index)
    }
    LazyRow(state = state, modifier = Modifier.fillMaxWidth(), contentPadding = PaddingValues(horizontal = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        val last = places.last()
        items(places.dropLast(1), key = { it.first.raw }) { (place, title, count) -> ShelfChip(place, title, count, place.isSame(choice), onTint) { onChoose(place) } }
        if (hasMore) item(key = "more") { TextButton(onClick = { showAll = true }) { Text("Tous les rayons…", color = palette.accent, fontSize = 13.sp) } }
        item(key = last.first.raw) { ShelfChip(last.first, last.second, last.third, last.first.isSame(choice), onTint) { onChoose(last.first) } }
    }
    if (showAll) AlertDialog(
        onDismissRequest = { showAll = false },
        title = { Text("Tous les rayons") },
        text = {
            Column(modifier = Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState())) {
                entries.forEach { entry ->
                    Row(
                        modifier = Modifier.fillMaxWidth().clickable { showAll = false; onChoose(ShelfChoice.Shelf(entry.name)) }.padding(horizontal = 4.dp, vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)
                    ) {
                        ShelfIcon(entry.name)
                        Text(entry.name, color = palette.text, fontSize = 15.sp, modifier = Modifier.weight(1f))
                        if (ShelfChoice.Shelf(entry.name).isSame(choice)) Icon(Icons.Default.Check, contentDescription = "Choisi", tint = palette.accent, modifier = Modifier.size(16.dp))
                        Text("${entry.count}", color = palette.secondary, fontSize = 13.sp)
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = { showAll = false }) { Text("Fermer") } }
    )
}

/** L'icône d'un rayon : une petite tuile pastel, comme côté Apple. */
@Composable
fun ShelfIcon(name: String) = TintTile(ShelfTint.of(name, LocalShelfTints.current), Icons.Default.Label, 24.dp)

@Composable
fun TintTile(tint: ShelfTint, icon: ImageVector, size: Dp) {
    val palette = LocalAlphaPalette.current
    Box(Modifier.size(size).background(palette.pastel(tint), RoundedCornerShape(size * 0.28f)), contentAlignment = Alignment.Center) {
        Icon(icon, contentDescription = null, tint = palette.onPastel.copy(alpha = 0.8f), modifier = Modifier.size(size * 0.6f))
    }
}

/** Appui long sur un rayon : sa couleur. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ShelfChip(place: ShelfChoice, title: String, count: Int, selected: Boolean, onTint: (String, ShelfTint?) -> Unit, onClick: () -> Unit) {
    val palette = LocalAlphaPalette.current
    val name = place.shelfName
    // « Toutes » porte l'accent du thème, chaque rayon sa couleur, « Sans rayon » le gris.
    val tint = if (place == ShelfChoice.All) null else name?.let { ShelfTint.of(it, LocalShelfTints.current) } ?: ShelfTint.GRIS
    val color = when {
        tint != null -> if (selected) palette.onPastel else palette.ink(tint)
        else -> if (selected) palette.window else palette.accent
    }
    val ground = when {
        tint != null -> if (selected) palette.pastel(tint) else palette.wash(tint)
        else -> if (selected) palette.accent else palette.content
    }
    var picking by remember { mutableStateOf(false) }
    Row(
        // 48 dp à toucher, 34 dp à voir.
        modifier = Modifier.combinedClickable(
            onClick = onClick, onLongClick = name?.let { { picking = true } }, onLongClickLabel = name?.let { "Changer la couleur" },
            indication = null, interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }
        )
            .semantics(mergeDescendants = true) { this.selected = selected }
            .padding(horizontal = 4.dp, vertical = 7.dp)
            .heightIn(min = 34.dp)
            .background(ground, pill)
            .then(if (selected || tint != null) Modifier else Modifier.border(1.dp, palette.line, pill))
            .padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)
    ) {
        Text(title, color = color, fontSize = 13.sp, fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium, maxLines = 1)
        Text("$count", color = color.copy(alpha = 0.75f), fontSize = 11.sp)
    }
    if (picking && name != null) ShelfTintDialog(name, onPick = { onTint(name, it) }, onDismiss = { picking = false })
}

/** Les douze couleurs, à toucher ; la barre change derrière. */
@Composable
fun ShelfTintDialog(shelf: String, onPick: (ShelfTint?) -> Unit, onDismiss: () -> Unit) {
    val palette = LocalAlphaPalette.current
    val current = ShelfTint.of(shelf, LocalShelfTints.current)
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Couleur de « $shelf »") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                ShelfTint.entries.chunked(4).forEach { line ->
                    Row(modifier = Modifier.fillMaxWidth()) {
                        line.forEach { tint ->
                            Column(
                                modifier = Modifier.weight(1f).clip(RoundedCornerShape(10.dp)).clickable { onPick(tint) }
                                    .semantics(mergeDescendants = true) { selected = tint == current }.padding(vertical = 8.dp),
                                horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Box(Modifier.size(34.dp).background(palette.pastel(tint), CircleShape), contentAlignment = Alignment.Center) {
                                    if (tint == current) Icon(Icons.Default.Check, contentDescription = null, tint = palette.onPastel, modifier = Modifier.size(18.dp))
                                }
                                Text(tint.label, color = palette.text, fontSize = 11.sp, maxLines = 1)
                            }
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("OK") } },
        dismissButton = { if (current != ShelfTint.original(shelf)) TextButton(onClick = { onPick(null) }) { Text("Couleur d'origine") } }
    )
}

/** Message avec boutons (« Annuler », « Appliquer : … ») : dessinés par [BarSnackbarHost]. */
class BarSnackbar(val toast: BarToast) : SnackbarVisuals {
    override val message: String get() = toast.text
    override val actionLabel: String? get() = toast.actions.firstOrNull()?.label
    override val withDismissAction: Boolean get() = false
    override val duration: SnackbarDuration get() = SnackbarDuration.Indefinite
}

@Composable
fun BarSnackbarHost(state: SnackbarHostState, onAction: (BarToastAction) -> Unit) {
    SnackbarHost(state) { data ->
        val bar = data.visuals as? BarSnackbar
        if (bar == null) Snackbar(data) else Snackbar(
            modifier = Modifier.padding(12.dp),
            action = {
                Row {
                    bar.toast.actions.forEach { action ->
                        TextButton(onClick = { data.dismiss(); onAction(action) }) { Text(action.label) }
                    }
                }
            }
        ) { Text(bar.toast.text) }
    }
}
