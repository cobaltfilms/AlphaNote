package be.cobaltfilms.alphanote.domain

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

/**
 * Un UUID de note ou un nom de pièce jointe reçu d'une synchro ne doit jamais
 * servir de chemin hors du dossier `attachments` (faille N1 : supprimer une
 * note d'UUID `../../databases` supprimait un autre dossier de l'app).
 * Tout se passe dans un dossier temporaire.
 */
class NoteIdentifierTest {
    private lateinit var sandbox: File
    private lateinit var root: File

    private val hostileUuids = listOf(
        "../../../../Movies", "../../databases", "..", ".", "", "a/b", "a\\b", "/etc", "~", "a.b", "a b", "é",
        "%2e%2e", "ok\n", "\nok", "ok\u0000", "á", "a".repeat(101),
        // Même identifiant qu'une autre note, à la casse près : un seul dossier sur le disque d'un Mac.
        "NOTE-A", "Note-a", "0B6E1D3C-1111-4222-8333-444455556666"
    )

    @Before fun setUp() {
        sandbox = Files.createTempDirectory("alphanote-test").toFile()
        // Même disposition que la réalité : <données de l'app>/files/attachments.
        root = File(sandbox, "files/attachments").apply { mkdirs() }
    }

    @After fun tearDown() {
        sandbox.deleteRecursively()
    }

    private fun write(file: File, text: String) {
        file.parentFile?.mkdirs()
        file.writeText(text)
    }

    // ---- Règles ----

    @Test fun validUuids() {
        for (good in listOf("0b6e1d3c-1111-4222-8333-444455556666", "note-1", "a_b-9", "ios-0b6e1d3c", "q-caf34eb9f9a129be131d2a72d044bee6", "a".repeat(100))) {
            assertTrue(good, NoteIdentifier.isValidUuid(good))
        }
        for (bad in hostileUuids) assertFalse(bad, NoteIdentifier.isValidUuid(bad))
    }

    @Test fun validAttachmentNames() {
        for (good in listOf("3f2a-9c.m4a", "photo_1.JPG", "a", "a..b", "-a.jpg")) {
            assertTrue(good, NoteIdentifier.isValidAttachmentName(good))
        }
        for (bad in listOf("", ".", "..", ".part", ".a.jpg", "a/b.m4a", "a\\b", "a b.m4a", "é.m4a", "a.m4a\n", "a\u0000.jpg", "a".repeat(201))) {
            assertFalse(bad, NoteIdentifier.isValidAttachmentName(bad))
        }
    }

    /** Même valeur attendue que le test Apple (NoteIdentifierTests.swift). */
    @Test fun quarantineUuidIsStableAndValid() {
        val replacement = NoteIdentifier.quarantineUuid("../../../../Movies")
        assertEquals("q-caf34eb9f9a129be131d2a72d044bee6", replacement)
        assertTrue(NoteIdentifier.isValidUuid(replacement))
        assertEquals("q-e3b0c44298fc1c149afbf4c8996fb924", NoteIdentifier.quarantineUuid(""))
    }

    @Test fun quarantinePlanRenumbersOnlyUnsafeNotes() {
        val plan = NoteIdentifier.quarantinePlan(listOf(1L to "note-1", 2L to "../../../../Movies", 3L to "0b6e1d3c-1111-4222-8333-444455556666"))
        assertEquals(mapOf(2L to "q-caf34eb9f9a129be131d2a72d044bee6"), plan)
        assertTrue(NoteIdentifier.quarantinePlan(listOf(1L to "note-1")).isEmpty())
    }

    @Test fun quarantinePlanAvoidsCollisions() {
        val plan = NoteIdentifier.quarantinePlan(
            listOf(1L to "q-caf34eb9f9a129be131d2a72d044bee6", 2L to "../../../../Movies", 3L to "../../../../Movies")
        )
        assertEquals(setOf(2L, 3L), plan.keys)
        val all = plan.values + "q-caf34eb9f9a129be131d2a72d044bee6"
        assertEquals(3, all.toSet().size)
        assertTrue(all.all(NoteIdentifier::isValidUuid))
    }

    @Test fun referencesNeverNameDotFiles() {
        val content = "![image](att:..)\n![image](att:.)\n![audio](att:.cache.m4a)\n![image](att:ok.jpg)\n![audio](att:-b.m4a)"
        assertEquals(listOf("ok.jpg", "-b.m4a"), NoteAttachments.names(content))
        assertFalse(NoteAttachments.isImageLine("![image](att:..)"))
        assertTrue(NoteAttachments.isImageLine("![image](att:ok.jpg)"))
    }

    // ---- Disque ----

    /** Le scénario de la faille : la note reçue porte un UUID qui est un chemin. */
    @Test fun removeAllNeverLeavesTheAttachmentsFolder() {
        val database = File(sandbox, "databases/alphanote.db")
        write(database, "notes")
        // Le chemin que l'ancien code supprimait désigne bien le faux dossier de la base.
        assertEquals(File(sandbox, "databases").canonicalPath, File(sandbox, "files/attachments/../../databases").canonicalPath)

        for (uuid in hostileUuids) {
            assertNull(uuid, NoteAttachments.directory(root, uuid))
            assertFalse(uuid, NoteAttachments.removeAllIn(root, uuid))
        }
        assertTrue(database.exists())
        assertTrue(root.exists())
    }

    @Test fun removeAllDeletesOnlyTheNoteFolder() {
        write(File(root, "note-a/a.jpg"), "a")
        write(File(root, "note-b/b.jpg"), "b")

        assertTrue(NoteAttachments.removeAllIn(root, "note-b"))
        assertFalse(File(root, "note-b").exists())
        assertTrue(File(root, "note-a/a.jpg").exists())
    }

    /** Une pièce jointe nommée « .. » visait le dossier `attachments` entier. */
    @Test fun removeNeverLeavesTheNoteFolder() {
        val other = File(root, "note-a/a.jpg")
        val mine = File(root, "note-b/b.jpg")
        write(other, "a")
        write(mine, "b")

        for (name in listOf("..", ".", "../note-a/a.jpg", "../note-a", "/etc/hosts", "", ".b.jpg", "b.jpg\n")) {
            assertNull(name, NoteAttachments.fileIn(root, "note-b", name))
            assertFalse(name, NoteAttachments.removeIn(root, "note-b", name))
        }
        assertFalse(NoteAttachments.removeIn(root, "../note-a", "a.jpg"))
        assertTrue(other.exists())
        assertTrue(mine.exists())

        assertTrue(NoteAttachments.removeIn(root, "note-b", "b.jpg"))
        assertFalse(mine.exists())
        assertTrue(other.exists())
    }

    @Test fun fileOfASafeAttachment() {
        val file = NoteAttachments.fileIn(root, "note-a", "a.jpg")
        assertNotNull(file)
        assertEquals(File(root, "note-a/a.jpg").canonicalPath, file!!.canonicalPath)
    }
}
