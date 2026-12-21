package be.cobaltfilms.alphanote.domain

import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.YearMonth
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.ResolverStyle

/**
 * Répétition d'un rappel (format A, docs/RAPPELS-REPETES.md, validé par Paul
 * le 21 décembre 2026) : un morceau de plus après les natures de la ligne, et
 * une date de fin facultative.
 *
 *     rappel 2026-12-21 07:00 : notification, sonnerie, chaque jour, jusqu'au 2027-03-31
 *
 * La date de la ligne est l'ancre, jamais réécrite : la première occurrence.
 * Une version qui ne connaît pas la répétition (0.7.0) jette le morceau comme
 * une nature inconnue et sonne une fois, à l'ancre.
 *
 * Mêmes règles que le Mac (ReminderRepeat.swift) ; cas partagés :
 * docs/vectors/reminder-lines.json, reminder-repeats.json, reminder-missed.json.
 */
data class ReminderRepeat(val rule: Rule, val until: LocalDate? = null) {
    sealed class Rule {
        /** Tous les N jours (1 : chaque jour). */
        data class Days(val n: Int) : Rule()
        /** Jours ISO (1 = lundi … 7 = dimanche) ; vide : le jour de l'ancre, chaque semaine. */
        data class Weekly(val days: Set<Int>) : Rule()
        /** Le jour de l'ancre chaque mois ; le dernier jour des mois plus courts. */
        object Monthly : Rule()
        /** Le jour de l'ancre chaque année ; 29 février → 28 les années ordinaires. */
        object Yearly : Rule()
        /** Temps écoulé vrai depuis l'ancre. */
        data class Hours(val n: Int) : Rule()
        /** Temps écoulé vrai depuis l'ancre, 15 minutes au moins. */
        data class Minutes(val n: Int) : Rule()
    }

    /** La forme écrite, toujours la même : « chaque jour », « chaque lundi et jeudi »… */
    val text: String
        get() = when (val r = rule) {
            is Rule.Days -> if (r.n == 1) "chaque jour" else "tous les ${r.n} jours"
            is Rule.Weekly -> if (r.days.isEmpty()) "chaque semaine"
                else "chaque " + r.days.sorted().joinToString(" et ") { WEEKDAY_NAMES[it - 1] }
            Rule.Monthly -> "chaque mois"
            Rule.Yearly -> "chaque année"
            is Rule.Hours -> if (r.n == 1) "toutes les heures" else "toutes les ${r.n} heures"
            is Rule.Minutes -> "toutes les ${r.n} minutes"
        }

    /** « jusqu'au 2027-03-31 », ou null sans date de fin. */
    val untilText: String? get() = until?.let { "jusqu'au ${it.format(DAY)}" }

    /** Les morceaux écrits sur la ligne, après les natures. */
    val pieces: List<String> get() = listOfNotNull(text, untilText)

    // Occurrences ------------------------------------------------------------

    /** L'occurrence d'indice [index] (0 : l'ancre), ou null (jour hors des jours dits). */
    private fun occurrence(index: Long, wall: LocalDateTime, anchor: Instant, zone: ZoneId): Instant? {
        if (index == 0L) return anchor
        fun at(day: LocalDate): Instant = day.atTime(wall.toLocalTime()).atZone(zone).toInstant()
        val day = wall.toLocalDate()
        return when (val r = rule) {
            is Rule.Days -> at(day.plusDays(index * r.n))
            is Rule.Weekly -> if (r.days.isEmpty()) at(day.plusWeeks(index)) else {
                val shifted = day.plusDays(index)
                if (shifted.dayOfWeek.value in r.days) at(shifted) else null
            }
            Rule.Monthly -> {
                val month = YearMonth.from(day).plusMonths(index)
                at(month.atDay(minOf(day.dayOfMonth, month.lengthOfMonth())))
            }
            Rule.Yearly -> {
                val month = YearMonth.from(day).plusYears(index)
                at(month.atDay(minOf(day.dayOfMonth, month.lengthOfMonth())))
            }
            is Rule.Hours -> anchor.plusSeconds(index * r.n * 3600)
            is Rule.Minutes -> anchor.plusSeconds(index * r.n * 60)
        }
    }

    /** Un indice d'où partir pour chercher autour de [time] : sous-estimé exprès. */
    private fun startIndex(time: Instant, anchor: Instant): Long {
        val elapsed = Duration.between(anchor, time).seconds.toDouble()
        if (elapsed <= 0) return 0
        val period = when (val r = rule) {
            is Rule.Days -> r.n * 86_400.0 + 3_600
            is Rule.Weekly -> if (r.days.isEmpty()) 7 * 86_400.0 + 3_600 else 86_400.0 + 3_600
            Rule.Monthly -> 31 * 86_400.0 + 3_600
            Rule.Yearly -> 366 * 86_400.0 + 3_600
            is Rule.Hours -> r.n * 3_600.0
            is Rule.Minutes -> r.n * 60.0
        }
        return maxOf(0L, (elapsed / period).toLong() - 2)
    }

    private fun isAfterEnd(date: Instant, zone: ZoneId): Boolean =
        until != null && date.atZone(zone).toLocalDate().isAfter(until)

    /** Les occurrences strictement après [after], au plus [limit], jusqu'à [through] compris. */
    fun occurrences(wall: LocalDateTime, anchor: Instant, after: Instant, through: Instant? = null,
                    limit: Int, zone: ZoneId): List<Instant> {
        val result = mutableListOf<Instant>()
        var index = startIndex(after, anchor)
        var misses = 0
        while (result.size < limit && misses < 4_000) {
            val date = occurrence(index++, wall, anchor, zone)
            if (date == null) { misses++; continue }
            if (isAfterEnd(date, zone)) break
            if (through != null && date.isAfter(through)) break
            if (date.isAfter(after)) { result += date; misses = 0 } else misses++
        }
        return result
    }

    /** La dernière occurrence à [time] ou avant, pas avant [notBefore] (null : aucune). */
    fun last(wall: LocalDateTime, anchor: Instant, atOrBefore: Instant, notBefore: Instant, zone: ZoneId): Instant? {
        var limit = atOrBefore
        until?.let { val end = it.plusDays(1).atStartOfDay(zone).toInstant().minusSeconds(1); if (end.isBefore(limit)) limit = end }
        var index = startIndex(limit, anchor)
        var found: Instant? = null
        var misses = 0
        while (misses < 4_000) {
            val date = occurrence(index++, wall, anchor, zone)
            if (date == null) { misses++; continue }
            if (date.isAfter(limit)) break
            found = date
            misses = 0
        }
        return found?.takeIf { !it.isBefore(notBefore) }
    }

    companion object {
        const val MINIMUM_MINUTES = 15
        val WEEKDAY_NAMES = listOf("lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche")
        private val DAY = DateTimeFormatter.ofPattern("uuuu-MM-dd").withResolverStyle(ResolverStyle.STRICT)
        private val UNTIL = Regex("""^jusqu'au (\d{4}-\d{2}-\d{2})$""")
        private val NAMES = WEEKDAY_NAMES.joinToString("|")
        private val WEEKLY = Regex("^chaque (?:$NAMES)(?: et (?:$NAMES))*$")

        /** Espaces simples, minuscules ; les espaces insécables (U+00A0, U+202F) comptent comme des espaces, comme sur Mac. */
        private val SPACES = Regex("[\\s\u00A0\u202F\u2007]+")
        private fun normalized(raw: String) = raw.lowercase().split(SPACES).filter { it.isNotEmpty() }.joinToString(" ")

        /** Un morceau de ligne (« Chaque  Jour ») : la règle, ou null. */
        fun parseRule(raw: String): Rule? {
            val piece = normalized(raw)
            when (piece) {
                "chaque jour", "tous les jours" -> return Rule.Days(1)
                "chaque semaine", "toutes les semaines" -> return Rule.Weekly(emptySet())
                "chaque mois", "tous les mois" -> return Rule.Monthly
                "chaque année", "chaque annee", "tous les ans" -> return Rule.Yearly
                "toutes les heures" -> return Rule.Hours(1)
            }
            Regex("""^tous les (\d{1,4}) jours$""").matchEntire(piece)?.let { m ->
                m.groupValues[1].toInt().takeIf { it >= 1 }?.let { return Rule.Days(it) }
            }
            Regex("""^toutes les (\d{1,4}) heures$""").matchEntire(piece)?.let { m ->
                m.groupValues[1].toInt().takeIf { it >= 1 }?.let { return Rule.Hours(it) }
            }
            Regex("""^toutes les (\d{1,5}) minutes$""").matchEntire(piece)?.let { m ->
                m.groupValues[1].toInt().takeIf { it >= MINIMUM_MINUTES }?.let { return Rule.Minutes(it) }
            }
            if (WEEKLY.matches(piece)) {
                val days = piece.removePrefix("chaque ").split(" et ").map { WEEKDAY_NAMES.indexOf(it) + 1 }.toSet()
                return Rule.Weekly(days)
            }
            return null
        }

        /** « jusqu'au 2027-03-31 » (apostrophe droite ou courbe) : la date, ou null. */
        fun parseUntil(raw: String): LocalDate? {
            val piece = normalized(raw).replace('’', '\'')
            val match = UNTIL.matchEntire(piece) ?: return null
            return runCatching { LocalDate.parse(match.groupValues[1], DAY) }.getOrNull()
        }
    }
}

/** Le jour et l'heure de l'ancre tels qu'écrits (une heure sautée garde son 02:30). */
val Reminder.wall: LocalDateTime get() = at

/** Les prochaines sonneries strictement après [after] : l'ancre seule pour un rappel simple. */
fun Reminder.occurrences(after: Instant, through: Instant? = null, limit: Int, zone: ZoneId = ZoneId.systemDefault()): List<Instant> {
    val anchor = Reminders.instant(at, zone)
    val rule = repeating ?: return if (anchor.isAfter(after) && (through == null || !anchor.isAfter(through))) listOf(anchor) else emptyList()
    return rule.occurrences(at, anchor, after, through, limit, zone)
}

/** Rappel manqué : la dernière occurrence passée à [now] depuis celle qui était armée. */
fun Reminder.lastMissed(armed: Instant, now: Instant, zone: ZoneId = ZoneId.systemDefault()): Instant? {
    val anchor = Reminders.instant(at, zone)
    val rule = repeating ?: return anchor.takeIf { !it.isBefore(armed) && !it.isAfter(now) }
    return rule.last(at, anchor, now, armed, zone)
}
