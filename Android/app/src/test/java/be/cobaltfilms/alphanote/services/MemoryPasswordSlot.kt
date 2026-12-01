package be.cobaltfilms.alphanote.services

/** Emplacement de secret en mémoire ; `works = false` : le Keystore refuse, rien n'est écrit. */
internal class MemoryPasswordSlot(var works: Boolean = true, var legacyClearCopy: Boolean = false) : PasswordSlot {
    var value: String? = null

    override fun savePassword(password: String): Boolean {
        if (password.isBlank()) {
            clearPassword()
            return true
        }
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
