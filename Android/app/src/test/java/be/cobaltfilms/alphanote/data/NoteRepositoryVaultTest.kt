package be.cobaltfilms.alphanote.data

import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.vault.VaultEnvelope
import be.cobaltfilms.alphanote.vault.VaultKeyring
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * La garantie du coffre côté Android : une note sécurisée ouverte est en
 * clair à l'écran, mais ni un renommage ni une copie n'écrivent ce texte
 * en clair dans la base (donc dans la synchro). Mêmes cas que VaultStoreTests
 * (macOS/iOS).
 */
class NoteRepositoryVaultTest {
    private class MemoryHolder : VaultKeyring.PasswordHolder {
        var value: String? = null
        override fun read() = value
        override fun save(password: String): Boolean { value = password; return true }
        override fun clear() { value = null }
    }

    private val dao = MemoryNoteDao()
    private val repository = NoteRepository(dao, deviceIdProvider = { "test-device" }, journalPurger = {})

    @Before
    fun reset() = VaultKeyring.initForTesting(MemoryHolder())

    /** Ligne scellée en base et sa version affichée (déchiffrée), comme NoteViewModel.displayable. */
    private suspend fun openSecuredNote(text: String): Pair<Note, Note> {
        val stored = repository.createNote(VaultKeyring.seal(text)!!)
        return stored to stored.copy(content = VaultKeyring.open(stored.content)!!)
    }

    @Test
    fun renamingAnOpenSecuredNoteKeepsItsBodySealed() = runTest {
        VaultKeyring.setUp("correct horse", emptyList())
        val (stored, shown) = openSecuredNote("vault: Banque\ncode 1234")

        repository.renameNote(shown, "  Ma banque ")

        val row = dao.getById(stored.id)!!
        assertEquals("Ma banque", row.title)
        assertTrue(VaultEnvelope.isSealed(row.content))
        assertFalse(row.content.contains("1234"))
        assertEquals(stored.content, row.content)
    }

    /** Un renommage n'écrit que le titre : ni une frappe pas encore enregistrée, ni le texte d'une note qui attend le coffre. */
    @Test
    fun renamingWritesOnlyTheTitle() = runTest {
        val plain = repository.createNote("Courses\npain")
        repository.renameNote(plain.copy(content = "Courses\npain\nlait (pas encore enregistré)"), "Liste")
        assertEquals("Courses\npain", dao.getById(plain.id)!!.content)

        // Coffre fermé, pas de mot de passe : la note sécurisée attend en mémoire, sa ligne est vide.
        val waiting = repository.createNote("")
        repository.renameNote(waiting.copy(content = "vault: Wifi\nhunter2", keyword = VaultEnvelope.KEYWORD), "Wifi")
        val row = dao.getById(waiting.id)!!
        assertEquals("Wifi", row.title)
        assertEquals("", row.content)
    }

    @Test
    fun duplicatingAnOpenSecuredNoteCopiesTheSealedRow() = runTest {
        VaultKeyring.setUp("correct horse", emptyList())
        val (stored, shown) = openSecuredNote("vault: Banque\ncode 1234")

        val copy = repository.duplicateNote(shown)

        assertNotNull(copy)
        val row = dao.getById(copy!!.id)!!
        assertTrue(VaultEnvelope.isSealed(row.content))
        assertFalse(row.content.contains("1234"))
        assertEquals("vault: Banque\ncode 1234", VaultKeyring.open(row.content))
        assertEquals(2, dao.all.size)
        assertFalse(dao.all.any { it.content.contains("1234") })
        assertEquals(stored.content, dao.getById(stored.id)!!.content)
    }

    /**
     * Archiver un groupe (NoteViewModel.archiveNotes, une note après l'autre) :
     * seule l'archive est écrite, ni le texte déchiffré affiché, ni celui d'une
     * note qui attend le coffre. Même cas que
     * VaultStoreTests.testArchivingAGroupWithAHeldNoteNeverWritesItInClear.
     */
    @Test
    fun archivingAGroupWritesOnlyTheArchiveFlag() = runTest {
        VaultKeyring.setUp("correct horse", emptyList())
        val (stored, shown) = openSecuredNote("vault: Banque\ncode 1234")
        val waiting = repository.createNote("")
        val waitingShown = waiting.copy(content = "vault: Wifi\nhunter2", keyword = VaultEnvelope.KEYWORD)

        for (note in listOf(shown, waitingShown)) repository.archiveNote(note)

        val sealedRow = dao.getById(stored.id)!!
        assertTrue(sealedRow.archived)
        assertEquals(stored.content, sealedRow.content)
        val waitingRow = dao.getById(waiting.id)!!
        assertTrue(waitingRow.archived)
        assertEquals("", waitingRow.content)
        assertFalse(dao.all.any { it.content.contains("1234") || it.content.contains("hunter2") })
    }

    /** Une note sécurisée pas encore chiffrée (coffre fermé) n'est pas copiée : la copie serait en clair. */
    @Test
    fun duplicatingANoteWaitingForTheVaultIsRefused() = runTest {
        val waiting = repository.createNote("")
        val shown = waiting.copy(content = "vault: Wifi\nhunter2", keyword = VaultEnvelope.KEYWORD)

        assertNull(repository.duplicateNote(shown))
        assertEquals(1, dao.all.size)
        assertFalse(dao.all.any { it.content.contains("hunter2") })
    }
}
