package be.cobaltfilms.alphanote.domain

import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.ResolverStyle

/** Nature d'une alerte. Une alerte peut en combiner plusieurs. */
enum class ReminderKind(val raw: String) {
    NOTIFICATION("notification"),
    SONNERIE("sonnerie"),
    VIBRATION("vibration");

    companion object {
        fun fromRaw(raw: String): ReminderKind? = entries.firstOrNull { it.raw == raw.trim().lowercase() }
    }
}

/**
 * Un rappel : une date et heure locales, et les natures d'alerte à cette heure.
 * [repeating] : la répétition (rappels répétés, 21 décembre 2026) ; [at] est
 * alors l'ancre, la première occurrence. [anchorStamp] : seulement sur une
 * occurrence à programmer (copie dont [at] est l'occurrence), l'ancre de sa ligne.
 */
data class Reminder(
    val at: LocalDateTime,
    val kinds: Set<ReminderKind>,
    val repeating: ReminderRepeat? = null,
    val anchorStamp: String? = null
) {
    /** La date telle qu'écrite dans la ligne (« 2026-12-21 07:00 »). */
    val stamp: String get() = Reminders.stamp(at)
}

/**
 * Rappels stockés dans le texte de la note, une ligne chacun :
 *
 *     rappel 2026-11-10 18:00 : notification, sonnerie, vibration
 *
 * Le texte est synchronisé tel quel (Nextcloud, LAN) : chaque appareil
 * reprogramme ses propres alarmes à partir de ces lignes.
 */
object Reminders {
    /** Strict : une date ou une heure qui n'existe pas (30 février, 24:00) rend la ligne illisible, comme sur Mac. */
    private val stamp = DateTimeFormatter.ofPattern("uuuu-MM-dd HH:mm").withResolverStyle(ResolverStyle.STRICT)
    private val line = Regex("""^\s*rappel\s+(\d{4}-\d{2}-\d{2} \d{2}:\d{2})\s*:\s*(.+?)\s*$""", RegexOption.IGNORE_CASE)

    /** Ligne de la forme d'un rappel (« rappel 2026-11-10 18:00 : … »). */
    fun isReminderLine(raw: String): Boolean = line.matches(UnicodeSpaces.normalized(raw))

    /** Rappels de la note, dans l'ordre du texte. Une ligne mal formée est ignorée. */
    fun parse(content: String): List<Reminder> = content.lines().mapNotNull { raw ->
        val match = line.matchEntire(UnicodeSpaces.normalized(raw)) ?: return@mapNotNull null
        val at = runCatching { LocalDateTime.parse(match.groupValues[1], stamp) }.getOrNull()?.takeIf { it.year >= 1 }
            ?: return@mapNotNull null
        val pieces = match.groupValues[2].split(',')
        val kinds = pieces.mapNotNull { ReminderKind.fromRaw(it) }.toSet()
        if (kinds.isEmpty()) return@mapNotNull null
        // La première répétition lisible compte ; une date de fin n'a de sens
        // qu'avec elle. Un morceau inconnu est jeté, comme en 0.7.0.
        val repeating = pieces.firstNotNullOfOrNull { ReminderRepeat.parseRule(it) }
            ?.let { ReminderRepeat(it, pieces.firstNotNullOfOrNull { piece -> ReminderRepeat.parseUntil(piece) }) }
        Reminder(at, kinds, repeating)
    }

    /**
     * L'instant où le rappel sonne. Une heure sautée au passage à l'heure d'été
     * sonne décalée d'autant (02:30 → 03:30), une heure vécue deux fois sonne
     * la première fois : mêmes instants que sur Mac (docs/vectors/reminder-lines.json).
     */
    fun instant(at: LocalDateTime, zone: ZoneId = ZoneId.systemDefault()): Instant = at.atZone(zone).toInstant()

    /** La ligne de rappel, sans retour à la ligne. Les natures sont écrites dans l'ordre de [ReminderKind]. */
    fun line(at: LocalDateTime, kinds: Set<ReminderKind>, repeating: ReminderRepeat? = null): String {
        val names = ReminderKind.entries.filter { it in kinds }.map { it.raw } + repeating?.pieces.orEmpty()
        return "rappel ${at.format(stamp)} : ${names.joinToString(", ")}"
    }

    /** La date d'une ancre telle qu'écrite dans la ligne (« 2026-12-21 07:00 »). */
    fun stamp(at: LocalDateTime): String = at.format(stamp)

    /** Ajoute un rappel en fin de texte, sur sa propre ligne. */
    fun withReminder(content: String, at: LocalDateTime, kinds: Set<ReminderKind>, repeating: ReminderRepeat? = null): String {
        val separator = if (content.isEmpty() || content.endsWith("\n")) "" else "\n"
        return content + separator + line(at, kinds, repeating)
    }

    /**
     * Bouton « Arrêter » d'un rappel répété : la ligne de cette ancre perd sa
     * répétition et sa date de fin, le reste est gardé tel qu'écrit. Écrit dans
     * la note, l'arrêt se synchronise sur tous les appareils. Null : pas de
     * ligne répétée de cette ancre (déjà arrêtée, ailleurs peut-être).
     */
    fun withoutRepeat(content: String, stamp: String): String? {
        val lines = content.split("\n").toMutableList()
        for ((index, raw) in lines.withIndex()) {
            // Fin de ligne Windows : le « \r » est gardé tel quel.
            val ending = if (raw.endsWith("\r")) "\r" else ""
            val body = raw.removeSuffix("\r")
            val match = line.matchEntire(UnicodeSpaces.normalized(body)) ?: continue
            if (match.groupValues[1] != stamp) continue
            val kindsGroup = match.groups[2] ?: continue
            val pieces = kindsGroup.value.split(',').filter { it.isNotEmpty() }
            val kept = pieces.filter { ReminderRepeat.parseRule(it) == null && ReminderRepeat.parseUntil(it) == null }
            if (kept.size == pieces.size) continue
            lines[index] = body.substring(0, kindsGroup.range.first) + kept.joinToString(", ") { it.trim() } + ending
            // Seule la première ligne répétée de cette ancre : la notification n'en désigne qu'une.
            return lines.joinToString("\n")
        }
        return null
    }
}
