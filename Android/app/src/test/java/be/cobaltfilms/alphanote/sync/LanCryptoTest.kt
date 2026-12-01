package be.cobaltfilms.alphanote.sync

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** Primitives du protocole Wi-Fi v2, contre des valeurs publiées et les mêmes cas que le Mac. */
class LanCryptoTest {

    private fun bytes(hex: String): ByteArray = LanCrypto.fromHex(hex)!!

    /** RFC 5869, annexe A.1 (HKDF est écrit à la main côté Android). */
    @Test fun hkdfKnownAnswer() {
        val okm = LanCrypto.hkdf(
            ikm = ByteArray(22) { 0x0b },
            salt = bytes("000102030405060708090a0b0c"),
            info = bytes("f0f1f2f3f4f5f6f7f8f9"),
            length = 42
        )
        assertEquals("3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865", LanCrypto.hex(okm))
    }

    /** RFC 5869, annexe A.2 : sortie plus longue qu'un bloc. */
    @Test fun hkdfKnownAnswerLongOutput() {
        val okm = LanCrypto.hkdf(
            ikm = ByteArray(80) { it.toByte() },
            salt = ByteArray(80) { (0x60 + it).toByte() },
            info = ByteArray(80) { (0xb0 + it).toByte() },
            length = 82
        )
        assertEquals(
            "b11e398dc80327a1c8e7f78c596a49344f012eda2d4efad8a050cc4c19afa97c59045a99cac7827271cb41c65e590e09da3275600c2f09b8367793a9aca3db71cc30c58179ec3e87c14c01d5c1f3434f1d87",
            LanCrypto.hex(okm)
        )
    }

    /** RFC 7914, section 11 (PBKDF2-HMAC-SHA256). */
    @Test fun pbkdf2KnownAnswer() {
        val derived = LanCrypto.pbkdf2("passwd", "salt".toByteArray(), 1, 64)
        assertEquals(
            "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783",
            LanCrypto.hex(derived)
        )
    }

    @Test fun framingIsUnambiguous() {
        assertEquals("000000026162" + "00000000" + "0000000163", LanCrypto.hex(LanProtocol.frame("ab".toByteArray(), ByteArray(0), "c".toByteArray())))
        assertFalse(LanProtocol.frame("ab".toByteArray(), "c".toByteArray()).contentEquals(LanProtocol.frame("a".toByteArray(), "bc".toByteArray())))
        assertEquals("AlphaNote-LAN-v2 pair", String(LanProtocol.label("pair")))
        assertEquals("0000000100000000", LanCrypto.hex(LanProtocol.u64(4_294_967_296L)))
    }

    @Test fun pairingCodeEncodingAndNormalization() {
        assertEquals("0000000000000000", LanPairingCode.encode(ByteArray(10)))
        assertEquals("ZZZZZZZZZZZZZZZZ", LanPairingCode.encode(ByteArray(10) { 0xFF.toByte() }))
        assertEquals("0123456789ABCDEF", LanPairingCode.encode(bytes("00443214c74254b635cf")))
        assertEquals("0123-4567-89AB-CDEF", LanPairingCode.display("0123456789ABCDEF"))

        assertEquals("0123456789ABCDEF", LanPairingCode.normalize("0123-4567-89ab-cdef"))
        assertEquals("0111456789ABCDEF", LanPairingCode.normalize(" o1il 4567 89AB CDEF\n"))
        for (bad in listOf("", "0123-4567-89AB-CDE", "0123-4567-89AB-CDEFG", "0123-4567-89AB-CDEU", "0123-4567-89AB-CDE!", "0123-4567-89AB-CDEé")) {
            assertNull(bad, LanPairingCode.normalize(bad))
        }
    }

    @Test fun sealedDataOpensOnlyWithTheSameKeyCounterAndContext() {
        val key = ByteArray(32) { 1 }
        val sealed = LanCrypto.seal("bonjour".toByteArray(), key, 7, "aad".toByteArray())
        assertEquals(7 + 16, sealed.size)
        assertArrayEquals("bonjour".toByteArray(), LanCrypto.open(sealed, key, 7, "aad".toByteArray()))
        assertThrows(LanAuthenticationException::class.java) { LanCrypto.open(sealed, key, 8, "aad".toByteArray()) }
        assertThrows(LanAuthenticationException::class.java) { LanCrypto.open(sealed, key, 7, "autre".toByteArray()) }
        assertThrows(LanAuthenticationException::class.java) { LanCrypto.open(sealed, ByteArray(32) { 2 }, 7, "aad".toByteArray()) }
        assertThrows(LanAuthenticationException::class.java) { LanCrypto.open(sealed.copyOf(sealed.size - 1), key, 7, "aad".toByteArray()) }
        assertThrows(LanAuthenticationException::class.java) { LanCrypto.open(ByteArray(0), key, 7, "aad".toByteArray()) }
        val flipped = sealed.copyOf().also { it[0] = (it[0].toInt() xor 1).toByte() }
        assertThrows(LanAuthenticationException::class.java) { LanCrypto.open(flipped, key, 7, "aad".toByteArray()) }
    }

    @Test fun keyAgreementGivesBothSidesTheSameSecret() {
        val a = LanCrypto.generateKeyPair()
        val b = LanCrypto.generateKeyPair()
        val publicA = LanCrypto.encodePublicKey(a.public)
        val publicB = LanCrypto.encodePublicKey(b.public)
        assertEquals(65, publicA.size)
        assertEquals(4, publicA[0].toInt())
        val secret = LanCrypto.sharedSecret(a.private, publicB)
        assertEquals(32, secret.size)
        assertArrayEquals(secret, LanCrypto.sharedSecret(b.private, publicA))
        assertFalse(secret.contentEquals(LanCrypto.sharedSecret(a.private, LanCrypto.encodePublicKey(LanCrypto.generateKeyPair().public))))
    }

    /** Une clé publique fabriquée (hors courbe, mal formée) est refusée avant tout calcul. */
    @Test fun publicKeysThatAreNotCurvePointsAreRefused() {
        val genuine = LanCrypto.encodePublicKey(LanCrypto.generateKeyPair().public)
        val offCurve = genuine.copyOf().also { it[64] = (it[64].toInt() xor 1).toByte() }
        val compressed = byteArrayOf(2) + genuine.copyOfRange(1, 33)
        val wrongPrefix = genuine.copyOf().also { it[0] = 5 }
        val ones = byteArrayOf(4) + ByteArray(64) { 1 }
        val tooBig = byteArrayOf(4) + ByteArray(64) { 0xFF.toByte() }
        val origin = byteArrayOf(4) + ByteArray(64)
        for (bad in listOf(offCurve, compressed, wrongPrefix, ones, tooBig, origin, ByteArray(0), genuine.copyOf(64))) {
            assertThrows(LanAuthenticationException::class.java) { LanCrypto.decodePublicKey(bad) }
            assertThrows(LanAuthenticationException::class.java) { LanCrypto.sharedSecret(LanCrypto.generateKeyPair().private, bad) }
        }
        LanCrypto.decodePublicKey(genuine)
    }

    @Test fun tagsAreCheckedExactly() {
        val key = ByteArray(32) { 3 }
        val tag = LanCrypto.hmac(key, "message".toByteArray())
        assertTrue(LanCrypto.isValidTag(tag, key, "message".toByteArray()))
        assertFalse(LanCrypto.isValidTag(tag, key, "massage".toByteArray()))
        assertFalse(LanCrypto.isValidTag(tag.copyOf(31), key, "message".toByteArray()))
        assertFalse(LanCrypto.isValidTag(ByteArray(0), key, "message".toByteArray()))
    }

    @Test fun requestAndResponseFraming() {
        assertEquals("PUT /notes/n-1\n{}", String(LanCrypto.encodeRequest("PUT", "/notes/n-1", "{}".toByteArray())))
        val (status, body) = LanCrypto.decodeResponse("200\n[]\n".toByteArray())!!
        assertEquals(200, status)
        assertEquals("[]\n", String(body))
        for (bad in listOf("200", "abc\n", "99\n", "\n")) assertNull(bad, LanCrypto.decodeResponse(bad.toByteArray()))
    }

    @Test fun encodings() {
        assertEquals("00ff10", LanCrypto.hex(byteArrayOf(0, -1, 16)))
        assertArrayEquals(byteArrayOf(0, -1, 16), LanCrypto.fromHex("00ff10"))
        for (bad in listOf("0", "0g", "00FF")) assertNull(bad, LanCrypto.fromHex(bad))
        assertNull(LanCrypto.fromBase64("AAAA", 16))
        assertNull(LanCrypto.fromBase64("pas du base64 !", 16))
        assertEquals(16, LanCrypto.fromBase64(LanCrypto.base64(ByteArray(16)), 16)!!.size)
        assertNotEquals(LanCrypto.hex(LanCrypto.randomBytes(16)), LanCrypto.hex(LanCrypto.randomBytes(16)))
    }
}
