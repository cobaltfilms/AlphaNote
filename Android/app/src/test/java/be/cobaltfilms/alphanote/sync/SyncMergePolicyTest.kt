package be.cobaltfilms.alphanote.sync

import be.cobaltfilms.alphanote.model.Note
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class SyncMergePolicyTest {
    @Test
    fun newerUpdatedAtWinsConflict() {
        val older = cloudNote(uuid = "note-1", content = "local", updatedAt = 1000)
        val newer = cloudNote(uuid = "note-1", content = "remote", updatedAt = 2000)

        assertEquals(newer, SyncMergePolicy.resolveConflict(older, newer))
    }

    @Test
    fun deletedNoteWinsWhenTimestampsTie() {
        val active = cloudNote(uuid = "note-1", isDeleted = false, updatedAt = 1000, deviceId = "b")
        val deleted = cloudNote(uuid = "note-1", isDeleted = true, updatedAt = 1000, deviceId = "b")

        assertEquals(deleted, SyncMergePolicy.resolveConflict(active, deleted))
    }

    @Test
    fun localMissingRemotesAreMerged() {
        val local = Note(uuid = "local-1", content = "local", updatedAt = 1000, createdAt = 1000)
        val remote = cloudNote(uuid = "remote-1", content = "remote", updatedAt = 1000)

        val merged = SyncMergePolicy.merge(mapOf(local.uuid to local), mapOf(remote.uuid to remote))

        assertEquals(setOf("local-1", "remote-1"), merged.keys)
    }

    /**
     * La copie comparée est toujours une vraie copie de l'autre côté (lue sur
     * le serveur ou reçue du Mac) : identique, rien ne part. Le cas « fichier
     * Nextcloud inchangé » passe par l'empreinte ([NextcloudNotesPassTest]).
     */
    @Test
    fun uploadWhenLocalWinsOrRemoteIsMissing() {
        val local = cloudNote(uuid = "note-1", content = "local", updatedAt = 2000)
        val remote = cloudNote(uuid = "note-1", content = "remote", updatedAt = 1000)

        assertTrue(SyncMergePolicy.shouldUploadLocal(local, remote))
        assertTrue(SyncMergePolicy.shouldUploadLocal(local, remote = null))
        assertFalse(SyncMergePolicy.shouldUploadLocal(local, local))
        assertFalse(SyncMergePolicy.shouldUploadLocal(remote, local))
    }

    /** Égalité parfaite (date, appareil, suppression) mais textes différents : personne n'envoie, pas de ping-pong. */
    @Test
    fun aFullTieIsNeverSentBackAndForth() {
        val here = cloudNote(uuid = "note-1", content = "ici", updatedAt = 1000, deviceId = "b")
        val there = cloudNote(uuid = "note-1", content = "là-bas", updatedAt = 1000, deviceId = "b")
        assertFalse(SyncMergePolicy.shouldUploadLocal(here, there))
        assertFalse(SyncMergePolicy.shouldUploadLocal(there, here))
        assertTrue(SyncMergePolicy.shouldUploadLocal(cloudNote(uuid = "note-1", updatedAt = 1000, deviceId = "a"), there))
    }

    /** Une note reçue n'est écrite que si elle l'emporte sur la ligne (NoteRepository.mergeFromSync). */
    @Test
    fun versionToWriteNeverReplacesANewerRow() {
        val stored = cloudNote(uuid = "note-1", content = "ici", updatedAt = 3000)
        assertNull(SyncMergePolicy.versionToWrite(stored, cloudNote(uuid = "note-1", content = "plus ancienne", updatedAt = 2000)))
        assertNull(SyncMergePolicy.versionToWrite(stored, stored))
        val newer = cloudNote(uuid = "note-1", content = "plus récente", updatedAt = 4000)
        // Écrite avec son étagère connue (ici : jamais rangée, la copie n'en disait rien).
        val known = newer.copy(shelf = be.cobaltfilms.alphanote.domain.ShelfState.NEVER)
        assertEquals(known, SyncMergePolicy.versionToWrite(stored, newer))
        assertEquals(known, SyncMergePolicy.versionToWrite(null, newer))
    }

    /**
     * Le nettoyage des notes vides date la suppression juste après la version
     * vide (NoteDao.softDeleteIfStillEmpty : updatedAt + 1) : un texte tapé ailleurs
     * après elle l'emporte, la même version vide perd.
     */
    @Test
    fun anEmptyNoteCleanupLosesToTextTypedLater() {
        val blank = cloudNote(uuid = "note-1", content = "", updatedAt = 1000, deviceId = "android-1")
        val cleanup = blank.copy(isDeleted = true, deletedAt = 9000, updatedAt = blank.updatedAt + 1)
        val typedOnTheMac = cloudNote(uuid = "note-1", content = "texte", updatedAt = 5000, deviceId = "mac")
        assertEquals(typedOnTheMac, SyncMergePolicy.resolveConflict(cleanup, typedOnTheMac))
        assertEquals(cleanup, SyncMergePolicy.resolveConflict(blank, cleanup))
    }

    /** Même empreinte que macOS (SyncEngineTests.testSyncSignatureMatchesAndroid). */
    @Test
    fun syncSignatureMatchesMacOS() {
        val note = CloudNoteDto(
            uuid = "0b6e1d3c-aaaa-4bbb-8ccc-444455556666", content = "list: courses\nlait", keyword = "list", title = "",
            position = 3, isPinned = true, archived = false, isDeleted = false, deletedAt = null,
            createdAt = 1_800_000_000_000, updatedAt = 1_800_000_060_123, lastModifiedByDeviceId = "mac-test"
        )
        assertEquals("b3185b120555ef210207275e67be7d4ed8bf0c0f99a95eb8f325b54d2667bd22", note.syncSignature())
        val deleted = note.copy(
            content = "é", keyword = "", position = 0, isPinned = false, archived = true, isDeleted = true,
            deletedAt = 1_800_000_120_000, updatedAt = 1_800_000_120_000, lastModifiedByDeviceId = "android-1"
        )
        assertEquals("34bb7aa9f8c12af74da54e862a5b29a1dac2ff9009bd52fc22bc5c95b13f448c", deleted.syncSignature())
        assertNotEquals(note.syncSignature(), note.copy(isPinned = false).syncSignature())
    }

    @Test
    fun uuidIsExtractedFromRemoteJsonHref() {
        assertEquals("abc-123", SyncMergePolicy.uuidFromRemoteHref("/remote.php/dav/files/me/AlphaNote/notes/abc-123.json"))
        assertEquals(null, SyncMergePolicy.uuidFromRemoteHref("/remote.php/dav/files/me/AlphaNote/notes/"))
        assertEquals(null, SyncMergePolicy.uuidFromRemoteHref("readme.md"))
    }

    private fun cloudNote(
        uuid: String,
        content: String = "",
        updatedAt: Long = 1000,
        isDeleted: Boolean = false,
        deviceId: String = "android-test"
    ): CloudNoteDto {
        return CloudNoteDto(
            uuid = uuid,
            content = content,
            keyword = "",
            title = "",
            position = 0,
            isPinned = false,
            archived = false,
            isDeleted = isDeleted,
            deletedAt = if (isDeleted) updatedAt else null,
            createdAt = 1000,
            updatedAt = updatedAt,
            lastModifiedByDeviceId = deviceId
        )
    }
}
