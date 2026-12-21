package be.cobaltfilms.alphanote.vault

import androidx.biometric.BiometricManager
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Before
import org.junit.Test

/** Coffre Android : mêmes cas que VaultTests.swift (macOS/iOS). */
class VaultKeyringTest {
    private class MemoryHolder : VaultKeyring.PasswordHolder {
        var value: String? = null
        override fun read() = value
        override fun save(password: String): Boolean { value = password; return true }
        override fun clear() { value = null }
    }

    @Before
    fun reset() = VaultKeyring.initForTesting(MemoryHolder())

    @Test
    fun sealsOnlyWhenUnlocked() {
        assertNull(VaultKeyring.seal("vault\nx"))
        assertThrows(VaultKeyring.UnlockError::class.java) { VaultKeyring.setUp("court", emptyList()) }
        VaultKeyring.setUp("correct horse", emptyList())
        val sealed = VaultKeyring.seal("vault: A\nsecret")!!
        assertEquals("vault: A\nsecret", VaultKeyring.open(sealed))

        VaultKeyring.lock()
        assertNull(VaultKeyring.open(sealed))
        assertThrows(VaultKeyring.UnlockError::class.java) { VaultKeyring.unlock("wrong horse") }
        VaultKeyring.unlock("correct horse")
        assertEquals("vault: A\nsecret", VaultKeyring.open(sealed))
    }

    /** Note écrite sur le Mac (vecteur figé) : le téléphone l'ouvre avec le même mot de passe. */
    @Test
    fun secondDeviceMustUseTheSamePassword() {
        val fromMac = VaultEnvelopeTest.KNOWN_VECTOR
        assertThrows(VaultKeyring.UnlockError::class.java) { VaultKeyring.setUp("another one", listOf(fromMac)) }
        VaultKeyring.setUp("correct horse", listOf(fromMac))
        assertEquals("vault: Test\nmot de passe : é1", VaultKeyring.open(fromMac))
        // Les notes écrites ensuite reprennent le même sel.
        val next = VaultKeyring.seal("vault\ny")
        assertNotNull(next)
        assertEquals(VaultEnvelope.parse(fromMac)!!.salt.toList(), VaultEnvelope.parse(next!!)!!.salt.toList())
    }

    /**
     * Deuxième appareil, notes de deux mots de passe (A d'un appareil, B d'un
     * autre) : le mot de passe A est accepté même si la première note est en
     * B, et la note qu'il n'ouvre pas est comptée. Refus seulement s'il n'en
     * ouvre aucune. Même cas que VaultTests.swift.
     */
    @Test
    fun setUpAcceptsThePasswordThatOpensSomeNotes() {
        VaultKeyring.setUp("correct horse", emptyList())
        val sealedA = VaultKeyring.seal("vault: A\nsecret A")!!
        VaultKeyring.initForTesting(MemoryHolder())
        VaultKeyring.setUp("another horse", emptyList())
        val sealedB = VaultKeyring.seal("vault: B\nsecret B")!!
        VaultKeyring.initForTesting(MemoryHolder())

        assertThrows(VaultKeyring.UnlockError::class.java) { VaultKeyring.setUp("third horse!", listOf(sealedB, sealedA)) }
        val outcome = VaultKeyring.setUp("correct horse", listOf(sealedB, sealedA))
        assertEquals(1, outcome.unopenable)
        assertEquals("vault: A\nsecret A", VaultKeyring.open(sealedA))
        assertNull(VaultKeyring.open(sealedB))
        assertEquals(VaultEnvelope.parse(sealedA)!!.salt.toList(), VaultEnvelope.parse(VaultKeyring.seal("vault\nx")!!)!!.salt.toList())
    }

    /** Sel perdu alors que le mot de passe est gardé : le coffre s'ouvre ET chiffre (même cas que VaultTests.swift). */
    @Test
    fun unlockWithoutPrimarySaltStillSeals() {
        VaultKeyring.initForTesting(MemoryHolder().apply { value = "correct horse" })
        VaultKeyring.unlock("correct horse")
        val sealed = VaultKeyring.seal("vault: B\nnouvelle")
        assertNotNull(sealed)
        assertEquals("vault: B\nnouvelle", VaultKeyring.open(sealed!!))
    }

    /** Le Keystore refuse le mot de passe : ouvert pour la session, puis, au verrouillage, le formulaire de mise en place revient (le déverrouillage ne pourrait plus réussir). */
    @Test
    fun keystoreRefusalBringsBackTheSetUpForm() {
        VaultKeyring.initForTesting(object : VaultKeyring.PasswordHolder {
            override fun read(): String? = null
            override fun save(password: String) = false
            override fun clear() {}
        })
        val outcome = VaultKeyring.setUp("correct horse", emptyList())
        assertFalse(outcome.saved)
        val sealed = VaultKeyring.seal("vault: A\nsecret")!!
        VaultKeyring.lock()
        assertFalse(VaultKeyring.isConfigured.value)
        VaultKeyring.setUp("correct horse", listOf(sealed))
        assertEquals("vault: A\nsecret", VaultKeyring.open(sealed))
    }

    /** Une seule dérivation PBKDF2 pour une mise en place sur un deuxième appareil : la clé vérifiée sert ensuite à sceller. */
    @Test
    fun setUpReusesTheKeyItVerified() {
        val fromMac = VaultEnvelopeTest.KNOWN_VECTOR
        var derivations = 0
        VaultKeyring.deriveKey = { password, salt, iterations -> derivations++; VaultEnvelope.deriveKey(password, salt, iterations) }
        try {
            VaultKeyring.setUp("correct horse", listOf(fromMac))
            assertNotNull(VaultKeyring.seal("vault\ny"))
            Thread.sleep(200) // la dérivation de fond lancée à l'ouverture
            assertEquals(1, derivations)
        } finally {
            VaultKeyring.deriveKey = VaultEnvelope::deriveKey
        }
    }

    /** Android 9 et 10 : BIOMETRIC_STRONG | DEVICE_CREDENTIAL n'y existe pas (l'empreinte n'était jamais proposée). */
    @Test
    fun biometricAuthenticatorsAreSupportedOnEveryVersion() {
        val strongOrCredential = BiometricManager.Authenticators.BIOMETRIC_STRONG or BiometricManager.Authenticators.DEVICE_CREDENTIAL
        for (sdk in listOf(28, 29)) assertNotEquals(strongOrCredential, VaultKeyring.authenticatorsFor(sdk))
        for (sdk in listOf(26, 27, 30, 34)) assertEquals(strongOrCredential, VaultKeyring.authenticatorsFor(sdk))
    }

    /** Même sel, autres itérations : clé à part, et les notes scellées ensuite gardent 600 000. */
    @Test
    fun keyCacheIsKeyedBySaltAndIterations() {
        VaultKeyring.setUp("correct horse", emptyList())
        val first = VaultKeyring.seal("vault: A\nsecret")!!
        val salt = VaultEnvelope.parse(first)!!.salt
        val fewer = VaultEnvelope.deriveKey("correct horse", salt, 100_000)
        val received = VaultEnvelope.seal("vault: B\nreçue", fewer, salt, iterations = 100_000)
        assertEquals("vault: B\nreçue", VaultKeyring.open(received))
        val next = VaultKeyring.seal("vault: C\nencore")!!
        assertEquals(VaultEnvelope.ITERATIONS, VaultEnvelope.parse(next)!!.iterations)
        assertEquals("vault: C\nencore", VaultEnvelope.open(next, VaultEnvelope.deriveKey("correct horse", salt)))
        assertEquals("vault: A\nsecret", VaultKeyring.open(first))
    }
}
