package be.cobaltfilms.alphanote.services

import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.services.VoiceNoteRules.Outcome
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Notes vocales, sans micro ni reconnaissance vocale : ce que devient un
 * enregistrement, ce que dit le message de fin, l'attente de l'arrêt
 * précédent, les relances de la transcription. Mêmes cas que
 * ThemesAndVoiceTests et NoteStoreRefreshTests (macOS/iOS).
 */
class VoiceNoteRulesTest {
    private val device = "android-1"

    /** voice-1, voice-9 : un enregistrement n'est jamais jeté sans le dire. */
    @Test
    fun outcomeSaysWhatWasKept() {
        val note = Note(content = "Réunion", lastModifiedByDeviceId = device)
        assertEquals(Outcome.ADDED, VoiceNoteRules.outcome(note, waitingVault = false, deviceId = device))
        assertEquals(Outcome.NOTE_DELETED, VoiceNoteRules.outcome(null, waitingVault = false, deviceId = device))
        // Supprimée ici : c'était voulu.
        assertEquals(Outcome.NOTE_DELETED, VoiceNoteRules.outcome(note.copy(isDeleted = true), waitingVault = false, deviceId = device))
        // Supprimée sur un autre appareil pendant l'enregistrement : elle revit avec lui.
        val deletedOnTheMac = note.copy(isDeleted = true, deletedAt = 1L, lastModifiedByDeviceId = "mac")
        assertEquals(Outcome.REVIVED, VoiceNoteRules.outcome(deletedOnTheMac, waitingVault = false, deviceId = device))
        // La suppression reçue a emporté le dossier de la note, et l'audio avec :
        // la transcription revit seule, sans référence à un fichier absent.
        assertEquals(Outcome.REVIVED_AUDIO_LOST,
            VoiceNoteRules.outcome(deletedOnTheMac, waitingVault = false, deviceId = device, audioKept = false, transcript = "Appeler le client"))
        assertEquals("rien à garder : elle ne revit pas", Outcome.NOTE_DELETED,
            VoiceNoteRules.outcome(deletedOnTheMac, waitingVault = false, deviceId = device, audioKept = false, transcript = " "))
        assertEquals("Réunion\n\nAppeler le client\n![audio](att:memo.m4a)",
            VoiceNoteRules.content(Outcome.REVIVED, "Réunion", "memo.m4a", "Appeler le client"))
        assertEquals("Réunion\n\nAppeler le client",
            VoiceNoteRules.content(Outcome.REVIVED_AUDIO_LOST, "Réunion", "memo.m4a", "Appeler le client"))
        assertEquals(
            "La note avait été supprimée sur un autre appareil : elle revit avec la transcription, mais l'audio a été perdu.",
            VoiceNoteRules.message(Outcome.REVIVED_AUDIO_LOST, "Appeler le client", null, interrupted = false)
        )
        // Passée au coffre : l'audio n'y serait pas chiffré.
        assertEquals(Outcome.VAULT, VoiceNoteRules.outcome(note.copy(content = "vault\nsecret", keyword = "vault"), waitingVault = false, deviceId = device))
        assertEquals(Outcome.VAULT, VoiceNoteRules.outcome(note, waitingVault = true, deviceId = device))
    }

    @Test
    fun messageSaysWhatWasKeptAndWhyTextIsMissing() {
        assertEquals("Note vocale ajoutée et transcrite.", VoiceNoteRules.message(Outcome.ADDED, "Bonjour", null, interrupted = false))
        assertEquals(
            "Note vocale ajoutée sans texte : transcription indisponible sur cet appareil.",
            VoiceNoteRules.message(Outcome.ADDED, "", "Transcription indisponible sur cet appareil : l'audio est enregistré sans texte.", interrupted = false)
        )
        assertEquals("Note vocale ajoutée, sans transcription (aucune parole reconnue).", VoiceNoteRules.message(Outcome.ADDED, "", VoiceNoteRules.SILENCE, interrupted = false))
        assertEquals("Note vocale ajoutée, sans transcription (aucune parole reconnue).", VoiceNoteRules.message(Outcome.ADDED, "", null, interrupted = false))
        assertEquals("La note a été supprimée : l'enregistrement n'a pas été gardé.", VoiceNoteRules.message(Outcome.NOTE_DELETED, "Bonjour", null, interrupted = false))
        assertEquals(
            "La note est passée au coffre : l'enregistrement, qui n'y serait pas chiffré, n'a pas été gardé.",
            VoiceNoteRules.message(Outcome.VAULT, "Bonjour", null, interrupted = false)
        )
        assertEquals(
            "La note avait été supprimée sur un autre appareil : elle revit avec la note vocale.",
            VoiceNoteRules.message(Outcome.REVIVED, "Bonjour", null, interrupted = false)
        )
        assertEquals("Le micro s'est interrompu. Note vocale ajoutée et transcrite.", VoiceNoteRules.message(Outcome.ADDED, "Bonjour", null, interrupted = true))
    }

    /** voice-2 : un nouvel enregistrement attend la fin de l'arrêt du précédent. */
    @Test
    fun recordingWaitsForThePreviousStop() {
        assertNull(VoiceNoteRules.startRefusal(isRecording = false, isStopping = false))
        assertEquals("L'enregistrement précédent se termine : réessaie dans un instant.", VoiceNoteRules.startRefusal(isRecording = false, isStopping = true))
        assertNotNull(VoiceNoteRules.startRefusal(isRecording = true, isStopping = false))
    }

    /** voice-11 : une longue pause n'arrête plus la transcription ; relances de plus en plus espacées, 5 s au plus. */
    @Test
    fun transcriptionKeepsRetryingAfterALongPause() {
        assertEquals(0L, VoiceNoteRules.restartDelayMs(0))
        for (empty in 1 until VoiceNoteRules.EMPTY_SESSIONS_BEFORE_NOTICE) assertEquals(400L, VoiceNoteRules.restartDelayMs(empty))
        val later = (8..200).map(VoiceNoteRules::restartDelayMs)
        assertEquals(listOf(800L, 1_600L, 3_200L, 5_000L), later.take(4))
        assertEquals("de plus en plus espacé", later.sorted(), later)
        assertEquals("5 s au plus, et toujours une relance", 5_000L, later.last())
    }
}
