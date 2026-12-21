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
 * Port de Reminders/ReminderRequest.swift, mêmes cas : docs/vectors/reminder-requests.json.
 */
sealed class ReminderRequest {
    /** Date et heure locales du rappel ; [text] : la tâche (vide si la demande n'en dit pas). */
    data class Reminder(val at: LocalDateTime, val text: String) : ReminderRequest()

    /** Demande de rappel daté qu'on ne sait pas lire : rien n'est écrit, la raison est dite. */
    data class Unreadable(val reason: String) : ReminderRequest()

    companion object {
        /** Comme la fiche « Rappel… » : une notification qui sonne. */
        val DEFAULT_KINDS = setOf(ReminderKind.NOTIFICATION, ReminderKind.SONNERIE)

        private const val BEFORE = """(?<![\p{L}\d])"""
        private const val AFTER = """(?![\p{L}])"""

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
        /** « every day at 7 » : une heure sans « h » après « à », « at », « vers » (pas « à 5 minutes »). Elle dit seulement qu'il y a une échéance. */
        private val BARE_HOUR = rx(BEFORE + """(?:à|a|at|vers)\s+\d{1,2}(?![\d:/])(?!\s*(?:heures?|hours?|hrs?|h|minutes?|mins?|mn|m|secondes?|seconds?|secs?|s|jours?|days?)(?![\p{L}]))""")
        /** Le nom que complète une répétition : « le planning de » (chaque semaine). */
        private val NOUN_COMPLEMENT = rx("""([\p{L}]+(?:-[\p{L}]+)*)\s+(?:(?:de|du|des)\s+|d')$""")
        /** Les mots du temps : « la fin de chaque mois », « le matin de chaque lundi » disent quand, pas quoi. */
        private val TIME_WORD = rx("""^(?:matin(?:[ée]e)?s?|soir(?:[ée]e)?s?|midi|minuit|nuits?|jours?|journ[ée]es?|semaines?|mois|ans?|ann[ée]es?|heures?|minutes?|d[ée]but|fin|milieu|lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche|week[- ]?ends?|apr[eè]s[- ]midi)$""")
        private val UNKNOWN_DAY = rx(BEFORE + """(?:(?:la\s+)?semaine\s+prochaine|(?:le\s+)?mois\s+prochain|(?:ce\s+)?week[- ]?end|l'ann[ée]e\s+prochaine|(?:en\s+)?fin\s+de\s+(?:semaine|mois))""" + AFTER)

        /** « soir », « matin », « après-midi » dits avec un jour (« demain soir », « le 24 au soir ») ou une heure (« 8h du soir »). */
        private const val PART_OF_DAY = """(?:(?:du|le|au|en)\s+|de\s+l'|dans\s+la\s+|dans\s+l')?(?:matin(?:[ée]e)?|soir(?:[ée]e)?|apr[eè]s[- ]midi)(?![\p{L}])"""
        private const val DAY_SUFFIX = """(?:\s+""" + PART_OF_DAY + ")?"

        private val NAMED_DATE = rx(BEFORE + """(?:le\s+)?(\d{1,2})(?:er)?\s+(""" + MONTH_NAMES + """)\.?(?:\s+(\d{4}))?""" + """(?![\p{L}\d])""" + DAY_SUFFIX)
        private val NUMERIC_DATE = rx(BEFORE + """(?:le\s+)?(\d{1,2})/(\d{1,2})(?:/(\d{4}|\d{2}))?(?!\d)""" + DAY_SUFFIX)
        private val AFTER_TOMORROW = rx(BEFORE + """apr[eè]s[- ]demain""" + AFTER + DAY_SUFFIX)
        private val TOMORROW = rx(BEFORE + "demain" + AFTER + DAY_SUFFIX)
        private val TODAY = rx(BEFORE + """(?:aujourd'hui|aujourd hui|ce\s+soir|ce\s+matin|cet\s+apr[eè]s[- ]midi|cette\s+nuit)""" + AFTER)
        private val IN_DAYS = rx(BEFORE + """dans\s+(\d+|une?|deux|trois|quatre|cinq|six|sept|huit|neuf|dix)\s+jours?""" + AFTER + DAY_SUFFIX)
        private val WEEKDAY = rx(BEFORE + """(?:(?:ce|le)\s+)?(lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche)(\s+prochain)?""" + AFTER + DAY_SUFFIX)
        private val DAY_OF_MONTH = rx(BEFORE + """le\s+(\d{1,2})(?:er)?(?!\d)(?!\s*(?:h(?![\p{L}])|heures?(?![\p{L}])|:|/))""" + DAY_SUFFIX)

        /** Les minutes (et l'espace qui les précède) sont prises ensemble : sinon « 7h du soir » perdait son « du soir ». */
        private val CLOCK = rx("""(?<![\p{L}\d/])(?:(?:à|a|vers|pour|de)\s+)?(\d{1,2})\s*(?:heures?(?![\p{L}])|h(?![\p{L}])|:(?=\d))(?:\s*(\d{1,2}))?(?!\d)(?:\s+""" + PART_OF_DAY + """|\s*pm(?![\p{L}]))?""")
        private val NOON_MIDNIGHT = rx(BEFORE + """(?:(?:à|a|vers|pour)\s+)?(midi|minuit)""" + AFTER)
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
        fun parse(question: String, now: LocalDateTime = LocalDateTime.now(), requireMarker: Boolean = false): ReminderRequest? {
            val text = question.replace('’', '\'').replace('\u00A0', ' ').replace('\u202F', ' ')
            // « dans 10 minutes », « pendant 2 h » : une durée, donc un minuteur.
            if (COUNTDOWN.containsMatchIn(text)) return null
            val reminderMarkers = REMINDER_MARKER.findAll(text).toList()
            // Le premier mot d'appel dit ce qu'est la demande ; un autre plus loin
            // fait partie de la tâche (« rappel samedi à 10h : acheter un réveil »).
            val marker = (reminderMarkers + ALARM_MARKER.findAll(text)).minByOrNull { it.range.first }
            if (requireMarker && marker == null) return null
            val asksReminder = marker != null && reminderMarkers.any { it.range == marker.range }
            val clock = clockTime(text)
            val day = dayExpression(text, clock?.range)
            // « soir » ne compte que dit avec l'heure (« 8h du soir ») ou le jour
            // (« demain soir », « ce soir ») : pas quand il est dans la tâche.
            val time = clock?.resolved(dayIsEvening = day?.evening == true)

            // Un rappel qui revient (« tous les jours », « chaque lundi », « every
            // day at 7 ») est refusé : programmé une seule fois sans le dire, il
            // ferait manquer les suivants. Seuls les mots de l'échéance comptent :
            // une répétition qui appartient à la tâche ne refuse rien.
            val bareHour = BARE_HOUR.find(text)
            if (marker != null || time != null || day != null || bareHour != null) {
                scheduleRepetition(text, listOfNotNull(marker?.range, day?.range, time?.range, bareHour?.range))?.let {
                    return Unreadable("Un rappel qui se répète (« ${it.value} ») n'est pas pris en charge : " +
                        "indique une seule date (demain, lundi, le 24 décembre).")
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
                if (!asksReminder || time == null || task.isEmpty()) return null
                return Reminder(nextOccurrence(time, now), task)
            }
            if (time == null) return Unreadable("Indique l'heure du rappel, par exemple « demain à 9h ».")
            // « ce soir à minuit », « demain soir à minuit » : le minuit qui
            // termine cette soirée, donc au début du jour suivant.
            val endOfEvening = day.evening && time.fixed && time.hour == 0
            return resolve(day.kind, time, now, endOfEvening)?.let { at -> Reminder(at, task) } ?: Unreadable(failure(day.kind, time, now))
        }

        /** « lundi 21 décembre à 09:00 », pour dire ce qui a été programmé. */
        fun describe(at: LocalDateTime): String = at.format(DESCRIBE)

        // ---- Jour ----

        private sealed class DayKind {
            data class Relative(val days: Int, val explicitToday: Boolean) : DayKind()
            data class Weekday(val iso: Int, val next: Boolean) : DayKind()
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
                weekdayNumber(match.groupValues[1])?.let { iso -> add(DayKind.Weekday(iso, match.groupValues[2].isNotEmpty()), match) }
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
            "six" to 6, "sept" to 7, "huit" to 8, "neuf" to 9, "dix" to 10
        )[raw.lowercase()]

        private fun rx(pattern: String) = Regex(pattern, RegexOption.IGNORE_CASE)
    }
}
