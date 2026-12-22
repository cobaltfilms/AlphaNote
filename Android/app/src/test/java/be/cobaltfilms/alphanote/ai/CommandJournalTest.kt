package be.cobaltfilms.alphanote.ai

import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.time.Duration
import java.time.Instant

/** Journal local des demandes ⌘K : cas partagés avec Apple (docs/vectors/command-journal-v1.json). */
class CommandJournalTest {
    private val dir: File = Files.createTempDirectory("journal").toFile()
    private var clock = Instant.parse("2026-12-22T09:00:00Z")
    private fun journal() = CommandJournal(dir, now = { clock })

    @After fun cleanUp() { dir.deleteRecursively() }

    private fun vectors(): JSONObject {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/command-journal-v1.json")
            if (file.isFile) return JSONObject(file.readText())
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/command-journal-v1.json introuvable")
    }

    @Test fun sharedDocumentParsesAndRoundTrips() {
        val v = vectors()
        assertEquals(CommandJournal.MAX_ENTRIES, v.getInt("maxEntries"))
        assertEquals(CommandJournal.AUTO_OFF_DAYS, v.getLong("autoOffDays"))
        val doc = v.getJSONObject("document")
        assertEquals(CommandJournal.FORMAT, doc.getString("format"))
        assertEquals(CommandJournal.VERSION, doc.getInt("version"))
        val entries = CommandJournal.parse(doc)
        assertEquals(4, entries.size)
        assertEquals("timer", entries[0].rule)
        assertNull(entries[0].suggestion)
        assertEquals(CommandJournal.Suggested("list", "local"), entries[1].suggestion)
        assertEquals(listOf("appliquer", "annuler"), entries[1].then)
        assertNull(entries[1].rule)
        // Clé « suggestion » absente : null.
        assertNull(entries[2].suggestion)
        assertEquals("asks", entries[2].outcome)
        assertFalse(entries[3].wrote)
        val again = CommandJournal.document(entries, doc.getString("platform"), doc.getString("exportedAt"))
        assertEquals(entries, CommandJournal.parse(JSONObject(again.toString())))
        assertEquals(doc.getString("exportedAt"), again.getString("exportedAt"))
        // Chaque entrée écrite a toutes ses clés, null compris.
        val written = again.getJSONArray("entries").getJSONObject(0)
        for (key in listOf("id", "at", "text", "outcome", "rule", "wrote", "suggestion", "then")) assertTrue(key, written.has(key))
    }

    @Test fun expiryMatchesSharedVectors() {
        val cases = vectors().getJSONArray("expiry")
        for (i in 0 until cases.length()) {
            val c = cases.getJSONObject(i)
            assertEquals(c.toString(), c.getBoolean("expired"),
                CommandJournal.isExpired(Instant.parse(c.getString("enabledAt")), Instant.parse(c.getString("now"))))
        }
    }

    @Test fun offByDefaultAndRecordsNothing() {
        val j = journal()
        assertFalse(j.isEnabled())
        assertNull(j.record("minuteur 5 min", CommandJournal.RULE, "timer", true, fromVault = false))
        assertEquals(0, j.count())
        assertFalse(File(dir, CommandJournal.FILE_NAME).exists())
    }

    @Test fun recordsWithStampAndPlatform() {
        val j = journal()
        j.setEnabled(true)
        val id = j.record("  pain lait  ", CommandJournal.INBOX, null, true, CommandJournal.Suggested("list", "local"), fromVault = false)
        assertNotNull(id)
        val doc = JSONObject(File(dir, CommandJournal.FILE_NAME).readText())
        assertEquals("Android", doc.getString("platform"))
        assertFalse(doc.has("exportedAt"))
        val entry = CommandJournal.parse(doc).single()
        assertEquals("pain lait", entry.text)
        assertEquals("2026-12-22T09:00:00Z", entry.at)
        assertEquals(id, entry.id)
        assertTrue(Regex("[0-9a-f-]{36}").matches(entry.id))
        // Un nouveau journal relit le fichier.
        assertEquals(1, journal().count())
        val exported = JSONObject(j.exportJson())
        assertEquals("2026-12-22T09:00:00Z", exported.getString("exportedAt"))
    }

    @Test fun neverRecordsFromAVaultNote() {
        val j = journal()
        j.setEnabled(true)
        assertNull(j.record("code 1234", CommandJournal.RULE, null, false, fromVault = true))
        assertEquals(0, j.count())
        assertFalse(File(dir, CommandJournal.FILE_NAME).exists())
    }

    @Test fun capDropsOldest() {
        // Borne réduite pour le test (5 000 dans l'app, vérifiée contre le vecteur).
        val j = CommandJournal(dir, now = { clock }, maxEntries = 50)
        j.setEnabled(true)
        repeat(53) { j.record("demande $it", CommandJournal.RULE, "math", true, fromVault = false) }
        val entries = journal().entries()
        assertEquals(50, entries.size)
        assertEquals("demande 3", entries.first().text)
        assertEquals("demande 52", entries.last().text)
    }

    @Test fun turnsItselfOffAfter21DaysWithNotice() {
        val j = journal()
        j.setEnabled(true)
        j.record("a", CommandJournal.RULE, "timer", true, fromVault = false)
        clock = clock.plus(Duration.ofDays(21)).minusSeconds(1)
        assertTrue(j.isEnabled())
        assertNull(j.autoOffNotice())
        clock = clock.plusSeconds(1)
        assertNull(j.record("b", CommandJournal.RULE, "timer", true, fromVault = false))
        assertFalse(j.isEnabled())
        assertEquals(CommandJournal.AUTO_OFF_NOTICE, j.autoOffNotice())
        assertEquals(1, j.count()) // les entrées restent
        j.clear()
        assertEquals(0, j.count())
        assertNull(j.autoOffNotice())
        assertFalse(File(dir, CommandJournal.FILE_NAME).exists())
        j.setEnabled(true)
        assertTrue(j.isEnabled())
    }

    @Test fun followUpsAreNotedThroughLinks() {
        val j = journal()
        j.setEnabled(true)
        val links = CommandJournalLinks(j)
        // Boîte de réception, « Appliquer : … », puis « Annuler » de l'action appliquée.
        links.record("pain lait", CommandJournal.INBOX, null, true, CommandJournal.Suggested("list", "local"), fromVault = false, actionId = 10)
        links.follow(CommandJournal.APPLY, actionId = 10, newActionId = 11)
        links.follow(CommandJournal.UNDO, actionId = 11)
        // Aperçu de rédaction annulé.
        links.record("traduis en anglais", CommandJournal.WRITING, "writing", false, fromVault = false, previewId = 5)
        links.follow(CommandJournal.UNDO, previewId = 5)
        links.follow(CommandJournal.UNDO, previewId = 5) // déjà noté : rien de plus
        // Heure choisie pour un rappel.
        links.record("rappelle-moi demain", CommandJournal.ASKS, "reminder", false, fromVault = false, choiceId = 7)
        links.follow(CommandJournal.APPLY, choiceId = 7, newActionId = 12)
        // Inconnu : rien.
        links.follow(CommandJournal.UNDO, actionId = 99)
        val entries = j.entries()
        assertEquals(listOf("appliquer", "annuler"), entries[0].then)
        assertEquals(listOf("annuler"), entries[1].then)
        assertEquals(listOf("appliquer"), entries[2].then)
    }

    @Test fun unreadableFileStartsEmpty() {
        dir.mkdirs()
        File(dir, CommandJournal.FILE_NAME).writeText("{pas du json")
        val j = journal()
        j.setEnabled(true)
        assertEquals(0, j.count())
        assertNotNull(j.record("x", CommandJournal.CANCELLED, null, false, fromVault = false))
        assertEquals(1, journal().count())
    }

    @Test fun missingOrUnreadableEnableDateMeansExpired() {
        dir.mkdirs()
        File(dir, CommandJournal.STATE_FILE_NAME).writeText("""{"enabled":true}""")
        assertFalse(journal().isEnabled())
        assertEquals(CommandJournal.AUTO_OFF_NOTICE, journal().autoOffNotice())
        File(dir, CommandJournal.STATE_FILE_NAME).writeText("""{"enabled":true,"enabledAt":"hier"}""")
        assertFalse(journal().isEnabled())
        assertNull(journal().record("x", CommandJournal.RULE, null, false, fromVault = false))
    }

    @Test fun exportedCopyGoesWithTheJournal() {
        val exports = File(dir, "exports").apply { mkdirs() }
        val copy = File(exports, CommandJournal.EXPORT_FILE_NAME)
        fun withExports() = CommandJournal(dir, now = { clock }, exportDirectory = exports)
        // Effacer le journal.
        copy.writeText("{}")
        withExports().apply { setEnabled(true); record("a", CommandJournal.RULE, null, true, fromVault = false); clear() }
        assertFalse(copy.exists())
        // Coupé tout seul.
        copy.writeText("{}")
        clock = clock.plus(Duration.ofDays(22))
        assertFalse(withExports().isEnabled())
        assertFalse(copy.exists())
        // Au lancement, journal coupé.
        copy.writeText("{}")
        withExports().removeStaleExport()
        assertFalse(copy.exists())
        // Journal actif : la copie reste (un partage peut être en cours).
        withExports().setEnabled(true)
        copy.writeText("{}")
        withExports().removeStaleExport()
        assertTrue(copy.exists())
    }

    @Test fun logPathRefusesVaultRequests() {
        val j = journal()
        j.setEnabled(true)
        val links = CommandJournalLinks(j)
        // Le chemin qu'emprunte la barre (NoteViewModel.routeQuestion → links.record).
        assertNull(links.record("code 1234", CommandJournal.RULE, "code", true, fromVault = true, actionId = 1))
        links.follow(CommandJournal.UNDO, actionId = 1) // rien n'est lié
        assertEquals(0, j.count())
        assertFalse(File(dir, CommandJournal.FILE_NAME).exists())
    }
}
