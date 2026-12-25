package be.cobaltfilms.alphanote.ui.components

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.unit.sp
import be.cobaltfilms.alphanote.ai.WritingFeature
import be.cobaltfilms.alphanote.ai.WritingPreview
import be.cobaltfilms.alphanote.ui.theme.LocalAlphaPalette

/**
 * Aperçu d'une rédaction demandée à la barre (décision 11) : le moteur, le
 * texte rendu, et les choix. Rien n'est écrit sans « Remplacer la note » ou
 * « Insérer en dessous » ; Annuler ou retour pendant la rédaction l'arrête.
 * Comme WritingPreviewView (Mac, iPhone).
 */
@Composable
fun WritingPreviewDialog(
    preview: WritingPreview,
    onReplace: () -> Unit,
    onInsertBelow: () -> Unit,
    onCopy: (String) -> Unit,
    onCancel: () -> Unit
) {
    val palette = LocalAlphaPalette.current
    val ready = preview.state as? WritingPreview.State.Ready
    AlertDialog(
        onDismissRequest = onCancel,
        // Un résultat prêt ne se perd pas d'un appui à côté ; retour l'annule toujours.
        properties = DialogProperties(dismissOnClickOutside = ready == null),
        title = { Text(preview.request.label) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text("Note : ${preview.noteTitle.ifBlank { "sans titre" }}", color = palette.secondary, fontSize = 13.sp)
                Text("Moteur : " + (ready?.result?.engineLabel ?: WritingFeature.ENGINE_LABEL), color = palette.secondary, fontSize = 13.sp)
                when (val state = preview.state) {
                    WritingPreview.State.Generating -> Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                        CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                        Text("Rédaction en cours…")
                    }
                    is WritingPreview.State.Failed -> Text("${state.message} La note n'est pas modifiée.", color = palette.danger)
                    is WritingPreview.State.Ready -> SelectionContainer {
                        Text(state.result.text, modifier = Modifier.fillMaxWidth().heightIn(max = 360.dp).verticalScroll(rememberScrollState()))
                    }
                }
                if (ready != null) Text("Texte rédigé par l'IA : à relire.", color = palette.secondary, fontSize = 12.sp)
                preview.notice?.let { Text(it, color = palette.danger, fontSize = 13.sp) }
            }
        },
        confirmButton = {
            if (ready != null) Column(horizontalAlignment = Alignment.End) {
                TextButton(onClick = onReplace, enabled = !preview.applying) { Text("Remplacer la note") }
                TextButton(onClick = onInsertBelow, enabled = !preview.applying) { Text("Insérer en dessous") }
                TextButton(onClick = { onCopy(ready.result.text) }) { Text("Copier") }
            }
        },
        dismissButton = {
            TextButton(onClick = onCancel) { Text(if (preview.state is WritingPreview.State.Failed) "Fermer" else "Annuler") }
        }
    )
}
