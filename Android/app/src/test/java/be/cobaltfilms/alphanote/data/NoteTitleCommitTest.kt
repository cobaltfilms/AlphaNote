package be.cobaltfilms.alphanote.data

import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * w5-a3 : le titre tapé est gardé quand l'écran de la note se ferme (retour),
 * même si le champ n'a pas perdu le focus. Ce renommage tardif ne touche
 * jamais une note que l'on vient de supprimer depuis le même écran : la
 * suppression reste telle quelle (la requête Room, NoteDao.setTitle, porte la
 * même condition que MemoryNoteDao).
 */
class NoteTitleCommitTest {
    private val dao = MemoryNoteDao()
    private val repository = NoteRepository(dao, deviceIdProvider = { "test-device" }, journalPurger = {})

    @Test
    fun aTitleCommittedAfterDeletionLeavesTheDeletionAlone() = runTest {
        val note = repository.createNote("courses\npain")
        repository.renameNote(note, "Courses")
        assertEquals("Courses", dao.getById(note.id)!!.title)

        repository.deleteNote(dao.getById(note.id)!!)
        val tombstone = dao.getById(note.id)!!
        repository.renameNote(note, "Courses du samedi")

        val row = dao.getById(note.id)!!
        assertTrue(row.isDeleted)
        assertEquals("Courses", row.title)
        assertEquals(tombstone.updatedAt, row.updatedAt)
    }
}
