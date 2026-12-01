package be.cobaltfilms.alphanote.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

/**
 * Entrées de la synchro (faille N1) : une note dont l'UUID n'est pas un
 * identifiant est refusée avant d'atteindre la base ou le disque.
 */
class NoteIdentifierSyncTest {

    private fun noteJson(uuid: String): String = org.json.JSONObject()
        .put("schemaVersion", 1).put("uuid", uuid).put("content", "").put("keyword", "").put("title", "")
        .put("position", 0).put("isPinned", false).put("archived", false).put("isDeleted", false)
        .put("deletedAt", org.json.JSONObject.NULL)
        .put("createdAt", "2026-12-01T10:00:00.000Z").put("updatedAt", "2026-12-01T10:00:00.000Z")
        .put("lastModifiedByDeviceId", "x")
        .toString()

    @Test fun decodeNoteRefusesUnsafeUuid() {
        for (uuid in listOf("../../../../Movies", "../../databases", "..", "", "a.b", "a b", "a".repeat(101), "NOTE-1", "0B6E1D3C-1111-4222-8333-444455556666")) {
            assertThrows(uuid, InvalidNoteIdentifierException::class.java) { CloudJsonCoder.decodeNote(noteJson(uuid)) }
        }
        assertEquals("note-1", CloudJsonCoder.decodeNote(noteJson("note-1")).uuid)
    }

    /** Fichier `notes/evil.json` dont le champ uuid est un autre identifiant : refusé. */
    @Test fun nextcloudNoteMustCarryTheUuidOfItsFileName() {
        assertThrows(InvalidNoteIdentifierException::class.java) { CloudJsonCoder.decodeNote(noteJson("../../../../Movies"), expectedUuid = "evil") }
        assertThrows(InvalidNoteIdentifierException::class.java) { CloudJsonCoder.decodeNote(noteJson("autre"), expectedUuid = "evil") }
        assertEquals("note-1", CloudJsonCoder.decodeNote(noteJson("note-1"), expectedUuid = "note-1").uuid)
    }

    /** Liste reçue du Mac : la note piégée est ignorée, les autres passent. */
    @Test fun noteListSkipsUnsafeUuids() {
        val json = "[${noteJson("note-1")},${noteJson("../../../../Movies")},${noteJson("note-2")}]"
        assertEquals(listOf("note-1", "note-2"), CloudJsonCoder.decodeNotes(json).map { it.uuid })
    }

    @Test fun backupSkipsUnsafeUuids() {
        val json = """{"schemaVersion":1,"deviceId":"d","exportedAt":"2026-12-01T10:00:00.000Z","notes":[${noteJson("../x")},${noteJson("note-1")}]}"""
        assertEquals(listOf("note-1"), CloudJsonCoder.decodeBackup(json).notes.map { it.uuid })
    }

    @Test fun remoteHrefWithUnsafeNameIsSkipped() {
        val base = "/remote.php/dav/files/paul/AlphaNote/notes/"
        assertEquals("0b6e1d3c-1111-4222-8333-444455556666", SyncMergePolicy.uuidFromRemoteHref(base + "0b6e1d3c-1111-4222-8333-444455556666.json"))
        for (name in listOf("..%2F..%2FMovies.json", "%2E%2E.json", "a%20b.json", "a.b.json", ".json", "..json")) {
            assertNull(name, SyncMergePolicy.uuidFromRemoteHref(base + name))
        }
    }
}
