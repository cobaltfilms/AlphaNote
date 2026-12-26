package be.cobaltfilms.alphanote.ui.components

import android.os.SystemClock
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Groups
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Divider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import be.cobaltfilms.alphanote.ai.KeywordIntentRouter
import be.cobaltfilms.alphanote.meetings.MeetingReportFlow
import be.cobaltfilms.alphanote.meetings.MeetingReportPreview
import be.cobaltfilms.alphanote.meetings.MeetingRules
import be.cobaltfilms.alphanote.meetings.MeetingTranscript
import be.cobaltfilms.alphanote.services.MeetingRecorder
import be.cobaltfilms.alphanote.ui.theme.LocalAlphaPalette
import kotlinx.coroutines.delay

/** Bandeau d'une réunion, dans la liste comme dans une note : elle continue quand on change d'écran. */
@Composable
fun MeetingBanner(modifier: Modifier = Modifier) {
    if (!MeetingRecorder.isActive) return
    val palette = LocalAlphaPalette.current
    Column(modifier = Modifier.fillMaxWidth().background(palette.field).then(modifier)) {
        Divider(color = palette.line)
        val startedAt = MeetingRecorder.startedAt
        if (startedAt != null) MeetingProgress(startedAt)
        else Row(modifier = Modifier.padding(14.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
            Text("Réunion terminée : l'audio se prépare…", color = palette.secondary, fontSize = 13.sp)
        }
    }
}

@Composable
private fun MeetingProgress(startedAt: Long) {
    val palette = LocalAlphaPalette.current
    var now by remember { mutableLongStateOf(SystemClock.elapsedRealtime()) }
    LaunchedEffect(startedAt) { while (true) { now = SystemClock.elapsedRealtime(); delay(500) } }
    Row(
        modifier = Modifier.fillMaxWidth().padding(start = 14.dp, end = 8.dp, top = 4.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Icon(Icons.Default.Groups, contentDescription = null, tint = palette.danger, modifier = Modifier.size(18.dp))
        Text(MeetingTranscript.clock((now - startedAt).coerceAtLeast(0) / 1000.0), color = palette.text, style = TextStyle(fontSize = 14.sp, fontWeight = FontWeight.SemiBold))
        Text("Réunion en cours", color = palette.secondary, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
        TextButton(onClick = { MeetingRecorder.stop() }) {
            Icon(Icons.Default.Stop, contentDescription = null, tint = palette.danger, modifier = Modifier.size(16.dp))
            Text("Terminer", color = palette.danger, style = TextStyle(fontSize = 13.sp, fontWeight = FontWeight.SemiBold))
        }
    }
    Text(
        // La fin du texte reste visible : c'est elle qui avance.
        MeetingRecorder.transcriptionIssue ?: MeetingRecorder.transcript.takeLast(160).ifEmpty { "Tu peux éteindre l'écran ou changer d'app : l'enregistrement continue." },
        color = palette.secondary, fontSize = 13.sp, maxLines = 3, overflow = TextOverflow.Ellipsis,
        modifier = Modifier.fillMaxWidth().padding(start = 14.dp, end = 14.dp, bottom = 10.dp)
    )
}

/**
 * Les réunions d'une note : « Transcription » et « Compte rendu » pour chacune.
 * [transcripts] : nom du fichier → contenu, null s'il n'est pas encore arrivé
 * par la synchro (ou illisible).
 */
@Composable
fun MeetingStrip(
    transcripts: Map<String, MeetingTranscript?>,
    onReport: (MeetingTranscript) -> Unit, onCopy: (String) -> Unit,
    onRename: (name: String, voice: Int, newName: String) -> Unit, onDelete: (String) -> Unit
) {
    val palette = LocalAlphaPalette.current
    var shown by rememberSaveable { mutableStateOf<String?>(null) }
    var pendingDelete by remember { mutableStateOf<String?>(null) }
    Column(modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        transcripts.forEach { (name, transcript) ->
            Column(modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(palette.field).padding(start = 14.dp, end = 2.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        transcript?.let { "${MeetingRules.title(it.startedAt)} · ${MeetingTranscript.clock(it.duration)}" } ?: "Transcription pas encore arrivée sur cet appareil",
                        color = if (transcript == null) palette.secondary else palette.text,
                        style = TextStyle(fontSize = 14.sp, fontWeight = FontWeight.Medium), modifier = Modifier.weight(1f)
                    )
                    IconButton(onClick = { pendingDelete = name }) {
                        Icon(Icons.Default.Delete, contentDescription = "Supprimer la transcription", tint = palette.secondary, modifier = Modifier.size(18.dp))
                    }
                }
                if (transcript != null) Row {
                    TextButton(onClick = { shown = transcript.audio }) { Text("Transcription") }
                    TextButton(onClick = { onReport(transcript) }) { Text("Compte rendu") }
                }
            }
        }
    }
    // Une voix renommée change le nom du fichier : on suit l'enregistrement, qui ne change pas.
    shown?.let { audio -> transcripts.entries.firstOrNull { it.value?.audio == audio } }?.let { (name, transcript) ->
        if (transcript != null) MeetingTranscriptDialog(transcript, onCopy, onRename = { voice, newName -> onRename(name, voice, newName) }, onClose = { shown = null })
    }
    pendingDelete?.let { name ->
        AlertDialog(
            onDismissRequest = { pendingDelete = null },
            title = { Text("Supprimer cette transcription ?") },
            text = { Text("L'enregistrement audio et le texte de la note restent.") },
            confirmButton = { TextButton(onClick = { pendingDelete = null; onDelete(name) }) { Text("Supprimer", color = palette.danger) } },
            dismissButton = { TextButton(onClick = { pendingDelete = null }) { Text("Annuler") } }
        )
    }
}

/** La transcription en plein écran : horodatée, avec recherche (sans accents ni majuscules) et copie. */
@Composable
private fun MeetingTranscriptDialog(transcript: MeetingTranscript, onCopy: (String) -> Unit, onRename: (Int, String) -> Unit, onClose: () -> Unit) {
    val palette = LocalAlphaPalette.current
    var query by rememberSaveable { mutableStateOf("") }
    var naming by rememberSaveable { mutableStateOf<Int?>(null) }
    val folded = remember(transcript) { transcript.paragraphs.map { it to KeywordIntentRouter.normalized(it.text) } }
    val found = remember(folded, query) {
        val wanted = KeywordIntentRouter.normalized(query.trim())
        folded.filter { wanted in it.second }.map { it.first }
    }
    naming?.let { voice ->
        VoiceNameDialog(voice, transcript.voices[voice.toString()].orEmpty(), onSave = { onRename(voice, it) }, onClose = { naming = null })
    }
    Dialog(onDismissRequest = onClose, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(modifier = Modifier.fillMaxSize().background(palette.content).systemBarsPadding()) {
            Row(modifier = Modifier.padding(start = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("Transcription", color = palette.text, style = TextStyle(fontSize = 18.sp, fontWeight = FontWeight.SemiBold), modifier = Modifier.weight(1f))
                IconButton(onClick = { onCopy(transcript.plainText) }) { Icon(Icons.Default.ContentCopy, contentDescription = "Copier la transcription", tint = palette.accent) }
                IconButton(onClick = onClose) { Icon(Icons.Default.Close, contentDescription = "Fermer", tint = palette.secondary) }
            }
            OutlinedTextField(
                value = query, onValueChange = { query = it }, singleLine = true,
                label = { Text("Rechercher") }, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp)
            )
            if (found.isEmpty()) Text("Aucun passage trouvé.", color = palette.secondary, modifier = Modifier.padding(16.dp))
            SelectionContainer {
                LazyColumn(modifier = Modifier.fillMaxSize().padding(horizontal = 16.dp)) {
                    items(found) { paragraph ->
                        Column(modifier = Modifier.padding(vertical = 8.dp)) {
                            val voice = paragraph.voice
                            Text(
                                MeetingTranscript.clock(paragraph.start) + transcript.label(paragraph)?.let { " · $it" }.orEmpty() + if (voice != null) "  ✎" else "",
                                color = palette.accent, fontSize = 12.sp,
                                modifier = if (voice == null) Modifier else Modifier.clickable(onClickLabel = "Donner un nom à cette voix") { naming = voice }
                            )
                            Text(paragraph.text, color = palette.text, fontSize = 15.sp)
                        }
                    }
                }
            }
        }
    }
}

/** Le nom d'une voix, partout dans cette transcription ; vide : « Voix 2 » revient. */
@Composable
private fun VoiceNameDialog(voice: Int, known: String, onSave: (String) -> Unit, onClose: () -> Unit) {
    var name by rememberSaveable { mutableStateOf(known) }
    AlertDialog(
        onDismissRequest = onClose,
        title = { Text("Qui est la voix $voice ?") },
        text = { OutlinedTextField(value = name, onValueChange = { name = it }, singleLine = true, label = { Text("Prénom") }) },
        confirmButton = { TextButton(onClick = { onSave(name); onClose() }) { Text("Enregistrer") } },
        dismissButton = { TextButton(onClick = onClose) { Text("Annuler") } }
    )
}

/**
 * Compte rendu : dit d'abord où part la transcription, puis montre le texte et
 * ce qu'il faut vérifier. Rien n'est écrit sans « Ajouter à la note ».
 * [server] : adresse du serveur JEV, null s'il n'y en a pas.
 */
@Composable
fun MeetingReportDialog(
    preview: MeetingReportPreview, server: String?,
    onSend: () -> Unit, onAdd: () -> Unit, onCopy: (String) -> Unit, onClose: () -> Unit
) {
    val palette = LocalAlphaPalette.current
    val state = preview.state
    val result = (state as? MeetingReportPreview.State.Ready)?.result
    if (state is MeetingReportPreview.State.Writing) {
        // Quelques minutes pour une longue réunion : écran éteint, Android couperait le réseau de l'app.
        val view = LocalView.current
        DisposableEffect(view) { view.keepScreenOn = true; onDispose { view.keepScreenOn = false } }
    }
    AlertDialog(
        onDismissRequest = onClose,
        // Une rédaction en cours ou prête ne se perd pas d'un appui à côté ; retour l'annule toujours.
        properties = DialogProperties(dismissOnClickOutside = state is MeetingReportPreview.State.Asking || state is MeetingReportPreview.State.Failed),
        title = { Text("Compte rendu") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                when (state) {
                    MeetingReportPreview.State.Asking -> Text(
                        if (server == null) MeetingReportFlow.NO_SERVER
                        else "Toute la transcription de cette réunion sera envoyée au serveur JEV ($server), avec les lignes de ta note qui en parlent. L'audio reste ici. Tu verras le compte rendu avant de l'ajouter."
                    )
                    is MeetingReportPreview.State.Writing -> Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                        Text(if (state.done < state.total) "Lecture, partie ${state.done + 1} sur ${state.total}…" else "Mise en forme…")
                    }
                    is MeetingReportPreview.State.Failed -> Text("${state.message} La note n'est pas modifiée.", color = palette.danger)
                    is MeetingReportPreview.State.Ready -> {
                        Column(
                            modifier = Modifier.fillMaxWidth().heightIn(max = 360.dp).verticalScroll(rememberScrollState()),
                            verticalArrangement = Arrangement.spacedBy(10.dp)
                        ) {
                            state.result.warnings.forEach { Text(it, color = palette.danger, fontSize = 13.sp) }
                            SelectionContainer { Text(state.result.text) }
                        }
                        Text("Texte rédigé par l'IA : à relire.", color = palette.secondary, fontSize = 12.sp)
                    }
                }
                preview.notice?.let { Text(it, color = palette.danger, fontSize = 13.sp) }
            }
        },
        confirmButton = {
            if (state is MeetingReportPreview.State.Asking && server != null) TextButton(onClick = onSend) { Text("Envoyer au serveur JEV") }
            if (result != null) Column(horizontalAlignment = Alignment.End) {
                TextButton(onClick = onAdd) { Text("Ajouter à la note") }
                TextButton(onClick = { onCopy(result.text) }) { Text("Copier") }
            }
        },
        dismissButton = {
            TextButton(onClick = onClose) { Text(if (state is MeetingReportPreview.State.Failed || (state is MeetingReportPreview.State.Asking && server == null)) "Fermer" else "Annuler") }
        }
    )
}
