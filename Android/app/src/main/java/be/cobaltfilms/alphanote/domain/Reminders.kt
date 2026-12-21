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

/** Un rappel : une date et heure locales, et les natures d'alerte à cette heure. */
data class Reminder(val at: LocalDateTime, val kinds: Set<ReminderKind>)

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
    fun isReminderLine(raw: String): Boolean = line.matches(raw)

    /** Rappels de la note, dans l'ordre du texte. Une ligne mal formée est ignorée. */
    fun parse(content: String): List<Reminder> = content.lines().mapNotNull { raw ->
        val match = line.matchEntire(raw) ?: return@mapNotNull null
        val at = runCatching { LocalDateTime.parse(match.groupValues[1], stamp) }.getOrNull()?.takeIf { it.year >= 1 }
            ?: return@mapNotNull null
        val kinds = match.groupValues[2].split(',').mapNotNull { ReminderKind.fromRaw(it) }.toSet()
        if (kinds.isEmpty()) null else Reminder(at, kinds)
    }

    /**
     * L'instant où le rappel sonne. Une heure sautée au passage à l'heure d'été
     * sonne décalée d'autant (02:30 → 03:30), une heure vécue deux fois sonne
     * la première fois : mêmes instants que sur Mac (docs/vectors/reminder-lines.json).
     */
    fun instant(at: LocalDateTime, zone: ZoneId = ZoneId.systemDefault()): Instant = at.atZone(zone).toInstant()

    /** La ligne de rappel, sans retour à la ligne. Les natures sont écrites dans l'ordre de [ReminderKind]. */
    fun line(at: LocalDateTime, kinds: Set<ReminderKind>): String {
        val names = ReminderKind.entries.filter { it in kinds }.joinToString(", ") { it.raw }
        return "rappel ${at.format(stamp)} : $names"
    }

    /** Ajoute un rappel en fin de texte, sur sa propre ligne. */
    fun withReminder(content: String, at: LocalDateTime, kinds: Set<ReminderKind>): String {
        val separator = if (content.isEmpty() || content.endsWith("\n")) "" else "\n"
        return content + separator + line(at, kinds)
    }
}
