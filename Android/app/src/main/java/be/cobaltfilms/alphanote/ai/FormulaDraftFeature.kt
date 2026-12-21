package be.cobaltfilms.alphanote.ai

import be.cobaltfilms.alphanote.domain.MathDocumentEvaluator
import be.cobaltfilms.alphanote.domain.MathEvaluator
import kotlinx.coroutines.CancellationException
import org.json.JSONArray
import org.json.JSONObject

/**
 * Seule exception au contrat JEV (décision de Paul, 2026-10-24) — port de
 * AI/Features/FormulaDraftFeature.swift : en mode math, le modèle du serveur
 * peut RÉDIGER une formule à partir d'une demande en mots. Garde-fous :
 * - la formule n'est gardée que si la note la calcule, et chaque mot doit être
 *   une fonction connue, `pi` ou une variable définie juste au-dessus
 *   (l'évaluateur ignorerait sinon les mots inconnus en silence) ;
 * - aucune donnée inventée : chaque nombre vient de la demande ou d'une
 *   conversion universelle (une mensualité devinée donnait un résultat faux
 *   mais bien calculé) ; s'il manque une donnée, le modèle le dit ;
 * - elle est écrite sous un commentaire qui dit qu'elle vient de l'IA ;
 * - un échec est franc : rien n'est écrit et l'écran dit pourquoi.
 */
object FormulaDraftFeature {

    /** Lignes de la note math : `nom: expr` puis `expr =` ou `nom: expr =`. */
    data class Draft(val lines: List<String>, val model: String?)

    val systemPrompt = """
        Tu traduis une demande en formule pour la note math d'AlphaNote.
        Réponds uniquement en JSON : {"lignes": ["...", "..."]}.
        Règles :
        - Chaque ligne intermédiaire définit une variable : "nom: expression". Noms en minuscules sans accent, lettres, chiffres et _ uniquement.
        - La dernière ligne donne le résultat : "nom: expression =" (sans le résultat).
        - Convertis vers l'unité demandée (m³ → litres : × 1000 ; minutes → heures : / 60).
        - Opérateurs : + - * / ^ ( ). Décimales avec un point. Pourcentages en décimal (3 % → 0.03).
        - Fonctions : sqrt abs round floor ceil ln log log2 exp sin cos tan min max ; constante pi. Angles en radians.
        - Aucun autre mot, aucune unité, aucun commentaire.
        - N'invente jamais une donnée. Chaque nombre vient de la demande, ou d'une conversion ou constante universelle (60 minutes par heure, 1000 litres par m³, g = 9.81). Un montant, un taux, une durée, une distance ou une vitesse absents de la demande ne se devinent pas.
        - S'il manque une donnée pour calculer, ne rends aucune formule : réponds {"manque": "la donnée qui manque"}.
        - Ne réclame que l'indispensable : sans taux d'intérêt, de taxe ou de remise dans la demande, calcule sans.
        Exemple : "mensualité d'un prêt de 200000 à 3 % sur 20 ans" →
        {"lignes": ["taux: 0.03 / 12", "mois: 20 * 12", "mensualite: 200000 * taux / (1 - (1 + taux)^(-mois)) ="]}
        Exemple : "combien de mois pour rembourser 8000 à raison de 250 par mois" →
        {"lignes": ["mois: 8000 / 250 ="]}
        Exemple : "combien de temps pour rembourser 8000 euros" →
        {"manque": "le montant remboursé chaque mois"}
    """.trimIndent()

    /**
     * Le modèle réfléchit avant de répondre (Qwen3 « thinking ») : 7 à 20 s au
     * lieu d'une, mais sans réflexion il se trompait sur des formules simples
     * (secondes par semaine, m³ → litres). D'où un délai propre.
     */
    const val MINIMUM_DELAI_MS = 60_000
    const val MAX_LINES = 8

    private val VARIABLE_NAME = Regex("^[a-z_][a-z0-9_]*$")
    private val WORD = Regex("[\\p{L}_][\\p{L}\\p{N}_]*")

    suspend fun draft(question: String, config: JEVConfig, transport: JEVTransport = OkHttpJEVTransport): JEVOutcome<Draft> {
        config.accessRefusal?.let { return JEVOutcome.Erreur(it) }
        val body = JSONObject()
            .put("messages", JSONArray()
                .put(JSONObject().put("role", "system").put("content", systemPrompt))
                .put(JSONObject().put("role", "user").put("content", question)))
            .put("temperature", 0)
            .put("max_tokens", 4_000)
            .toString()
        val url = config.url.trimEnd('/') + "/v1/chat/completions"
        JevReachability.recentFailure(config.url, "le serveur IA")?.let { return JEVOutcome.Erreur(it) }

        val raw = try {
            transport.post(url, body, maxOf(config.delaiMs, MINIMUM_DELAI_MS), config.headers)
                .also { JevReachability.record(config.url, null) }
        } catch (error: CancellationException) {
            throw error
        } catch (error: JEVHttpError) {
            return JEVOutcome.Erreur(error.message("le serveur IA"))
        } catch (_: JEVCleartextRefused) {
            return JEVOutcome.Erreur(be.cobaltfilms.alphanote.services.CleartextPolicy.JEV_HTTP_REFUSED)
        } catch (error: JEVRequestRefused) {
            return JEVOutcome.Erreur(error.message.orEmpty())
        } catch (error: Exception) {
            JevReachability.record(config.url, error)
            return JEVOutcome.Erreur("Le serveur IA n'a pas répondu.")
        }

        val response = try { JSONObject(raw) } catch (_: Exception) { null }
        val content = response?.optJSONArray("choices")?.optJSONObject(0)?.optJSONObject("message")?.optString("content")
            ?: return JEVOutcome.Erreur("Réponse du serveur IA illisible.")
        val model = response.optString("model").takeIf { it.isNotEmpty() }?.substringAfterLast('/')

        return when (val parsed = parseLines(content)) {
            is JEVOutcome.Ok -> validate(parsed.value, question)?.let { JEVOutcome.Erreur("Formule de l'IA rejetée : $it.") }
                ?: JEVOutcome.Ok(Draft(parsed.value, model))
            is JEVOutcome.Erreur -> parsed
        }
    }

    // ---- Lecture et contrôle (purs, testés) ----

    fun parseLines(content: String): JEVOutcome<List<String>> {
        // Un éventuel bloc <think>…</think> ou des balises ``` autour du JSON.
        var text = content.replace(Regex("(?s)<think>.*?</think>"), "")
        val start = text.indexOf('{')
        val end = text.lastIndexOf('}')
        if (start >= 0 && end > start) text = text.substring(start, end + 1)
        val json = try { JSONObject(text) } catch (_: Exception) { null }
            ?: return JEVOutcome.Erreur("L'IA n'a pas rendu de formule.")
        missingDataMessage(json.optString("manque"))?.let { return JEVOutcome.Erreur(it) }
        val array = json.optJSONArray("lignes") ?: return JEVOutcome.Erreur("L'IA n'a pas rendu de formule.")
        val lines = (0 until array.length()).mapNotNull { array.opt(it) as? String }.map { it.trim() }.filter { it.isNotEmpty() }
        return if (lines.isEmpty()) JEVOutcome.Erreur("L'IA n'a pas rendu de formule.") else JEVOutcome.Ok(lines)
    }

    /**
     * La demande ne donne pas de quoi calculer : le modèle nomme ce qui manque
     * au lieu de l'inventer. null s'il ne manque rien.
     */
    fun missingDataMessage(missing: String?): String? {
        val what = missing.orEmpty().trim { it.isWhitespace() || it == '.' }
        if (what.isEmpty() || what.lowercase() in setOf("aucune", "aucun", "rien", "non", "-")) return null
        return "Il manque une donnée pour calculer : $what."
    }

    /**
     * null si la formule est acceptable, sinon la raison du rejet. Avec la
     * demande, chaque nombre de la formule doit en venir (ou être universel).
     */
    fun validate(lines: List<String>, question: String? = null): String? {
        val known = question?.let { KnownNumbers(it) }
        if (lines.size > MAX_LINES) return "trop de lignes"
        val last = lines.lastOrNull() ?: return "pas de ligne de résultat"
        if (!last.endsWith("=")) return "pas de ligne de résultat"

        val defined = HashSet<String>()
        lines.forEachIndexed { index, line ->
            val isLast = index == lines.lastIndex
            val assignment = MathDocumentEvaluator.parseVariableAssignment(line)
            val expression = when {
                isLast && assignment != null -> {
                    if (!assignment.showsResult) return "pas de ligne de résultat"
                    assignment.expression
                }
                isLast -> line.dropLast(1).trim().also { if (it.contains('=')) return "ligne de résultat mal formée" }
                else -> {
                    if (assignment == null || assignment.showsResult || !VARIABLE_NAME.matches(assignment.name)) {
                        return "« $line » n'est pas une variable valide"
                    }
                    if (MathEvaluator.isKnownName(assignment.name)) return "« ${assignment.name} » est un nom réservé"
                    assignment.expression
                }
            }
            if (expression.isEmpty()) return "expression vide"
            WORD.findAll(expression).map { it.value }
                .firstOrNull { it !in defined && !MathEvaluator.isKnownName(it) }
                ?.let { return "mot inconnu « $it »" }
            known?.firstInvented(expression)?.let { return "valeur absente de la demande « $it »" }
            if (!isLast && assignment != null) defined += assignment.name
        }

        // La note doit effectivement calculer la dernière ligne.
        val result = MathDocumentEvaluator().evaluate((listOf("math") + lines).joinToString("\n")).lastOrNull()?.transformed
            ?: return "le calcul n'aboutit pas"
        val equal = result.lastIndexOf('=')
        if (equal < 0 || result.substring(equal + 1).isBlank()) return "le calcul n'aboutit pas"
        return null
    }

    // ---- Nombres : rien d'inventé ----

    /**
     * Les nombres qu'une formule a le droit de contenir : ceux de la demande
     * (et leurs écritures en pourcentage ou en heures décimales), les petits
     * entiers, les puissances de dix et les conversions universelles. Le reste
     * est une donnée que le modèle a devinée. Même règle que KnownNumbers
     * (FormulaDraftFeature.swift).
     */
    class KnownNumbers(question: String) {
        private val values: List<Double>
        /** Faux si la demande écrit des nombres en lettres : on ne sait pas les relire. */
        private val isVerifiable = !SPELLED_OUT.containsMatchIn(question)

        init {
            val found = ArrayList<Double>()
            // « 200 000 » vaut 200000 ; « 200.000 » aussi, à côté de 200.
            GROUPED.findAll(question).forEach { match ->
                match.value.replace(GROUP_SEPARATOR, "").replace(',', '.').toDoubleOrNull()?.let(found::add)
            }
            PLAIN.findAll(question).forEach { match ->
                val raw = match.value.replace(',', '.')
                raw.toDoubleOrNull()?.let(found::add)
                val parts = raw.split('.')
                if (parts.size == 2 && parts[1].length == 3) parts.joinToString("").toDoubleOrNull()?.let(found::add)
            }

            val derived = ArrayList(found)
            val half = question.contains("demi", ignoreCase = true)
            for (value in found) {
                derived += listOf(value / 100, 1 + value / 100, 1 - value / 100) // « 15 % » → 0.15, 1.15, 0.85
                if (half) derived += value + 0.5
                for (minutes in found) if (minutes < 60) derived += value + minutes / 60 // « 1 h 30 » → 1.5
            }
            values = derived
        }

        /**
         * Premier nombre de l'expression qui ne vient ni de la demande ni
         * d'une conversion universelle, tel qu'il est écrit.
         */
        fun firstInvented(expression: String): String? {
            if (!isVerifiable) return null
            for (match in TOKEN.findAll(expression)) {
                val token = match.value
                if (!token.first().isDigit()) continue // nom de variable (« volume_m3 »)
                val parts = token.split(',')
                val allowed = if (parts.size == 2) {
                    // « 12,50 » (décimale) ou « max(3,4) » (deux arguments).
                    allows(parts.joinToString(".")) || (allows(parts[0]) && allows(parts[1]))
                } else allows(token)
                if (!allowed) return token
            }
            return null
        }

        private fun allows(literal: String): Boolean {
            val value = literal.toDoubleOrNull() ?: return false
            if (value == Math.rint(value) && value >= 0 && value <= SMALL_INTEGER_LIMIT) return true
            if (value > 0) {
                val power = Math.log10(value)
                if (Math.abs(power - Math.rint(power)) < 1e-9) return true
            }
            return (UNIVERSAL + values).any { Math.abs(it - value) <= 1e-9 * maxOf(1.0, Math.abs(value)) }
        }

        companion object {
            /** Conversions et constantes : temps, angles, octets, fractions, g, km/h ↔ m/s, températures, pouce, mile. */
            val UNIVERSAL = listOf(
                24.0, 30.0, 31.0, 52.0, 60.0, 90.0, 180.0, 360.0, 365.0, 366.0, 1024.0, 3600.0, 86400.0,
                0.5, 0.25, 0.75,
                9.81, 9.8, 3.6, 1.8, 32.0, 273.15, 2.54, 1.609,
            )
            const val SMALL_INTEGER_LIMIT = 12.0

            private val SPELLED_OUT = Regex(
                "\\b(treize|quatorze|quinze|seize|vingt|trente|quarante|cinquante|soixante|septante|huitante|octante|nonante|cents?|mille|millions?|milliards?|dizaines?|vingtaine|trentaine|quarantaine|cinquantaine|soixantaine|centaines?|milliers?)\\b",
                RegexOption.IGNORE_CASE,
            )
            private val GROUP_SEPARATOR = Regex("[ \u00A0\u202F]")
            private val GROUPED = Regex("\\d{1,3}(?:[ \u00A0\u202F]\\d{3})+(?:[.,]\\d+)?")
            private val PLAIN = Regex("\\d+(?:[.,]\\d+)?")
            private val TOKEN = Regex("[\\p{L}_][\\p{L}\\p{N}_]*|\\d+(?:[.,]\\d+)?")
        }
    }
}
