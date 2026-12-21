package be.cobaltfilms.alphanote.reminders

import be.cobaltfilms.alphanote.data.MemoryNoteDao
import be.cobaltfilms.alphanote.data.NoteRepository
import be.cobaltfilms.alphanote.domain.Reminder
import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.services.FakeSharedPreferences
import be.cobaltfilms.alphanote.timer.AlarmSound
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDateTime
import java.time.ZoneId

/**
 * Rappels répétés sur Android : une seule alarme exacte, pour la prochaine
 * occurrence, réarmée quand elle sonne ; au redémarrage, seule la dernière
 * occurrence manquée est dite ; « Arrêter » retire la répétition de la note.
 */
class ReminderRepeatSchedulingTest {
    private val zone = ZoneId.of("Europe/Brussels")

    private class FakeAlarms : ReminderAlarms {
        val scheduled = mutableMapOf<Pair<String, Int>, Long>()
        val reminders = mutableMapOf<Pair<String, Int>, Reminder>()
        override fun cancel(noteUUID: String, code: Int) { scheduled.remove(noteUUID to code); reminders.remove(noteUUID to code) }
        override fun schedule(noteUUID: String, code: Int, title: String, reminder: Reminder, sound: AlarmSound, atMillis: Long) {
            scheduled[noteUUID to code] = atMillis
            reminders[noteUUID to code] = reminder
        }
        override fun isArmed(noteUUID: String, code: Int) = (noteUUID to code) in scheduled
    }

    private fun millis(text: String) = LocalDateTime.parse(text.replace(' ', 'T')).atZone(zone).toInstant().toEpochMilli()
    private val note = Note(uuid = "n1", content = "Vitamines\nrappel 2026-12-21 08:00 : notification, sonnerie, chaque jour")

    private fun sync(prefs: FakeSharedPreferences, alarms: FakeAlarms, now: String, content: String = note.content) =
        ReminderScheduler.sync(prefs, alarms, "n1", "Vitamines", content, AlarmSound.MINUTERIE, millis(now), zone)

    @Test
    fun oneAlarmForTheNextOccurrenceRearmedWhenItRings() {
        val prefs = FakeSharedPreferences()
        val alarms = FakeAlarms()
        sync(prefs, alarms, "2026-12-22 09:00")
        assertEquals(listOf(millis("2026-12-23 08:00")), alarms.scheduled.values.toList())
        // L'alarme porte l'ancre : la notification aura « Arrêter ».
        val armed = alarms.reminders.values.single()
        assertEquals("2026-12-21 08:00", armed.anchorStamp)
        assertEquals(LocalDateTime.parse("2026-12-23T08:00"), armed.at)
        assertEquals(listOf("Arrêter"), ReminderScheduler.actions(armed.anchorStamp))
        // Elle sonne (le récepteur l'enregistre), puis la suivante est armée.
        val code = alarms.scheduled.keys.single().second
        ReminderScheduler.recordFired(prefs, "n1", code)
        alarms.scheduled.clear()
        sync(prefs, alarms, "2026-12-23 08:00")
        assertEquals(listOf(millis("2026-12-24 08:00")), alarms.scheduled.values.toList())
    }

    @Test
    fun aSimpleReminderHasNoStopButton() {
        assertEquals(emptyList<String>(), ReminderScheduler.actions(null))
        val alarms = FakeAlarms()
        sync(FakeSharedPreferences(), alarms, "2026-12-20 09:00", "rappel 2026-12-21 08:00 : notification")
        assertNull(alarms.reminders.values.single().repeating)
    }

    @Test
    fun aWeekOffSaysOnlyTheLastOccurrenceThenArmsTheNext() {
        val prefs = FakeSharedPreferences()
        val alarms = FakeAlarms()
        sync(prefs, alarms, "2026-12-20 09:00")
        assertEquals(listOf(millis("2026-12-21 08:00")), alarms.scheduled.values.toList())
        // Téléphone éteint une semaine : AlarmManager a tout oublié.
        val missed = ReminderScheduler.takeMissed(prefs, listOf(note), millis("2026-12-27 12:00"), zone)
        assertEquals(listOf(LocalDateTime.parse("2026-12-27T08:00")), missed.map { it.reminder.at })
        // Une seule fois.
        assertTrue(ReminderScheduler.takeMissed(prefs, listOf(note), millis("2026-12-27 12:00"), zone).isEmpty())
        alarms.scheduled.clear()
        ReminderScheduler.rescheduleAll(prefs, alarms, listOf(note), AlarmSound.MINUTERIE, millis("2026-12-27 12:00"), zone)
        assertEquals(listOf(millis("2026-12-28 08:00")), alarms.scheduled.values.toList())
    }

    @Test
    fun anAlarmStillArmedAtLaunchIsNotMissed() {
        val prefs = FakeSharedPreferences()
        val alarms = FakeAlarms()
        sync(prefs, alarms, "2026-12-20 09:00")
        assertTrue(ReminderScheduler.takeMissedAtLaunch(prefs, alarms, listOf(note), millis("2026-12-21 08:01"), zone).isEmpty())
    }

    @Test
    fun stopRemovesTheRepeatFromTheNoteAndDisarms() = runBlocking {
        val repository = NoteRepository(MemoryNoteDao(), { "device" }, {})
        val created = repository.createNote(content = note.content, uuid = "n1")
        val updated = ReminderScheduler.stopRepeat(repository, created.uuid, "2026-12-21 08:00")
        assertEquals("Vitamines\nrappel 2026-12-21 08:00 : notification, sonnerie", updated?.content)
        assertEquals(updated?.content, repository.getNoteByUuid("n1")?.content)
        // Déjà arrêté (ici ou sur un autre appareil) : rien à écrire.
        assertNull(ReminderScheduler.stopRepeat(repository, created.uuid, "2026-12-21 08:00"))
        // Reprogrammé d'après le nouveau texte : l'ancre est passée, plus rien ne sonne.
        val prefs = FakeSharedPreferences()
        val alarms = FakeAlarms()
        sync(prefs, alarms, "2026-12-22 09:00")
        assertEquals(1, alarms.scheduled.size)
        sync(prefs, alarms, "2026-12-22 09:00", updated!!.content)
        assertTrue(alarms.scheduled.isEmpty())
        assertTrue(prefs.values.keys.none { it.startsWith("armed_") || it.startsWith("codes_") })
    }
}
