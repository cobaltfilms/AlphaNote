package be.cobaltfilms.alphanote.sync

import be.cobaltfilms.alphanote.sync.NextcloudPasswordField.Account
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * w5-a6 : le mot de passe Nextcloud tapé dans les réglages est gardé quand la
 * synchro est activée ou la page quittée (comme sur Mac et iOS), mais jamais
 * avec un autre compte que celui pour lequel il a été tapé, ni avec un serveur
 * ou un identifiant en cours de saisie. Même scénario que
 * SharedCoreTests.testAutomaticSaveKeepsThePasswordWithTheAccountItWasTypedFor.
 */
class NextcloudPasswordFieldTest {
    private val first = Account("https://cloud.example.invalid", "moi")
    private val other = Account("https://autre.example.invalid", "moi")
    private val halfTyped = Account("https://aut", "")
    private val empty = Account("", " ")

    @Test
    fun automaticSaveKeepsThePasswordWithTheAccountItWasTypedFor() {
        // Tapé pour le premier compte, puis le serveur a changé : gardé avec le premier.
        assertEquals(first, NextcloudPasswordField.accountForAutomaticSave(typedFor = first, current = other))
        // Serveur en cours de saisie à la sortie : le compte complet d'avant.
        assertEquals(first, NextcloudPasswordField.accountForAutomaticSave(typedFor = first, current = halfTyped))
        // Rien de tapé : rien à garder.
        assertNull(NextcloudPasswordField.accountForAutomaticSave(typedFor = null, current = other))
        // Tapé avant le serveur et l'identifiant : gardé avec le compte rempli ensuite.
        assertEquals(other, NextcloudPasswordField.accountForAutomaticSave(typedFor = empty, current = other))
        assertNull(NextcloudPasswordField.accountForAutomaticSave(typedFor = empty, current = halfTyped))
    }

    /** Serveur et identifiant lus comme la synchro : sans espaces autour, https:// ajouté, sans « / » final (comme « Enregistrer »). */
    @Test
    fun accountIsReadAsTheSyncReadsIt() {
        assertEquals(first, Account(" https://cloud.example.invalid/ ", "moi\n"))
        assertEquals(first, Account("cloud.example.invalid", " moi"))
        assertEquals(Account("", ""), Account("  ", "\t"))
    }
}
