package be.cobaltfilms.alphanote.reminders

import be.cobaltfilms.alphanote.data.MemoryNoteDao
import be.cobaltfilms.alphanote.data.NoteRepository
import be.cobaltfilms.alphanote.domain.Reminder
import be.cobaltfilms.alphanote.domain.ReminderKind
import be.cobaltfilms.alphanote.domain.ReminderRepeat
import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.services.FakeSharedPreferences
import be.cobaltfilms.alphanote.timer.AlarmSound
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.ZoneOffset

/**
 * Relecture des rappels répétés (21 décembre 2026) : suivante armée dès la
 * sonnerie, heure d'hiver, notes archivées, bouton « Arrêter ».
 */
class ReminderRepeatReviewTest {
    private val zone = ZoneId.of("Europe/Brussels")

    private class FakeAlarms : ReminderAlarms {
        val scheduled = mutableMapOf<Pair<String, Int>, Long>()
        override fun cancel(noteUUID: String, code: Int) { scheduled.remove(noteUUID to code) }
        override fun schedule(noteUUID: String, code: Int, title: String, reminder: Reminder, sound: AlarmSound, atMillis: Long) {
            scheduled[noteUUID to code] = atMillis
        }
        override fun isArmed(noteUUID: String, code: Int) = (noteUUID to code) in scheduled
    }

    private fun millis(text: String) = LocalDateTime.parse(text.replace(' ', 'T')).atZone(zone).toInstant().toEpochMilli()

    // ---- S9 : la suivante, d'après l'alarme qui sonne ----

    @Test
    fun theNextOccurrenceIsArmedFromTheFiredAlarm() {
        val prefs = FakeSharedPreferences()
        val alarms = FakeAlarms()
        val kinds = setOf(ReminderKind.NOTIFICATION)
        // Arrivée une seconde en avance : la suivante est demain, jamais la même.
        val next = ReminderScheduler.armNext(prefs, alarms, "n1", "Vitamines", "2026-12-21 08:00", "chaque jour, jusqu'au 2026-12-23",
            kinds, millis("2026-12-22 08:00"), AlarmSound.MINUTERIE, millis("2026-12-22 07:59:59"), zone)
        assertEquals(Instant.ofEpochMilli(millis("2026-12-23 08:00")), next)
        assertEquals(listOf(millis("2026-12-23 08:00")), alarms.scheduled.values.toList())
        // Suivie comme une alarme armée par la relecture complète : celle-ci ne la refait pas.
        val code = alarms.scheduled.keys.single().second
        assertTrue(prefs.getStringSet("codes_n1", null)!!.contains(code.toString()))
        val note = "Vitamines\nrappel 2026-12-21 08:00 : notification, chaque jour, jusqu'au 2026-12-23"
        ReminderScheduler.sync(prefs, alarms, "n1", "Vitamines", note, AlarmSound.MINUTERIE, millis("2026-12-22 08:00"), zone)
        assertEquals(listOf(millis("2026-12-23 08:00")), alarms.scheduled.values.toList())
        // Après la date de fin : plus rien.
        alarms.scheduled.clear()
        assertNull(ReminderScheduler.armNext(prefs, alarms, "n1", "Vitamines", "2026-12-21 08:00", "chaque jour, jusqu'au 2026-12-23",
            kinds, millis("2026-12-23 08:00"), AlarmSound.MINUTERIE, millis("2026-12-23 08:00"), zone))
        assertTrue(alarms.scheduled.isEmpty())
    }

    // ---- N3 : les deux 02:30 du passage à l'heure d'hiver ----

    @Test
    fun bothFallBackOccurrencesHaveTheirOwnAlarm() {
        val prefs = FakeSharedPreferences()
        val alarms = FakeAlarms()
        val content = "rappel 2027-10-31 00:00 : notification, toutes les 30 minutes"
        val first = LocalDateTime.parse("2027-10-31T02:30").atOffset(ZoneOffset.ofHours(2)).toInstant()
        val second = LocalDateTime.parse("2027-10-31T02:30").atOffset(ZoneOffset.ofHours(1)).toInstant()
        ReminderScheduler.sync(prefs, alarms, "n", "Pain", content, AlarmSound.MINUTERIE, first.toEpochMilli() - 60_000, zone)
        assertEquals(listOf(first.toEpochMilli()), alarms.scheduled.values.toList())
        val firstCode = alarms.scheduled.keys.single().second
        // 02:30 (+02) sonne, puis 02:00 (+01), puis 02:30 (+01).
        ReminderScheduler.recordFired(prefs, "n", firstCode)
        alarms.scheduled.clear()
        ReminderScheduler.armNext(prefs, alarms, "n", "Pain", "2027-10-31 00:00", "toutes les 30 minutes", setOf(ReminderKind.NOTIFICATION),
            first.toEpochMilli(), AlarmSound.MINUTERIE, first.toEpochMilli(), zone)
        val middle = alarms.scheduled.values.single()
        alarms.scheduled.clear()
        ReminderScheduler.armNext(prefs, alarms, "n", "Pain", "2027-10-31 00:00", "toutes les 30 minutes", setOf(ReminderKind.NOTIFICATION),
            middle, AlarmSound.MINUTERIE, middle, zone)
        assertEquals(listOf(second.toEpochMilli()), alarms.scheduled.values.toList())
        val secondCode = alarms.scheduled.keys.single().second
        assertNotEquals(firstCode, secondCode)
        assertEquals(ReminderScheduler.occurrenceCode("n", first), firstCode)
        assertEquals(ReminderScheduler.occurrenceCode("n", second), secondCode)
        // Les enregistrements aussi sont distincts (l'instant, pas l'heure affichée).
        assertTrue(prefs.getStringSet("armed_n", null)!!.any { it.endsWith("|$second") })
    }

    // ---- N5 : archivée, elle ne se répète plus ----

    @Test
    fun anArchivedNoteSchedulesNoRepeatingReminderUntilUnarchived() {
        val prefs = FakeSharedPreferences()
        val alarms = FakeAlarms()
        val note = Note(uuid = "a", content = "rappel 2026-12-21 08:00 : notification, chaque jour\nrappel 2026-12-30 09:00 : notification", archived = true)
        val now = millis("2026-12-22 09:00")
        ReminderScheduler.rescheduleAll(prefs, alarms, listOf(note), AlarmSound.MINUTERIE, now, zone)
        // Le rappel simple garde son comportement ; le répété est arrêté.
        assertEquals(listOf(millis("2026-12-30 09:00")), alarms.scheduled.values.toList())
        // Désarchivée : il reprend.
        ReminderScheduler.rescheduleAll(prefs, alarms, listOf(note.copy(archived = false)), AlarmSound.MINUTERIE, now, zone)
        assertEquals(setOf(millis("2026-12-23 08:00"), millis("2026-12-30 09:00")), alarms.scheduled.values.toSet())
        // Archivée de nouveau : son alarme est annulée.
        ReminderScheduler.rescheduleAll(prefs, alarms, listOf(note), AlarmSound.MINUTERIE, now, zone)
        assertEquals(listOf(millis("2026-12-30 09:00")), alarms.scheduled.values.toList())
    }

    // ---- N7 : espaces insécables ----

    @Test
    fun nonBreakingSpacesSplitRepeatPieces() {
        assertEquals(ReminderRepeat.Rule.Days(1), ReminderRepeat.parseRule("chaque\u00A0jour"))
        assertEquals(ReminderRepeat.Rule.Weekly(setOf(1, 4)), ReminderRepeat.parseRule("chaque\u202Flundi et\u00A0jeudi"))
        assertEquals(java.time.LocalDate.of(2027, 1, 31), ReminderRepeat.parseUntil("jusqu'au\u00A02027-01-31"))
    }

    // ---- S3, N6, N9 : « Arrêter » depuis la notification ----

    @Test
    fun stopFromTheNotificationWritesOnceReschedulesAndSyncs() = runBlocking {
        val repository = NoteRepository(MemoryNoteDao(), { "device" }, {})
        val content = "Vitamines\r\nrappel 2026-12-21 07:00 : notification, chaque jour\r\nà jeun"
        repository.createNote(content = content, uuid = "v")
        val prefs = FakeSharedPreferences()
        val alarms = FakeAlarms()
        val now = millis("2026-12-22 09:00")
        ReminderScheduler.sync(prefs, alarms, "v", "Vitamines", content, AlarmSound.MINUTERIE, now, zone)
        assertEquals(1, alarms.scheduled.size)
        var syncs = 0
        var notFound = 0
        val outcome = ReminderScheduler.handleStopRepeat(repository, prefs, alarms, "v", "2026-12-21 07:00", { syncs++ }, { notFound++ }, now, zone)
        assertTrue(outcome is RepeatStop.Outcome.Stopped)
        // Fins de ligne Windows gardées.
        assertEquals("Vitamines\r\nrappel 2026-12-21 07:00 : notification\r\nà jeun", repository.getNoteByUuid("v")!!.content)
        assertTrue("l'alarme du rappel répété est annulée", alarms.scheduled.isEmpty())
        assertEquals(1, syncs)
        assertEquals(0, notFound)
        // Déjà arrêté : rien.
        assertSame(RepeatStop.Outcome.AlreadyStopped,
            ReminderScheduler.handleStopRepeat(repository, prefs, alarms, "v", "2026-12-21 07:00", { syncs++ }, { notFound++ }, now, zone))
        assertEquals(1, syncs)
    }

    @Test
    fun stopOnADeletedOrVaultNoteWritesNothingAndSaysSo() = runBlocking {
        val repository = NoteRepository(MemoryNoteDao(), { "device" }, {})
        val content = "rappel 2026-12-21 07:00 : notification, chaque jour"
        val deleted = repository.createNote(content = content, uuid = "d")
        repository.deleteNote(deleted)
        repository.createNote(content = "vault\n$content", keyword = "vault", uuid = "s")
        var notFound = 0
        var syncs = 0
        for (uuid in listOf("d", "s", "missing")) {
            assertSame(RepeatStop.Outcome.NotFound, ReminderScheduler.handleStopRepeat(
                repository, FakeSharedPreferences(), FakeAlarms(), uuid, "2026-12-21 07:00", { syncs++ }, { notFound++ }))
        }
        assertEquals(3, notFound)
        assertEquals(0, syncs)
        assertEquals(content, repository.getNoteByUuid("d")!!.content)
    }
}
