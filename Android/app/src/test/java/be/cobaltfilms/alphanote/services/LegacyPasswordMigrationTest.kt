package be.cobaltfilms.alphanote.services

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Copie en clair laissée par AlphaNote ≤ 0.6.2 : chiffrée dès que le Keystore
 * répond, jamais perdue tant qu'il refuse (mot de passe maître du coffre).
 */
class LegacyPasswordMigrationTest {

    /** Le câblage de SecurePasswordStore.readPassword, avec un Keystore qu'on peut faire échouer. */
    private class Store(var legacy: String?, var keystoreWorks: Boolean) {
        var encrypted: String? = null

        fun read(): String? {
            val clear = legacy ?: return encrypted
            return LegacyPasswordMigration.migrate(
                clear,
                encrypt = {
                    if (keystoreWorks) { encrypted = it; legacy = null }
                    keystoreWorks
                },
                discard = { legacy = null }
            )
        }
    }

    @Test
    fun workingKeystoreEncryptsThenDropsTheClearCopy() {
        val store = Store(legacy = "mot de passe maître", keystoreWorks = true)
        assertEquals("mot de passe maître", store.read())
        assertNull("plus de copie en clair", store.legacy)
        assertEquals("mot de passe maître", store.encrypted)
        assertEquals("mot de passe maître", store.read())
    }

    /** Le Keystore refuse encore : le mot de passe reste lisible aux lancements suivants. */
    @Test
    fun failingKeystoreKeepsTheOnlyCopyOfThePassword() {
        val store = Store(legacy = "mot de passe maître", keystoreWorks = false)
        assertEquals("mot de passe maître", store.read())
        assertEquals("toujours là : c'est la seule copie", "mot de passe maître", store.legacy)
        assertNull(store.encrypted)
        assertEquals("mot de passe maître", store.read())
    }

    @Test
    fun migrationIsRetriedUntilTheKeystoreAnswers() {
        val store = Store(legacy = "jeton", keystoreWorks = false)
        assertEquals("jeton", store.read())
        store.keystoreWorks = true
        assertEquals("jeton", store.read())
        assertNull(store.legacy)
        assertEquals("jeton", store.encrypted)
    }

    @Test
    fun blankLegacyCopyIsDiscarded() {
        val store = Store(legacy = "  ", keystoreWorks = false)
        assertNull(store.read())
        assertNull(store.legacy)
    }
}
