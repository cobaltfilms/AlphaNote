package be.cobaltfilms.alphanote.domain

import java.time.LocalDate
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * Demande de rappel daté tapée ou dictée dans la barre de demande :
 * « rappelle-moi d'appeler le dentiste demain à 9h », « rappel le 24 décembre
 * à 18h : acheter du pain ». Lecture déterministe, sans IA : un jour (demain,
 * après-demain, un jour de la semaine, « le 24 décembre », « le 24/12 »,
 * « dans 3 jours »), une heure, et le texte de la tâche. Le résultat devient
 * une ligne de rappel ordinaire ([Reminders]), programmée comme les autres.
 *
 * Seuls le jour le plus proche de l'heure et les mots « soir », « matin »
 * liés à ce jour ou à cette heure comptent : « rappel lundi à 9h : préparer
 * le dîner de ce soir » se lit lundi à 9h. Une alarme sans jour (« mets une
 * alarme à 7h ») n'est pas un rappel : elle reste une alarme ordinaire.
 *
 * « dans 20 minutes sortir le linge », « rappelle-moi dans 1h30 d'appeler
 * Marc » : un rappel à l'heure dite, avec les mots (lot B).
 *
 * Quand l'heure manque ou n'est pas sûre (décision 8 du 21 décembre 2026),
 * l'app demande au lieu de deviner : « rappel demain : … », « … ce soir »,
 * « rappelle-moi d'appeler Marc » proposent quelques heures et « Autre
 * heure… » ; « lundi » dit un lundi propose aujourd'hui ou dans une semaine.
 *
 * Port de Reminders/ReminderRequest.swift, mêmes cas : docs/vectors/reminder-requests.json.
 */
sealed class ReminderRequest {
    /**
     * Date et heure locales du rappel ; [text] : la tâche (vide si la demande
     * n'en dit pas). [repeating] : rappel répété (21 décembre 2026), [at] est
     * alors la première occurrence, l'ancre de la ligne.
     */
    data class Reminder(val at: LocalDateTime, val text: String, val repeating: ReminderRepeat? = null) : ReminderRequest()

    /**
     * « réveille-moi tous les jours à 7h », « mets une alarme chaque lundi à 7h » :
     * une vraie alarme répétée, dans une note minuteur. [clock] : secondes depuis
     * minuit ; [days] : jours ISO (les sept pour « chaque jour »).
     */
    data class Alarm(val clock: Int, val days: Set<Int>) : ReminderRequest()

    /** L'heure manque ou n'est pas sûre : rien n'est écrit avant le choix. */
    data class Ask(val question: ReminderQuestion) : ReminderRequest()

    /** Demande de rappel daté qu'on ne sait pas lire : rien n'est écrit, la raison est dite. */
    data class Unreadable(val reason: String) : ReminderRequest()

    companion object {
        /** Décision 8 : sonnerie, vibration et notification. */
        val DEFAULT_KINDS = setOf(ReminderKind.NOTIFICATION, ReminderKind.SONNERIE, ReminderKind.VIBRATION)

        enum class PartOfDay { MORNING, AFTERNOON, EVENING, NIGHT }

        /** Heures proposées quand la demande n'en dit pas, selon le moment du jour dit. */
        fun defaultHours(part: PartOfDay?): List<Int> = when (part) {
            PartOfDay.MORNING -> listOf(8, 9, 10)
            PartOfDay.AFTERNOON -> listOf(14, 15, 16)
            PartOfDay.EVENING -> listOf(18, 19, 20)
            PartOfDay.NIGHT -> listOf(21, 22, 23)
            null -> listOf(9, 12, 18)
        }

        private const val BEFORE = """(?<![\p{L}\d])"""
        private const val AFTER = """(?![\p{L}])"""

        private const val DURATION_NUMBER = """(\d+|une?|deux|trois|quatre|cinq|six|sept|huit|neuf|dix|onze|douze|quinze|vingt|trente|quarante-cinq|quarante|cinquante)"""
        /**
         * « dans 20 minutes », « dans 1h30 », « dans 2 heures et demie »,
         * « dans une demi-heure », « dans un quart d'heure », « in 20 minutes ».
         */
        private val IN_DURATION = rx(BEFORE + """(?:dans|in)\s+(?:""" + DURATION_NUMBER +
            """\s*(?:heures?|h)(?:\s*(?:et\s+)?(\d{1,2})(?:\s*(?:minutes?|min|mn))?|\s+et\s+(demie))?|""" +
            DURATION_NUMBER + """\s*(?:minutes?|min|mn)|(une\s+demi[- ]heure)|(un\s+quart\s+d'heure))""" + AFTER)
        /** Les mots d'un minuteur : « dans 10 minutes lance le minuteur » n'est pas un rappel. */
        private val COUNTDOWN = rx(BEFORE + """(?:dans|pendant)\s+(?:\d+|une?|deux|trois|quatre|cinq|dix|quinze|vingt|trente)\s*(?:minutes?|min|mn|heures?|h|secondes?|sec|s)""" + AFTER)
        /**
         * Verbe et déterminant qui vont avec le mot (« mets une alarme »,
         * « règle le réveil », « programme-moi un rappel ») : retirés avec lui,
         * ce n'est pas la tâche.
         */
        private const val LEAD = """(?:(?:mets|met|mettre|ajoute|ajouter|cr[ée]e|cr[ée]er|programme|programmer|r[èe]gle|r[ée]gler|lance|lancer|active|activer)(?:[- ]?moi)?\s+)?(?:(?:un|une|le|la|mon|ma)\s+|l')?"""
        /** Ce qui annonce un rappel (retiré du texte de la tâche). */
        private val REMINDER_MARKER = rx(BEFORE + "(?:" + LEAD + "rappels?" +
            """|rappelle[- ]?(?:moi|nous)|fais[- ]moi\s+penser\s+(?:à|a)|n'oublie\s+pas|remind\s+me""" +
            ")" + AFTER)
        /** Ce qui annonce une alarme : avec un jour, un rappel daté ; sans jour, une alarme ordinaire (pas un rappel). */
        private val ALARM_MARKER = rx(BEFORE + "(?:" + LEAD + """(?:alarmes?|alarm|r[ée]veils?)|r[ée]veille[- ]?moi""" + ")" + AFTER)
        private const val MONTH_NAMES = """janvier|janv|f[ée]vrier|f[ée]vr|f[ée]v|mars|avril|avr|mai|juin|juillet|juil|ao[uû]t|septembre|sept|octobre|oct|novembre|nov|d[ée]cembre|d[ée]c"""
        /**
         * Ce qui revient : « tous les lundis », « chaque lundi », « toutes les
         * 2 heures », « tous les deux jours », « chaque 24 décembre », « les
         * lundis », « rappel quotidien », « every day ».
         */
        private val REPEATING = rx(BEFORE + "(?:" +
            """(?:tous\s+les|toutes\s+les|chaque)\s+(?:(?:\d+|deux|trois|quatre|cinq|six|sept|huit|neuf|dix|quinze)\s+)?(?:jours?|nuits?|semaines?|mois|matins?|matin[ée]es?|soirs?|soir[ée]es?|lundis?|mardis?|mercredis?|jeudis?|vendredis?|samedis?|dimanches?|week[- ]?ends?|ans?|ann[ée]es?|heures?|minutes?)""" +
            """|(?:tous\s+les|chaque)\s+\d{1,2}(?:er)?(?:\s+(?:du\s+mois|""" + MONTH_NAMES + """)|/\d{1,2})""" +
            """|les\s+(?:lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche)s""" +
            """|(?:rappels?|alarmes?|r[ée]veils?)\s+(?:quotidien(?:ne)?s?|journali(?:er|[eè]re)s?|hebdomadaires?|hebdo|mensuel(?:le)?s?|annuel(?:le)?s?)""" +
            """|every\s+(?:(?:\d+|other)\s+)?(?:days?|nights?|weeks?|months?|years?|mornings?|evenings?|hours?|minutes?|mondays?|tuesdays?|wednesdays?|thursdays?|fridays?|saturdays?|sundays?)""" +
            ")" + AFTER)
        /** « jusqu'au 31 décembre », « jusqu'au 31/12/2027 » : la fin d'une répétition. */
        private val UNTIL = rx(BEFORE + """jusqu'(?:au|à|a)\s+(?:le\s+)?(?:(\d{1,2})(?:er)?\s+(""" + MONTH_NAMES + """)\.?(?:\s+(\d{4}))?|(\d{1,2})/(\d{1,2})(?:/(\d{4}|\d{2}))?)(?![\p{L}\d])""")
        /** « every day at 7 » : une heure sans « h » après « à », « at », « vers » (pas « à 5 minutes »). Elle dit seulement qu'il y a une échéance. */
        private val BARE_HOUR = rx(BEFORE + """(?:à|a|at|vers)\s+\d{1,2}(?![\d:/])(?!\s*(?:heures?|hours?|hrs?|h|minutes?|mins?|mn|m|secondes?|seconds?|secs?|s|jours?|days?)(?![\p{L}]))""")
        /** Le nom que complète une répétition : « le planning de » (chaque semaine). */
        private val NOUN_COMPLEMENT = rx("""([\p{L}]+(?:-[\p{L}]+)*)\s+(?:(?:de|du|des)\s+|d')$""")
        /** Les mots du temps : « la fin de chaque mois », « le matin de chaque lundi » disent quand, pas quoi. */
        private val TIME_WORD = rx("""^(?:matin(?:[ée]e)?s?|soir(?:[ée]e)?s?|midi|minuit|nuits?|jours?|journ[ée]es?|semaines?|mois|ans?|ann[ée]es?|heures?|minutes?|d[ée]but|fin|milieu|lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche|week[- ]?ends?|apr[eè]s[- ]midi)$""")
        private val UNKNOWN_DAY = rx(BEFORE + """(?:(?:la\s+)?semaine\s+prochaine|(?:le\s+)?mois\s+prochain|(?:ce\s+)?week[- ]?end|l'ann[ée]e\s+prochaine|(?:en\s+)?fin\s+de\s+(?:semaine|mois))""" + AFTER)

        /** « soir », « matin », « après-midi » dits avec un jour (« demain soir », « le 24 au soir ») ou une heure (« 8h du soir »). */
        private const val PART_OF_DAY = """(?:(?:du|le|au|en)\s+|de\s+l'|dans\s+la\s+|dans\s+l')?(?:matin(?:[ée]e)?|soir(?:[ée]e)?|apr[eè]s[- ]midi|nuit)(?![\p{L}])"""
        private const val DAY_SUFFIX = """(?:\s+""" + PART_OF_DAY + ")?"

        private val NAMED_DATE = rx(BEFORE + """(?:le\s+)?(\d{1,2})(?:er)?\s+(""" + MONTH_NAMES + """)\.?(?:\s+(\d{4}))?""" + """(?![\p{L}\d])""" + DAY_SUFFIX)
        private val NUMERIC_DATE = rx(BEFORE + """(?:le\s+)?(\d{1,2})/(\d{1,2})(?:/(\d{4}|\d{2}))?(?!\d)""" + DAY_SUFFIX)
        private val AFTER_TOMORROW = rx(BEFORE + """apr[eè]s[- ]demain""" + AFTER + DAY_SUFFIX)
        private val TOMORROW = rx(BEFORE + "demain" + AFTER + DAY_SUFFIX)
        private val TODAY = rx(BEFORE + """(?:aujourd'hui|aujourd hui|ce\s+soir|ce\s+matin|cet\s+apr[eè]s[- ]midi|cette\s+nuit)""" + AFTER)
        private val IN_DAYS = rx(BEFORE + """dans\s+(\d+|une?|deux|trois|quatre|cinq|six|sept|huit|neuf|dix)\s+jours?""" + AFTER + DAY_SUFFIX)
        private val WEEKDAY = rx(BEFORE + """(?:(ce|le)\s+)?(lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche)(\s+prochain)?""" + AFTER + DAY_SUFFIX)
        private val DAY_OF_MONTH = rx(BEFORE + """le\s+(\d{1,2})(?:er)?(?!\d)(?!\s*(?:h(?![\p{L}])|heures?(?![\p{L}])|:|/))""" + DAY_SUFFIX)

        /** Les minutes (et l'espace qui les précède) sont prises ensemble : sinon « 7h du soir » perdait son « du soir ». */
        private val CLOCK = rx("""(?<![\p{L}\d/])(?:(?:à|a|vers|pour|de|at)\s+)?(\d{1,2})\s*(?:heures?(?![\p{L}])|h(?![\p{L}])|:(?=\d))(?:\s*(\d{1,2}))?(?!\d)(?:\s+""" + PART_OF_DAY + """|\s*pm(?![\p{L}]))?""")
        /** Pas le « midi » d'« après-midi ». */
        /** Pas le « midi » d'« après-midi » ni d'« après midi ». */
        private val NOON_MIDNIGHT = rx("""(?<![\p{L}\d-])(?<!apr[eè]s\s)(?:(?:à|a|vers|pour)\s+)?(midi|minuit)""" + AFTER)
        /** Cherché seulement dans le jour et l'heure reconnus, jamais dans toute la phrase. */
        private val EVENING = rx(BEFORE + """(?:soir(?:[ée]e)?|apr[eè]s[- ]midi|pm)""" + AFTER)

        private val LEADING_LINK = rx("""^(?:(?:de|que|pour|à|a)(?![\p{L}])|d'|qu')\s*""")
        private val TRAILING_LINK = rx("""\s+(?:à|a|de|pour|le|la|vers)$""")
        /** Formules de demande autour de la tâche : « peux-tu (me) … », « … stp ». */
        private val OPENER = rx("""^(?:peux[- ]tu|pourrais[- ]tu|pouvez[- ]vous|pourriez[- ]vous|tu\s+peux|vous\s+pouvez|je\s+veux|je\s+voudrais|j'aimerais|stp|svp|s'il\s+(?:te|vous)\s+pla[iî]t)(?:\s+(?:me|m'|nous))?(?![\p{L}])\s*""")
        private val POLITENESS = rx("""\s+(?:stp|svp|s'il\s+(?:te|vous)\s+pla[iî]t)$""")
        private const val EDGES = ":;,.!?-–—"

        private val DESCRIBE = DateTimeFormatter.ofPattern("EEEE d MMMM 'à' HH:mm", Locale.FRENCH)

        /**
         * null quand la demande n'est pas un rappel daté (minuteur, alarme sans
         * jour, « dans 10 minutes »…). [requireMarker] : sans « rappel »
         * ou « rappelle-moi » explicite, rien n'est reconnu (demande classée texte).
         */
        fun parse(
            question: String, now: LocalDateTime = LocalDateTime.now(), requireMarker: Boolean = false,
            zone: java.time.ZoneId = java.time.ZoneId.systemDefault()
        ): ReminderRequest? {
            var text = question.replace('’', '\'').replace('\u00A0', ' ').replace('\u202F', ' ')
            // « jusqu'au 31 décembre » : la fin d'une répétition, lue à part et
            // effacée (sinon « 31 décembre » serait pris pour le jour du rappel).
            var until: DayKind? = null
            if (REPEATING.containsMatchIn(text)) UNTIL.find(text)?.let { match ->
                val g = match.groupValues
                val day = g[1].toIntOrNull() ?: g[4].toIntOrNull() ?: 0
                val month = monthNumber(g[2].ifEmpty { "-" }).takeIf { g[2].isNotEmpty() } ?: g[5].toIntOrNull() ?: 0
                var year = g[3].toIntOrNull() ?: g[6].toIntOrNull()
                if (year != null && year < 100) year += 2000
                until = DayKind.Date(day, month, year)
                text = blank(text, match.range)
            }
            val reminderMarkers = REMINDER_MARKER.findAll(text).toList()
            // Le premier mot d'appel dit ce qu'est la demande ; un autre plus loin
            // fait partie de la tâche (« rappel samedi à 10h : acheter un réveil »).
            val marker = (reminderMarkers + ALARM_MARKER.findAll(text)).minByOrNull { it.range.first }
            val asksReminder = marker != null && reminderMarkers.any { it.range == marker.range }
            // « dans 20 minutes sortir le linge », « rappelle-moi dans 1h30 d'appeler Marc ».
            durationReminder(text, marker, asksReminder, until, now, zone)?.let { return it }
            // « dans 10 minutes », « pendant 2 h » : une durée, donc un minuteur.
            if (COUNTDOWN.containsMatchIn(text)) return null
            if (requireMarker && marker == null) return null
            val clock = clockTime(text)
            val day = dayExpression(text, clock?.range)
            // « soir » ne compte que dit avec l'heure (« 8h du soir ») ou le jour
            // (« demain soir », « ce soir ») : pas quand il est dans la tâche.
            val time = clock?.resolved(dayIsEvening = day?.evening == true)

            // Un rappel qui revient (« tous les jours », « chaque lundi », « every
            // day at 7 ») : un rappel répété (21 décembre 2026), ou une alarme
            // répétée. Seuls les mots de l'échéance comptent : une répétition qui
            // appartient à la tâche reste du texte.
            val bareHour = BARE_HOUR.find(text)
            if (marker != null || time != null || day != null || bareHour != null) {
                scheduleRepetition(text, listOfNotNull(marker?.range, day?.range, time?.range, bareHour?.range))?.let {
                    return repeatingRequest(text, it.range, marker, asksReminder, clock, day, bareHour, until, now)
                }
            }
            if (day == null && (marker != null || time != null)) {
                UNKNOWN_DAY.find(text)?.let {
                    return Unreadable("Je ne sais pas lire « ${it.value} » : indique un jour (demain, lundi, le 24 décembre).")
                }
            }

            val removed = listOfNotNull(marker?.range, day?.range, time?.range)
            val task = taskText(text, removed)

            if (day == null) {
                // Pas de jour : un rappel seulement s'il est demandé comme tel
                // (« rappel », « rappelle-moi »), avec une heure et une tâche
                // (« rappelle-moi d'arroser à 18h »). Une alarme sans jour reste
                // une alarme ordinaire, armée comme avant (« mets une alarme à
                // 7h », « réveille-moi à 7h pour le train »).
                // Sans heure non plus, l'app demande (« rappelle-moi d'appeler Marc »).
                if (!asksReminder || task.isEmpty()) return null
                if (time == null) {
                    val options = defaultHours(null).map { nextOccurrence(ClockTime(it, 0, IntRange.EMPTY), now) }.sorted()
                    return Ask(ReminderQuestion(task, ReminderQuestion.Kind.TIME, options, options.first()))
                }
                return Reminder(nextOccurrence(time, now), task)
            }
            // Décision 8 : un jour sans heure, « demain matin », « ce soir » : l'app demande.
            if (time == null) return askTime(day, text, task, now)
            // « ce soir à minuit », « demain soir à minuit » : le minuit qui
            // termine cette soirée, donc au début du jour suivant.
            val endOfEvening = day.evening && time.fixed && time.hour == 0
            // « lundi » dit un lundi, l'heure pas encore passée : aujourd'hui ou
            // dans une semaine ? L'app demande (décision 8).
            val kind = day.kind
            if (kind is DayKind.Weekday && !kind.next && !kind.thisOne && kind.iso == now.dayOfWeek.value) {
                val today = resolve(DayKind.Relative(0, false), time, now, endOfEvening)
                val nextWeek = resolve(DayKind.Relative(7, false), time, now, endOfEvening)
                // Le jour dit, pas l'heure qui sonne : « lundi soir à minuit » sonne mardi à 00:00.
                if (today != null && nextWeek != null) {
                    val said = now.toLocalDate().atStartOfDay()
                    return Ask(ReminderQuestion(task, ReminderQuestion.Kind.DAY, listOf(today, nextWeek), null, listOf(said, said.plusDays(7))))
                }
            }
            return resolve(day.kind, time, now, endOfEvening)?.let { at -> Reminder(at, task) } ?: Unreadable(failure(day.kind, time, now))
        }

        /** « lundi 21 décembre à 09:00 », pour dire ce qui a été programmé. */
        fun describe(at: LocalDateTime): String = at.format(DESCRIBE)

        // ---- Demander l'heure (décision 8) ----

        /**
         * Le jour est dit, pas l'heure : les heures du moment dit (« matin »,
         * « soir ») ou 9 h, 12 h, 18 h, encore à venir ; « lundi » dit un lundi :
         * celles d'aujourd'hui puis celles de lundi prochain.
         */
        private fun askTime(day: DayMatch, text: String, task: String, now: LocalDateTime): ReminderRequest {
            val hours = defaultHours(partOfDay(text.substring(day.range)))
            val endOfDay = ClockTime(23, 59, IntRange.EMPTY)
            val start = resolve(day.kind, endOfDay, now)?.toLocalDate() ?: return Unreadable(failure(day.kind, endOfDay, now))
            val days = mutableListOf(start)
            val kind = day.kind
            if (kind is DayKind.Weekday && !kind.next && !kind.thisOne && start == now.toLocalDate()) days += start.plusDays(7)
            val options = mutableListOf<LocalDateTime>()
            for (d in days) for (hour in hours) d.atTime(hour, 0).takeIf { it.isAfter(now) }?.let { options += it }
            // Toutes passées : les prochaines heures pleines du moment dit (avant
            // midi pour « matin », 18 h pour « après-midi », minuit sinon). « ce
            // matin » à 11 h, « ce soir » à 23 h 30 : rien à proposer, c'est dit.
            if (options.isEmpty()) {
                val part = partOfDay(text.substring(day.range))
                val end = when (part) { PartOfDay.MORNING -> 12; PartOfDay.AFTERNOON -> 18; else -> 24 }
                var hour = now.hour + 1
                while (options.size < 3 && hour < end) {
                    start.atTime(hour, 0).takeIf { it.isAfter(now) }?.let { options += it }
                    hour++
                }
            }
            val first = options.firstOrNull() ?: return Unreadable("Ce moment est déjà passé aujourd'hui : indique une heure, rien n'est programmé.")
            return Ask(ReminderQuestion(task, ReminderQuestion.Kind.TIME, options, first))
        }

        private fun partOfDay(words: String): PartOfDay? = when {
            rx("matin").containsMatchIn(words) -> PartOfDay.MORNING
            rx("""apr[eè]s[- ]midi""").containsMatchIn(words) -> PartOfDay.AFTERNOON
            rx("soir").containsMatchIn(words) -> PartOfDay.EVENING
            rx("nuit").containsMatchIn(words) -> PartOfDay.NIGHT
            else -> null
        }

        // ---- « dans 20 minutes … » ----

        /**
         * Un rappel à maintenant + la durée, avec les mots : la durée en tête de
         * phrase (« dans 20 minutes sortir le linge ») ou après « rappelle-moi ».
         * null sinon (« dans 10 minutes » seul, « minuteur dans 10 minutes »,
         * « réveille-moi dans 20 minutes » restent des minuteurs). Arrondi à la
         * minute suivante : la ligne de rappel n'a pas de secondes, et un rappel
         * ne sonne jamais avant l'heure dite.
         */
        private fun durationReminder(
            text: String, marker: MatchResult?, asksReminder: Boolean, until: DayKind?, now: LocalDateTime, zone: java.time.ZoneId
        ): ReminderRequest? {
            val match = IN_DURATION.find(text) ?: return null
            val seconds = durationSeconds(match) ?: return null
            val leading = text.substring(0, match.range.first).isBlank()
            if (!(asksReminder || (leading && marker == null))) return null
            // Une heure ou un jour en plus (« dans 2 heures demain ») : pas cette forme.
            val rest = StringBuilder(text).replace(match.range.first, match.range.last + 1, " ".repeat(match.value.length)).toString()
            if (clockTime(rest) != null || dayExpression(rest, null) != null) return null
            val removed = mutableListOf<IntRange>().apply { marker?.let { add(it.range) }; add(match.range) }
            var rule: RepeatMatch? = null
            scheduleRepetition(text, removed)?.let { repetition ->
                when (val found = interpretRepetition(text, repetition.range)) {
                    is Found.Ok -> { rule = found.match; removed += found.match.range }
                    is Found.Refused -> return Unreadable(found.message)
                    else -> Unit
                }
            }
            val task = taskText(text, removed)
            if (task.isEmpty() || be.cobaltfilms.alphanote.ai.KeywordIntentRouter.hasTimerMarker(task)) return null
            if (seconds > MAX_DURATION_SECONDS) {
                return Unreadable("Un rappel à plus de 366 jours n'est pas pris en charge : rien n'est programmé.")
            }
            // Temps écoulé vrai (la nuit du changement d'heure compte ses vraies
            // heures), arrondi à la minute suivante, comme sur Mac.
            val target = now.atZone(zone).toInstant().plusSeconds(seconds.toLong())
            val whole = Math.floorMod(target.epochSecond, 60L) == 0L && target.nano == 0
            val epochMinutes = Math.floorDiv(target.epochSecond, 60L) + if (whole) 0 else 1
            val at = java.time.Instant.ofEpochSecond(epochMinutes * 60).atZone(zone).toLocalDateTime()
            val found = rule ?: return Reminder(at, task)
            return finishRepeat(found.rule, at, task, until, now)
        }

        /** « dans 9000 heures » : au-delà de 366 jours, refusé. */
        const val MAX_DURATION_SECONDS = 366 * 24 * 3600

        private fun durationSeconds(match: MatchResult): Int? {
            val g = match.groupValues
            if (g[5].isNotEmpty()) return 30 * 60
            if (g[6].isNotEmpty()) return 15 * 60
            number(g[1])?.let { hours ->
                val extra = g[2].toIntOrNull() ?: if (g[3].isEmpty()) 0 else 30
                if (!(hours > 0 || extra > 0) || extra >= 60) return null
                return hours * 3600 + extra * 60
            }
            val minutes = number(g[4])?.takeIf { it > 0 } ?: return null
            return minutes * 60
        }

        // ---- Jour ----

        private sealed class DayKind {
            data class Relative(val days: Int, val explicitToday: Boolean) : DayKind()
            /** [thisOne] : « ce lundi » (aujourd'hui si c'est lundi). */
            data class Weekday(val iso: Int, val next: Boolean, val thisOne: Boolean = false) : DayKind()
            data class Date(val day: Int, val month: Int, val year: Int?) : DayKind()
            data class DayOfMonth(val day: Int) : DayKind()
        }

        /** [evening] : « ce soir », « demain soir », « lundi après-midi ». */
        private class DayMatch(val kind: DayKind, val range: IntRange, val evening: Boolean)

        /**
         * Le jour de la demande. Quand la phrase en nomme plusieurs, celui qui
         * est le plus près de l'heure : dans « rappel lundi à 9h : acheter le
         * cadeau pour demain », « demain » fait partie de la tâche.
         */
        private fun dayExpression(text: String, clock: IntRange?): DayMatch? {
            val candidates = mutableListOf<DayMatch>() // dans l'ordre de priorité des motifs
            fun add(kind: DayKind, match: MatchResult) {
                candidates += DayMatch(kind, match.range, EVENING.containsMatchIn(match.value))
            }
            NAMED_DATE.findAll(text).forEach { match ->
                val day = match.groupValues[1].toIntOrNull()
                val month = monthNumber(match.groupValues[2])
                if (day != null && month != null) add(DayKind.Date(day, month, match.groupValues[3].toIntOrNull()), match)
            }
            NUMERIC_DATE.findAll(text).forEach { match ->
                val day = match.groupValues[1].toIntOrNull()
                val month = match.groupValues[2].toIntOrNull()
                if (day != null && month != null) {
                    var year = match.groupValues[3].toIntOrNull()
                    if (year != null && year < 100) year += 2000
                    add(DayKind.Date(day, month, year), match)
                }
            }
            AFTER_TOMORROW.findAll(text).forEach { add(DayKind.Relative(2, false), it) }
            TOMORROW.findAll(text).forEach { add(DayKind.Relative(1, false), it) }
            TODAY.findAll(text).forEach { add(DayKind.Relative(0, true), it) }
            IN_DAYS.findAll(text).forEach { match ->
                number(match.groupValues[1])?.let { days -> add(DayKind.Relative(days, days == 0), match) }
            }
            WEEKDAY.findAll(text).forEach { match ->
                weekdayNumber(match.groupValues[2])?.let { iso ->
                    add(DayKind.Weekday(iso, match.groupValues[3].isNotEmpty(), match.groupValues[1].lowercase() == "ce"), match)
                }
            }
            DAY_OF_MONTH.findAll(text).forEach { match ->
                match.groupValues[1].toIntOrNull()?.let { add(DayKind.DayOfMonth(it), match) }
            }
            // « demain » dans « après-demain », « le 24 » dans « le 24 décembre » :
            // une partie d'une autre expression n'en est pas une.
            val distinct = candidates.filterIndexed { index, candidate ->
                candidates.withIndex().none { (other, wider) ->
                    other != index && wider.range.first <= candidate.range.first && candidate.range.last <= wider.range.last &&
                        (length(wider.range) > length(candidate.range) || other < index)
                }
            }
            if (clock == null) return distinct.firstOrNull()
            return distinct.withIndex()
                .minWithOrNull(compareBy<IndexedValue<DayMatch>>({ distance(it.value.range, clock) }, { it.index }))
                ?.value
        }

        private fun length(range: IntRange): Int = range.last - range.first + 1

        /**
         * La première répétition qui porte sur l'échéance. Une répétition qui appartient à la
         * tâche est laissée : après les deux-points qui suivent toute l'échéance (« rappel demain
         * à 9h : planning de chaque semaine »), si la tâche n'est pas faite que d'elle ; ou
         * complément d'un nom qui n'est pas un mot du temps (« le planning de chaque semaine »).
         */
        private fun scheduleRepetition(text: String, schedule: List<IntRange>): MatchResult? =
            REPEATING.findAll(text).firstOrNull { !belongsToTask(it.range, text, schedule) }

        private fun belongsToTask(repetition: IntRange, text: String, schedule: List<IntRange>): Boolean {
            // Une répétition qui contient un mot de l'échéance (« la réunion de chaque lundi à
            // 9h » : « lundi » est le jour lu) porte sur l'échéance.
            if (schedule.any { it.first <= repetition.last && repetition.first <= it.last }) return false
            val scheduleEnd = schedule.maxOfOrNull { it.last + 1 } ?: 0
            if (repetition.first > scheduleEnd) {
                val colon = text.indexOf(':', scheduleEnd)
                if (colon in scheduleEnd until repetition.first) {
                    val rest = text.substring(colon + 1, repetition.first) + " " + text.substring(repetition.last + 1)
                    if (rest.any { it.isLetter() }) return true
                }
            }
            val complement = NOUN_COMPLEMENT.find(text.substring(0, repetition.first)) ?: return false
            val noun = complement.groups[1]?.range ?: return false
            if (schedule.any { it.first <= noun.last && noun.first <= it.last }) return false
            return !TIME_WORD.containsMatchIn(complement.groupValues[1])
        }

        /** Caractères entre deux plages (0 si elles se touchent ou se chevauchent). */
        private fun distance(a: IntRange, b: IntRange): Int = when {
            a.last < b.first -> b.first - (a.last + 1)
            b.last < a.first -> a.first - (b.last + 1)
            else -> 0
        }

        /** [nextDay] : le minuit qui termine le soir de ce jour-là, au début du lendemain. */
        private fun at(year: Int, month: Int, day: Int, time: ClockTime, nextDay: Boolean = false): LocalDateTime? =
            runCatching { LocalDate.of(year, month, day).plusDays(if (nextDay) 1 else 0).atTime(time.hour, time.minute) }.getOrNull()

        private fun shifted(days: Int, time: ClockTime, now: LocalDateTime, nextDay: Boolean = false): LocalDateTime =
            now.toLocalDate().plusDays(days.toLong() + if (nextDay) 1 else 0).atTime(time.hour, time.minute)

        /** null : pas de date future (la raison vient de [failure]). */
        private fun resolve(kind: DayKind, time: ClockTime, now: LocalDateTime, nextDay: Boolean = false): LocalDateTime? = when (kind) {
            is DayKind.Relative -> shifted(kind.days, time, now, nextDay).takeIf { it.isAfter(now) }
            is DayKind.Weekday -> {
                var delta = (kind.iso - now.dayOfWeek.value + 7) % 7
                if (delta == 0 && (kind.next || !shifted(0, time, now, nextDay).isAfter(now))) delta = 7
                shifted(delta, time, now, nextDay)
            }
            is DayKind.Date -> if (kind.year != null) {
                at(kind.year, kind.month, kind.day, time, nextDay)?.takeIf { it.isAfter(now) }
            } else {
                // Sans année : la prochaine fois que cette date revient.
                (0..4).firstNotNullOfOrNull { offset -> at(now.year + offset, kind.month, kind.day, time, nextDay)?.takeIf { it.isAfter(now) } }
            }
            is DayKind.DayOfMonth -> if (kind.day !in 1..31) null else (0..12).firstNotNullOfOrNull { offset ->
                val month = (now.monthValue - 1 + offset) % 12 + 1
                val year = now.year + (now.monthValue - 1 + offset) / 12
                at(year, month, kind.day, time, nextDay)?.takeIf { it.isAfter(now) }
            }
        }

        private fun failure(kind: DayKind, time: ClockTime, now: LocalDateTime): String = when (kind) {
            is DayKind.Relative ->
                if (kind.explicitToday) "Cette heure est déjà passée aujourd'hui : rien n'est programmé."
                else "Cette date est déjà passée : rien n'est programmé."
            is DayKind.Date ->
                if (kind.year != null && at(kind.year, kind.month, kind.day, time) != null) "Cette date est déjà passée : rien n'est programmé."
                else "Cette date n'existe pas : rien n'est programmé."
            else -> "Cette date n'existe pas : rien n'est programmé."
        }

        private fun nextOccurrence(time: ClockTime, now: LocalDateTime): LocalDateTime {
            val today = shifted(0, time, now)
            return if (today.isAfter(now)) today else shifted(1, time, now)
        }

        // ---- Heure ----

        /** [evening] : « 8h du soir », « 3h de l'après-midi », « 8:30 pm » ; [fixed] : midi, minuit, jamais décalés. */
        private class ClockTime(
            val hour: Int,
            val minute: Int,
            val range: IntRange,
            val evening: Boolean = false,
            val fixed: Boolean = false
        ) {
            /** L'heure du soir (8h → 20h) quand le soir est dit avec l'heure ou avec le jour. */
            fun resolved(dayIsEvening: Boolean): ClockTime =
                if (!fixed && (evening || dayIsEvening) && hour < 12) ClockTime(hour + 12, minute, range, evening, fixed) else this
        }

        private fun clockTime(text: String): ClockTime? {
            CLOCK.find(text)?.let { match ->
                val hour = match.groupValues[1].toIntOrNull() ?: return null
                val minute = match.groupValues[2].toIntOrNull() ?: 0
                if (hour >= 24 || minute >= 60) return null
                return ClockTime(hour, minute, match.range, evening = EVENING.containsMatchIn(match.value))
            }
            NOON_MIDNIGHT.find(text)?.let { match ->
                val isNoon = match.groupValues[1].lowercase() == "midi"
                return ClockTime(if (isNoon) 12 else 0, 0, match.range, fixed = true)
            }
            return null
        }

        // ---- Texte de la tâche ----

        private fun taskText(text: String, ranges: List<IntRange>): String {
            // Plages fusionnées quand elles se chevauchent, retirées de la fin vers le début.
            val merged = mutableListOf<IntRange>()
            for (range in ranges.sortedBy { it.first }) {
                val last = merged.lastOrNull()
                if (last != null && range.first <= last.last + 1) merged[merged.size - 1] = last.first..maxOf(last.last, range.last)
                else merged.add(range)
            }
            val builder = StringBuilder(text)
            for (range in merged.asReversed()) builder.replace(range.first, range.last + 1, " ")
            var task = builder.toString().replace(Regex("\\s+"), " ")
            var previous: String
            do {
                previous = task
                task = task.trim { it.isWhitespace() || it in EDGES }
                task = LEADING_LINK.replaceFirst(task, "")
                task = TRAILING_LINK.replaceFirst(task, "")
                task = OPENER.replaceFirst(task, "")
                task = POLITENESS.replaceFirst(task, "")
            } while (previous != task)
            return task.replaceFirstChar { it.uppercase() }
        }

        // ---- Outils ----

        private fun monthNumber(raw: String): Int? {
            val folded = java.text.Normalizer.normalize(raw.lowercase(), java.text.Normalizer.Form.NFD).replace(Regex("\\p{Mn}+"), "")
            val prefixes = listOf("jan", "fev", "mar", "avr", "mai", "juin", "juil", "aou", "sep", "oct", "nov", "dec")
            return prefixes.indexOfFirst { folded.startsWith(it) }.takeIf { it >= 0 }?.plus(1)
        }

        private fun weekdayNumber(raw: String): Int? =
            listOf("lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche").indexOf(raw.lowercase()).takeIf { it >= 0 }?.plus(1)

        private fun number(raw: String): Int? = raw.toIntOrNull() ?: mapOf(
            "un" to 1, "une" to 1, "deux" to 2, "trois" to 3, "quatre" to 4, "cinq" to 5,
            "six" to 6, "sept" to 7, "huit" to 8, "neuf" to 9, "dix" to 10,
            "onze" to 11, "douze" to 12, "quinze" to 15, "vingt" to 20, "trente" to 30, "quarante" to 40, "quarante-cinq" to 45, "cinquante" to 50
        )[raw.lowercase()]

        private fun rx(pattern: String) = Regex(pattern, RegexOption.IGNORE_CASE)

        private fun blank(text: String, range: IntRange): String =
            StringBuilder(text).replace(range.first, range.last + 1, " ".repeat(range.last - range.first + 1)).toString()

        // ---- Rappels répétés (21 décembre 2026) ----

        /** La répétition lue dans la demande, et ce qui l'entoure. */
        private data class RepeatMatch(
            val rule: ReminderRepeat.Rule,
            /** La répétition, étendue (« et jeudi », « le 1er de », « à la fin de ») : retirée de la tâche. */
            val range: IntRange,
            /** « tous les 15 du mois », « le 1er de chaque mois ». */
            val monthDay: Int? = null,
            /** « à la fin de chaque mois ». */
            val endOfMonth: Boolean = false,
            /** « chaque matin », « chaque soir ». */
            val part: PartOfDay? = null
        )

        /** Ce que rend une étape de la lecture d'une répétition : la valeur, ou la raison du refus. */
        private sealed class Found {
            data class Ok(val match: RepeatMatch) : Found()
            data class Refused(val message: String) : Found()
        }

        private val WEEKDAY_WORDS = listOf("lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche")
        private val ENGLISH_WEEKDAYS = listOf("monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday")
        private val MORE_WEEKDAYS = rx("""(?:\s*(?:,|et|and)\s*(?:le\s+|les\s+)?(?:""" + WEEKDAY_WORDS.joinToString("|") + """)s?(?![\p{L}]))+""")

        private fun union(a: IntRange, b: IntRange) = minOf(a.first, b.first)..maxOf(a.last, b.last)

        /** « chaque lundi et jeudi », « toutes les 2 heures », « le 1er de chaque mois »… */
        private fun interpretRepetition(text: String, range: IntRange): Found {
            val words = text.substring(range).lowercase()
            fun has(pattern: String) = rx(pattern).find(words)
            val count = has("""(?:tous\s+les|toutes\s+les|chaque|every)\s+(\d+|deux|trois|quatre|cinq|six|sept|huit|neuf|dix|quinze)\s+""")
                ?.let { number(it.groupValues[1]) } ?: if (has("""every\s+other""") != null) 2 else null
            var match = RepeatMatch(ReminderRepeat.Rule.Days(1), range)
            val before = text.substring(0, range.first)
            fun extend(prefix: MatchResult) { match = match.copy(range = union(match.range, prefix.range.first until range.first)) }
            when {
                has("""(?:quotidien|journali)""") != null || has("""(?:jours?|nuits?|days?|nights?)$""") != null ->
                    match = match.copy(rule = ReminderRepeat.Rule.Days(count ?: 1))
                has("""(?:matins?|matin[ée]es?|mornings?)$""") != null -> match = match.copy(part = PartOfDay.MORNING)
                has("""(?:soirs?|soir[ée]es?|evenings?)$""") != null -> match = match.copy(part = PartOfDay.EVENING)
                has("""hebdo""") != null || has("""(?:semaines?|weeks?)$""") != null ->
                    match = match.copy(rule = count?.let { ReminderRepeat.Rule.Days(it * 7) } ?: ReminderRepeat.Rule.Weekly(emptySet()))
                has("""(?:mensuel|du\s+mois$|mois$|months?$)""") != null -> {
                    if (count != null && count > 1 && has("""du\s+mois$""") == null) {
                        return Found.Refused("Un rappel tous les $count mois n'est pas pris en charge : chaque mois seulement.")
                    }
                    match = match.copy(rule = ReminderRepeat.Rule.Monthly)
                    has("""(\d{1,2})(?:er)?\s+du\s+mois$""")?.let { match = match.copy(monthDay = it.groupValues[1].toIntOrNull()) }
                    val end = rx("""(?:(?:à|a)\s+la\s+)?fin\s+de\s+$""").find(before)
                    val start = rx("""(?:au\s+)?d[ée]but\s+de\s+$""").find(before)
                    val day = rx("""(?:le\s+)?(\d{1,2})(?:er)?\s+de\s+$""").find(before)
                    when {
                        end != null -> { match = match.copy(endOfMonth = true); extend(end) }
                        start != null -> { match = match.copy(monthDay = 1); extend(start) }
                        day != null -> { match = match.copy(monthDay = day.groupValues[1].toIntOrNull()); extend(day) }
                    }
                }
                // « chaque 24 décembre », « tous les 15/01 » : le jour est lu à part.
                has("""(?:\d{1,2}(?:er)?\s+(?:""" + MONTH_NAMES + """)|/\d{1,2})$""") != null ->
                    match = match.copy(rule = ReminderRepeat.Rule.Yearly)
                has("""(?:annuel|(?<![\p{L}])ans?$|ann[ée]es?$|years?$)""") != null -> {
                    if (count != null && count > 1) {
                        return Found.Refused("Un rappel tous les $count ans n'est pas pris en charge : chaque année seulement.")
                    }
                    match = match.copy(rule = ReminderRepeat.Rule.Yearly)
                }
                has("""(?:heures?|hours?)$""") != null -> match = match.copy(rule = ReminderRepeat.Rule.Hours(count ?: 1))
                has("""minutes?$""") != null -> {
                    val minutes = count ?: 1
                    if (minutes < ReminderRepeat.MINIMUM_MINUTES) {
                        return Found.Refused("Un rappel répété toutes les $minutes minutes n'est pas pris en charge : " +
                            "${ReminderRepeat.MINIMUM_MINUTES} minutes au moins.")
                    }
                    match = match.copy(rule = ReminderRepeat.Rule.Minutes(minutes))
                }
                has("""week[- ]?ends?$""") != null -> match = match.copy(rule = ReminderRepeat.Rule.Weekly(setOf(6, 7)))
                else -> {
                    // Des jours de la semaine, et ceux qui suivent : « chaque lundi et jeudi ».
                    MORE_WEEKDAYS.find(text, range.last + 1)?.takeIf { it.range.first == range.last + 1 }?.let {
                        match = match.copy(range = union(match.range, it.range))
                    }
                    val said = text.substring(match.range).lowercase()
                    val days = mutableSetOf<Int>()
                    WEEKDAY_WORDS.forEachIndexed { index, name -> if (rx(name).containsMatchIn(said)) days += index + 1 }
                    ENGLISH_WEEKDAYS.forEachIndexed { index, name -> if (rx(name).containsMatchIn(said)) days += index + 1 }
                    if (days.isEmpty()) return Found.Refused("Répétition non reconnue : rien n'est programmé.")
                    match = match.copy(rule = ReminderRepeat.Rule.Weekly(days))
                }
            }
            return Found.Ok(match)
        }

        /** Rappel ou alarme répétée : la première occurrence, la tâche, la question si l'heure manque. */
        private fun repeatingRequest(
            text: String, repetition: IntRange, marker: MatchResult?, asksReminder: Boolean, clockFound: ClockTime?,
            day: DayMatch?, bareHour: MatchResult?, until: DayKind?, now: LocalDateTime
        ): ReminderRequest {
            var match = when (val found = interpretRepetition(text, repetition)) {
                is Found.Ok -> found.match
                is Found.Refused -> return Unreadable(found.message)
                else -> return Unreadable("Répétition non reconnue : rien n'est programmé.")
            }
            // « toutes les semaines le lundi » : chaque lundi.
            val dayKind = day?.kind
            if (match.rule == ReminderRepeat.Rule.Weekly(emptySet()) && dayKind is DayKind.Weekday) {
                match = match.copy(rule = ReminderRepeat.Rule.Weekly(setOf(dayKind.iso)))
            }
            // « toutes les 2 heures » n'est pas « 2h » : l'heure est cherchée hors de la répétition.
            var clock = clockFound
            if (clock != null && clock.range.first <= match.range.last && match.range.first <= clock.range.last) {
                clock = clockTime(blank(text, match.range))
            }
            val time = clock?.resolved(dayIsEvening = day?.evening == true || match.part == PartOfDay.EVENING)
            val task = taskText(text, listOfNotNull(marker?.range, day?.range, time?.range, match.range))
            if (time == null) {
                val seconds = when (val rule = match.rule) {
                    is ReminderRepeat.Rule.Hours -> rule.n * 3600
                    is ReminderRepeat.Rule.Minutes -> rule.n * 60
                    else -> null
                }
                if (seconds != null) {
                    // Maintenant + N, à la minute suivante (heure locale : pas de seconde ici).
                    val target = now.plusSeconds(seconds.toLong())
                    val at = if (target.second == 0 && target.nano == 0) target else target.withSecond(0).withNano(0).plusMinutes(1)
                    return finishRepeat(match.rule, at, task, until, now)
                }
                if (bareHour != null) return Unreadable("Heure non reconnue : écris-la avec « h » (« à 7h »), rien n'est programmé.")
                return askRepeat(match, text, day, task, until, now)
            }
            val first = when (val result = firstOccurrence(match, day, time, now)) {
                is Found.Refused -> return Unreadable(result.message)
                else -> (result as FirstAt).at
            }
            // « réveille-moi tous les jours à 7h » : une alarme qui revient chaque
            // jour ou certains jours devient une vraie alarme répétée (décision de
            // Paul) ; une autre répétition (« le 1er de chaque mois ») reste un rappel.
            if (marker != null && !asksReminder && until == null) {
                when (val rule = match.rule) {
                    is ReminderRepeat.Rule.Days -> if (rule.n == 1) return Alarm(time.hour * 3600 + time.minute * 60, (1..7).toSet())
                    is ReminderRepeat.Rule.Weekly ->
                        return Alarm(time.hour * 3600 + time.minute * 60, rule.days.ifEmpty { setOf(first.dayOfWeek.value) })
                    else -> Unit
                }
            }
            return finishRepeat(match.rule, first, task, until, now)
        }

        /** La date de fin lue et vérifiée : pas avant la première occurrence. */
        private fun finishRepeat(rule: ReminderRepeat.Rule, at: LocalDateTime, text: String, until: DayKind?, now: LocalDateTime): ReminderRequest {
            var repeating = ReminderRepeat(rule)
            if (until != null) {
                val end = resolveUntil(until, at, now)
                if (end is Found.Refused) return Unreadable(end.message)
                repeating = repeating.copy(until = (end as UntilAt).day)
            }
            return Reminder(at, text, repeating)
        }

        private class UntilAt(val day: LocalDate) : Found()
        private class FirstAt(val at: LocalDateTime) : Found()

        /** « jusqu'au 31 décembre » : sans année, la prochaine fois que la date revient (aujourd'hui compris). Avant le premier rappel : refusé. */
        private fun resolveUntil(kind: DayKind, first: LocalDateTime, now: LocalDateTime): Found {
            if (kind !is DayKind.Date) return Found.Refused("Date de fin non reconnue.")
            fun of(year: Int): LocalDate? = runCatching { LocalDate.of(year, kind.month, kind.day) }.getOrNull()
            val today = now.toLocalDate()
            val resolved = if (kind.year != null) of(kind.year)
                else (0..4).firstNotNullOfOrNull { offset -> of(today.year + offset)?.takeIf { !it.isBefore(today) } }
            resolved ?: return Found.Refused("Cette date de fin n'existe pas : rien n'est programmé.")
            if (resolved.isBefore(first.toLocalDate())) return Found.Refused("La date de fin est avant le premier rappel : rien n'est programmé.")
            return UntilAt(resolved)
        }

        /** Le jour où la répétition peut tomber. */
        private fun allows(match: RepeatMatch, date: LocalDate): Boolean = when (val rule = match.rule) {
            is ReminderRepeat.Rule.Weekly -> rule.days.isEmpty() || date.dayOfWeek.value in rule.days
            ReminderRepeat.Rule.Monthly -> {
                val length = date.lengthOfMonth()
                when {
                    match.endOfMonth -> date.dayOfMonth == length
                    match.monthDay != null -> date.dayOfMonth == minOf(match.monthDay, length)
                    else -> true
                }
            }
            else -> true
        }

        /** La première occurrence à l'heure dite. */
        private fun firstOccurrence(match: RepeatMatch, day: DayMatch?, time: ClockTime, now: LocalDateTime): Found {
            // Un jour dit (« demain », « le 1er », « le 24 décembre ») donne le premier
            // jour ; un jour de la semaine est lu par la répétition elle-même.
            val kind = day?.kind
            if (kind != null && kind !is DayKind.Weekday) {
                return resolve(kind, time, now)?.let { FirstAt(it) } ?: Found.Refused(failure(kind, time, now))
            }
            val today = now.toLocalDate()
            val horizon = when (match.rule) { ReminderRepeat.Rule.Monthly -> 62; ReminderRepeat.Rule.Yearly -> 366; else -> 8 }
            var weekday = (kind as? DayKind.Weekday)?.iso
            // « chaque lundi et jeudi » : les jours de la répétition, pas le seul jour lu.
            val rule = match.rule
            if (rule is ReminderRepeat.Rule.Weekly && rule.days.isNotEmpty()) weekday = null
            for (offset in 0..horizon) {
                val date = today.plusDays(offset.toLong())
                if (weekday != null && date.dayOfWeek.value != weekday) continue
                // Sans jour dit : chaque mois / chaque année tombent le jour même, sinon dans un mois / un an.
                if (match.monthDay == null && !match.endOfMonth && offset > 0) {
                    if (rule == ReminderRepeat.Rule.Monthly && date.dayOfMonth != now.dayOfMonth) continue
                    if (rule == ReminderRepeat.Rule.Yearly && (date.monthValue != now.monthValue || date.dayOfMonth != now.dayOfMonth)) continue
                }
                if (!allows(match, date)) continue
                val at = date.atTime(time.hour, time.minute)
                if (at.isAfter(now)) return FirstAt(at)
            }
            return Found.Refused("Date du rappel non reconnue.")
        }

        /** L'heure manque : les heures proposées le premier jour qui convient, la répétition gardée. */
        private fun askRepeat(match: RepeatMatch, text: String, day: DayMatch?, task: String, until: DayKind?, now: LocalDateTime): ReminderRequest {
            val part = match.part ?: day?.let { partOfDay(text.substring(it.range)) }
            val hours = defaultHours(part)
            val kind = day?.kind
            val candidates: List<LocalDate> = if (kind != null && kind !is DayKind.Weekday) {
                val endOfDay = ClockTime(23, 59, IntRange.EMPTY)
                listOf((resolve(kind, endOfDay, now) ?: return Unreadable(failure(kind, endOfDay, now))).toLocalDate())
            } else {
                var weekday = (kind as? DayKind.Weekday)?.iso
                val rule = match.rule
                if (rule is ReminderRepeat.Rule.Weekly && rule.days.isNotEmpty()) weekday = null
                (0..62).map { now.toLocalDate().plusDays(it.toLong()) }
                    .filter { date -> (weekday == null || date.dayOfWeek.value == weekday) && allows(match, date) }
            }
            for (candidate in candidates) {
                val options = hours.map { candidate.atTime(it, 0) }.filter { it.isAfter(now) }
                val first = options.firstOrNull() ?: continue
                val finished = finishRepeat(match.rule, first, task, until, now)
                val repeating = (finished as? Reminder)?.repeating ?: return finished
                return Ask(ReminderQuestion(task, ReminderQuestion.Kind.TIME, options, first, repeating = repeating))
            }
            return Unreadable("Heure du rappel non reconnue.")
        }
    }
}

/**
 * La question posée quand une demande de rappel ne dit pas l'heure, ou pas
 * sûrement (décision 8). Rien n'est écrit avant qu'on choisisse. Mêmes choix,
 * même question et mêmes libellés que Reminders/ReminderQuestion.swift.
 */
data class ReminderQuestion(
    /** La tâche (vide si la demande n'en dit pas). */
    val text: String,
    val kind: Kind,
    /** Les choix proposés, dans l'ordre, tous à venir. */
    val options: List<LocalDateTime>,
    /** « Autre heure… » : le sélecteur s'ouvre sur ce moment. null : pas d'autre choix. */
    val other: LocalDateTime?,
    /**
     * Question [Kind.DAY] : le jour dit de chaque choix (« lundi soir à minuit »
     * dit lundi, sonne mardi à 00:00). Vide : le jour de l'heure qui sonne.
     */
    val days: List<LocalDateTime> = emptyList(),
    /** Rappel répété dont l'heure manque : la répétition gardée pour la ligne écrite. */
    val repeating: ReminderRepeat? = null
) {
    private fun saidDay(index: Int): LocalDateTime? = days.getOrNull(index) ?: options.getOrNull(index)

    enum class Kind {
        /** L'heure manque : quelques heures, et « Autre heure… ». */
        TIME,
        /** « lundi » dit un lundi : aujourd'hui ou dans une semaine. */
        DAY
    }

    /** « Rappel demain : à quelle heure ? », « Dimanche : aujourd'hui ou dans une semaine ? ». */
    fun prompt(now: LocalDateTime = LocalDateTime.now()): String {
        val first = options.firstOrNull() ?: return "Rappel : à quelle heure ?"
        return when (kind) {
            Kind.DAY -> "${capitalized((saidDay(0) ?: first).format(WEEKDAY))} : aujourd'hui ou dans une semaine ?"
            Kind.TIME -> if (!sameDay()) "Rappel : à quelle heure ?" else "Rappel ${dayName(first, now)} : à quelle heure ?"
        }
    }

    /** « 09:00 » quand tous les choix tombent le même jour ; sinon « Aujourd'hui 09:00 », « Dimanche 27 décembre 09:00 ». */
    fun label(date: LocalDateTime, now: LocalDateTime = LocalDateTime.now()): String {
        val clock = date.format(CLOCK)
        if (kind == Kind.TIME && sameDay()) return clock
        val day = if (kind == Kind.DAY) options.indexOf(date).takeIf { it >= 0 }?.let { saidDay(it) } ?: date else date
        return "${capitalized(dayName(day, now))} $clock"
    }

    private fun sameDay(): Boolean {
        val first = options.firstOrNull() ?: return true
        return options.all { it.toLocalDate() == first.toLocalDate() }
    }

    companion object {
        private val CLOCK = DateTimeFormatter.ofPattern("HH:mm", Locale.FRENCH)
        private val WEEKDAY = DateTimeFormatter.ofPattern("EEEE", Locale.FRENCH)
        private val DAY = DateTimeFormatter.ofPattern("EEEE d MMMM", Locale.FRENCH)

        /** « aujourd'hui », « demain », sinon « dimanche 27 décembre ». */
        fun dayName(date: LocalDateTime, now: LocalDateTime): String = when (date.toLocalDate()) {
            now.toLocalDate() -> "aujourd'hui"
            now.toLocalDate().plusDays(1) -> "demain"
            else -> date.format(DAY)
        }

        private fun capitalized(text: String) = text.replaceFirstChar { it.uppercase() }
    }
}
