package be.cobaltfilms.alphanote.sync

import be.cobaltfilms.alphanote.model.Note
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Serveur Nextcloud en mémoire : un fichier JSON et un ETag par note, et les requêtes reçues. */
internal class FakeNextcloud : NextcloudNoteRemote {
    private val files = linkedMapOf<String, Pair<String, String>>()
    private var etagCounter = 0
    val requests = mutableListOf<String>()
    /** Appelé à chaque lecture d'une note, avant la réponse. */
    var onFetch: (suspend (String) -> Unit)? = null
    /** Appelé au prochain envoi de cette note, avant la réponse (un autre appareil l'écrit entre-temps). */
    val beforePut = mutableMapOf<String, suspend () -> Unit>()
    var manifestFails = false

    /** Écrit le fichier d'une note (comme un autre appareil) ; rend son nouvel ETag. */
    fun put(dto: CloudNoteDto): String = write(dto.uuid, CloudJsonCoder.encodeNote(dto))
    fun putRaw(uuid: String, json: String) { write(uuid, json) }
    fun raw(uuid: String): String? = files[uuid]?.first
    fun etag(uuid: String): String? = files[uuid]?.second
    fun note(uuid: String): CloudNoteDto? = files[uuid]?.let { CloudJsonCoder.decodeNote(it.first) }

    private fun write(uuid: String, json: String): String {
        etagCounter += 1
        val etag = "\"e$etagCounter\""
        files[uuid] = json to etag
        return etag
    }

    override suspend fun listNotes(): List<RemoteFileEntry> {
        requests += "PROPFIND"
        return files.map { (uuid, file) -> RemoteFileEntry("/remote.php/dav/files/test/AlphaNote/notes/$uuid.json", file.second) }
    }

    override suspend fun fetchNote(uuid: String): RemoteNotePayload? {
        requests += "GET $uuid"
        onFetch?.invoke(uuid)
        val file = files[uuid] ?: return null
        return RemoteNotePayload(CloudJsonCoder.decodeNote(file.first, expectedUuid = uuid), file.second)
    }

    override suspend fun uploadNote(dto: CloudNoteDto, etag: String?): String? {
        requests += if (etag != null) "PUT ${dto.uuid} If-Match $etag" else "PUT ${dto.uuid}"
        beforePut.remove(dto.uuid)?.invoke()
        if (etag != null && files[dto.uuid]?.second != etag) throw NextcloudClientException.HttpStatus(412)
        return write(dto.uuid, CloudJsonCoder.encodeNote(dto))
    }

    override suspend fun deleteNote(uuid: String) {
        requests += "DELETE $uuid"
        files.remove(uuid)
    }

    override suspend fun deleteAttachments(noteUuid: String) {
        requests += "DELETE attachments/$noteUuid"
    }

    override suspend fun uploadManifest(manifest: ManifestDto) {
        requests += "PUT manifest"
        if (manifestFails) throw NextcloudClientException.HttpStatus(500)
    }
}

/**
 * Passe Nextcloud du téléphone (même scénarios que SyncEngineTests.swift) :
 * faux serveur, base en mémoire, jamais le réseau.
 */
class NextcloudNotesPassTest {
    private val t0 = 1_800_000_000_000
    private val minute = 60_000L
    private val day = 86_400_000L
    private val state = NextcloudSyncState()
    private val local = FakeNotes()

    private fun sync(server: FakeNextcloud, now: Long): NextcloudNotesReport =
        runBlocking { NextcloudNotesPass(server, local, deviceId = "android-test").run(state, now) }

    private fun dto(uuid: String, content: String, updatedAt: Long, device: String = "mac", deleted: Boolean = false) = CloudNoteDto(
        uuid = uuid, content = content, keyword = "", title = "", position = 0, isPinned = false, archived = false,
        isDeleted = deleted, deletedAt = if (deleted) updatedAt else null, createdAt = t0, updatedAt = updatedAt,
        lastModifiedByDeviceId = device
    )

    private fun createLocal(uuid: String, content: String, updatedAt: Long = t0) {
        local.notes += Note(id = local.notes.size + 1L, uuid = uuid, content = content, lastModifiedByDeviceId = "android-test",
            createdAt = t0, updatedAt = updatedAt)
    }

    private fun localNote(uuid: String): Note? = local.notes.singleOrNull { it.uuid == uuid }

    /**
     * Finding nextcloud-sync-1 : une note déjà synchronisée, modifiée,
     * épinglée puis supprimée ici, part au serveur alors que son fichier n'a
     * pas changé — au lieu de n'y arriver jamais.
     */
    @Test fun changesToASyncedNoteAreSentWhileItsFileIsUnchanged() {
        val server = FakeNextcloud()
        createLocal("note-1", "première version")
        sync(server, now = t0 + minute)
        val firstEtag = server.etag("note-1")
        assertNotNull("marquée synchronisée", localNote("note-1")?.lastSyncedAt)

        local.edit("note-1", at = t0 + 2 * minute) { it.copy(content = "deuxième version") }
        server.requests.clear()
        val report = sync(server, now = t0 + 3 * minute)
        assertEquals(1, report.sent)
        assertEquals("deuxième version", server.note("note-1")?.content)
        assertTrue(server.requests.contains("PUT note-1 If-Match $firstEtag"))
        assertFalse(server.requests.contains("GET note-1"))

        local.edit("note-1", at = t0 + 4 * minute) { it.copy(isPinned = true) }
        sync(server, now = t0 + 5 * minute)
        assertEquals(true, server.note("note-1")?.isPinned)

        local.edit("note-1", at = t0 + 6 * minute) { it.copy(isDeleted = true, deletedAt = t0 + 6 * minute) }
        assertEquals(1, sync(server, now = t0 + 7 * minute).sent)
        assertEquals(true, server.note("note-1")?.isDeleted)
    }

    /**
     * Finding nextcloud-sync-3 : une modification arrivée par le Wi-Fi (estampillée
     * synchronisée, lastSyncedAt = maintenant) part aussi vers Nextcloud.
     */
    @Test fun aNoteReceivedOverWiFiIsSentToNextcloud() {
        val server = FakeNextcloud()
        createLocal("note-1", "version du téléphone")
        sync(server, now = t0 + minute)

        val fromTheMac = dto("note-1", "modifiée sur le Mac", updatedAt = t0 + 2 * minute)
        runBlocking { local.mergeFromSync(fromTheMac, lastSyncedAt = t0 + 3 * minute) } // ce que fait LanSyncEngine
        val report = sync(server, now = t0 + 4 * minute)
        assertEquals(1, report.sent)
        // Envoyée par ce téléphone : avec les clés d'étagère (jamais rangée).
        assertEquals(fromTheMac.copy(shelf = be.cobaltfilms.alphanote.domain.ShelfState.NEVER), server.note("note-1"))
    }

    /** Rien n'a changé : une passe ne coûte qu'une liste (ni lecture, ni envoi, ni manifeste). */
    @Test fun anIdlePassOnlyListsTheFolder() {
        val server = FakeNextcloud()
        createLocal("note-1", "a")
        server.put(dto("note-2", "b", updatedAt = t0))
        val first = sync(server, now = t0 + minute)
        assertEquals(1, first.sent)
        assertEquals(1, first.received)
        assertTrue(server.requests.contains("PUT manifest"))

        server.requests.clear()
        val idle = sync(server, now = t0 + 2 * minute)
        assertEquals(listOf("PROPFIND"), server.requests)
        assertFalse(idle.changedAnything)
    }

    /** Un fichier illisible est compté et laissé tel quel : la version d'ici ne l'écrase jamais sans l'avoir lu. */
    @Test fun anUnreadableFileIsSkippedAndNeverOverwritten() {
        val server = FakeNextcloud()
        server.put(dto("note-1", "un", updatedAt = t0))
        server.putRaw("note-2", """{"uuid":"note-2","content":""")
        server.put(dto("note-3", "trois", updatedAt = t0))
        createLocal("note-2", "copie d'ici", updatedAt = t0 + minute)

        val report = sync(server, now = t0 + 2 * minute)
        assertEquals(1, report.skipped)
        assertEquals("un", localNote("note-1")?.content)
        assertEquals("trois", localNote("note-3")?.content)
        assertEquals("""{"uuid":"note-2","content":""", server.raw("note-2"))
        assertFalse(server.requests.any { it.startsWith("PUT note-2") })

        server.requests.clear()
        assertEquals(1, sync(server, now = t0 + 3 * minute).skipped)
        assertEquals(listOf("PROPFIND", "GET note-2"), server.requests)
    }

    /** Finding nextcloud-sync-7 : une ligne tapée pendant le téléchargement n'est pas remplacée par la version du serveur. */
    @Test fun anEditMadeDuringTheDownloadIsKept() {
        val server = FakeNextcloud()
        createLocal("note-1", "début")
        sync(server, now = t0 + minute)
        server.put(dto("note-1", "version du Mac", updatedAt = t0 + 2 * minute))
        server.onFetch = { uuid ->
            if (uuid == "note-1") local.edit("note-1", at = t0 + 3 * minute) { it.copy(content = "début\nligne tapée pendant la synchro") }
        }

        sync(server, now = t0 + 4 * minute)
        assertEquals("début\nligne tapée pendant la synchro", localNote("note-1")?.content)
        assertEquals("début\nligne tapée pendant la synchro", server.note("note-1")?.content)
    }

    /**
     * Finding nextcloud-sync-A1 : le fichier change entre la lecture et l'envoi
     * (412) ; il est relu et fusionné, jamais écrasé sans condition.
     */
    @Test fun aConflictOnUploadIsMergedNeverOverwritten() {
        val server = FakeNextcloud()
        createLocal("note-1", "v1")
        sync(server, now = t0 + minute)

        local.edit("note-1", at = t0 + 2 * minute) { it.copy(content = "v2 du téléphone") }
        server.beforePut["note-1"] = { server.put(dto("note-1", "v3 du Mac", updatedAt = t0 + 3 * minute)) }
        server.requests.clear()
        val report = sync(server, now = t0 + 4 * minute)
        assertEquals(1, report.received)
        assertEquals("v3 du Mac", server.note("note-1")?.content)
        assertEquals("v3 du Mac", localNote("note-1")?.content)
        assertFalse(server.requests.contains("PUT note-1"))

        local.edit("note-1", at = t0 + 5 * minute) { it.copy(content = "v4 du téléphone") }
        var concurrentEtag: String? = null
        server.beforePut["note-1"] = { concurrentEtag = server.put(dto("note-1", "v5 plus ancienne", updatedAt = t0 + 30_000)) }
        server.requests.clear()
        sync(server, now = t0 + 6 * minute)
        assertEquals("v4 du téléphone", server.note("note-1")?.content)
        assertTrue(server.requests.toString(), server.requests.contains("PUT note-1 If-Match $concurrentEtag"))
        assertFalse(server.requests.contains("PUT note-1"))
    }

    /** Finding nextcloud-sync-16 : une suppression reçue efface les pièces jointes ici, la purge aussi. */
    @Test fun aDeletionReceivedRemovesTheAttachments() {
        val server = FakeNextcloud()
        createLocal("note-1", "mémo vocal")
        createLocal("note-2", "photo")
        sync(server, now = t0 + minute)

        server.put(dto("note-1", "mémo vocal", updatedAt = t0 + 2 * minute, deleted = true))
        sync(server, now = t0 + 3 * minute)
        assertTrue(localNote("note-1")!!.isDeleted)
        assertEquals(listOf("note-1"), local.removedAttachments)

        local.edit("note-2", at = t0 + 4 * minute) { it.copy(isDeleted = true, deletedAt = t0 + 4 * minute) }
        sync(server, now = t0 + 5 * minute)
        val report = sync(server, now = t0 + 40 * day)
        assertEquals(2, report.purged)
        assertNull(localNote("note-2"))
        assertNull(server.note("note-2"))
        assertEquals(listOf("note-1", "note-1", "note-2"), local.removedAttachments)
        assertTrue(state.etags.isEmpty())
    }

    /**
     * Première synchro après la mise à jour : l'ETagStore des versions
     * précédentes n'a pas d'empreintes, chaque note est relue une fois, et la
     * modification que le serveur n'avait jamais reçue y part.
     */
    @Test fun theFirstRunAfterTheUpdateRepairsTheServer() {
        val server = FakeNextcloud()
        val etag = server.put(dto("note-1", "ancienne version", updatedAt = t0))
        createLocal("note-1", "version récente", updatedAt = t0 + minute)
        local.markLastSyncedNow("note-1", t0 + minute)
        state.etags["note-1"] = etag

        sync(server, now = t0 + 2 * minute)
        assertTrue(server.requests.contains("GET note-1"))
        assertEquals("version récente", server.note("note-1")?.content)
        assertNotNull(state.signatures["note-1"])
    }

    /** Finding nextcloud-sync-15 : l'échec du manifeste n'empêche pas la synchro d'aboutir. */
    @Test fun aManifestFailureDoesNotFailThePass() {
        val server = FakeNextcloud()
        server.manifestFails = true
        createLocal("note-1", "a")
        assertEquals(1, sync(server, now = t0 + minute).sent)
        assertTrue(server.requests.contains("PUT manifest"))
    }

    private fun FakeNotes.markLastSyncedNow(uuid: String, at: Long) = runBlocking { markLastSynced(uuid, at) }

    // ---- Durcissement (vague 1) : mêmes scénarios que SyncEngineTests.swift ----

    /**
     * w1-s2 : une suppression de plus de 30 jours dont le fichier distant n'a
     * pas pu être lu ne l'efface pas, et sa ligne reste jusqu'à ce qu'il le soit.
     */
    @Test fun anExpiredTombstoneOfAnUnreadableFileIsNotPurged() {
        val server = FakeNextcloud()
        val now = t0 + 100 * day
        server.putRaw("note-1", "{\"uuid\":\"note-1\",\"content\":")
        local.notes += dto("note-1", "x", updatedAt = now - 40 * day, deleted = true).toNote(1, lastSyncedAt = null)
        local.notes += dto("note-2", "y", updatedAt = now - 40 * day, deleted = true).toNote(2, lastSyncedAt = null)

        val report = sync(server, now)
        assertEquals(1, report.skipped)
        assertEquals("fichier illisible jamais effacé", "{\"uuid\":\"note-1\",\"content\":", server.raw("note-1"))
        assertFalse(server.requests.contains("DELETE note-1"))
        assertNotNull("la ligne attend que le fichier se lise", localNote("note-1"))
        assertNull("les autres suppressions expirées sont purgées", localNote("note-2"))
    }

    /** w1-s2, côté base : la purge garde les notes demandées (NoteRepository → NoteDao). */
    @Test fun thePurgeKeepsTheNotesItIsAskedToKeep() = runBlocking {
        val dao = be.cobaltfilms.alphanote.data.MemoryNoteDao()
        val repository = be.cobaltfilms.alphanote.data.NoteRepository(dao, deviceIdProvider = { "android-test" }, journalPurger = {})
        val now = t0 + 100 * day
        dao.insert(dto("garde", "x", updatedAt = now - 40 * day, deleted = true).toNote(null, lastSyncedAt = null))
        dao.insert(dto("purge", "y", updatedAt = now - 40 * day, deleted = true).toNote(null, lastSyncedAt = null))
        dao.insert(dto("recente", "z", updatedAt = now - 2 * day, deleted = true).toNote(null, lastSyncedAt = null))
        repository.purgeDeleted(now - 30 * day, keep = setOf("garde"))
        assertEquals(setOf("garde", "recente"), dao.getAllIncludingDeleted().map { it.uuid }.toSet())
        repository.purgeDeleted(now - 30 * day)
        assertEquals(setOf("recente"), dao.getAllIncludingDeleted().map { it.uuid }.toSet())
    }

    /**
     * w1-s1 : filet de sécurité. Une note sécurisée dont le texte n'est pas
     * chiffré ne part jamais au serveur ; scellée, ou réduite à son titre, elle part.
     */
    @Test fun unsealedVaultTextNeverLeavesForNextcloud() {
        val server = FakeNextcloud()
        createLocal("coffre-clair", "vault: Banque\ncode 1234")
        createLocal("coffre-titre", "vault: Idées")
        val salt = be.cobaltfilms.alphanote.vault.VaultEnvelope.randomSalt()
        val key = be.cobaltfilms.alphanote.vault.VaultEnvelope.deriveKey("mot de passe de test", salt, iterations = 100_000)
        val sealed = be.cobaltfilms.alphanote.vault.VaultEnvelope.seal("vault: Banque\ncode 1234", key, salt, iterations = 100_000)
        createLocal("coffre-scelle", sealed)

        val report = sync(server, now = t0 + minute)
        assertEquals(1, report.withheld)
        assertNull(server.raw("coffre-clair"))
        assertFalse(server.requests.any { it.contains("coffre-clair") })
        assertNotNull(server.note("coffre-titre"))
        assertNotNull(server.note("coffre-scelle"))
        assertTrue(SyncEngine.withheldMessage(1).contains("coffre"))

        // Scellée plus tard : elle part à la passe suivante.
        local.edit("coffre-clair", at = t0 + 2 * minute) { it.copy(content = sealed) }
        assertEquals(0, sync(server, now = t0 + 3 * minute).withheld)
        assertNotNull(server.note("coffre-clair"))
    }

    /**
     * w1-s1 : même filet pour la version qui l'emporte après un 412. Pendant
     * l'envoi, le fichier change (412) et la ligne d'ici aussi, en clair (écrite
     * par un autre chemin) : relue, c'est elle qui serait renvoyée. Elle reste ici.
     */
    @Test fun unsealedVaultTextIsWithheldAfterAConflictToo() {
        val server = FakeNextcloud()
        createLocal("coffre", "vault: Banque")
        sync(server, now = t0 + minute)
        server.requests.clear()
        local.edit("coffre", at = t0 + 2 * minute) { it.copy(content = "vault: Comptes") }
        server.beforePut["coffre"] = {
            server.put(dto("coffre", "vault: Banque", updatedAt = t0 + 90_000))
            local.edit("coffre", at = t0 + 150_000) { it.copy(content = "vault: Comptes\ncode 1234") }
        }
        val report = sync(server, now = t0 + 3 * minute)
        assertEquals(1, report.withheld)
        assertEquals("un seul envoi, celui refusé par le 412", 1, server.requests.count { it.startsWith("PUT coffre") })
        assertFalse(server.note("coffre")!!.content.contains("1234"))
    }

    /**
     * w1-s8 : la base est revenue à une version plus ancienne que celle
     * échangée (sauvegarde restaurée) : le fichier est relu, la version plus
     * récente revient ici, rien n'écrase le serveur.
     */
    @Test fun anOlderLocalCopyNeverOverwritesTheServer() {
        val server = FakeNextcloud()
        createLocal("note-1", "v1")
        sync(server, now = t0 + minute)
        val backup = localNote("note-1")!!
        local.edit("note-1", at = t0 + 2 * minute) { it.copy(content = "v2") }
        sync(server, now = t0 + 3 * minute)
        assertEquals("v2", server.note("note-1")?.content)

        // Restauration : la ligne redevient celle de la sauvegarde (texte, dates, dernière synchro).
        local.notes[local.notes.indexOfFirst { it.uuid == "note-1" }] = backup
        server.requests.clear()
        sync(server, now = t0 + 4 * minute)
        assertEquals("le serveur garde la version la plus récente", "v2", server.note("note-1")?.content)
        assertFalse(server.requests.toString(), server.requests.any { it.startsWith("PUT note-1") })
        assertEquals("v2", localNote("note-1")?.content)

        // Une modification ordinaire part toujours sans relire le fichier.
        local.edit("note-1", at = t0 + 5 * minute) { it.copy(content = "v3") }
        server.requests.clear()
        sync(server, now = t0 + 6 * minute)
        assertEquals("v3", server.note("note-1")?.content)
        assertFalse(server.requests.contains("GET note-1"))
    }

    /** La version échangée : une copie restaurée est reconnue, pas une modification faite ici (même datée plus tôt). */
    @Test fun anExchangedVersionTellsARestoredCopyFromALocalEdit() {
        val exchange = NextcloudSyncState()
        exchange.record("note-1", "\"e1\"", dto("note-1", "x", updatedAt = t0), at = t0 + 30_000)
        assertTrue(exchange.isStaleCopy("note-1", updatedAt = t0 - 1, lastSyncedAt = t0 - 60_000))
        assertTrue(exchange.isStaleCopy("note-1", updatedAt = t0 - 1, lastSyncedAt = null))
        assertFalse(exchange.isStaleCopy("note-1", updatedAt = t0 - 1, lastSyncedAt = t0 + 30_000))
        assertFalse(exchange.isStaleCopy("note-1", updatedAt = t0, lastSyncedAt = null))
        exchange.forget("note-1")
        assertTrue(exchange.versions.isEmpty())
    }
}
