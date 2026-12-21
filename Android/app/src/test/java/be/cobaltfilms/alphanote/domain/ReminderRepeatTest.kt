package be.cobaltfilms.alphanote.domain

import be.cobaltfilms.alphanote.timer.TimerRegistry
import be.cobaltfilms.alphanote.timer.TimerSession
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter

/**
 * Rappels répétés (format A) : occurrences, rappels manqués, bouton
 * « Arrêter » et alarmes répétées. Mêmes cas que ReminderRepeatTests.swift
 * (docs/vectors/reminder-repeats.json, reminder-missed.json) ; tous les écarts
 * sont listés d'un coup.
 */
class ReminderRepeatTest {
    private fun vectors(name: String): JSONObject {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/$name")
            if (file.isFile) return JSONObject(file.readText())
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/$name introuvable")
    }

    private val local = DateTimeFormatter.ofPattern("uuuu-MM-dd HH:mm")
    private val shown = DateTimeFormatter.ofPattern("uuuu-MM-dd HH:mm xxx")
    private fun JSONObject.stringOrNull(key: String) = if (isNull(key)) null else getString(key)

    @Test
    fun occurrences() {
        val vectors = vectors("reminder-repeats.json")
        val zone = ZoneId.of(vectors.getString("zone"))
        val cases = vectors.getJSONArray("cases")
        assertTrue(cases.length() > 10)
        val failures = mutableListOf<String>()
        for (index in 0 until cases.length()) {
            val item = cases.getJSONObject(index)
            val line = item.getString("line")
            val now = LocalDateTime.parse(item.getString("now"), local).atZone(zone).toInstant()
            val expected = item.getJSONArray("next").let { a -> (0 until a.length()).map { a.getString(it) } }
            val reminder = Reminders.parse(line).firstOrNull()
            if (reminder?.repeating == null) { failures += "$line : pas lu comme un rappel répété"; continue }
            val got = reminder.occurrences(now, limit = 5, zone = zone).map { it.atZone(zone).format(shown) }
            if (got != expected) failures += "${item.optString("name", line)} : attendu $expected, obtenu $got"
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    @Test
    fun missed() {
        val vectors = vectors("reminder-missed.json")
        val zone = ZoneId.of(vectors.getString("zone"))
        val cases = vectors.getJSONArray("cases")
        val failures = mutableListOf<String>()
        for (index in 0 until cases.length()) {
            val item = cases.getJSONObject(index)
            val line = item.getString("line")
            val armed = LocalDateTime.parse(item.getString("armed"), local).atZone(zone).toInstant()
            val now = LocalDateTime.parse(item.getString("now"), local).atZone(zone).toInstant()
            val reminder = Reminders.parse(line).single()
            val missed = reminder.lastMissed(armed, now, zone)?.atZone(zone)?.format(local)
            val next = reminder.occurrences(now, limit = 1, zone = zone).firstOrNull()?.atZone(zone)?.format(local)
            if (missed != item.stringOrNull("missed") || next != item.stringOrNull("next")) {
                failures += "${item.optString("name", line)} : attendu ${item.stringOrNull("missed")} / ${item.stringOrNull("next")}, obtenu $missed / $next"
            }
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    @Test
    fun stops() {
        val stops = vectors("reminder-repeats.json").getJSONArray("stops")
        val failures = mutableListOf<String>()
        for (index in 0 until stops.length()) {
            val item = stops.getJSONObject(index)
            val content = item.getString("content")
            val stamp = item.getString("stamp")
            val after = if (stamp == "alarm") TimerRegistry.withoutAlarmRepeat(content) else Reminders.withoutRepeat(content, stamp)
            if (after != item.stringOrNull("after")) failures += "${item.optString("name")} : attendu ${item.stringOrNull("after")}, obtenu $after"
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    @Test
    fun repeatingAlarms() {
        val vectors = vectors("reminder-repeats.json")
        val zone = ZoneId.of(vectors.getString("zone"))
        val alarms = vectors.getJSONArray("alarms")
        val failures = mutableListOf<String>()
        for (index in 0 until alarms.length()) {
            val item = alarms.getJSONObject(index)
            val content = "timer\n" + item.getString("line")
            val expected = item.getJSONArray("next").let { a -> (0 until a.length()).map { a.getString(it) } }
            val (_, clock) = TimerRegistry.parameters(content)
            val got = mutableListOf<String>()
            TimerRegistry.alarmRepeatDays(content)?.let { days ->
                var from = LocalDateTime.parse(item.getString("now"), local).atZone(zone)
                repeat(expected.size) {
                    val next = from.plusNanos((TimerSession.secondsUntil(clock, from, days) * 1e9).toLong())
                    got += next.withZoneSameInstant(zone).format(shown)
                    from = next
                }
            }
            if (got != expected) failures += "${item.optString("name")} : attendu $expected, obtenu $got"
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    /** Une ligne répétée garde son ancre ; la forme écrite revient telle quelle. */
    @Test
    fun lineRoundTrip() {
        val line = "rappel 2026-12-21 07:00 : notification, sonnerie, vibration, chaque lundi et jeudi, jusqu'au 2027-03-31"
        val reminder = Reminders.parse(line).single()
        assertEquals(line, Reminders.line(reminder.at, reminder.kinds, reminder.repeating))
        assertEquals("2026-12-21 07:00", reminder.stamp)
    }

    /** Changer l'heure d'une alarme répétée garde sa répétition (ligne de réglage réécrite). */
    @Test
    fun rewritingTheAlarmTimeKeepsTheRepeat() {
        val content = "timer: Réveil\nalarm 07:00 chaque lundi et jeudi"
        assertEquals("timer: Réveil\nalarm 06:30 chaque lundi et jeudi",
            TimerRegistry.contentWithTimerLine(content, TimerSession.Mode.ALARM, 6 * 3600 + 1800))
        assertEquals("timer\nalarm 06:30", TimerRegistry.contentWithTimerLine("timer\nalarm 07:00", TimerSession.Mode.ALARM, 6 * 3600 + 1800))
        // L'heure reste lue comme en 0.7.0.
        assertEquals(TimerSession.Mode.ALARM to 7 * 3600, TimerRegistry.parameters(content))
    }

    @Suppress("unused")
    private fun zoned(text: String, zone: ZoneId): ZonedDateTime = LocalDateTime.parse(text, local).atZone(zone)
}
