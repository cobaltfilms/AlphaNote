package be.cobaltfilms.alphanote.domain

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** L'éditeur cache les lignes d'images ; le contenu stocké les garde en fin de note. */
class NoteAttachmentsTextTest {
    private val img = NoteAttachments.markdown("a1.jpg")
    private val img2 = NoteAttachments.markdown("b2.jpg")

    @Test
    fun editorNeverShowsReferences() {
        assertEquals("Inspiration", NoteAttachments.visibleText("Inspiration\n$img"))
        assertEquals("A\nB", NoteAttachments.visibleText("A\n$img\nB"))
    }

    /** Texte tapé → stocké → réaffiché : identique, saut de ligne final compris. */
    @Test
    fun roundTripIsExact() {
        for (typed in listOf("", "A", "A\n", "A\n\n", "list: Courses\n- pain\n")) {
            val stored = NoteAttachments.withImages(typed, "x\n$img\n$img2")
            assertEquals(typed, NoteAttachments.visibleText(stored))
            assertEquals(listOf("a1.jpg", "b2.jpg"), NoteAttachments.names(stored))
        }
    }

    @Test
    fun noImagesLeavesTextUntouched() {
        assertEquals("A\n", NoteAttachments.withImages("A\n", "A\n"))
    }

    /**
     * Une référence au milieu d'une ligne de texte (tapée après l'image sur un ancien
     * Mac, ou collée) n'est que du texte : plus recopiée en fin de note à chaque frappe
     * (editor-2), ni montrée dans la galerie, ni ajoutée une fois de plus avec une note
     * vocale, et retirer l'image laisse ce texte (editor-A3). Mêmes cas que SharedCoreTests.swift.
     */
    @Test
    fun inlineReferenceIsTextNotAnAttachment() {
        var content = "x ![image](att:a.jpg)"
        repeat(3) { content = NoteAttachments.withImages(NoteAttachments.visibleText(content) + "!", content) }
        assertEquals("x ![image](att:a.jpg)!!!", content)
        assertEquals("le fichier reste cité (synchro, suppression)", listOf("a.jpg"), NoteAttachments.names(content))
        assertEquals(emptyList<String>(), NoteAttachments.imageNames(content))
        assertEquals(
            "photo ![image](att:a.jpg) devis\n![audio](att:v.m4a)",
            NoteAttachments.addingVoiceNote("photo ![image](att:a.jpg) devis", "v.m4a", "")
        )
        assertEquals(
            "photo ![image](att:a.jpg) devis",
            NoteAttachments.removingReference("a.jpg", "photo ![image](att:a.jpg) devis\n![image](att:a.jpg)")
        )
    }

    /** Une note déjà gonflée par l'ancienne recopie retrouve une seule ligne par pièce jointe. */
    @Test
    fun repeatedAttachmentLinesCollapseToOne() {
        val bloated = "x ![image](att:a.jpg)\n![image](att:a.jpg)\n![image](att:a.jpg)\n![image](att:b.jpg)"
        assertEquals(listOf("a.jpg", "b.jpg"), NoteAttachments.imageNames(bloated))
        assertEquals(
            "x ![image](att:a.jpg)\n![image](att:a.jpg)\n![image](att:b.jpg)",
            NoteAttachments.withImages(NoteAttachments.visibleText(bloated), bloated)
        )
    }

    /** Fin de ligne Windows (note importée) : la ligne de référence reste une pièce jointe, comme sur Mac. */
    @Test
    fun attachmentLineWithWindowsLineEnding() {
        val content = "A\r\n![image](att:a.jpg)\r\nB"
        assertTrue(NoteAttachments.isImageLine("![image](att:a.jpg)\r"))
        assertEquals("A\r\nB", NoteAttachments.visibleText(content))
        assertEquals(listOf("a.jpg"), NoteAttachments.imageNames(content))
        assertEquals("A\r\nB\n![image](att:a.jpg)", NoteAttachments.withImages(NoteAttachments.visibleText(content), content))
    }
}
