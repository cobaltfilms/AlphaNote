package be.cobaltfilms.alphanote.ui.screens

import be.cobaltfilms.alphanote.data.MemoryNoteDao
import be.cobaltfilms.alphanote.data.NoteRepository
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

/**
 * w5-a3 (revue) : une note nouvelle dont on n'a tapé que le titre, puis
 * Retour. Le titre part avant de quitter l'écran (leave), mais son écriture
 * n'est pas finie quand la liste revient et lance le nettoyage des notes
 * vides. Le nettoyage attend les renommages en cours, comme
 * NoteViewModel.deleteEmptyNotes : la note reste, avec son titre.
 */
class PendingRenamesTest {
    private val dao = MemoryNoteDao()
    private val repository = NoteRepository(dao, deviceIdProvider = { "test-device" }, journalPurger = {})

    @Test
    fun aTitleTypedOnABlankNoteSurvivesTheCleanupOnReturn() = runTest {
        val note = repository.createNote()
        val pending = PendingRenames()
        // L'écriture du titre est en cours (Room l'exécute sur son propre fil).
        val written = CompletableDeferred<Unit>()
        pending.track(launch { written.await(); repository.renameNote(note, "Courses") })

        // La liste revient : nettoyage des notes vides.
        launch { pending.awaitAll(); repository.deleteEmpty() }
        runCurrent()
        written.complete(Unit)
        advanceUntilIdle()

        val row = dao.getById(note.id)!!
        assertFalse(row.isDeleted)
        assertEquals("Courses", row.title)
    }

    @Test
    fun nothingPendingDoesNotWait() = runTest {
        val note = repository.createNote()
        PendingRenames().awaitAll()
        assertEquals(1, repository.deleteEmpty())
        assertEquals(true, dao.getById(note.id)!!.isDeleted)
    }
}
