package be.cobaltfilms.alphanote.data

import androidx.room.Dao
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.Query
import androidx.room.Update
import be.cobaltfilms.alphanote.model.Note
import kotlinx.coroutines.flow.Flow

/**
 * Data Access Object pour les notes.
 * Expose des Flow pour l'observation réactive des changements.
 */
@Dao
interface NoteDao {

    /** Toutes les notes non supprimées : épinglées d'abord, puis les plus récemment créées */
    @Query("""
        SELECT * FROM note 
        WHERE isDeleted = 0 AND archived = 0
        ORDER BY isPinned DESC, createdAt DESC, id DESC
    """)
    fun observeActiveNotes(): Flow<List<Note>>

    /** Récupération directe (hors Flow) pour les opérations ponctuelles */
    @Query("""
        SELECT * FROM note 
        WHERE isDeleted = 0 AND archived = 0
        ORDER BY isPinned DESC, createdAt DESC, id DESC
    """)
    suspend fun getActiveNotes(): List<Note>

    /**
     * Candidates au nettoyage des notes vides (domain/EmptyNotes.kt) : dans
     * la liste, ni épinglées, sans texte ni titre hors espaces et retours à
     * la ligne. Le nettoyage, lancé à chaque retour à la liste, ne lit plus
     * toutes les notes ; EmptyNotes reste la règle (relue sur chacune).
     * Les caractères retirés couvrent ceux de Kotlin isWhitespace et de
     * CharacterSet.whitespacesAndNewlines (U+001C-1F, NEL, espaces Unicode,
     * U+200B, U+2028/2029) : la requête ne doit écarter aucune note que la
     * règle jugerait vide (w5-a7).
     */
    @Query("""
        SELECT * FROM note
        WHERE isDeleted = 0 AND archived = 0 AND isPinned = 0
          AND trim(content, char(9, 10, 11, 12, 13, 28, 29, 30, 31, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196, 8197, 8198, 8199, 8200, 8201, 8202, 8203, 8232, 8233, 8239, 8287, 12288)) = ''
          AND trim(title, char(9, 10, 11, 12, 13, 28, 29, 30, 31, 32, 133, 160, 5760, 8192, 8193, 8194, 8195, 8196, 8197, 8198, 8199, 8200, 8201, 8202, 8203, 8232, 8233, 8239, 8287, 12288)) = ''
    """)
    suspend fun getEmptyNoteCandidates(): List<Note>

    @Query("SELECT * FROM note ORDER BY position ASC")
    suspend fun getAllIncludingDeleted(): List<Note>

    @Query("""
        SELECT * FROM note
        WHERE isDeleted = 0 AND archived = 1
        ORDER BY updatedAt DESC
    """)
    fun observeArchivedNotes(): Flow<List<Note>>

    @Query("SELECT * FROM note WHERE id = :id")
    suspend fun getById(id: Long): Note?

    /** La note d'un écran ouvert : relue après chaque écriture dans la table (synchros comprises). */
    @Query("SELECT * FROM note WHERE id = :id")
    fun observeById(id: Long): Flow<Note?>

    @Query("SELECT * FROM note WHERE uuid = :uuid")
    suspend fun getByUuid(uuid: String): Note?

    @Query("SELECT COUNT(*) FROM note")
    suspend fun count(): Int

    @Query("SELECT COUNT(*) FROM note WHERE isDeleted = 0")
    suspend fun countNotDeleted(): Int

    /** Nombre de notes non supprimées */
    @Query("SELECT COUNT(*) FROM note WHERE isDeleted = 0 AND archived = 0")
    fun observeActiveCount(): Flow<Int>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun insert(note: Note): Long

    @Update
    suspend fun update(note: Note)

    /**
     * Une frappe : le texte seulement. Titre, épingle, archive et état de
     * synchro restent ceux de la base (une copie restée en retard sur une
     * synchro ne les ramène pas en arrière) ; une note supprimée ailleurs
     * pendant la frappe revit, la frappe étant la version la plus récente.
     */
    @Query("""
        UPDATE note
        SET content = :content, keyword = :keyword, updatedAt = :now, lastModifiedByDeviceId = :deviceId,
            isDeleted = 0, deletedAt = NULL
        WHERE id = :id
    """)
    suspend fun updateTypedText(id: Long, content: String, keyword: String, deviceId: String, now: Long)

    @Query("""
        UPDATE note 
        SET isDeleted = 1, deletedAt = :now, updatedAt = :now, lastModifiedByDeviceId = :deviceId
        WHERE id = :id
    """)
    suspend fun softDelete(id: Long, deviceId: String, now: Long = System.currentTimeMillis())

    @Query("""
        UPDATE note
        SET archived = :archived, updatedAt = :now, lastModifiedByDeviceId = :deviceId
        WHERE id = :id
    """)
    suspend fun setArchived(id: Long, archived: Boolean, deviceId: String, now: Long = System.currentTimeMillis())

    @Query("""
        DELETE FROM note 
        WHERE isDeleted = 1 AND deletedAt IS NOT NULL AND deletedAt < :cutoff
    """)
    suspend fun purgeDeleted(cutoff: Long)

    /** Une seule suppression expirée (la purge en garde d'autres). */
    @Query("""
        DELETE FROM note
        WHERE uuid = :uuid AND isDeleted = 1 AND deletedAt IS NOT NULL AND deletedAt < :cutoff
    """)
    suspend fun purgeDeletedNote(uuid: String, cutoff: Long)

    /**
     * Nettoyage automatique d'une note lue vide (domain/EmptyNotes.kt) : relue au
     * moment d'écrire, elle n'est supprimée que si elle n'a pas changé depuis
     * (même texte, même titre, ni épinglée, ni archivée) et si sa dernière
     * version vient de ce téléphone (celle d'un autre appareil est laissée à
     * son propre nettoyage). Datée juste après cette version vide, pas
     * maintenant : un texte tapé ailleurs après elle l'emporte toujours.
     * Rend le nombre de notes supprimées (0 ou 1).
     */
    @Query("""
        UPDATE note
        SET isDeleted = 1, deletedAt = :now, updatedAt = updatedAt + 1
        WHERE id = :id AND content = :content AND title = :title
          AND isDeleted = 0 AND archived = 0 AND isPinned = 0
          AND lastModifiedByDeviceId IN ('', :deviceId)
    """)
    suspend fun softDeleteIfStillEmpty(id: Long, content: String, title: String, deviceId: String, now: Long = System.currentTimeMillis()): Int

    @Query("""
        UPDATE note
        SET isPinned = :pinned, updatedAt = :now, lastModifiedByDeviceId = :deviceId
        WHERE id = :id
    """)
    suspend fun setPinned(id: Long, pinned: Boolean, deviceId: String, now: Long = System.currentTimeMillis())

    /**
     * Renommage : le titre seul. Le corps n'est jamais réécrit (une note sécurisée ouverte est en clair à l'écran).
     * Jamais une note supprimée : le titre tapé, gardé en quittant l'écran, ne réécrit pas sa suppression.
     */
    @Query("""
        UPDATE note
        SET title = :title, updatedAt = :now, lastModifiedByDeviceId = :deviceId
        WHERE id = :id AND isDeleted = 0
    """)
    suspend fun setTitle(id: Long, title: String, deviceId: String, now: Long = System.currentTimeMillis())

    @Query("SELECT * FROM note WHERE isDeleted = 0 ORDER BY archived ASC, isPinned DESC, createdAt DESC, id DESC")
    suspend fun getAllNotDeleted(): List<Note>

    @Query("SELECT COALESCE(MAX(position), -1) + 1 FROM note WHERE isDeleted = 0")
    suspend fun nextPosition(): Int

    /** Met à jour le timestamp de dernière synchronisation */
    @Query("UPDATE note SET lastSyncedAt = :timestamp WHERE uuid = :uuid")
    suspend fun markLastSynced(uuid: String, timestamp: Long)

    /** Quarantaine d'un UUID invalide : la note redevient locale, jamais synchronisée. */
    @Query("UPDATE note SET uuid = :newUuid, lastSyncedAt = NULL WHERE id = :id")
    suspend fun replaceUuid(id: Long, newUuid: String)

    /** Récupère les notes par leur UUID (pour la synchro) */
    @Query("SELECT * FROM note WHERE uuid IN (:uuids)")
    suspend fun getByUuids(uuids: List<String>): List<Note>
}
