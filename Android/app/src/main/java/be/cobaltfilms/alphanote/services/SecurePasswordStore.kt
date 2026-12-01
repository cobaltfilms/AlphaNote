package be.cobaltfilms.alphanote.services

import android.content.Context
import android.util.Base64
import android.util.Log
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Mot de passe chiffré (AES-GCM) par une clé de l'Android Keystore, jamais en
 * clair. Si le Keystore refuse, rien n'est enregistré : [savePassword] rend
 * false et l'utilisateur ressaisit le mot de passe. Une copie en clair laissée
 * par une ancienne version (≤ 0.6.2, « fallback ») est chiffrée à la première
 * lecture si le Keystore répond, puis effacée dans tous les cas.
 */
class SecurePasswordStore(context: Context, slot: String? = null) {
    private val appContext = context.applicationContext
    // Emplacement par usage : null = mot de passe Nextcloud (noms historiques conservés).
    private val passwordKey = slot?.let { "${it}_password" } ?: PASSWORD_KEY
    private val fallbackKey = slot?.let { "${it}_password_fb" } ?: PASSWORD_FALLBACK
    private val ivKey = slot?.let { "${it}_password_iv" } ?: IV_KEY
    private val keyAlias = slot?.let { "AlphaNote${it.replaceFirstChar { c -> c.uppercase() }}PasswordKey" } ?: KEY_ALIAS
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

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
    }

    /** true si le mot de passe est chiffré et enregistré ; false sinon, et rien n'est écrit. */
    fun savePassword(password: String): Boolean {
        if (password.isBlank()) {
            clearPassword()
            return true
        }
        return try {
            saveWithKeystore(password)
            true
        } catch (e: Exception) {
            Log.w(TAG, "Keystore indisponible : mot de passe non enregistré (jamais en clair)", e)
            false
        }
    }

    fun readPassword(): String? {
        val legacy = prefs.getString(fallbackKey, null)
        if (legacy != null) {
            // commit (synchrone) : la copie en clair doit avoir quitté le disque.
            prefs.edit().remove(fallbackKey).remove(LEGACY_KEYSTORE_FAILED).commit()
            if (legacy.isNotBlank()) savePassword(legacy)
            return legacy.ifBlank { null }
        }
        return try {
            readWithKeystore()
        } catch (e: Exception) {
            Log.w(TAG, "Keystore read failed", e)
            null
        }
    }

    fun clearPassword() {
        prefs.edit()
            .remove(ivKey)
            .remove(passwordKey)
            .remove(fallbackKey)
            .remove(LEGACY_KEYSTORE_FAILED)
            .apply()
    }

    private fun saveWithKeystore(password: String) {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey())
        val encrypted = cipher.doFinal(password.toByteArray(Charsets.UTF_8))

        prefs.edit()
            .putString(ivKey, Base64.encodeToString(cipher.iv, Base64.NO_WRAP))
            .putString(passwordKey, Base64.encodeToString(encrypted, Base64.NO_WRAP))
            .remove(fallbackKey)
            .apply()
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
