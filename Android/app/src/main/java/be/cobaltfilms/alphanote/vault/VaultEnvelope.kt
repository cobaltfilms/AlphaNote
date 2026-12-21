package be.cobaltfilms.alphanote.vault

import java.security.SecureRandom
import java.text.Normalizer
import java.util.Base64
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/**
 * Note sécurisée telle qu'elle est stockée et synchronisée (même format que
 * VaultEnvelope.swift sur macOS/iOS) :
 *
 *     vault: Jetons Cloudflare                 ← en clair (titre, liste, recherche)
 *     ANVAULT1.<sel>.<itérations>.<scellé>     ← corps chiffré
 *
 * AES-256-GCM, clé dérivée du mot de passe maître par PBKDF2-HMAC-SHA256 ; le
 * sel et les itérations voyagent dans l'enveloppe. Base64 URL sans
 * remplissage ; scellé = nonce (12) ‖ chiffré ‖ tag (16).
 */
object VaultEnvelope {
    const val KEYWORD = "vault"
    const val PREFIX = "ANVAULT1."
    const val ITERATIONS = 600_000
    /**
     * Itérations acceptées dans une enveloppe reçue. Le nombre voyage dans la
     * note synchronisée : sans borne, une note forgée figeait le téléphone
     * (PBKDF2 à deux milliards de tours). Même plage que VaultEnvelope.swift.
     */
    val ITERATION_RANGE = 100_000..5_000_000
    const val SALT_LENGTH = 16
    private val ASSOCIATED_DATA = "alphanote-vault-v1".toByteArray()
    private val random = SecureRandom()

    data class Parsed(val header: String, val salt: ByteArray, val iterations: Int, val sealed: ByteArray)

    class WrongKey : Exception("Mot de passe maître incorrect.")

    /**
     * Ligne de titre d'un contenu à sceller : jusqu'à la première fin de
     * ligne, quelle qu'elle soit (LF, CRLF, CR, U+2028…). Avant, seul LF
     * comptait : un CR restait sur la ligne de titre, et un U+2028 y laissait
     * tout le texte, en clair. Même règle que VaultEnvelope.swift.
     */
    fun header(content: String): String {
        val end = content.indexOfFirst(::isLineTerminator)
        return if (end < 0) content else content.substring(0, end)
    }

    /** Fins de ligne reconnues (CharacterSet.newlines côté Apple) : LF, VT, FF, CR, NEL, LS, PS. */
    fun isLineTerminator(c: Char): Boolean = c in '\u000A'..'\u000D' || c == '\u0085' || c == '\u2028' || c == '\u2029'

    fun isSealed(content: String): Boolean = parse(content) != null

    /**
     * Enveloppe de l'ancien format dont la ligne de titre contient une fin de
     * ligne (CR, CRLF, U+2028…) : du texte y est resté lisible, ou macOS ≤ 0.6.2
     * ne la relit pas. À rouvrir et resceller quand le coffre est ouvert.
     */
    fun needsResealing(content: String): Boolean = parse(content)?.header?.any(::isLineTerminator) == true

    /**
     * Relit la ligne de titre puis la ligne ANVAULT1. Le titre va jusqu'au
     * premier LF (format actuel ; un CR final y reste dans l'ancien format
     * Android des textes à fins de ligne Windows) ou, à défaut, jusqu'au
     * premier LF qui ne suit pas un CR (ancien format macOS, dont la ligne de
     * titre gardait le texte) : tout ce que l'une ou l'autre app relisait
     * reste lisible, rien de plus. Même règle que VaultEnvelope.swift.
     */
    fun parse(content: String): Parsed? {
        val firstLf = content.indexOf('\n')
        if (firstLf < 0) return null
        parse(content, firstLf)?.let { return it }
        var lineFeed = firstLf
        while (lineFeed > 0 && content[lineFeed - 1] == '\r') {
            lineFeed = content.indexOf('\n', lineFeed + 1)
            if (lineFeed < 0) return null
        }
        return if (lineFeed == firstLf) null else parse(content, lineFeed)
    }

    private fun parse(content: String, lineFeed: Int): Parsed? {
        val token = content.substring(lineFeed + 1).trim(::isEnvelopeSpace)
        // L'en-tête peut être en cours de frappe (« vaul: … ») : seul le corps compte.
        if (!token.startsWith(PREFIX)) return null
        val parts = token.removePrefix(PREFIX).split('.')
        if (parts.size != 3) return null
        val salt = canonicalBase64Url(parts[0]) ?: return null
        val iterations = canonicalDecimal(parts[1]) ?: return null
        val sealed = canonicalBase64Url(parts[2]) ?: return null
        if (salt.size != SALT_LENGTH || iterations !in ITERATION_RANGE || sealed.size < 12 + 16) return null
        return Parsed(content.substring(0, lineFeed), salt, iterations, sealed)
    }

    /** Blancs tolérés autour de la ligne ANVAULT1 (les mêmes sur macOS/iOS). */
    private fun isEnvelopeSpace(c: Char): Boolean = c == ' ' || c == '\t' || isLineTerminator(c)

    /** Base64 URL sans remplissage, sous la seule forme qu'écrit [encode] : autre alphabet, remplissage ou champ retouché refusés, comme sur macOS/iOS. */
    private fun canonicalBase64Url(field: String): ByteArray? = decode(field)?.takeIf { encode(it) == field }

    /** Entier écrit comme `toString()` : ni signe +, ni zéro en tête, ni chiffres non ASCII (que toIntOrNull acceptait, pas Swift). */
    private fun canonicalDecimal(field: String): Int? = field.toIntOrNull()?.takeIf { it.toString() == field }

    /** `iterations` doit être dans [ITERATION_RANGE] (garanti par [parse] pour une enveloppe reçue). */
    fun deriveKey(password: String, salt: ByteArray, iterations: Int = ITERATIONS): ByteArray {
        require(iterations in ITERATION_RANGE) { "PBKDF2 : nombre d'itérations hors plage ($iterations)" }
        // Même normalisation qu'Apple (precomposedStringWithCanonicalMapping = NFC).
        val normalized = Normalizer.normalize(password, Normalizer.Form.NFC)
        val spec = PBEKeySpec(normalized.toCharArray(), salt, iterations, 256)
        return SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
    }

    fun randomSalt(): ByteArray = ByteArray(SALT_LENGTH).also(random::nextBytes)

    /** Chiffre tout ce qui suit la première ligne, fin de ligne comprise (LF, CRLF, U+2028…) ;
     *  la ligne ANVAULT1 suit toujours un LF seul, que toutes les versions relisent. */
    fun seal(content: String, key: ByteArray, salt: ByteArray, iterations: Int = ITERATIONS,
             nonce: ByteArray = ByteArray(12).also(random::nextBytes)): String {
        val header = header(content)
        val rest = content.substring(header.length)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        cipher.updateAAD(ASSOCIATED_DATA)
        val sealed = nonce + cipher.doFinal(rest.toByteArray(Charsets.UTF_8))
        return header + "\n" + PREFIX + encode(salt) + "." + iterations + "." + encode(sealed)
    }

    /** Contenu en clair (titre + corps) ; lève WrongKey si la clé ne convient pas. */
    fun open(parsed: Parsed, key: ByteArray): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, parsed.sealed, 0, 12))
        cipher.updateAAD(ASSOCIATED_DATA)
        val body = try {
            cipher.doFinal(parsed.sealed, 12, parsed.sealed.size - 12)
        } catch (_: AEADBadTagException) {
            throw WrongKey()
        }
        return parsed.header + String(body, Charsets.UTF_8)
    }

    fun open(content: String, key: ByteArray): String =
        open(parse(content) ?: throw IllegalArgumentException("Pas une note scellée"), key)

    private fun encode(bytes: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
    private fun decode(text: String): ByteArray? = try { Base64.getUrlDecoder().decode(text) } catch (_: IllegalArgumentException) { null }
}
