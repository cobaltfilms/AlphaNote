package be.cobaltfilms.alphanote.data

import android.content.Context
import android.util.Log
import androidx.room.withTransaction
import be.cobaltfilms.alphanote.domain.EmptyNotes
import be.cobaltfilms.alphanote.domain.NoteAttachments
import be.cobaltfilms.alphanote.domain.NoteIdentifier
import be.cobaltfilms.alphanote.domain.NoteShelves
import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.services.DeviceIdentity
import be.cobaltfilms.alphanote.sync.CloudNoteDto
import be.cobaltfilms.alphanote.sync.SyncMergePolicy
import be.cobaltfilms.alphanote.sync.SyncMergeResult
import be.cobaltfilms.alphanote.vault.VaultEnvelope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID

/**
 * Repository — couche d'abstraction entre le ViewModel et Room.
 * Toute écriture locale estampille updatedAt et lastModifiedByDeviceId
 * (la synchro s'en sert pour trancher les conflits).
 */
// Constructeur interne : les tests passent un DAO en mémoire, sans base ni contexte Android.
class NoteRepository internal constructor(
    private val dao: NoteDao,
    private val deviceIdProvider: () -> String,
    private val journalPurger: suspend () -> Unit,
    // Null dans les tests (DAO en mémoire) : les fusions s'y font sans transaction Room.
    private val database: AppDatabase? = null
) {
    constructor(context: Context) : this(
        AppDatabase.getInstance(context.applicationContext).noteDao(),
        { DeviceIdentity.currentDeviceId(context.applicationContext) },
        {
            AppDatabase.getInstance(context.applicationContext).openHelper.writableDatabase
                .query("PRAGMA wal_checkpoint(TRUNCATE)").use { it.moveToFirst() }
        },
        AppDatabase.getInstance(context.applicationContext)
    )

    private val deviceId: String get() = deviceIdProvider()

    /** Lecture puis écriture d'un seul tenant (une transaction Room quand la base est là). */
    private suspend fun <T> inTransaction(block: suspend () -> T): T {
        val db = database ?: return block()
        return db.withTransaction { block() }
    }

    val activeNotes: Flow<List<Note>> = dao.observeActiveNotes()
    val archivedNotes: Flow<List<Note>> = dao.observeArchivedNotes()
    val activeNoteCount: Flow<Int> = dao.observeActiveCount()

    suspend fun getAllNotes(): List<Note> = dao.getActiveNotes()
    suspend fun getAllNotDeleted(): List<Note> = dao.getAllNotDeleted()
    suspend fun getAllIncludingDeleted(): List<Note> = dao.getAllIncludingDeleted()
    suspend fun getNoteById(id: Long): Note? = dao.getById(id)

    /** La note [id], suivie dans la base (null : effacée). */
    fun observeNote(id: Long): Flow<Note?> = dao.observeById(id)

    /** Vide le journal WAL : l'ancienne version en clair d'une note qui vient
     *  d'entrer au coffre ne reste pas dans les fichiers. */
    suspend fun purgeJournal() = withContext(Dispatchers.IO) { journalPurger() }
    suspend fun getNoteByUuid(uuid: String): Note? = dao.getByUuid(uuid)

    /**
     * Nouvelle note d'ici (barre, partage, nouvelle note avec texte). [shelf] :
     * son étagère (copie), rangée maintenant ; jamais pour une note du coffre.
     * Sans [shelf], une ligne « thème : X » de [content] est absorbée tout de
     * suite ([NoteShelves.absorb], sans texte d'avant) : le texte la perd,
     * l'étagère devient X. [absorbThemeLine] faux : le texte est gardé tel quel (copie).
     */
    suspend fun createNote(
        content: String = "", keyword: String = "", title: String = "", uuid: String = UUID.randomUUID().toString().lowercase(),
        shelf: String? = null, absorbThemeLine: Boolean = true
    ): Note {
        val now = System.currentTimeMillis()
        val absorbed = if (shelf == null && absorbThemeLine && !Note(content = content, keyword = keyword.ifEmpty { Note(content = content).detectKeyword() }).isVault)
            NoteShelves.absorb(content, previous = null) else null
        @Suppress("NAME_SHADOWING") val content = absorbed?.content ?: content
        @Suppress("NAME_SHADOWING") val shelf = shelf ?: absorbed?.shelf
        val probe = Note(content = content)
        val resolvedKeyword = keyword.ifEmpty { probe.detectKeyword() }
        val shelfName = NoteShelves.normalizedName(shelf)?.takeUnless { Note(content = content, keyword = resolvedKeyword).isVault }
        val note = Note(
            uuid = uuid,
            content = content,
            keyword = resolvedKeyword,
            title = title,
            position = dao.nextPosition(),
            lastModifiedByDeviceId = deviceId,
            createdAt = now,
            updatedAt = now,
            shelf = shelfName.orEmpty(),
            shelfUpdatedAt = shelfName?.let { now }
        )
        val id = dao.insert(note)
        return note.copy(id = id)
    }

    /**
     * Met à jour une note ; le mot-clé est redétecté depuis la première ligne.
     * Tout sauf l'étagère ([NoteDao.updateExceptShelf]) : celle de [note] peut
     * être en retard ; la note rendue porte celle de la base. Une note qui
     * passe au coffre perd son étagère ([NoteDao.clearShelf]).
     */
    suspend fun updateNote(note: Note): Note {
        val now = System.currentTimeMillis()
        val updated = note.copy(
            keyword = note.detectKeyword(),
            lastModifiedByDeviceId = deviceId,
            updatedAt = now
        )
        return inTransaction {
            dao.updateExceptShelf(NoteWithoutShelf.of(updated))
            if (updated.isVault) dao.clearShelf(updated.id, now)
            val stored = dao.getById(updated.id)
            if (stored == null) updated else updated.copy(shelf = stored.shelf, shelfUpdatedAt = stored.shelfUpdatedAt)
        }
    }

    /** Enregistre une frappe : le texte seulement ([NoteDao.updateTypedText]). Rend la note telle qu'écrite. */
    suspend fun saveTypedText(note: Note): Note {
        val keyword = note.detectKeyword()
        val now = System.currentTimeMillis()
        val written = note.copy(keyword = keyword, lastModifiedByDeviceId = deviceId, updatedAt = now, isDeleted = false, deletedAt = null)
        return inTransaction {
            dao.updateTypedText(note.id, note.content, keyword, deviceId, now)
            // « vault » tapé en première ligne : la note entre au coffre, son étagère tombe.
            if (written.isVault && dao.clearShelf(note.id, now) > 0) {
                written.copy(shelf = "", shelfUpdatedAt = dao.getById(note.id)?.shelfUpdatedAt ?: now)
            } else written
        }
    }

    /**
     * Range la note [note] sur l'étagère [shelf] (null ou vide : la retire),
     * datée de maintenant. Seules l'étagère et sa date changent : ni le texte,
     * ni `updatedAt`, ni `lastModifiedByDeviceId` (pas de conflit de texte).
     * Rend la note enregistrée, ou null : note introuvable, supprimée, du coffre,
     * ou déjà sur cette étagère (rien n'est écrit).
     */
    suspend fun setShelf(note: Note, shelf: String?, now: Long = System.currentTimeMillis()): Note? = inTransaction {
        val fresh = dao.getById(note.id)
        if (fresh == null || fresh.isDeleted || fresh.isVault) return@inTransaction null
        val name = NoteShelves.normalizedName(shelf).orEmpty()
        // Rien à changer : même étagère, ou retrait d'une note sans étagère (pas de date inutile).
        if (name == fresh.shelfName.orEmpty()) return@inTransaction null
        // Toujours après le rangement d'avant, même daté par une horloge en avance.
        val at = NoteShelves.stamp(now, fresh.shelfUpdatedAt)
        dao.setShelf(fresh.id, name, at)
        fresh.copy(shelf = name, shelfUpdatedAt = at)
    }

    /**
     * Note vide créée dans un rayon : elle y va dès qu'elle n'est plus vide,
     * pas avant (une note rangée n'est jamais vide, le nettoyage la garderait).
     * Null : encore vide, déjà rangée, du coffre ou supprimée.
     */
    suspend fun filePending(id: Long, shelf: String): Note? = inTransaction {
        val fresh = dao.getById(id)
        if (fresh == null || EmptyNotes.isDisposable(fresh) || fresh.shelfName != null) null else setShelf(fresh, shelf)
    }

    /** Un rangement fait ici : la note, son rayon d'avant et celui donné (null : aucun). */
    data class Filing(val uuid: String, val before: String?, val after: String?)

    /** « Annuler » un rangement ; une note rangée ailleurs depuis n'est pas touchée. Rend les notes changées. */
    suspend fun undoFiling(filings: List<Filing>): List<Note> = filings.mapNotNull { filing ->
        inTransaction {
            val fresh = dao.getByUuid(filing.uuid)
            if (fresh == null || fresh.shelfName != filing.after) null else setShelf(fresh, filing.before)
        }
    }

    /**
     * Raccourci « thème : X » quand on quitte la note [id] (décision Q4), en une
     * transaction : la ligne est relue au moment d'écrire, la ligne tapée
     * depuis [baseline] (le texte à l'ouverture) est cherchée dans ce texte-là
     * ([NoteShelves.absorb]), et le texte et l'étagère s'écrivent ensemble. Le
     * texte change comme une frappe (maintenant, cet appareil) ; l'étagère est
     * datée de maintenant, après la précédente ([NoteShelves.stamp]). Rien
     * n'est écrit (null) si la note a disparu, est supprimée ou du coffre, ou
     * si son texte n'a plus de ligne à absorber (une synchro l'a remplacé entre
     * deux) : une note supprimée ne revit jamais ici.
     */
    suspend fun absorbTypedThemeLine(id: Long, baseline: String?, now: Long = System.currentTimeMillis()): Note? = inTransaction {
        val fresh = dao.getById(id)
        if (fresh == null || fresh.isDeleted || fresh.isVault) return@inTransaction null
        val absorbed = NoteShelves.absorb(fresh.content, baseline) ?: return@inTransaction null
        val keyword = Note.detectedKeyword(absorbed.content)
        val at = NoteShelves.stamp(now, fresh.shelfUpdatedAt)
        dao.updateTypedText(id, absorbed.content, keyword, deviceId, now)
        dao.setShelf(id, absorbed.shelf, at)
        fresh.copy(
            content = absorbed.content, keyword = keyword, updatedAt = now, lastModifiedByDeviceId = deviceId,
            shelf = absorbed.shelf, shelfUpdatedAt = at
        )
    }

    /**
     * Passage aux étagères (au lancement, avant la première synchro,
     * [ShelfMigration]) : la ligne « thème : … » de chaque note active ou
     * archivée de texte ordinaire, hors coffre, jamais rangée, devient son
     * étagère ([NoteShelves.migrated]). En une transaction ; rejouée, elle ne
     * change rien. Rend le nombre de notes rangées.
     */
    suspend fun migrateShelves(): Int = inTransaction {
        var count = 0
        for (note in dao.getAllIncludingDeleted()) {
            val migrated = NoteShelves.migrated(note) ?: continue
            count += dao.applyShelfMigration(
                migrated.id, migrated.content, migrated.keyword, migrated.updatedAt, migrated.shelf, checkNotNull(migrated.shelfUpdatedAt)
            )
        }
        count
    }

    suspend fun deleteNote(note: Note) { if (note.id > 0) dao.softDelete(note.id, deviceId) }
    suspend fun archiveNote(note: Note) { if (note.id > 0) dao.setArchived(note.id, true, deviceId) }
    suspend fun unarchiveNote(note: Note) { if (note.id > 0) dao.setArchived(note.id, false, deviceId) }
    suspend fun setPinned(note: Note, pinned: Boolean) { if (note.id > 0) dao.setPinned(note.id, pinned, deviceId) }

    /**
     * Copie de la note telle qu'elle est enregistrée : la note affichée peut
     * être une note sécurisée déchiffrée, sa ligne est scellée. Null pour une
     * note sécurisée pas encore chiffrée (elle attend le coffre) : sa copie
     * serait écrite en clair.
     */
    suspend fun duplicateNote(note: Note, attachmentsRoot: File? = null): Note? {
        val stored = dao.getById(note.id) ?: return null
        if ((note.isVault || stored.isVault) && !VaultEnvelope.isSealed(stored.content)) return null
        val uuid = UUID.randomUUID().toString().lowercase()
        // Images et notes vocales sont des fichiers rangés par UUID : la copie
        // reçoit les siens avant d'exister (une note sécurisée n'a pas de
        // références lisibles, rien à copier). Celles dont le fichier manque
        // sont retirées de la copie.
        val content = if (attachmentsRoot == null || note.isVault || stored.isVault) stored.content
        else withContext(Dispatchers.IO) { NoteAttachments.copyingAttachments(stored.content, stored.uuid, uuid, attachmentsRoot) }
        return try {
            // La copie garde l'étagère, rangée maintenant (comme sa ligne de thème avant).
            createNote(content = content, keyword = stored.keyword, title = stored.title, uuid = uuid, shelf = stored.shelfName, absorbThemeLine = false)
        } catch (failure: Exception) {
            // Copie pas enregistrée : ses fichiers, déjà copiés, ne restent pas orphelins.
            if (attachmentsRoot != null) withContext(Dispatchers.IO + NonCancellable) { NoteAttachments.removeAllIn(attachmentsRoot, uuid) }
            throw failure
        }
    }

    /** Titre seul (rend le titre enregistré) : ni le corps affiché, ni une frappe en attente ne sont écrits ici. */
    suspend fun renameNote(note: Note, title: String): String {
        val trimmed = title.trim()
        if (note.id > 0) dao.setTitle(note.id, trimmed, deviceId)
        return trimmed
    }

    /**
     * Enregistre une note reçue d'une synchro (Nextcloud, Wi-Fi, restauration)
     * en une seule transaction : la ligne est relue au moment d'écrire, et la
     * version reçue n'est écrite que si elle l'emporte sur elle
     * ([SyncMergePolicy.versionToWrite]). Une modification enregistrée pendant
     * la synchro n'est donc jamais remplacée par une version plus ancienne.
     * Une note dont l'UUID n'est pas valide est refusée (null) : cet UUID
     * deviendrait un nom de dossier ([NoteIdentifier]).
     */
    suspend fun mergeFromSync(incoming: CloudNoteDto, lastSyncedAt: Long?): SyncMergeResult? {
        if (!NoteIdentifier.isValidUuid(incoming.uuid)) {
            Log.w("NoteRepository", "Note refusée par la synchro : identifiant invalide.")
            return null
        }
        return inTransaction {
            val existing = dao.getByUuid(incoming.uuid)
            val current = existing?.let(CloudNoteDto::fromNote)
            val note = SyncMergePolicy.versionToWrite(current, incoming)
            when {
                note == null -> SyncMergeResult(checkNotNull(current), written = false, deletedHere = false)
                existing == null -> {
                    dao.insert(note.toNote(existingId = null, lastSyncedAt = lastSyncedAt))
                    SyncMergeResult(note, written = true, deletedHere = false)
                }
                else -> {
                    dao.update(existing.copy(
                        content = note.content, keyword = note.keyword, title = note.title, position = note.position,
                        isPinned = note.isPinned, archived = note.archived, isDeleted = note.isDeleted, deletedAt = note.deletedAt,
                        lastSyncedAt = lastSyncedAt, lastModifiedByDeviceId = note.lastModifiedByDeviceId,
                        createdAt = note.createdAt, updatedAt = note.updatedAt,
                        // Étagère fusionnée à part (NoteShelves.mergedVersion), relue dans cette transaction.
                        shelf = (if (note.isVaultNote) null else note.shelf?.name).orEmpty(),
                        shelfUpdatedAt = note.shelf?.updatedAt
                    ))
                    SyncMergeResult(note, written = true, deletedHere = note.isDeleted && !existing.isDeleted)
                }
            }
        }
    }

    /**
     * Au lancement : une note dont l'UUID n'est pas valide n'a pas été créée
     * par AlphaNote ; elle est arrivée par une synchro qui ne vérifiait pas
     * encore les identifiants, et son UUID peut être un chemin. Elle reçoit
     * un UUID sûr, dérivé de l'ancien, et redevient une note locale jamais
     * synchronisée. Rien n'est supprimé : ni la note, ni aucun fichier.
     * Retourne le nombre de notes renumérotées.
     */
    suspend fun quarantineInvalidUuids(): Int {
        val plan = NoteIdentifier.quarantinePlan(dao.getAllIncludingDeleted().map { it.id to it.uuid })
        for ((id, replacement) in plan) dao.replaceUuid(id, replacement)
        if (plan.isNotEmpty()) {
            Log.w("NoteRepository", "${plan.size} note(s) avaient un identifiant invalide : renumérotées, rien n'est supprimé.")
        }
        return plan.size
    }

    suspend fun markLastSynced(uuid: String, timestamp: Long = System.currentTimeMillis()) = dao.markLastSynced(uuid, timestamp)
    /**
     * Retire les suppressions plus anciennes que [cutoff], sauf celles de
     * [keep] (une note dont le fichier distant n'a pas pu être lu : sa ligne
     * attend qu'il le soit).
     */
    suspend fun purgeDeleted(cutoff: Long, keep: Set<String> = emptySet()) {
        if (keep.isEmpty()) return dao.purgeDeleted(cutoff)
        for (note in dao.getAllIncludingDeleted()) {
            val deletedAt = note.deletedAt ?: continue
            if (note.isDeleted && deletedAt < cutoff && note.uuid !in keep) dao.purgeDeletedNote(note.uuid, cutoff)
        }
    }

    /**
     * Nettoyage automatique : supprime les notes vides de la liste
     * ([EmptyNotes]), sauf celles que [keep] garde (la note d'une note vocale
     * en cours, qui va recevoir l'enregistrement ; demandé juste avant chaque
     * suppression). Chaque ligne est relue au moment d'écrire
     * ([NoteDao.softDeleteIfStillEmpty]). Rend le nombre de notes supprimées.
     */
    suspend fun deleteEmpty(keep: (uuid: String) -> Boolean = { false }): Int {
        var deleted = 0
        for (note in dao.getEmptyNoteCandidates()) {
            if (!EmptyNotes.isDisposable(note) || keep(note.uuid)) continue
            deleted += dao.softDeleteIfStillEmpty(note.id, note.content, note.title, deviceId)
        }
        return deleted
    }
}
