package be.cobaltfilms.alphanote.ui.screens

import be.cobaltfilms.alphanote.ui.screens.NoteViewModel.NoteEdit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Demandes de liste sans IA : mêmes cas que ListRequestTests.swift (macOS). */
class ListRequestTest {
    @Test
    fun destinationIsNotAnItem() {
        assertEquals(listOf("du café", "du beurre", "des pommes"),
            NoteViewModel.listItems("ajoute du café, du beurre et des pommes à mes courses"))
        assertEquals(listOf("de l'huile d'olive"), NoteViewModel.listItems("ajoute de l'huile d'olive dans la liste"))
    }

    @Test
    fun plainEnumerationIsUntouched() {
        assertEquals(listOf("tomates", "pâtes", "huile"), NoteViewModel.listItems("courses : tomates, pâtes, huile"))
    }

    /** La phrase d'appel n'entre pas dans le premier élément (ai-13). */
    @Test
    fun itemsFromNaturalSentences() {
        assertEquals(listOf("pain", "lait"), NoteViewModel.listItems("liste de courses : pain, lait"))
        assertEquals(listOf("pain", "beurre", "confiture"), NoteViewModel.listItems("fais une liste de courses avec pain, beurre, confiture"))
        assertEquals(listOf("pain", "lait", "beurre"), NoteViewModel.listItems("courses pain, lait, beurre"))
        assertEquals(listOf("pain", "lait"), NoteViewModel.listItems("liste de pain, lait"))
        assertEquals(listOf("du pain", "du beurre"), NoteViewModel.listItems("ajoute à la liste du pain et du beurre"))
    }

    /** Rien d'énumérable : aucun élément, plutôt qu'un élément fait de la phrase. */
    @Test
    fun nothingEnumerableGivesNoItem() {
        assertEquals(emptyList<String>(), NoteViewModel.listItems("fais-moi une checklist pour le tournage"))
        assertEquals(emptyList<String>(), NoteViewModel.listItems("liste des tâches de demain"))
    }

    @Test
    fun conversionRequestsAreRecognised() {
        for (question in listOf("transforme cette note en liste", "mets ça en liste", "passe la note en checklist",
            "en liste", "liste", "fais une liste de ce texte")) {
            assertTrue(question, NoteViewModel.isListConversionRequest(question))
        }
        for (question in listOf("courses : pain, lait", "ajoute du pain à la liste", "fais-moi une checklist pour le tournage",
            "liste de courses : cette note, ce texte")) {
            assertFalse(question, NoteViewModel.isListConversionRequest(question))
        }
    }

    /** Une note de texte n'est jamais écrasée : la liste va dans une nouvelle note ; une liste est complétée, une note vide devient la liste (ai-1). */
    @Test
    fun listEditNeverOverwritesText() {
        assertEquals(NoteEdit.NewNote("list: Courses\n* pain\n* lait"), NoteViewModel.listEdit("courses : pain, lait", "Réunion lundi", ""))
        assertEquals(NoteEdit.Update("list: Courses\n* pain\n* lait"), NoteViewModel.listEdit("courses : pain, lait", "  \n", ""))
        assertEquals(NoteEdit.Update("list: Noël\n* sapin\n* du beurre"), NoteViewModel.listEdit("ajoute du beurre", "list: Noël\n* sapin", "list"))
        assertEquals(NoteEdit.Update("list: Noël\n* du beurre"), NoteViewModel.listEdit("ajoute du beurre", "list: Noël", "list"))
        assertEquals(NoteEdit.Convert, NoteViewModel.listEdit("transforme cette note en liste", "Réunion", ""))
        assertEquals(NoteEdit.Unchanged("La note est déjà une liste."), NoteViewModel.listEdit("en liste", "list\n* a", "list"))
        assertTrue(NoteViewModel.listEdit("fais-moi une checklist pour le tournage", "Réunion", "") is NoteEdit.Unchanged)
    }

    /** La conversion garde chaque ligne, comme « Mode › Liste ». */
    @Test
    fun conversionKeepsEveryLine() {
        assertEquals("list\nRéunion lundi\nBudget à revoir",
            NoteViewModel.contentInMode("Réunion lundi\nBudget à revoir", be.cobaltfilms.alphanote.ai.NoteMode.LIST))
    }

    /** Une recette ne remplace ni une liste ni un texte (ai-1). */
    @Test
    fun recipeNeverReplacesTheNote() {
        val url = "https://example.org/crepes"
        assertEquals(NoteEdit.NewNote("list: Crêpes\n* farine\n* œufs\n// https://example.org/crepes"),
            NoteViewModel.recipeEdit("Crêpes", listOf("farine", "œufs"), url, "Réunion lundi", ""))
        assertEquals(NoteEdit.Update("list: Courses\n* pain\n# Crêpes\n* farine\n// https://example.org/crepes"),
            NoteViewModel.recipeEdit("Crêpes", listOf("farine"), url, "list: Courses\n* pain", "list"))
        assertEquals(NoteEdit.Update("list: Crêpes\n* farine\n// https://example.org/crepes"),
            NoteViewModel.recipeEdit("Crêpes", listOf("farine"), url, "", ""))
    }
}
