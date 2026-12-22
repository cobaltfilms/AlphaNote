package be.cobaltfilms.alphanote.timer

import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import be.cobaltfilms.alphanote.ai.NoteMode
import be.cobaltfilms.alphanote.data.AppSettingsRepository
import be.cobaltfilms.alphanote.data.NoteRepository
import kotlinx.coroutines.flow.first
import org.json.JSONObject
import be.cobaltfilms.alphanote.domain.Reminders
import java.time.Duration
import java.time.LocalTime
import java.time.ZonedDateTime
import java.util.Locale

/**
 * État d'un minuteur, indépendant de l'écran : il survit au changement de
 * note et au redémarrage (persisté par UUID de note). Port de
 * Models/TimerSession.swift.
 */
class TimerSession internal constructor(
    val id: String,
    mode: Mode,
    targetSeconds: Double,
    private val registry: TimerRegistry,
    alarmTime: Int = 7 * 3600
) {
    /** ALARM : sonne à une heure donnée (« alarm 07:30 »), pas après une durée. */
    enum class Mode(val label: String) {
        STOPWATCH("Chrono"), COUNTDOWN("Minuteur"), ALARM("Alarme");

        companion object {
            fun fromKeyword(keyword: String): Mode? {
                val lower = keyword.lowercase()
                return when {
                    lower.contains("alarm") -> ALARM
                    lower.contains("stopwatch") || lower.contains("chrono") -> STOPWATCH
                    // « pomodoro » : ancien mode, relu comme un minuteur.
                    lower.contains("countdown") || lower.contains("minuteur") || lower.contains("pomodoro") -> COUNTDOWN
                    else -> null
                }
            }

            /** Nom enregistré ; l'ancien POMODORO devient un minuteur. */
            fun fromStored(name: String): Mode = entries.firstOrNull { it.name == name } ?: COUNTDOWN
        }
    }

    enum class State { STOPPED, RUNNING, PAUSED, FINISHED }

    /** [alarmTime] : heure de l'alarme, en secondes depuis minuit. */
    /**
     * [repeatDays] : alarme répétée (« alarm 07:00 chaque jour ») armée d'après
     * la note, jours ISO (1 = lundi) ; null pour une alarme simple. Absent des
     * états enregistrés par les versions précédentes : null.
     */
    data class Snapshot(
        val mode: Mode, val state: State, val targetSeconds: Double, val elapsed: Double, val runStartMillis: Long?,
        val soundPlaying: Boolean, val alarmTime: Int = 7 * 3600, val repeatDays: Set<Int>? = null
    )

    private val _snapshot = MutableStateFlow(Snapshot(mode, State.STOPPED, targetSeconds, 0.0, null, false, normalizedClock(alarmTime)))
    val snapshot: StateFlow<Snapshot> = _snapshot.asStateFlow()

    private var tickJob: Job? = null
    private val alarm = AlarmPlayer()

    /**
     * Terminé pendant que l'app était fermée (constaté à la restauration) :
     * rien n'a sonné dans l'app. Si l'alarme système n'est pas encore passée
     * (alarme approchée retardée), c'est elle qui sonnera.
     */
    var finishedLate = false
        private set

    val mode: Mode get() = _snapshot.value.mode
    val state: State get() = _snapshot.value.state
    val targetSeconds: Double get() = _snapshot.value.targetSeconds
    val elapsed: Double get() = _snapshot.value.elapsed
    val remaining: Double get() = maxOf(0.0, targetSeconds - elapsed)
    val progress: Float get() = if (mode == Mode.STOPWATCH || targetSeconds <= 0) 0f else (elapsed / targetSeconds).coerceIn(0.0, 1.0).toFloat()
    val alarmTime: Int get() = _snapshot.value.alarmTime
    val repeatDays: Set<Int>? get() = _snapshot.value.repeatDays
    val displayTime: String get() = when (mode) {
        Mode.ALARM -> clock(alarmTime)
        Mode.STOPWATCH -> format(elapsed)
        Mode.COUNTDOWN -> format(remaining)
    }
    /** Valeur écrite dans la note : la durée, ou l'heure pour une alarme. */
    val settingSeconds: Int get() = if (mode == Mode.ALARM) alarmTime else targetSeconds.toInt()

    // ---- Commandes ----

    fun setMode(newMode: Mode) {
        if (newMode == mode) return
        val leavingAlarm = mode == Mode.ALARM
        reset()
        // La durée servait au compte à rebours jusqu'à l'alarme.
        _snapshot.value = _snapshot.value.copy(mode = newMode, targetSeconds = if (leavingAlarm) 10 * 60.0 else targetSeconds,
            repeatDays = if (leavingAlarm) null else repeatDays)
        persist()
    }

    /** Change l'heure de l'alarme ; armée, elle se recale sur la nouvelle heure. */
    fun setAlarmTime(secondsSinceMidnight: Int) {
        val value = normalizedClock(secondsSinceMidnight)
        _snapshot.value = if (mode == Mode.ALARM && state == State.RUNNING) {
            _snapshot.value.copy(alarmTime = value, elapsed = 0.0, runStartMillis = System.currentTimeMillis(),
                targetSeconds = secondsUntil(value, ZonedDateTime.now(), repeatDays))
        } else {
            _snapshot.value.copy(alarmTime = value)
        }
        persist()
    }

    /**
     * Fuseau horaire changé : une alarme armée se recale sur son heure, à
     * l'heure du lieu. Une fin déjà passée est laissée au tic, qui la termine.
     */
    fun followTimeZone(nowMillis: Long = System.currentTimeMillis()) {
        val start = _snapshot.value.runStartMillis ?: return
        if (mode != Mode.ALARM || state != State.RUNNING) return
        if (start + ((targetSeconds - elapsed) * 1000).toLong() <= nowMillis) return
        setAlarmTime(alarmTime)
    }

    /**
     * Alarme répétée lue dans la note (« alarm 07:00 chaque jour ») : armée
     * pour le prochain jour dit, puis réarmée à chaque sonnerie. Rien ne
     * change si elle l'est déjà ainsi (une sonnerie en cours continue).
     */
    fun armRepeating(alarmTime: Int, days: Set<Int>) {
        val clock = normalizedClock(alarmTime)
        if (mode == Mode.ALARM && state == State.RUNNING && repeatDays == days && this.alarmTime == clock) return
        registry.forgetDisarmed(id)
        if (mode != Mode.ALARM) setMode(Mode.ALARM)
        val playing = _snapshot.value.soundPlaying
        if (state == State.RUNNING) {
            tickJob?.cancel(); tickJob = null
            _snapshot.value = _snapshot.value.copy(state = State.STOPPED)
        } else if (!playing) reset()
        _snapshot.value = _snapshot.value.copy(alarmTime = clock, repeatDays = days)
        finishedLate = false
        if (mode == Mode.ALARM) _snapshot.value = _snapshot.value.copy(elapsed = 0.0, targetSeconds = secondsUntil(clock, ZonedDateTime.now(), days))
        _snapshot.value = _snapshot.value.copy(state = State.RUNNING, runStartMillis = System.currentTimeMillis())
        scheduleTick()
        persist()
    }

    /** La répétition a quitté la note (ici ou ailleurs) : l'alarme qu'elle armait est désarmée. */
    fun clearRepeat() {
        if (repeatDays == null) return
        _snapshot.value = _snapshot.value.copy(repeatDays = null)
        reset()
    }

    /** Passe en alarme à cette heure et l'arme (demande en langage naturel). Alarme simple : sans répétition. */
    fun arm(alarmTime: Int) {
        if (mode != Mode.ALARM) setMode(Mode.ALARM)
        reset()
        _snapshot.value = _snapshot.value.copy(alarmTime = normalizedClock(alarmTime), repeatDays = null)
        start()
    }

    fun setTargetSeconds(seconds: Double) {
        // Terminé : une nouvelle durée prépare le prochain tour (sonnerie
        // arrêtée, cadran plein), au lieu d'un « terminé » à moitié écoulé.
        if (state == State.FINISHED) reset()
        _snapshot.value = _snapshot.value.copy(targetSeconds = maxOf(1.0, seconds))
        if (state == State.RUNNING && mode != Mode.STOPWATCH && elapsed >= targetSeconds) finish()
        persist()
    }

    /**
     * Réglage lu dans la note, changé ailleurs (synchro, autre appareil) : un
     * minuteur à l'arrêt le reprend, pour que « Démarrer » lance ce que la note
     * dit. En marche, en pause ou terminé, il garde le sien. Rien n'est
     * enregistré : un minuteur arrêté n'a pas d'état à garder.
     */
    fun adoptNoteSetting(newMode: Mode, seconds: Int, repeatDays: Set<Int>? = null) {
        if (state != State.STOPPED) return
        val current = _snapshot.value
        _snapshot.value = when (newMode) {
            // Alarme répétée (« répéter : chaque jour ») : armée à la main, elle se répète.
            Mode.ALARM -> {
                val clock = normalizedClock(seconds)
                if (current.mode == Mode.ALARM && current.alarmTime == clock && current.repeatDays == repeatDays) return
                current.copy(mode = Mode.ALARM, alarmTime = clock, repeatDays = repeatDays)
            }
            Mode.COUNTDOWN -> {
                val duration = maxOf(1, seconds).toDouble()
                if (current.mode == Mode.COUNTDOWN && current.targetSeconds == duration) return
                current.copy(mode = Mode.COUNTDOWN, targetSeconds = duration)
            }
            Mode.STOPWATCH -> if (current.mode == Mode.STOPWATCH) return else current.copy(mode = Mode.STOPWATCH)
        }
    }

    fun toggle() {
        // Alarme répétée qui sonne : le bouton arrête le son, pas la répétition.
        if (state == State.RUNNING && _snapshot.value.soundPlaying) { stopSound(); return }
        when (state) {
            // Une alarme ne se met pas en pause : on la désarme. Répétée, elle le
            // reste sur cet appareil tant que sa ligne ne change pas.
            State.RUNNING -> if (mode == Mode.ALARM) disarm() else pause()
            State.STOPPED, State.PAUSED -> start()
            State.FINISHED -> { reset(); start() }
        }
    }

    fun start() {
        if (state == State.RUNNING) return
        // Armée à la main : un désarmement à la main précédent est oublié.
        if (mode == Mode.ALARM) repeatDays?.let { registry.forgetDisarmed(id) }
        finishedLate = false
        stopSound()
        if (mode == Mode.ALARM) _snapshot.value = _snapshot.value.copy(elapsed = 0.0, targetSeconds = secondsUntil(alarmTime, ZonedDateTime.now(), repeatDays))
        _snapshot.value = _snapshot.value.copy(state = State.RUNNING, runStartMillis = System.currentTimeMillis())
        scheduleTick()
        persist()
    }

    fun pause() {
        if (state != State.RUNNING) return
        syncElapsed()
        tickJob?.cancel(); tickJob = null
        _snapshot.value = _snapshot.value.copy(state = State.PAUSED, runStartMillis = null)
        persist()
    }

    /**
     * Remise à zéro. Les jours d'une alarme répétée restent (comme sur Mac) :
     * l'armer de nouveau la fait se répéter. Voir [disarm] pour les boutons.
     */
    fun reset() {
        finishedLate = false
        tickJob?.cancel(); tickJob = null
        stopSound()
        _snapshot.value = _snapshot.value.copy(state = State.STOPPED, elapsed = 0.0, runStartMillis = null)
        persist()
    }

    /**
     * « Désarmer » et « Réinitialiser » : une alarme répétée désarmée à la
     * main le reste sur cet appareil tant que sa ligne ne change pas (la
     * synchro ne la réarme pas), puis remise à zéro.
     */
    fun disarm() {
        if (mode == Mode.ALARM && state != State.STOPPED) repeatDays?.let { registry.recordDisarmed(id, repeatSignature(alarmTime, it)) }
        reset()
    }

    fun stopSound() {
        alarm.stop()
        if (_snapshot.value.soundPlaying) _snapshot.value = _snapshot.value.copy(soundPlaying = false)
    }

    // ---- Mécanique ----

    private fun scheduleTick() {
        tickJob?.cancel()
        tickJob = registry.scope.launch {
            while (isActive) {
                delay(tickDelayMillis(if (mode == Mode.STOPWATCH) null else targetSeconds - elapsed))
                if (state != State.RUNNING) break
                syncElapsed()
                if (mode != Mode.STOPWATCH && elapsed >= targetSeconds) { finish(); break }
            }
        }
    }

    private fun syncElapsed() {
        val start = _snapshot.value.runStartMillis ?: return
        val now = System.currentTimeMillis()
        _snapshot.value = _snapshot.value.copy(elapsed = elapsed + (now - start) / 1000.0, runStartMillis = now)
    }

    private fun finish() {
        tickJob?.cancel(); tickJob = null
        val days = repeatDays
        if (mode == Mode.ALARM && days != null) {
            // Alarme répétée : elle sonne et se réarme aussitôt pour le jour
            // suivant, compté depuis l'heure prévue (jamais la même occurrence).
            val start = _snapshot.value.runStartMillis
            val plannedEnd = if (start == null) null else start + ((targetSeconds - elapsed) * 1000).toLong()
            rearm(days, plannedEnd)
            playSound()
            return
        }
        _snapshot.value = _snapshot.value.copy(state = State.FINISHED, elapsed = targetSeconds, runStartMillis = null)
        persist()
        playSound()
    }

    /** Réarme l'alarme répétée pour sa prochaine occurrence après [plannedEndMillis] (voir [rearmTarget]). */
    private fun rearm(days: Set<Int>, plannedEndMillis: Long?, nowMillis: Long = System.currentTimeMillis()) {
        _snapshot.value = _snapshot.value.copy(state = State.RUNNING, elapsed = 0.0, runStartMillis = nowMillis,
            targetSeconds = rearmTarget(alarmTime, days, plannedEndMillis, nowMillis))
        scheduleTick()
        persist()
    }

    private fun playSound() {
        val context = registry.context ?: return
        // Hors écran, c'est une notification qui sonne. Le tic a pu arriver au
        // bout avant AlarmManager, et persist() vient d'annuler son alarme :
        // la notification est postée tout de suite.
        if (!registry.appVisible) {
            TimerAlarms.ringNow(context, this, registry.alarmSound)
            return
        }
        alarm.play(context, registry.alarmSound, loop = true)
        _snapshot.value = _snapshot.value.copy(soundPlaying = true)
        vibrate(context)
    }

    private fun vibrate(context: Context) {
        val vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION") context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        } ?: return
        vibrator.vibrate(VibrationEffect.createWaveform(longArrayOf(0, 500, 200, 500, 200, 500), -1))
    }

    /** Fin passée app fermée : terminé sans sonner ; c'est au registre de l'enregistrer ([TimerRegistry.restoreAll]). */
    internal fun restore(saved: Snapshot, nowMillis: Long = System.currentTimeMillis()) {
        finishedLate = false
        var next = saved
        if (saved.state == State.RUNNING && saved.runStartMillis != null) {
            val elapsedNow = saved.elapsed + (nowMillis - saved.runStartMillis) / 1000.0
            next = if (saved.mode == Mode.ALARM && saved.repeatDays != null && elapsedNow >= saved.targetSeconds) {
                // Alarme répétée passée app fermée : dite une fois (le registre),
                // et réarmée pour la prochaine occurrence.
                finishedLate = true
                val now = ZonedDateTime.ofInstant(java.time.Instant.ofEpochMilli(nowMillis), java.time.ZoneId.systemDefault())
                saved.copy(state = State.RUNNING, elapsed = 0.0, runStartMillis = nowMillis, soundPlaying = false,
                    targetSeconds = secondsUntil(saved.alarmTime, now, saved.repeatDays))
            } else if (saved.mode != Mode.STOPWATCH && elapsedNow >= saved.targetSeconds) {
                finishedLate = true
                saved.copy(state = State.FINISHED, elapsed = saved.targetSeconds, runStartMillis = null, soundPlaying = false)
            } else {
                saved.copy(elapsed = elapsedNow, runStartMillis = nowMillis, soundPlaying = false)
            }
        } else {
            next = saved.copy(soundPlaying = false)
        }
        _snapshot.value = next
        if (next.state == State.RUNNING) scheduleTick()
    }

    internal fun persist() = registry.persist(this)

    companion object {
        fun format(seconds: Double): String {
            val total = seconds.toLong()
            val hours = total / 3600
            val minutes = (total % 3600) / 60
            val secs = total % 60
            return if (hours > 0) String.format(Locale.US, "%d:%02d:%02d", hours, minutes, secs)
            else String.format(Locale.US, "%02d:%02d", minutes, secs)
        }

        /** « 07:30 » pour 27 000 s depuis minuit. */
        fun clock(secondsSinceMidnight: Int): String {
            val value = normalizedClock(secondsSinceMidnight)
            return String.format(Locale.US, "%02d:%02d", value / 3600, (value % 3600) / 60)
        }

        fun normalizedClock(seconds: Int): Int {
            val day = 24 * 3600
            return ((seconds / 60 * 60) % day + day) % day
        }

        /**
         * Délai jusqu'à la prochaine fois que l'horloge affiche cette heure
         * (demain si elle est passée). Une heure sautée au passage à l'heure
         * d'été sonne décalée d'autant (02:30 → 03:30) ; une heure vécue deux
         * fois en octobre sonne à la prochaine des deux. Mêmes règles que
         * TimerSession.swift : docs/vectors/timer-notes.json.
         */
        fun secondsUntil(secondsSinceMidnight: Int, now: ZonedDateTime = ZonedDateTime.now(), repeatDays: Set<Int>? = null): Double {
            val value = normalizedClock(secondsSinceMidnight)
            val time = LocalTime.of(value / 3600, (value % 3600) / 60)
            val from = now.toInstant()
            // Alarme répétée : seulement les jours dits (ISO, 1 = lundi).
            for (days in 0L..(if (repeatDays == null) 2L else 8L)) {
                val day = now.toLocalDate().plusDays(days)
                if (repeatDays != null && day.dayOfWeek.value !in repeatDays) continue
                val wall = day.atTime(time)
                val offsets = now.zone.rules.getValidOffsets(wall)
                // Aucun décalage valable : heure sautée, décalée de la durée du saut.
                val instants = if (offsets.isEmpty()) listOf(wall.atZone(now.zone).toInstant()) else offsets.map { wall.toInstant(it) }
                instants.sorted().firstOrNull { it.isAfter(from) }?.let {
                    return maxOf(1.0, Duration.between(from, it).toMillis() / 1000.0)
                }
            }
            return 24 * 3600.0
        }

        /**
         * Alarme répétée qui vient de sonner : délai, compté depuis [nowMillis],
         * jusqu'à l'occurrence suivante. Cherchée après max(maintenant, heure
         * prévue) + 30 s : une sonnerie un peu en avance (ou la seconde près)
         * ne peut pas réarmer la même occurrence.
         */
        fun rearmTarget(
            alarmTime: Int, days: Set<Int>, plannedEndMillis: Long?, nowMillis: Long,
            zone: java.time.ZoneId = java.time.ZoneId.systemDefault()
        ): Double {
            val base = maxOf(nowMillis, plannedEndMillis ?: nowMillis) + REARM_MARGIN_MILLIS
            val from = ZonedDateTime.ofInstant(java.time.Instant.ofEpochMilli(base), zone)
            return (base - nowMillis) / 1000.0 + secondsUntil(alarmTime, from, days)
        }

        internal const val REARM_MARGIN_MILLIS = 30_000L

        /** Pas du tic d'affichage : 100 ms près de la fin (ou chrono), 1 s quand il reste plus d'une minute. */
        internal fun tickDelayMillis(remainingSeconds: Double?): Long =
            if (remainingSeconds != null && remainingSeconds > 61.0) 1_000L else 100L

        /** Ce qui identifie une alarme répétée (heure et jours) : désarmée à la main, elle le reste tant qu'il ne change pas. */
        fun repeatSignature(alarmTime: Int, days: Set<Int>): String = "${normalizedClock(alarmTime)}|${days.sorted().joinToString(",")}"

        /** Alarme répétée manquée : la dernière fois que l'horloge a affiché cette heure un des jours dits, avant [now]. */
        fun lastAlarm(secondsSinceMidnight: Int, repeatDays: Set<Int>, now: ZonedDateTime): ZonedDateTime? {
            val value = normalizedClock(secondsSinceMidnight)
            val time = LocalTime.of(value / 3600, (value % 3600) / 60)
            for (days in 0L..8L) {
                val day = now.toLocalDate().minusDays(days)
                if (day.dayOfWeek.value !in repeatDays) continue
                val at = day.atTime(time).atZone(now.zone)
                if (!at.isAfter(now)) return at
            }
            return null
        }
    }
}

/**
 * Une session par note (clé = UUID), restaurée depuis SharedPreferences : au
 * lancement pour les minuteurs en marche ([restoreAll]), à la demande pour
 * les autres.
 */
class TimerRegistry internal constructor() {
    internal val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    internal var context: Context? = null
        private set
    private val sessions = mutableMapOf<String, TimerSession>()

    /** Sonnerie choisie dans Réglages (tenue à jour par NoteViewModel). */
    @Volatile var alarmSound: AlarmSound = AlarmSound.MINUTERIE

    /** Activité à l'écran (MainActivity onStart/onStop). */
    @Volatile var appVisible: Boolean = false

    /** Préférences à part, pour les tests JVM (sans Context). */
    internal var preferences: SharedPreferences? = null

    /** Annule l'alarme système et la notification d'une note (remplacé dans les tests JVM, sans Context). */
    internal var cancelSystemAlarm: (String) -> Unit = { noteUUID -> context?.let { TimerAlarms.cancel(it, noteUUID) } }

    fun stopSound(noteUUID: String) { sessions[noteUUID]?.stopSound() }

    fun attach(context: Context) { this.context = context.applicationContext }

    fun session(noteUUID: String, defaultMode: TimerSession.Mode, defaultSeconds: Int): TimerSession {
        sessions[noteUUID]?.let { return it }
        // Pour une alarme, defaultSeconds est l'heure (secondes depuis minuit).
        val session = if (defaultMode == TimerSession.Mode.ALARM) {
            TimerSession(noteUUID, defaultMode, 10 * 60.0, this, alarmTime = defaultSeconds)
        } else {
            TimerSession(noteUUID, defaultMode, defaultSeconds.toDouble(), this)
        }
        stored()[noteUUID]?.let { session.restore(it) }
        sessions[noteUUID] = session
        return session
    }

    /**
     * Arrête et oublie la session de la note. Rend vrai si un minuteur
     * tournait, était en pause ou sonnait : de quoi le dire.
     */
    fun discard(noteUUID: String): Boolean {
        val live = sessions[noteUUID]
        val all = stored().toMutableMap()
        val wasActive = live?.snapshot?.value?.let { it.state != TimerSession.State.STOPPED || it.soundPlaying }
            ?: all[noteUUID]?.let { it.state == TimerSession.State.RUNNING || it.state == TimerSession.State.PAUSED } ?: false
        live?.reset()
        sessions.remove(noteUUID)
        if (all.remove(noteUUID) != null) {
            save(all)
            // Sans session vivante, rien n'a annulé son alarme système ni sa notification.
            if (live == null) cancelSystemAlarm(noteUUID)
        }
        return wasActive
    }

    /**
     * Note archivée (NoteViewModel.archive) : son minuteur s'arrête, sinon il
     * sonnerait sans écran pour l'arrêter. Rend le toast d'archivage, qui le
     * dit (mêmes textes que NoteStore.archivedToast sur Mac et iPhone).
     */
    fun stopForArchivedNote(noteUUID: String): String =
        if (discard(noteUUID)) "Note archivée — son minuteur est arrêté." else "Note archivée"

    /**
     * Notes archivées en série (NoteViewModel.archiveNotes) : leurs minuteurs
     * s'arrêtent. Rend ce qu'il faut en dire après le toast de la liste, ou
     * null si aucun ne tournait.
     */
    fun stopForArchivedNotes(noteUUIDs: List<String>): String? = when (val stopped = noteUUIDs.count { discard(it) }) {
        0 -> null
        1 -> "Un minuteur arrêté : sa note est archivée."
        else -> "$stopped minuteurs arrêtés : leurs notes sont archivées."
    }

    /**
     * La note passe en [mode] (NoteViewModel.setMode) : hors du mode minuteur,
     * son minuteur s'arrête. Rend ce qu'il faut en dire, ou null s'il ne
     * tournait pas.
     */
    fun stopForModeChange(noteUUID: String, mode: NoteMode): String? =
        if (mode != NoteMode.TIMER && discard(noteUUID)) "Minuteur arrêté : la note n'est plus en mode minuteur." else null

    /** Un minuteur terminé pendant que l'app (ou le téléphone) était éteinte. */
    data class Missed(val noteUUID: String, val mode: TimerSession.Mode, val endMillis: Long, val alarmTime: Int)

    /**
     * Au lancement, au redémarrage du téléphone et après une synchro : chaque
     * minuteur ou alarme en marche reprend vie, pour sonner même si sa note
     * n'est pas ouverte ; celui dont la fin est passée app fermée est
     * enregistré terminé, une seule fois, et rendu pour être signalé. Les
     * sessions des notes qui ne sont plus des minuteurs (supprimées,
     * archivées, changées de mode, ici ou sur un autre appareil) sont
     * arrêtées et oubliées. Même règle que TimerRegistry.restoreAll (Swift).
     */
    fun restoreAll(liveTimerNotes: Set<String>, nowMillis: Long = System.currentTimeMillis()): List<Missed> {
        (sessions.keys + stored().keys).filter { it !in liveTimerNotes }.forEach { discard(it) }
        val missed = mutableListOf<Missed>()
        for ((uuid, saved) in stored().toSortedMap()) {
            if (saved.state != TimerSession.State.RUNNING || saved.mode == TimerSession.Mode.STOPWATCH || sessions.containsKey(uuid)) continue
            val session = TimerSession(uuid, saved.mode, saved.targetSeconds, this, saved.alarmTime)
            session.restore(saved, nowMillis)
            sessions[uuid] = session
            // Fuseau changé app fermée : l'alarme se recale sur l'heure du lieu.
            session.followTimeZone(nowMillis)
            if (session.finishedLate && session.repeatDays != null) {
                // Alarme répétée manquée : la dernière occurrence dite une fois, déjà réarmée.
                session.persist()
                val days = session.repeatDays.orEmpty()
                val zone = java.time.ZoneId.systemDefault()
                val last = TimerSession.lastAlarm(saved.alarmTime, days, ZonedDateTime.ofInstant(java.time.Instant.ofEpochMilli(nowMillis), zone))
                missed += Missed(uuid, saved.mode, last?.toInstant()?.toEpochMilli() ?: nowMillis, saved.alarmTime)
            } else if (session.state == TimerSession.State.FINISHED) {
                // Enregistré terminé, une fois. L'alarme système, si elle est
                // encore en attente (alarme approchée retardée), n'est pas
                // annulée : elle sonnera (voir TimerAlarms.onFire).
                save(stored().toMutableMap().apply { put(uuid, session.snapshot.value) })
                val start = saved.runStartMillis ?: nowMillis
                missed += Missed(uuid, saved.mode, start + ((saved.targetSeconds - saved.elapsed).coerceAtLeast(0.0) * 1000).toLong(), saved.alarmTime)
            }
        }
        return missed
    }

    /**
     * L'alarme système a sonné sans session vivante (TimerAlarms.onFire, app
     * fermée) : le minuteur enregistré passe terminé. Sinon il restait en
     * marche, et un redémarrage du téléphone le disait manqué alors qu'il a
     * sonné. Une session vivante s'enregistre elle-même en finissant.
     */
    fun recordFired(noteUUID: String, nowMillis: Long = System.currentTimeMillis()) {
        if (sessions.containsKey(noteUUID)) return
        val all = stored().toMutableMap()
        val saved = all[noteUUID] ?: return
        if (saved.state != TimerSession.State.RUNNING || saved.mode == TimerSession.Mode.STOPWATCH) return
        val days = saved.repeatDays
        all[noteUUID] = if (saved.mode == TimerSession.Mode.ALARM && days != null) {
            // Alarme répétée : réarmée pour la prochaine occurrence après l'heure prévue (voir [rearmFired]).
            val plannedEnd = saved.runStartMillis?.let { it + ((saved.targetSeconds - saved.elapsed) * 1000).toLong() }
            saved.copy(elapsed = 0.0, runStartMillis = nowMillis, soundPlaying = false,
                targetSeconds = TimerSession.rearmTarget(saved.alarmTime, days, plannedEnd, nowMillis))
        } else {
            saved.copy(state = TimerSession.State.FINISHED, elapsed = saved.targetSeconds, runStartMillis = null, soundPlaying = false)
        }
        save(all)
    }

    /**
     * Après [recordFired] d'une alarme répétée sans session vivante : la session
     * reprend l'état réarmé, pour reprogrammer l'alarme système suivante.
     */
    fun rearmFired(noteUUID: String): TimerSession? {
        // Session vivante : elle a sonné et s'est réarmée elle-même.
        if (sessions.containsKey(noteUUID)) return null
        val saved = stored()[noteUUID] ?: return null
        if (saved.repeatDays == null || saved.state != TimerSession.State.RUNNING) return null
        return session(noteUUID, TimerSession.Mode.ALARM, saved.alarmTime)
    }

    /**
     * Alarmes répétées écrites dans les notes (« alarm 07:00 chaque jour ») :
     * armées sur cet appareil d'après le texte, sans qu'on les touche ; celle
     * dont la répétition a quitté la note est désarmée. [notes] : uuid → texte
     * des notes minuteur vivantes. Au lancement et après chaque synchro.
     * [complete] : [notes] est la liste de toutes les notes minuteur (les
     * désarmements des autres notes sont alors oubliés) ; faux pour une
     * seule note (arrêt depuis la notification, désarchivage).
     */
    fun applyRepeats(notes: Map<String, String>, complete: Boolean = true) {
        val disarmed = disarmed().toMutableMap()
        for ((uuid, content) in notes) {
            val days = alarmRepeatDays(content)
            if (days == null) {
                disarmed.remove(uuid)
                val known = sessions[uuid] ?: stored()[uuid]?.takeIf { it.repeatDays != null }?.let { session(uuid, it.mode, it.alarmTime) }
                known?.clearRepeat()
                continue
            }
            val (_, clock) = parameters(content)
            val signature = TimerSession.repeatSignature(clock, days)
            // Désarmée à la main sur cet appareil : elle le reste tant que la ligne ne change pas.
            if (disarmed[uuid] == signature) continue
            disarmed.remove(uuid)
            session(uuid, TimerSession.Mode.ALARM, clock).armRepeating(clock, days)
        }
        // Les notes qui ne sont plus des minuteurs : oubliées (seulement quand toutes sont là).
        if (complete) disarmed.keys.retainAll(notes.keys)
        saveDisarmed(disarmed)
    }

    /** L'alarme répétée [signature] de la note a été désarmée à la main sur cet appareil. */
    internal fun recordDisarmed(noteUUID: String, signature: String) {
        saveDisarmed(disarmed() + (noteUUID to signature))
    }

    /** Armée à la main ou par la barre : le désarmement à la main est oublié. */
    internal fun forgetDisarmed(noteUUID: String) {
        val all = disarmed()
        if (noteUUID in all) saveDisarmed(all - noteUUID)
    }

    private fun disarmed(): Map<String, String> {
        val raw = prefs()?.getString(DISARMED_KEY, null) ?: return emptyMap()
        return runCatching { JSONObject(raw).let { o -> o.keys().asSequence().associateWith { o.getString(it) } } }.getOrDefault(emptyMap())
    }

    private fun saveDisarmed(all: Map<String, String>) {
        if (all == disarmed()) return
        prefs()?.edit()?.putString(DISARMED_KEY, JSONObject(all as Map<*, *>).toString())?.apply()
    }

    /**
     * Fuseau horaire changé (voyage, ReminderBootReceiver) : chaque alarme
     * armée « à 7h » sonne à 7h à l'heure du lieu, pas après la durée
     * calculée à l'armement. Même règle que TimerRegistry.followTimeZoneChange (Swift).
     */
    fun followTimeZoneChange() {
        sessions.values.forEach { it.followTimeZone() }
    }

    /** Une session vivante existe pour cette note : elle sonne elle-même quand l'app est à l'écran. */
    fun hasLiveSession(noteUUID: String): Boolean = sessions.containsKey(noteUUID)

    internal fun liveSession(noteUUID: String): TimerSession? = sessions[noteUUID]

    /**
     * [restoreAll] contre les notes de la base, puis les alarmes système des
     * minuteurs en marche reprogrammées (perdues au redémarrage du téléphone
     * ou après un arrêt forcé). [notifyMissed] : au redémarrage, rien n'a
     * sonné pendant que le téléphone était éteint, une notification le dit.
     */
    suspend fun reconcile(context: Context, repository: NoteRepository, notifyMissed: Boolean = false, followTimeZone: Boolean = false) {
        val notes = runCatching { repository.getAllNotDeleted() }.getOrNull() ?: return
        // Processus lancé par un message système : la sonnerie choisie vient des
        // réglages, sinon les alarmes reprogrammées porteraient celle par défaut.
        val sound = runCatching { AppSettingsRepository(context).settings.first().alarmSound }.getOrNull()
        val live = notes.filter { it.keyword == "timer" && !it.archived && !it.isVault }
        withContext(Dispatchers.Main) {
            if (this@TimerRegistry.context == null) attach(context)
            sound?.let { alarmSound = it }
            val missed = restoreAll(live.map { it.uuid }.toSet())
            // Alarmes répétées : armées d'après le texte, sur chaque appareil.
            applyRepeats(live.associate { it.uuid to it.content })
            if (followTimeZone) followTimeZoneChange()
            sessions.values.filter { it.state == TimerSession.State.RUNNING && it.mode != TimerSession.Mode.STOPWATCH }
                .forEach { TimerAlarms.update(context, it, alarmSound) }
            if (notifyMissed) {
                missed.forEach { gone -> TimerAlarms.notifyMissed(context, gone, live.firstOrNull { it.uuid == gone.noteUUID }?.effectiveTitle.orEmpty()) }
            }
        }
    }

    internal fun persist(session: TimerSession) {
        val all = stored().toMutableMap()
        // Un minuteur arrêté n'a rien à garder : la note (ligne de réglage) fait foi.
        if (session.state == TimerSession.State.STOPPED) all.remove(session.id) else all[session.id] = session.snapshot.value
        save(all)
        context?.let { TimerAlarms.update(it, session, alarmSound) }
    }

    private fun prefs() = preferences ?: context?.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** Les minuteurs arrêtés enregistrés par les versions précédentes sont ignorés : ils masquaient la note. */
    internal fun stored(): Map<String, TimerSession.Snapshot> {
        val raw = prefs()?.getString(KEY, null) ?: return emptyMap()
        return runCatching {
            val root = JSONObject(raw)
            val out = mutableMapOf<String, TimerSession.Snapshot>()
            root.keys().forEach { key ->
                val o = root.getJSONObject(key)
                val snapshot = TimerSession.Snapshot(
                    mode = TimerSession.Mode.fromStored(o.getString("mode")),
                    state = TimerSession.State.valueOf(o.getString("state")),
                    targetSeconds = o.getDouble("target"),
                    elapsed = o.getDouble("elapsed"),
                    runStartMillis = if (o.isNull("runStart")) null else o.getLong("runStart"),
                    soundPlaying = false,
                    alarmTime = o.optInt("alarmTime", 7 * 3600),
                    repeatDays = o.optJSONArray("repeatDays")?.let { days -> (0 until days.length()).map { days.getInt(it) }.toSet() }
                )
                if (snapshot.state != TimerSession.State.STOPPED) out[key] = snapshot
            }
            out
        }.getOrDefault(emptyMap())
    }

    private fun save(all: Map<String, TimerSession.Snapshot>) {
        val root = JSONObject()
        all.forEach { (key, s) ->
            root.put(key, JSONObject()
                .put("mode", s.mode.name).put("state", s.state.name)
                .put("target", s.targetSeconds).put("elapsed", s.elapsed)
                .put("runStart", s.runStartMillis ?: JSONObject.NULL)
                .put("alarmTime", s.alarmTime)
                .apply { s.repeatDays?.let { put("repeatDays", org.json.JSONArray(it.sorted())) } })
        }
        prefs()?.edit()?.putString(KEY, root.toString())?.apply()
    }

    companion object {
        val shared = TimerRegistry()
        private const val PREFS = "alphanote_timers"
        private const val KEY = "timerSessionsV1"
        /** Alarmes répétées désarmées à la main sur cet appareil (même nom que sur Mac et iPhone). */
        private const val DISARMED_KEY = "timerRepeatDisarmedV1"

        /**
         * Mode et réglage lus dans le contenu d'une note timer (défaut : minuteur
         * 10 min). Pour une alarme (« alarm 07:30 »), le réglage est l'heure, en
         * secondes depuis minuit. Seule la ligne de réglage compte (celle
         * qu'écrit [contentWithTimerLine]) : une ligne de rappel ou un
         * commentaire qui contient une heure ne change pas le minuteur. Une
         * ancienne note sans ligne de réglage est lue en entier, sans ses rappels
         * ni ses commentaires. Mêmes règles que NoteStore.timerParameters :
         * docs/vectors/timer-notes.json.
         */
        fun parameters(content: String): Pair<TimerSession.Mode, Int> {
            val lines = content.split("\n")
            var mode = TimerSession.Mode.COUNTDOWN
            var seconds: Long?
            val setting = lines.firstOrNull { settingWord(it) != null }
            if (setting != null) {
                mode = settingWord(setting)?.let { TimerSession.Mode.fromKeyword(it) } ?: TimerSession.Mode.COUNTDOWN
                seconds = settingSeconds(setting, alarm = mode == TimerSession.Mode.ALARM)
            } else {
                var pair: Pair<Long, Long>? = null
                for (line in lines) {
                    // Rappels, commentaires et lignes citées (« > … », texte d'une image) : jamais un réglage.
                    val trimmed = line.trim()
                    if (Reminders.isReminderLine(line) || trimmed.startsWith("//") || trimmed.startsWith(">")) continue
                    TimerSession.Mode.fromKeyword(line)?.let { mode = it }
                    numbers(CLOCK, line)?.let { pair = it[0] to it[1] }
                }
                seconds = pair?.let { (first, second) ->
                    if (mode == TimerSession.Mode.ALARM) first * 3600 + second * 60 else first * 60 + second
                }
            }
            // Valeur démesurée : illisible (au-delà d'un Int), comme sur Mac.
            if (seconds != null && seconds > Int.MAX_VALUE) seconds = null
            if (mode == TimerSession.Mode.ALARM) return mode to TimerSession.normalizedClock(seconds?.toInt() ?: (7 * 3600))
            return mode to (seconds?.toInt() ?: 600)
        }

        private val MODE_WORDS = setOf("countdown", "stopwatch", "alarm", "alarme", "pomodoro", "minuteur", "chrono")
        private val CLOCK = Regex("(\\d+):(\\d{1,2})")
        private val LONG_CLOCK = Regex("(\\d+):(\\d{1,2}):(\\d{1,2})")
        private val HOUR_CLOCK = Regex("(?<!\\d)(\\d{1,2})\\s*h\\s*(\\d{1,2})?(?!\\d)")

        /** Le mot de mode qui ouvre une ligne de réglage (« countdown 4:30 »), ou null. */
        fun settingWord(line: String): String? =
            line.trim().lowercase().split(" ").first().takeIf { it in MODE_WORDS }

        /** Réglage d'une ligne : « 4:30 », « 1:30:00 » (durée) ; « 07:30 », « 7h30 » (alarme). */
        private fun settingSeconds(line: String, alarm: Boolean): Long? {
            if (alarm) return (numbers(CLOCK, line) ?: numbers(HOUR_CLOCK, line))?.let { it[0] * 3600 + it[1] * 60 }
            numbers(LONG_CLOCK, line)?.let { return it[0] * 3600 + it[1] * 60 + it[2] }
            return numbers(CLOCK, line)?.let { it[0] * 60 + it[1] }
        }

        /**
         * Nombres des groupes de la première correspondance (0 pour un groupe
         * absent) ; null sans correspondance ou pour un nombre au-delà d'un Int.
         */
        private fun numbers(regex: Regex, line: String): List<Long>? {
            val match = regex.find(line) ?: return null
            return (1 until match.groups.size).map { index ->
                val text = match.groups[index]?.value ?: return@map 0L
                text.toIntOrNull()?.toLong() ?: return null
            }
        }

        /**
         * Alarme répétée : la ligne « répéter : chaque jour » (ou « … chaque
         * lundi et jeudi ») sous la ligne de réglage. Elle est sur sa propre
         * ligne pour qu'une version 0.7.0, qui réécrit la ligne de réglage
         * (« alarm HH:MM ») quand elle adopte une heure, ne la perde pas.
         * L'ancienne forme sur la ligne de réglage (« alarm 07:00 chaque jour »)
         * est encore lue. Les jours ISO (les sept pour « chaque jour »), ou null.
         * Même règle que NoteStore.alarmRepeatDays.
         */
        fun alarmRepeatDays(content: String): Set<Int>? {
            if (alarmSettingSplit(content) == null) return null
            repeatLine(content)?.let { (_, rule) -> return alarmDays(rule) }
            val (_, rest) = alarmSettingSplit(content) ?: return null
            return alarmDays(rest)
        }

        private fun alarmDays(raw: String): Set<Int>? =
            when (val rule = be.cobaltfilms.alphanote.domain.ReminderRepeat.parseRule(raw)) {
                is be.cobaltfilms.alphanote.domain.ReminderRepeat.Rule.Days -> if (rule.n == 1) (1..7).toSet() else null
                is be.cobaltfilms.alphanote.domain.ReminderRepeat.Rule.Weekly -> rule.days.takeIf { it.isNotEmpty() }
                else -> null
            }

        /** Une ligne « répéter : … », lisible ou non (une transcription n'en écrit jamais : ExternalText). */
        fun isRepeatLine(line: String): Boolean = REPEAT_LINE.matchEntire(line.removeSuffix("\r").lowercase()) != null

        /** « répéter : … » (majuscules, accents et espaces libres). */
        private val REPEAT_LINE = Regex("""^\s*r[ée]p[ée]ter\s*:\s*(.+?)\s*$""")

        /** La première ligne « répéter : <jours> » lisible : (index, jours). */
        private fun repeatLine(content: String): Pair<Int, String>? {
            content.split("\n").forEachIndexed { index, raw ->
                val match = REPEAT_LINE.matchEntire(raw.removeSuffix("\r").lowercase()) ?: return@forEachIndexed
                if (alarmDays(match.groupValues[1]) != null) return index to match.groupValues[1]
            }
            return null
        }

        /** La ligne écrite sous le réglage d'une alarme répétée : « répéter : chaque jour ». */
        fun repeatLineText(days: Set<Int>): String {
            val rule = if (days.size == 7) be.cobaltfilms.alphanote.domain.ReminderRepeat.Rule.Days(1)
                else be.cobaltfilms.alphanote.domain.ReminderRepeat.Rule.Weekly(days)
            return "répéter : ${be.cobaltfilms.alphanote.domain.ReminderRepeat(rule).text}"
        }

        /**
         * « Arrêter la répétition » : la ligne « répéter » part (ou, ancienne
         * forme, les jours de la ligne de réglage) ; l'heure reste. Null : rien à arrêter.
         */
        fun withoutAlarmRepeat(content: String): String? {
            if (alarmRepeatDays(content) == null) return null
            val lines = content.split("\n").toMutableList()
            repeatLine(content)?.let { (index, _) ->
                lines.removeAt(index)
                return lines.joinToString("\n")
            }
            val (head, _) = alarmSettingSplit(content) ?: return null
            val index = lines.indexOfFirst { settingWord(it) != null }
            if (index < 0) return null
            lines[index] = head + if (lines[index].endsWith("\r")) "\r" else ""
            return lines.joinToString("\n")
        }

        private val ALARM_CLOCK = Regex("(\\d+):(\\d{1,2})|(?<!\\d)(\\d{1,2})\\s*h\\s*(\\d{1,2})?(?!\\d)")

        /** La ligne de réglage d'une alarme coupée après l'heure : (« alarm 07:00 », « chaque jour »). */
        private fun alarmSettingSplit(content: String): Pair<String, String>? {
            val line = content.split("\n").firstOrNull { settingWord(it) != null } ?: return null
            if (settingWord(line)?.let { TimerSession.Mode.fromKeyword(it) } != TimerSession.Mode.ALARM) return null
            val clock = ALARM_CLOCK.find(line) ?: return null
            return line.substring(0, clock.range.last + 1) to line.substring(clock.range.last + 1)
        }

        /** Ligne de réglage écrite dans la note (« countdown 4:30 », « stopwatch »). */
        fun timerLine(mode: TimerSession.Mode, seconds: Int): String = when (mode) {
            TimerSession.Mode.STOPWATCH -> "stopwatch"
            TimerSession.Mode.COUNTDOWN -> "countdown ${seconds / 60}:${"%02d".format(seconds % 60)}"
            TimerSession.Mode.ALARM -> "alarm ${TimerSession.clock(seconds)}"
        }

        /**
         * Remplace la ligne de réglage (première ligne qui commence par un mode),
         * ou l'ajoute sous l'en-tête ; le reste de la note n'est pas touché.
         * Port de NoteStore.contentWithTimerLine (macOS).
         */
        fun contentWithTimerLine(content: String, mode: TimerSession.Mode, seconds: Int): String {
            val lines = content.split("\n").toMutableList()
            var line = timerLine(mode, seconds)
            val index = lines.indexOfFirst { settingWord(it) != null }
            // Alarme répétée, ancienne forme sur la ligne de réglage : l'heure
            // change, les jours restent. La ligne « répéter » n'est pas touchée.
            if (mode == TimerSession.Mode.ALARM && repeatLine(content) == null && alarmRepeatDays(content) != null) {
                alarmSettingSplit(content)?.second?.trim()?.takeIf { it.isNotEmpty() }?.let { line += " $it" }
            }
            if (index >= 0) {
                lines[index] = line
            } else {
                val headerIndex = if (lines.firstOrNull()?.trim()?.lowercase()?.startsWith("timer") == true) 1 else 0
                lines.add(minOf(headerIndex, lines.size), line)
            }
            return lines.joinToString("\n")
        }
    }
}
