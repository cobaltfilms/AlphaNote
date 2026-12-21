package be.cobaltfilms.alphanote.data

import be.cobaltfilms.alphanote.domain.NoteAttachments
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * Dupliquer une note copie ses images et ses notes vocales (même cas que
 * ImportExportTests.swift) : la copie a un autre UUID, donc un autre dossier de
 * pièces jointes. Base en mémoire, dossier temporaire.
 */
class NoteRepositoryDuplicateTest {
    @get:Rule val folder = TemporaryFolder()

    private val dao = MemoryNoteDao()
    private val repository = NoteRepository(dao, deviceIdProvider = { "test-device" }, journalPurger = {})

    private fun write(root: java.io.File, uuid: String, name: String, text: String) {
        val file = NoteAttachments.fileIn(root, uuid, name)!!
        file.parentFile!!.mkdirs()
        file.writeText(text)
    }

    private fun read(root: java.io.File, uuid: String, name: String): String? =
        NoteAttachments.fileIn(root, uuid, name)?.takeIf { it.isFile }?.readText()

    @Test
    fun duplicatedNoteGetsItsOwnAttachmentFiles() = runTest {
        val root = folder.newFolder("attachments")
        val content = "Voyage\n![image](att:a.jpg)\n![audio](att:b.m4a)\n![image](att:absente.jpg)"
        val original = repository.createNote(content)
        write(root, original.uuid, "a.jpg", "image")
        write(root, original.uuid, "b.m4a", "voix")

        val copy = repository.duplicateNote(original, root)

        assertNotNull(copy)
        assertNotEquals(original.uuid, copy!!.uuid)
        assertEquals("image", read(root, copy.uuid, "a.jpg"))
        assertEquals("voix", read(root, copy.uuid, "b.m4a"))
        // La référence dont le fichier manque est retirée de la copie, pas de l'original.
        assertEquals("Voyage\n![image](att:a.jpg)\n![audio](att:b.m4a)", dao.getById(copy.id)!!.content)
        assertEquals(content, dao.getById(original.id)!!.content)
        assertEquals("image", read(root, original.uuid, "a.jpg"))

        // Supprimer les fichiers de l'original ne prive pas la copie des siens.
        NoteAttachments.removeAllIn(root, original.uuid)
        assertEquals("image", read(root, copy.uuid, "a.jpg"))
    }

    /**
     * La copie n'a pas pu être enregistrée (base pleine, verrouillée) : les
     * fichiers déjà copiés pour elle sont retirés, et l'erreur remonte. Sinon
     * un dossier orphelin restait, que rien ne nettoie.
     */
    @Test
    fun failedDuplicateLeavesNoOrphanFiles() = runTest {
        val root = folder.newFolder("attachments")
        val original = repository.createNote("Voyage\n![image](att:a.jpg)")
        write(root, original.uuid, "a.jpg", "image")
        val refusing = NoteRepository(object : NoteDao by dao {
            override suspend fun insert(note: be.cobaltfilms.alphanote.model.Note): Long = throw IllegalStateException("base pleine")
        }, deviceIdProvider = { "test-device" }, journalPurger = {})

        val failure = runCatching { refusing.duplicateNote(original, root) }.exceptionOrNull()
        assertEquals("base pleine", failure?.message)
        assertEquals("seul le dossier de l'original reste", listOf(original.uuid), root.list()!!.toList())
        assertEquals("image", read(root, original.uuid, "a.jpg"))
    }
}
