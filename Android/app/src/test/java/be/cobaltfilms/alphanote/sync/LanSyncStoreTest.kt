package be.cobaltfilms.alphanote.sync

import be.cobaltfilms.alphanote.services.FakeSharedPreferences
import be.cobaltfilms.alphanote.services.MemoryPasswordSlot
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * L'appairage n'est enregistré que si la clé l'est : un Keystore qui refuse ne
 * laisse pas un téléphone « appairé » sans clé.
 */
class LanSyncStoreTest {
    private val mac = LanPairedMac("00112233445566778899aabbccddeeff", "Mac de test", ByteArray(LanProtocol.KEY_LENGTH) { it.toByte() })

    @Test
    fun refusedKeyLeavesThePhoneUnpaired() {
        val prefs = FakeSharedPreferences()
        val keys = MemoryPasswordSlot(works = false)
        val store = LanSyncStore(prefs, keys, MemoryPasswordSlot())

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
        val legacy = MemoryPasswordSlot().apply { value = "ancien jeton" }
        val store = LanSyncStore(prefs, MemoryPasswordSlot(works = false), legacy)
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
        val keys = MemoryPasswordSlot()
        val store = LanSyncStore(prefs, keys, MemoryPasswordSlot())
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
        val keys = MemoryPasswordSlot(works = false)
        val store = LanSyncStore(FakeSharedPreferences(), keys, MemoryPasswordSlot())
        assertFalse(store.savePairing(mac))
        keys.works = true
        assertTrue(store.savePairing(mac))
        assertTrue(store.isPaired)
    }

    @Test
    fun forgetDropsKeyAndPairing() {
        val keys = MemoryPasswordSlot()
        val store = LanSyncStore(FakeSharedPreferences(), keys, MemoryPasswordSlot())
        store.savePairing(mac)
        store.forget()
        assertFalse(store.isPaired)
        assertNull(keys.value)
        assertNull(store.pairing())
    }

    @Test
    fun hardwareProtectionFollowsTheSlotsLegacyClearCopy() {
        assertTrue(LanSyncStore(FakeSharedPreferences(), MemoryPasswordSlot(), MemoryPasswordSlot()).keyIsHardwareProtected)
        assertFalse(LanSyncStore(FakeSharedPreferences(), MemoryPasswordSlot(legacyClearCopy = true), MemoryPasswordSlot()).keyIsHardwareProtected)
    }

    /**
     * lan-sync-6 : après l'effacement de l'ancien appairage, la liste des notes
     * le dit une fois (les réglages, eux, tant qu'il le faut) ; plus du tout
     * une fois un Mac appairé.
     */
    @Test
    fun repairingNoticeIsShownOnce() {
        val prefs = FakeSharedPreferences(mapOf("paired_name" to "Ancien Mac"))
        val store = LanSyncStore(prefs, MemoryPasswordSlot(), MemoryPasswordSlot())
        assertFalse("rien à dire avant l'effacement", store.repairingNoticePending)
        assertTrue(store.revokeLegacyPairing())
        assertTrue(store.repairingNoticePending)
        store.markRepairingNoticeShown()
        assertFalse(store.repairingNoticePending)
        assertTrue("les réglages le disent toujours", store.needsRepairing)

        val again = LanSyncStore(FakeSharedPreferences(mapOf("paired_name" to "Ancien Mac")), MemoryPasswordSlot(), MemoryPasswordSlot())
        again.revokeLegacyPairing()
        assertTrue(again.savePairing(mac))
        assertFalse("appairé de nouveau : plus d'avis", again.repairingNoticePending)
    }
}
