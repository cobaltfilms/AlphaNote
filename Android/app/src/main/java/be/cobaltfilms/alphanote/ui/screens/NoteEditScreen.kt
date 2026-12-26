package be.cobaltfilms.alphanote.ui.screens

import androidx.compose.foundation.layout.height
import android.content.ClipData
import android.content.Intent
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.result.contract.ActivityResultContracts.PickVisualMedia
import androidx.activity.result.PickVisualMediaRequest
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.FileProvider
import androidx.compose.material.icons.filled.Share
import androidx.compose.material.icons.filled.Notifications
import androidx.core.content.ContextCompat
import androidx.core.app.NotificationManagerCompat
import android.provider.Settings
import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import be.cobaltfilms.alphanote.ui.components.ReminderDialog
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.MoreHoriz
import androidx.compose.material.icons.filled.PushPin
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material.icons.filled.AddPhotoAlternate
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Label
import androidx.compose.material.icons.filled.Groups
import androidx.compose.material.icons.filled.Mic
import be.cobaltfilms.alphanote.domain.NoteThemes
import be.cobaltfilms.alphanote.domain.Reminders
import be.cobaltfilms.alphanote.ui.components.BarSnackbar
import be.cobaltfilms.alphanote.ui.components.BarSnackbarHost
import be.cobaltfilms.alphanote.ui.components.ShelfDialog
import be.cobaltfilms.alphanote.ui.components.ShelfTag
import be.cobaltfilms.alphanote.ui.components.VoiceNoteStrip
import be.cobaltfilms.alphanote.ui.components.VoiceRecordingBanner
import be.cobaltfilms.alphanote.ui.components.SecureWindow
import be.cobaltfilms.alphanote.ui.components.VaultLockScreen
import be.cobaltfilms.alphanote.ui.components.findActivity
import be.cobaltfilms.alphanote.vault.VaultKeyring
import be.cobaltfilms.alphanote.vault.VaultNotes
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Snackbar
import be.cobaltfilms.alphanote.ai.BarToast
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.withContext
import be.cobaltfilms.alphanote.ai.BarToastAction
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarVisuals
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.foundation.layout.Spacer
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import be.cobaltfilms.alphanote.ai.NoteMode
import be.cobaltfilms.alphanote.domain.NoteAttachments
import be.cobaltfilms.alphanote.domain.NoteMarkdown
import be.cobaltfilms.alphanote.ui.components.MarkdownNoteView
import be.cobaltfilms.alphanote.ui.components.MarkdownSwitch
import be.cobaltfilms.alphanote.meetings.MeetingTranscript
import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.services.MeetingRecorder
import be.cobaltfilms.alphanote.domain.CurrencyRateService
import be.cobaltfilms.alphanote.domain.MathDocumentEvaluator
import be.cobaltfilms.alphanote.domain.MathInlineApplier
import be.cobaltfilms.alphanote.timer.TimerRegistry
import be.cobaltfilms.alphanote.ui.components.CommandField
import be.cobaltfilms.alphanote.ui.components.MeetingBanner
import be.cobaltfilms.alphanote.ui.components.MeetingReportDialog
import be.cobaltfilms.alphanote.ui.components.MeetingStrip
import be.cobaltfilms.alphanote.ui.components.ModeChip
import be.cobaltfilms.alphanote.ui.components.NoteImageStrip
import be.cobaltfilms.alphanote.ui.editor.EditorDecorations
import be.cobaltfilms.alphanote.ui.editor.NoteEditor
import be.cobaltfilms.alphanote.ui.editor.TimerNoteView
import be.cobaltfilms.alphanote.ui.theme.LocalAlphaPalette

/** Écran d'une note : barre fine (titre, pastille de mode, menu) + éditeur unique. */
@Composable
fun NoteEditScreen(noteId: Long, viewModel: NoteViewModel, onBack: () -> Unit, onOpenNote: (Long) -> Unit = {}) {
    val palette = LocalAlphaPalette.current
    val currentNote by viewModel.currentNote.collectAsState()
    // La note de cette route seulement : la précédente reste dans le ViewModel le
    // temps que celle-ci se charge, et l'éditeur l'aurait affichée (et réévaluée).
    val note = currentNote?.takeIf { it.id == noteId }
    val vaultUnlocked by VaultKeyring.isUnlocked.collectAsState()
    // Au coffre même si l'en-tête « vault » vient d'être effacé (ligne enregistrée scellée).
    val storedIsVault by viewModel.currentIsVault.collectAsState()
    val vaultNote = note != null && (note.isVault || storedIsVault)
    val unopenableEnvelope by viewModel.unopenableEnvelope.collectAsState()
    SecureWindow(enabled = vaultNote)
    val settings by viewModel.settings.collectAsState()
    val isRouting by viewModel.isRouting.collectAsState()
    val clipboard = LocalClipboardManager.current
    val context = LocalContext.current
    var showReminder by remember { mutableStateOf(false) }
    // Notifications refusées ou coupées : un rappel ne s'afficherait pas, c'est dit (avec le chemin des réglages).
    var notificationsRefused by remember { mutableStateOf(false) }
    val notificationPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (!granted || !NotificationManagerCompat.from(context).areNotificationsEnabled()) notificationsRefused = true
    }
    /** Après un rappel ajouté : la permission demandée (Android 13+), sinon les notifications coupées sont signalées. */
    val checkReminderNotifications = {
        if (Build.VERSION.SDK_INT >= 33 && ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
        } else if (!NotificationManagerCompat.from(context).areNotificationsEnabled()) {
            notificationsRefused = true
        }
    }
    val themes by viewModel.themeByUuid.collectAsState()
    val pendingShelf by viewModel.pendingShelf.collectAsState()
    val recorder = viewModel.voiceRecorder
    var showTheme by remember { mutableStateOf(false) }
    val microphonePermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) viewModel.startVoiceNote()
        else viewModel.showToast("Micro non autorisé. Autorise AlphaNote dans les réglages de l'appareil.")
    }
    val startVoiceNote = {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) viewModel.startVoiceNote()
        else microphonePermission.launch(Manifest.permission.RECORD_AUDIO)
    }
    // Réunion : le micro, et la notification qui porte « Terminer » (Android 13+ ; refusée, la réunion s'enregistre quand même).
    val meetingPermissions = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { viewModel.startMeeting() }
    val startMeeting = {
        val wanted = listOfNotNull(Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS.takeIf { Build.VERSION.SDK_INT >= 33 })
            .filter { ContextCompat.checkSelfPermission(context, it) != PackageManager.PERMISSION_GRANTED }
        if (wanted.isEmpty()) viewModel.startMeeting() else meetingPermissions.launch(wanted.toTypedArray())
    }
    var recordMenu by remember { mutableStateOf(false) }
    val pickImage = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri -> uri?.let(viewModel::addImage) }
    val snackbarHostState = remember { SnackbarHostState() }
    val focusRequester = remember { FocusRequester() }
    val evaluator = remember { MathDocumentEvaluator() }

    var editorValue by remember { mutableStateOf(TextFieldValue("")) }
    var loadedNoteId by remember { mutableLongStateOf(-1L) }
    // Rotation, mode sombre : l'écran est recréé et son texte relu dans la note ;
    // la sélection est gardée (le texte, lui, ne va pas dans l'état sauvegardé),
    // sinon le curseur partait en fin de note.
    var keptSelectionStart by rememberSaveable(noteId) { mutableIntStateOf(-1) }
    var keptSelectionEnd by rememberSaveable(noteId) { mutableIntStateOf(-1) }
    SideEffect {
        if (loadedNoteId == noteId) { keptSelectionStart = editorValue.selection.start; keptSelectionEnd = editorValue.selection.end }
    }
    var lastEdited by remember { mutableStateOf<String?>(null) }
    var showCommand by remember { mutableStateOf(false) }
    val reminderChoice by viewModel.reminderChoice.collectAsState()
    // Rédaction demandée à la barre (décision 11) : l'aperçu, avant toute écriture.
    val writingPreview by viewModel.writingPreview.collectAsState()
    // L'écran de la note se ferme : sa rédaction en cours s'arrête, rien n'est écrit.
    androidx.compose.runtime.DisposableEffect(noteId) { onDispose { viewModel.cancelWriting(noteId) } }
    writingPreview?.takeIf { it.noteId == noteId }?.let { preview ->
        be.cobaltfilms.alphanote.ui.components.WritingPreviewDialog(
            preview = preview,
            onReplace = { viewModel.applyWriting(be.cobaltfilms.alphanote.ai.WritingChoice.REPLACE, preview.id) },
            onInsertBelow = { viewModel.applyWriting(be.cobaltfilms.alphanote.ai.WritingChoice.INSERT_BELOW, preview.id) },
            onCopy = { text -> clipboard.setText(androidx.compose.ui.text.AnnotatedString(text)); viewModel.showToast("Texte copié.") },
            onCancel = { viewModel.cancelWriting() }
        )
    }
    // Compte rendu d'une réunion : l'aperçu, avant tout envoi et toute écriture.
    val meetingReport by viewModel.meetingReportPreview.collectAsState()
    val aiSettings by viewModel.aiSettings.collectAsState()
    androidx.compose.runtime.DisposableEffect(noteId) { onDispose { if (context.findActivity()?.isChangingConfigurations != true) viewModel.closeMeetingReport() } }
    meetingReport?.takeIf { it.noteId == noteId }?.let { preview ->
        MeetingReportDialog(
            preview = preview, server = aiSettings.config?.url,
            onSend = viewModel::sendMeetingReport, onAdd = viewModel::addMeetingReport,
            onCopy = { text -> clipboard.setText(AnnotatedString(text)); viewModel.showToast("Compte rendu copié.") },
            onClose = viewModel::closeMeetingReport
        )
    }
    var menu by remember { mutableStateOf(false) }
    var renaming by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }

    // Un nouveau message remplace celui affiché : les boutons d'une action plus
    // ancienne ne restent pas à l'écran (ils seraient de toute façon ignorés).
    LaunchedEffect(Unit) {
        viewModel.toast.collectLatest {
            snackbarHostState.currentSnackbarData?.dismiss()
            snackbarHostState.showSnackbar(it, duration = SnackbarDuration.Long)
        }
    }
    // Action de la barre : « Annuler » (et « Appliquer : … ») pendant 10 s.
    LaunchedEffect(Unit) {
        viewModel.barToast.collectLatest { toast ->
            snackbarHostState.currentSnackbarData?.dismiss()
            kotlinx.coroutines.withTimeoutOrNull(BarToastAction.DURATION_MS) { snackbarHostState.showSnackbar(BarSnackbar(toast)) }
        }
    }
    LaunchedEffect(notificationsRefused) {
        if (!notificationsRefused) return@LaunchedEffect
        val answer = snackbarHostState.showSnackbar(
            "Notifications d'AlphaNote refusées : les rappels de cette note ne s'afficheront pas.",
            actionLabel = "Réglages", duration = SnackbarDuration.Long
        )
        notificationsRefused = false
        if (answer == SnackbarResult.ActionPerformed) runCatching {
            context.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName))
        }
    }
    // Fermer la barre (✕, retour) pendant une demande l'annule : rien n'est écrit.
    var commandDraft by remember { mutableStateOf("") }
    val closeCommand = { viewModel.cancelRouting(); showCommand = false; commandDraft = "" }
    // « Appliquer : … » qui pose la question d'heure, barre fermée : la barre
    // s'ouvre sur la demande, avec ses choix (fermer la barre retire la question).
    LaunchedEffect(reminderChoice?.id) {
        val choice = reminderChoice ?: return@LaunchedEffect
        if (!showCommand) { commandDraft = choice.question; showCommand = true }
    }
    LaunchedEffect(noteId) { loadedNoteId = -1L; viewModel.open(noteId) }
    LaunchedEffect(Unit) { viewModel.openNote.collect { id -> if (id != noteId) onOpenNote(id) } }

    val mode = NoteMode.fromKeyword(note?.keyword)

    // Chargement, et changements externes (mode, synchro, demande ⌘K).
    // L'éditeur montre le texte sans les lignes d'images (galerie en dessous).
    // Une version reçue est montrée telle qu'elle est arrivée : aucun résultat
    // n'est réécrit, même faux ou calculé avec d'autres taux (sinon deux appareils
    // se réécriraient l'un l'autre sans fin). La frappe et l'arrivée des taux
    // recalculent ; ⌘K et le passage en math écrivent leurs résultats eux-mêmes.
    LaunchedEffect(note?.id, note?.content) {
        val n = note ?: return@LaunchedEffect
        val visible = NoteAttachments.visibleText(n.content)
        if (loadedNoteId != n.id) {
            // Note ouverte telle qu'enregistrée : ses résultats ne sont réécrits qu'après une
            // modification locale (jamais pour une version reçue, cf. MathInlineApplier).
            // Écran recréé : la sélection d'avant ; sinon le curseur en fin de note.
            val selection = if (keptSelectionStart >= 0) TextRange(keptSelectionStart.coerceIn(0, visible.length), keptSelectionEnd.coerceIn(0, visible.length))
                else TextRange(visible.length)
            editorValue = TextFieldValue(visible, selection)
            loadedNoteId = n.id
            lastEdited = visible
        } else if (visible != editorValue.text && visible != lastEdited) {
            editorValue = TextFieldValue(visible, TextRange(visible.length.coerceAtMost(editorValue.selection.end).coerceAtLeast(0)))
            lastEdited = visible
        }
    }

    /** Texte de l'éditeur → contenu stocké (références d'images remises en fin de note). */
    fun store(text: String) = viewModel.edit(NoteAttachments.withImages(text, viewModel.currentNote.value?.content.orEmpty()))

    // Taux de change arrivés : on réévalue la note math.
    LaunchedEffect(mode) {
        if (mode != NoteMode.MATH) return@LaunchedEffect
        CurrencyRateService.shared.ratesUpdated.collect {
            val outcome = MathInlineApplier.apply(editorValue.text, editorValue.selection.end, evaluator, respectCaret = false)
            if (outcome.changed) { editorValue = editorValue.copy(text = outcome.text, selection = TextRange(outcome.cursor)); lastEdited = outcome.text; store(outcome.text) }
        }
    }

    fun processInput(newValue: TextFieldValue) {
        var processed = newValue
        val previous = editorValue.text
        if (processed.text != previous) {
            val detected = NoteMode.fromKeyword(be.cobaltfilms.alphanote.model.Note(content = processed.text).detectKeyword())
            if (detected == NoteMode.LIST) {
                EditorDecorations.continueBullet(previous, processed)?.let { processed = it }
            }
            if (detected == NoteMode.MATH) {
                val outcome = MathInlineApplier.apply(
                    processed.text, processed.selection.end, evaluator, respectCaret = true,
                    typed = MathInlineApplier.isInsertion(previous, processed.text)
                )
                if (outcome.changed) processed = processed.copy(text = outcome.text, selection = TextRange(outcome.cursor))
            }
        }
        editorValue = processed
        if (processed.text != previous) { lastEdited = processed.text; store(processed.text) }
    }

    // Passage en arrière-plan (bouton accueil, appli tuée ensuite) : on écrit tout de suite.
    // Rotation, mode sombre (activité recréée) : on écrit seulement, une note vocale continue.
    val lifecycleOwner = androidx.compose.ui.platform.LocalLifecycleOwner.current
    val activity = context.findActivity()
    // Titre en cours de frappe dans la barre du haut : écrit avant de quitter
    // l'écran ou de passer en arrière-plan, pas seulement quand le champ
    // disparaît (trop tard : la liste nettoie déjà les notes vides) (w5-a3).
    val titleDraft = remember { TitleDraft() }
    androidx.compose.runtime.DisposableEffect(lifecycleOwner, activity) {
        val observer = androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_STOP) {
                titleDraft.commit()
                viewModel.close(recreating = activity?.isChangingConfigurations == true)
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    var left by remember { mutableStateOf(false) }
    val leave: () -> Unit = { left = true; titleDraft.commit(); viewModel.close(); onBack() }
    BackHandler { if (showCommand) closeCommand() else leave() }

    // Synchro pendant que la note est ouverte : l'écran suit la version
    // enregistrée. Supprimée sur un autre appareil : retour à la liste, qui le dit.
    LaunchedEffect(noteId) {
        viewModel.followOpenNote(noteId)
        if (!left) leave()
    }

    // Texte brut ou Markdown interprété : choix gardé pour chaque note, sur cet appareil.
    // Une note du coffre l'a aussi, une fois ouverte.
    val hasMarkdownSwitch = note != null && NoteMarkdown.applies(note) && !VaultNotes.showsLockScreen(vaultNote, note, vaultUnlocked)
    val markdownBody = if (hasMarkdownSwitch) NoteMarkdown.body(editorValue.text, vaultNote) else ""
    val interpreted = note != null && markdownBody.isNotBlank() && NoteMarkdown.isInterpreted(note.uuid, settings.markdownNotes)

    val awaitedShelf = pendingShelf?.takeIf { it.noteId == note?.id && note?.shelfName == null }?.name

    Scaffold(
        containerColor = palette.content,
        snackbarHost = {
            BarSnackbarHost(snackbarHostState, viewModel::performBarToastAction)
        },
        bottomBar = {
            Column(modifier = Modifier.imePadding().navigationBarsPadding()) {
                MeetingBanner()
                if (recorder.isRecording) {
                    VoiceRecordingBanner(recorder, onStop = { viewModel.stopVoiceNote() }, onCancel = { viewModel.cancelVoiceNote() })
                }
                if (showCommand) {
                    // Une note a changé : la barre se ferme. Rappel programmé : comme après
                    // « Rappel… », la permission de notifier. ASKING : les choix d'heure s'affichent.
                    val onRouteResult: (NoteViewModel.RouteResult) -> Unit = { result ->
                        if (result == NoteViewModel.RouteResult.PREVIEWING) {
                            showCommand = false
                            commandDraft = ""
                        }
                        if (result == NoteViewModel.RouteResult.APPLIED) {
                            showCommand = false
                            commandDraft = ""
                            val written = viewModel.currentNote.value?.content.orEmpty()
                            if (Reminders.parse(written).isNotEmpty()) checkReminderNotifications()
                        }
                    }
                    CommandField(
                        isRouting = isRouting,
                        // Le micro est pris par la note vocale : pas de dictée en même temps.
                        micBusy = recorder.isRecording || recorder.isStopping || MeetingRecorder.isRecording,
                        // La barre reste ouverte (indicateur visible) pendant la
                        // demande : une formule rédigée par l'IA prend ~10 s. Elle
                        // se ferme si la note a changé ; sinon la demande reste
                        // là, à corriger, et le message dit pourquoi.
                        onSubmit = { viewModel.routeQuestion(it, onRouteResult) },
                        onClose = closeCommand,
                        reminderChoice = reminderChoice,
                        onChooseReminderTime = { at -> reminderChoice?.let { viewModel.chooseReminderTime(at, it.id, onRouteResult) } },
                        onDismissReminderChoice = viewModel::dismissReminderChoice,
                        initialDraft = commandDraft
                    )
                }
            }
        }
    ) { padding ->
        Column(modifier = Modifier.fillMaxSize().padding(padding)) {
            Row(
                modifier = Modifier.fillMaxWidth().background(palette.window).padding(start = 4.dp, end = 8.dp, top = 2.dp, bottom = 2.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                IconButton(onClick = leave) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Retour", tint = palette.secondary) }
                if (note?.isPinned == true) Icon(Icons.Default.PushPin, contentDescription = null, tint = palette.accent2, modifier = Modifier.size(11.dp))
                // Titre modifiable sur place ; vide = titre automatique (première ligne).
                if (note != null) NoteTitleField(note, onRename = { viewModel.rename(note, it) }, draftHolder = titleDraft, modifier = Modifier.weight(1f))
                else Spacer(Modifier.weight(1f))
                // Note sécurisée fermée, ou chiffrée avec un autre mot de passe
                // maître : écran du coffre, ni IA, ni partage, ni copie.
                val locked = note != null && VaultNotes.showsLockScreen(vaultNote, note, vaultUnlocked)
                if (note != null) {
                    if (!vaultNote) IconButton(onClick = { showCommand = true }) { Icon(Icons.Default.AutoAwesome, contentDescription = "Demande à l'IA", tint = palette.accent) }
                    // Note vocale : pas dans une note sécurisée (l'audio ne serait pas chiffré).
                    // Une réunion aussi, dans une note de texte simple.
                    if (!vaultNote && mode != NoteMode.TIMER && !recorder.isRecording && !MeetingRecorder.isActive) Box {
                        val meetingAllowed = mode == NoteMode.PLAIN
                        IconButton(onClick = { if (meetingAllowed) recordMenu = true else startVoiceNote() }) {
                            Icon(Icons.Default.Mic, contentDescription = if (meetingAllowed) "Enregistrer : note vocale ou réunion" else "Note vocale : enregistrer et transcrire", tint = palette.accent)
                        }
                        DropdownMenu(expanded = recordMenu, onDismissRequest = { recordMenu = false }) {
                            DropdownMenuItem(text = { Text("Note vocale") }, leadingIcon = { Icon(Icons.Default.Mic, null, tint = palette.accent) }, onClick = { recordMenu = false; startVoiceNote() })
                            DropdownMenuItem(text = { Text("Réunion") }, leadingIcon = { Icon(Icons.Default.Groups, null, tint = palette.accent) }, onClick = { recordMenu = false; startMeeting() })
                        }
                    }
                    if (vaultNote && vaultUnlocked) IconButton(onClick = { VaultKeyring.lockNow() }) { Icon(Icons.Default.Lock, contentDescription = "Verrouiller le coffre", tint = palette.mode(NoteMode.VAULT)) }
                    if (!locked) IconButton(onClick = { shareNote(context, note, note.content) }) { Icon(Icons.Default.Share, contentDescription = "Partager la note", tint = palette.accent) }
                    ModeChip(mode = mode, onSelect = { viewModel.setMode(it) })
                    Box {
                        IconButton(onClick = { menu = true }) { Icon(Icons.Default.MoreHoriz, contentDescription = "Actions", tint = palette.secondary) }
                        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                            if (!vaultNote) DropdownMenuItem(text = { Text("Rappel…") }, leadingIcon = { Icon(Icons.Default.Notifications, null, tint = palette.accent) }, onClick = { menu = false; showReminder = true })
                            if (!vaultNote) DropdownMenuItem(text = { Text("Demande en langage naturel…") }, leadingIcon = { Icon(Icons.Default.AutoAwesome, null, tint = palette.accent) }, onClick = { menu = false; showCommand = true })
                            if (!vaultNote && mode != NoteMode.TIMER) DropdownMenuItem(
                                text = { Text("Ajouter une image") },
                                leadingIcon = { Icon(Icons.Default.AddPhotoAlternate, null, tint = palette.accent) },
                                onClick = { menu = false; pickImage.launch(PickVisualMediaRequest(PickVisualMedia.ImageOnly)) }
                            )
                            DropdownMenuItem(text = { Text("Ranger dans un rayon…") }, leadingIcon = { Icon(Icons.Default.Label, null, tint = palette.accent) }, onClick = { menu = false; showTheme = true })
                            DropdownMenuItem(text = { Text(if (note.isPinned) "Désépingler" else "Épingler") }, onClick = { menu = false; viewModel.togglePin(note) })
                            DropdownMenuItem(text = { Text("Renommer…") }, onClick = { menu = false; renaming = true })
                            DropdownMenuItem(text = { Text("Dupliquer") }, onClick = { menu = false; viewModel.duplicate(note) })
                            if (!locked) DropdownMenuItem(text = { Text("Copier le contenu") }, onClick = { menu = false; clipboard.setText(AnnotatedString(editorValue.text)); viewModel.showToast("Contenu copié") })
                            DropdownMenuItem(text = { Text(if (note.archived) "Désarchiver" else "Archiver") }, onClick = { menu = false; if (note.archived) viewModel.unarchive(note) else { viewModel.archive(note); leave() } })
                            DropdownMenuItem(text = { Text("Supprimer", color = palette.danger) }, onClick = { menu = false; if (viewModel.deletesWithoutConfirmation(note) || !settings.confirmDelete) { viewModel.delete(note); leave() } else confirmDelete = true })
                        }
                    }
                }
            }

            if (note == null) return@Column

            // Le rayon sous le titre : on voit où est la note, on touche pour la ranger.
            Row(
                modifier = Modifier.fillMaxWidth().background(palette.window).padding(start = 16.dp, end = 12.dp, bottom = 6.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                val chosen = note.shelfName ?: awaitedShelf
                ShelfTag(chosen, themes[note.uuid].takeIf { chosen == null }, onClick = { showTheme = true })
                if (awaitedShelf != null) Text("Elle ira dans $awaitedShelf dès la première frappe.", color = palette.secondary, fontSize = 11.sp, modifier = Modifier.weight(1f))
                else Spacer(Modifier.weight(1f))
                if (hasMarkdownSwitch) MarkdownSwitch(interpreted, enabled = markdownBody.isNotBlank(), onChange = { viewModel.setMarkdownInterpreted(note.uuid, it) })
            }

            if (VaultNotes.showsLockScreen(vaultNote, note, vaultUnlocked)) {
                VaultLockScreen(
                    title = note.effectiveTitle, sealedContents = viewModel::sealedVaultContents, onNotice = viewModel::showToast,
                    // Coffre ouvert : « autre mot de passe maître » seulement une fois l'enveloppe essayée.
                    unopenable = note.content == unopenableEnvelope
                )
            } else if (mode == NoteMode.TIMER) {
                val (defaultMode, seconds) = TimerRegistry.parameters(note.content)
                val session = remember(note.uuid) { TimerRegistry.shared.session(note.uuid, defaultMode, seconds) }
                // Réglage changé dans la note (synchro, autre appareil) : un minuteur à l'arrêt le reprend.
                val repeatDays = TimerRegistry.alarmRepeatDays(note.content)
                LaunchedEffect(session, defaultMode, seconds, repeatDays) { session.adoptNoteSetting(defaultMode, seconds, repeatDays) }
                TimerNoteView(
                    session = session, title = displayTitle(note), modifier = Modifier.fillMaxSize(),
                    // Mode ou durée changés : la note garde le réglage (aperçu de la liste, synchro).
                    onSettingsChange = { timerMode, seconds ->
                        val content = TimerRegistry.contentWithTimerLine(note.content, timerMode, seconds)
                        if (content != note.content) viewModel.edit(content)
                    }
                )
            } else {
                Column(modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
                    // Les images restent en clair sur l'appareil : pas dans le coffre.
                    val images = if (vaultNote) emptyList() else NoteAttachments.imageNames(note.content)
                    val recordings = if (vaultNote) emptyList() else NoteAttachments.audioNames(note.content)
                    val meetingNames = if (vaultNote) emptyList() else NoteAttachments.transcriptNames(note.content)
                    val attachmentsRevision by NoteAttachments.revision.collectAsState()
                    val meetings by produceState(emptyMap<String, MeetingTranscript?>(), note.uuid, meetingNames, attachmentsRevision) {
                        value = withContext(Dispatchers.IO) {
                            meetingNames.associateWith { MeetingTranscript.load(NoteAttachments.root(context), note.uuid, it) }
                        }
                    }
                    if (interpreted) MarkdownNoteView(
                        markdownBody, settings.fontSize,
                        onToggle = { line -> NoteMarkdown.toggledTask(editorValue.text, line)?.let { processInput(editorValue.copy(text = it)) } }
                    ) else NoteEditor(
                        value = editorValue, onValueChange = ::processInput,
                        mode = mode, fontSize = settings.fontSize, checkTrigger = settings.listCheckTrigger,
                        focusRequester = focusRequester,
                        bottomPadding = if (images.isEmpty() && recordings.isEmpty() && meetingNames.isEmpty()) 120.dp else 8.dp
                    )
                    if (meetingNames.isNotEmpty()) {
                        MeetingStrip(
                            meetings, onReport = viewModel::openMeetingReport,
                            onCopy = { text -> clipboard.setText(AnnotatedString(text)); viewModel.showToast("Transcription copiée.") },
                            onRename = viewModel::renameVoice, onDelete = viewModel::removeImage
                        )
                    }
                    if (recordings.isNotEmpty()) {
                        VoiceNoteStrip(noteUuid = note.uuid, names = recordings, player = viewModel.voicePlayer, onDelete = viewModel::removeVoiceNote,
                            meetings = meetings.values.mapNotNull { it?.audio }.toSet())
                    }
                    if (images.isNotEmpty()) {
                        NoteImageStrip(noteUuid = note.uuid, names = images, onRemove = viewModel::removeImage)
                    }
                    if (images.isNotEmpty() || recordings.isNotEmpty() || meetingNames.isNotEmpty()) Spacer(Modifier.height(120.dp))
                }
                LaunchedEffect(note.id) { if (note.content.isBlank()) runCatching { focusRequester.requestFocus() } }
            }
        }
    }

    if (showReminder && note != null) {
        ReminderDialog(
            onDismiss = { showReminder = false },
            onConfirm = { at, kinds ->
                viewModel.addReminder(at, kinds)
                showReminder = false
                checkReminderNotifications()
            }
        )
    }

    if (showTheme && note != null) {
        val chosen = note.shelfName ?: awaitedShelf
        ShelfDialog(
            chosen = chosen, proposed = themes[note.uuid].takeIf { chosen == null },
            shelves = remember(themes) { NoteThemes.distinctNames(themes.values) },
            onPick = { viewModel.fileNote(note, it); showTheme = false },
            onDismiss = { showTheme = false }
        )
    }

    if (renaming && note != null) RenameDialog(note, onDismiss = { renaming = false }, onRename = { viewModel.rename(note, it); renaming = false })

    if (confirmDelete && note != null) {
        AlertDialog(
            onDismissRequest = { confirmDelete = false },
            title = { Text("Supprimer cette note ?") },
            text = {
                Text(viewModel.recordingLostWith(note)?.let { "« ${displayTitle(note)} » sera supprimée, et $it." }
                     ?: "« ${displayTitle(note)} » sera supprimée.")
            },
            confirmButton = { TextButton(onClick = { confirmDelete = false; viewModel.delete(note); leave() }) { Text("Supprimer", color = palette.danger) } },
            dismissButton = { TextButton(onClick = { confirmDelete = false }) { Text("Annuler") } }
        )
    }
}

/**
 * Partage la note : texte (titre et contenu sans les lignes d'images) et, s'il y en a,
 * les images jointes. La fiche de partage d'Android propose toutes les apps.
 */
private fun shareNote(context: android.content.Context, note: Note, content: String) {
    val text = listOf(displayTitle(note), NoteAttachments.textWithoutImages(content)).filter { it.isNotBlank() }.joinToString("\n\n")
    val uris = NoteAttachments.imageNames(content)
        .mapNotNull { NoteAttachments.file(context, note.uuid, it) }
        .filter { it.exists() }
        .map { FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", it) }
    val intent = if (uris.isEmpty()) {
        Intent(Intent.ACTION_SEND).apply { type = "text/plain"; putExtra(Intent.EXTRA_TEXT, text) }
    } else {
        val clip = ClipData.newUri(context.contentResolver, "AlphaNote", uris.first())
        uris.drop(1).forEach { clip.addItem(ClipData.Item(it)) }
        Intent(Intent.ACTION_SEND_MULTIPLE).apply {
            type = "image/*"
            putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris))
            putExtra(Intent.EXTRA_TEXT, text)
            this.clipData = clip
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
    }
    context.startActivity(Intent.createChooser(intent, "Partager la note"))
}

/** Écrit le titre en cours de frappe du [NoteTitleField] affiché (rien s'il n'y en a pas). */
private class TitleDraft {
    var commit: () -> Unit = {}
}

@Composable
private fun NoteTitleField(note: Note, onRename: (String) -> Unit, draftHolder: TitleDraft, modifier: Modifier = Modifier) {
    val palette = LocalAlphaPalette.current
    var draft by remember(note.id) { mutableStateOf(note.title) }
    var focused by remember { mutableStateOf(false) }
    LaunchedEffect(note.title) { if (!focused) draft = note.title }
    val shown by androidx.compose.runtime.rememberUpdatedState(note)
    val rename by androidx.compose.runtime.rememberUpdatedState(onRename)
    /** Dernier titre envoyé : la perte du focus puis la sortie de l'écran ne renomment pas deux fois. */
    var sent by remember(note.id) { mutableStateOf<String?>(null) }
    val commit = {
        val title = draft.trim()
        if (title != shown.title && title != sent) { sent = title; rename(title) }
    }
    // Retour (bouton ou geste) ou arrière-plan, le champ encore actif : l'écran
    // écrit le titre tapé avant de partir (draftHolder), comme sur Mac et iOS ;
    // la perte du focus n'est pas garantie quand le champ quitte l'écran. La
    // sortie de composition reste un filet (w5-a3). Le titre est relu à
    // l'appel (états), une seule mise en place par note suffit.
    androidx.compose.runtime.DisposableEffect(note.id, draftHolder) {
        draftHolder.commit = commit
        onDispose {
            commit()
            if (draftHolder.commit === commit) draftHolder.commit = {}
        }
    }
    val style = TextStyle(fontSize = 14.sp, fontWeight = FontWeight.Medium, color = palette.text)
    androidx.compose.foundation.text.BasicTextField(
        value = draft, onValueChange = { draft = it }, singleLine = true, textStyle = style,
        cursorBrush = androidx.compose.ui.graphics.SolidColor(palette.accent),
        keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(imeAction = androidx.compose.ui.text.input.ImeAction.Done),
        keyboardActions = androidx.compose.foundation.text.KeyboardActions(onDone = { commit() }),
        modifier = modifier.onFocusChanged { state -> if (focused && !state.isFocused) commit(); focused = state.isFocused },
        decorationBox = { inner ->
            if (draft.isEmpty()) Text(displayTitle(note), style = style.copy(color = palette.secondary), maxLines = 1, overflow = TextOverflow.Ellipsis)
            inner()
        }
    )
}
