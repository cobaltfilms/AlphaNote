package be.cobaltfilms.alphanote.sync

import be.cobaltfilms.alphanote.model.Note
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Finding nextcloud-sync-13 : « Restaurer » rend ce qui manque sans remplacer
 * de version plus récente, et les notes restaurées partent vers les autres
 * appareils (datées de maintenant, de ce téléphone).
 */
class BackupRestoreTest {
    private val now = 1_900_000_000_000

    private fun saved(uuid: String, content: String, updatedAt: Long, deleted: Boolean = false) = CloudNoteDto(
        uuid = uuid, content = content, keyword = "", title = "", position = 0, isPinned = false, archived = false,
        isDeleted = deleted, deletedAt = if (deleted) updatedAt else null, createdAt = 1_800_000_000_000, updatedAt = updatedAt,
        lastModifiedByDeviceId = "mac"
    )

    private fun local(uuid: String, content: String, updatedAt: Long, deleted: Boolean = false) =
        saved(uuid, content, updatedAt, deleted).toNote(existingId = 1, lastSyncedAt = updatedAt)

    @Test fun restoresWhatIsMissingAndKeepsNewerText() {
        val backup = listOf(
            saved("editee-depuis", "texte de la semaine dernière", updatedAt = 1_800_000_000_000),
            saved("supprimee-ici", "à retrouver", updatedAt = 1_800_000_000_000),
            saved("absente-ici", "perdue", updatedAt = 1_800_000_000_000),
            saved("suppression-sauvegardee", "x", updatedAt = 1_800_000_000_000, deleted = true),
            saved("../piege", "x", updatedAt = 1_800_000_000_000)
        )
        val here = listOf(
            local("editee-depuis", "texte d'aujourd'hui", updatedAt = 1_850_000_000_000),
            local("supprimee-ici", "à retrouver", updatedAt = 1_850_000_000_000, deleted = true),
            local("suppression-sauvegardee", "vivante ici", updatedAt = 1_700_000_000_000)
        ).associateBy(Note::uuid)

        val plan = BackupRestore.plan(backup, here, deviceId = "android-1", now = now)
        assertEquals(listOf("supprimee-ici", "absente-ici"), plan.map { it.uuid })
        plan.forEach { restored ->
            assertEquals(false, restored.isDeleted)
            assertEquals(null, restored.deletedAt)
            assertEquals(now, restored.updatedAt)
            assertEquals("android-1", restored.lastModifiedByDeviceId)
        }
        assertEquals("à retrouver", plan.first().content)
    }

    @Test fun aRestoredNoteWinsOverTheOtherDevices() {
        val restored = BackupRestore.plan(listOf(saved("n", "rendue", updatedAt = 1_800_000_000_000)), emptyMap(), "android-1", now).single()
        val onTheMac = saved("n", "supprimée", updatedAt = now - 1, deleted = true)
        assertEquals(restored, SyncMergePolicy.resolveConflict(restored, onTheMac))
        assertEquals(true, SyncMergePolicy.shouldUploadLocal(restored, onTheMac))
    }
}
