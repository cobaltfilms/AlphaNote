package be.cobaltfilms.alphanote.timer

import be.cobaltfilms.alphanote.ai.KeywordIntentRouter
import be.cobaltfilms.alphanote.domain.ReminderKind
import be.cobaltfilms.alphanote.domain.Reminders
import org.json.JSONObject
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter

/**
 * Minuteurs, alarmes et lignes de rappel : mêmes cas que TimerVectorTests.swift
 * (docs/vectors/timer-requests.json, timer-notes.json, reminder-lines.json).
 * Tous les écarts sont listés d'un coup, comme côté Swift.
 */
class TimerVectorsTest {
    private fun vectors(name: String): JSONObject {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/$name")
            if (file.isFile) return JSONObject(file.readText())
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/$name introuvable depuis ${System.getProperty("user.dir")}")
    }

    private fun typeName(type: KeywordIntentRouter.TimerType) = type.name.lowercase()

    @Test
    fun timerRequests() {
        val cases = vectors("timer-requests.json").getJSONArray("cases")
        assertTrue(cases.length() > 80)
        val failures = mutableListOf<String>()
        for (index in 0 until cases.length()) {
            val item = cases.getJSONObject(index)
            val question = item.getString("question")
            val result = KeywordIntentRouter.parseTimerRequest(question)
            if (item.optBoolean("none")) {
                if (result != null) failures += "$question : attendu rien, obtenu ${typeName(result.first)} ${result.second}"
                continue
            }
            val type = item.getString("type")
            val seconds = item.getInt("seconds")
            if (result == null) {
                failures += "$question : attendu $type $seconds, obtenu rien"
                continue
            }
            if (typeName(result.first) != type || result.second != seconds) {
                failures += "$question : attendu $type $seconds, obtenu ${typeName(result.first)} ${result.second}"
            }
            if (type == "alarm") {
                val armed = item.optBoolean("armed", true)
                if (KeywordIntentRouter.armsAlarm(question) != armed) failures += "$question : armée attendu $armed"
            }
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    @Test
    fun timerNoteSettings() {
        val cases = vectors("timer-notes.json").getJSONArray("settings")
        val failures = mutableListOf<String>()
        for (index in 0 until cases.length()) {
            val item = cases.getJSONObject(index)
            val content = item.getString("content")
            val mode = item.getString("mode")
            val seconds = item.getInt("seconds")
            val (readMode, readSeconds) = TimerRegistry.parameters(content)
            if (readMode.name.lowercase() != mode || readSeconds != seconds) {
                failures += "${JSONObject.quote(content)} : attendu $mode $seconds, obtenu ${readMode.name.lowercase()} $readSeconds"
            }
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    @Test
    fun alarmDelayAcrossDaylightSavingChanges() {
        val vectors = vectors("timer-notes.json")
        val zone = ZoneId.of(vectors.getString("zone"))
        val cases = vectors.getJSONArray("until")
        val failures = mutableListOf<String>()
        for (index in 0 until cases.length()) {
            val item = cases.getJSONObject(index)
            val stamp = item.getString("now")
            val now = OffsetDateTime.parse(stamp).atZoneSameInstant(zone)
            val alarm = item.getInt("alarm")
            val expected = item.getInt("seconds").toDouble()
            val delay = TimerSession.secondsUntil(alarm, now)
            if (delay != expected) failures += "$stamp → ${TimerSession.clock(alarm)} : attendu $expected s, obtenu $delay s"
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    @Test
    fun reminderLines() {
        val vectors = vectors("reminder-lines.json")
        val zone = ZoneId.of(vectors.getString("zone"))
        val instant = DateTimeFormatter.ofPattern("uuuu-MM-dd'T'HH:mmxxx")
        val cases = vectors.getJSONArray("cases")
        val failures = mutableListOf<String>()
        for (index in 0 until cases.length()) {
            val item = cases.getJSONObject(index)
            val line = item.getString("line")
            val parsed = Reminders.parse(line)
            if (item.optBoolean("none")) {
                if (parsed.isNotEmpty()) failures += "$line : attendu rien, obtenu $parsed"
                continue
            }
            val fires = item.getString("fires")
            val kinds = item.getJSONArray("kinds").let { array -> (0 until array.length()).map { array.getString(it) } }
            val reminder = parsed.singleOrNull()
            if (reminder == null) {
                failures += "$line : attendu un rappel à $fires, obtenu $parsed"
                continue
            }
            val at = Reminders.instant(reminder.at, zone).atZone(zone).format(instant)
            val readKinds = ReminderKind.entries.filter { it in reminder.kinds }.map { it.raw }
            if (at != fires || readKinds != kinds) failures += "$line : attendu $fires $kinds, obtenu $at $readKinds"
            // Rappels répétés : la répétition et la date de fin lues, sous leur forme écrite.
            val repeat = if (item.has("repeat")) item.getString("repeat") else null
            val until = if (item.has("until")) "jusqu'au " + item.getString("until") else null
            if (reminder.repeating?.text != repeat || reminder.repeating?.untilText != until) {
                failures += "$line : attendu ${repeat ?: "sans répétition"} ${until.orEmpty()}, obtenu ${reminder.repeating?.pieces}"
            }
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }
}
