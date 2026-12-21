package be.cobaltfilms.alphanote.services

import android.content.Context
import android.content.SharedPreferences
import android.util.Base64
import android.util.Log
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Lecture d'un secret : sa valeur (null s'il n'y en a pas), ou le refus du Keystore. */
data class SecretRead(val value: String?, val refused: Boolean = false)

/** Un secret gardé à un emplacement ; [SecurePasswordStore] sur le téléphone, en mémoire dans les tests. */
interface PasswordSlot {
    /** true si le secret est chiffré et enregistré ; false sinon, et rien n'est écrit. */
    fun savePassword(password: String): Boolean
    /** Le secret, null s'il est absent ou si le Keystore refuse de le lire. */
    fun readPassword(): String?
    /** Comme [readPassword], mais un refus du Keystore n'est pas confondu avec une absence. */
    fun readChecked(): SecretRead = SecretRead(readPassword())
    fun clearPassword()
    /** Une copie en clair laissée par AlphaNote ≤ 0.6.2 attend encore d'être chiffrée. */
    fun isUsingFallback(): Boolean
}

/**
 * Mot de passe chiffré (AES-GCM) par une clé de l'Android Keystore ; cette
 * classe n'écrit jamais de mot de passe en clair. Si le Keystore refuse, rien
 * n'est enregistré : [savePassword] rend false et l'utilisateur ressaisit le
 * mot de passe. Une copie en clair laissée par une ancienne version (≤ 0.6.2,
 * « fallback ») est chiffrée à la première lecture où le Keystore répond, et
 * n'est effacée qu'à ce moment-là, dans la même écriture
 * ([LegacyPasswordMigration]).
 */
class SecurePasswordStore internal constructor(
    private val prefs: SharedPreferences,
    slot: String?
) : PasswordSlot {
    constructor(context: Context, slot: String? = null) : this(
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE), slot
    )

    // Emplacement par usage : null = mot de passe Nextcloud (noms historiques conservés).
    private val passwordKey = slot?.let { "${it}_password" } ?: PASSWORD_KEY
    private val fallbackKey = slot?.let { "${it}_password_fb" } ?: PASSWORD_FALLBACK
    private val ivKey = slot?.let { "${it}_password_iv" } ?: IV_KEY
    private val keyAlias = slot?.let { "AlphaNote${it.replaceFirstChar { c -> c.uppercase() }}PasswordKey" } ?: KEY_ALIAS

    companion object {
        private const val TAG = "SecurePasswordStore"
        private const val PREFS_NAME = "alphanote_secure_passwords"
        private const val PASSWORD_KEY = "nextcloud_password"
        private const val PASSWORD_FALLBACK = "nextcloud_password_fb"
        private const val IV_KEY = "nextcloud_password_iv"
        private const val KEY_ALIAS = "AlphaNoteNextcloudPasswordKey"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_TAG_BITS = 128
        /** Drapeau des anciennes versions, qui passaient alors en clair. */
        private const val LEGACY_KEYSTORE_FAILED = "keystore_failed"
        /** Suffixe des copies en clair héritées, pour tous les emplacements. */
        private const val LEGACY_FALLBACK_SUFFIX = "_password_fb"
    }

    /** true si le mot de passe est chiffré et enregistré ; false sinon, et rien n'est écrit. */
    override fun savePassword(password: String): Boolean {
        if (password.isBlank()) {
            clearPassword()
            return true
        }
        return encryptAndStore(password, synchronous = false)
    }

    private fun encryptAndStore(password: String, synchronous: Boolean): Boolean =
        try {
            saveWithKeystore(password, synchronous)
        } catch (e: Exception) {
            Log.w(TAG, "Keystore indisponible : mot de passe non enregistré (jamais en clair)", e)
            false
        }

    override fun readPassword(): String? = readChecked().value

    override fun readChecked(): SecretRead {
        val legacy = prefs.getString(fallbackKey, null)
        if (legacy != null) {
            return SecretRead(LegacyPasswordMigration.migrate(
                legacy,
                // Écriture synchrone : au retour, la copie en clair a quitté le disque.
                encrypt = { encryptAndStore(it, synchronous = true) },
                discard = { prefs.edit().remove(fallbackKey).dropLegacyFlagIfLastClearCopy().commit() }
            ))
        }
        return try {
            SecretRead(readWithKeystore())
        } catch (e: Exception) {
            Log.w(TAG, "Keystore read failed", e)
            SecretRead(null, refused = true)
        }
    }

    override fun clearPassword() {
        prefs.edit()
            .remove(ivKey)
            .remove(passwordKey)
            .remove(fallbackKey)
            .dropLegacyFlagIfLastClearCopy()
            .apply()
    }

    /**
     * true tant qu'une copie en clair laissée par AlphaNote ≤ 0.6.2 attend
     * encore d'être chiffrée dans cet emplacement (le Keystore a refusé la
     * reprise jusqu'ici). Jamais vrai pour un secret que cette version a écrit.
     */
    override fun isUsingFallback(): Boolean = prefs.contains(fallbackKey)

    /**
     * « keystore_failed » est commun à tous les emplacements : AlphaNote ≤ 0.6.2
     * lisait alors chaque mot de passe en clair. Il ne tombe qu'avec la dernière
     * copie en clair, pour qu'effacer ou chiffrer un emplacement (la clé Wi-Fi)
     * ne dise rien de faux sur les autres (le mot de passe Nextcloud).
     */
    private fun SharedPreferences.Editor.dropLegacyFlagIfLastClearCopy(): SharedPreferences.Editor {
        val otherClearCopy = prefs.all.keys.any { it != fallbackKey && it.endsWith(LEGACY_FALLBACK_SUFFIX) }
        return if (otherClearCopy) this else remove(LEGACY_KEYSTORE_FAILED)
    }

    /**
     * Chiffre et enregistre ; l'éventuelle copie en clair héritée disparaît
     * dans la même écriture. `synchronous` : rend false si l'écriture sur
     * disque échoue (sinon elle est différée et le résultat est true).
     */
    private fun saveWithKeystore(password: String, synchronous: Boolean): Boolean {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey())
        val encrypted = cipher.doFinal(password.toByteArray(Charsets.UTF_8))

        val editor = prefs.edit()
            .putString(ivKey, Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
            .putString(passwordKey, Base64.encodeToString(encrypted, Base64.NO_WRAP))
            .remove(fallbackKey)
            .dropLegacyFlagIfLastClearCopy()
        if (synchronous) return editor.commit()
        editor.apply()
        return true
    }

    private fun readWithKeystore(): String? {
        val iv = prefs.getString(ivKey, null)?.let { Base64.decode(it, Base64.NO_WRAP) } ?: return null
        val encrypted = prefs.getString(passwordKey, null)?.let { Base64.decode(it, Base64.NO_WRAP) } ?: return null

        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(), GCMParameterSpec(GCM_TAG_BITS, iv))
        return String(cipher.doFinal(encrypted), Charsets.UTF_8)
    }

    @Suppress("DEPRECATION")
    private fun getOrCreateKey(): SecretKey {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (keyStore.getEntry(keyAlias, null) as? KeyStore.SecretKeyEntry)?.let {
            return it.secretKey
        }

        val generator = KeyGenerator.getInstance("AES", ANDROID_KEYSTORE)
        val spec = android.security.keystore.KeyGenParameterSpec.Builder(
            keyAlias,
            android.security.keystore.KeyProperties.PURPOSE_ENCRYPT or android.security.keystore.KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(android.security.keystore.KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(android.security.keystore.KeyProperties.ENCRYPTION_PADDING_NONE)
            .setRandomizedEncryptionRequired(true)
            .build()

        generator.init(spec)
        return generator.generateKey()
    }
}

/**
 * Reprise de la copie en clair qu'AlphaNote ≤ 0.6.2 écrivait après un refus du
 * Keystore. Logique pure (testable sans Android).
 *
 * On chiffre d'abord, et la copie en clair ne disparaît qu'avec l'écriture qui
 * enregistre la version chiffrée. Si le Keystore refuse encore, elle reste où
 * l'ancienne version l'a mise et la reprise est retentée à la lecture
 * suivante : l'effacer d'abord ferait perdre le mot de passe sur les appareils
 * mêmes qui ont ce repli (ceux où le Keystore a déjà échoué), or pour le coffre
 * c'est parfois sa seule trace — qui ouvre par empreinte et ne s'en souvient
 * plus perdrait ses notes sécurisées sur ce téléphone. Cette copie n'est plus
 * sauvegardée hors de l'appareil (allowBackup="false"), et aucune nouvelle
 * n'est jamais écrite.
 */
internal object LegacyPasswordMigration {
    /**
     * @param encrypt chiffre et enregistre le mot de passe, en effaçant la copie
     *   en clair dans la même écriture ; false si le Keystore refuse.
     * @param discard efface une copie en clair sans valeur (vide).
     * @return le mot de passe à rendre à l'appelant, null s'il n'y en a pas.
     */
    fun migrate(legacy: String, encrypt: (String) -> Boolean, discard: () -> Unit): String? {
        if (legacy.isBlank()) {
            discard()
            return null
        }
        encrypt(legacy)
        return legacy
    }
}
