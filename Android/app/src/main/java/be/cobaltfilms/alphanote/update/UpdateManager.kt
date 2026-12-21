package be.cobaltfilms.alphanote.update

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import be.cobaltfilms.alphanote.BuildConfig
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

data class AppUpdateInfo(val version: String, val versionCode: Int, val notes: String, val url: String)

/**
 * Mises à jour in-app : lit un appcast JSON ({version, versionCode, notes, url}),
 * télécharge l'APK dans le cache et lance l'installateur système.
 * Miroir Android de Services/Update/UpdateManager.swift.
 */
class UpdateManager internal constructor(
    /** Seulement pour lancer l'installation ; absent dans les tests. */
    private val appContext: Context?,
    private val cacheDir: File,
    private val client: OkHttpClient,
    val currentVersionCode: Int,
) {
    constructor(context: Context) : this(
        context.applicationContext, context.applicationContext.cacheDir, defaultClient(), BuildConfig.VERSION_CODE
    )

    sealed class Phase {
        data object Idle : Phase()
        data object Checking : Phase()
        data object UpToDate : Phase()
        data class Available(val info: AppUpdateInfo) : Phase()
        data class Downloading(val info: AppUpdateInfo, val progress: Float) : Phase()
        data class ReadyToInstall(val info: AppUpdateInfo, val file: File) : Phase()
        data class Failed(val message: String) : Phase()

        /**
         * Une vérification peut partir : ni vérification, ni téléchargement en
         * cours. Avec une mise à jour prête à installer aussi (w5-s6) : elle la
         * garde, sauf si le canal en propose une plus récente.
         */
        val canCheck: Boolean get() = this !is Checking && this !is Downloading
        /** Un téléchargement peut partir : aucun autre n'est en cours. */
        val canDownload: Boolean get() = this !is Checking && this !is Downloading
    }

    private val _phase = MutableStateFlow<Phase>(Phase.Idle)
    val phase: StateFlow<Phase> = _phase.asStateFlow()

    val currentVersion: String get() = BuildConfig.VERSION_NAME

    /** Passe à [next] seulement si la phase actuelle l'accepte : vérification et téléchargement ne s'écrasent pas. */
    private fun begin(next: Phase, allowedFrom: (Phase) -> Boolean): Boolean = beginFrom(next, allowedFrom) != null

    /** Comme [begin], et rend la phase remplacée (null : refusé). */
    private fun beginFrom(next: Phase, allowedFrom: (Phase) -> Boolean): Phase? {
        while (true) {
            val current = _phase.value
            if (!allowedFrom(current)) return null
            if (_phase.compareAndSet(current, next)) return current
        }
    }

    /**
     * Lit l'appcast. Sans effet pendant une vérification ou un téléchargement :
     * la barre de progression n'est pas écrasée. Une mise à jour déjà prête
     * (bouton « Installer ») le reste, sauf si le canal en propose une plus
     * récente ; un échec de la vérification ne la retire pas.
     * [silent] : vérification que personne n'a demandée (au lancement) ; si elle
     * échoue, la carte « Mises à jour » ne montre pas d'erreur.
     */
    suspend fun check(appcastUrl: String, silent: Boolean = false) {
        val url = appcastUrl.trim()
        if (url.isEmpty()) {
            if (!silent) begin(Phase.Failed("Aucun canal de mise à jour configuré.")) { it.canCheck && it !is Phase.ReadyToInstall }
            return
        }
        val previous = beginFrom(Phase.Checking) { it.canCheck } ?: return
        val ready = previous as? Phase.ReadyToInstall
        val info = try {
            withContext(Dispatchers.IO) {
                client.newCall(Request.Builder().url(url).get().build()).execute().use { response ->
                    if (!response.isSuccessful) throw IllegalStateException("Le serveur a répondu ${response.code}.")
                    val body = response.body?.string().orEmpty()
                    if (body.trimStart().startsWith("<")) throw IllegalStateException("Le canal renvoie une page web (dépôt privé ?), pas un appcast.")
                    parseAppcast(body)
                }
            }
        } catch (error: CancellationException) {
            _phase.value = ready ?: Phase.Idle
            throw error
        } catch (error: Exception) {
            _phase.value = ready ?: if (silent) Phase.Idle else Phase.Failed(checkFailureMessage(error))
            return
        }
        _phase.value = when {
            ready != null && info.versionCode <= ready.info.versionCode -> ready
            info.versionCode > currentVersionCode -> Phase.Available(info)
            else -> Phase.UpToDate
        }
    }

    /**
     * Vérification du lancement : rien n'est dit si le canal est vide, injoignable
     * ou à jour. Rend la mise à jour trouvée, pour que l'écran l'annonce une fois.
     */
    suspend fun checkAtLaunch(appcastUrl: String): AppUpdateInfo? {
        if (appcastUrl.isBlank()) return null
        check(appcastUrl, silent = true)
        return (_phase.value as? Phase.Available)?.info
    }

    suspend fun download(info: AppUpdateInfo) {
        if (!begin(Phase.Downloading(info, 0f)) { it.canDownload }) return
        var part: File? = null
        try {
            val file = withContext(Dispatchers.IO) {
                val dir = File(cacheDir, "updates").apply { mkdirs() }
                dir.listFiles()?.forEach { it.delete() }
                val target = File(dir, "AlphaNote-${info.version}.apk")
                // Écrit à côté puis renommé : « Installer » ne pointe jamais sur un fichier incomplet.
                val partial = File(dir, "${target.name}.part").also { part = it }
                client.newCall(Request.Builder().url(info.url).get().build()).execute().use { response ->
                    if (!response.isSuccessful) throw IllegalStateException("Téléchargement refusé (${response.code}).")
                    val body = response.body ?: throw IllegalStateException("Réponse vide.")
                    val total = body.contentLength()
                    body.byteStream().use { input ->
                        partial.outputStream().use { output ->
                            val buffer = ByteArray(64 * 1024)
                            var read: Int
                            var done = 0L
                            while (input.read(buffer).also { read = it } >= 0) {
                                ensureActive()
                                output.write(buffer, 0, read)
                                done += read
                                if (total > 0) _phase.value = Phase.Downloading(info, (done.toFloat() / total).coerceIn(0f, 1f))
                            }
                        }
                    }
                }
                if (!partial.renameTo(target)) throw IOException("Renommage impossible.")
                target
            }
            _phase.value = Phase.ReadyToInstall(info, file)
        } catch (error: CancellationException) {
            part?.delete()
            _phase.value = Phase.Idle
            throw error
        } catch (error: Exception) {
            part?.delete()
            _phase.value = Phase.Failed(downloadFailureMessage(error))
        }
    }

    /** Vrai si l'installation a pu être lancée ; faux si l'autorisation « sources inconnues » manque. */
    fun install(file: File): Boolean {
        val context = appContext ?: return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !context.packageManager.canRequestPackageInstalls()) {
            val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}"))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            return false
        }
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
        context.startActivity(intent)
        return true
    }

    fun reset() { _phase.value = Phase.Idle }

    companion object {
        internal fun defaultClient(): OkHttpClient = OkHttpClient.Builder()
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(60, TimeUnit.SECONDS)
            .followRedirects(true)
            .build()

        /** Ce que la carte « Mises à jour » dit d'un échec de vérification : en français, sans texte technique. */
        internal fun checkFailureMessage(error: Exception): String = when (error) {
            is IllegalStateException -> error.message ?: "Vérification impossible."
            is IOException -> "Vérification impossible : pas de connexion au canal de mise à jour."
            is JSONException -> "Vérification impossible : l'appcast est illisible."
            is IllegalArgumentException -> "Vérification impossible : l'adresse du canal n'est pas valide."
            else -> "Vérification impossible."
        }

        internal fun downloadFailureMessage(error: Exception): String = when (error) {
            is IllegalStateException -> error.message ?: "Téléchargement impossible."
            is IOException -> "Téléchargement impossible : la connexion a été interrompue."
            else -> "Téléchargement impossible."
        }

        private val launchCheckClaimed = AtomicBoolean(false)

        /** Vrai une seule fois par processus : la vérification du lancement n'est pas relancée par un écran recréé. */
        fun claimLaunchCheck(): Boolean = launchCheckClaimed.compareAndSet(false, true)

        internal fun resetLaunchCheckForTests() { launchCheckClaimed.set(false) }

        fun parseAppcast(body: String): AppUpdateInfo {
            val json = JSONObject(body)
            val version = json.optString("version").ifBlank { throw IllegalStateException("Appcast sans version.") }
            val code = json.optInt("versionCode", versionCodeFrom(version))
            val url = json.optString("url").ifBlank { throw IllegalStateException("Appcast sans URL de téléchargement.") }
            return AppUpdateInfo(version, code, json.optString("notes"), url)
        }

        /** 0.2.1 → 213 ? Non : code lisible « MMmmpp » = 0*10000 + 2*100 + 1 = 201. */
        fun versionCodeFrom(version: String): Int {
            val parts = version.split(".").map { it.filter(Char::isDigit).toIntOrNull() ?: 0 }
            val major = parts.getOrElse(0) { 0 }; val minor = parts.getOrElse(1) { 0 }; val patch = parts.getOrElse(2) { 0 }
            return major * 10_000 + minor * 100 + patch
        }
    }
}
