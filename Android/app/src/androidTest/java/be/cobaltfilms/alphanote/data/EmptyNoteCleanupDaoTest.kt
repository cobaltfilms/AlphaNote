package be.cobaltfilms.alphanote.data

import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import be.cobaltfilms.alphanote.sync.CloudNoteDto
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * La requête Room du nettoyage des notes vides (NoteDao.softDeleteIfStillEmpty,
 * finding lan-sync-3) sur une vraie base SQLite, en mémoire : les tests JVM
 * (EmptyNoteCleanupTest) passent par MemoryNoteDao, qui la reproduit. À lancer
 * sur un appareil ou un émulateur : ./gradlew :app:connectedDebugAndroidTest.
 */
@RunWith(AndroidJUnit4::class)
class EmptyNoteCleanupDaoTest {
    private val database = Room.inMemoryDatabaseBuilder(ApplicationProvider.getApplicationContext(), AppDatabase::class.java).build()
    private val dao = database.noteDao()
    private val repository = NoteRepository(dao, deviceIdProvider = { "test-device" }, journalPurger = {}, database = database)

    @After
    fun close() = database.close()

    private fun fromTheMac(uuid: String, content: String, updatedAt: Long) = CloudNoteDto(
        uuid = uuid, content = content, keyword = "", title = "", position = 0, isPinned = false, archived = false,
        isDeleted = false, deletedAt = null, createdAt = updatedAt, updatedAt = updatedAt, lastModifiedByDeviceId = "mac"
    )

    @Test
    fun cleanupNeverBeatsTextTypedElsewhere() = runBlocking {
        // Lue vide, puis remplie par la synchro juste avant d'être supprimée : la requête ne la touche pas.
        val filled = repository.createNote("")
        repository.mergeFromSync(fromTheMac(filled.uuid, "texte tapé sur le Mac", filled.updatedAt + 60_000), lastSyncedAt = null)
        assertEquals(0, dao.softDeleteIfStillEmpty(filled.id, "", "", "test-device"))
        assertFalse(dao.getById(filled.id)!!.isDeleted)

        // Vide, venue du Mac : laissée au nettoyage du Mac.
        repository.mergeFromSync(fromTheMac("vide-ailleurs", "", 1_800_000_000_000), lastSyncedAt = null)
        val theirs = dao.getByUuid("vide-ailleurs")!!
        assertEquals(0, dao.softDeleteIfStillEmpty(theirs.id, "", "", "test-device"))

        // Vide d'ici : supprimée, datée juste après sa version vide ; un texte tapé ailleurs après elle l'emporte.
        val mine = repository.createNote("")
        assertEquals(1, dao.softDeleteIfStillEmpty(mine.id, "", "", "test-device"))
        val tombstone = dao.getById(mine.id)!!
        assertTrue(tombstone.isDeleted)
        assertEquals(mine.updatedAt + 1, tombstone.updatedAt)
        assertEquals(true, repository.mergeFromSync(fromTheMac(mine.uuid, "texte", mine.updatedAt + 1_000), lastSyncedAt = null)?.written)
        assertFalse(dao.getById(mine.id)!!.isDeleted)
    }

    /** w5-a7 : la requête des candidates garde toute note faite d'espaces Unicode ; la règle (EmptyNotes) décide ensuite. */
    @Test
    fun candidatesIncludeUnicodeSpaces() = runBlocking {
        val spaces = repository.createNote("\u2028\u3000\u0085\u200b\u2003", title = "\u2029")
        val control = repository.createNote("\u001f")
        val text = repository.createNote("\u2028x")
        val candidates = dao.getEmptyNoteCandidates().map { it.id }.toSet()
        assertTrue(spaces.id in candidates)
        assertTrue("U+001F : candidate, la règle la garde", control.id in candidates)
        assertFalse(text.id in candidates)
        assertEquals(1, repository.deleteEmpty())
        assertTrue(dao.getById(spaces.id)!!.isDeleted)
        assertFalse(dao.getById(control.id)!!.isDeleted)
    }

    /** w5-a3 : un titre gardé en quittant l'écran ne touche pas une note supprimée. */
    @Test
    fun renamingADeletedNoteChangesNothing() = runBlocking {
        val note = repository.createNote("courses")
        repository.deleteNote(note)
        val tombstone = dao.getById(note.id)!!
        repository.renameNote(note, "Courses")
        assertEquals(tombstone, dao.getById(note.id)!!)
    }
}
