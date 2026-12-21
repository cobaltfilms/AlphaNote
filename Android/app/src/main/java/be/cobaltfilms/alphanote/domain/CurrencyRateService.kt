package be.cobaltfilms.alphanote.domain

import android.content.Context
import android.content.SharedPreferences
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject
import java.util.concurrent.TimeUnit

/**
 * Taux de change : cache synchrone (mémoire + SharedPreferences, 1 h) et
 * rafraîchissement asynchrone. Port de Evaluation/CurrencyRateService.swift.
 * Une conversion dont le taux manque retourne null et déclenche un
 * téléchargement en arrière-plan, puis émet sur [ratesUpdated].
 *
 * Sources (sans clé d'API) : Frankfurter (BCE, une trentaine de devises) puis
 * open.er-api.com, dont les taux complètent ceux de Frankfurter (MAD, XOF, TND,
 * AED… ne sont que chez le second).
 */
class CurrencyRateService(private val persists: Boolean = true) {

    /**
     * [partial] : un fournisseur n'a pas répondu ; une devise absente n'est alors pas
     * « indisponible », elle peut venir au prochain essai. Toujours écrit désormais ; un
     * cache sans ce champ (écrit avant lui, ou par une version qui ne l'écrivait que vrai)
     * ne dit pas si les deux fournisseurs ont répondu : il est relu comme partiel.
     */
    data class Snapshot(val base: String, val fetchedAt: Long, val rates: Map<String, Double>, val partial: Boolean = false)

    private val lock = Any()
    private val snapshots = mutableMapOf<String, Snapshot>()
    private val inFlight = mutableSetOf<String>()
    private val lastAttempt = mutableMapOf<String, Long>()
    private var prefs: SharedPreferences? = null
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val _ratesUpdated = MutableSharedFlow<Unit>(extraBufferCapacity = 1)
    val ratesUpdated: SharedFlow<Unit> = _ratesUpdated

    /** Transport injectable pour les tests : URL → corps de réponse (ou null). */
    var fetcher: (String) -> String? = { url ->
        val client = OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(10, TimeUnit.SECONDS)
            .build()
        client.newCall(Request.Builder().url(url).get().build()).execute().use { response ->
            if (response.isSuccessful) response.body?.string() else null
        }
    }

    /** Active la persistance (à appeler une fois, depuis l'Application). */
    fun attach(context: Context) {
        if (!persists) return
        prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        loadFromPrefs()
    }

    /** Taux `from → to` s'il est en cache ; sinon null et rafraîchissement lancé. */
    fun rate(from: String, to: String): Double? {
        val base = from.uppercase()
        val quote = to.uppercase()
        if (base == quote) return 1.0

        val snapshot = synchronized(lock) { snapshots[base] }
        if (snapshot != null && System.currentTimeMillis() - snapshot.fetchedAt < MAX_AGE_MS) {
            snapshot.rates[quote]?.let { return it }
            // Taux absent d'un instantané frais : complété seulement si un
            // fournisseur manquait à l'appel (sinon la devise n'est pas cotée).
            if (snapshot.partial) requestRefresh(base)
            return null
        }
        requestRefresh(base)
        return snapshot?.rates?.get(quote) // un taux périmé vaut mieux que rien
    }

    /**
     * Vrai quand les deux fournisseurs ont répondu pour cette devise de base
     * (récemment) et qu'aucun ne cote [to] : inutile d'attendre un taux.
     */
    fun isUnavailable(from: String, to: String): Boolean {
        val base = from.uppercase()
        val quote = to.uppercase()
        if (base == quote) return false
        val snapshot = synchronized(lock) { snapshots[base] } ?: return false
        if (System.currentTimeMillis() - snapshot.fetchedAt >= MAX_AGE_MS) return false
        return !snapshot.partial && !snapshot.rates.containsKey(quote)
    }

    fun knowsCurrency(code: String): Boolean {
        val upper = code.uppercase()
        return synchronized(lock) {
            snapshots.containsKey(upper) || snapshots.values.any { it.rates.containsKey(upper) }
        }
    }

    fun requestRefresh(base: String) {
        val upper = base.uppercase()
        val skip = synchronized(lock) {
            val known = upper in KNOWN_CODES || snapshots.containsKey(upper)
            val tooSoon = lastAttempt[upper]?.let { System.currentTimeMillis() - it < MIN_RETRY_MS } ?: false
            if (!known || tooSoon || inFlight.contains(upper)) true else { inFlight.add(upper); false }
        }
        if (skip) return
        scope.launch { refresh(upper) }
    }

    /**
     * Rafraîchit de façon synchrone (appelé depuis une coroutine IO ou un test) :
     * interroge tous les fournisseurs et réunit leurs taux (Frankfurter d'abord,
     * le suivant complète les devises qu'il ne cote pas).
     */
    fun refresh(base: String): Snapshot? {
        synchronized(lock) { lastAttempt[base] = System.currentTimeMillis() }
        try {
            val merged = mutableMapOf<String, Double>()
            var answered = 0
            var missed = 0
            for (provider in PROVIDERS) {
                val body = try { fetcher(provider.url(base)) } catch (_: Exception) { null }
                val rates = body?.let { provider.parse(it) }
                if (rates.isNullOrEmpty()) { missed++; continue }
                for ((code, rate) in rates) merged.putIfAbsent(code, rate)
                answered++
            }
            if (answered == 0) return null
            val snapshot = Snapshot(base, System.currentTimeMillis(), merged, partial = missed > 0)
            store(snapshot)
            _ratesUpdated.tryEmit(Unit)
            return snapshot
        } finally {
            synchronized(lock) { inFlight.remove(base) }
        }
    }

    /** Pour les tests : injecte un instantané sans réseau. */
    fun seed(base: String, rates: Map<String, Double>, fetchedAt: Long = System.currentTimeMillis()) {
        store(Snapshot(base.uppercase(), fetchedAt, rates))
    }

    private fun store(snapshot: Snapshot) {
        val all = synchronized(lock) {
            snapshots[snapshot.base] = snapshot
            snapshots.toMap()
        }
        prefs?.edit()?.putString(KEY_CACHE, encode(all))?.apply()
    }

    private fun loadFromPrefs() {
        load(prefs?.getString(KEY_CACHE, null) ?: return)
    }

    /** Reprend un cache écrit (préférences, ou tests). Un cache illisible est ignoré. */
    internal fun load(raw: String) {
        val decoded = try { decode(raw) } catch (_: Exception) { return }
        synchronized(lock) { snapshots.putAll(decoded) }
    }

    internal fun encode(all: Map<String, Snapshot>): String {
        val root = JSONObject()
        all.forEach { (base, snapshot) ->
            val rates = JSONObject()
            snapshot.rates.forEach { (code, rate) -> rates.put(code, rate) }
            val entry = JSONObject().put("fetchedAt", snapshot.fetchedAt).put("rates", rates)
            entry.put("partial", snapshot.partial)
            root.put(base, entry)
        }
        return root.toString()
    }

    internal fun decode(raw: String): Map<String, Snapshot> {
        val root = JSONObject(raw)
        val result = mutableMapOf<String, Snapshot>()
        root.keys().forEach { base ->
            val obj = root.getJSONObject(base)
            val ratesObj = obj.getJSONObject("rates")
            val rates = mutableMapOf<String, Double>()
            ratesObj.keys().forEach { code -> rates[code] = ratesObj.getDouble(code) }
            result[base] = Snapshot(base, obj.getLong("fetchedAt"), rates, obj.optBoolean("partial", true))
        }
        return result
    }

    class Provider(val url: (String) -> String, val parse: (String) -> Map<String, Double>?)

    companion object {
        val shared = CurrencyRateService()

        private const val PREFS_NAME = "alphanote_currency_rates"
        private const val KEY_CACHE = "currencyRatesCacheV2"
        private const val MAX_AGE_MS = 3_600_000L

        /**
         * Deux essais de rafraîchissement d'une même devise de base sont espacés d'au
         * moins une minute : chaque frappe réévalue la note, et un fournisseur en panne
         * ne doit pas recevoir une requête par touche.
         */
        private const val MIN_RETRY_MS = 60_000L

        /**
         * Devises ISO 4217 connues. Un mot de trois lettres qui n'en est pas une
         * (« abc », « min ») n'est jamais envoyé aux fournisseurs de taux.
         */
        val KNOWN_CODES: Set<String> = (
            "AED AFN ALL AMD ANG AOA ARS AUD AWG AZN BAM BBD BDT BGN BHD BIF BMD BND BOB BRL BSD BTN BWP BYN BZD " +
            "CAD CDF CHF CLP CNY COP CRC CUP CVE CZK DJF DKK DOP DZD EGP ERN ETB EUR FJD FKP GBP GEL GHS GIP GMD " +
            "GNF GTQ GYD HKD HNL HTG HUF IDR ILS INR IQD IRR ISK JMD JOD JPY KES KGS KHR KMF KPW KRW KWD KYD KZT " +
            "LAK LBP LKR LRD LSL LYD MAD MDL MGA MKD MMK MNT MOP MRU MUR MVR MWK MXN MYR MZN NAD NGN NIO NOK NPR " +
            "NZD OMR PAB PEN PGK PHP PKR PLN PYG QAR RON RSD RUB RWF SAR SBD SCR SDG SEK SGD SHP SLE SOS SRD SSP " +
            "STN SVC SYP SZL THB TJS TMT TND TOP TRY TTD TWD TZS UAH UGX USD UYU UZS VES VND VUV WST XAF XCD XOF " +
            "XPF YER ZAR ZMW ZWL"
        ).split(" ").toSet()

        val PROVIDERS: List<Provider> = listOf(
            Provider(
                url = { "https://api.frankfurter.app/latest?from=$it" },
                parse = { body -> parseRates(body, requireSuccess = false) }
            ),
            Provider(
                url = { "https://open.er-api.com/v6/latest/$it" },
                parse = { body -> parseRates(body, requireSuccess = true) }
            )
        )

        private fun parseRates(body: String, requireSuccess: Boolean): Map<String, Double>? {
            return try {
                val json = JSONObject(body)
                if (requireSuccess && json.optString("result") != "success") return null
                val ratesObj = json.optJSONObject("rates") ?: return null
                val rates = mutableMapOf<String, Double>()
                ratesObj.keys().forEach { code -> rates[code] = ratesObj.getDouble(code) }
                rates
            } catch (_: Exception) {
                null
            }
        }
    }
}
