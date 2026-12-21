package be.cobaltfilms.alphanote.vault

import android.content.Context
import android.os.Build
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import be.cobaltfilms.alphanote.services.SecurePasswordStore
import java.security.MessageDigest
import java.util.Base64
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * Le coffre des notes sécurisées (port de VaultKeyring.swift) : garde le mot
 * de passe maître (Keystore), met en cache les clés dérivées tant que le coffre
 * est ouvert, et le referme après quelques minutes sans usage ou quand l'app
 * passe en arrière-plan. Ouverture par empreinte (ou code de l'appareil), sinon
 * par le mot de passe maître.
 */
object VaultKeyring {
    const val AUTO_LOCK_DEFAULT_MINUTES = 5

    class UnlockError(message: String) : Exception(message)

    private val _isUnlocked = MutableStateFlow(false)
    val isUnlocked: StateFlow<Boolean> = _isUnlocked.asStateFlow()
    private val _isConfigured = MutableStateFlow(false)
    val isConfigured: StateFlow<Boolean> = _isConfigured.asStateFlow()

    private var store: PasswordHolder? = null
    private var prefs: android.content.SharedPreferences? = null
    private var password: String? = null
    private val keysBySalt = HashMap<String, ByteArray>()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private var lockJob: Job? = null
    private var lastManualLock = 0L
    var autoLockMinutes: Int = AUTO_LOCK_DEFAULT_MINUTES

    /** Stockage du mot de passe maître (interface pour les tests). */
    interface PasswordHolder {
        fun read(): String?
        /** Faux quand le Keystore refuse : rien n'est gardé, jamais en clair. */
        fun save(password: String): Boolean
        fun clear()
    }

    /** Mise en place réussie : notes existantes que ce mot de passe n'ouvre pas, et mot de passe gardé ou non. */
    data class SetUpOutcome(val unopenable: Int, val saved: Boolean)

    /** Dérivation PBKDF2 (remplaçable par les tests pour compter les calculs). */
    internal var deriveKey: (String, ByteArray, Int) -> ByteArray = VaultEnvelope::deriveKey

    /** Le Keystore a refusé le mot de passe : il ne vaut que pour cette session. */
    private var sessionOnly = false

    fun init(context: Context) {
        if (store != null) return
        val secure = SecurePasswordStore(context, slot = "vault_master")
        store = object : PasswordHolder {
            override fun read() = secure.readPassword()
            override fun save(password: String) = secure.savePassword(password)
            override fun clear() = secure.clearPassword()
        }
        prefs = context.applicationContext.getSharedPreferences("alphanote_vault", Context.MODE_PRIVATE)
        autoLockMinutes = prefs?.getInt(AUTO_LOCK_KEY, AUTO_LOCK_DEFAULT_MINUTES) ?: AUTO_LOCK_DEFAULT_MINUTES
        _isConfigured.value = store?.read() != null
    }

    /** Tests : stockage en mémoire, sel tenu en mémoire. */
    internal fun initForTesting(holder: PasswordHolder) {
        lock()
        store = holder
        prefs = null
        memorySalt = null
        sessionOnly = false
        _isConfigured.value = holder.read() != null
    }

    // ---- Mise en place ----

    /**
     * Définit le mot de passe maître. S'il existe déjà des notes sécurisées
     * (d'un autre appareil), il doit en ouvrir au moins une : toutes sont
     * essayées, une dérivation par sel, et celles qu'il n'ouvre pas sont
     * comptées (chiffrées avec un autre mot de passe). PBKDF2 : à appeler hors
     * du fil d'interface.
     */
    fun setUp(password: String, existingSealed: List<String>): SetUpOutcome {
        if (password.length < 8) throw UnlockError("Le mot de passe maître doit faire au moins 8 caractères.")
        val derived = LinkedHashMap<String, ByteArray>()
        var adopted: ByteArray? = null
        var unopenable = 0
        for (envelope in existingSealed.mapNotNull(VaultEnvelope::parse)) {
            val key = derived.getOrPut(keyId(envelope.salt, envelope.iterations)) { deriveKey(password, envelope.salt, envelope.iterations) }
            if (runCatching { VaultEnvelope.open(envelope, key) }.isSuccess) {
                if (adopted == null) adopted = envelope.salt
            } else {
                unopenable++
            }
        }
        if (derived.isNotEmpty() && adopted == null) throw UnlockError("Mot de passe maître incorrect.")
        adopted?.let { primarySalt = it }
        val saved = store?.save(password) == true
        sessionOnly = !saved
        _isConfigured.value = true
        openWith(password, derived)
        return SetUpOutcome(unopenable, saved)
    }

    /** Oublie le mot de passe maître sur cet appareil ; les notes restent chiffrées. */
    fun forget() {
        lock()
        store?.clear()
        _isConfigured.value = false
    }

    // ---- Ouvrir / fermer ----

    /** Ouvre avec le mot de passe saisi ; dérive la clé (PBKDF2) : à appeler hors du fil d'interface. */
    fun unlock(candidate: String) {
        val stored = store?.read() ?: throw UnlockError("Aucun mot de passe maître n'est défini sur cet appareil.")
        if (!MessageDigest.isEqual(candidate.toByteArray(), stored.toByteArray())) throw UnlockError("Mot de passe maître incorrect.")
        openWith(stored)
    }

    fun canUseBiometrics(context: Context): Boolean =
        BiometricManager.from(context).canAuthenticate(authenticatorsFor(Build.VERSION.SDK_INT)) == BiometricManager.BIOMETRIC_SUCCESS

    /**
     * Android 9 et 10 refusent l'empreinte forte avec le code de l'appareil en
     * secours (BIOMETRIC_STRONG | DEVICE_CREDENTIAL) : l'empreinte n'y était
     * jamais proposée. Là, empreinte forte seule ; le secours est le mot de
     * passe maître. Même règle pour canAuthenticate et la demande.
     */
    internal fun authenticatorsFor(sdkInt: Int): Int =
        if (sdkInt in 28..29) BiometricManager.Authenticators.BIOMETRIC_STRONG
        else BiometricManager.Authenticators.BIOMETRIC_STRONG or BiometricManager.Authenticators.DEVICE_CREDENTIAL

    /** Empreinte / visage, ou code de l'appareil en secours. Succès : onResult(null), le coffre s'ouvre
     *  dès que la clé est calculée (hors du fil d'interface), puis [onFinished] sur le fil d'interface,
     *  ouvert ou non (verrouillé pendant le calcul : l'écran ne reste pas sur « Ouverture… »). */
    fun unlockWithBiometrics(activity: FragmentActivity, onFinished: () -> Unit = {}, onResult: (String?) -> Unit) {
        val stored = store?.read() ?: return onResult("Aucun mot de passe maître n'est défini sur cet appareil.")
        if (!canUseBiometrics(activity)) return onResult("Déverrouillage biométrique indisponible : utilise le mot de passe maître.")
        val main = ContextCompat.getMainExecutor(activity)
        val prompt = BiometricPrompt(activity, main, object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                scope.launch { try { openWith(stored) } finally { main.execute { onFinished() } } }
                onResult(null)
            }
            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                onResult(if (errorCode == BiometricPrompt.ERROR_USER_CANCELED || errorCode == BiometricPrompt.ERROR_NEGATIVE_BUTTON || errorCode == BiometricPrompt.ERROR_CANCELED) "" else errString.toString())
            }
        })
        val authenticators = authenticatorsFor(Build.VERSION.SDK_INT)
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle("Ouvrir le coffre")
            .setSubtitle("Notes sécurisées d'AlphaNote")
            .setAllowedAuthenticators(authenticators)
        // Sans code de l'appareil, la demande exige un bouton de secours.
        if (authenticators and BiometricManager.Authenticators.DEVICE_CREDENTIAL == 0) info.setNegativeButtonText("Mot de passe maître")
        prompt.authenticate(info.build())
    }

    /** Verrouillage demandé (menu, réglages) : l'écran ne relance pas l'empreinte de lui-même. */
    fun lockNow() {
        lock()
        lastManualLock = System.currentTimeMillis()
    }

    val justLockedManually: Boolean get() = System.currentTimeMillis() - lastManualLock < 3_000

    fun lock() {
        lockJob?.cancel(); lockJob = null
        synchronized(this) {
            password = null
            keysBySalt.values.forEach { it.fill(0) }
            keysBySalt.clear()
            _isUnlocked.value = false
        }
        // Mot de passe refusé par le Keystore : l'ouverture ne pourrait plus
        // réussir. Le formulaire de mise en place revient (il vérifie le mot
        // de passe sur les notes existantes).
        if (sessionOnly) {
            sessionOnly = false
            _isConfigured.value = store?.read() != null
        }
    }

    fun setAutoLock(minutes: Int) {
        autoLockMinutes = minutes
        prefs?.edit()?.putInt(AUTO_LOCK_KEY, minutes)?.apply()
        if (_isUnlocked.value) touch()
    }

    // ---- Chiffrer / déchiffrer ----

    /** Contenu scellé ; null si le coffre est fermé. */
    fun seal(content: String): String? {
        if (!_isUnlocked.value) return null
        val salt = primarySalt ?: return null
        val key = key(salt, VaultEnvelope.ITERATIONS) ?: return null
        touch()
        return VaultEnvelope.seal(content, key, salt)
    }

    /** Texte en clair ; null si fermé ou si le mot de passe ne l'ouvre pas. */
    fun open(content: String): String? {
        if (!_isUnlocked.value) return null
        val parsed = VaultEnvelope.parse(content) ?: return null
        val key = key(parsed.salt, parsed.iterations) ?: return null
        touch()
        return try { VaultEnvelope.open(parsed, key) } catch (_: Exception) { null }
    }

    // ---- Interne ----

    private const val AUTO_LOCK_KEY = "auto_lock_minutes"
    private const val PRIMARY_SALT_KEY = "primary_salt"
    private var memorySalt: ByteArray? = null

    private var primarySalt: ByteArray?
        get() = prefs?.getString(PRIMARY_SALT_KEY, null)?.let { Base64.getUrlDecoder().decode(it) } ?: memorySalt
        set(value) {
            memorySalt = value
            prefs?.edit()?.putString(PRIMARY_SALT_KEY, value?.let { Base64.getUrlEncoder().withoutPadding().encodeToString(it) })?.apply()
        }

    /**
     * Ouvre le coffre une fois la clé principale prête (PBKDF2, ~1 s sur
     * téléphone) : appelée hors du fil d'interface, l'affichage des notes ne
     * l'attend plus. Les clés déjà vérifiées par la mise en place ne sont pas
     * recalculées.
     */
    private fun openWith(password: String, verified: Map<String, ByteArray> = emptyMap()) {
        synchronized(this) {
            this.password = password
            keysBySalt.putAll(verified)
        }
        // Sel de l'appareil perdu alors que le mot de passe est gardé : un
        // nouveau, sinon plus rien ne serait chiffré (chaque enveloppe porte
        // son sel, les notes déjà scellées restent lisibles).
        val salt = primarySalt ?: VaultEnvelope.randomSalt().also { primarySalt = it }
        key(salt, VaultEnvelope.ITERATIONS)
        synchronized(this) {
            if (this.password != password) return // verrouillé pendant le calcul
            _isUnlocked.value = true
        }
        touch()
    }

    private fun keyId(salt: ByteArray, iterations: Int) = Base64.getEncoder().encodeToString(salt) + ":" + iterations

    /** Clé par sel ET itérations : une note reçue avec le même sel mais
     *  d'autres itérations ne remplace pas la clé qui scelle les notes. Le
     *  calcul se fait hors du verrou : il ne bloque ni lock() ni les autres clés. */
    private fun key(salt: ByteArray, iterations: Int): ByteArray? {
        val id = keyId(salt, iterations)
        val pw = synchronized(this) { keysBySalt[id]?.let { return it }; password } ?: return null
        if (iterations !in VaultEnvelope.ITERATION_RANGE) return null
        val derived = deriveKey(pw, salt, iterations)
        synchronized(this) {
            if (password != pw) return null // verrouillé pendant le calcul
            return keysBySalt.getOrPut(id) { derived }
        }
    }

    /** Refermeture automatique après N minutes sans lecture ni écriture. */
    private fun touch() {
        lockJob?.cancel()
        if (autoLockMinutes <= 0) return
        lockJob = scope.launch {
            delay(autoLockMinutes * 60_000L)
            lock()
        }
    }
}
