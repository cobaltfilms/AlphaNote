package be.cobaltfilms.alphanote.vault

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** Format partagé avec macOS/iOS : VaultTests.swift attend le même vecteur. */
class VaultEnvelopeTest {
    private val salt = ByteArray(16) { (it + 1).toByte() }
    private val key by lazy { VaultEnvelope.deriveKey("correct horse", salt) }

    @Test
    fun knownVectorMatchesApple() {
        val nonce = ByteArray(12) { 0xA0.toByte() }
        val sealed = VaultEnvelope.seal("vault: Test\nmot de passe : é1", key, salt, nonce = nonce)
        assertEquals(KNOWN_VECTOR, sealed)
        assertEquals("vault: Test\nmot de passe : é1", VaultEnvelope.open(KNOWN_VECTOR, key))
    }

    @Test
    fun roundTripKeepsTextExactly() {
        for (content in listOf("vault: Jetons\nCF: abc\n", "vault", "vault: X\n", "vault: Clés\n\n  indenté\nfin")) {
            val sealed = VaultEnvelope.seal(content, key, salt)
            assertFalse(sealed.contains("abc"))
            assertTrue(VaultEnvelope.isSealed(sealed))
            assertEquals(content, VaultEnvelope.open(sealed, key))
        }
    }

    @Test
    fun wrongPasswordIsRejected() {
        val sealed = VaultEnvelope.seal("vault: A\nsecret", key, salt)
        assertThrows(VaultEnvelope.WrongKey::class.java) {
            VaultEnvelope.open(sealed, VaultEnvelope.deriveKey("wrong horse", salt))
        }
    }

    @Test
    fun plainNotesAreNotSealed() {
        assertNull(VaultEnvelope.parse("vault: A\nsecret"))
        assertNull(VaultEnvelope.parse("vaul: A\n${VaultEnvelope.PREFIX}x.600000.y"))
    }

    /** Mêmes bornes que VaultTests.swift : 100 000…5 000 000, sinon enveloppe refusée. */
    @Test
    fun iterationCountOutsideBoundsIsRejected() {
        val sealed = VaultEnvelope.seal("vault: A\nsecret", key, salt)
        val standard = "." + VaultEnvelope.ITERATIONS + "."
        assertTrue(VaultEnvelope.isSealed(sealed))
        for (iterations in listOf("99999", "5000001", "2147483647", "4294967297", "99999999999999999999", "-600000", "0")) {
            val forged = sealed.replace(standard, ".$iterations.")
            assertFalse(forged == sealed)
            assertNull(iterations, VaultEnvelope.parse(forged))
        }
        for (iterations in listOf(100_000, 5_000_000)) {
            assertEquals(iterations, VaultEnvelope.parse(sealed.replace(standard, ".$iterations."))?.iterations)
        }
    }

    // ---- Vecteurs partagés avec macOS/iOS (VaultTests.swift, mêmes chaînes) ----

    @Test
    fun sharedVectorsSealIdenticallyOnBothPlatforms() {
        val nonce = ByteArray(12) { 0xA0.toByte() }
        for ((content, expected) in SHARED_VECTORS) {
            assertEquals(content, expected, VaultEnvelope.seal(content, key, salt, nonce = nonce))
            assertEquals(content, content, VaultEnvelope.open(expected, key))
            assertFalse(content, VaultEnvelope.needsResealing(expected))
            // Rien du corps sur la ligne de titre, quelle que soit la fin de ligne.
            val firstLine = expected.substringBefore('\n')
            assertFalse(content, firstLine.contains("ligne") || firstLine.any(VaultEnvelope::isLineTerminator))
        }
    }

    @Test
    fun legacyEnvelopesStillOpenAndAreResealed() {
        val nonce = ByteArray(12) { 0xA0.toByte() }
        for ((content, legacy) in LEGACY_VECTORS) {
            assertTrue(legacy, VaultEnvelope.isSealed(legacy))
            assertEquals(legacy, content, VaultEnvelope.open(legacy, key))
            assertTrue(legacy, VaultEnvelope.needsResealing(legacy))
            val resealed = VaultEnvelope.seal(VaultEnvelope.open(legacy, key), key, salt, nonce = nonce)
            assertEquals(legacy, SHARED_VECTORS.first { it.first == content }.second, resealed)
        }
    }

    @Test
    fun malformedEnvelopesAreRejectedLikeOnApple() {
        for (forged in REJECTED_VECTORS) assertNull(forged, VaultEnvelope.parse(forged))
        for (tolerated in TOLERATED_VECTORS) assertEquals(tolerated, "vault: Test\nmot de passe : é1", VaultEnvelope.open(tolerated, key))
    }

    /** Un caractère base64 ajouté en fin d'enveloppe : elle se lit encore, mais ne s'ouvre plus
     *  avec aucun mot de passe. D'où le refus d'éditer une note scellée (écran en lecture seule). */
    @Test
    fun appendedCharactersStillParseButNoLongerOpen() {
        val damaged = KNOWN_VECTOR + "A"
        assertTrue(VaultEnvelope.isSealed(damaged))
        assertThrows(VaultEnvelope.WrongKey::class.java) { VaultEnvelope.open(damaged, key) }
    }

    companion object {
        const val KNOWN_VECTOR = "vault: Test\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCgcVqJJRyNtY6SrGhcHrIrn-vtCtYcRbzau0G83lB4PPgOyZc"

        /** Contenu → enveloppe (mot de passe « correct horse », sel 1…16, nonce 0xA0 × 12). */
        val SHARED_VECTORS = listOf(
            "vault: Test\nmot de passe : é1" to KNOWN_VECTOR,
            "vault: Test\r\nligne 1\r\nligne 2\r\n" to
                "vault: Test\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCgdj2KOFuHtY7TwBFDEvV_2gh2NtZBwjhX9LvM2oJDGtHzy_zV",
            "vault: Test\rligne 1\rligne 2" to
                "vault: Test\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCgdluPNlKM8J_voXJIFfcxjZ5gYMvG3Afdh5SQBC9wuCA",
            "vault: Test\u2028ligne" to
                "vault: Test\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCgmbdOPVWOvssX8DGLI5q5cxzfWvuHdr3D",
            "vault" to "vault\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCg1U_d-SDIa0SNPXditmmuGw",
            "vault\n" to "vault\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCgceJjmoZXDzyqhAYIrmiMzbU",
            "vault: Clés 🔐\u2029a\u0085b\u000Bc\u000Cd" to
                "vault: Clés 🔐\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCgmbdPMP5ssqWBwX-C5tKh1xMj6a2ljz_makh8",
        )

        /** Écrites par les versions ≤ 0.6.2 pour des fins de ligne autres que LF : lisibles, puis rescellées. */
        val LEGACY_VECTORS = listOf(
            // macOS : tout le texte restait sur la ligne de titre, en clair.
            "vault: Test\r\nligne 1\r\nligne 2\r\n" to
                "vault: Test\r\nligne 1\r\nligne 2\r\n\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCg1U_d-SDIa0SNPXditmmuGw",
            // Android : un CR restait en fin de titre ; macOS ≤ 0.6.2 ne la relit pas.
            "vault: Test\r\nligne 1\r\nligne 2\r\n" to
                "vault: Test\r\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCgcVuPNlKM8J_vx3dGHPx0nxpJMZnPw_jU_Sn9iSixXu5EIWg",
            // Les deux : U+2028 n'était pas une fin de ligne, le texte restait en clair.
            "vault: Test\u2028ligne" to
                "vault: Test\u2028ligne\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCg1U_d-SDIa0SNPXditmmuGw",
        )

        private const val TOKEN = "ANVAULT1.AQIDBAUGBwgJCgsMDQ4PEA.600000.oKCgoKCgoKCgoKCgcVqJJRyNtY6SrGhcHrIrn-vtCtYcRbzau0G83lB4PPgOyZc"
        private const val SALT = "AQIDBAUGBwgJCgsMDQ4PEA"
        private const val SEALED = "oKCgoKCgoKCgoKCgcVqJJRyNtY6SrGhcHrIrn-vtCtYcRbzau0G83lB4PPgOyZc"

        /** Refusées des deux côtés (mêmes chaînes que VaultTests.rejectedVectors). */
        val REJECTED_VECTORS = listOf(
            "vault: Test\nclair\n$TOKEN",
            "vault: Test $TOKEN",
            "vault: Test\nANVAULT1.$SALT.+600000.$SEALED",
            "vault: Test\nANVAULT1.$SALT.0600000.$SEALED",
            "vault: Test\nANVAULT1.$SALT.\u0666\u0660\u0660\u0660\u0660\u0660.$SEALED",
            "vault: Test\nANVAULT1.$SALT.99999999999.$SEALED",
            "vault: Test\nANVAULT1.$SALT==.600000.$SEALED",
            "vault: Test\nANVAULT1.AQIDBAUGBwgJCgsMDQ4PEB.600000.$SEALED",
            "vault: Test\nANVAULT1.$SALT.600000.oKCgoKCgoKCgoKCgcVqJJRyNtY6SrGhcHrIrn+vtCtYcRbzau0G83lB4PPgOyZc",
            "vault: Test\nANVAULT1.$SALT.600000.oKCgoKCgoKCgoKCgcVqJJRyNtY6S rGhcHrIrn-vtCtYcRbzau0G83lB4PPgOyZc",
            "vault: Test\nANVAULT1.$SALT.600000",
        )

        /** Tolérées des deux côtés : blancs autour de l'enveloppe, lignes vides avant elle. */
        val TOLERATED_VECTORS = listOf(
            KNOWN_VECTOR + "\n",
            KNOWN_VECTOR.replace("\nANVAULT1", "\n \tANVAULT1") + " \t\r\n",
            KNOWN_VECTOR.replace("\nANVAULT1", "\n\n\nANVAULT1"),
        )
    }
}
