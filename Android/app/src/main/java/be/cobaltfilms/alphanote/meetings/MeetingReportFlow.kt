package be.cobaltfilms.alphanote.meetings

import be.cobaltfilms.alphanote.ai.JEVConfig
import be.cobaltfilms.alphanote.ai.JEVOutcome
import be.cobaltfilms.alphanote.ai.JEVTransport
import be.cobaltfilms.alphanote.ai.OkHttpJEVTransport
import be.cobaltfilms.alphanote.ai.WritingFeature
import be.cobaltfilms.alphanote.model.Note
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/** Le compte rendu demandé pour une transcription, montré avant toute écriture. En mémoire seulement. */
data class MeetingReportPreview(
    val id: Long, val noteId: Long, val noteUuid: String, val transcript: MeetingTranscript, val state: State,
    /** Pourquoi « Ajouter à la note » n'a rien écrit, l'aperçu restant ouvert. */
    val notice: String? = null
) {
    sealed interface State {
        /** Rien n'est parti : l'aperçu dit où ira la transcription. */
        data object Asking : State
        data class Writing(val done: Int, val total: Int) : State
        data class Ready(val result: MeetingReportWriter.Result) : State
        data class Failed(val message: String) : State
    }
}

/** Le compte rendu, de la demande à l'écriture, hors de NoteViewModel pour être testé (comme WritingBarFlow). */
class MeetingReportFlow {
    private val _preview = MutableStateFlow<MeetingReportPreview?>(null)
    val preview: StateFlow<MeetingReportPreview?> = _preview.asStateFlow()
    private var ids = 0L

    fun open(note: Note, transcript: MeetingTranscript) {
        _preview.value = MeetingReportPreview(++ids, note.id, note.uuid, transcript, MeetingReportPreview.State.Asking)
    }

    /** Annuler, retour : une réponse tardive n'est ni montrée ni écrite. */
    fun close() { _preview.value = null }

    private fun show(id: Long, state: MeetingReportPreview.State) = _preview.update { if (it?.id == id) it.copy(state = state) else it }

    /** « Envoyer au serveur JEV ». [content] : le texte de la note maintenant. */
    suspend fun send(content: String, config: JEVConfig, transport: JEVTransport = OkHttpJEVTransport) {
        val opened = _preview.value?.takeIf { it.state is MeetingReportPreview.State.Asking } ?: return
        show(opened.id, MeetingReportPreview.State.Writing(0, 1))
        val outcome = MeetingReportWriter(config, transport).write(typedNotes(content), opened.transcript.plainText) { done, total ->
            show(opened.id, MeetingReportPreview.State.Writing(done, total))
        }
        show(opened.id, when (outcome) {
            is JEVOutcome.Ok -> MeetingReportPreview.State.Ready(outcome.value)
            is JEVOutcome.Erreur -> MeetingReportPreview.State.Failed(outcome.message)
        })
    }

    /** « Ajouter à la note » : le texte montré, sous celui de la note. [write] rend faux si la note le refuse ([added]). */
    suspend fun add(write: suspend (noteId: Long, change: (Note) -> String?) -> Boolean): Boolean {
        val shown = _preview.value ?: return false
        val text = (shown.state as? MeetingReportPreview.State.Ready)?.result?.text ?: return false
        // Fermé tout de suite : un double appui n'écrit qu'une fois.
        _preview.value = null
        if (write(shown.noteId) { note -> if (note.uuid == shown.noteUuid) added(note, text) else null }) return true
        _preview.update { it ?: shown.copy(notice = REFUSED) }
        return false
    }

    companion object {
        const val REFUSED = "La note n'est plus une note de texte (ou a été supprimée) : rien n'est écrit. « Copier » reste possible."
        const val NO_SERVER = "Le compte rendu demande un serveur JEV : active l'IA et indique son adresse dans Réglages › IA."

        /** Le texte tapé par l'utilisateur, sans rappels, thèmes ni pièces jointes, ni un compte rendu déjà ajouté. */
        fun typedNotes(content: String): String =
            WritingFeature.parts(content.split("\n").takeWhile { it.trimEnd() != MeetingReport.TITLE }.joinToString("\n"), "").text

        /** Le texte de la note, puis le compte rendu ; null : plus une note de texte simple. */
        fun added(note: Note, report: String): String? =
            if (note.isDeleted || MeetingRules.refusal(note, vault = false) != null) null else WritingFeature.inserted(note.content, report)
    }
}
