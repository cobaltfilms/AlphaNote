package be.cobaltfilms.alphanote.timer

import be.cobaltfilms.alphanote.ai.NoteMode
import be.cobaltfilms.alphanote.services.FakeSharedPreferences
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.util.TimeZone

/**
 * Minuteurs restaurés au lancement, sessions des notes disparues, réglage de
 * la note repris. Mêmes scénarios que TimerReminderSchedulingTests.swift.
 * Le tic n'avance jamais ici (répartiteur de test jamais lancé).
 */
@OptIn(ExperimentalCoroutinesApi::class)
class TimerRegistryTest {
    private lateinit var prefs: FakeSharedPreferences
    private lateinit var registry: TimerRegistry

    @Before
    fun setUp() {
        Dispatchers.setMain(StandardTestDispatcher())
        prefs = FakeSharedPreferences()
        registry = TimerRegistry().apply { preferences = prefs }
    }

    @After
    fun tearDown() {
        Dispatchers.resetMain()
    }

    private fun running(mode: String, target: Double, startedAgoMillis: Long, alarmTime: Int = 7 * 3600): JSONObject =
        JSONObject().put("mode", mode).put("state", "RUNNING").put("target", target).put("elapsed", 0.0)
            .put("runStart", System.currentTimeMillis() - startedAgoMillis).put("alarmTime", alarmTime)

    private fun store(vararg entries: Pair<String, JSONObject>) {
        val root = JSONObject()
        entries.forEach { (uuid, snapshot) -> root.put(uuid, snapshot) }
        prefs.edit().putString("timerSessionsV1", root.toString()).apply()
    }

    private fun storedState(uuid: String): String? =
        prefs.getString("timerSessionsV1", null)?.let { JSONObject(it).optJSONObject(uuid)?.getString("state") }

    /** Au lancement, un minuteur en marche reprend vie ; celui dont la fin est passée est signalé une fois. */
    @Test
    fun launchRestoresRunningTimersAndReportsMissedOnesOnce() {
        store(
            "running" to running("COUNTDOWN", 600.0, 60_000),
            "missed" to running("COUNTDOWN", 300.0, 900_000),
            "alarm" to running("ALARM", 3600.0, 10_000, alarmTime = 8 * 3600)
        )
        val missed = registry.restoreAll(setOf("running", "missed", "alarm"))
        assertEquals(listOf("missed"), missed.map { it.noteUUID })
        assertTrue(registry.hasLiveSession("running"))
        assertTrue(registry.hasLiveSession("alarm"))
        assertEquals(TimerSession.State.RUNNING, registry.session("running", TimerSession.Mode.COUNTDOWN, 600).state)
        val late = registry.session("missed", TimerSession.Mode.COUNTDOWN, 300)
        assertEquals(TimerSession.State.FINISHED, late.state)
        assertFalse(late.snapshot.value.soundPlaying)
        assertTrue("terminé app fermée : l'alarme système encore en attente sonnera", late.finishedLate)
        assertFalse(registry.session("running", TimerSession.Mode.COUNTDOWN, 600).finishedLate)
        assertEquals("enregistrée terminée : signalée une seule fois", "FINISHED", storedState("missed"))

        val again = TimerRegistry().apply { preferences = prefs }
        assertTrue(again.restoreAll(setOf("running", "missed", "alarm")).isEmpty())
        registry.discard("running"); registry.discard("alarm"); again.discard("running"); again.discard("alarm")
    }

    /** La note supprimée ou archivée ailleurs, ou qui n'est plus un minuteur, perd sa session. */
    @Test
    fun reloadDiscardsSessionsOfNotesThatAreNoLongerTimers() {
        store("gone" to running("COUNTDOWN", 600.0, 10_000))
        registry.restoreAll(setOf("gone"))
        assertEquals(TimerSession.State.RUNNING, registry.session("gone", TimerSession.Mode.COUNTDOWN, 600).state)

        registry.restoreAll(emptySet())
        assertFalse(registry.hasLiveSession("gone"))
        assertNull(storedState("gone"))
    }

    /** Un minuteur arrêté n'est pas gardé : il masquait la ligne de réglage de la note (synchro). */
    @Test
    fun stoppedTimersAreNotStoredAndOldOnesAreIgnored() {
        val session = registry.session("pasta", TimerSession.Mode.COUNTDOWN, 300)
        session.start()
        assertEquals("RUNNING", storedState("pasta"))
        session.reset()
        assertNull(storedState("pasta"))

        // Entrée laissée par une version précédente : la note fait foi.
        store("old" to JSONObject().put("mode", "COUNTDOWN").put("state", "STOPPED").put("target", 300.0)
            .put("elapsed", 0.0).put("runStart", JSONObject.NULL).put("alarmTime", 25200))
        val fresh = TimerRegistry().apply { preferences = prefs }
        assertEquals(1500.0, fresh.session("old", TimerSession.Mode.COUNTDOWN, 1500).targetSeconds, 0.0)
    }

    /** Un minuteur à l'arrêt reprend le réglage changé dans la note ; en marche, il garde le sien. */
    @Test
    fun stoppedTimerAdoptsTheNoteSetting() {
        val session = registry.session("pasta", TimerSession.Mode.COUNTDOWN, 600)
        session.adoptNoteSetting(TimerSession.Mode.COUNTDOWN, 1500)
        assertEquals(1500.0, session.targetSeconds, 0.0)
        session.adoptNoteSetting(TimerSession.Mode.ALARM, 7 * 3600 + 1800)
        assertEquals(TimerSession.Mode.ALARM, session.mode)
        assertEquals(7 * 3600 + 1800, session.alarmTime)

        session.adoptNoteSetting(TimerSession.Mode.COUNTDOWN, 300)
        session.start()
        session.adoptNoteSetting(TimerSession.Mode.COUNTDOWN, 900)
        assertEquals("un minuteur en marche garde sa durée", 300.0, session.targetSeconds, 0.0)
        session.reset()
    }

    /**
     * Archiver une note, en archiver plusieurs ou la sortir du mode minuteur
     * arrête son minuteur en marche, et le dit (ce que NoteViewModel.archive,
     * archiveNotes et setMode appellent). Même scénario que TimerStopTests.swift.
     */
    @Test
    fun archivingOrLeavingTimerModeStopsTheTimerAndSaysSo() {
        val pasta = registry.session("pasta", TimerSession.Mode.COUNTDOWN, 600).apply { start() }
        assertEquals("Note archivée — son minuteur est arrêté.", registry.stopForArchivedNote("pasta"))
        assertEquals(TimerSession.State.STOPPED, pasta.state)
        assertFalse(registry.hasLiveSession("pasta"))
        assertNull("rien ne le relance au prochain lancement", storedState("pasta"))
        assertEquals("sans minuteur en marche", "Note archivée", registry.stopForArchivedNote("courses"))

        val eggs = registry.session("eggs", TimerSession.Mode.COUNTDOWN, 420).apply { start() }
        val wakeUp = registry.session("wake-up", TimerSession.Mode.ALARM, 7 * 3600).apply { start() }
        assertEquals("2 minuteurs arrêtés : leurs notes sont archivées.", registry.stopForArchivedNotes(listOf("eggs", "wake-up", "courses")))
        assertEquals(TimerSession.State.STOPPED, eggs.state)
        assertEquals(TimerSession.State.STOPPED, wakeUp.state)
        assertFalse(registry.hasLiveSession("eggs") || registry.hasLiveSession("wake-up"))
        assertNull(storedState("eggs"))
        assertNull(storedState("wake-up"))
        val tea = registry.session("tea", TimerSession.Mode.COUNTDOWN, 180).apply { start() }
        assertEquals("Un minuteur arrêté : sa note est archivée.", registry.stopForArchivedNotes(listOf("tea")))
        assertEquals(TimerSession.State.STOPPED, tea.state)
        assertNull(registry.stopForArchivedNotes(listOf("courses")))

        val bread = registry.session("bread", TimerSession.Mode.COUNTDOWN, 2400).apply { start() }
        assertNull("toujours un minuteur : il continue", registry.stopForModeChange("bread", NoteMode.TIMER))
        assertEquals(TimerSession.State.RUNNING, bread.state)
        assertEquals("Minuteur arrêté : la note n'est plus en mode minuteur.", registry.stopForModeChange("bread", NoteMode.LIST))
        assertEquals(TimerSession.State.STOPPED, bread.state)
        assertFalse(registry.hasLiveSession("bread"))
        assertNull(storedState("bread"))
        assertNull("déjà arrêté : rien à dire", registry.stopForModeChange("bread", NoteMode.PLAIN))
    }

    /**
     * L'alarme système a sonné app fermée (TimerAlarms.onFire) : le minuteur
     * enregistré passe terminé. Sinon, après un redémarrage du téléphone,
     * reconcile(notifyMissed = true) le disait manqué, alors qu'il a sonné.
     */
    @Test
    fun timerThatRangWhileTheAppWasClosedIsNotReportedMissedLater() {
        store(
            "pasta" to running("COUNTDOWN", 300.0, 300_500),
            "wake-up" to running("ALARM", 3600.0, 3_600_500, alarmTime = 8 * 3600),
            "later" to running("COUNTDOWN", 600.0, 60_000)
        )
        registry.recordFired("pasta")
        registry.recordFired("wake-up")
        assertEquals("FINISHED", storedState("pasta"))
        assertEquals("FINISHED", storedState("wake-up"))
        assertEquals("pas encore fini : rien ne change", "RUNNING", storedState("later"))

        val afterReboot = TimerRegistry().apply { preferences = prefs }
        assertTrue("rien à dire manqué", afterReboot.restoreAll(setOf("pasta", "wake-up", "later")).isEmpty())
        assertEquals(TimerSession.State.FINISHED, afterReboot.session("pasta", TimerSession.Mode.COUNTDOWN, 300).state)
        afterReboot.discard("later")
    }

    /**
     * Minuteur enregistré sans session vivante (app relancée, pas encore
     * rechargée) oublié : son alarme système et sa notification partent
     * aussi, sinon il sonnait pour une note supprimée, archivée ou changée de
     * mode. Une session vivante les annule elle-même en s'arrêtant.
     */
    @Test
    fun forgettingAStoredTimerWithoutLiveSessionCancelsItsSystemAlarm() {
        val cancelled = mutableListOf<String>()
        registry.cancelSystemAlarm = { cancelled += it }
        store("gone" to running("COUNTDOWN", 600.0, 10_000), "eggs" to running("COUNTDOWN", 420.0, 10_000))
        registry.restoreAll(setOf("eggs"))
        assertEquals(listOf("gone"), cancelled)
        assertEquals("Note archivée — son minuteur est arrêté.", registry.stopForArchivedNote("eggs"))
        assertEquals("session vivante : elle s'annule elle-même", listOf("gone"), cancelled)

        store("tea" to running("COUNTDOWN", 180.0, 10_000))
        val relaunched = TimerRegistry().apply { preferences = prefs; cancelSystemAlarm = { cancelled += it } }
        assertEquals("Note archivée — son minuteur est arrêté.", relaunched.stopForArchivedNote("tea"))
        assertEquals(listOf("gone", "tea"), cancelled)
    }

    /** Une session vivante s'enregistre elle-même en finissant : l'alarme système n'y touche pas. */
    @Test
    fun firedAlarmLeavesALiveSessionAlone() {
        val session = registry.session("eggs", TimerSession.Mode.COUNTDOWN, 420).apply { start() }
        registry.recordFired("eggs")
        assertEquals(TimerSession.State.RUNNING, session.state)
        assertEquals("RUNNING", storedState("eggs"))
        session.reset()
    }

    /**
     * Fuseau horaire changé (voyage) : une alarme armée « à 7h » sonne à 7h à
     * l'heure du lieu, pas après la durée calculée à l'armement ; au
     * changement (ReminderBootReceiver) comme au lancement suivant. Même
     * scénario que TimerReminderSchedulingTests.testArmedAlarmFollowsATimeZoneChange.
     */
    @Test
    fun armedAlarmFollowsATimeZoneChange() {
        val saved = TimeZone.getDefault()
        try {
            TimeZone.setDefault(TimeZone.getTimeZone("Europe/Brussels"))
            val alarm = registry.session("wake", TimerSession.Mode.ALARM, 7 * 3600).apply { arm(7 * 3600) }
            val countdown = registry.session("pasta", TimerSession.Mode.COUNTDOWN, 600).apply { start() }
            assertEquals(TimerSession.secondsUntil(7 * 3600), alarm.targetSeconds - alarm.elapsed, 2.0)

            TimeZone.setDefault(TimeZone.getTimeZone("Europe/London"))
            registry.followTimeZoneChange()
            assertEquals("7h à Londres", TimerSession.secondsUntil(7 * 3600), alarm.targetSeconds - alarm.elapsed, 2.0)
            assertEquals("un minuteur garde sa durée", 600.0, countdown.targetSeconds - countdown.elapsed, 2.0)
            alarm.reset()
            countdown.reset()

            // App fermée pendant le voyage retour : armée à Londres, recalée au lancement suivant.
            val london = TimerSession.secondsUntil(7 * 3600, java.time.ZonedDateTime.now(java.time.ZoneId.of("Europe/London")))
            store("trip" to running("ALARM", london, 0, alarmTime = 7 * 3600))
            TimeZone.setDefault(TimeZone.getTimeZone("Europe/Brussels"))
            val relaunched = TimerRegistry().apply { preferences = prefs }
            relaunched.restoreAll(setOf("trip"))
            val restored = relaunched.session("trip", TimerSession.Mode.ALARM, 7 * 3600)
            assertEquals("7h à Bruxelles", TimerSession.secondsUntil(7 * 3600), restored.targetSeconds - restored.elapsed, 2.0)
            restored.reset()
        } finally {
            TimeZone.setDefault(saved)
        }
    }

    /** Choisir une nouvelle durée après la fin prépare un nouveau tour. */
    @Test
    fun newDurationAfterTheEndResetsTheTimer() {
        store("done" to running("COUNTDOWN", 300.0, 900_000))
        val session = registry.session("done", TimerSession.Mode.COUNTDOWN, 300)
        assertEquals(TimerSession.State.FINISHED, session.state)

        session.setTargetSeconds(600.0)
        assertEquals(TimerSession.State.STOPPED, session.state)
        assertEquals("10:00", session.displayTime)
        assertEquals(0f, session.progress, 0f)
    }

    // ---- Alarme répétée (21 décembre 2026) ----

    /** « alarm 07:00 chaque jour » : armée d'après le texte, sans qu'on la touche ; la répétition retirée la désarme. */
    @Test
    fun repeatingAlarmIsArmedFromTheTextAndDisarmedWhenTheRepeatGoes() {
        registry.applyRepeats(mapOf("wake" to "timer: Réveil\nalarm 07:00 chaque lundi et jeudi", "plain" to "timer\nalarm 07:00"))
        val session = registry.liveSession("wake")!!
        assertEquals(TimerSession.State.RUNNING, session.state)
        assertEquals(setOf(1, 4), session.repeatDays)
        assertEquals(7 * 3600, session.alarmTime)
        assertNull("une alarme simple n'est pas armée d'elle-même", registry.liveSession("plain"))
        // Enregistré avec ses jours, relu tel quel.
        assertEquals(setOf(1, 4), registry.stored()["wake"]?.repeatDays)
        // Inchangé : rien ne bouge (une sonnerie en cours continuerait).
        val start = session.snapshot.value.runStartMillis
        registry.applyRepeats(mapOf("wake" to "timer: Réveil\nalarm 07:00 chaque lundi et jeudi"))
        assertEquals(start, session.snapshot.value.runStartMillis)
        // La répétition retirée (ici ou sur un autre appareil) : désarmée.
        registry.applyRepeats(mapOf("wake" to "timer: Réveil\nalarm 07:00"))
        assertEquals(TimerSession.State.STOPPED, session.state)
        assertNull(session.repeatDays)
    }

    /** Un état enregistré par 0.7.0 (sans « repeatDays ») se relit : alarme simple. */
    @Test
    fun oldSnapshotsReadWithoutRepeat() {
        store("old" to running("ALARM", 3600.0, 0))
        assertNull(registry.stored()["old"]?.repeatDays)
    }

    /** Passée app fermée : dite une fois (la dernière occurrence), et réarmée pour la suivante. */
    @Test
    fun missedRepeatingAlarmIsSaidOnceAndRearmed() {
        store("wake" to running("ALARM", 60.0, 3 * 24 * 3600 * 1000L).put("repeatDays", org.json.JSONArray(listOf(1, 2, 3, 4, 5, 6, 7))))
        val missed = registry.restoreAll(setOf("wake"))
        assertEquals(listOf("wake"), missed.map { it.noteUUID })
        val session = registry.liveSession("wake")!!
        assertEquals(TimerSession.State.RUNNING, session.state)
        assertTrue(session.remaining in 1.0..(24 * 3600.0 + 3600))
        assertEquals("RUNNING", storedState("wake"))
        assertTrue("une fois", registry.restoreAll(setOf("wake")).isEmpty())
    }

    /** Sonnée sans session vivante (app fermée) : réarmée, pas terminée. */
    @Test
    fun firedRepeatingAlarmWithoutSessionIsRearmed() {
        store("wake" to running("ALARM", 60.0, 61_000).put("repeatDays", org.json.JSONArray(listOf(1, 2, 3, 4, 5, 6, 7))))
        registry.recordFired("wake")
        assertEquals("RUNNING", storedState("wake"))
        val session = registry.rearmFired("wake")!!
        assertEquals(TimerSession.State.RUNNING, session.state)
        assertTrue(session.remaining > 3600)
        // Une alarme simple, elle, est enregistrée terminée.
        store("plain" to running("ALARM", 60.0, 61_000))
        registry.recordFired("plain")
        assertEquals("FINISHED", storedState("plain"))
        assertNull(registry.rearmFired("plain"))
    }

    /** Les boutons de la notification d'alarme. */
    @Test
    fun alarmNotificationActions() {
        assertEquals(listOf("Arrêter"), TimerAlarms.actions(false))
        assertEquals(listOf("Arrêter", "Arrêter la répétition"), TimerAlarms.actions(true))
    }

    /** Désarmée à la main sur cet appareil : la répétition ne la réarme pas tant que sa ligne ne change pas. */
    @Test
    fun repeatingAlarmDisarmedByHandStaysDisarmedUntilItsLineChanges() {
        registry.applyRepeats(mapOf("wake" to "timer\nalarm 07:00 chaque jour"))
        val session = registry.liveSession("wake")!!
        session.toggle()
        assertEquals(TimerSession.State.STOPPED, session.state)
        registry.applyRepeats(mapOf("wake" to "timer\nalarm 07:00 chaque jour"))
        assertEquals(TimerSession.State.STOPPED, session.state)
        // Ligne changée (ici ou ailleurs) : armée de nouveau.
        registry.applyRepeats(mapOf("wake" to "timer\nalarm 07:30 chaque jour"))
        assertEquals(TimerSession.State.RUNNING, session.state)
        assertEquals(7 * 3600 + 1800, session.alarmTime)
    }
}
