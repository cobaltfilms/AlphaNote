package be.cobaltfilms.alphanote.sync

import android.content.Context
import be.cobaltfilms.alphanote.data.NoteRepository
import be.cobaltfilms.alphanote.data.ShelfMigration
import be.cobaltfilms.alphanote.domain.NoteAttachments
import be.cobaltfilms.alphanote.domain.NoteIdentifier
import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.services.DeviceIdentity
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import org.json.JSONObject
import java.io.IOException
import java.net.UnknownHostException

enum class SyncRunTrigger {
    STARTUP,
    MANUAL,
    SCHEDULED
}

sealed class SyncRunState {
    object Idle : SyncRunState()
    object Syncing : SyncRunState()
    object TestingConnection : SyncRunState()
    object BackingUp : SyncRunState()
    object Restoring : SyncRunState()
    data class Success(val timestamp: Long) : SyncRunState()
    data class Error(val message: String) : SyncRunState()
}

class SyncConfigurationException(message: String) : Exception(message)

class SyncEngine(
    private val context: Context,
    private val repository: NoteRepository,
    private val settingsRepository: SyncSettingsRepository
) {
    private val appContext = context.applicationContext
    /** Une passe à la fois dans le processus, même lancée hors de l'app ([syncOnce]). */
    private val gate = sharedGate
    private var schedulerJob: Job? = null

    private val _state = MutableStateFlow<SyncRunState>(SyncRunState.Idle)
    val state: StateFlow<SyncRunState> = _state.asStateFlow()

    private var retryJob: Job? = null
    private val etagStore = ETagStore(context.applicationContext)
    private val signatureStore = ETagStore(context.applicationContext, name = "alphanote_sync_signatures")
    private val versionStore = ETagStore(context.applicationContext, name = "alphanote_sync_versions")
    /** Comptes dont les notes du coffre ont été relues avec leur rayon. */
    private val vaultShelvesRead = context.applicationContext.getSharedPreferences("alphanote_sync_vault_shelves", Context.MODE_PRIVATE)
    private val notes = RepositoryNoteSource(context.applicationContext, repository)
    private val attachmentSync = AttachmentSync(context.applicationContext)
    private var engineScope: CoroutineScope? = null
    private val localChange = LocalChangeDebounce(LOCAL_CHANGE_DEBOUNCE_MS) {
        if (settingsRepository.currentSettings().syncEnabled) runSync(SyncRunTrigger.SCHEDULED)
    }

    /** Une modification locale : synchro 30 s plus tard (regroupe les frappes). */
    fun notifyLocalChange() {
        localChange.schedule(engineScope ?: return)
    }

    /**
     * L'app passe en arrière-plan : la modification qui attendait son délai de
     * 30 s part tout de suite, tant qu'Android laisse encore l'app tourner.
     */
    fun onBackground() {
        localChange.flush(engineScope ?: return)
    }

    fun start(scope: CoroutineScope) {
        engineScope = scope
        if (schedulerJob != null) return

        // Seuls « activée » et l'intervalle relancent la boucle : l'heure de
        // dernière synchro change aussi ces réglages, et relançait une synchro
        // complète juste après chaque synchro (en annulant celle en cours).
        schedulerJob = scope.launch {
            settingsRepository.settings
                .map { it.syncEnabled to it.syncIntervalMinutes }
                .distinctUntilChanged()
                .collectLatest { (enabled, interval) ->
                    if (!enabled) return@collectLatest
                    runSync(SyncRunTrigger.STARTUP)
                    while (isActive) {
                        delay(TimeUnit.MINUTES.toMillis(interval.toLong()))
                        runSync(SyncRunTrigger.SCHEDULED)
                    }
                }
        }
    }

    /** L'app revient au premier plan : on rattrape tout de suite ce qui a changé. */
    fun onForeground() {
        val scope = engineScope ?: return
        scope.launch { if (settingsRepository.currentSettings().syncEnabled) runSync(SyncRunTrigger.SCHEDULED) }
    }

    /** Rend la main quand la passe demandée est faite (après celle en cours s'il y en a une). */
    suspend fun runManualSync() {
        runSync(SyncRunTrigger.MANUAL)
        (state.value as? SyncRunState.Error)?.let { throw SyncConfigurationException(it.message) }
    }

    suspend fun testConnection() {
        gate.exclusive {
            _state.value = SyncRunState.TestingConnection
            try {
                makeClient().testConnection()
                _state.value = SyncRunState.Success(System.currentTimeMillis())
            } catch (error: Exception) {
                _state.value = SyncRunState.Error(error.message ?: "Connexion Nextcloud impossible.")
                throw error
            }
        }
    }

    suspend fun createBackup(): String {
        return gate.exclusive {
            _state.value = SyncRunState.BackingUp
            try {
                ShelfMigration.ensure(appContext, repository)
                val now = System.currentTimeMillis()
                val backup = BackupDto(
                    deviceId = DeviceIdentity.currentDeviceId(appContext),
                    exportedAt = now,
                    // Même filet que la synchro : une note sécurisée en clair ne part pas.
                    notes = repository.getAllIncludingDeleted().map { CloudNoteDto.fromNote(it) }.filterNot { it.exposesVaultText }
                )
                val filename = makeClient().uploadBackup(backup)
                settingsRepository.markLastBackup(now)
                _state.value = SyncRunState.Success(now)
                filename
            } catch (error: Exception) {
                _state.value = SyncRunState.Error(error.message ?: "Backup Nextcloud impossible.")
                throw error
            }
        }
    }

    /** Rend le nombre de notes restaurées ([BackupRestore]). */
    suspend fun restoreLatestBackup(): Int {
        val restored = gate.exclusive {
            _state.value = SyncRunState.Restoring
            try {
                ShelfMigration.ensure(appContext, repository)
                val now = System.currentTimeMillis()
                val backup = makeClient().fetchLatestBackup()
                val local = repository.getAllIncludingDeleted().associateBy { it.uuid }
                val count = BackupRestore.plan(backup.notes, local, DeviceIdentity.currentDeviceId(appContext), now)
                    .count { repository.mergeFromSync(it, lastSyncedAt = null)?.written == true }
                settingsRepository.markLastRestore(now)
                _state.value = SyncRunState.Success(now)
                count
            } catch (error: Exception) {
                _state.value = SyncRunState.Error(error.message ?: "Restauration Nextcloud impossible.")
                throw error
            }
        }
        // Les notes restaurées partent au serveur sans attendre l'intervalle.
        if (restored > 0) notifyLocalChange()
        return restored
    }

    /**
     * Une passe à la fois. Manuelle : attend celle en cours, puis fait la
     * sienne. Automatique : si une passe tourne, elle sera refaite juste après
     * (comme macOS), au lieu d'être oubliée.
     */
    private suspend fun runSync(trigger: SyncRunTrigger) {
        if (trigger == SyncRunTrigger.MANUAL) {
            gate.runAfterCurrent { performSync() }
        } else {
            gate.runOrQueue { performSync() }
        }
    }

    /**
     * Même logique que macOS (SyncEngine.syncNotes), en plus d'une passe de
     * pièces jointes : voir [NextcloudNotesPass]. Une coupure réseau arrête la
     * synchro et en relance une 30 s plus tard.
     */
    private suspend fun performSync() {
        _state.value = SyncRunState.Syncing

        try {
            // Jamais de synchro avant le passage aux étagères (une fois par appareil),
            // même lancée hors de l'app ([syncOnce]).
            ShelfMigration.ensure(appContext, repository)
            val settings = settingsRepository.currentSettings()
            val client = makeClient()
            val etagScope = "${settings.nextcloudUsername.trim()}@${settings.nextcloudServerUrl.trim()}"
            val syncState = NextcloudSyncState(etagStore.load(etagScope), signatureStore.load(etagScope), versionStore.load(etagScope))
            val rereadVault = !vaultShelvesRead.getBoolean(etagScope, false)
            if (rereadVault) syncState.forgetVaultNotes(repository.getAllIncludingDeleted())
            val syncTimestamp = System.currentTimeMillis()
            val pass = NextcloudNotesPass(client, notes, DeviceIdentity.currentDeviceId(appContext)) { progress ->
                saveState(etagScope, progress) // progression gardée si on est coupé
            }
            val report = try {
                pass.run(syncState, syncTimestamp)
            } finally {
                saveState(etagScope, syncState)
            }
            if (rereadVault) vaultShelvesRead.edit().putBoolean(etagScope, true).apply()

            settingsRepository.markLastSync(syncTimestamp)
            // Les notes reçues portent peut-être des rappels : on reprogramme les alarmes
            // (sans jamais faire échouer la synchro) ; minuteurs des notes changées ailleurs arrêtés.
            be.cobaltfilms.alphanote.reminders.ReminderScheduler.afterSync(appContext, repository)

            // Pièces jointes, après les notes : un échec ici est compté, jamais
            // propagé — la synchro des notes est déjà faite.
            val attachments = attachmentSync.run(client, repository.getAllIncludingDeleted(), etagScope)
            _state.value = when {
                report.withheld > 0 -> SyncRunState.Error(withheldMessage(report.withheld))
                report.skipped > 0 -> SyncRunState.Error("Synchronisation faite, mais ${report.skipped} note(s) illisible(s) ou refusée(s) par le serveur ont été ignorées.")
                attachments.failed > 0 -> SyncRunState.Error("Notes synchronisées, mais ${attachments.failed} pièce(s) jointe(s) n'ont pas pu être envoyées ou reçues. Nouvel essai à la prochaine synchro.")
                else -> SyncRunState.Success(syncTimestamp)
            }
        } catch (error: CancellationException) {
            _state.value = SyncRunState.Idle
            throw error
        } catch (error: Exception) {
            _state.value = SyncRunState.Error(describe(error))
            if (error.isNetworkFailure()) scheduleRetry()
        }
    }

    private fun saveState(scope: String, state: NextcloudSyncState) {
        etagStore.save(scope, state.etags)
        signatureStore.save(scope, state.signatures)
        versionStore.save(scope, state.versions)
    }

    /** Coupure réseau : nouvel essai dans 30 s (tant que l'app tourne). */
    private fun scheduleRetry() {
        val scope = engineScope ?: return
        retryJob?.cancel()
        retryJob = scope.launch {
            delay(NETWORK_RETRY_MS)
            if (settingsRepository.currentSettings().syncEnabled) runSync(SyncRunTrigger.SCHEDULED)
        }
    }

    private fun describe(error: Exception): String = when {
        error is UnknownHostException || error.cause is UnknownHostException ->
            "Serveur injoignable (pas de réseau, ou l'app était en arrière-plan). Nouvel essai dans 30 s."
        error.isNetworkFailure() -> "Connexion au serveur interrompue. Nouvel essai dans 30 s."
        else -> error.message ?: "Synchronisation Nextcloud impossible."
    }

    private fun Throwable.isNetworkFailure(): Boolean =
        this is IOException || cause is IOException

    private suspend fun makeClient(): NextcloudWebDavClient {
        val settings = settingsRepository.currentSettings()
        val serverUrl = settings.nextcloudServerUrl.trim()
        val username = settings.nextcloudUsername.trim()
        val password = settingsRepository.readPassword().orEmpty()

        if (serverUrl.isBlank()) throw SyncConfigurationException("URL du serveur Nextcloud manquante.")
        if (username.isBlank()) throw SyncConfigurationException("Identifiant Nextcloud manquant.")
        if (password.isBlank()) throw SyncConfigurationException("Mot de passe applicatif Nextcloud manquant.")

        return NextcloudWebDavClient(serverUrl, username, password)
    }

    companion object {
        private val sharedGate = SyncRunGate()

        /**
         * Une passe tout de suite, sans écran (bouton d'une notification :
         * « Arrêter » d'un rappel ou d'une alarme répétée), pour que l'arrêt
         * gagne les autres appareils sans attendre l'ouverture de l'app. Rien
         * si la synchro est désactivée. Si une passe tourne déjà (l'app), elle
         * sera refaite juste après elle, comme une modification locale.
         */
        suspend fun syncOnce(context: Context) {
            val app = context.applicationContext
            val settings = SyncSettingsRepository(app)
            if (!settings.currentSettings().syncEnabled) return
            SyncEngine(app, NoteRepository(app), settings).runSync(SyncRunTrigger.SCHEDULED)
        }

        private const val LOCAL_CHANGE_DEBOUNCE_MS = 30_000L
        private const val NETWORK_RETRY_MS = 30_000L

        /** Même texte que macOS (SyncEngine.withheldMessage). */
        fun withheldMessage(count: Int): String =
            "Synchronisation faite, mais $count note(s) sécurisée(s) dont le texte n'était pas chiffré sont restées sur cet appareil. Ouvrez le coffre pour les chiffrer : elles partiront ensuite."
    }
}

/** Ce dont une passe de notes a besoin sur le serveur Nextcloud (abstrait pour les tests). */
interface NextcloudNoteRemote {
    suspend fun listNotes(): List<RemoteFileEntry>
    suspend fun fetchNote(uuid: String): RemoteNotePayload?
    suspend fun uploadNote(dto: CloudNoteDto, etag: String?): String?
    suspend fun deleteNote(uuid: String)
    suspend fun deleteAttachments(noteUuid: String)
    suspend fun uploadManifest(manifest: ManifestDto)
}

/**
 * Ce que le serveur avait de chaque note la dernière fois que ce téléphone a
 * lu ou écrit son fichier, par compte : l'ETag du fichier, et l'empreinte
 * ([CloudNoteDto.syncSignature]) de la version d'ici qui lui correspond. Une
 * note dont le fichier n'a pas changé n'est envoyée que si son empreinte a
 * changé ici depuis, quelle qu'en soit la cause (modification, suppression,
 * épingle, synchro Wi-Fi). lastSyncedAt, que la synchro Wi-Fi écrit aussi,
 * n'entre plus dans la décision. Même règle que macOS (NextcloudSyncState).
 */
class NextcloudSyncState(
    val etags: MutableMap<String, String> = mutableMapOf(),
    val signatures: MutableMap<String, String> = mutableMapOf(),
    /**
     * La version échangée : « updatedAt/moment de l'échange » (ms). Une ligne
     * d'ici plus ancienne que cette version et que la synchro n'a pas touchée
     * depuis l'échange (base restaurée d'une sauvegarde) n'est pas envoyée
     * sur la foi de son empreinte : le fichier est relu et les vraies copies
     * comparées. Absente (état d'une version précédente) : pas de contrôle.
     * Même règle que macOS (NextcloudSyncState.versions).
     */
    val versions: MutableMap<String, String> = mutableMapOf()
) {
    /** Sans ETag, rien n'est retenu : la note sera relue à la prochaine synchro. */
    fun record(uuid: String, etag: String?, signature: String) {
        if (etag.isNullOrEmpty()) return forget(uuid)
        etags[uuid] = etag
        signatures[uuid] = signature
        versions.remove(uuid)
    }

    /** Comme [record], avec la date de cette version et celle de l'échange ([at], aussi le lastSyncedAt écrit ici). */
    fun record(uuid: String, etag: String?, version: CloudNoteDto, at: Long) {
        record(uuid, etag, version.syncSignature())
        if (etags[uuid] != null) versions[uuid] = "${version.updatedAt}/$at"
    }

    /**
     * La ligne d'ici est-elle une copie plus ancienne que la version échangée,
     * revenue sans passer par la synchro (restauration) ? Une modification
     * faite ici après l'échange garde le lastSyncedAt de l'échange : elle n'est
     * pas concernée, même datée plus tôt (horloges décalées entre appareils).
     */
    fun isStaleCopy(uuid: String, updatedAt: Long, lastSyncedAt: Long?): Boolean {
        val parts = versions[uuid]?.split("/") ?: return false
        val exchangedUpdatedAt = parts.getOrNull(0)?.toLongOrNull() ?: return false
        val exchangedAt = parts.getOrNull(1)?.toLongOrNull() ?: return false
        return updatedAt < exchangedUpdatedAt && (lastSyncedAt ?: 0) < exchangedAt
    }

    fun forget(uuid: String) {
        etags.remove(uuid)
        signatures.remove(uuid)
        versions.remove(uuid)
    }

    /**
     * Jusqu'à la 0.11.0, le rayon reçu pour une note du coffre était ignoré
     * ici, et son fichier retenu comme lu : il ne serait plus jamais relu. Une
     * fois par compte, ces fichiers le sont donc de nouveau.
     */
    fun forgetVaultNotes(notes: List<Note>) {
        for (note in notes) if (note.isVault) forget(note.uuid)
    }
}

/** Bilan d'une passe de notes. */
data class NextcloudNotesReport(
    /** Notes reçues du serveur et enregistrées ici. */
    val received: Int = 0,
    /** Notes envoyées au serveur. */
    val sent: Int = 0,
    /** Notes illisibles sur le serveur, ou refusées par lui : laissées telles quelles. */
    val skipped: Int = 0,
    /** Suppressions de plus de 30 jours retirées du serveur et d'ici. */
    val purged: Int = 0,
    /** Notes sécurisées dont le texte n'est pas chiffré : gardées ici, jamais envoyées. */
    val withheld: Int = 0
) {
    val changedAnything: Boolean get() = received > 0 || sent > 0 || purged > 0
}

/**
 * Une passe de notes avec le serveur (même logique que SyncEngine.syncNotes sur macOS) :
 *  · seules les notes dont le fichier a changé sur le serveur sont lues, 8 à
 *    la fois, puis fusionnées une à une ([SyncNoteSource.mergeFromSync]) ;
 *    l'état est remis à [saveProgress] après chaque lot : une synchro
 *    interrompue (écran éteint, réseau coupé) ne repart pas de zéro ;
 *  · une note illisible est ignorée et comptée, sans bloquer les autres, et
 *    son fichier n'est jamais écrasé sans avoir été lu ;
 *  · une note est envoyée quand elle l'emporte sur la copie du serveur, ou, si
 *    le fichier n'a pas changé, quand elle a changé ici depuis le dernier
 *    échange ([NextcloudSyncState]) ;
 *  · les suppressions de plus de 30 jours quittent le serveur, puis la base ;
 *  · le manifeste n'est réécrit que si quelque chose a changé.
 */
class NextcloudNotesPass(
    private val remote: NextcloudNoteRemote,
    private val notes: SyncNoteSource,
    private val deviceId: String,
    private val saveProgress: (NextcloudSyncState) -> Unit = {}
) {
    private sealed class Fetch {
        class Found(val payload: RemoteNotePayload) : Fetch()
        object Absent : Fetch()
        object Unreadable : Fetch()
    }

    private enum class Upload { SENT, NOT_NEEDED, REFUSED, WITHHELD }

    suspend fun run(state: NextcloudSyncState, now: Long): NextcloudNotesReport {
        var received = 0
        var sent = 0
        var skipped = 0
        var purged = 0
        var withheld = 0

        val entries = remote.listNotes()
        val localRows = notes.getAllIncludingDeleted().associateBy { it.uuid }
        val listed = mutableSetOf<String>()
        /** ETag de chaque fichier distant tel qu'on le connaît maintenant. */
        val remoteEtags = mutableMapOf<String, String>()
        /** Copies du serveur lues pendant cette passe. */
        val copies = mutableMapOf<String, CloudNoteDto>()
        val unreadable = mutableSetOf<String>()
        val toFetch = mutableListOf<Pair<String, String?>>()

        for (entry in entries) {
            val uuid = SyncMergePolicy.uuidFromRemoteHref(entry.href) ?: continue
            if (!listed.add(uuid)) continue
            val etag = entry.etag
            val row = localRows[uuid]
            if (etag != null && state.etags[uuid] == etag && state.signatures[uuid] != null && row != null &&
                !state.isStaleCopy(uuid, row.updatedAt, row.lastSyncedAt)) {
                remoteEtags[uuid] = etag // inchangé depuis notre dernier échange : pas relu
            } else {
                toFetch += uuid to etag
            }
        }

        /** Fusionne la copie du serveur ; l'état retient le fichier dès que serveur et base sont d'accord. */
        suspend fun apply(copy: CloudNoteDto, etag: String?): SyncMergeResult? {
            val merged = notes.mergeFromSync(copy, now) ?: return null
            if (merged.written) received++
            // Supprimée ailleurs : ses pièces jointes ne restent pas sur ce téléphone.
            if (merged.deletedHere) notes.removeAttachments(copy.uuid)
            if (!SyncMergePolicy.shouldUploadLocal(merged.stored, copy, SyncMergePolicy.ShelfUploadPolicy.NEXTCLOUD)) state.record(copy.uuid, etag, merged.stored, now)
            return merged
        }

        for (chunk in toFetch.chunked(DOWNLOAD_PARALLELISM)) {
            val results = coroutineScope { chunk.map { (uuid, _) -> async { fetch(uuid) } }.awaitAll() }
            for ((item, result) in chunk.zip(results)) {
                val (uuid, listedEtag) = item
                val payload = when (result) {
                    is Fetch.Found -> result.payload
                    // Disparue entre la liste et la lecture, ou pas à son nom : comme absente.
                    Fetch.Absent -> continue
                    // JSON abîmé, autre format : ignorée et comptée, jamais écrasée sans avoir été lue.
                    Fetch.Unreadable -> {
                        unreadable += uuid
                        skipped++
                        continue
                    }
                }
                // L'ETag de la liste d'abord : c'est à lui que la prochaine liste sera comparée.
                val etag = listedEtag ?: payload.etag
                etag?.let { remoteEtags[uuid] = it }
                copies[uuid] = payload.dto
                if (apply(payload.dto, etag) == null) skipped++
            }
            saveProgress(state)
        }

        /**
         * Envoie avec If-Match [etag] (null : nouveau fichier). Si le fichier a
         * changé depuis notre lecture (412), il est relu et fusionné, et la note
         * d'ici n'est renvoyée que si elle l'emporte encore : jamais d'écrasement
         * sans condition d'une version qu'on n'a pas lue.
         */
        suspend fun upload(local: CloudNoteDto, etag: String?): Upload {
            var dto = local
            var ifMatch = etag
            for (attempt in 0..1) {
                try {
                    val newEtag = remote.uploadNote(dto, ifMatch)
                    notes.markLastSynced(dto.uuid, now)
                    state.record(dto.uuid, newEtag, dto, now)
                    return Upload.SENT
                } catch (error: NextcloudClientException.HttpStatus) {
                    if (error.code != 412 || attempt > 0) return Upload.REFUSED
                    val payload = when (val fetched = fetch(dto.uuid)) {
                        is Fetch.Found -> fetched.payload
                        Fetch.Absent -> {
                            ifMatch = null // le fichier a disparu entre-temps : la note d'ici le recrée
                            continue
                        }
                        Fetch.Unreadable -> return Upload.REFUSED
                    }
                    val merged = apply(payload.dto, payload.etag) ?: return Upload.REFUSED
                    if (!SyncMergePolicy.shouldUploadLocal(merged.stored, payload.dto, SyncMergePolicy.ShelfUploadPolicy.NEXTCLOUD)) return Upload.NOT_NEEDED
                    // Ce qui l'emporte maintenant passe le même filet que la première version.
                    if (merged.stored.exposesVaultText) return Upload.WITHHELD
                    dto = merged.stored
                    ifMatch = payload.etag
                } catch (error: CancellationException) {
                    throw error
                } catch (error: Exception) {
                    if (stopsTheRun(error)) throw error
                    return Upload.REFUSED
                }
            }
            return Upload.REFUSED
        }

        val cutoff = now - SyncMergePolicy.TOMBSTONE_RETENTION_MS
        val uploaded = mutableSetOf<String>()
        for (note in notes.getAllIncludingDeleted()) {
            // Un UUID invalide ne devient jamais un nom de fichier distant
            // (au lancement, NoteRepository a déjà renuméroté ces notes).
            if (!NoteIdentifier.isValidUuid(note.uuid)) continue
            val local = CloudNoteDto.fromNote(note)
            if (SyncMergePolicy.isExpiredTombstone(local, cutoff)) continue // purgée plus bas
            if (note.uuid in unreadable) continue
            val copy = copies[note.uuid]
            val knownEtag = remoteEtags[note.uuid]
            val mustUpload = when {
                copy != null -> SyncMergePolicy.shouldUploadLocal(local, copy, SyncMergePolicy.ShelfUploadPolicy.NEXTCLOUD)
                // Fichier inchangé sur le serveur : envoyée si elle a changé ici depuis.
                knownEtag != null && state.etags[note.uuid] == knownEtag -> local.syncSignature() != state.signatures[note.uuid]
                else -> true // absente du serveur
            }
            if (!mustUpload) continue
            // Filet de sécurité : une note sécurisée dont le texte n'est pas
            // chiffré ne quitte jamais ce téléphone, quel que soit le chemin qui l'a écrite.
            if (local.exposesVaultText) {
                withheld++
                continue
            }
            when (upload(local, knownEtag)) {
                Upload.SENT -> {
                    sent++
                    uploaded += note.uuid
                }
                Upload.NOT_NEEDED -> Unit
                Upload.REFUSED -> skipped++
                Upload.WITHHELD -> withheld++
            }
        }

        // Suppressions de plus de 30 jours : le fichier, ses pièces jointes, puis
        // la ligne. Pas celles dont le fichier n'a pas pu être lu : un fichier
        // illisible n'est jamais modifié, et la ligne attend qu'il le soit.
        for (note in notes.getAllIncludingDeleted()) {
            if (!NoteIdentifier.isValidUuid(note.uuid) || !SyncMergePolicy.isExpiredTombstone(CloudNoteDto.fromNote(note), cutoff)) continue
            if (note.uuid in unreadable) continue
            remote.deleteNote(note.uuid)
            // Un échec ici ne bloque rien.
            try {
                remote.deleteAttachments(note.uuid)
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
            }
            notes.removeAttachments(note.uuid)
            state.forget(note.uuid)
            purged++
        }
        notes.purgeDeleted(cutoff, keep = unreadable)

        // Fichiers qui ne sont plus sur le serveur : rien à retenir.
        for (uuid in state.etags.keys + state.signatures.keys + state.versions.keys) {
            if (uuid !in listed && uuid !in uploaded) state.forget(uuid)
        }

        val report = NextcloudNotesReport(received, sent, skipped, purged, withheld)
        if (report.changedAnything) {
            // Le manifeste ne sert qu'à qui parcourt le dossier : réécrit quand
            // la liste des notes a pu changer, et son échec n'arrête rien.
            try {
                remote.uploadManifest(
                    ManifestDto(
                        deviceId = deviceId,
                        exportedAt = now,
                        noteUUIDs = notes.getAllIncludingDeleted().map { it.uuid }.filter(NoteIdentifier::isValidUuid).sorted()
                    )
                )
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
            }
        }
        return report
    }

    /** Lit une note : le réseau, les identifiants et l'annulation arrêtent la passe ; le reste ne concerne que cette note. */
    private suspend fun fetch(uuid: String): Fetch = try {
        remote.fetchNote(uuid)?.let { Fetch.Found(it) } ?: Fetch.Absent
    } catch (error: InvalidNoteIdentifierException) {
        Fetch.Absent // pas la note de ce nom de fichier : comme absente (macOS : decodeNote rend nil)
    } catch (error: CancellationException) {
        throw error
    } catch (error: Exception) {
        if (stopsTheRun(error)) throw error
        Fetch.Unreadable
    }

    private fun stopsTheRun(error: Throwable): Boolean =
        error is IOException || error.cause is IOException ||
            error is NextcloudClientException.Unauthorized || error is NextcloudClientException.Forbidden

    private companion object {
        const val DOWNLOAD_PARALLELISM = 8
    }
}

/** La base de l'app, vue par les synchros (Nextcloud et Wi-Fi). */
class RepositoryNoteSource(context: Context, private val repository: NoteRepository) : SyncNoteSource {
    private val appContext = context.applicationContext

    override suspend fun getAllIncludingDeleted(): List<Note> = repository.getAllIncludingDeleted()
    override suspend fun mergeFromSync(incoming: CloudNoteDto, lastSyncedAt: Long): SyncMergeResult? =
        repository.mergeFromSync(incoming, lastSyncedAt)
    override suspend fun markLastSynced(uuid: String, timestamp: Long) = repository.markLastSynced(uuid, timestamp)
    override suspend fun purgeDeleted(cutoff: Long, keep: Set<String>) = repository.purgeDeleted(cutoff, keep)

    /** Une note vocale s'enregistre dans cette note : son dossier attend la fin ([NoteAttachments.Recordings]). */
    override suspend fun removeAttachments(uuid: String) {
        withContext(Dispatchers.IO) { NoteAttachments.Recordings.removeAfterSyncDeletion(appContext, uuid) }
    }
}

/**
 * Une passe Nextcloud à la fois. Une demande automatique qui en trouve une en
 * cours la fait refaire juste après (une seule fois pour toutes les demandes
 * arrivées entre-temps, comme `rerunRequested` sur macOS) ; une demande
 * manuelle attend la passe en cours, puis fait la sienne : quand elle rend la
 * main, sa passe à elle est faite.
 */
internal class SyncRunGate {
    private val mutex = Mutex()
    private val rerunRequested = AtomicBoolean(false)

    suspend fun runOrQueue(pass: suspend () -> Unit) {
        while (true) {
            if (!mutex.tryLock()) {
                rerunRequested.set(true)
                // Celle en cours vient peut-être de finir : un second essai.
                if (!mutex.tryLock()) return
            }
            try {
                rerunRequested.set(false)
                pass()
            } finally {
                mutex.unlock()
            }
            if (!rerunRequested.get()) return
        }
    }

    suspend fun runAfterCurrent(pass: suspend () -> Unit) {
        mutex.withLock {
            rerunRequested.set(false)
            pass()
        }
        if (rerunRequested.get()) runOrQueue(pass)
    }

    /** Test de connexion, backup, restauration : jamais pendant une passe. */
    suspend fun <T> exclusive(block: suspend () -> T): T = mutex.withLock { block() }
}

/**
 * Synchro après une modification : [delayMs] plus tard (les frappes
 * successives se regroupent), ou tout de suite par [flush] quand l'app passe
 * en arrière-plan. La synchro lancée ne dépend plus du délai : une frappe
 * suivante repousse le prochain départ sans annuler celle qui tourne.
 */
internal class LocalChangeDebounce(private val delayMs: Long, private val action: suspend () -> Unit) {
    private var waiting: Job? = null

    fun schedule(scope: CoroutineScope) {
        waiting?.cancel()
        waiting = scope.launch {
            delay(delayMs)
            waiting = null
            scope.launch { action() }
        }
    }

    /** Lance tout de suite ce qui attendait encore son délai (rien sinon). */
    fun flush(scope: CoroutineScope) {
        val job = waiting ?: return
        waiting = null
        job.cancel()
        scope.launch { action() }
    }
}

/**
 * Restauration d'un backup : retrouver ce qui manque sans rien perdre de plus
 * récent. Une note absente ou supprimée ici revient ; une note présente garde
 * la plus récente des deux versions ; une restauration ne supprime rien.
 * Chaque note restaurée est datée de maintenant et de ce téléphone : elle part
 * au serveur et l'emporte sur les autres appareils, au lieu d'y rester plus
 * ancienne (et ignorée) qu'eux.
 */
object BackupRestore {
    fun plan(backup: List<CloudNoteDto>, local: Map<String, Note>, deviceId: String, now: Long): List<CloudNoteDto> =
        backup.filter { saved ->
            if (saved.isDeleted || !NoteIdentifier.isValidUuid(saved.uuid)) return@filter false
            val current = local[saved.uuid]?.let(CloudNoteDto::fromNote)
            current == null || current.isDeleted || SyncMergePolicy.isStrictlyNewer(saved, current)
        }.map { saved ->
            saved.copy(isDeleted = false, deletedAt = null, updatedAt = now, lastModifiedByDeviceId = deviceId)
        }
}

/**
 * ETag connu de chaque note distante, par compte (miroir de syncRemoteETagsV1
 * sur macOS) ; sous un autre nom, l'empreinte de la version échangée
 * ([NextcloudSyncState]).
 */
internal class ETagStore(context: Context, name: String = "alphanote_sync_etags") {
    private val prefs = context.getSharedPreferences(name, Context.MODE_PRIVATE)

    fun load(scope: String): MutableMap<String, String> {
        val raw = prefs.getString(scope, null) ?: return mutableMapOf()
        return runCatching {
            val obj = JSONObject(raw)
            obj.keys().asSequence().associateWith { obj.getString(it) }.toMutableMap()
        }.getOrDefault(mutableMapOf())
    }

    fun save(scope: String, etags: Map<String, String>) {
        prefs.edit().putString(scope, JSONObject(etags).toString()).apply()
    }
}
