package be.cobaltfilms.alphanote.search

import be.cobaltfilms.alphanote.model.Note
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Recherche « Notes proches » : mêmes cas que CoreLogicTests.swift (macOS). */
class SemanticSearchTest {
    /** Notes générées (aucun vrai texte). */
    private fun notes(count: Int): List<Note> {
        val words = listOf("budget", "réunion", "vélo", "tomates", "jardin", "voyage", "musique", "projet", "livre",
            "cuisine", "sport", "école", "facture", "garage", "piscine", "concert", "banque", "plage")
        return (0 until count).map { index ->
            Note(id = index.toLong() + 1, uuid = "note-$index", position = index, updatedAt = 1_000L,
                content = "Note $index\n${words[index % words.size]} et ${words[(index * 7 + 3) % words.size]} de la semaine")
        }
    }

    /** Un mot absent de toutes les notes ne remonte aucune note (ai-5). */
    @Test
    fun absentWordFindsNothing() {
        val notes = notes(300)
        assertEquals(emptyList<String>(), SemanticSearch().search("parapluie", notes).map { it.note.content })
        assertEquals(emptyList<String>(), SemanticSearch().search("mot de passe wifi", notes).map { it.note.content })
    }

    /** Pluriel et accents ignorés : « factures » et « reunion » trouvent leurs notes, et elles seules. */
    @Test
    fun hitsShareAWordWithTheQuery() {
        val notes = notes(300)
        val factures = SemanticSearch().search("factures", notes)
        assertFalse(factures.isEmpty())
        assertTrue(factures.map { it.note.content }.toString(), factures.all { it.note.content.contains("facture") })
        val reunion = SemanticSearch().search("reunion", notes)
        assertFalse(reunion.isEmpty())
        assertTrue(reunion.map { it.note.content }.toString(), reunion.all { it.note.content.contains("réunion") })
    }

    @Test
    fun wordGate() {
        assertTrue(SemanticSearch.sharesWord("factures", "Facture du garage"))
        assertTrue(SemanticSearch.sharesWord("velo", "Réparer le vélo"))
        assertTrue(SemanticSearch.sharesWord("jard", "jardinage"))
        assertFalse("mots vides seuls", SemanticSearch.sharesWord("de la", "de la musique"))
        assertFalse(SemanticSearch.sharesWord("parapluie", "budget de la semaine"))
    }
}
