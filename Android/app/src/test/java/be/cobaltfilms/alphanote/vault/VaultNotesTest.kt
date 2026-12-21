package be.cobaltfilms.alphanote.vault

import be.cobaltfilms.alphanote.model.Note
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Règles de l'écran et de l'écriture d'une note sécurisée (VaultNotes) ; mêmes cas que VaultStoreTests.swift. */
class VaultNotesTest {
    private val salt = ByteArray(16) { (it + 1).toByte() }
    private val key = VaultEnvelope.deriveKey("correct horse", salt)

    private fun sealedRow(text: String): Note {
        val content = VaultEnvelope.seal(text, key, salt)
        return Note(id = 7, content = content, keyword = Note(content = content).detectKeyword())
    }

    /** En-tête « vault » effacé pendant la frappe, puis coffre refermé : écran du coffre, FLAG_SECURE, et le texte en clair quitte l'écran. */
    @Test
    fun headerErasedWhileTypingStaysInTheVault() {
        val stored = sealedRow("vault: Banque\ncode 1234")
        val shown = Note(id = 7, content = "Banque\ncode 1234")
        assertFalse("ancienne règle de l'écran (note.isVault) : éditeur sans protection", shown.isVault)

        val vaultNote = VaultNotes.belongsToVault(shown, stored)
        assertTrue(vaultNote)
        assertTrue(VaultNotes.showsLockScreen(vaultNote, shown, unlocked = false))
        assertEquals(stored, VaultNotes.afterLock(shown, stored, waiting = false))
        // Frappe pas encore écrite : gardée en mémoire derrière l'écran du coffre, chiffrée à l'ouverture.
        assertEquals(shown, VaultNotes.afterLock(shown, stored, waiting = true))
        // Une note ordinaire n'est pas concernée.
        val plain = Note(id = 8, content = "courses\nlait")
        assertFalse(VaultNotes.belongsToVault(plain, plain))
        assertEquals(plain, VaultNotes.afterLock(plain, plain, waiting = false))
    }

    /** Coffre ouvert, enveloppe d'un autre mot de passe maître : écran en lecture seule, aucune modification acceptée. */
    @Test
    fun envelopeThatDoesNotOpenIsReadOnly() {
        val foreign = sealedRow("vault: Mac\nsecret")
        assertTrue(VaultNotes.showsLockScreen(true, foreign, unlocked = true))
        assertFalse(VaultNotes.acceptsEdit(foreign))
        // Lettres ajoutées au bout de l'enveloppe : toujours refusées.
        assertFalse(VaultNotes.acceptsEdit(foreign.copy(content = foreign.content + "A")))

        val opened = Note(id = 7, content = "vault: Mac\nsecret", keyword = "vault")
        assertFalse(VaultNotes.showsLockScreen(true, opened, unlocked = true))
        assertTrue(VaultNotes.acceptsEdit(opened))
    }

    /** À l'ouverture du coffre : note « vault » restée en clair (partage, import, synchro) ou enveloppe de l'ancien format. */
    @Test
    fun clearVaultNotesAreSealedAtUnlock() {
        val clear = Note(id = 1, content = "vault: Wifi\nmot de passe", keyword = "vault")
        assertTrue(VaultNotes.needsSealing(clear))
        assertFalse(VaultNotes.needsSealing(clear.copy(isDeleted = true)))
        assertFalse(VaultNotes.needsSealing(sealedRow("vault: Wifi\nmot de passe")))
        assertFalse(VaultNotes.needsSealing(Note(id = 2, content = "courses\nlait")))
        for ((_, legacy) in VaultEnvelopeTest.LEGACY_VECTORS) assertTrue(legacy, VaultNotes.needsSealing(Note(id = 3, content = legacy)))
    }

    /**
     * Ligne écrite en clair par une version d'avant (en-tête « vault » suivi d'un
     * U+2028, lu alors comme une note ordinaire : mot-clé enregistré vide). Le Mac
     * la tient pour sécurisée : elle est chiffrée à l'ouverture du coffre, sans
     * attendre qu'on la retape.
     */
    @Test
    fun aClearRowSavedWithAnOldKeywordIsSealedAtUnlock() {
        assertTrue(VaultNotes.needsSealing(Note(id = 4, content = "vault\u2028code 1234", keyword = "")))
        assertTrue(VaultNotes.needsSealing(Note(id = 5, content = "vault: Banque\u2029code 1234", keyword = "")))
        assertFalse(VaultNotes.needsSealing(Note(id = 6, content = "Courses\u2028vault: Banque", keyword = "")))
    }

    /** Une note sécurisée n'a jamais de rappel : ceux d'avant son entrée au coffre sont annulés (texte vide), comme sur macOS/iOS. */
    @Test
    fun vaultNotesHaveNoReminders() {
        assertEquals("" to "", VaultNotes.reminderSource(sealedRow("vault: Dentiste\ndemain 9:00")))
        assertEquals("" to "", VaultNotes.reminderSource(sealedRow("Dentiste\ndemain 9:00")))
        assertEquals("" to "", VaultNotes.reminderSource(Note(content = "vault: Dentiste\ndemain 9:00", keyword = "vault")))
        val plain = Note(content = "Dentiste\ndemain 9:00")
        assertEquals(plain.effectiveTitle to plain.content, VaultNotes.reminderSource(plain))
    }

    @Test
    fun unopenableNoticeCountsNotes() {
        assertNull(VaultNotes.unopenableNotice(0))
        assertTrue(VaultNotes.unopenableNotice(1)!!.startsWith("Coffre ouvert. Une note"))
        assertTrue(VaultNotes.unopenableNotice(3)!!.contains("3 notes sécurisées"))
    }
}
