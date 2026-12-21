package be.cobaltfilms.alphanote.ai

import be.cobaltfilms.alphanote.domain.RecipeIngredientExtractor

import java.text.Normalizer

enum class NoteMode(val keyword: String, val label: String, val title: String) {
    MATH("math", "MATH", "Math"),
    LIST("list", "LISTE", "Liste"),
    TIMER("timer", "TIMER", "Minuteur"),
    CODE("code", "CODE", "Code"),
    PLAIN("", "TEXTE", "Texte"),
    /** Note sécurisée : jamais proposée au serveur JEV (absente de `raws`). */
    VAULT("vault", "COFFRE", "Coffre");

    companion object {
        fun fromKeyword(keyword: String?): NoteMode =
            entries.firstOrNull { it.keyword.isNotEmpty() && it.keyword == keyword?.lowercase() } ?: PLAIN

        fun fromRaw(raw: String): NoteMode? = when (raw) {
            "math" -> MATH; "list" -> LIST; "timer" -> TIMER; "code" -> CODE; "plain" -> PLAIN
            else -> null
        }

        val raws: List<String> = listOf("math", "list", "timer", "code", "plain")
    }
}

enum class RouteSource(val label: String) { JEV("JEV"), LOCAL("modèle local"), MOTS_CLES("mots-clés") }

data class ModeDecision(val mode: NoteMode, val source: RouteSource, val echec: String? = null)

/**
 * Routage de mode à la JEV : le serveur CLASSE la demande, il ne rédige rien.
 * En cas d'échec, repli franc sur les mots-clés, et la décision dit d'où elle vient.
 */
object ModeRoutingFeature {
    const val instructions = """Classe la demande de l'utilisateur dans un seul mode d'une note AlphaNote.
Réponds uniquement selon le schéma, sans rédiger. En cas de doute, plain."""

    val modeField = JEVField.Str(
        choices = NoteMode.raws,
        description = """Le mode que la demande appelle.
- math : la demande cherche un résultat chiffré — calcul, pourcentage, réduction, écart de prix, conversion d'unités ou de devises, ou une formule décrite en mots (aire, volume, mensualité, intérêts…). Exemples : « 12 * 8 », « pourcentage de réduction entre 120 et 90 », « 10 km to mi », « aire d'un cercle de rayon 3 ».
- list : la demande veut une liste, une check-list, des tâches, des courses, des ingrédients, ajouter des éléments à une liste, ou contient le lien d'une recette (ses ingrédients deviennent la liste). Exemples : « courses : tomates, pâtes, huile », « ajoute de l'huile d'olive à la liste », « https://www.marmiton.org/recettes/recette_crepes.aspx ».
- timer : la demande veut un minuteur, un compte à rebours, un chronomètre ou une alarme à une heure donnée. Exemples : « minuteur 25 minutes », « lance un chrono », « réveille-moi à 7h30 », « alarme à 14h ».
- code : la demande veut afficher la note comme du code (snippet, commande, script déjà écrit). Une demande d'écrire du code n'en est pas : AlphaNote ne rédige pas, c'est plain.
- plain : cas par défaut — une pensée, une question, du texte, une note qui ne correspond à aucun autre mode."""
    )

    val schema: JEVSchema get() = mapOf("mode" to modeField)

    suspend fun route(
        question: String, noteKeyword: String?, config: JEVConfig?, transport: JEVTransport = OkHttpJEVTransport,
        local: ((String) -> LocalModeClassifier.Decision?)? = null
    ): ModeDecision {
        val trimmed = question.trim()
        if (trimmed.isEmpty()) return ModeDecision(NoteMode.PLAIN, RouteSource.MOTS_CLES)

        var echec: String? = null
        if (config != null) {
            when (val outcome = JEVClient.decider(config, instructions, schema, listOf(trimmed), transport)) {
                is JEVOutcome.Ok -> {
                    val raw = (outcome.value.firstOrNull()?.get("mode") as? JEVValue.Str)?.value
                    val mode = raw?.let { NoteMode.fromRaw(it) }
                    if (mode != null) return ModeDecision(mode, RouteSource.JEV)
                    echec = "Le serveur n'a pas désigné de mode valide."
                }
                is JEVOutcome.Erreur -> echec = outcome.message
            }
        }
        // Sans serveur (ou s'il a échoué) : le modèle local du téléphone. Pas pour
        // un simple lien : ses chemins pleins de chiffres (dates, numéros de recette)
        // lui font répondre « math », et les mots-clés savent qu'un lien est une recette à lire.
        if (!KeywordIntentRouter.isBareLink(trimmed)) {
            local?.invoke(trimmed)?.takeIf { it.confidence >= LocalModeClassifier.MINIMUM_CONFIDENCE }?.let {
                return ModeDecision(it.mode, RouteSource.LOCAL, echec)
            }
        }
        return ModeDecision(KeywordIntentRouter.classify(trimmed, noteKeyword), RouteSource.MOTS_CLES, echec)
    }
}

/** Routage de secours par mots-clés — port de AI/KeywordIntentRouter.swift. */
object KeywordIntentRouter {
    /** ALARM : sonne à une heure donnée ; la valeur associée = secondes depuis minuit. */
    enum class TimerType { COUNTDOWN, STOPWATCH, ALARM }

    /** La demande n'est qu'un lien (sans autre mot) : une recette à lire. */
    fun isBareLink(question: String): Boolean {
        val trimmed = question.trim()
        return trimmed.isNotEmpty() && trimmed.none { it.isWhitespace() } && RecipeIngredientExtractor.firstUrl(trimmed) != null
    }

    fun classify(question: String, noteKeyword: String?): NoteMode = when {
        // Un lien = une recette à lire en liste ; avant les maths, qu'une URL
        // (chiffres, « / », « - ») déclencherait.
        RecipeIngredientExtractor.firstUrl(question) != null -> NoteMode.LIST
        isTimerRequest(question, noteKeyword) -> NoteMode.TIMER
        isMathRequest(question, noteKeyword) -> NoteMode.MATH
        isListRequest(question, noteKeyword) -> NoteMode.LIST
        else -> NoteMode.PLAIN
    }

    fun isMathRequest(question: String, noteKeyword: String?): Boolean {
        if (noteKeyword.orEmpty().lowercase() == "math") return true
        val query = normalized(question)
        // Mots entiers : « Mathilde » n'est pas un calcul.
        if (MATH_MARKERS.containsMatchIn(query)) return true
        // « 3 x 12 », « 3 × 12 » : x entre deux nombres multiplie.
        if (Regex("\\d+\\s*[+\\-*/^x×÷]\\s*\\d+").containsMatchIn(query)) return true
        if (Regex("\\d+\\s*[a-zA-Z°\"'²³]+\\s*(?:to|in|en)\\s*[a-zA-Z°\"'²³]+").containsMatchIn(query)) return true
        return false
    }

    fun isListRequest(question: String, noteKeyword: String?): Boolean {
        if (noteKeyword.orEmpty().lowercase() == "list") return true
        val query = normalized(question)
        // Mots entiers : « journaliste », « moustaches » ne sont pas des listes.
        if (LIST_MARKERS.containsMatchIn(query)) return true
        return question.split(",").map { it.trim() }.count { it.isNotEmpty() } >= 3
    }

    /** Mots d'appel, en mots entiers (texte sans accents ni majuscules). Mêmes listes que KeywordIntentRouter.swift. */
    val MATH_MARKERS = Regex("""(?<![\p{L}])(?:maths?|calcul|calcule|calculer|calcules|combien|pourcentages?|reductions?|equations?|convertis|convertir|conversions?)(?![\p{L}])""")
    val LIST_MARKERS = Regex("""(?<![\p{L}])(?:todo|to-do|checklists?|check-list|listes?|courses|ingredients|taches)(?![\p{L}])""")
    val TIMER_MARKERS = Regex("""(?<![\p{L}])(?:timers?|minuteurs?|chrono|chronometre|countdown|stopwatch|alarmes?|alarm|reveil|reveille|reveiller|wake)(?![\p{L}])""")

    /** Un mot de minuteur ou d'alarme ([TIMER_MARKERS]), accents et casse ignorés : « dans 10 minutes lance le minuteur » n'est pas un rappel. */
    fun hasTimerMarker(text: String): Boolean = TIMER_MARKERS.containsMatchIn(normalized(text.replace('’', '\'')))

    fun isTimerRequest(question: String, noteKeyword: String?): Boolean {
        if (noteKeyword.orEmpty().lowercase() == "timer") return true
        val query = normalized(question)
        // Mots entiers : « chronologie », « réveillon » ne sont pas des minuteurs.
        if (TIMER_MARKERS.containsMatchIn(query)) return true
        // « à 7h30 », « vers 14:15 », « at 7 pm » : une heure, donc une alarme.
        if (Regex("\\b(a|vers|pour|at)\\s+(\\d{1,2}\\s*(h|:)\\s*\\d{0,2}\\b|\\d{1,2}\\s*(am|pm)\\b)").containsMatchIn(query)) return true
        // Pluriels compris : « dans 20 minutes » était lu « 20 m in utes ».
        val patterns = listOf(Regex("\\d+\\s*(mins?|minutes?|mn)\\b"), Regex("\\d+\\s*(secs?|secondes?|seconds?)\\b"), Regex("\\d+\\s*(h|heure|hour)s?\\b"))
        return patterns.any { it.containsMatchIn(query) }
    }

    /**
     * Minuteur, chrono ou alarme demandés. null quand la demande donne une
     * durée ou une heure qu'on ne sait pas lire ou qui n'existe pas (« 3
     * jours », « 25h », « 7h60 ») : rien n'est créé au hasard. Sans nombre, un
     * minuteur dure 10 min ; une alarme sans heure est à 7h, et [armsAlarm]
     * dit alors de ne pas l'armer. Mêmes règles que KeywordIntentRouter.swift,
     * mêmes cas : docs/vectors/timer-requests.json.
     */
    fun parseTimerRequest(question: String): Pair<TimerType, Int>? {
        val query = normalized(question)
        if (query.contains("stopwatch") || query.contains("chrono")) return TimerType.STOPWATCH to 10 * 60
        if (isAlarmRequest(query)) {
            return when (val reading = clockReading(query)) {
                is ClockReading.Time -> TimerType.ALARM to reading.seconds
                ClockReading.Invalid -> null
                ClockReading.Absent -> TimerType.ALARM to 7 * 3600
            }
        }
        return countdownSeconds(query)?.let { TimerType.COUNTDOWN to it }
    }

    /**
     * Une alarme demandée est armée tout de suite, sauf quand la demande ne
     * dit pas d'heure (« mets une alarme ») : elle attend qu'on la règle.
     */
    fun armsAlarm(question: String): Boolean = clockReading(normalized(question)) != ClockReading.Absent

    /** Ce que dit la barre quand [parseTimerRequest] ne rend rien. */
    fun unreadableTimerMessage(question: String): String =
        if (isAlarmRequest(normalized(question))) "Heure de l'alarme non reconnue (par exemple « 7h30 ») — rien n'est armé."
        else "Durée non reconnue (par exemple « 1h30 », « 90 s ») — note inchangée."

    /**
     * Une heure de la journée plutôt qu'une durée : « réveille-moi à 7h »,
     * « alarme 6:45 », « sonne à 18h ». « alarme dans 10 minutes » reste un
     * minuteur, comme « minuteur pour 2h ». Port de KeywordIntentRouter.swift.
     */
    private fun isAlarmRequest(query: String): Boolean {
        if (query.contains("dans ") || query.contains("pendant ")) return false
        // « wake me in 20 minutes », « wake me in an hour » : une durée, comme « dans ».
        if (IN_DURATION.containsMatchIn(query)) return false
        if (listOf("alarme", "alarm", "reveil", "wake").any { query.contains(it) }) return true
        val durationWords = listOf("minuteur", "timer", "countdown", "compte a rebours", "decompte", "minuterie")
        if (durationWords.any { query.contains(it) }) return false
        return Regex("\\b(a|vers|pour|at)\\s+(\\d{1,2}\\s*(h|:)|\\d{1,2}\\s*(am|pm)\\b|midi\\b|minuit\\b)").containsMatchIn(query)
    }

    /** Heure lue dans la demande, en secondes depuis minuit. */
    fun alarmTime(question: String): Int? = (clockReading(normalized(question)) as? ClockReading.Time)?.seconds

    // ---- Durée ----

    private const val HOUR_UNIT = "(?:heures?|hours?|hrs?|h)"
    private const val MINUTE_UNIT = "(?:minutes?|mins?|mn|m)"
    private const val SECOND_UNIT = "(?:secondes?|seconds?|secs?|s)"
    /** Nombre sans unité après une unité (« 1h30 », « 2 min 30 ») : la sous-unité. */
    private const val SUB_UNIT = "(?:\\s*(\\d{1,2})(?!\\d|\\s*:|\\s*(?:$HOUR_UNIT|$MINUTE_UNIT|$SECOND_UNIT)(?![a-z])))?"
    private val HOURS = Regex("(?<![\\d.,])(\\d+)\\s*$HOUR_UNIT(?![a-z])$SUB_UNIT")
    private val MINUTES = Regex("(?<![\\d.,])(\\d+)\\s*$MINUTE_UNIT(?![a-z])$SUB_UNIT")
    private val SECONDS = Regex("(?<![\\d.,])(\\d+)\\s*$SECOND_UNIT(?![a-z])")
    private val HALF_HOUR = Regex("\\b(?:une\\s+)?demi[- ]?heure\\b|\\bhalf\\s+an\\s+hour\\b")
    private val THREE_QUARTERS = Regex("\\btrois\\s+quarts?\\s+d['’]?\\s*heure\\b|\\bthree\\s+quarters?\\s+(?:of\\s+)?an?\\s+hour\\b")
    private val QUARTER = Regex("\\bquart\\s+d['’]?\\s*heure\\b|\\bquarter\\s+(?:of\\s+)?an?\\s+hour\\b")
    private val ONE_HOUR = Regex("\\b(?:une|an|one)\\s+(?:heure|hour)\\b")
    private val AND_HALF = Regex("\\bet\\s+demie?\\b|\\band\\s+a\\s+half\\b")
    private val ONE_MINUTE = Regex("\\b(?:une|one|a)\\s+minute\\b")
    private val DIGITS = Regex("\\d+")
    private val BARE_NUMBER = Regex("(?<![\\d.,])(\\d+)(?![\\d.,])(?!\\s*\\p{L})")

    /**
     * Durée lue dans la demande, en secondes. Sans nombre : 10 min ; un
     * nombre seul : des minutes (« minuteur 25 »). null quand des nombres sont
     * là sans unité connue (« 3 jours », « 1,5 h »), pour une durée nulle ou
     * démesurée (au-delà d'un Int).
     */
    private fun countdownSeconds(query: String): Int? {
        fun number(text: String?): Long? = text?.toIntOrNull()?.toLong()
        var total = 0L
        var hasHours = false
        var hasMinutes = false
        var hasSeconds = false
        HOURS.find(query)?.let { match ->
            val hours = number(match.groups[1]?.value) ?: return null
            total += hours * 3600
            number(match.groups[2]?.value)?.takeIf { it < 60 }?.let { total += it * 60 }
            hasHours = true
        }
        MINUTES.find(query)?.let { match ->
            val minutes = number(match.groups[1]?.value) ?: return null
            total += minutes * 60
            number(match.groups[2]?.value)?.takeIf { it < 60 }?.let { total += it }
            hasMinutes = true
        }
        SECONDS.find(query)?.let { match ->
            total += number(match.groups[1]?.value) ?: return null
            hasSeconds = true
        }
        // En toutes lettres : « une demi-heure », « un quart d'heure », « une heure et demie ».
        var words = when {
            HALF_HOUR.containsMatchIn(query) -> 1800L
            THREE_QUARTERS.containsMatchIn(query) -> 2700L
            QUARTER.containsMatchIn(query) -> 900L
            !hasHours && ONE_HOUR.containsMatchIn(query) -> 3600L
            else -> 0L
        }
        if (AND_HALF.containsMatchIn(query) && (hasHours || words == 3600L)) words += 1800
        if (!hasMinutes && ONE_MINUTE.containsMatchIn(query)) words += 60
        total += words

        if (!hasHours && !hasMinutes && !hasSeconds && words == 0L) {
            val numbers = DIGITS.findAll(query).count()
            if (numbers == 0) return 10 * 60
            // Un nombre seul, sans mot collé derrière : des minutes.
            val match = if (numbers == 1) BARE_NUMBER.find(query) else null
            total = (number(match?.groups?.get(1)?.value) ?: return null) * 60
        }
        if (total <= 0 || total > Int.MAX_VALUE) return null
        return total.toInt()
    }

    // ---- Heure ----

    private sealed class ClockReading {
        data class Time(val seconds: Int) : ClockReading()
        /** Une heure est écrite mais n'existe pas (« 25h », « 7h60 », « 13 pm »). */
        object Invalid : ClockReading()
        object Absent : ClockReading()
    }

    /** « in 20 minutes », « in an hour », « in half an hour », « in a quarter of an hour ». */
    private val IN_DURATION = Regex("\\bin\\s+(?:\\d|(?:an?|one|half\\s+an|a\\s+quarter\\s+(?:of\\s+)?an?|three\\s+quarters?\\s+(?:of\\s+)?an?)\\s+(?:hours?|minutes?)\\b)")
    /** « midi » seul, pas celui de « après-midi » (« à 3h de l'après-midi » = 15:00). */
    private val NOON = Regex("(?<!apres-)(?<!apres )\\bmidi\\b")
    private val MIDNIGHT = Regex("\\bminuit\\b")
    private val EVENING = Regex("\\bdu soir\\b|apres[- ]?midi|\\d\\s*pm\\b|\\bpm\\b")
    private val MORNING = Regex("\\d\\s*am\\b")
    private val CLOCK_HOUR = Regex("(?<!\\d)(\\d{1,2})\\s*(?:heures?|h(?![a-z])|:)\\s*(\\d{1,2})?(?!\\d)")
    private val AM_PM = Regex("(?<![\\d:])(\\d{1,2})\\s*(am|pm)\\b")
    /** « réveille-moi à 7 » : une heure sans « h » après « à », « vers », « at ». */
    private val BARE_HOUR = Regex("\\b(?:a|vers|at)\\s+(\\d{1,2})(?![\\d:])(?!\\s*(?:$HOUR_UNIT|$MINUTE_UNIT|$SECOND_UNIT|jours?)(?![a-z]))")
    private val CLOCK_LIKE = Regex("\\d\\s*(?:heures?|h(?![a-z]))|\\d\\s*:\\s*\\d|\\d\\s*(?:am|pm)\\b")

    /**
     * Heure de la demande, en secondes depuis minuit : « 7h30 », « 7 heures
     * 30 », « 18:15 », « 7 pm », « 12:15 am », « midi », « à 7 ».
     */
    private fun clockReading(query: String): ClockReading {
        if (NOON.containsMatchIn(query)) return ClockReading.Time(12 * 3600)
        if (MIDNIGHT.containsMatchIn(query)) return ClockReading.Time(0)
        val evening = EVENING.containsMatchIn(query)
        val morning = MORNING.containsMatchIn(query)
        fun reading(hour: Int, minute: Int): ClockReading {
            if (hour >= 24 || minute >= 60) return ClockReading.Invalid
            var value = hour
            if (morning && value == 12) value = 0
            if (evening && value < 12) value += 12
            return ClockReading.Time(value * 3600 + minute * 60)
        }
        CLOCK_HOUR.find(query)?.let { match ->
            match.groups[1]?.value?.toIntOrNull()?.let { hour -> return reading(hour, match.groups[2]?.value?.toIntOrNull() ?: 0) }
        }
        AM_PM.find(query)?.let { match ->
            match.groups[1]?.value?.toIntOrNull()?.let { hour -> return if (hour in 1..12) reading(hour, 0) else ClockReading.Invalid }
        }
        BARE_HOUR.find(query)?.let { match ->
            match.groups[1]?.value?.toIntOrNull()?.let { hour -> return reading(hour, 0) }
        }
        return if (CLOCK_LIKE.containsMatchIn(query)) ClockReading.Invalid else ClockReading.Absent
    }

    fun normalized(text: String): String =
        Normalizer.normalize(text.lowercase(), Normalizer.Form.NFD).replace(Regex("\\p{Mn}+"), "")
}
