package be.cobaltfilms.alphanote.services

/**
 * Emplacement de secret en mémoire ; `works = false` : le Keystore refuse
 * d'écrire, rien n'est écrit ; `readFails = true` : le Keystore refuse de lire.
 */
internal class MemoryPasswordSlot(var works: Boolean = true, var legacyClearCopy: Boolean = false) : PasswordSlot {
    var value: String? = null
    var readFails = false
    var reads = 0

    override fun savePassword(password: String): Boolean {
        if (password.isBlank()) {
            clearPassword()
            return true
        }
        if (!works) return false
        value = password
        return true
    }
    override fun readPassword(): String? = readChecked().value
    override fun readChecked(): SecretRead {
        reads++
        return if (readFails) SecretRead(null, refused = true) else SecretRead(value)
    }
    override fun clearPassword() {
        value = null
        legacyClearCopy = false
    }
    override fun isUsingFallback(): Boolean = legacyClearCopy
}
