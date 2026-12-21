package be.cobaltfilms.alphanote.sync

/**
 * Le champ « Mot de passe d'application » des réglages Nextcloud. Même règle
 * que NextcloudPasswordField côté macOS/iOS (SyncEngine.swift) : le mot de
 * passe tapé est gardé quand la synchro est activée ou la page quittée, avec
 * le compte pour lequel il a été tapé.
 */
object NextcloudPasswordField {
    /** Un compte tel que la synchro le lit : serveur avec https://, sans « / » final ni espaces autour. */
    data class Account private constructor(val serverUrl: String, val username: String) {
        val isComplete: Boolean get() = serverUrl.isNotEmpty() && username.isNotEmpty()

        companion object {
            operator fun invoke(serverUrl: String, username: String) = Account(normalizedServer(serverUrl), username.trim())
        }
    }

    /** Adresse du serveur comme « Enregistrer » l'écrit : https:// ajouté s'il manque, sans « / » final. */
    fun normalizedServer(raw: String): String {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return ""
        return (if (trimmed.startsWith("http")) trimmed else "https://$trimmed").removeSuffix("/")
    }

    /**
     * Compte avec lequel l'enregistrement automatique (page quittée, synchro
     * activée) garde le mot de passe du champ. [typedFor] : le compte affiché
     * quand il a été tapé pour la dernière fois, null s'il n'a pas été tapé.
     * Celui-là s'il était complet, sinon (tapé avant le serveur et
     * l'identifiant) le compte affiché s'il est complet. Jamais un serveur ou
     * un identifiant encore en cours de saisie, ni un autre compte.
     */
    fun accountForAutomaticSave(typedFor: Account?, current: Account): Account? {
        if (typedFor == null) return null
        if (typedFor.isComplete) return typedFor
        return current.takeIf { it.isComplete }
    }
}
