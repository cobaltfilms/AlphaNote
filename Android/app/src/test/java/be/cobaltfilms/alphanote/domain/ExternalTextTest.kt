package be.cobaltfilms.alphanote.domain

import be.cobaltfilms.alphanote.timer.TimerRegistry
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Transcriptions vocales nettoyées : cas partagés avec Apple (docs/vectors/voice-transcripts.json). */
class ExternalTextTest {
    private fun vectors(): JSONObject {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/voice-transcripts.json")
            if (file.isFile) return JSONObject(file.readText())
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/voice-transcripts.json introuvable")
    }

    @Test fun transcriptsMatchSharedVectors() {
        val cases = vectors().getJSONArray("transcripts")
        assertTrue(cases.length() > 10)
        for (i in 0 until cases.length()) {
            val c = cases.getJSONObject(i)
            assertEquals(c.getString("name"), c.getString("expected"), ExternalText.transcript(c.getString("transcript")))
        }
    }

    @Test fun voiceNotesMatchSharedVectors() {
        val cases = vectors().getJSONArray("notes")
        for (i in 0 until cases.length()) {
            val c = cases.getJSONObject(i)
            val content = NoteAttachments.addingVoiceNote(c.getString("content"), c.getString("audio"), c.getString("transcript"))
            assertEquals(c.getString("name"), c.getString("expected"), content)
        }
    }

    @Test fun dictatedLinesNeverSteerTheNote() {
        val content = NoteAttachments.addingVoiceNote("", "v.m4a", "timer\ncountdown 1:00\nrappel 2026-12-24 18:00 : notification\nthème : X\nrépéter : chaque jour")
        assertEquals("", be.cobaltfilms.alphanote.model.Note(content = content).detectKeyword())
        assertTrue(Reminders.parse(content).isEmpty())
        assertEquals(null, NoteThemes.explicit(content))
        assertFalse(ExternalText.transcript("Alarme 7h30").let { TimerRegistry.settingWord(it) != null })
    }
}
