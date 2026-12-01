package be.cobaltfilms.alphanote.services

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Ce qui, dans [SecurePasswordStore], ne touche pas au Keystore : le sens de
 * isUsingFallback, et le drapeau hérité commun à tous les emplacements.
 */
class SecurePasswordStoreTest {

    @Test
    fun fallbackMeansALegacyClearCopyInThisSlotOnly() {
        val prefs = FakeSharedPreferences(mapOf("nextcloud_password_fb" to "secret", "keystore_failed" to true))
        assertTrue(SecurePasswordStore(prefs, slot = null).isUsingFallback())
        assertFalse("la clé Wi-Fi n'a jamais été en clair", SecurePasswordStore(prefs, slot = "lan2").isUsingFallback())
    }

    /** Effacer la clé Wi-Fi ne retire pas le drapeau tant que le mot de passe Nextcloud attend sa reprise. */
    @Test
    fun clearingTheWifiKeyLeavesTheOtherSlotsAlone() {
        val prefs = FakeSharedPreferences(mapOf(
            "nextcloud_password_fb" to "secret", "keystore_failed" to true,
            "lan2_password" to "chiffré", "lan2_password_iv" to "iv"
        ))
        SecurePasswordStore(prefs, slot = "lan2").clearPassword()
        assertFalse(prefs.contains("lan2_password"))
        assertFalse(prefs.contains("lan2_password_iv"))
        assertEquals("secret", prefs.getString("nextcloud_password_fb", null))
        assertTrue(prefs.getBoolean("keystore_failed", false))
    }

    @Test
    fun legacyFlagGoesWithTheLastClearCopy() {
        val prefs = FakeSharedPreferences(mapOf(
            "nextcloud_password_fb" to "a", "vault_master_password_fb" to "b", "keystore_failed" to true
        ))
        SecurePasswordStore(prefs, slot = null).clearPassword()
        assertTrue(prefs.contains("keystore_failed"))
        SecurePasswordStore(prefs, slot = "vault_master").clearPassword()
        assertFalse(prefs.contains("keystore_failed"))
        assertTrue(prefs.values.isEmpty())
    }
}
