package be.cobaltfilms.alphanote.services

import be.cobaltfilms.alphanote.domain.NoteAttachments
import be.cobaltfilms.alphanote.model.Note

/**
 * Règles des notes vocales, sans Android (testées sur la JVM) : mêmes règles
 * et mêmes textes que `VoiceNoteRecorder.swift` et `NoteStore.voiceNoteMessage`
 * (macOS/iOS). Un enregistrement n'est jamais jeté sans le dire.
 */
object VoiceNoteRules {
    /** Ce qu'est devenu un enregistrement terminé. */
    enum class Outcome {
        /** Ajouté à sa note. */
        ADDED,
        /** Sa note avait été supprimée sur un autre appareil : elle revit avec lui. */
        REVIVED,
        /** Comme REVIVED, mais la suppression reçue a emporté le fichier audio : seule la transcription est gardée. */
        REVIVED_AUDIO_LOST,
        /** Sa note a été supprimée ici : l'enregistrement n'est pas gardé. */
        NOTE_DELETED,
        /** Sa note est passée au coffre : l'audio n'y serait pas chiffré, il n'est pas gardé. */
        VAULT
    }

    /** Longue pause : la transcription continue d'essayer, et le bandeau le dit. */
    const val SILENCE = "Transcription en pause, rien d'entendu : l'audio continue d'être enregistré."

    /** Sessions vides d'affilée avant de le dire (et d'espacer les relances). */
    const val EMPTY_SESSIONS_BEFORE_NOTICE = 8

    /**
     * Pourquoi un nouvel enregistrement ne peut pas démarrer, ou null. Pendant
     * l'arrêt du précédent (fin du fichier et de la transcription), il attend :
     * sinon le précédent était jeté ou rangé sous le nom du suivant.
     */
    fun startRefusal(isRecording: Boolean, isStopping: Boolean): String? = when {
        isStopping -> "L'enregistrement précédent se termine : réessaie dans un instant."
        isRecording -> "Un enregistrement est déjà en cours."
        else -> null
    }

    /**
     * Pause avant de relancer la transcription après une session finie, en
     * millisecondes : aucune après de la parole ; 400 ms après une session vide
     * (silence), puis de plus en plus espacé, 5 s au plus, sans jamais
     * abandonner tant que l'enregistrement dure (une longue pause arrêtait la
     * transcription pour tout le reste).
     */
    fun restartDelayMs(emptySessionsInARow: Int): Long = when {
        emptySessionsInARow <= 0 -> 0L
        emptySessionsInARow < EMPTY_SESSIONS_BEFORE_NOTICE -> 400L
        else -> minOf(5_000L, 400L shl (emptySessionsInARow - EMPTY_SESSIONS_BEFORE_NOTICE + 1).coerceAtMost(8))
    }

    /**
     * Ce que devient un enregistrement terminé, d'après la ligne de sa note
     * (null : effacée de la base). Supprimée sur un autre appareil pendant
     * l'enregistrement, la note revit avec lui, comme une frappe la fait
     * revivre ; supprimée ici, c'était voulu.
     *
     * @param waitingVault la note attend le coffre (texte au coffre pas encore chiffré)
     * @param deviceId cet appareil
     * @param audioKept le fichier audio est encore là (la suppression reçue a pu emporter le dossier de la note)
     * @param transcript la transcription : sans elle ni audio, rien à faire revivre
     */
    fun outcome(row: Note?, waitingVault: Boolean, deviceId: String, audioKept: Boolean = true, transcript: String = ""): Outcome = when {
        row == null -> Outcome.NOTE_DELETED
        row.isDeleted -> when {
            row.isVault || row.lastModifiedByDeviceId == deviceId -> Outcome.NOTE_DELETED
            audioKept -> Outcome.REVIVED
            be.cobaltfilms.alphanote.domain.ExternalText.transcript(transcript).isNotEmpty() -> Outcome.REVIVED_AUDIO_LOST
            else -> Outcome.NOTE_DELETED
        }
        waitingVault || row.isVault -> Outcome.VAULT
        else -> Outcome.ADDED
    }

    /** Le texte de la note avec l'enregistrement : sans référence à un audio perdu. */
    fun content(outcome: Outcome, content: String, audioName: String, transcript: String): String {
        val added = NoteAttachments.addingVoiceNote(content, audioName, transcript)
        return if (outcome == Outcome.REVIVED_AUDIO_LOST) NoteAttachments.removingReference(audioName, added) else added
    }

    /** Le message de fin : ce qui a été gardé, et pourquoi le texte manque. */
    fun message(outcome: Outcome, transcript: String, issue: String?, interrupted: Boolean): String {
        val prefix = if (interrupted) "Le micro s'est interrompu. " else ""
        return prefix + when (outcome) {
            Outcome.NOTE_DELETED -> "La note a été supprimée : l'enregistrement n'a pas été gardé."
            Outcome.VAULT -> "La note est passée au coffre : l'enregistrement, qui n'y serait pas chiffré, n'a pas été gardé."
            Outcome.REVIVED -> "La note avait été supprimée sur un autre appareil : elle revit avec la note vocale."
            Outcome.REVIVED_AUDIO_LOST -> "La note avait été supprimée sur un autre appareil : elle revit avec la transcription, mais l'audio a été perdu."
            Outcome.ADDED -> when {
                transcript.isNotEmpty() -> "Note vocale ajoutée et transcrite."
                // Le reconnaisseur n'a pas pu servir : on le dit tel quel.
                issue != null && issue != SILENCE -> "Note vocale ajoutée sans texte : transcription indisponible sur cet appareil."
                else -> "Note vocale ajoutée, sans transcription (aucune parole reconnue)."
            }
        }
    }
}
