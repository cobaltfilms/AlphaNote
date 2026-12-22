package be.cobaltfilms.alphanote.ai

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import be.cobaltfilms.alphanote.data.alphaNoteSettingsDataStore
import be.cobaltfilms.alphanote.services.PasswordSlot
import be.cobaltfilms.alphanote.services.SecurePasswordStore
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map

data class AISettings(
    val enabled: Boolean = false,
    val jevUrl: String = AISettingsRepository.JEV_URL_DEFAULT,
    val jevDelaiMs: Int = AISettingsRepository.JEV_DELAI_DEFAULT,
    /** Exception au contrat JEV : l'IA peut rédiger une formule en mode math. */
    val formulaDraftEnabled: Boolean = true,
    /**
     * Décision 5 : une demande qu'aucune règle ne reconnaît ne part vers JEV
     * (pour suggérer un mode) que si ce réglage est activé. Défaut : non.
     */
    val sendUnrecognisedToJev: Boolean = false,
    /**
     * Décision 11 : traduire, résumer, réécrire la note sur demande de la barre
     * ([WritingFeature]). Défaut : oui ; sur Android elle ne sert qu'avec un
     * serveur JEV activé et configuré (seul moteur).
     */
    val writingEnabled: Boolean = true,
    /** Jeton de service Cloudflare Access ; vides pour un serveur local ou Tailscale. */
    val accessClientId: String = "",
    val accessClientSecret: String = "",
    /**
     * Le Keystore a refusé de lire le secret (identifiant présent) : les
     * demandes ne partent pas, et la suivante relit ([AISettingsRepository.forRequest]).
     */
    val accessSecretRefused: Boolean = false
) {
    val accessHeaders: Map<String, String>
        get() = if (accessClientId.isBlank() || accessClientSecret.isBlank()) emptyMap()
        else mapOf("CF-Access-Client-Id" to accessClientId.trim(), "CF-Access-Client-Secret" to accessClientSecret.trim())

    /** Configuration effective, null si l'IA est désactivée ou sans URL. */
    val config: JEVConfig?
        get() {
            if (!enabled) return null
            val url = jevUrl.trim().trimEnd('/')
            if (url.isEmpty()) return null
            return JEVConfig(url, if (jevDelaiMs > 0) jevDelaiMs else AISettingsRepository.JEV_DELAI_DEFAULT, accessHeaders,
                accessRefusal = if (accessSecretRefused) AISettingsRepository.ACCESS_SECRET_READ_REFUSED else null)
        }

    /** Un serveur JEV sert vraiment : activé et adresse indiquée (sinon le modèle local classe). */
    val serverInUse: Boolean get() = config != null

    /**
     * Qui suggère un mode pour une demande non reconnue, comme la barre le fait
     * vraiment : (moteur, détail). Ce que fait Entrée, ce sont les règles du code.
     */
    val classificationEngine: Pair<String, String>
        get() = if (serverInUse && sendUnrecognisedToJev) {
            "Serveur JEV" to "Les règles d'AlphaNote décident ce que fait Entrée. Une demande qu'elles ne reconnaissent pas va dans la Boîte de réception ; le serveur suggère alors un mode (le modèle du téléphone s'il ne répond pas), appliqué seulement si vous touchez « Appliquer »."
        } else {
            (if (enabled && !serverInUse) "Modèle local (aucune URL)" else "Modèle local") to
                ("Les règles d'AlphaNote décident ce que fait Entrée. Une demande qu'elles ne reconnaissent pas va dans la Boîte de réception ; un petit modèle sur le téléphone suggère alors un mode, hors ligne, appliqué seulement si vous touchez « Appliquer »." +
                    if (enabled && !serverInUse) " Indique l'URL du serveur pour qu'il serve." else "")
        }

    /** Qui rédige les formules : (moteur, détail). */
    val formulaEngine: Pair<String, String>
        get() = when {
            !formulaDraftEnabled -> "Désactivée" to "Les demandes en mots ne deviennent pas des formules."
            serverInUse -> "Serveur JEV" to "Une demande en mots (« aire d'un cercle de rayon 3 ») devient une formule, gardée seulement si la note sait la calculer."
            else -> "Indisponible" to "Il faut un serveur JEV avec son URL : le téléphone n'a pas de modèle capable de rédiger."
        }

    /** Qui rédige (traduire, résumer, réécrire) : (moteur, détail). */
    val writingEngine: Pair<String, String>
        get() = when {
            !writingEnabled -> "Désactivée" to "Les demandes « traduis », « résume », « réécris », « corrige » ne partent nulle part."
            serverInUse -> "Serveur JEV" to "Le texte de la note de la demande part au serveur, avec la consigne ci-dessous ; le résultat s'affiche dans un aperçu, écrit seulement si vous touchez « Remplacer » ou « Insérer ». Jamais une note du coffre."
            else -> "Indisponible" to "Il faut un serveur JEV activé, avec son URL : le téléphone n'a pas de modèle capable de rédiger."
        }

    /** Les réglages tels que saisis dans les champs (pas encore enregistrés), pour « Tester ». */
    fun typed(url: String, clientId: String, secret: String, delaiSeconds: String): AISettings = copy(
        enabled = true,
        jevUrl = url,
        jevDelaiMs = delaiSeconds.toIntOrNull()?.takeIf { it > 0 }?.let { (it * 1000).coerceIn(1000, 120_000) } ?: jevDelaiMs,
        accessClientId = clientId,
        accessClientSecret = secret,
        // Le secret saisi est testé tel quel : le Keystore n'y est pour rien.
        accessSecretRefused = false
    )
}

class AISettingsRepository internal constructor(
    private val dataStore: DataStore<Preferences>,
    // Le secret du jeton reste dans le Keystore, comme le mot de passe Nextcloud.
    private val accessSecretStore: PasswordSlot
) {
    constructor(context: Context) : this(
        context.applicationContext.alphaNoteSettingsDataStore,
        SecurePasswordStore(context, slot = "jev_access")
    )

    val settings: Flow<AISettings> = dataStore.data.map { prefs ->
        val clientId = prefs[ACCESS_CLIENT_ID] ?: ""
        val secret = accessSecretStore.readChecked()
        AISettings(
            enabled = prefs[ENABLED] ?: false,
            jevUrl = prefs[JEV_URL] ?: JEV_URL_DEFAULT,
            jevDelaiMs = prefs[JEV_DELAI] ?: JEV_DELAI_DEFAULT,
            formulaDraftEnabled = prefs[FORMULA_DRAFT] ?: true,
            sendUnrecognisedToJev = prefs[SEND_UNRECOGNISED] ?: false,
            writingEnabled = prefs[WRITING] ?: true,
            accessClientId = clientId,
            accessClientSecret = secret.value.orEmpty(),
            // Sans identifiant, pas de jeton à présenter : rien à bloquer.
            accessSecretRefused = secret.refused && clientId.isNotBlank()
        )
    }

    suspend fun current(): AISettings = settings.first()

    /**
     * Réglages pour une demande : ceux déjà lus, sauf si le Keystore avait
     * refusé le secret — alors relus. Un refus n'est jamais gardé : l'écran
     * garde les réglages de la dernière émission, la demande suivante relit.
     */
    suspend fun forRequest(held: AISettings): AISettings =
        if (held.accessSecretRefused) current() else held
    suspend fun setEnabled(enabled: Boolean) { dataStore.edit { it[ENABLED] = enabled } }
    suspend fun setJevUrl(url: String) { dataStore.edit { it[JEV_URL] = url.trim() } }
    suspend fun setJevDelaiMs(ms: Int) { dataStore.edit { it[JEV_DELAI] = ms.coerceIn(1000, 120_000) } }
    /**
     * Jeton Cloudflare Access : le secret d'abord (Keystore), puis l'identifiant.
     * Si le Keystore refuse le secret, rien ne change — ni secret ni identifiant,
     * l'ancien jeton reste entier — et le résultat est false
     * ([ACCESS_SECRET_REFUSED] pour l'utilisateur). Un secret vide efface le jeton.
     */
    suspend fun setAccessToken(clientId: String, secret: String): Boolean {
        // Le champ est vide parce que le Keystore n'a pas donné le secret : même
        // identifiant, on n'efface pas ce qu'on n'a pas pu lire.
        val storedId = dataStore.data.first()[ACCESS_CLIENT_ID] ?: ""
        if (secret.isBlank() && clientId.isNotBlank() && clientId.trim() == storedId &&
            accessSecretStore.readChecked().refused) return true
        if (secret.isBlank()) {
            accessSecretStore.clearPassword()
        } else if (!accessSecretStore.savePassword(secret.trim())) {
            return false
        }
        dataStore.edit { it[ACCESS_CLIENT_ID] = clientId.trim() }
        return true
    }
    suspend fun setFormulaDraftEnabled(enabled: Boolean) { dataStore.edit { it[FORMULA_DRAFT] = enabled } }
    suspend fun setWritingEnabled(enabled: Boolean) { dataStore.edit { it[WRITING] = enabled } }
    suspend fun setSendUnrecognisedToJev(enabled: Boolean) { dataStore.edit { it[SEND_UNRECOGNISED] = enabled } }

    companion object {
        // Aucun serveur par défaut : l'utilisateur saisit le sien. Une adresse
        // privée par défaut enverrait les demandes, en clair, à n'importe quelle
        // machine qui porte cette adresse sur le réseau local.
        const val JEV_URL_DEFAULT = ""
        const val JEV_DELAI_DEFAULT = 20_000
        const val ACCESS_SECRET_REFUSED = "Le Keystore d'Android refuse de chiffrer le secret du jeton Cloudflare Access : il n'est pas enregistré (jamais en clair), " +
            "et le jeton précédent reste en place. Réessayez après un redémarrage."
        /** Demande arrêtée : le Keystore n'a pas donné le secret (barre de commande, rangement, formules). */
        const val ACCESS_SECRET_READ_REFUSED = "Le Keystore d'Android a refusé de donner le secret du jeton d'accès : demande non envoyée. Réessayez dans un instant."
        /** Même refus, dit dans Réglages › IA. */
        const val ACCESS_SECRET_READ_REFUSED_SETTINGS = "Le Keystore d'Android a refusé de donner le secret du jeton d'accès : les demandes au serveur ne partiront pas. " +
            "Il est relu à chaque demande ; le secret enregistré n'est pas effacé."
        private val ENABLED = booleanPreferencesKey("jev_enabled")
        private val JEV_URL = stringPreferencesKey("jev_url")
        private val JEV_DELAI = intPreferencesKey("jev_delai_ms")
        private val FORMULA_DRAFT = booleanPreferencesKey("ai_formula_draft_enabled")
        private val SEND_UNRECOGNISED = booleanPreferencesKey("ai_send_unrecognised_to_jev")
        private val WRITING = booleanPreferencesKey("ai_writing_enabled")
        private val ACCESS_CLIENT_ID = stringPreferencesKey("jev_access_client_id")
    }
}
