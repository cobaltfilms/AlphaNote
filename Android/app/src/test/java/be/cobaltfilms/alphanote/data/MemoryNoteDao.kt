package be.cobaltfilms.alphanote.data

import be.cobaltfilms.alphanote.model.Note
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.map

/**
 * NoteDao en mémoire pour les tests JVM (mêmes effets que les requêtes Room
 * de NoteDao.kt) : chaque ligne écrite est lisible telle quelle par le test,
 * comme la synchro la lirait.
 */
class MemoryNoteDao : NoteDao {
    private val rows = MutableStateFlow<Map<Long, Note>>(emptyMap())
    private var nextId = 1L

    /** Lignes telles qu'enregistrées (supprimées comprises). */
    val all: List<Note> get() = rows.value.values.sortedBy { it.id }

    private fun write(note: Note) { rows.value = rows.value + (note.id to note) }
    private fun change(id: Long, transform: (Note) -> Note) { rows.value[id]?.let { write(transform(it)) } }
    private fun active() = all.filter { !it.isDeleted && !it.archived }

    override fun observeActiveNotes(): Flow<List<Note>> = rows.map { active() }
    /** Lectures de toute la liste (le nettoyage des notes vides n'en fait plus). */
    var activeLoads = 0
    override suspend fun getActiveNotes(): List<Note> { activeLoads++; return active() }
    // Comme la requête Room : espaces, tabulations, retours à la ligne et espace insécable.
    override suspend fun getEmptyNoteCandidates(): List<Note> {
        // Même liste que la requête Room (NoteDao.getEmptyNoteCandidates).
        val blank = "\t\n\u000B\u000C\r\u001C\u001D\u001E\u001F \u0085\u00A0\u1680" +
            ('\u2000'..'\u200B').joinToString("") + "\u2028\u2029\u202F\u205F\u3000"
        return active().filter { !it.isPinned && it.content.trim { c -> c in blank }.isEmpty() && it.title.trim { c -> c in blank }.isEmpty() }
    }
    override suspend fun getAllIncludingDeleted(): List<Note> = all.sortedBy { it.position }
    override fun observeArchivedNotes(): Flow<List<Note>> = rows.map { all.filter { !it.isDeleted && it.archived } }
    override suspend fun getById(id: Long): Note? = rows.value[id]
    override suspend fun getByUuid(uuid: String): Note? = all.firstOrNull { it.uuid == uuid }
    override suspend fun count(): Int = all.size
    override suspend fun countNotDeleted(): Int = all.count { !it.isDeleted }
    override fun observeActiveCount(): Flow<Int> = rows.map { active().size }

    override suspend fun insert(note: Note): Long {
        val id = if (note.id > 0) note.id else nextId++
        write(note.copy(id = id))
        return id
    }

    override suspend fun update(note: Note) { if (rows.value.containsKey(note.id)) write(note) }

    /** Comme Room (@Update(entity = Note::class) partiel) : l'étagère de la ligne reste. */
    override suspend fun updateExceptShelf(note: NoteWithoutShelf) = change(note.id) {
        Note(
            id = note.id, uuid = note.uuid, content = note.content, keyword = note.keyword, title = note.title, position = note.position,
            isPinned = note.isPinned, archived = note.archived, isDeleted = note.isDeleted, deletedAt = note.deletedAt,
            lastSyncedAt = note.lastSyncedAt, lastModifiedByDeviceId = note.lastModifiedByDeviceId,
            createdAt = note.createdAt, updatedAt = note.updatedAt, shelf = it.shelf, shelfUpdatedAt = it.shelfUpdatedAt
        )
    }

    override suspend fun setShelf(id: Long, shelf: String, at: Long): Int {
        if (!rows.value.containsKey(id)) return 0
        change(id) { it.copy(shelf = shelf, shelfUpdatedAt = at) }
        return 1
    }

    override suspend fun clearShelf(id: Long, now: Long): Int {
        val row = rows.value[id] ?: return 0
        if (row.shelf.isEmpty()) return 0
        write(row.copy(shelf = "", shelfUpdatedAt = maxOf(now, (row.shelfUpdatedAt ?: now - 1) + 1)))
        return 1
    }

    override suspend fun applyShelfMigration(id: Long, content: String, keyword: String, updatedAt: Long, shelf: String, shelfUpdatedAt: Long): Int {
        val row = rows.value[id] ?: return 0
        if (row.shelfUpdatedAt != null) return 0
        write(row.copy(content = content, keyword = keyword, updatedAt = updatedAt, shelf = shelf, shelfUpdatedAt = shelfUpdatedAt))
        return 1
    }

    override suspend fun softDelete(id: Long, deviceId: String, now: Long) =
        change(id) { it.copy(isDeleted = true, deletedAt = now, updatedAt = now, lastModifiedByDeviceId = deviceId) }

    override suspend fun setArchived(id: Long, archived: Boolean, deviceId: String, now: Long) =
        change(id) { it.copy(archived = archived, updatedAt = now, lastModifiedByDeviceId = deviceId) }

    override suspend fun setTitle(id: Long, title: String, deviceId: String, now: Long) =
        change(id) { if (it.isDeleted) it else it.copy(title = title, updatedAt = now, lastModifiedByDeviceId = deviceId) }

    override suspend fun purgeDeleted(cutoff: Long) {
        rows.value = rows.value.filterValues { !(it.isDeleted && it.deletedAt != null && it.deletedAt!! < cutoff) }
    }

    override suspend fun purgeDeletedNote(uuid: String, cutoff: Long) {
        rows.value = rows.value.filterValues { !(it.uuid == uuid && it.isDeleted && it.deletedAt != null && it.deletedAt!! < cutoff) }
    }

    // Comme la requête Room : la note telle qu'elle a été lue vide, de cet
    // appareil (ou sans appareil), datée juste après sa version vide.
    override suspend fun softDeleteIfStillEmpty(id: Long, content: String, title: String, deviceId: String, now: Long): Int {
        val row = rows.value[id] ?: return 0
        if (row.content != content || row.title != title || row.isDeleted || row.archived || row.isPinned ||
            (row.shelf.isNotEmpty() && row.shelfUpdatedAt != null) ||
            row.lastModifiedByDeviceId !in setOf("", deviceId)) return 0
        write(row.copy(isDeleted = true, deletedAt = now, updatedAt = row.updatedAt + 1))
        return 1
    }

    override fun observeById(id: Long): Flow<Note?> = rows.map { it[id] }

    override suspend fun updateTypedText(id: Long, content: String, keyword: String, deviceId: String, now: Long) =
        change(id) {
            it.copy(content = content, keyword = keyword, updatedAt = now, lastModifiedByDeviceId = deviceId,
                isDeleted = false, deletedAt = null)
        }

    override suspend fun setPinned(id: Long, pinned: Boolean, deviceId: String, now: Long) =
        change(id) { it.copy(isPinned = pinned, updatedAt = now, lastModifiedByDeviceId = deviceId) }

    override suspend fun getAllNotDeleted(): List<Note> = all.filter { !it.isDeleted }
    override suspend fun nextPosition(): Int = (all.filter { !it.isDeleted }.maxOfOrNull { it.position } ?: -1) + 1
    override suspend fun markLastSynced(uuid: String, timestamp: Long) {
        all.firstOrNull { it.uuid == uuid }?.let { write(it.copy(lastSyncedAt = timestamp)) }
    }
    override suspend fun replaceUuid(id: Long, newUuid: String) = change(id) { it.copy(uuid = newUuid, lastSyncedAt = null) }
    override suspend fun getByUuids(uuids: List<String>): List<Note> = all.filter { it.uuid in uuids }
}
