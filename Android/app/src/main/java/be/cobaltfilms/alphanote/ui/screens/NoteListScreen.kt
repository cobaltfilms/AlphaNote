package be.cobaltfilms.alphanote.ui.screens

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.CalendarMonth
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.GridView
import androidx.compose.material.icons.filled.Inbox
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material.icons.filled.Schedule
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Divider
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import be.cobaltfilms.alphanote.ai.BarToastAction
import be.cobaltfilms.alphanote.ai.NoteMode
import be.cobaltfilms.alphanote.ai.ThemeClassificationFeature
import be.cobaltfilms.alphanote.domain.NoteAttachments
import be.cobaltfilms.alphanote.domain.NoteMarkdown
import be.cobaltfilms.alphanote.domain.NoteGrouping
import be.cobaltfilms.alphanote.domain.NoteOrganizer
import be.cobaltfilms.alphanote.domain.NoteThemes
import be.cobaltfilms.alphanote.domain.SensitiveText
import be.cobaltfilms.alphanote.domain.ShelfBar
import be.cobaltfilms.alphanote.domain.ShelfChoice
import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.ui.components.BarSnackbar
import be.cobaltfilms.alphanote.ui.components.BarSnackbarHost
import be.cobaltfilms.alphanote.ui.components.ShelfBarRow
import be.cobaltfilms.alphanote.ui.components.ShelfDialog
import be.cobaltfilms.alphanote.ui.components.ShelfLabel
import be.cobaltfilms.alphanote.ui.components.MeetingBanner
import be.cobaltfilms.alphanote.ui.components.ModeDot
import be.cobaltfilms.alphanote.ui.components.NoteDates
import be.cobaltfilms.alphanote.ui.editor.EditorDecorations
import be.cobaltfilms.alphanote.ui.theme.LocalAlphaPalette
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Liste des notes — même structure que le volet macOS : recherche (texte +
 * sémantique), Épinglées / Notes / Archives, titre + date + aperçu.
 */
@Composable
fun NoteListScreen(
    viewModel: NoteViewModel,
    onCreateNote: suspend (shelf: String?) -> Unit,
    onNoteClick: (Long) -> Unit,
    onSettingsClick: () -> Unit
) {
    val palette = LocalAlphaPalette.current
    val activeNotes by viewModel.activeNotes.collectAsState()
    val archivedNotes by viewModel.archivedNotes.collectAsState()
    val semanticResults by viewModel.semanticResults.collectAsState()
    val settings by viewModel.settings.collectAsState()
    val scope = rememberCoroutineScope()
    val snackbarHostState = remember { SnackbarHostState() }

    var query by remember { mutableStateOf("") }
    var showArchived by remember { mutableStateOf(false) }
    var pendingDelete by remember { mutableStateOf<Note?>(null) }
    var renaming by remember { mutableStateOf<Note?>(null) }
    var theming by remember { mutableStateOf<Note?>(null) }
    val themes by viewModel.themeByUuid.collectAsState()
    val classification by viewModel.classification.collectAsState()
    // Sections repliées (par mode et par clé) : le temps de l'écran.
    var collapsedSections by remember { mutableStateOf(setOf<String>()) }
    var groupingMenu by remember { mutableStateOf(false) }
    var confirmJev by remember { mutableStateOf(false) }
    var bulkDelete by remember { mutableStateOf<List<Note>>(emptyList()) }

    // Un long message (bilan du rangement par JEV, raison d'un refus) reste le temps d'être lu.
    LaunchedEffect(Unit) {
        viewModel.toast.collect {
            snackbarHostState.showSnackbar(it, duration = if (it.length > 60) SnackbarDuration.Long else SnackbarDuration.Short)
        }
    }
    // Rangement : « Annuler » pendant 10 s.
    LaunchedEffect(Unit) {
        viewModel.barToast.collectLatest { toast ->
            snackbarHostState.currentSnackbarData?.dismiss()
            withTimeoutOrNull(BarToastAction.DURATION_MS) { snackbarHostState.showSnackbar(BarSnackbar(toast)) }
        }
    }
    LaunchedEffect(query) { viewModel.semanticSearch(query) }
    // Le réglage « Supprimer les notes vides » est lu par le ViewModel tel qu'enregistré.
    LaunchedEffect(Unit) { viewModel.deleteEmptyNotes() }

    val searching = query.trim().isNotEmpty()
    val shelf = settings.shelf
    val shelfOrder by viewModel.shelfOrder.collectAsState()
    val shelfEntries = remember(activeNotes, themes, shelfOrder, shelf) { ShelfBar.entries(activeNotes, themes, shelfOrder, shelf) }
    val unsorted = remember(activeNotes, themes) { ShelfBar.unsortedCount(activeNotes, themes) }
    // Hors recherche : le rayon choisi. En recherche : toutes les notes.
    val isShown: (Note) -> Boolean = { if (searching) ShelfBar.matches(it, query, themes) else ShelfBar.contains(it, shelf, themes) }
    val filtered = remember(activeNotes, query, themes, shelf) { activeNotes.filter(isShown) }
    val archives = remember(archivedNotes, query, themes, shelf) { archivedNotes.filter(isShown) }
    // Notes qui partagent un mot avec la recherche (pluriel, accents ignorés)
    // sans contenir le texte tapé : à part, sous « Notes proches ».
    val nearby = remember(filtered, query, semanticResults) {
        if (query.trim().isEmpty()) emptyList() else {
            val textIDs = filtered.map { it.uuid }.toSet()
            semanticResults.filter { !it.archived && !it.isVault && it.uuid !in textIDs }
        }
    }
    val pinned = filtered.filter { it.isPinned }
    // Dans un rayon : les notes qu'on y a rangées, puis celles qu'il propose.
    val inShelf = !searching && shelf is ShelfChoice.Shelf
    val (others, proposed) = filtered.filter { !it.isPinned }.partition { !inShelf || it.shelfName != null }
    // Rangée en sections hors recherche (une recherche traverse toutes les sections).
    val grouping = settings.grouping
    val isGrouped = grouping != NoteGrouping.RECENT && !searching
    val groupedSections = remember(others, grouping, isGrouped) {
        if (!isGrouped) emptyList() else {
            val byUuid = others.associateBy { it.uuid }
            NoteOrganizer.sections(others, grouping).map { section -> section.title to section.noteUuids.mapNotNull(byUuid::get) }
        }
    }
    // Dans un rayon, son nom sur chaque ligne n'apprendrait rien.
    val rowShelf: (Note) -> String? = { if (searching || shelf == ShelfChoice.All) ShelfBar.shelf(it, themes) else null }
    val noteRow: @Composable (Note) -> Unit = { note ->
        NoteRow(note, archived = false, shelf = rowShelf(note), onOpen = { onNoteClick(note.id) },
            onPin = { viewModel.togglePin(note) }, onRename = { renaming = note }, onTheme = { theming = note }, onDuplicate = { viewModel.duplicate(note) },
            onArchive = { viewModel.archive(note) }, onDelete = { if (settings.confirmDelete && !viewModel.deletesWithoutConfirmation(note)) pendingDelete = note else viewModel.delete(note) })
    }

    Scaffold(
        containerColor = palette.sidebar,
        snackbarHost = { BarSnackbarHost(snackbarHostState, viewModel::performBarToastAction) },
        bottomBar = { MeetingBanner(Modifier.navigationBarsPadding()) },
        floatingActionButton = {
            FloatingActionButton(
                onClick = { scope.launch { onCreateNote(shelf.shelfName.takeIf { inShelf }) } },
                containerColor = palette.accent2Pastel, contentColor = palette.onPastel
            ) { Icon(Icons.Default.Add, contentDescription = shelf.shelfName?.takeIf { inShelf }?.let { "Nouvelle note dans $it" } ?: "Nouvelle note") }
        }
    ) { padding ->
        Column(modifier = Modifier.fillMaxSize().padding(padding)) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp, top = 8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text("AlphaNote", color = palette.text, style = TextStyle(fontSize = 20.sp, fontWeight = FontWeight.SemiBold), modifier = Modifier.weight(1f))
                Box {
                    val active = grouping != NoteGrouping.RECENT
                    TextButton(onClick = { groupingMenu = true }) {
                        Icon(groupingIcon(grouping), contentDescription = "Trier la liste : ${grouping.title}",
                            tint = if (active) palette.accent else palette.secondary, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(5.dp))
                        Text(grouping.title, color = if (active) palette.accent else palette.secondary, maxLines = 1,
                            style = TextStyle(fontSize = 13.sp, fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal))
                    }
                    DropdownMenu(expanded = groupingMenu, onDismissRequest = { groupingMenu = false }) {
                        Text("TRIER LA LISTE", color = palette.secondary, modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                            style = TextStyle(fontSize = 10.sp, fontWeight = FontWeight.Bold, letterSpacing = 0.6.sp))
                        NoteGrouping.entries.forEach { mode ->
                            DropdownMenuItem(
                                text = { Text(mode.title) },
                                leadingIcon = { Icon(groupingIcon(mode), contentDescription = null, modifier = Modifier.size(18.dp)) },
                                trailingIcon = { if (mode == grouping) Icon(Icons.Default.Check, contentDescription = "Choisi", tint = palette.accent, modifier = Modifier.size(18.dp)) },
                                onClick = { groupingMenu = false; viewModel.setGrouping(mode) }
                            )
                        }
                    }
                }
                IconButton(onClick = onSettingsClick) { Icon(Icons.Default.Settings, contentDescription = "Réglages", tint = palette.secondary) }
            }

            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp)
                    .background(palette.field, RoundedCornerShape(10.dp)).padding(horizontal = 10.dp, vertical = 9.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Icon(Icons.Default.Search, contentDescription = null, tint = palette.secondary, modifier = Modifier.size(16.dp))
                BasicTextField(
                    value = query, onValueChange = { query = it }, singleLine = true,
                    modifier = Modifier.weight(1f),
                    textStyle = TextStyle(color = palette.text, fontSize = 14.sp),
                    cursorBrush = SolidColor(palette.accent),
                    decorationBox = { inner -> if (query.isEmpty()) Text("Rechercher", color = palette.secondary, fontSize = 14.sp); inner() }
                )
                if (query.isNotEmpty()) {
                    IconButton(onClick = { query = "" }, modifier = Modifier.size(20.dp)) {
                        Icon(Icons.Default.Close, contentDescription = "Effacer", tint = palette.secondary, modifier = Modifier.size(14.dp))
                    }
                }
            }

            if (!searching) {
                ShelfBarRow(shelfEntries, shelf, total = activeNotes.size, unsorted = unsorted, onChoose = viewModel::setShelfChoice, onTint = viewModel::setShelfTint)
                if (shelf == ShelfChoice.Unsorted && unsorted > 0) {
                    // Seul envoi de notes au serveur : à la demande, après confirmation.
                    TextButton(
                        enabled = classification == null, modifier = Modifier.padding(horizontal = 8.dp),
                        onClick = {
                            // Sans serveur ou sans note à envoyer, le dire tout de suite plutôt qu'après « Envoyer et ranger ».
                            when {
                                !viewModel.canClassifyWithJev -> viewModel.showToast("Active l'IA et indique le serveur JEV dans Réglages › IA.")
                                viewModel.jevCandidateCount == 0 -> viewModel.showToast(ThemeClassificationFeature.NOTHING_TO_SEND)
                                else -> confirmJev = true
                            }
                        }
                    ) {
                        Icon(Icons.Default.AutoAwesome, contentDescription = null, tint = palette.accent2, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.width(6.dp))
                        Text("Ranger avec JEV…", color = palette.accent2)
                    }
                }
                if (shelf.isSame(ShelfChoice.Shelf(SensitiveText.SHELF))) {
                    Text("Mot de passe, code ou numéro écrit en clair. Le mode Coffre chiffre la note. Reconnues sur l'appareil, ces notes ne partent jamais au serveur JEV.",
                        color = palette.secondary, fontSize = 12.sp, modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
                }
            }

            classification?.let { progress ->
                Text("JEV range les notes : ${progress.done}/${progress.total}", color = palette.accent,
                    style = TextStyle(fontSize = 12.sp, fontWeight = FontWeight.SemiBold),
                    modifier = Modifier.padding(horizontal = 16.dp).padding(bottom = 6.dp))
            }

            // Un autre rayon se lit depuis le haut ; le même garde sa place au retour d'une note.
            val listState = key(shelf.raw) { rememberLazyListState() }
            LazyColumn(state = listState, modifier = Modifier.fillMaxSize(), contentPadding = PaddingValues(start = 8.dp, end = 8.dp, bottom = 96.dp)) {
                if (pinned.isNotEmpty()) {
                    item { SectionHeader("Épinglées", pinned = true) }
                    items(pinned, key = { "p${it.id}" }) { note -> noteRow(note) }
                }
                if (isGrouped) {
                    // Une section par groupe : en-tête « nom · nombre », repliable.
                    groupedSections.forEach { (title, notes) ->
                        val sectionKey = grouping.raw + "/" + NoteThemes.key(title)
                        val collapsed = sectionKey in collapsedSections
                        item(key = "g$sectionKey") {
                            GroupHeader(
                                title, notes.size, collapsed,
                                muted = title == NoteOrganizer.KEEP_TITLE,
                                // Tri à faire : agir sur toute la section d'un coup.
                                bulkActions = grouping == NoteGrouping.TRIAGE && title != NoteOrganizer.KEEP_TITLE,
                                onArchive = { viewModel.archiveNotes(notes); viewModel.showToast("${notes.size} note(s) archivée(s)") },
                                onDelete = { bulkDelete = notes },
                                onToggle = { collapsedSections = if (collapsed) collapsedSections - sectionKey else collapsedSections + sectionKey }
                            )
                        }
                        if (!collapsed) items(notes, key = { "n${it.id}" }) { note -> noteRow(note) }
                    }
                } else if (others.isNotEmpty()) {
                    if (pinned.isNotEmpty()) item { SectionHeader("Notes", pinned = false) }
                    items(others, key = { "n${it.id}" }) { note -> noteRow(note) }
                }
                if (proposed.isNotEmpty()) {
                    item { SectionHeader("Proposées", pinned = false) }
                    items(proposed, key = { "s${it.id}" }) { note -> noteRow(note) }
                }
                if (nearby.isNotEmpty()) {
                    item { SectionHeader("Notes proches", pinned = false) }
                    items(nearby, key = { "p${it.id}" }) { note -> noteRow(note) }
                }
                if (filtered.isEmpty() && nearby.isEmpty()) {
                    item {
                        Text(
                            when {
                                searching -> "Aucun résultat dans toutes les notes"
                                shelf == ShelfChoice.Unsorted -> "Tout est rangé."
                                inShelf -> "Aucune note ici"
                                else -> "Aucune note. Appuie sur + pour écrire."
                            },
                            color = palette.secondary, fontSize = 14.sp, modifier = Modifier.padding(16.dp))
                    }
                }
                if (archives.isNotEmpty()) {
                    item {
                        Row(
                            modifier = Modifier.fillMaxWidth().combinedClickableNoRipple { showArchived = !showArchived }.padding(horizontal = 12.dp, vertical = 12.dp),
                            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            Icon(if (showArchived) Icons.Default.ExpandLess else Icons.Default.ExpandMore, contentDescription = null, tint = palette.secondary, modifier = Modifier.size(16.dp))
                            Text("Archives · ${archives.size}", color = palette.secondary, style = TextStyle(fontSize = 12.sp, fontWeight = FontWeight.SemiBold))
                        }
                    }
                    if (showArchived) {
                        items(archives, key = { "a${it.id}" }) { note ->
                            NoteRow(note, archived = true, shelf = rowShelf(note), onOpen = { onNoteClick(note.id) },
                                onPin = { viewModel.togglePin(note) }, onRename = { renaming = note }, onTheme = { theming = note }, onDuplicate = { viewModel.duplicate(note) },
                                onArchive = { viewModel.unarchive(note) }, onDelete = { pendingDelete = note })
                        }
                    }
                }
                item {
                    Divider(color = palette.line, modifier = Modifier.padding(top = 12.dp))
                    Text(classification?.let { "JEV range les notes : ${it.done}/${it.total}" } ?: "${filtered.size} note${if (filtered.size > 1) "s" else ""}",
                        color = if (classification == null) palette.secondary else palette.accent, fontSize = 12.sp,
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp).navigationBarsPadding())
                }
            }
        }
    }

    pendingDelete?.let { note ->
        AlertDialog(
            onDismissRequest = { pendingDelete = null },
            title = { Text("Supprimer cette note ?") },
            text = {
                Text(viewModel.recordingLostWith(note)?.let { "« ${displayTitle(note)} » sera supprimée, et $it." }
                     ?: "« ${displayTitle(note)} » sera supprimée. Les notes vides se suppriment sans confirmation.")
            },
            confirmButton = { TextButton(onClick = { viewModel.delete(note); pendingDelete = null }) { Text("Supprimer", color = palette.danger) } },
            dismissButton = { TextButton(onClick = { pendingDelete = null }) { Text("Annuler") } }
        )
    }

    if (confirmJev) {
        AlertDialog(
            onDismissRequest = { confirmJev = false },
            title = { Text("Ranger avec JEV ?") },
            text = {
                Text(ThemeClassificationFeature.confirmation(viewModel.jevCandidateCount, viewModel.jevServerName ?: "ton serveur JEV", viewModel.jevCustomShelves) +
                    "\n\nSur un appareil resté en 0.7.0, n'utilise pas « Ranger avec JEV » : il réécrirait des lignes « thème : … » qui remplaceraient tes rayons.",
                    modifier = Modifier.verticalScroll(rememberScrollState()))
            },
            confirmButton = { TextButton(onClick = { confirmJev = false; viewModel.classifyWithJev() }) { Text("Envoyer et ranger") } },
            dismissButton = { TextButton(onClick = { confirmJev = false }) { Text("Annuler") } }
        )
    }

    if (bulkDelete.isNotEmpty()) {
        val batch = bulkDelete
        AlertDialog(
            onDismissRequest = { bulkDelete = emptyList() },
            title = { Text("Supprimer ${batch.size} note(s) ?") },
            text = { Text("Elles disparaissent de tous tes appareils à la prochaine synchro. Archiver les garde de côté sans les supprimer.") },
            confirmButton = { TextButton(onClick = { viewModel.deleteNotes(batch); bulkDelete = emptyList() }) { Text("Supprimer", color = palette.danger) } },
            dismissButton = { TextButton(onClick = { bulkDelete = emptyList() }) { Text("Annuler") } }
        )
    }

    renaming?.let { note -> RenameDialog(note, onDismiss = { renaming = null }, onRename = { viewModel.rename(note, it); renaming = null }) }

    theming?.let { note ->
        ShelfDialog(
            chosen = note.shelfName, proposed = themes[note.uuid].takeIf { note.shelfName == null },
            shelves = remember(themes) { NoteThemes.distinctNames(themes.values) },
            onPick = { viewModel.fileNote(note, it); theming = null },
            onDismiss = { theming = null }
        )
    }
}

private fun groupingIcon(grouping: NoteGrouping): ImageVector = when (grouping) {
    NoteGrouping.RECENT -> Icons.Default.Schedule
    NoteGrouping.SHAPE -> Icons.Default.GridView
    NoteGrouping.MONTH -> Icons.Default.CalendarMonth
    NoteGrouping.TRIAGE -> Icons.Default.Inbox
}

/** En-tête d'une section de la liste rangée ; [bulkActions] : menu « tri à faire ». */
@Composable
private fun GroupHeader(
    title: String, count: Int, collapsed: Boolean, muted: Boolean, bulkActions: Boolean,
    onArchive: () -> Unit, onDelete: () -> Unit, onToggle: () -> Unit
) {
    val palette = LocalAlphaPalette.current
    val color = if (muted) palette.secondary else palette.accent
    var menu by remember { mutableStateOf(false) }
    Row(modifier = Modifier.fillMaxWidth().padding(start = 12.dp, end = 4.dp, top = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Row(
            modifier = Modifier.weight(1f).combinedClickableNoRipple(onToggle).padding(top = 6.dp, bottom = 6.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)
        ) {
            Icon(if (collapsed) Icons.Default.ExpandMore else Icons.Default.ExpandLess, contentDescription = if (collapsed) "Déplier" else "Replier", tint = color, modifier = Modifier.size(14.dp))
            Text("${title.uppercase()} · $count", color = color, maxLines = 1, overflow = TextOverflow.Ellipsis,
                style = TextStyle(fontSize = 10.sp, fontWeight = FontWeight.Bold, letterSpacing = 0.6.sp))
        }
        if (bulkActions) {
            Box {
                IconButton(onClick = { menu = true }, modifier = Modifier.size(32.dp)) {
                    Icon(Icons.Default.MoreHoriz, contentDescription = "Archiver ou supprimer toute la section", tint = color, modifier = Modifier.size(16.dp))
                }
                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                    DropdownMenuItem(text = { Text("Archiver ces $count notes") }, onClick = { menu = false; onArchive() })
                    DropdownMenuItem(text = { Text("Supprimer ces $count notes…", color = palette.danger) }, onClick = { menu = false; onDelete() })
                }
            }
        }
    }
}

@Composable
fun RenameDialog(note: Note, onDismiss: () -> Unit, onRename: (String) -> Unit) {
    var draft by remember(note.id) { mutableStateOf(note.title.ifEmpty { displayTitle(note) }) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Renommer la note") },
        text = { OutlinedTextField(value = draft, onValueChange = { draft = it }, singleLine = true, label = { Text("Nom (vide = première ligne)") }) },
        confirmButton = { TextButton(onClick = { onRename(draft) }) { Text("Enregistrer") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("Annuler") } }
    )
}

@Composable
private fun SectionHeader(title: String, pinned: Boolean) {
    val palette = LocalAlphaPalette.current
    Row(modifier = Modifier.padding(start = 12.dp, top = 10.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
        if (pinned) Icon(Icons.Default.PushPin, contentDescription = null, tint = palette.secondary, modifier = Modifier.size(11.dp))
        Text(title.uppercase(), color = palette.secondary, style = TextStyle(fontSize = 10.sp, fontWeight = FontWeight.Bold, letterSpacing = 0.6.sp))
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun NoteRow(
    note: Note, archived: Boolean, shelf: String?, onOpen: () -> Unit, onPin: () -> Unit, onRename: () -> Unit, onTheme: () -> Unit,
    onDuplicate: () -> Unit, onArchive: () -> Unit, onDelete: () -> Unit
) {
    val palette = LocalAlphaPalette.current
    var menu by remember { mutableStateOf(false) }
    val mode = NoteMode.fromKeyword(note.keyword)
    Box {
        Row(
            modifier = Modifier.fillMaxWidth()
                .combinedClickable(onClick = onOpen, onLongClick = { menu = true })
                .padding(horizontal = 10.dp, vertical = 9.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.Top
        ) {
            Box(modifier = Modifier.padding(top = 6.dp)) { ModeDot(mode) }
            Column(modifier = Modifier.weight(1f)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(displayTitle(note), color = palette.text, style = TextStyle(fontSize = 15.sp, fontWeight = FontWeight.Medium), maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    Spacer(Modifier.width(6.dp))
                    Text(NoteDates.shortDate(note.updatedAt), color = palette.secondary.copy(alpha = 0.85f), fontSize = 12.sp)
                }
                Spacer(Modifier.height(2.dp))
                Text(preview(note), color = palette.secondary, fontSize = 13.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (shelf != null) ShelfLabel(shelf, isChosen = note.shelfName != null, modifier = Modifier.padding(top = 4.dp))
            }
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            DropdownMenuItem(text = { Text(if (note.isPinned) "Désépingler" else "Épingler") }, onClick = { menu = false; onPin() })
            DropdownMenuItem(text = { Text("Renommer…") }, onClick = { menu = false; onRename() })
            DropdownMenuItem(text = { Text("Ranger dans un rayon…") }, onClick = { menu = false; onTheme() })
            DropdownMenuItem(text = { Text("Dupliquer") }, onClick = { menu = false; onDuplicate() })
            DropdownMenuItem(text = { Text(if (archived) "Désarchiver" else "Archiver") }, onClick = { menu = false; onArchive() })
            DropdownMenuItem(text = { Text("Supprimer", color = palette.danger) }, onClick = { menu = false; onDelete() })
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
private fun Modifier.combinedClickableNoRipple(onClick: () -> Unit): Modifier = this.combinedClickable(onClick = onClick)

fun displayTitle(note: Note): String {
    val title = note.effectiveTitle.ifEmpty { return "Note sans titre" }
    // En-tête de mode nu (« timer », « math ») : un nom lisible plutôt que le mot-clé.
    if (note.title.isEmpty()) MODE_NAMES[title.lowercase()]?.let { return it }
    return if (note.title.isBlank()) NoteMarkdown.withoutHeadingMark(title) else title
}

private val MODE_NAMES = mapOf("math" to "Calcul", "list" to "Liste", "code" to "Code", "timer" to "Minuteur", "vault" to "Note sécurisée")

fun preview(note: Note): String {
    if (note.isVault) return "Note sécurisée"
    var lines = note.content.split("\n")
    if (lines.isNotEmpty() && EditorDecorations.isModeHeader(lines.first().trim())) lines = lines.drop(1)
    if (note.title.isEmpty() && lines.isNotEmpty() && lines.first().trim() == note.effectiveTitle) lines = lines.drop(1)
    // Ni pièces jointes ni ligne de thème dans l'aperçu.
    lines = lines.filterNot { NoteAttachments.isImageLine(it) || NoteThemes.isThemeLine(it) }
    val text = lines.joinToString(" ").trim().replace(Regex("\\s+"), " ")
    return text.ifEmpty { "Vide" }
}
