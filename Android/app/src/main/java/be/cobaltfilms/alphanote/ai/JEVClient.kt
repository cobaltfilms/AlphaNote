package be.cobaltfilms.alphanote.ai

import be.cobaltfilms.alphanote.services.CleartextPolicy
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import org.json.JSONArray
import org.json.JSONObject
import java.io.IOException
import java.io.InterruptedIOException
import java.net.ConnectException
import java.net.NoRouteToHostException
import java.net.UnknownHostException
import java.util.Locale
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * Client du serveur de décision « JEV » — port fidèle de AI/JEVClient.swift.
 * Le serveur **classe** selon un schéma strict, il ne rédige jamais.
 * Une réponse incomplète est un échec ; un serveur injoignable n'empêche
 * jamais l'app de tourner.
 */
sealed class JEVValue {
    data class Str(val value: String) : JEVValue()
    data class Bool(val value: Boolean) : JEVValue()
    data class Integer(val value: Int) : JEVValue()
    data class Number(val value: Double) : JEVValue()
}

sealed class JEVField(val description: String) {
    class Str(val choices: List<String>, description: String) : JEVField(description)
    class Bool(description: String) : JEVField(description)
    class Integer(description: String, val minimum: Int, val maximum: Int) : JEVField(description)
    class Number(description: String, val minimum: Double, val maximum: Double) : JEVField(description)

    fun toJson(): JSONObject = when (this) {
        is Str -> JSONObject().put("type", "enum").put("choices", JSONArray(choices)).put("description", description)
        is Bool -> JSONObject().put("type", "boolean").put("description", description)
        is Integer -> JSONObject().put("type", "integer").put("description", description).put("minimum", minimum).put("maximum", maximum)
        is Number -> JSONObject().put("type", "number").put("description", description).put("minimum", minimum).put("maximum", maximum)
    }
}

typealias JEVSchema = Map<String, JEVField>
typealias JEVDecision = Map<String, JEVValue>

sealed class JEVOutcome<out T> {
    data class Ok<T>(val value: T) : JEVOutcome<T>()
    data class Erreur(val message: String) : JEVOutcome<Nothing>()
}

/** [headers] : jeton Cloudflare Access du serveur publié (jev.cobaltfilms.be). */
data class JEVConfig(
    val url: String,
    val delaiMs: Int,
    val headers: Map<String, String> = emptyMap(),
    /** Le Keystore a refusé le secret du jeton : aucune demande ne part (le serveur la refuserait), le message dit pourquoi. */
    val accessRefusal: String? = null
)

fun interface JEVTransport {
    /** POST JSON ; lève en cas d'erreur réseau, retourne le corps sinon. */
    suspend fun post(url: String, body: String, delaiMs: Int, headers: Map<String, String>): String
}

class JEVHttpError(val status: Int) : Exception("HTTP $status") {
    fun message(serveur: String): String =
        if (status == 401 || status == 403) "Accès refusé par $serveur : vérifie le jeton d'accès dans les réglages IA."
        else "${serveur.replaceFirstChar { it.uppercase() }} a répondu $status."
}

/** Serveur JEV en http:// hors réseau local : refusé avant tout envoi (CleartextPolicy). */
class JEVCleartextRefused : Exception(CleartextPolicy.JEV_HTTP_REFUSED)

/**
 * Demande refusée avant tout envoi, le message dit pourquoi : adresse sans
 * http:// ni https://, redirection vers un autre hôte ou en clair.
 */
class JEVRequestRefused(message: String) : Exception(message)

/**
 * Redirections d'une demande JEV (w5-s1). OkHttp les suit d'office et remet
 * au nouvel hôte les en-têtes ajoutés (jeton Cloudflare Access) et, en
 * 307/308, le corps (la demande, des extraits de notes). Le transport les
 * suit donc lui-même, une à une : seulement sur le même hôte et selon la
 * règle du clair (CleartextPolicy) ; sinon la demande s'arrête là, rien n'est
 * renvoyé. Mêmes règles que macOS (`JEVRedirectPolicy`, JEVClient.swift).
 */
object JevRedirectPolicy {
    const val CLEARTEXT_REFUSED =
        "Le serveur JEV redirige vers une adresse en http:// hors du réseau local : demande arrêtée, rien n'a été renvoyé en clair."
    const val TOO_MANY = "Le serveur JEV redirige trop de fois : demande arrêtée."
    const val MAX_REDIRECTS = 5

    fun otherHostRefused(host: String): String =
        "Le serveur JEV redirige vers un autre serveur ($host) : demande arrêtée, ni le jeton d'accès ni la demande ne lui ont été envoyés. Vérifiez l'adresse dans les réglages IA."

    /**
     * Null si la redirection de [original] vers [target] peut être suivie. La
     * page de connexion de Cloudflare Access (jeton absent ou faux) est un
     * refus d'accès (403), comme avant.
     */
    fun refusal(original: HttpUrl, target: HttpUrl): Exception? {
        val host = normalized(target.host)
        if (host == "cloudflareaccess.com" || host.endsWith(".cloudflareaccess.com")) return JEVHttpError(403)
        if (!target.isHttps && !CleartextPolicy.isLocalNetwork(target.host)) return JEVRequestRefused(CLEARTEXT_REFUSED)
        if (host != normalized(original.host)) return JEVRequestRefused(otherHostRefused(target.host))
        return null
    }

    private fun normalized(host: String) = host.lowercase(Locale.ROOT).trimEnd('.')
}

object OkHttpJEVTransport : JEVTransport {
    private val json = "application/json; charset=utf-8".toMediaType()

    /** Connexion : quelques secondes suffisent ; au-delà, le serveur est injoignable. */
    private const val CONNECT_BUDGET_MS = 5_000L

    private sealed class Answer {
        class Body(val text: String) : Answer()
        class Redirect(val code: Int, val location: HttpUrl) : Answer()
    }

    override suspend fun post(url: String, body: String, delaiMs: Int, headers: Map<String, String>): String {
        // La demande et le jeton Cloudflare Access ne partent jamais en clair
        // vers Internet : http:// seulement sur le réseau local ou Tailscale.
        when (val refusal = CleartextPolicy.jevRefusal(url)) {
            null -> Unit
            CleartextPolicy.JEV_HTTP_REFUSED -> throw JEVCleartextRefused()
            else -> throw JEVRequestRefused(refusal)
        }
        val target = url.toHttpUrlOrNull() ?: throw IllegalArgumentException("URL JEV invalide")
        val client = OkHttpClient.Builder()
            .connectTimeout(minOf(delaiMs.toLong(), CONNECT_BUDGET_MS), TimeUnit.MILLISECONDS)
            .readTimeout(delaiMs.toLong(), TimeUnit.MILLISECONDS)
            // Délai total : un serveur lent qui envoie peu à peu ne le dépasse pas.
            .callTimeout(delaiMs.toLong(), TimeUnit.MILLISECONDS)
            // Redirections suivies ci-dessous, après JevRedirectPolicy.
            .followRedirects(false)
            .followSslRedirects(false)
            .build()
        val builder = Request.Builder().url(target).post(body.toRequestBody(json))
        headers.forEach { (name, value) -> builder.header(name, value) }
        var request = builder.build()
        repeat(JevRedirectPolicy.MAX_REDIRECTS + 1) {
            when (val answer = send(client, request)) {
                is Answer.Body -> return answer.text
                is Answer.Redirect -> {
                    JevRedirectPolicy.refusal(target, answer.location)?.let { throw it }
                    // Comme OkHttp : 307/308 gardent la méthode et le corps, les autres passent en GET.
                    val next = request.newBuilder().url(answer.location)
                    request = if (answer.code == 307 || answer.code == 308) next.build() else next.get().build()
                }
            }
        }
        throw JEVRequestRefused(JevRedirectPolicy.TOO_MANY)
    }

    private suspend fun send(client: OkHttpClient, request: Request): Answer {
        val call = client.newCall(request)
        // Annuler la demande (✕ dans la barre) coupe l'appel réseau.
        return suspendCancellableCoroutine { continuation ->
            continuation.invokeOnCancellation { call.cancel() }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    continuation.resumeWithException(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    val outcome = runCatching {
                        response.use {
                            // Sans jeton valide, Cloudflare Access renvoie vers sa page de connexion.
                            if (it.request.url.host.endsWith("cloudflareaccess.com")) throw JEVHttpError(403)
                            if (it.isRedirect) {
                                val location = it.header("Location")?.let { value -> it.request.url.resolve(value) }
                                    ?: throw JEVHttpError(it.code)
                                return@use Answer.Redirect(it.code, location)
                            }
                            if (!it.isSuccessful) throw JEVHttpError(it.code)
                            Answer.Body(it.body?.string().orEmpty())
                        }
                    }
                    outcome.fold({ continuation.resume(it) }, { continuation.resumeWithException(it) })
                }
            })
        }
    }
}

/**
 * Un serveur injoignable (délai dépassé, hôte introuvable, connexion
 * refusée) est mis de côté deux minutes : les demandes suivantes ne
 * l'attendent pas à nouveau tout le délai, et l'écran dit pourquoi.
 * « Tester » (Réglages › IA) l'oublie aussitôt. Port de JEVReachability (Swift).
 */
object JevReachability {
    const val MEMORY_MS = 120_000L

    /** Horloge remplaçable dans les tests. */
    @Volatile var now: () -> Long = { System.currentTimeMillis() }
    private val failures = mutableMapOf<String, Long>()

    /** Message à montrer si le serveur a été injoignable il y a peu, sinon null. */
    fun recentFailure(url: String, serveur: String): String? = synchronized(this) {
        val at = failures[key(url)] ?: return null
        if (now() - at >= MEMORY_MS) {
            failures.remove(key(url))
            return null
        }
        "${serveur.replaceFirstChar { it.uppercase() }} était injoignable il y a moins de ${MEMORY_MS / 60_000} min : pas réessayé (Réglages › IA › Tester)."
    }

    /** Seules les pannes de connexion comptent (un refus HTTP répond vite). */
    fun record(url: String, error: Throwable?) {
        synchronized(this) {
            when {
                error == null -> failures.remove(key(url))
                isUnreachable(error) -> failures[key(url)] = now()
            }
            Unit
        }
    }

    fun forget(url: String? = null) {
        synchronized(this) {
            if (url == null) failures.clear() else failures.remove(key(url))
            Unit
        }
    }

    fun isUnreachable(error: Throwable): Boolean =
        error is InterruptedIOException || error is ConnectException ||
            error is UnknownHostException || error is NoRouteToHostException

    private fun key(url: String) = url.trim().lowercase().trimEnd('/')
}

/**
 * « Tester » (Réglages › IA) : une décision dont on connaît la bonne réponse,
 * et à part (un appel au modèle, 7 à 20 s) une formule, par la même route que
 * les vraies demandes. Avec la configuration saisie. Port de JEVServerProbe (Swift).
 */
object JevServerProbe {
    const val DECISION_FRAGMENT = "minuteur 5 minutes"
    val EXPECTED_MODE = NoteMode.TIMER
    const val FORMULA_QUESTION = "aire d'un carré de côté 2"

    data class Result(val message: String, val ok: Boolean)

    suspend fun decision(config: JEVConfig, transport: JEVTransport = OkHttpJEVTransport): Result {
        JevReachability.forget(config.url)
        return when (val outcome = JEVClient.decider(config, ModeRoutingFeature.instructions, ModeRoutingFeature.schema, listOf(DECISION_FRAGMENT), transport)) {
            is JEVOutcome.Ok -> {
                val mode = (outcome.value.firstOrNull()?.get("mode") as? JEVValue.Str)?.value
                when (mode) {
                    null -> Result("Le serveur répond, mais sans mode.", false)
                    EXPECTED_MODE.keyword -> Result("« $DECISION_FRAGMENT » → $mode : serveur joignable, décision juste.", true)
                    else -> Result("« $DECISION_FRAGMENT » → $mode : le serveur répond mais classe mal (attendu : ${EXPECTED_MODE.keyword}).", false)
                }
            }
            is JEVOutcome.Erreur -> Result(outcome.message, false)
        }
    }

    suspend fun formula(config: JEVConfig, transport: JEVTransport = OkHttpJEVTransport, clock: () -> Long = System::currentTimeMillis): Result {
        JevReachability.forget(config.url)
        val start = clock()
        return when (val outcome = FormulaDraftFeature.draft(FORMULA_QUESTION, config, transport)) {
            is JEVOutcome.Ok -> {
                val seconds = Math.round((clock() - start) / 1000.0)
                val model = outcome.value.model?.let { ", $it" }.orEmpty()
                Result("« $FORMULA_QUESTION » → ${outcome.value.lines.joinToString(" ; ")} ($seconds s$model).", true)
            }
            is JEVOutcome.Erreur -> Result(outcome.message, false)
        }
    }
}

object JEVClient {

    fun verifierSchema(schema: JEVSchema): String? {
        if (schema.isEmpty()) return "Le schéma ne décrit aucun champ."
        for ((nom, champ) in schema) {
            if (champ.description.isBlank()) return "Le champ « $nom » n'a pas de description."
            when (champ) {
                is JEVField.Str -> if (champ.choices.size < 2) return "Le champ « $nom » doit proposer au moins deux valeurs."
                is JEVField.Integer -> if (champ.minimum >= champ.maximum) return "Le champ « $nom » doit borner ses valeurs."
                is JEVField.Number -> if (champ.minimum >= champ.maximum) return "Le champ « $nom » doit borner ses valeurs."
                is JEVField.Bool -> Unit
            }
        }
        return null
    }

    suspend fun decider(
        config: JEVConfig,
        instructions: String,
        schema: JEVSchema,
        fragments: List<String>,
        transport: JEVTransport = OkHttpJEVTransport
    ): JEVOutcome<List<JEVDecision>> {
        if (fragments.isEmpty()) return JEVOutcome.Ok(emptyList())
        verifierSchema(schema)?.let { return JEVOutcome.Erreur(it) }
        config.accessRefusal?.let { return JEVOutcome.Erreur(it) }

        val schemaJson = JSONObject()
        schema.forEach { (nom, champ) -> schemaJson.put(nom, champ.toJson()) }
        val body = JSONObject()
            .put("instructions", instructions)
            .put("schema", schemaJson)
            .put("contexts", JSONArray(fragments))
            .put("temperature", 1.0)
            .toString()

        val url = config.url.trimEnd('/') + "/v1/decision"
        JevReachability.recentFailure(config.url, "le serveur de décision")?.let { return JEVOutcome.Erreur(it) }
        return try {
            val raw = try {
                transport.post(url, body, config.delaiMs, config.headers).also { JevReachability.record(config.url, null) }
            } catch (error: Exception) {
                if (error !is CancellationException) JevReachability.record(config.url, error)
                throw error
            }
            val brut = JSONObject(raw)
            val rendus = brut.optJSONArray("results")?.length() ?: 0
            if (rendus < fragments.size) {
                JEVOutcome.Erreur("Le serveur de décision n'a répondu que pour $rendus fragment(s) sur ${fragments.size}.")
            } else {
                JEVOutcome.Ok(lireReponse(brut, schema, fragments.size))
            }
        } catch (error: CancellationException) {
            // Demande annulée : on ne la fait pas passer pour un serveur muet.
            throw error
        } catch (error: JEVHttpError) {
            JEVOutcome.Erreur(error.message("le serveur de décision"))
        } catch (_: JEVCleartextRefused) {
            JEVOutcome.Erreur(CleartextPolicy.JEV_HTTP_REFUSED)
        } catch (error: JEVRequestRefused) {
            JEVOutcome.Erreur(error.message.orEmpty())
        } catch (_: Exception) {
            JEVOutcome.Erreur("Le serveur de décision n'a pas répondu.")
        }
    }

    /** Une décision par fragment ; champ absent ou invalide → ignoré. */
    fun lireReponse(brut: JSONObject, schema: JEVSchema, attendus: Int): List<JEVDecision> {
        val results = brut.optJSONArray("results") ?: JSONArray()
        val out = mutableListOf<JEVDecision>()
        for (index in 0 until attendus) {
            val decisionBrute = if (index < results.length()) results.optJSONObject(index)?.optJSONObject("decision") else null
            val decision = mutableMapOf<String, JEVValue>()
            if (decisionBrute != null) {
                for ((nom, champ) in schema) {
                    if (!decisionBrute.has(nom) || decisionBrute.isNull(nom)) continue
                    val valeur = decisionBrute.get(nom)
                    when (champ) {
                        is JEVField.Str -> if (valeur is String && champ.choices.contains(valeur)) decision[nom] = JEVValue.Str(valeur)
                        is JEVField.Bool -> if (valeur is Boolean) decision[nom] = JEVValue.Bool(valeur)
                        is JEVField.Integer -> when (valeur) {
                            is Int -> decision[nom] = JEVValue.Integer(valeur)
                            is Long -> decision[nom] = JEVValue.Integer(valeur.toInt())
                            is Double -> decision[nom] = JEVValue.Integer(Math.round(valeur).toInt())
                        }
                        is JEVField.Number -> when (valeur) {
                            is Double -> decision[nom] = JEVValue.Number(valeur)
                            is Int -> decision[nom] = JEVValue.Number(valeur.toDouble())
                            is Long -> decision[nom] = JEVValue.Number(valeur.toDouble())
                        }
                    }
                }
            }
            out.add(decision)
        }
        return out
    }
}
