package be.cobaltfilms.alphanote.domain

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class NoteAttachmentsTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun markdownRoundTripsThroughNames() {
        val content = "Recette\n" + NoteAttachments.markdown("a1b2.jpg") + "\nÉtapes"
        assertEquals(listOf("a1b2.jpg"), NoteAttachments.names(content))
    }

    @Test fun namesKeepOrderOfAppearance() {
        val content = "${NoteAttachments.markdown("first.jpg")}\ntexte\n${NoteAttachments.markdown("second.jpg")}"
        assertEquals(listOf("first.jpg", "second.jpg"), NoteAttachments.names(content))
    }

    @Test fun ordinaryMarkdownLinksAreNotImages() {
        assertEquals(emptyList<String>(), NoteAttachments.names("[lien](https://example.com/att:x.jpg)"))
    }

    @Test fun shareTextDropsImageLinesOnly() {
        val content = "liste\n${NoteAttachments.markdown("x.jpg")}\n- pain\n"
        assertEquals("liste\n- pain", NoteAttachments.textWithoutImages(content))
    }

    // ---- Notes vocales ----

    @Test fun audioReferencesAreSeparatedFromImages() {
        val content = "Texte\n![image](att:a.jpg)\n![audio](att:b.m4a)"
        assertTrue(NoteAttachments.isAudio("b.m4a"))
        assertTrue(NoteAttachments.isAudio("B.WAV"))
        assertFalse(NoteAttachments.isAudio("a.jpg"))
        assertEquals(listOf("a.jpg"), NoteAttachments.imageNames(content))
        assertEquals(listOf("b.m4a"), NoteAttachments.audioNames(content))
        assertEquals("![audio](att:b.m4a)", NoteAttachments.markdown("b.m4a"))
        assertEquals("![image](att:a.jpg)", NoteAttachments.markdown("a.jpg"))
        assertTrue(NoteAttachments.isAudioLine("![audio](att:b.m4a)"))
        assertFalse(NoteAttachments.isAudioLine("![image](att:a.jpg)"))
        assertTrue(NoteAttachments.newAudioName().endsWith(".m4a"))
    }

    /** L'éditeur cache toutes les pièces jointes ; l'audio revient avec le bon alt. */
    @Test fun editorRoundTripKeepsAudioReferences() {
        val content = "Texte\n![image](att:a.jpg)\n![audio](att:b.m4a)"
        assertEquals("Texte", NoteAttachments.visibleText(content))
        assertEquals(content, NoteAttachments.withImages(NoteAttachments.visibleText(content), content))
    }

    @Test fun addingVoiceNote() {
        assertEquals("Bonjour\n![audio](att:a.m4a)", NoteAttachments.addingVoiceNote("", "a.m4a", " Bonjour "))
        assertEquals(
            "Idée\n\nAppeler le client\nthème : Travail\n![image](att:i.jpg)\n![audio](att:a.m4a)",
            NoteAttachments.addingVoiceNote("Idée\nthème : Travail\n![image](att:i.jpg)", "a.m4a", "Appeler le client")
        )
        // Transcription vide : seule la référence est ajoutée.
        assertEquals("Idée\n![audio](att:a.m4a)", NoteAttachments.addingVoiceNote("Idée", "a.m4a", ""))
    }

    @Test fun removingReferenceKeepsTranscript() {
        val content = "Idée\n\nAppeler le client\n![audio](att:a.m4a)\n![audio](att:b.m4a)"
        assertEquals("Idée\n\nAppeler le client\n![audio](att:b.m4a)", NoteAttachments.removingReference("a.m4a", content))
    }

    // ---- Copie d'une note (même cas que ImportExportTests.swift) ----

    private fun write(root: java.io.File, uuid: String, name: String, text: String) {
        val file = NoteAttachments.fileIn(root, uuid, name)!!
        file.parentFile!!.mkdirs()
        file.writeText(text)
    }

    private fun read(root: java.io.File, uuid: String, name: String): String? =
        NoteAttachments.fileIn(root, uuid, name)?.takeIf { it.isFile }?.readText()

    @Test fun copyingAttachmentsReturnsTheContentTheCopyCanKeep() {
        val root = folder.newFolder("attachments")
        write(root, "note-a", "1.jpg", "un")
        val content = "Notes\n${NoteAttachments.markdown("1.jpg")}\n${NoteAttachments.markdown("1.jpg")}\n${NoteAttachments.markdown("2.m4a")}\nfin"

        val kept = NoteAttachments.copyingAttachments(content, "note-a", "note-b", root)

        assertEquals("un", read(root, "note-b", "1.jpg"))
        assertNull(read(root, "note-b", "2.m4a"))
        assertEquals("Notes\n${NoteAttachments.markdown("1.jpg")}\n${NoteAttachments.markdown("1.jpg")}\nfin", kept)
        // L'original garde ses fichiers.
        assertEquals("un", read(root, "note-a", "1.jpg"))
        // Un UUID qui n'en est pas un ne sort jamais du dossier : rien n'est copié, rien n'est gardé.
        assertEquals("Notes\nfin", NoteAttachments.copyingAttachments(content, "note-a", "../x", root))
        // Sans pièce jointe, le texte reste tel quel.
        assertEquals("Texte\n\n", NoteAttachments.copyingAttachments("Texte\n\n", "note-a", "note-b", root))
    }

    // ---- Suppression reçue pendant une note vocale (w2-s9) ----

    private fun audioFile(uuid: String): java.io.File {
        val file = java.io.File(java.io.File(folder.root, uuid).apply { mkdirs() }, "memo.m4a")
        file.writeText("audio")
        return file
    }

    /**
     * Une suppression reçue par une synchro pendant qu'une note vocale
     * s'enregistre dans la note n'efface pas le fichier en cours ; à la fin,
     * le dossier part si la note est toujours supprimée, et reste si elle a
     * revécu (l'enregistrement l'a fait revivre). Mêmes cas que
     * SyncEngineTests.testDeletionReceivedOverWiFiWaitsForTheRecording (macOS).
     */
    @Test fun aDeletionReceivedDuringARecordingWaitsForItsEnd() = kotlinx.coroutines.runBlocking {
        val revived = "0b6e1d3c-1111-4222-8333-444455550001"
        val abandoned = "0b6e1d3c-1111-4222-8333-444455550002"
        val idle = "0b6e1d3c-1111-4222-8333-444455550003"
        val revivedFile = audioFile(revived)
        val abandonedFile = audioFile(abandoned)
        val idleFile = audioFile(idle)

        NoteAttachments.Recordings.begin(revived)
        NoteAttachments.Recordings.begin(abandoned)
        assertFalse(NoteAttachments.Recordings.removeAfterSyncDeletion(folder.root, revived))
        assertFalse(NoteAttachments.Recordings.removeAfterSyncDeletion(folder.root, abandoned))
        assertTrue("l'enregistrement en cours est gardé", revivedFile.exists())
        assertTrue(abandonedFile.exists())

        // La note a revécu avec l'enregistrement : rien n'est effacé.
        assertFalse(NoteAttachments.Recordings.finish(revived) { false })
        assertTrue(revivedFile.exists())
        // Abandonné, note toujours supprimée : le dossier part.
        assertTrue(NoteAttachments.Recordings.finish(abandoned) { true })
        assertFalse(abandonedFile.parentFile!!.exists())
        assertFalse(NoteAttachments.Recordings.isRecording(abandoned))

        // Sans enregistrement, la suppression se fait tout de suite.
        assertTrue(NoteAttachments.Recordings.removeAfterSyncDeletion(folder.root, idle))
        assertFalse(idleFile.exists())
        // Une fin sans suppression reçue ne fait rien.
        NoteAttachments.Recordings.begin(idle)
        assertFalse(NoteAttachments.Recordings.finish(idle) { true })
    }
}
