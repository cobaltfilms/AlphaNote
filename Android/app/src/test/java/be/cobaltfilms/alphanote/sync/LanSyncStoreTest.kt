package be.cobaltfilms.alphanote.sync

import be.cobaltfilms.alphanote.services.FakeSharedPreferences
import be.cobaltfilms.alphanote.services.PasswordSlot
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Emplacement de clé en mémoire ; `works = false` : le Keystore refuse, rien n'est écrit. */
private class MemorySlot(var works: Boolean = true, var legacyClearCopy: Boolean = false) : PasswordSlot {
    var value: String? = null

    override fun savePassword(password: String): Boolean {
        if (!works) return false
        value = password
        return true
    }
    override fun readPassword(): String? = value
    override fun clearPassword() {
        value = null
        legacyClearCopy = false
    }
    override fun isUsingFallback(): Boolean = legacyClearCopy
}

/**
 * L'appairage n'est enregistré que si la clé l'est : un Keystore qui refuse ne
 * laisse pas un téléphone « appairé » sans clé.
 */
class LanSyncStoreTest {
    private val mac = LanPairedMac("00112233445566778899aabbccddeeff", "Mac de test", ByteArray(LanProtocol.KEY_LENGTH) { it.toByte() })

    @Test
    fun refusedKeyLeavesThePhoneUnpaired() {
        val prefs = FakeSharedPreferences()
        val keys = MemorySlot(works = false)
        val store = LanSyncStore(prefs, keys, MemorySlot())

        assertFalse(store.savePairing(mac))
        assertFalse(store.isPaired)
        assertNull(store.pairedName)
        assertNull(store.pairing())
        assertNull(keys.value)
        assertTrue("rien d'écrit dans les réglages", prefs.values.isEmpty())
    }

    /** Après la révocation du protocole 1, l'invitation à appairer de nouveau reste tant que rien ne l'a remplacé. */
    @Test
    fun refusedKeyKeepsTheRepairingPrompt() {
        val prefs = FakeSharedPreferences(mapOf("paired_name" to "Ancien Mac"))
        val legacy = MemorySlot().apply { value = "ancien jeton" }
        val store = LanSyncStore(prefs, MemorySlot(works = false), legacy)
        assertTrue(store.revokeLegacyPairing())
        assertNull(legacy.value)
        assertTrue(store.needsRepairing)

        assertFalse(store.savePairing(mac))
        assertTrue(store.needsRepairing)
        assertFalse(store.isPaired)
    }

    @Test
    fun storedKeyMakesThePairingUsable() {
        val prefs = FakeSharedPreferences(mapOf("paired_name" to "Ancien Mac"))
        val keys = MemorySlot()
        val store = LanSyncStore(prefs, keys, MemorySlot())
        store.revokeLegacyPairing()

        assertTrue(store.savePairing(mac))
        assertTrue(store.isPaired)
        assertFalse(store.needsRepairing)
        assertEquals("Mac de test", store.pairedName)
        val paired = store.pairing()
        assertNotNull(paired)
        paired!!
        assertEquals(mac.serverId, paired.serverId)
        assertArrayEquals(mac.pairKey, paired.pairKey)
    }

    /** Le Keystore répond de nouveau : le même appairage, refait avec un nouveau code, aboutit. */
    @Test
    fun pairingSucceedsOnceTheKeystoreAnswersAgain() {
        val keys = MemorySlot(works = false)
        val store = LanSyncStore(FakeSharedPreferences(), keys, MemorySlot())
        assertFalse(store.savePairing(mac))
        keys.works = true
        assertTrue(store.savePairing(mac))
        assertTrue(store.isPaired)
    }

    @Test
    fun forgetDropsKeyAndPairing() {
        val keys = MemorySlot()
        val store = LanSyncStore(FakeSharedPreferences(), keys, MemorySlot())
        store.savePairing(mac)
        store.forget()
        assertFalse(store.isPaired)
        assertNull(keys.value)
        assertNull(store.pairing())
    }

    @Test
    fun hardwareProtectionFollowsTheSlotsLegacyClearCopy() {
        assertTrue(LanSyncStore(FakeSharedPreferences(), MemorySlot(), MemorySlot()).keyIsHardwareProtected)
        assertFalse(LanSyncStore(FakeSharedPreferences(), MemorySlot(legacyClearCopy = true), MemorySlot()).keyIsHardwareProtected)
    }
}
