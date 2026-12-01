package be.cobaltfilms.alphanote.sync

import java.io.ByteArrayOutputStream
import java.math.BigInteger
import java.nio.ByteBuffer
import java.security.GeneralSecurityException
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.PublicKey
import java.security.SecureRandom
import java.security.interfaces.ECPublicKey
import java.security.spec.ECFieldFp
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPrivateKeySpec
import java.security.spec.ECPublicKeySpec
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/*
 * Synchro Wi-Fi, protocole version 2 : la partie cryptographique.
 *
 * Tout est décrit dans docs/SYNC-LAN.md, et vérifié par des vecteurs partagés
 * avec le Mac (docs/vectors/lan-sync-v2.json ; Sync/LANSyncCrypto.swift en
 * face). Rien ici ne touche au réseau ni au stockage : des fonctions pures,
 * pour que les deux plateformes puissent être comparées octet par octet.
 *
 * Primitives (JDK / Android, aucune bibliothèque ajoutée) :
 *   · ECDH sur P-256, clés éphémères, clé publique au format X9.63 (65 octets) ;
 *   · HKDF-SHA256 (RFC 5869, écrit ici), HMAC-SHA256 ;
 *   · AES-256-GCM, nonce = compteur, données associées = session + compteur ;
 *   · PBKDF2-HMAC-SHA256 pour étirer le code d'appairage.
 */

object LanProtocol {
    const val VERSION = 2
    const val NAME = "AlphaNote-LAN-v2"

    const val NONCE_LENGTH = 16
    const val SESSION_ID_LENGTH = 16
    const val PUBLIC_KEY_LENGTH = 65
    const val TAG_LENGTH = 32
    const val KEY_LENGTH = 32

    /** Un compteur de requête ne dépasse jamais cette valeur. */
    const val MAX_COUNTER = 1L shl 32

    /** Étiquette de séparation de domaine : `AlphaNote-LAN-v2 <usage>`. */
    fun label(purpose: String): ByteArray = "$NAME $purpose".toByteArray(Charsets.UTF_8)

    /** Concaténation sans ambiguïté : chaque partie précédée de sa longueur (4 octets, gros-boutiste). */
    fun frame(vararg parts: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        for (part in parts) {
            out.write(ByteBuffer.allocate(4).putInt(part.size).array())
            out.write(part)
        }
        return out.toByteArray()
    }

    fun u64(value: Long): ByteArray = ByteBuffer.allocate(8).putLong(value).array()
}

/**
 * Code affiché sur le Mac et saisi ici : 80 bits aléatoires en base32 de
 * Crockford (16 caractères, sans I, L, O ni U), montrés par groupes de quatre.
 */
object LanPairingCode {
    const val LENGTH = 16
    const val BYTE_COUNT = 10
    private const val ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

    /** 10 octets → 16 caractères (5 bits par caractère, gros-boutiste). */
    fun encode(bytes: ByteArray): String {
        require(bytes.size == BYTE_COUNT)
        val out = StringBuilder()
        var buffer = 0
        var bits = 0
        for (byte in bytes) {
            buffer = (buffer shl 8) or (byte.toInt() and 0xFF)
            bits += 8
            while (bits >= 5) {
                bits -= 5
                out.append(ALPHABET[(buffer shr bits) and 31])
            }
            buffer = buffer and ((1 shl bits) - 1)
        }
        return out.toString()
    }

    /**
     * Forme canonique d'une saisie : majuscules, sans espaces ni tirets,
     * O lu 0, I et L lus 1. Null si ce n'est pas un code.
     */
    fun normalize(text: String): String? {
        val out = StringBuilder()
        for (char in text) {
            when (char) {
                ' ', '-', ' ', '\t', '\n', '\r' -> continue
                'o', 'O' -> out.append('0')
                'i', 'I', 'l', 'L' -> out.append('1')
                else -> {
                    if (char.code > 127) return null
                    val upper = char.uppercaseChar()
                    if (upper !in ALPHABET) return null
                    out.append(upper)
                }
            }
        }
        return if (out.length == LENGTH) out.toString() else null
    }

    /** `XXXX-XXXX-XXXX-XXXX` */
    fun display(code: String): String = code.chunked(4).joinToString("-")
}

/** Le Mac n'a pas prouvé qu'il connaît le secret partagé, ou un message a été modifié en route. */
class LanAuthenticationException(message: String) : GeneralSecurityException(message)

class LanSessionKeys(
    /** Téléphone → Mac. */
    val clientToServer: ByteArray,
    /** Mac → téléphone. */
    val serverToClient: ByteArray,
    /** Preuve, dans la réponse d'ouverture, que le Mac connaît la clé d'appairage. */
    val confirm: ByteArray
)

object LanCrypto {
    const val CODE_ITERATIONS = 100_000

    private val random = SecureRandom()

    /** Paramètres de P-256, lus sur une clé générée (le chemin le plus courant sur Android comme sur le JDK). */
    private val curve: ECParameterSpec by lazy { (generateKeyPair().public as ECPublicKey).params }

    // ---- Primitives ----

    fun randomBytes(count: Int): ByteArray = ByteArray(count).also(random::nextBytes)

    fun sha256(data: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(data)

    fun hmac(key: ByteArray, message: ByteArray): ByteArray =
        Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }.doFinal(message)

    /** Comparaison en temps constant. */
    fun isValidTag(tag: ByteArray, key: ByteArray, message: ByteArray): Boolean =
        MessageDigest.isEqual(hmac(key, message), tag)

    /** HKDF-SHA256 (RFC 5869). Le sel n'est jamais vide dans ce protocole. */
    fun hkdf(ikm: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
        require(salt.isNotEmpty()) { "sel vide" }
        require(length in 1..255 * 32)
        val prk = hmac(salt, ikm)
        val out = ByteArrayOutputStream()
        var block = ByteArray(0)
        var index = 1
        while (out.size() < length) {
            block = hmac(prk, block + info + byteArrayOf(index.toByte()))
            out.write(block)
            index += 1
        }
        return out.toByteArray().copyOf(length)
    }

    fun pbkdf2(password: String, salt: ByteArray, iterations: Int, length: Int): ByteArray {
        val spec = PBEKeySpec(password.toCharArray(), salt, iterations, length * 8)
        return SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
    }

    fun generateKeyPair(): KeyPair =
        KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1"), random) }.generateKeyPair()

    /** Clé privée à partir de son scalaire (vecteurs de test). */
    fun privateKey(scalar: ByteArray): PrivateKey =
        KeyFactory.getInstance("EC").generatePrivate(ECPrivateKeySpec(BigInteger(1, scalar), curve))

    /** Format X9.63 non compressé : 0x04 || X || Y. */
    fun encodePublicKey(key: PublicKey): ByteArray {
        val point = (key as ECPublicKey).w
        return byteArrayOf(4) + fixed32(point.affineX) + fixed32(point.affineY)
    }

    /**
     * Lit une clé publique reçue et vérifie que c'est un point de la courbe
     * (y² = x³ + ax + b) : une clé fabriquée hors courbe est refusée.
     */
    fun decodePublicKey(bytes: ByteArray): PublicKey {
        if (bytes.size != LanProtocol.PUBLIC_KEY_LENGTH || bytes[0] != 4.toByte()) throw LanAuthenticationException("clé publique invalide")
        val x = BigInteger(1, bytes.copyOfRange(1, 33))
        val y = BigInteger(1, bytes.copyOfRange(33, 65))
        val p = (curve.curve.field as ECFieldFp).p
        if (x >= p || y >= p) throw LanAuthenticationException("clé publique invalide")
        val left = y.multiply(y).mod(p)
        val right = x.multiply(x).multiply(x).add(curve.curve.a.multiply(x)).add(curve.curve.b).mod(p)
        if (left != right) throw LanAuthenticationException("clé publique invalide")
        return KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(ECPoint(x, y), curve))
    }

    /** Secret ECDH (coordonnée X, 32 octets). */
    fun sharedSecret(privateKey: PrivateKey, peerPublicKey: ByteArray): ByteArray {
        val agreement = KeyAgreement.getInstance("ECDH")
        agreement.init(privateKey)
        agreement.doPhase(decodePublicKey(peerPublicKey), true)
        val secret = agreement.generateSecret()
        return if (secret.size == 32) secret else fixed32(BigInteger(1, secret))
    }

    private fun fixed32(value: BigInteger): ByteArray {
        val raw = value.toByteArray()
        return when {
            raw.size == 32 -> raw
            raw.size > 32 -> raw.copyOfRange(raw.size - 32, raw.size)
            else -> ByteArray(32 - raw.size) + raw
        }
    }

    private fun nonce(counter: Long): ByteArray = ByteArray(4) + LanProtocol.u64(counter)

    /** AES-256-GCM ; rend `chiffré || étiquette (16 octets)`. */
    fun seal(plaintext: ByteArray, key: ByteArray, counter: Long, aad: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce(counter)))
        cipher.updateAAD(aad)
        return cipher.doFinal(plaintext)
    }

    /** @throws LanAuthenticationException si le contenu ne s'authentifie pas. */
    fun open(sealed: ByteArray, key: ByteArray, counter: Long, aad: ByteArray): ByteArray {
        if (sealed.size < 16) throw LanAuthenticationException("message trop court")
        try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce(counter)))
            cipher.updateAAD(aad)
            return cipher.doFinal(sealed)
        } catch (error: GeneralSecurityException) {
            throw LanAuthenticationException("message non authentique")
        }
    }

    // ---- Appairage ----

    /** Le code (16 caractères canoniques) étiré : le secret partagé le temps de l'appairage. */
    fun codeKey(code: String): ByteArray =
        pbkdf2(code, LanProtocol.label("pairing code"), CODE_ITERATIONS, LanProtocol.KEY_LENGTH)

    fun pairTranscript(deviceId: String, deviceName: String, clientKey: ByteArray, clientNonce: ByteArray): ByteArray =
        LanProtocol.frame(LanProtocol.label("pair"), deviceId.toByteArray(Charsets.UTF_8), deviceName.toByteArray(Charsets.UTF_8), clientKey, clientNonce)

    /** Clé de l'étiquette qui prouve, dans la demande, que le téléphone connaît le code. */
    fun pairRequestTagKey(codeKey: ByteArray): ByteArray =
        hkdf(codeKey, LanProtocol.label("salt"), LanProtocol.label("pair client tag"), LanProtocol.KEY_LENGTH)

    fun pairAcceptTranscript(request: ByteArray, serverKey: ByteArray, serverNonce: ByteArray, serverId: String, serverName: String): ByteArray =
        LanProtocol.frame(LanProtocol.label("pair accept"), request, serverKey, serverNonce, serverId.toByteArray(Charsets.UTF_8), serverName.toByteArray(Charsets.UTF_8))

    /**
     * Clé d'appairage (gardée par les deux appareils) puis clé de confirmation.
     * Elles dépendent du secret ECDH : connaître le code après coup ne les donne pas.
     */
    fun pairKeys(sharedSecret: ByteArray, codeKey: ByteArray, acceptTranscript: ByteArray): Pair<ByteArray, ByteArray> {
        val okm = hkdf(sharedSecret + codeKey, sha256(acceptTranscript), LanProtocol.label("pairing"), 2 * LanProtocol.KEY_LENGTH)
        return okm.copyOfRange(0, 32) to okm.copyOfRange(32, 64)
    }

    // ---- Session ----

    fun sessionTranscript(deviceId: String, clientKey: ByteArray, clientNonce: ByteArray): ByteArray =
        LanProtocol.frame(LanProtocol.label("session"), deviceId.toByteArray(Charsets.UTF_8), clientKey, clientNonce)

    fun sessionHelloTagKey(pairKey: ByteArray): ByteArray =
        hkdf(pairKey, LanProtocol.label("salt"), LanProtocol.label("session client tag"), LanProtocol.KEY_LENGTH)

    fun sessionAcceptTranscript(hello: ByteArray, serverKey: ByteArray, sessionId: ByteArray): ByteArray =
        LanProtocol.frame(LanProtocol.label("session accept"), hello, serverKey, sessionId)

    fun sessionKeys(sharedSecret: ByteArray, pairKey: ByteArray, acceptTranscript: ByteArray): LanSessionKeys {
        val okm = hkdf(sharedSecret, pairKey, LanProtocol.label("session keys") + sha256(acceptTranscript), 3 * LanProtocol.KEY_LENGTH)
        return LanSessionKeys(okm.copyOfRange(0, 32), okm.copyOfRange(32, 64), okm.copyOfRange(64, 96))
    }

    // ---- Requêtes ----

    fun requestAad(sessionId: ByteArray, counter: Long): ByteArray =
        LanProtocol.frame(LanProtocol.label("request"), sessionId, LanProtocol.u64(counter))

    fun responseAad(sessionId: ByteArray, counter: Long): ByteArray =
        LanProtocol.frame(LanProtocol.label("response"), sessionId, LanProtocol.u64(counter))

    /** Requête en clair avant chiffrement : `MÉTHODE chemin\n` puis le corps. */
    fun encodeRequest(method: String, path: String, body: ByteArray): ByteArray =
        "$method $path\n".toByteArray(Charsets.UTF_8) + body

    /** Réponse déchiffrée : `statut\n` puis le corps. Null si ce n'en est pas une. */
    fun decodeResponse(plaintext: ByteArray): Pair<Int, ByteArray>? {
        val newline = plaintext.indexOf('\n'.code.toByte())
        if (newline < 0) return null
        val status = String(plaintext, 0, newline, Charsets.UTF_8).toIntOrNull() ?: return null
        if (status !in 100..599) return null
        return status to plaintext.copyOfRange(newline + 1, plaintext.size)
    }

    // ---- Encodages ----

    fun hex(data: ByteArray): String = data.joinToString("") { "%02x".format(it) }

    fun fromHex(text: String): ByteArray? {
        if (text.length % 2 != 0 || !text.all { it in '0'..'9' || it in 'a'..'f' }) return null
        return ByteArray(text.length / 2) { text.substring(2 * it, 2 * it + 2).toInt(16).toByte() }
    }

    fun base64(data: ByteArray): String = Base64.getEncoder().encodeToString(data)

    /** Champ binaire en base64, de longueur exacte ; null sinon. */
    fun fromBase64(text: String, length: Int): ByteArray? =
        runCatching { Base64.getDecoder().decode(text) }.getOrNull()?.takeIf { it.size == length }
}
