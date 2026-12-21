package be.cobaltfilms.alphanote.sync

import be.cobaltfilms.alphanote.domain.NoteIdentifier
import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.vault.VaultEnvelope
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.time.Instant
import java.time.format.DateTimeFormatter
import java.util.concurrent.TimeUnit

data class CloudNoteDto(
    val schemaVersion: Int = 1,
    val uuid: String,
    val content: String,
    val keyword: String,
    val title: String,
    val position: Int,
    val isPinned: Boolean,
    val archived: Boolean,
    val isDeleted: Boolean,
    val deletedAt: Long?,
    val createdAt: Long,
    val updatedAt: Long,
    val lastModifiedByDeviceId: String
) {
    fun toNote(existingId: Long?, lastSyncedAt: Long?): Note {
        return Note(
            id = existingId ?: 0,
            uuid = uuid,
            content = content,
            keyword = keyword,
            title = title,
            position = position,
            isPinned = isPinned,
            archived = archived,
            isDeleted = isDeleted,
            deletedAt = deletedAt,
            lastSyncedAt = lastSyncedAt,
            lastModifiedByDeviceId = lastModifiedByDeviceId,
            createdAt = createdAt,
            updatedAt = updatedAt
        )
    }

    /**
     * Empreinte de cette version de la note (SHA-256 de tous ses champs, sauf
     * schemaVersion). Elle reste sur le téléphone : la synchro Nextcloud
     * retient celle de la version échangée avec le serveur, pour savoir si la
     * note a changé ici depuis, quelle que soit la façon dont elle a changé
     * (modification, suppression, synchro Wi-Fi). Même calcul que macOS
     * (CloudNoteDTO.syncSignature).
     */
    fun syncSignature(): String {
        val bytes = ByteArrayOutputStream()
        fun add(field: String) {
            val utf8 = field.toByteArray(Charsets.UTF_8)
            bytes.write(ByteBuffer.allocate(4).putInt(utf8.size).array())
            bytes.write(utf8)
        }
        add(uuid)
        add(content)
        add(keyword)
        add(title)
        add(position.toString())
        add(if (isPinned) "1" else "0")
        add(if (archived) "1" else "0")
        add(if (isDeleted) "1" else "0")
        add(deletedAt?.toString() ?: "")
        add(createdAt.toString())
        add(updatedAt.toString())
        add(lastModifiedByDeviceId)
        return MessageDigest.getInstance("SHA-256").digest(bytes.toByteArray()).joinToString("") { "%02x".format(it) }
    }

    /**
     * Note sécurisée dont le texte n'est pas chiffré (coffre fermé avant le
     * chiffrement, version reçue d'une app plus ancienne…). Filet de sécurité
     * des synchros (Nextcloud, Wi-Fi) : une telle version ne quitte jamais le
     * téléphone, quel que soit le chemin qui l'a écrite. Une note réduite à sa
     * ligne de titre ne contient rien de secret : elle passe. Même règle que
     * macOS (CloudNoteDTO.exposesVaultText).
     */
    val exposesVaultText: Boolean
        get() {
            val header = VaultEnvelope.header(content)
            val line = header.trim().lowercase()
            val vault = keyword == VaultEnvelope.KEYWORD || line == VaultEnvelope.KEYWORD || line.startsWith(VaultEnvelope.KEYWORD + ":")
            if (!vault || VaultEnvelope.isSealed(content)) return false
            return content.substring(header.length).isNotBlank()
        }

    companion object {
        fun fromNote(note: Note): CloudNoteDto {
            return CloudNoteDto(
                uuid = note.uuid,
                content = note.content,
                keyword = note.keyword,
                title = note.title,
                position = note.position,
                isPinned = note.isPinned,
                archived = note.archived,
                isDeleted = note.isDeleted,
                deletedAt = note.deletedAt,
                createdAt = note.createdAt,
                updatedAt = note.updatedAt,
                lastModifiedByDeviceId = note.lastModifiedByDeviceId
            )
        }
    }
}

/** Ce qu'a donné une note reçue d'une synchro. */
data class SyncMergeResult(
    /** La note telle qu'elle est en base après coup : la version reçue si elle l'a emporté, sinon la ligne d'ici. */
    val stored: CloudNoteDto,
    /** La version reçue a été écrite. */
    val written: Boolean,
    /** Elle a supprimé une note qui était vivante ici. */
    val deletedHere: Boolean
)

/** Ce dont une passe de synchro (Wi-Fi ou Nextcloud) a besoin dans la base (abstrait pour les tests). */
interface SyncNoteSource {
    suspend fun getAllIncludingDeleted(): List<Note>

    /**
     * Fusionne une note reçue en une seule transaction : la ligne est relue au
     * moment d'écrire, et la version reçue n'est écrite que si elle l'emporte
     * ([SyncMergePolicy.versionToWrite]). Null : note refusée (identifiant invalide).
     */
    suspend fun mergeFromSync(incoming: CloudNoteDto, lastSyncedAt: Long): SyncMergeResult?

    suspend fun markLastSynced(uuid: String, timestamp: Long)

    /** Retire les suppressions plus anciennes que [cutoff], sauf celles de [keep]. */
    suspend fun purgeDeleted(cutoff: Long, keep: Set<String> = emptySet())

    /** Efface les pièces jointes d'une note supprimée (rien si elle n'en a pas). */
    suspend fun removeAttachments(uuid: String)
}

data class ManifestDto(
    val schemaVersion: Int = 1,
    val deviceId: String,
    val exportedAt: Long,
    val noteUUIDs: List<String>
)

data class BackupDto(
    val schemaVersion: Int = 1,
    val deviceId: String,
    val exportedAt: Long,
    val notes: List<CloudNoteDto>
)

/**
 * Note reçue dont l'UUID n'est pas un identifiant ([NoteIdentifier]) : elle
 * est refusée à l'entrée, avant d'atteindre la base ou le disque.
 */
class InvalidNoteIdentifierException : IllegalArgumentException("Identifiant de note invalide.")

object CloudJsonCoder {
    fun encodeNote(dto: CloudNoteDto): String = dto.toJson().toString()

    /** @throws InvalidNoteIdentifierException si l'UUID n'est pas valide. */
    fun decodeNote(json: String): CloudNoteDto = JSONObject(json).toCloudNoteDto()

    /**
     * Note lue dans `notes/<expectedUuid>.json` : elle doit porter l'UUID de
     * son nom de fichier. Le champ `uuid` du JSON est choisi par qui a écrit
     * le fichier, et deviendrait un nom de dossier local.
     * @throws InvalidNoteIdentifierException sinon.
     */
    fun decodeNote(json: String, expectedUuid: String): CloudNoteDto {
        val dto = decodeNote(json)
        if (!NoteIdentifier.isValidUuid(expectedUuid) || dto.uuid != expectedUuid) throw InvalidNoteIdentifierException()
        return dto
    }

    /** Liste de notes (synchro Wi-Fi) : celles dont l'UUID n'est pas valide sont ignorées. */
    fun decodeNotes(json: String): List<CloudNoteDto> = JSONArray(json).toCloudNoteDtos()

    fun encodeManifest(dto: ManifestDto): String {
        return JSONObject()
            .put("schemaVersion", dto.schemaVersion)
            .put("deviceId", dto.deviceId)
            .put("exportedAt", formatInstant(dto.exportedAt))
            .put("noteUUIDs", JSONArray(dto.noteUUIDs.sorted()))
            .toString()
    }

    fun decodeManifest(json: String): ManifestDto {
        val obj = JSONObject(json)
        val uuids = obj.optJSONArray("noteUUIDs") ?: JSONArray()
        return ManifestDto(
            schemaVersion = obj.optInt("schemaVersion", 1),
            deviceId = obj.optString("deviceId"),
            exportedAt = parseInstant(obj.optString("exportedAt")),
            noteUUIDs = (0 until uuids.length()).map { uuids.getString(it) }.sorted()
        )
    }

    fun encodeBackup(dto: BackupDto): String {
        val notes = JSONArray()
        dto.notes.sortedBy { it.uuid }.forEach { notes.put(it.toJson()) }
        return JSONObject()
            .put("schemaVersion", dto.schemaVersion)
            .put("deviceId", dto.deviceId)
            .put("exportedAt", formatInstant(dto.exportedAt))
            .put("notes", notes)
            .toString()
    }

    fun decodeBackup(json: String): BackupDto {
        val obj = JSONObject(json)
        val notes = obj.optJSONArray("notes") ?: JSONArray()
        return BackupDto(
            schemaVersion = obj.optInt("schemaVersion", 1),
            deviceId = obj.optString("deviceId"),
            exportedAt = parseInstant(obj.optString("exportedAt")),
            notes = notes.toCloudNoteDtos()
        )
    }

    private fun JSONArray.toCloudNoteDtos(): List<CloudNoteDto> =
        (0 until length()).mapNotNull {
            try {
                getJSONObject(it).toCloudNoteDto()
            } catch (_: InvalidNoteIdentifierException) {
                null
            }
        }

    // Même format que macOS (CloudJSONCoder : « yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX »),
    // dont le décodeur exige toujours les millisecondes — ISO_INSTANT les omet
    // quand elles valent 0, ce qui cassait la lecture côté Mac.
    private val wireFormatter: DateTimeFormatter =
        DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSSXXX").withZone(java.time.ZoneOffset.UTC)

    fun formatInstant(timestamp: Long): String = wireFormatter.format(Instant.ofEpochMilli(timestamp))

    fun parseInstant(value: String): Long = Instant.parse(value).toEpochMilli()

    private fun CloudNoteDto.toJson(): JSONObject {
        return JSONObject()
            .put("schemaVersion", schemaVersion)
            .put("uuid", uuid)
            .put("content", content)
            .put("keyword", keyword)
            .put("title", title)
            .put("position", position)
            .put("isPinned", isPinned)
            .put("archived", archived)
            .put("isDeleted", isDeleted)
            .put("deletedAt", deletedAt?.let { formatInstant(it) } ?: JSONObject.NULL)
            .put("createdAt", formatInstant(createdAt))
            .put("updatedAt", formatInstant(updatedAt))
            .put("lastModifiedByDeviceId", lastModifiedByDeviceId)
    }

    private fun JSONObject.toCloudNoteDto(): CloudNoteDto {
        // L'UUID devient un nom de dossier et de fichier : seule porte d'entrée.
        val uuid = getString("uuid")
        if (!NoteIdentifier.isValidUuid(uuid)) throw InvalidNoteIdentifierException()
        return CloudNoteDto(
            schemaVersion = optInt("schemaVersion", 1),
            uuid = uuid,
            content = optString("content"),
            keyword = optString("keyword"),
            title = optString("title"),
            position = optInt("position", 0),
            isPinned = optBoolean("isPinned", false),
            archived = optBoolean("archived", false),
            isDeleted = optBoolean("isDeleted", false),
            deletedAt = if (isNull("deletedAt")) null else parseInstant(getString("deletedAt")),
            createdAt = parseInstant(getString("createdAt")),
            updatedAt = parseInstant(getString("updatedAt")),
            lastModifiedByDeviceId = optString("lastModifiedByDeviceId")
        )
    }
}

object SyncMergePolicy {
    fun merge(
        localByUUID: Map<String, Note>,
        remoteByUUID: Map<String, CloudNoteDto>
    ): Map<String, CloudNoteDto> {
        val localDtos = localByUUID.mapValues { (_, note) -> CloudNoteDto.fromNote(note) }
        val allUUIDs = localDtos.keys + remoteByUUID.keys
        return allUUIDs.mapNotNull { uuid ->
            val local = localDtos[uuid]
            val remote = remoteByUUID[uuid]
            val merged = when {
                local != null && remote != null -> resolveConflict(local, remote)
                local != null -> local
                remote != null -> remote
                else -> null
            }
            merged?.let { uuid to it }
        }.toMap()
    }

    fun resolveConflict(lhs: CloudNoteDto, rhs: CloudNoteDto): CloudNoteDto {
        if (lhs.updatedAt > rhs.updatedAt) return lhs
        if (rhs.updatedAt > lhs.updatedAt) return rhs

        if (lhs.lastModifiedByDeviceId < rhs.lastModifiedByDeviceId) return lhs
        if (rhs.lastModifiedByDeviceId < lhs.lastModifiedByDeviceId) return rhs

        if (lhs.isDeleted != rhs.isDeleted) {
            return if (lhs.isDeleted) lhs else rhs
        }

        return lhs
    }

    /** [lhs] l'emporte sur [rhs] dans [resolveConflict], sans égalité parfaite (même date, même appareil, même état). */
    fun isStrictlyNewer(lhs: CloudNoteDto, rhs: CloudNoteDto): Boolean = when {
        lhs.updatedAt != rhs.updatedAt -> lhs.updatedAt > rhs.updatedAt
        lhs.lastModifiedByDeviceId != rhs.lastModifiedByDeviceId -> lhs.lastModifiedByDeviceId < rhs.lastModifiedByDeviceId
        else -> lhs.isDeleted && !rhs.isDeleted
    }

    /**
     * Faut-il envoyer la note d'ici ? [remote] est la copie de l'autre côté
     * telle qu'elle vient d'être lue (null : il ne l'a pas). Identiques : rien
     * à envoyer ; sinon seulement si celle d'ici l'emporte. Le cas « fichier
     * inchangé sur le serveur » ne passe pas par ici ([NextcloudSyncState]).
     * Même règle que macOS (SyncEngine.shouldUploadLocal).
     */
    fun shouldUploadLocal(local: CloudNoteDto, remote: CloudNoteDto?): Boolean =
        remote == null || (local != remote && isStrictlyNewer(local, remote))

    /**
     * Ce qu'il faut écrire en base pour une note reçue : elle-même si elle
     * l'emporte sur la ligne actuelle ([current], null si la note n'existe pas
     * ici), sinon null — la ligne reste telle quelle.
     */
    fun versionToWrite(current: CloudNoteDto?, incoming: CloudNoteDto): CloudNoteDto? {
        if (current == null) return incoming
        val winner = resolveConflict(current, incoming)
        return if (winner == current) null else winner
    }

    /** Les suppressions sont gardées 30 jours : ensuite purgées, et plus échangées. */
    val TOMBSTONE_RETENTION_MS: Long = TimeUnit.DAYS.toMillis(30)

    fun isExpiredTombstone(note: CloudNoteDto, cutoff: Long): Boolean =
        note.isDeleted && note.deletedAt != null && note.deletedAt < cutoff

    fun uuidFromRemoteHref(href: String): String? {
        val trimmed = href.trim()
        if (trimmed.endsWith("/")) return null
        val filename = trimmed.substringAfterLast("/")
        if (!filename.endsWith(".json")) return null
        // Le nom du fichier distant devient l'UUID local : mêmes règles.
        return filename.removeSuffix(".json").takeIf(NoteIdentifier::isValidUuid)
    }
}
