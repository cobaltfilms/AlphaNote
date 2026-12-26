package be.cobaltfilms.alphanote.sync

import be.cobaltfilms.alphanote.data.MemoryNoteDao
import be.cobaltfilms.alphanote.data.NoteRepository
import be.cobaltfilms.alphanote.data.ShelfMigrationGate
import be.cobaltfilms.alphanote.domain.ShelfState
import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.services.FakeSharedPreferences
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Étagères et synchro Nextcloud (Lot E, docs/ETAGERES-HORS-CONTENU.md §2 et §8) :
 * le vrai NoteRepository (DAO en mémoire), la vraie passe, un faux serveur.
 */
class ShelfSyncTest {
    private val t0 = 1_800_000_000_000
    private val minute = 60_000L

    /** Un appareil : sa base, son état de synchro, sa migration. */
    private inner class Device(val id: String) {
        val dao = MemoryNoteDao()
        val repository = NoteRepository(dao, deviceIdProvider = { id }, journalPurger = {})
        val prefs = FakeSharedPreferences()
        val migration = ShelfMigrationGate(prefs) { repository.migrateShelves() }
        val state = NextcloudSyncState()
        val source = object : SyncNoteSource {
            override suspend fun getAllIncludingDeleted(): List<Note> = repository.getAllIncludingDeleted()
            override suspend fun mergeFromSync(incoming: CloudNoteDto, lastSyncedAt: Long) = repository.mergeFromSync(incoming, lastSyncedAt)
            override suspend fun markLastSynced(uuid: String, timestamp: Long) = repository.markLastSynced(uuid, timestamp)
            override suspend fun purgeDeleted(cutoff: Long, keep: Set<String>) = repository.purgeDeleted(cutoff, keep)
            override suspend fun removeAttachments(uuid: String) {}
        }

        fun sync(server: FakeNextcloud, now: Long): NextcloudNotesReport = runBlocking {
            migration.ensure() // comme SyncEngine.performSync
            NextcloudNotesPass(server, source, deviceId = id).run(state, now)
        }

        /** La même note que sur l'autre appareil (comme écrite par la 0.7.0, synchronisée). */
        fun insert(uuid: String, content: String, updatedAt: Long, device: String) = runBlocking {
            dao.insert(Note(uuid = uuid, content = content, lastModifiedByDeviceId = device, createdAt = t0, updatedAt = updatedAt).let { it.copy(keyword = it.detectKeyword()) })
        }

        fun note(uuid: String): Note = runBlocking { checkNotNull(repository.getNoteByUuid(uuid)) }
    }

    private val uuidA = "6f1c2d3e-4a5b-4c6d-8e9f-0a1b2c3d4e51"
    private val uuidB = "6f1c2d3e-4a5b-4c6d-8e9f-0a1b2c3d4e52"
    private val uuidC = "6f1c2d3e-4a5b-4c6d-8e9f-0a1b2c3d4e53"

    private fun legacyDto(uuid: String, content: String, updatedAt: Long, device: String = "mac") = CloudNoteDto(
        uuid = uuid, content = content, keyword = "", title = "", position = 0, isPinned = false, archived = false,
        isDeleted = false, deletedAt = null, createdAt = t0, updatedAt = updatedAt, lastModifiedByDeviceId = device
    )

    /** Fichier tel que l'écrit une 0.7.0 : sans les clés d'étagère. */
    private fun FakeNextcloud.putLegacy(dto: CloudNoteDto) {
        val json = JSONObject(CloudJsonCoder.encodeNote(dto)).apply { remove("shelf"); remove("shelfUpdatedAt") }
        putRaw(dto.uuid, json.toString())
    }

    @Test fun afterMigrationOnlyShelvedNotesLeaveAndTheSecondDeviceSendsNothing() {
        val server = FakeNextcloud()
        val phone = Device("android-phone")
        val tablet = Device("android-tablet")
        // Trois notes de la 0.7.0, déjà sur le serveur et sur les deux appareils.
        for (device in listOf(phone, tablet)) {
            device.insert(uuidA, "Tarte\nthème : Cuisine", t0, "mac")
            device.insert(uuidB, "Rappeler Jeanne", t0, "mac")
            device.insert(uuidC, "code\nls -la", t0, "mac")
        }
        server.putLegacy(legacyDto(uuidA, "Tarte\nthème : Cuisine", t0))
        server.putLegacy(legacyDto(uuidB, "Rappeler Jeanne", t0))
        server.putLegacy(legacyDto(uuidC, "code\nls -la", t0).copy(keyword = "code"))

        val first = phone.sync(server, t0 + minute)
        assertEquals("seule la note rangée part", 1, first.sent)
        val sent = checkNotNull(server.note(uuidA))
        assertEquals("Tarte", sent.content)
        assertEquals(t0 + 1, sent.updatedAt)
        assertEquals("mac", sent.lastModifiedByDeviceId)
        assertEquals("Cuisine", sent.shelf?.name)
        assertEquals(t0, sent.shelf?.updatedAt)
        assertNull("les autres restent des fichiers 0.7.0", JSONObject(checkNotNull(server.raw(uuidB))).opt("shelf"))

        server.requests.clear()
        val second = tablet.sync(server, t0 + 2 * minute)
        assertEquals("le deuxième appareil n'envoie rien", 0, second.sent)
        assertEquals("ni ne réécrit sa base", 0, second.received)
        assertFalse(server.requests.any { it.startsWith("PUT $uuidA") })
        assertEquals(phone.note(uuidA).copy(id = 0, lastSyncedAt = null), tablet.note(uuidA).copy(id = 0, lastSyncedAt = null))

        // Passes suivantes : plus rien, des deux côtés.
        assertEquals(0, phone.sync(server, t0 + 3 * minute).sent)
        assertEquals(0, tablet.sync(server, t0 + 4 * minute).sent)
    }

    @Test fun migrationRunsOnceAndIsIdempotent() = runBlocking {
        val phone = Device("android-phone")
        phone.insert(uuidA, "Tarte\nthème : Cuisine", t0, "mac")
        assertEquals(1, phone.migration.ensure())
        assertTrue(phone.prefs.getBoolean(ShelfMigrationGate.KEY, false))
        val once = phone.note(uuidA)
        assertEquals(0, phone.migration.ensure())
        // Rejouée sans le repère (autre processus, repère perdu) : rien ne change.
        assertEquals(0, phone.repository.migrateShelves())
        assertEquals(once, phone.note(uuidA))
        // Lancement suivant (nouveau gardien, même repère) : la passe tourne, et ne change rien.
        var ran = false
        assertEquals(0, ShelfMigrationGate(phone.prefs) { ran = true; phone.repository.migrateShelves() }.ensure())
        assertTrue(ran)
        assertEquals(once, phone.note(uuidA))
    }

    @Test fun aLegacyCopyKeepsTheShelfAndNextcloudGetsItOnce() {
        val server = FakeNextcloud()
        val phone = Device("android-phone")
        phone.insert(uuidA, "Tarte", t0, "mac")
        val shelved = runBlocking { checkNotNull(phone.repository.setShelf(phone.note(uuidA), "Cuisine", now = t0 + 5)) }
        assertEquals(t0, shelved.updatedAt)
        // Une 0.7.0 écrit une version plus récente, sans les clés.
        server.putLegacy(legacyDto(uuidA, "Tarte\nfour 180", t0 + minute))
        val report = phone.sync(server, t0 + 2 * minute)
        assertEquals(1, report.received)
        assertEquals("Tarte\nfour 180", phone.note(uuidA).content)
        assertEquals("Cuisine", phone.note(uuidA).shelfName)
        assertEquals("l'étagère est remise dans le fichier, une fois", 1, report.sent)
        assertEquals("Cuisine", server.note(uuidA)?.shelf?.name)
        assertEquals(0, phone.sync(server, t0 + 3 * minute).sent)
    }

    /**
     * Une 0.11.0 a lu le fichier d'une note du coffre rangée ailleurs et n'a
     * gardé que la date : après la mise à jour, le fichier est relu et le rayon arrive.
     */
    @Test fun vaultShelvesIgnoredByAnOlderVersionAreReadAgain() {
        val server = FakeNextcloud()
        val phone = Device("android-phone")
        val sealed = "vault: Visa\nANVAULT1.AAAAAAAAAAAAAAAAAAAAAA.600000.AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        val dto = legacyDto(uuidA, sealed, t0).copy(keyword = "vault", shelf = ShelfState("Banque", t0 + 5))
        server.put(dto)
        phone.insert(uuidA, sealed, t0, "mac")
        runBlocking { phone.dao.setShelf(phone.note(uuidA).id, "", t0 + 5) }
        phone.state.record(uuidA, server.etag(uuidA), CloudNoteDto.fromNote(phone.note(uuidA)), t0 + 10)
        phone.sync(server, t0 + minute)
        assertEquals("fichier inchangé : pas relu", null, phone.note(uuidA).shelfName)

        runBlocking { phone.state.forgetVaultNotes(phone.repository.getAllIncludingDeleted()) }
        val report = phone.sync(server, t0 + 2 * minute)
        assertEquals(1, report.received)
        assertEquals(0, report.sent)
        assertEquals("Banque", phone.note(uuidA).shelfName)
    }
}
