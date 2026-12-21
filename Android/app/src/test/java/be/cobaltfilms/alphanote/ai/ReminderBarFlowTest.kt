package be.cobaltfilms.alphanote.ai

import be.cobaltfilms.alphanote.domain.Reminder
import be.cobaltfilms.alphanote.domain.ReminderRequest
import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.reminders.ReminderAlarms
import be.cobaltfilms.alphanote.reminders.ReminderScheduler
import be.cobaltfilms.alphanote.services.FakeSharedPreferences
import be.cobaltfilms.alphanote.timer.AlarmSound
import be.cobaltfilms.alphanote.ui.screens.NoteViewModel
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDateTime
import java.time.ZoneId

/**
 * La question « à quelle heure ? » de la barre, branchée comme dans
 * NoteViewModel ([ReminderBarFlow] sur une [CommandBarSession]) : notes en
 * mémoire, et les alarmes par ReminderScheduler.sync sur un AlarmManager
 * factice, comme le font les notes de NoteViewModel (créer programme,
 * supprimer désarme).
 */
class ReminderBarFlowTest {
    private val zone = ZoneId.of("Europe/Brussels")
    private val now = LocalDateTime.of(2030, 12, 20, 8, 0)
    private val nowMillis = now.atZone(zone).toInstant().toEpochMilli()

    private class FakeAlarms : ReminderAlarms {
        val scheduled = mutableMapOf<Pair<String, Int>, Long>()
        override fun cancel(noteUUID: String, code: Int) { scheduled.remove(noteUUID to code) }
        override fun schedule(noteUUID: String, code: Int, title: String, reminder: Reminder, sound: AlarmSound, atMillis: Long) {
            scheduled[noteUUID to code] = atMillis
        }
        override fun isArmed(noteUUID: String, code: Int) = (noteUUID to code) in scheduled
    }

    /** Les notes de NoteViewModel : chaque écriture resynchronise les rappels de la note. */
    private inner class Memory : BarNotes {
        val notes = linkedMapOf<Long, Note>()
        val prefs = FakeSharedPreferences()
        val alarms = FakeAlarms()
        private var nextId = 100L

        private fun sync(note: Note, content: String) =
            ReminderScheduler.sync(prefs, alarms, note.uuid, note.effectiveTitle, content, AlarmSound.MINUTERIE, nowMillis, zone)

        override suspend fun all(): List<Note> = notes.values.toList()
        override suspend fun update(note: Note, content: String): Note =
            note.copy(content = content).also { notes[it.id] = it; sync(it, content) }
        override suspend fun create(content: String): Note {
            val id = nextId++
            return Note(id = id, uuid = "uuid-$id", content = content).also { notes[id] = it; sync(it, content) }
        }
        override suspend fun delete(note: Note) { notes.remove(note.id); sync(note, "") }
        override fun isWaitingForVault(id: Long): Boolean = false
        val discarded = mutableListOf<String>()
        override fun discardTimer(uuid: String) { discarded += uuid }
        override fun reopen(id: Long) {}
    }

    /** Ce que fait NoteViewModel.applyReminder pour un rappel daté : une note créée, relevée pour « Annuler ». */
    private suspend fun writeReminder(memory: Memory, session: CommandBarSession, reminder: ReminderRequest.Reminder): BarOutcome {
        session.recorder?.created(memory.create(NoteViewModel.reminderContent(reminder)))
        return BarOutcome("Rappel programmé.", wrote = true)
    }

    private fun question(text: String) = (ReminderRequest.parse(text, now) as ReminderRequest.Ask).question

    /** L'heure manque : la barre demande, rien n'est écrit ni armé, rien à annuler. */
    @Test
    fun missingTimeAsksWithoutWriting() = runBlocking {
        val memory = Memory()
        val session = CommandBarSession(memory)
        val flow = ReminderBarFlow(session)
        val text = "rappelle-moi d'appeler Marc demain"
        val outcome = session.perform(null, text, inbox = false) { flow.ask(text, null, question(text)) }
        assertEquals(BarOutcome.ASKING, outcome)
        assertTrue(memory.notes.isEmpty())
        assertTrue(memory.alarms.scheduled.isEmpty())
        assertNull(session.lastAction)
        assertEquals("Appeler Marc", flow.choices.choice.value?.ask?.text)
    }

    /** Nouvelle demande, note quittée ou changée, dictée : la question disparaît et son bouton ne crée plus rien. */
    @Test
    fun leavingOrANewRequestDismissesTheChoice() = runBlocking {
        val memory = Memory()
        val flow = ReminderBarFlow(CommandBarSession(memory))
        val ask = question("rappel demain : pain")
        val pending = flow.choices.ask("rappel demain : pain", 1L, ask)
        flow.dismiss()
        assertNull(flow.choices.choice.value)
        val result = flow.choose(pending.id, ask.options[0], now) { _, _ -> error("rien ne doit être écrit") }
        assertEquals(ReminderBarFlow.Result.Gone, result)
        assertTrue(memory.notes.isEmpty())
    }

    /** Choisi : le rappel est créé, armé, relevé ; « Annuler » supprime la note et désarme l'alarme. */
    @Test
    fun chosenReminderIsArmedAndUndoDisarmsIt() = runBlocking {
        val memory = Memory()
        val session = CommandBarSession(memory)
        val flow = ReminderBarFlow(session)
        val ask = question("rappel demain : pain")
        val pending = flow.choices.ask("rappel demain : pain", null, ask)
        val at = ask.options[1]
        val result = flow.choose(pending.id, at, now) { _, reminder -> writeReminder(memory, session, reminder) }
        assertTrue("$result", result is ReminderBarFlow.Result.Done && result.outcome.wrote)
        assertNull(flow.choices.choice.value)
        assertEquals(1, memory.notes.size)
        assertEquals(1, memory.alarms.scheduled.size)
        assertEquals(at.atZone(zone).toInstant().toEpochMilli(), memory.alarms.scheduled.values.single())
        // Un second toucher ne crée pas un second rappel.
        assertEquals(ReminderBarFlow.Result.Gone, flow.choose(pending.id, at, now) { _, r -> writeReminder(memory, session, r) })

        assertTrue(session.undo(session.lastAction!!.id).first)
        assertTrue(memory.notes.isEmpty())
        assertTrue(memory.alarms.scheduled.isEmpty())
    }

    /** Heure déjà passée : refusée, rien créé, la question reste pour en choisir une autre. */
    @Test
    fun pastTimeIsRefusedAndTheQuestionStays() = runBlocking {
        val memory = Memory()
        val session = CommandBarSession(memory)
        val flow = ReminderBarFlow(session)
        val ask = question("rappel demain : pain")
        val pending = flow.choices.ask("rappel demain : pain", null, ask)
        val refused = flow.choose(pending.id, now.minusMinutes(5), now) { _, r -> writeReminder(memory, session, r) }
        assertEquals(ReminderBarFlow.Result.Refused("Cette heure est déjà passée : choisis-en une autre."), refused)
        assertEquals(pending, flow.choices.choice.value)
        assertTrue(memory.notes.isEmpty())
        val chosen = flow.choose(pending.id, ask.options[0], now) { _, r -> writeReminder(memory, session, r) }
        assertTrue("$chosen", chosen is ReminderBarFlow.Result.Done)
        assertEquals(1, memory.notes.size)
    }

    // ---- Rappels répétés (21 décembre 2026) ----

    /** « rappel tous les jours : médicaments » : l'heure est demandée, la répétition gardée et écrite ; « Annuler » désarme. */
    @Test
    fun repeatingQuestionKeepsTheRepeatAndUndoDisarms() = runBlocking {
        val memory = Memory()
        val session = CommandBarSession(memory)
        val flow = ReminderBarFlow(session)
        val text = "rappel tous les jours : médicaments"
        val ask = question(text)
        assertEquals("chaque jour", ask.repeating?.text)
        val pending = flow.choices.ask(text, null, ask)
        val result = flow.choose(pending.id, ask.options[0], now) { _, reminder -> writeReminder(memory, session, reminder) }
        assertTrue("$result", result is ReminderBarFlow.Result.Done)
        val written = memory.notes.values.single().content
        assertTrue(written, written.endsWith("rappel 2030-12-20 09:00 : notification, sonnerie, vibration, chaque jour"))
        // Une seule alarme, pour la prochaine occurrence.
        assertEquals(listOf(ask.options[0].atZone(zone).toInstant().toEpochMilli()), memory.alarms.scheduled.values.toList())
        assertTrue(session.undo(session.lastAction!!.id).first)
        assertTrue(memory.notes.isEmpty())
        assertTrue(memory.alarms.scheduled.isEmpty())
    }

    /** Un rappel répété dit avec son heure : écrit tel quel, armé, annulable. */
    @Test
    fun repeatingReminderIsWrittenArmedAndUndone() = runBlocking {
        val memory = Memory()
        val session = CommandBarSession(memory)
        val request = ReminderRequest.parse("rappel chaque lundi et jeudi à 20h : poubelles", now) as ReminderRequest.Reminder
        assertEquals("chaque lundi et jeudi", request.repeating?.text)
        session.perform(null, "poubelles", inbox = false) { writeReminder(memory, session, request) }
        assertEquals("Poubelles\nrappel 2030-12-23 20:00 : notification, sonnerie, vibration, chaque lundi et jeudi",
            memory.notes.values.single().content)
        assertEquals(1, memory.alarms.scheduled.size)
        assertTrue(session.undo(session.lastAction!!.id).first)
        assertTrue(memory.alarms.scheduled.isEmpty())
    }

    /** « réveille-moi tous les jours à 7h » : une note minuteur à alarme répétée ; « Annuler » la retire et oublie son minuteur. */
    @Test
    fun repeatingAlarmNoteAndUndo() = runBlocking {
        val memory = Memory()
        val session = CommandBarSession(memory)
        val alarm = ReminderRequest.parse("réveille-moi tous les jours à 7h", now) as ReminderRequest.Alarm
        val content = NoteViewModel.alarmContent(alarm)
        assertEquals("timer\nalarm 07:00\nrépéter : chaque jour", content)
        assertEquals((1..7).toSet(), be.cobaltfilms.alphanote.timer.TimerRegistry.alarmRepeatDays(content))
        session.perform(null, "réveil", inbox = false) {
            val created = memory.create(content)
            session.recorder?.created(created)
            session.recorder?.armed(created.uuid)
            BarOutcome("Alarme armée.", wrote = true)
        }
        val uuid = memory.notes.values.single().uuid
        assertTrue(session.undo(session.lastAction!!.id).first)
        assertTrue(memory.notes.isEmpty())
        assertEquals(listOf(uuid), memory.discarded)
        assertEquals("timer\nalarm 06:30\nrépéter : chaque lundi et jeudi",
            NoteViewModel.alarmContent(ReminderRequest.Alarm(6 * 3600 + 1800, setOf(4, 1))))
    }
}
