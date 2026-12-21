package be.cobaltfilms.alphanote.timer

import be.cobaltfilms.alphanote.data.MemoryNoteDao
import be.cobaltfilms.alphanote.data.NoteRepository
import be.cobaltfilms.alphanote.reminders.RepeatStop
import be.cobaltfilms.alphanote.services.FakeSharedPreferences
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.time.LocalDateTime
import java.time.ZoneId
import java.util.TimeZone

/**
 * Relecture des alarmes répétées (21 décembre 2026) : ligne « répéter »,
 * désarmements à la main, réarmement après sonnerie, bouton de la notification.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class TimerRepeatReviewTest {
    private lateinit var prefs: FakeSharedPreferences
    private lateinit var registry: TimerRegistry
    private val brussels = ZoneId.of("Europe/Brussels")
    private var savedZone: TimeZone? = null

    @Before
    fun setUp() {
        Dispatchers.setMain(StandardTestDispatcher())
        prefs = FakeSharedPreferences()
        registry = TimerRegistry().apply { preferences = prefs; cancelSystemAlarm = {} }
        savedZone = TimeZone.getDefault()
        TimeZone.setDefault(TimeZone.getTimeZone(brussels))
    }

    @After
    fun tearDown() {
        Dispatchers.resetMain()
        TimeZone.setDefault(savedZone)
    }

    private fun millis(text: String) = LocalDateTime.parse(text.replace(' ', 'T')).atZone(brussels).toInstant().toEpochMilli()

    // ---- S6 : la ligne « répéter » ----

    @Test
    fun repeatLineIsReadInAnyCaseAndAccent() {
        val all = (1..7).toSet()
        assertEquals(all, TimerRegistry.alarmRepeatDays("timer\nalarm 07:00\nrépéter : chaque jour"))
        assertEquals(all, TimerRegistry.alarmRepeatDays("timer\nalarm 07:00\nRÉPÉTER : Chaque Jour"))
        assertEquals(all, TimerRegistry.alarmRepeatDays("timer\nalarm 07:00\r\nrepeter:chaque jour\r\n"))
        assertEquals(setOf(1, 4), TimerRegistry.alarmRepeatDays("timer\nalarm 06:30\nRépéter :  chaque lundi et jeudi"))
        // Ancienne forme encore lue.
        assertEquals(all, TimerRegistry.alarmRepeatDays("timer\nalarm 07:00 chaque jour"))
        // Seulement chaque jour ou des jours de la semaine.
        assertNull(TimerRegistry.alarmRepeatDays("timer\nalarm 07:00\nrépéter : chaque mois"))
        assertNull(TimerRegistry.alarmRepeatDays("timer\nalarm 07:00\nrépéter : tous les 2 jours"))
        assertNull(TimerRegistry.alarmRepeatDays("timer\nalarm 07:00\nrépéter : chaque semaine"))
        // Pas une alarme : rien.
        assertNull(TimerRegistry.alarmRepeatDays("timer\ncountdown 5:00\nrépéter : chaque jour"))
    }

    @Test
    fun changingTheTimeLeavesTheRepeatLineAlone() {
        val content = "timer: Réveil\nalarm 07:00\nrépéter : chaque jour\nnotes"
        assertEquals("timer: Réveil\nalarm 07:30\nrépéter : chaque jour\nnotes",
            TimerRegistry.contentWithTimerLine(content, TimerSession.Mode.ALARM, 7 * 3600 + 1800))
        // Ancienne forme : les jours restent sur la ligne.
        assertEquals("timer\nalarm 07:30 chaque jour",
            TimerRegistry.contentWithTimerLine("timer\nalarm 07:00 chaque jour", TimerSession.Mode.ALARM, 7 * 3600 + 1800))
        assertEquals("timer: Réveil\nalarm 07:00\nnotes", TimerRegistry.withoutAlarmRepeat(content))
        assertEquals("timer\nalarm 07:00\r\nfin", TimerRegistry.withoutAlarmRepeat("timer\nalarm 07:00 chaque jour\r\nfin"))
        assertNull(TimerRegistry.withoutAlarmRepeat("timer\nalarm 07:00"))
    }

    @Test
    fun theBarWritesTheRepeatOnItsOwnLine() {
        assertEquals("répéter : chaque jour", TimerRegistry.repeatLineText((1..7).toSet()))
        assertEquals("répéter : chaque lundi et jeudi", TimerRegistry.repeatLineText(setOf(4, 1)))
    }

    // ---- S2 : une seule note ne fait pas oublier les autres désarmements ----

    @Test
    fun aPartialMapKeepsTheOtherNotesDisarmed() {
        val notes = mapOf("a" to "timer\nalarm 07:00\nrépéter : chaque jour", "b" to "timer\nalarm 08:00\nrépéter : chaque jour")
        registry.applyRepeats(notes)
        registry.liveSession("a")!!.toggle()
        registry.liveSession("b")!!.toggle()
        // Arrêt depuis la notification de « a » : seule « a » est relue.
        registry.applyRepeats(mapOf("a" to "timer\nalarm 07:00"), complete = false)
        // Relecture complète (synchro) : « b » reste désarmée.
        registry.applyRepeats(mapOf("a" to "timer\nalarm 07:00", "b" to notes.getValue("b")))
        assertEquals(TimerSession.State.STOPPED, registry.liveSession("b")!!.state)
    }

    // ---- S4 : remise à zéro, désarmement, armement à la main ----

    @Test
    fun resetKeepsTheDaysAndTheResetButtonDisarmsByHand() {
        val content = "timer\nalarm 07:00\nrépéter : chaque jour"
        registry.applyRepeats(mapOf("w" to content))
        val session = registry.liveSession("w")!!
        // Bouton « Réinitialiser » (TimerNoteView) : désarmée à la main, jours gardés.
        session.disarm()
        assertEquals(TimerSession.State.STOPPED, session.state)
        assertEquals((1..7).toSet(), session.repeatDays)
        registry.applyRepeats(mapOf("w" to content))
        assertEquals("désarmée à la main : la synchro ne la réarme pas", TimerSession.State.STOPPED, session.state)
        // reset() seul garde aussi les jours.
        session.reset()
        assertEquals((1..7).toSet(), session.repeatDays)
        // Armée à la main : elle se répète, et le désarmement est oublié.
        session.toggle()
        assertEquals(TimerSession.State.RUNNING, session.state)
        assertEquals((1..7).toSet(), session.repeatDays)
        assertEquals((1..7).toSet(), registry.stored()["w"]?.repeatDays)
        session.disarm()
        session.toggle()
        registry.applyRepeats(mapOf("w" to content))
        assertEquals(TimerSession.State.RUNNING, session.state)
    }

    @Test
    fun manualArmOfANoteThatSaysRepeatArmsRepeating() {
        val session = registry.session("n", TimerSession.Mode.ALARM, 7 * 3600)
        // L'écran de la note adopte le réglage, jours compris.
        session.adoptNoteSetting(TimerSession.Mode.ALARM, 7 * 3600, TimerRegistry.alarmRepeatDays("timer\nalarm 07:00\nrépéter : chaque lundi"))
        assertEquals(setOf(1), session.repeatDays)
        session.toggle()
        assertEquals(TimerSession.State.RUNNING, session.state)
        assertEquals(setOf(1), registry.stored()["n"]?.repeatDays)
        // La répétition retirée de la note : réglage adopté sans jours (à l'arrêt).
        session.disarm()
        session.adoptNoteSetting(TimerSession.Mode.ALARM, 7 * 3600, null)
        assertNull(session.repeatDays)
    }

    // ---- S5 : une session vivante s'est réarmée elle-même ----

    @Test
    fun rearmFiredLeavesALiveSessionAlone() {
        registry.applyRepeats(mapOf("w" to "timer\nalarm 07:00\nrépéter : chaque jour"))
        assertNull(registry.rearmFired("w"))
    }

    // ---- N1 : jamais la même occurrence ----

    @Test
    fun rearmCountsFromThePlannedTimePlusThirtySeconds() {
        val all = (1..7).toSet()
        val planned = millis("2026-12-22 07:00")
        // Sonnée une seconde en avance : la suivante est demain, pas dans une seconde.
        val early = planned - 1_000
        assertEquals(millis("2026-12-23 07:00"), early + (TimerSession.rearmTarget(7 * 3600, all, planned, early, brussels) * 1000).toLong())
        // À l'heure pile.
        assertEquals(millis("2026-12-23 07:00"), planned + (TimerSession.rearmTarget(7 * 3600, all, planned, planned, brussels) * 1000).toLong())
        // En retard de deux minutes (alarme approchée).
        val late = planned + 120_000
        assertEquals(millis("2026-12-23 07:00"), late + (TimerSession.rearmTarget(7 * 3600, all, planned, late, brussels) * 1000).toLong())
        // Lundi et jeudi : du mardi 22 au jeudi 24.
        assertEquals(millis("2026-12-24 07:00"), early + (TimerSession.rearmTarget(7 * 3600, setOf(1, 4), planned, early, brussels) * 1000).toLong())
    }

    @Test
    fun recordFiredRearmsAtTheExactNextOccurrence() {
        val planned = millis("2026-12-22 07:00")
        val armedAt = millis("2026-12-21 20:00")
        val snapshot = JSONObject().put("mode", "ALARM").put("state", "RUNNING").put("target", (planned - armedAt) / 1000.0)
            .put("elapsed", 0.0).put("runStart", armedAt).put("alarmTime", 7 * 3600).put("repeatDays", JSONArray(listOf(1, 2, 3, 4, 5, 6, 7)))
        prefs.edit().putString("timerSessionsV1", JSONObject().put("w", snapshot).toString()).apply()
        val firedAt = planned - 1_000
        registry.recordFired("w", firedAt)
        val saved = registry.stored()["w"]!!
        assertEquals(firedAt, saved.runStartMillis)
        assertEquals(millis("2026-12-23 07:00"), firedAt + (saved.targetSeconds * 1000).toLong())
    }

    // ---- N4 : tic d'affichage ----

    @Test
    fun tickRelaxesFarFromTheEnd() {
        assertEquals(1_000L, TimerSession.tickDelayMillis(3600.0))
        assertEquals(100L, TimerSession.tickDelayMillis(30.0))
        assertEquals(100L, TimerSession.tickDelayMillis(null))
    }

    // ---- S3, N6, N9 : « Arrêter la répétition » depuis la notification ----

    @Test
    fun stopFromTheNotificationWritesOnceDisarmsOnlyThatNoteAndSyncs() = runBlocking {
        val repository = NoteRepository(MemoryNoteDao(), { "device" }, {})
        val note = repository.createNote(content = "timer: Réveil\nalarm 07:00\nrépéter : chaque jour", uuid = "w")
        registry.applyRepeats(mapOf("w" to note.content, "other" to "timer\nalarm 08:00\nrépéter : chaque jour"))
        registry.liveSession("other")!!.toggle()
        var syncs = 0
        var notFound = 0
        val outcome = TimerAlarms.handleStopRepeat(repository, registry, "w", { syncs++ }, { notFound++ })
        assertTrue(outcome is RepeatStop.Outcome.Stopped)
        assertEquals("timer: Réveil\nalarm 07:00", repository.getNoteByUuid("w")!!.content)
        assertEquals(1, syncs)
        assertEquals(0, notFound)
        val session = registry.liveSession("w")!!
        assertEquals(TimerSession.State.STOPPED, session.state)
        assertNull(session.repeatDays)
        // L'autre note reste désarmée à la main.
        registry.applyRepeats(mapOf("w" to "timer: Réveil\nalarm 07:00", "other" to "timer\nalarm 08:00\nrépéter : chaque jour"))
        assertEquals(TimerSession.State.STOPPED, registry.liveSession("other")!!.state)
        // Déjà arrêtée : rien n'est écrit, pas de synchro.
        assertSame(RepeatStop.Outcome.AlreadyStopped, TimerAlarms.handleStopRepeat(repository, registry, "w", { syncs++ }, { notFound++ }))
        assertEquals(1, syncs)
    }

    @Test
    fun stopOnADeletedNoteWritesNothingAndSaysSo() = runBlocking {
        val repository = NoteRepository(MemoryNoteDao(), { "device" }, {})
        val note = repository.createNote(content = "timer\nalarm 07:00\nrépéter : chaque jour", uuid = "gone")
        repository.deleteNote(note)
        var notFound = 0
        var syncs = 0
        assertSame(RepeatStop.Outcome.NotFound, TimerAlarms.handleStopRepeat(repository, registry, "gone", { syncs++ }, { notFound++ }))
        assertEquals(1, notFound)
        assertEquals(0, syncs)
        assertEquals(note.content, repository.getNoteByUuid("gone")!!.content)
        assertNull(TimerAlarms.stopRepeat(repository, "gone"))
    }
}
