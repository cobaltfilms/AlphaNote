package be.cobaltfilms.alphanote.data

import be.cobaltfilms.alphanote.domain.EmptyNotes
import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.sync.CloudNoteDto
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.json.JSONObject
import java.io.File

/**
 * Nettoyage des notes vides : une seule règle (ni texte, ni titre, ni
 * épingle, dans la liste), la note d'une note vocale en cours gardée, la
 * ligne relue au moment d'écrire. Mêmes cas que NoteStoreRefreshTests
 * (« Notes vocales et notes vides », macOS/iOS).
 */
class EmptyNoteCleanupTest {
    private val dao = MemoryNoteDao()
    private val repository = NoteRepository(dao, deviceIdProvider = { "test-device" }, journalPurger = {})

    private suspend fun deleted(note: Note) = dao.getById(note.id)!!.isDeleted

    @Test
    fun emptyMeansNoTextNoTitleNoPinAndInTheList() {
        assertTrue(EmptyNotes.isDisposable(Note(content = "")))
        assertTrue(EmptyNotes.isDisposable(Note(content = " \n\t\n")))
        assertFalse(EmptyNotes.isDisposable(Note(content = "x")))
        assertFalse(EmptyNotes.isDisposable(Note(content = "", title = "Réunion lundi")))
        assertFalse(EmptyNotes.isDisposable(Note(content = "", isPinned = true)))
        assertFalse(EmptyNotes.isDisposable(Note(content = "", archived = true)))
    }

    private fun vectors(name: String): JSONObject {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/$name")
            if (file.isFile) return JSONObject(file.readText())
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/$name introuvable depuis ${System.getProperty("user.dir")}")
    }

    /**
     * w5-a7 : mêmes cas que CoreLogicTests.swift (docs/vectors/empty-notes.json).
     * Une note faite d'espaces Unicode (U+2028, NEL, U+3000…) est vide ici comme
     * sur le Mac, et la requête des candidates ne l'écarte pas avant la règle.
     */
    @Test
    fun emptyNotesAreTheSameAsOnTheMac() = runTest {
        val cases = vectors("empty-notes.json").getJSONArray("cases")
        assertTrue(cases.length() > 10)
        val failures = mutableListOf<String>()
        val created = mutableListOf<Pair<Note, Boolean>>()
        for (index in 0 until cases.length()) {
            val item = cases.getJSONObject(index)
            val note = Note(content = item.getString("content"), title = item.getString("title"))
            val expected = item.getBoolean("empty")
            if (EmptyNotes.isDisposable(note) != expected) failures += "règle, cas $index : attendu $expected"
            created += repository.createNote(note.content, title = note.title) to expected
        }
        repository.deleteEmpty()
        for ((index, entry) in created.withIndex()) {
            if (deleted(entry.first) != entry.second) failures += "nettoyage, cas $index : supprimée attendu ${entry.second}"
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    /** voice-1 : la note vide où l'on enregistre n'est pas supprimée en quittant l'écran. */
    @Test
    fun cleanupKeepsTheNoteOfAVoiceNoteInProgress() = runTest {
        val recording = repository.createNote("")
        val other = repository.createNote("")

        assertEquals(1, repository.deleteEmpty(keep = { it == recording.uuid }))
        assertFalse("note de l'enregistrement supprimée", deleted(recording))
        assertTrue(deleted(other))

        // Enregistrement terminé (ou abandonné) : la note vide redevient une note vide.
        repository.deleteEmpty()
        assertTrue(deleted(recording))
    }

    /**
     * Le nettoyage tourne à chaque retour à la liste : il ne lit que les
     * notes candidates (requête), pas toutes les notes avec leur texte.
     */
    @Test
    fun cleanupDoesNotLoadEveryNote() = runTest {
        val empty = repository.createNote(" \n")
        val full = repository.createNote("courses")
        val titled = repository.createNote("", title = "Réunion")
        val before = dao.activeLoads

        assertEquals(1, repository.deleteEmpty())
        assertEquals("aucune lecture de toute la liste", before, dao.activeLoads)
        assertTrue(deleted(empty))
        assertFalse(deleted(full))
        assertFalse(deleted(titled))
    }

    /** notes-core-10 : une note titrée ou épinglée n'est pas vide. */
    @Test
    fun cleanupKeepsTitledAndPinnedNotes() = runTest {
        val titled = repository.createNote("", title = "Réunion lundi")
        val pinned = repository.createNote("")
        repository.setPinned(pinned, true)

        repository.deleteEmpty()

        assertFalse("note titrée supprimée", deleted(titled))
        assertFalse("note épinglée supprimée", deleted(pinned))
    }

    /** notes-core-12 : comme sur Mac, un simple retour à la ligne est vide, et une note archivée reste. */
    @Test
    fun cleanupRemovesNewlineOnlyNotesButNotArchivedOnes() = runTest {
        val newline = repository.createNote("\n")
        val archived = repository.createNote("")
        repository.archiveNote(archived)

        repository.deleteEmpty()

        assertTrue("note faite d'un retour à la ligne gardée", deleted(newline))
        assertFalse("note archivée supprimée", deleted(archived))
    }

    /** Règles déjà là, gardées : la note d'un autre appareil reste, la suppression est datée juste après la version vide. */
    @Test
    fun cleanupLeavesOtherDevicesNotesAndDatesRightAfterTheEmptyVersion() = runTest {
        val mine = repository.createNote("")
        val theirs = repository.createNote("")
        dao.update(dao.getById(theirs.id)!!.copy(lastModifiedByDeviceId = "phone"))
        val emptyVersion = dao.getById(mine.id)!!.updatedAt

        repository.deleteEmpty()

        val row = dao.getById(mine.id)!!
        assertTrue(row.isDeleted)
        assertEquals(emptyVersion + 1, row.updatedAt)
        assertFalse(deleted(theirs))
    }

    /** La ligne a changé depuis qu'elle a été lue vide (synchro, renommage) : elle n'est pas supprimée. */
    @Test
    fun aNoteChangedSinceItWasReadIsNotDeleted() = runTest {
        val note = repository.createNote("")
        repository.renameNote(note, "Idées projet")

        assertEquals(0, dao.softDeleteIfStillEmpty(note.id, "", "", "test-device"))
        assertFalse(deleted(note))
    }

    /**
     * Finding lan-sync-3, de bout en bout (w1-s4) : le nettoyage et la synchro
     * passent par NoteRepository, comme dans l'app. Même scénario que
     * SyncEngineTests.testEmptyNoteCleanupNeverBeatsTextTypedElsewhere (macOS).
     * La requête Room elle-même (NoteDao.softDeleteIfStillEmpty), que
     * MemoryNoteDao reproduit, est exercée par EmptyNoteCleanupDaoTest
     * (androidTest, sur un appareil).
     */
    @Test
    fun cleanupNeverBeatsTextTypedElsewhere() = runTest {
        fun fromTheMac(uuid: String, content: String, updatedAt: Long) = CloudNoteDto(
            uuid = uuid, content = content, keyword = "", title = "", position = 0, isPinned = false, archived = false,
            isDeleted = false, deletedAt = null, createdAt = updatedAt, updatedAt = updatedAt, lastModifiedByDeviceId = "mac"
        )

        // Lue vide, puis remplie par la synchro juste avant d'être supprimée : elle reste, avec son texte.
        val filled = repository.createNote("")
        val typed = fromTheMac(filled.uuid, "texte tapé sur le Mac", dao.getById(filled.id)!!.updatedAt + 60_000)
        assertEquals(0, repository.deleteEmpty(keep = { uuid ->
            if (uuid == filled.uuid) runBlocking { repository.mergeFromSync(typed, lastSyncedAt = null) }
            false
        }))
        assertFalse("vide en mémoire, plus en base", deleted(filled))
        assertEquals("texte tapé sur le Mac", dao.getById(filled.id)!!.content)

        // Vide, venue du Mac : laissée au nettoyage du Mac.
        repository.mergeFromSync(fromTheMac("vide-ailleurs", "", 1_800_000_000_000), lastSyncedAt = null)
        repository.deleteEmpty()
        assertFalse(dao.getByUuid("vide-ailleurs")!!.isDeleted)

        // Vide d'ici : supprimée, datée juste après sa version vide ; un texte tapé ailleurs après elle l'emporte.
        val mine = repository.createNote("  \n")
        // Version vide écrite il y a longtemps : la suppression ne prend pas la date de maintenant.
        val emptyVersion = 1_700_000_000_000
        dao.update(dao.getById(mine.id)!!.copy(updatedAt = emptyVersion))
        assertEquals(1, repository.deleteEmpty())
        assertTrue(deleted(mine))
        assertEquals(emptyVersion + 1, dao.getById(mine.id)!!.updatedAt)
        val typedLater = fromTheMac(mine.uuid, "texte", emptyVersion + 1_000)
        assertEquals(true, repository.mergeFromSync(typedLater, lastSyncedAt = null)?.written)
        val revived = dao.getById(mine.id)!!
        assertFalse(revived.isDeleted)
        assertEquals("texte", revived.content)
    }
}
