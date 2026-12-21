package be.cobaltfilms.alphanote.reminders

import be.cobaltfilms.alphanote.domain.Reminder
import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.services.FakeSharedPreferences
import be.cobaltfilms.alphanote.timer.AlarmSound
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter

/**
 * Programmation des rappels : alarmes des notes supprimées ou changées
 * ailleurs annulées, pas de clé vide par note. Mêmes scénarios que
 * TimerReminderSchedulingTests.swift (rescheduleAll).
 */
class ReminderSchedulerTest {
    private val zone = ZoneId.of("Europe/Brussels")
    private val now = LocalDateTime.of(2026, 12, 20, 8, 0)
    private val nowMillis = now.atZone(zone).toInstant().toEpochMilli()
    private val stamp = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm")

    /** AlarmManager factice : les alarmes programmées, par note et code. */
    private class FakeAlarms : ReminderAlarms {
        val scheduled = mutableMapOf<Pair<String, Int>, Long>()
        /** Titre que la notification montrera, écran verrouillé compris. */
        val titles = mutableMapOf<Pair<String, Int>, String>()
        override fun cancel(noteUUID: String, code: Int) { scheduled.remove(noteUUID to code); titles.remove(noteUUID to code) }
        override fun schedule(noteUUID: String, code: Int, title: String, reminder: Reminder, sound: AlarmSound, atMillis: Long) {
            scheduled[noteUUID to code] = atMillis
            titles[noteUUID to code] = title
        }
        fun notes() = scheduled.keys.map { it.first }.toSet()
        override fun isArmed(noteUUID: String, code: Int) = (noteUUID to code) in scheduled
    }

    private fun note(uuid: String, daysAhead: Long, text: String = "Dentiste") =
        Note(uuid = uuid, content = "$text\nrappel ${now.plusDays(daysAhead).format(stamp)} : notification, sonnerie")

    @Test
    fun rescheduleAllCancelsRemindersOfNotesDeletedOrChangedElsewhere() {
        val prefs = FakeSharedPreferences()
        val alarms = FakeAlarms()
        val kept = note("note-kept", 2)
        ReminderScheduler.rescheduleAll(prefs, alarms, listOf(kept, note("note-deleted", 2), note("note-edited", 4)),
            AlarmSound.MINUTERIE, nowMillis, zone)
        assertEquals(setOf("note-kept", "note-deleted", "note-edited"), alarms.notes())

        // Synchro : « note-deleted » a disparu, « note-edited » n'a plus sa ligne de rappel.
        ReminderScheduler.rescheduleAll(prefs, alarms, listOf(kept, Note(uuid = "note-edited", content = "Dentiste (annulé)")),
            AlarmSound.MINUTERIE, nowMillis, zone)
        assertEquals(setOf("note-kept"), alarms.notes())
        assertEquals(setOf("codes_note-kept", "sound"), prefs.values.keys)
    }

    @Test
    fun aNoteWithoutReminderLeavesNoEntry() {
        val prefs = FakeSharedPreferences()
        val alarms = FakeAlarms()
        ReminderScheduler.sync(prefs, alarms, "plain", "Courses", "Courses\npain", AlarmSound.MINUTERIE, nowMillis, zone)
        assertTrue(prefs.values.isEmpty())

        ReminderScheduler.sync(prefs, alarms, "dentist", "Dentiste", note("dentist", 1).content, AlarmSound.MINUTERIE, nowMillis, zone)
        assertEquals(setOf("codes_dentist", "sound"), prefs.values.keys)
        // Rappel retiré : la clé part avec lui.
        ReminderScheduler.sync(prefs, alarms, "dentist", "Dentiste", "Dentiste", AlarmSound.MINUTERIE, nowMillis, zone)
        assertFalse(prefs.values.containsKey("codes_dentist"))
        assertTrue(alarms.scheduled.isEmpty())
    }

    /**
     * Une note mise au coffre (ici ou sur un autre appareil, reçue par
     * synchro) perd ses rappels : son titre, tiré de son texte, ne reste pas
     * programmé pour l'écran verrouillé. Même scénario que
     * TimerReminderSchedulingTests.testVaultNoteKeepsNoReminderOnTheLockScreen.
     */
    @Test
    fun vaultNoteKeepsNoReminderOnTheLockScreen() {
        val prefs = FakeSharedPreferences()
        val alarms = FakeAlarms()
        val plain = note("note-a", 2)
        ReminderScheduler.rescheduleAll(prefs, alarms, listOf(plain), AlarmSound.MINUTERIE, nowMillis, zone)
        assertEquals(listOf("Dentiste"), alarms.titles.values.toList())

        val vault = plain.copy(content = "vault\n" + plain.content, keyword = "vault")
        assertTrue(vault.isVault)
        ReminderScheduler.rescheduleAll(prefs, alarms, listOf(vault), AlarmSound.MINUTERIE, nowMillis, zone)
        assertTrue("le texte d'une note du coffre ne s'affiche jamais", alarms.scheduled.isEmpty())
        assertTrue(alarms.titles.isEmpty())
        assertFalse(prefs.values.containsKey("codes_note-a"))
    }

    /**
     * Une sauvegarde ou une synchro juste après l'heure d'un rappel n'annule
     * pas son alarme, qui n'a peut-être pas encore sonné (approchée et
     * retardée de quelques minutes, ou en cours de livraison) : comme sur Mac
     * et iPhone, seules les alarmes des rappels retirés du texte sont annulées.
     * Même scénario que TimerReminderSchedulingTests.testASyncJustAfterTheReminderTimeKeepsItsNotification.
     */
    @Test
    fun aSyncJustAfterTheReminderTimeDoesNotCancelItsAlarm() {
        val prefs = FakeSharedPreferences()
        val alarms = FakeAlarms()
        val content = "Dentiste\nrappel 2026-12-20 09:00 : notification, sonnerie"
        ReminderScheduler.sync(prefs, alarms, "n", "Dentiste", content, AlarmSound.MINUTERIE, nowMillis, zone)
        assertEquals(1, alarms.scheduled.size)

        val nine = LocalDateTime.of(2026, 12, 20, 9, 0).atZone(zone).toInstant().toEpochMilli()
        // Synchro deux minutes après 9h : l'alarme n'est pas encore arrivée.
        ReminderScheduler.sync(prefs, alarms, "n", "Dentiste", content + "\npain", AlarmSound.MINUTERIE, nine + 120_000, zone)
        ReminderScheduler.rescheduleAll(prefs, alarms, listOf(Note(uuid = "n", content = content)), AlarmSound.MINUTERIE, nine + 180_000, zone)
        assertEquals("pas annulée : elle sonnera", 1, alarms.scheduled.size)
        // Des heures plus tard, elle a sonné : le rappel passé n'est plus suivi.
        ReminderScheduler.sync(prefs, alarms, "n", "Dentiste", content, AlarmSound.MINUTERIE, nine + 3 * 3_600_000, zone)
        assertFalse(prefs.values.containsKey("codes_n"))

        // Rappel retiré du texte juste après son heure : là, l'alarme est annulée.
        ReminderScheduler.sync(prefs, alarms, "m", "Dentiste", content, AlarmSound.MINUTERIE, nowMillis, zone)
        assertEquals(setOf("m"), alarms.notes())
        ReminderScheduler.sync(prefs, alarms, "m", "Dentiste", "Dentiste", AlarmSound.MINUTERIE, nine + 60_000, zone)
        assertTrue(alarms.scheduled.isEmpty())
        assertFalse(prefs.values.containsKey("codes_m"))
    }

    /**
     * Téléphone éteint à l'heure d'un rappel : AlarmManager l'a oublié au
     * redémarrage, et un rappel passé n'est pas reprogrammé. Il est dit une
     * fois au redémarrage, pas celui qui a sonné avant l'arrêt, ni celui
     * d'une note du coffre (son titre n'a rien à faire sur l'écran verrouillé).
     */
    @Test
    fun remindersDueWhileThePhoneWasOffAreReportedOnceAtRestart() {
        val prefs = FakeSharedPreferences()
        val alarms = FakeAlarms()
        val rang = Note(uuid = "rang", content = "Pharmacie\nrappel ${now.plusHours(1).format(stamp)} : notification")
        val missed = Note(uuid = "missed", content = "Dentiste\nrappel ${now.plusHours(2).format(stamp)} : notification, sonnerie")
        val later = note("later", 3)
        val notes = listOf(rang, missed, later)
        ReminderScheduler.rescheduleAll(prefs, alarms, notes, AlarmSound.MINUTERIE, nowMillis, zone)
        // « rang » sonne à l'heure ; le téléphone s'éteint avant celle de « missed ».
        ReminderScheduler.recordFired(prefs, "rang", alarms.scheduled.keys.single { it.first == "rang" }.second)

        // Redémarrage : AlarmManager a tout oublié.
        alarms.scheduled.clear()
        val boot = now.plusHours(5).atZone(zone).toInstant().toEpochMilli()
        val vault = Note(uuid = "missed", content = missed.content, keyword = "vault")
        assertTrue("coffre : jamais dit", ReminderScheduler.takeMissed(prefs, listOf(vault), boot, zone).isEmpty())
        val reported = ReminderScheduler.takeMissed(prefs, notes, boot, zone)
        assertEquals(listOf("missed"), reported.map { it.noteUUID })
        assertEquals("Dentiste", reported.single().title)
        assertEquals(now.plusHours(2), reported.single().reminder.at)

        // Reprogrammé au même redémarrage, puis un second redémarrage : rien de nouveau.
        ReminderScheduler.rescheduleAll(prefs, alarms, notes, AlarmSound.MINUTERIE, boot, zone)
        assertTrue(ReminderScheduler.takeMissed(prefs, notes, boot + 60_000, zone).isEmpty())
        assertEquals(setOf("later"), alarms.notes())
    }

    /**
     * w5-a4 (w2-t9) : app arrêtée de force, sans redémarrage. Android a annulé
     * ses alarmes ; au lancement suivant, le rappel passé entre-temps est dit
     * une fois, comme après un redémarrage (avant : gardé ou oublié sans un mot).
     */
    @Test
    fun remindersDueWhileTheAppWasForceStoppedAreReportedOnceAtLaunch() {
        val prefs = FakeSharedPreferences()
        val alarms = FakeAlarms()
        val missed = Note(uuid = "missed", content = "Dentiste\nrappel ${now.plusHours(2).format(stamp)} : notification, sonnerie")
        val later = note("later", 3)
        val notes = listOf(missed, later)
        ReminderScheduler.rescheduleAll(prefs, alarms, notes, AlarmSound.MINUTERIE, nowMillis, zone)

        // Arrêt forcé : plus aucune alarme de l'app, mais pas de redémarrage du téléphone.
        alarms.scheduled.clear()
        // Relancée 30 minutes après l'heure (dans le délai de grâce : avant, le rappel restait suivi sans sonner).
        val launch = now.plusHours(2).plusMinutes(30).atZone(zone).toInstant().toEpochMilli()
        val reported = ReminderScheduler.takeMissedAtLaunch(prefs, alarms, notes, launch, zone)
        assertEquals(listOf("missed"), reported.map { it.noteUUID })
        assertEquals("Dentiste", reported.single().title)

        // Reprogrammé à ce lancement, puis un second lancement : rien de nouveau.
        ReminderScheduler.rescheduleAll(prefs, alarms, notes, AlarmSound.MINUTERIE, launch, zone)
        assertTrue(ReminderScheduler.takeMissedAtLaunch(prefs, alarms, notes, launch + 60_000, zone).isEmpty())
        assertEquals(setOf("later"), alarms.notes())
    }

    /**
     * App relancée sans arrêt forcé (processus tué par le système) : l'alarme
     * d'un rappel dont l'heure vient de passer est encore armée (approchée,
     * en retard de quelques minutes). Elle sonnera : elle n'est pas dite manquée.
     */
    @Test
    fun aReminderWhoseAlarmIsStillArmedIsNotReportedAtLaunch() {
        val prefs = FakeSharedPreferences()
        val alarms = FakeAlarms()
        val soon = Note(uuid = "soon", content = "Pharmacie\nrappel ${now.plusHours(1).format(stamp)} : notification")
        ReminderScheduler.rescheduleAll(prefs, alarms, listOf(soon), AlarmSound.MINUTERIE, nowMillis, zone)
        val launch = now.plusHours(1).plusMinutes(2).atZone(zone).toInstant().toEpochMilli()
        assertTrue(ReminderScheduler.takeMissedAtLaunch(prefs, alarms, listOf(soon), launch, zone).isEmpty())
        assertTrue("toujours suivi", prefs.values.containsKey("codes_soon"))
    }

    /** Le texte de la notification : l'heure, et le jour quand ce n'est pas aujourd'hui. */
    @Test
    fun missedReminderTextSaysWhen() {
        assertEquals("Rappel de 10:00 manqué — le téléphone était éteint",
            ReminderScheduler.missedText(LocalDateTime.of(2026, 12, 20, 10, 0), now.toLocalDate()))
        assertEquals("Rappel du 19 décembre à 09:05 manqué — le téléphone était éteint",
            ReminderScheduler.missedText(LocalDateTime.of(2026, 12, 19, 9, 5), now.toLocalDate()))
        // Au lancement de l'app (arrêtée de force) : la cause dite est l'app, pas le téléphone.
        assertEquals("Rappel de 10:00 manqué — AlphaNote était arrêtée",
            ReminderScheduler.missedText(LocalDateTime.of(2026, 12, 20, 10, 0), now.toLocalDate(), atLaunch = true))
    }

    /** Heure sautée au passage à l'heure d'été : le rappel sonne décalé d'autant, comme sur Mac. */
    @Test
    fun skippedHourRingsShiftedLikeOnTheMac() {
        val prefs = FakeSharedPreferences()
        val alarms = FakeAlarms()
        val before = LocalDateTime.of(2026, 3, 28, 12, 0).atZone(zone).toInstant().toEpochMilli()
        ReminderScheduler.sync(prefs, alarms, "n", "", "rappel 2026-03-29 02:30 : notification", AlarmSound.MINUTERIE, before, zone)
        val expected = java.time.OffsetDateTime.parse("2026-03-29T03:30+02:00").toInstant().toEpochMilli()
        assertEquals(listOf(expected), alarms.scheduled.values.toList())
    }
}
