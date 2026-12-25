package be.cobaltfilms.alphanote.data

import be.cobaltfilms.alphanote.ai.ThemeClassificationFeature
import be.cobaltfilms.alphanote.ai.WritingFeature
import be.cobaltfilms.alphanote.domain.ExternalText
import be.cobaltfilms.alphanote.domain.ListModeFormatter
import be.cobaltfilms.alphanote.domain.NoteShelves
import be.cobaltfilms.alphanote.domain.ShelfState
import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.sync.CloudNoteDto
import be.cobaltfilms.alphanote.ui.screens.NoteViewModel
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Étagères côté base (Lot E) : ranger ne touche que l'étagère, une mise à jour
 * ordinaire ne la ramène pas en arrière, le coffre n'en a jamais, la synchro
 * l'écrit, la création absorbe une ligne, l'export Markdown la remet en
 * dernière ligne.
 */
class ShelfRepositoryTest {
    private val dao = MemoryNoteDao()
    private val repository = NoteRepository(dao, deviceIdProvider = { "this-phone" }, journalPurger = {})

    private suspend fun stored(content: String, updatedAt: Long = 1_000, device: String = "mac"): Note {
        val id = dao.insert(Note(content = content, lastModifiedByDeviceId = device, createdAt = 1_000, updatedAt = updatedAt).let { it.copy(keyword = it.detectKeyword()) })
        return dao.getById(id)!!
    }

    @Test fun aShelfChangeTouchesNeitherTheTextNorItsDateNorItsDevice() = runTest {
        val note = stored("Tarte\n200 g de farine")
        checkNotNull(repository.setShelf(note, "  Cuisine ", now = 5_000))
        val saved = repository.getNoteById(note.id)!!
        assertEquals("Cuisine", saved.shelfName)
        assertEquals(5_000L, saved.shelfUpdatedAt)
        assertEquals(note.content, saved.content)
        assertEquals(note.updatedAt, saved.updatedAt)
        assertEquals("mac", saved.lastModifiedByDeviceId)

        // Retrait : daté, pour qu'il se propage.
        repository.setShelf(saved, null, now = 6_000)
        val removed = repository.getNoteById(note.id)!!
        assertNull(removed.shelfName)
        assertEquals(6_000L, removed.shelfUpdatedAt)
        assertEquals(note.updatedAt, removed.updatedAt)
        // Retirer d'une note jamais rangée : rien d'écrit (pas de date inutile).
        val never = stored("Autre")
        assertNull(repository.setShelf(never, null, now = 7_000))
        assertNull(repository.getNoteById(never.id)!!.shelfUpdatedAt)
    }

    @Test fun anOrdinaryUpdateWithAStaleCopyKeepsTheShelf() = runTest {
        val note = stored("Tarte")
        repository.setShelf(note, "Cuisine", now = 5_000)
        // `note` est la copie d'avant le rangement (sans étagère).
        val updated = repository.updateNote(note.copy(content = "Tarte\nfour 180"))
        val row = repository.getNoteById(note.id)!!
        assertEquals("Tarte\nfour 180", row.content)
        assertEquals("Cuisine", row.shelfName)
        assertEquals(5_000L, row.shelfUpdatedAt)
        assertEquals("Cuisine", updated.shelfName)
        repository.saveTypedText(row.copy(content = "Tarte\nfour 200", shelf = ""))
        assertEquals("Cuisine", repository.getNoteById(note.id)!!.shelfName)
    }

    /** Créée dans un rayon : vide, elle n'y va pas (le nettoyage la garderait) ; à la première frappe, oui. */
    @Test fun aNoteCreatedOnAShelfJoinsItOnlyOnceItHasText() = runTest {
        val empty = stored("")
        assertNull(repository.filePending(empty.id, "Cuisine"))
        assertNull(repository.getNoteById(empty.id)!!.shelfName)
        repository.saveTypedText(empty.copy(content = "T"))
        assertEquals("Cuisine", repository.filePending(empty.id, "Cuisine")!!.shelfName)
        // Déjà rangée ailleurs, ou au coffre : pas touchée.
        assertNull(repository.filePending(empty.id, "Voyage"))
        assertEquals("Cuisine", repository.getNoteById(empty.id)!!.shelfName)
        val vault = stored("vault\nsecret")
        assertNull(repository.filePending(vault.id, "Cuisine"))
        assertNull(repository.getNoteById(vault.id)!!.shelfName)
    }

    @Test fun undoGivesTheOldShelfBackUnlessTheNoteMovedSince() = runTest {
        val note = stored("Tarte")
        val other = stored("Vol")
        repository.setShelf(note, "Cuisine")
        repository.setShelf(other, "Voyage")
        // « Vol » a été rangée ailleurs depuis : elle y reste.
        repository.setShelf(repository.getNoteById(other.id)!!, "Loisirs")
        val restored = repository.undoFiling(listOf(
            NoteRepository.Filing(note.uuid, null, "Cuisine"), NoteRepository.Filing(other.uuid, null, "Voyage")
        ))
        assertEquals(listOf(note.uuid), restored.map { it.uuid })
        assertNull(repository.getNoteById(note.id)!!.shelfName)
        assertEquals("Loisirs", repository.getNoteById(other.id)!!.shelfName)
    }

    @Test fun aNoteMovedIntoTheVaultLosesItsShelf() = runTest {
        val typed = stored("Codes\n1234")
        repository.setShelf(typed, "Argent & papiers", now = 5_000)
        val saved = repository.saveTypedText(repository.getNoteById(typed.id)!!.copy(content = "vault\nCodes\n1234"))
        val row = repository.getNoteById(typed.id)!!
        assertEquals("", row.shelf)
        assertEquals(saved.updatedAt, row.shelfUpdatedAt)

        val updated = stored("Banque")
        repository.setShelf(updated, "Argent & papiers", now = 5_000)
        repository.updateNote(repository.getNoteById(updated.id)!!.copy(content = "vault: Banque\nANVAULT1.xxx", keyword = "vault"))
        assertEquals("", repository.getNoteById(updated.id)!!.shelf)
        assertNotNull(repository.getNoteById(updated.id)!!.shelfUpdatedAt)
        // Une note du coffre ne se range pas, et n'écrit jamais de nom sur le fil.
        assertNull(repository.setShelf(repository.getNoteById(updated.id)!!, "Banque"))
        assertNull(CloudNoteDto.fromNote(repository.getNoteById(updated.id)!!.copy(shelf = "Banque")).shelf?.name)
        // Ni n'est candidate à JEV.
        assertTrue(ThemeClassificationFeature.candidates(listOf(repository.getNoteById(updated.id)!!), emptyMap()).isEmpty())
    }

    @Test fun syncWritesTheMergedShelf() = runTest {
        val note = stored("Tarte", updatedAt = 1_000)
        repository.setShelf(note, "Cuisine", now = 2_000)
        val incoming = CloudNoteDto.fromNote(repository.getNoteById(note.id)!!).copy(shelf = ShelfState("Desserts", 3_000))
        assertTrue(repository.mergeFromSync(incoming, lastSyncedAt = 4_000)!!.written)
        val row = repository.getNoteById(note.id)!!
        assertEquals("Desserts", row.shelfName)
        assertEquals(3_000L, row.shelfUpdatedAt)
        assertEquals(1_000L, row.updatedAt)
        // La même copie relue : rien ne change.
        assertTrue(!repository.mergeFromSync(incoming, lastSyncedAt = 5_000)!!.written)
    }

    @Test fun creatingANoteWithAThemeLineShelvesIt() = runTest {
        val created = repository.createNote("Tarte\nthème : Cuisine")
        assertEquals("Tarte", created.content)
        assertEquals("Cuisine", repository.getNoteById(created.id)!!.shelfName)
        assertEquals(created.createdAt, created.shelfUpdatedAt)
        // La copie garde l'étagère et le texte tel quel.
        val copy = repository.duplicateNote(repository.getNoteById(created.id)!!)!!
        assertEquals("Tarte", copy.content)
        assertEquals("Cuisine", repository.getNoteById(copy.id)!!.shelfName)
        // Une note du coffre ne perd pas sa ligne et n'a pas d'étagère.
        val vault = repository.createNote("vault: X\nthème : Cuisine")
        assertEquals("vault: X\nthème : Cuisine", vault.content)
        assertEquals("", vault.shelf)
    }

    // ---- Raccourci « thème : X » en quittant la note : une transaction ----

    @Test fun aTypedLineIsAbsorbedTextAndShelfTogether() = runTest {
        val note = stored("Tarte", updatedAt = 1_000)
        repository.saveTypedText(note.copy(content = "Tarte\nthème : Cuisine"))
        val saved = checkNotNull(repository.absorbTypedThemeLine(note.id, baseline = "Tarte", now = 9_000))
        val row = repository.getNoteById(note.id)!!
        assertEquals("Tarte", row.content)
        assertEquals("Cuisine", row.shelfName)
        assertEquals(9_000L, row.shelfUpdatedAt)
        assertEquals(9_000L, row.updatedAt)
        assertEquals("this-phone", row.lastModifiedByDeviceId)
        assertEquals(row, saved)
        // Rejouée : plus rien à absorber.
        assertNull(repository.absorbTypedThemeLine(note.id, baseline = "Tarte", now = 9_500))
    }

    @Test fun aSyncLandingInBetweenIsNeverOverwritten() = runTest {
        val note = stored("Tarte", updatedAt = 1_000)
        val typed = repository.saveTypedText(note.copy(content = "Tarte\nthème : Cuisine"))
        // Une version plus récente, écrite ailleurs sans la ligne, arrive avant qu'on quitte la note.
        val incoming = CloudNoteDto.fromNote(typed).copy(content = "Tarte\nfour 180", updatedAt = typed.updatedAt + 60_000,
            lastModifiedByDeviceId = "mac", shelf = ShelfState.NEVER)
        assertTrue(repository.mergeFromSync(incoming, lastSyncedAt = 4_000)!!.written)
        assertNull(repository.absorbTypedThemeLine(note.id, baseline = "Tarte", now = typed.updatedAt + 90_000))
        val row = repository.getNoteById(note.id)!!
        assertEquals("Tarte\nfour 180", row.content)
        assertEquals("mac", row.lastModifiedByDeviceId)
        assertEquals(typed.updatedAt + 60_000, row.updatedAt)
        assertNull(row.shelfName)
    }

    @Test fun aDeletedNoteNeverComesBack() = runTest {
        val note = stored("Tarte", updatedAt = 1_000)
        val typed = repository.saveTypedText(note.copy(content = "Tarte\nthème : Cuisine"))
        repository.deleteNote(typed)
        assertNull(repository.absorbTypedThemeLine(note.id, baseline = "Tarte", now = 9_000))
        val row = repository.getNoteById(note.id)!!
        assertTrue(row.isDeleted)
        assertEquals("Tarte\nthème : Cuisine", row.content)
        assertNull(row.shelfUpdatedAt)
        // Effacée de la base : rien non plus.
        assertNull(repository.absorbTypedThemeLine(424_242, baseline = null, now = 9_000))
    }

    // ---- Dates de rangement toujours croissantes ----

    @Test fun shelfStampsMoveForwardPastAFutureStamp() = runTest {
        val future = System.currentTimeMillis() + 86_400_000
        val note = stored("Tarte")
        dao.setShelf(note.id, "Cuisine", future)
        // Menu : après la date d'avant, même venue d'une horloge en avance.
        val moved = checkNotNull(repository.setShelf(repository.getNoteById(note.id)!!, "Desserts", now = 5_000))
        assertEquals(future + 1, moved.shelfUpdatedAt)
        assertEquals(future + 1, repository.getNoteById(note.id)!!.shelfUpdatedAt)
        // Ligne tapée absorbée.
        repository.saveTypedText(repository.getNoteById(note.id)!!.copy(content = "Tarte\nthème : Goûters"))
        assertEquals(future + 2, repository.absorbTypedThemeLine(note.id, baseline = "Tarte", now = 6_000)!!.shelfUpdatedAt)
        // Passage au coffre : le retrait aussi.
        repository.saveTypedText(repository.getNoteById(note.id)!!.copy(content = "vault\nTarte"))
        val row = repository.getNoteById(note.id)!!
        assertEquals("", row.shelf)
        assertEquals(future + 3, row.shelfUpdatedAt)
    }

    // ---- Notes à mode, notes vides ----

    @Test fun modeNotesKeepTheirThemeLines() = runTest {
        for (content in listOf("list\n- pain\nthème : Maison", "code\ntheme: dark", "math\n2+2\nthème : Calculs", "timer\ncountdown 10:00\nthème : Cuisine")) {
            val created = repository.createNote(content)
            assertEquals(content, created.content)
            assertNull(repository.getNoteById(created.id)!!.shelfName)
        }
        val prose = "Notes\nThème : la liberté chez Camus, dissertation à rendre lundi, plan en trois parties"
        assertEquals(prose, repository.createNote(prose).content)
        // Une note ordinaire avec seulement « theme: dark » : étagère « dark » (ce que montrait la 0.7.0).
        val settings = repository.createNote("Réglages du terminal\ntheme: dark")
        assertEquals("Réglages du terminal", settings.content)
        assertEquals("dark", settings.shelfName)
    }

    @Test fun aNoteLeftWithOnlyAShelfIsNotEmpty() = runTest {
        val created = repository.createNote("thème : Courses")
        val row = repository.getNoteById(created.id)!!
        assertEquals("", row.content)
        assertEquals("Courses", row.shelfName)
        assertTrue(!be.cobaltfilms.alphanote.domain.EmptyNotes.isDisposable(row))
        assertEquals(0, repository.deleteEmpty())
        assertTrue(!repository.getNoteById(created.id)!!.isDeleted)
        // Une valeur restée dans la colonne sans date (aiSummary de la 0.7.0) ne compte pas.
        val legacy = stored("", device = "this-phone")
        dao.update(legacy.copy(shelf = "résumé", shelfUpdatedAt = null))
        assertNull(repository.getNoteById(legacy.id)!!.shelfName)
        assertEquals(1, repository.deleteEmpty())
    }

    @Test fun theLaunchPassTakesALineWrittenLaterAndIsIdempotent() = runTest {
        stored("Tarte\nthème : Cuisine", updatedAt = 1_000)
        assertEquals(1, repository.migrateShelves())
        // Écrite ensuite par une 0.7.0 (base restaurée, retour en arrière) : reprise au lancement suivant.
        val later = stored("Facture\nthème : Argent & papiers", updatedAt = 2_000, device = "old-phone")
        stored("code\ntheme: dark", updatedAt = 2_000)
        assertEquals(1, repository.migrateShelves())
        val row = repository.getNoteById(later.id)!!
        assertEquals("Facture", row.content)
        assertEquals("Argent & papiers", row.shelfName)
        assertEquals(2_000L, row.shelfUpdatedAt)
        assertEquals(2_001L, row.updatedAt)
        assertEquals("old-phone", row.lastModifiedByDeviceId)
        assertEquals(0, repository.migrateShelves())
    }

    @Test fun markdownExportEndsWithTheShelfAndReimportsIt() {
        val note = Note(content = "Repérage\n![image](att:p.jpg)", shelf = "Tournage", shelfUpdatedAt = 1)
        val md = NoteViewModel.markdownExport(listOf(note, Note(content = "Sans étagère")))
        assertEquals("# Repérage\n\nRepérage\nthème : Tournage\n![image](att:p.jpg)\n\n---\n\n# Sans étagère\n\nSans étagère", md)
        // Réimport : la ligne finale redevient l'étagère, le texte revient tel quel.
        val body = md.substringBefore("\n\n---").substringAfter("\n\n")
        assertEquals(NoteShelves.Absorbed("Repérage\n![image](att:p.jpg)", "Tournage"), NoteShelves.finalLine(body))
        // Une note du coffre n'exporte jamais de nom.
        assertTrue(!NoteViewModel.markdownExport(listOf(Note(content = "vault\nx", keyword = "vault", shelf = "Banque"))).contains("thème"))
    }

    /** Lots A–D : une ligne « thème : » tapée, pas encore absorbée, reste de la structure. */
    @Test fun aTypedThemeLineStaysStructureUntilAbsorbed() {
        assertTrue(WritingFeature.isStructureLine("thème : Cuisine"))
        assertTrue(ExternalText.isSteering("thème : Cuisine"))
        assertEquals("list\npain\nlait\nthème : Cuisine, Maison", ListModeFormatter.normalizeForListMode("pain, lait\nthème : Cuisine, Maison", forceListHeader = true, splitCommas = true))
        assertTrue(!WritingFeature.parts("Courses\npain\nthème : Cuisine", "").text.contains("thème"))
    }
}

/**
 * Le schéma Room ne bouge pas (décision Q1) : l'étagère réutilise les colonnes
 * `aiSummary` et `aiLastProcessedAt` de la 0.7.0. Même hachage d'identité, même
 * table : la base reste en version 1, rien n'est effacé, ni à la mise à jour ni
 * en revenant à la 0.7.0.
 */
class RoomSchemaLockTest {
    private val generated: String by lazy {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            for (variant in listOf("debug", "release")) {
                val file = File(folder, "build/generated/ksp/$variant/java/be/cobaltfilms/alphanote/data/AppDatabase_Impl.java")
                if (file.isFile) return@lazy file.readText()
                val nested = File(folder, "app/build/generated/ksp/$variant/java/be/cobaltfilms/alphanote/data/AppDatabase_Impl.java")
                if (nested.isFile) return@lazy nested.readText()
            }
            folder = folder.parentFile
        }
        throw AssertionError("AppDatabase_Impl.java (KSP) introuvable")
    }

    @Test fun identityHashIsThatOf070() {
        // Relevé dans le code généré de la 0.7.0 (v0.7.0, AppDatabase_Impl.java).
        assertTrue(generated.contains("VALUES(42, '13a4ca4a2362210812adb0a660bf0769')"))
    }

    @Test fun tableIsThatOf070() {
        assertTrue(generated.contains(
            "CREATE TABLE IF NOT EXISTS `note` (`id` INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, `uuid` TEXT NOT NULL, `content` TEXT NOT NULL, " +
                "`keyword` TEXT NOT NULL, `title` TEXT NOT NULL, `position` INTEGER NOT NULL, `isPinned` INTEGER NOT NULL, `archived` INTEGER NOT NULL, " +
                "`isDeleted` INTEGER NOT NULL, `deletedAt` INTEGER, `lastSyncedAt` INTEGER, `lastModifiedByDeviceId` TEXT NOT NULL, " +
                "`aiSummary` TEXT NOT NULL, `aiLastProcessedAt` INTEGER, `createdAt` INTEGER NOT NULL, `updatedAt` INTEGER NOT NULL)"
        ))
    }

    @Test fun databaseStaysAtVersion1() {
        assertTrue(generated.contains("new RoomOpenHelper.Delegate(1)"))
    }
}
