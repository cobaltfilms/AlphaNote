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
    data class Snapshot(
        val mode: Mode, val state: State, val targetSeconds: Double, val elapsed: Double, val runStartMillis: Long?,
        val soundPlaying: Boolean, val alarmTime: Int = 7 * 3600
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
        _snapshot.value = _snapshot.value.copy(mode = newMode, targetSeconds = if (leavingAlarm) 10 * 60.0 else targetSeconds)
        persist()
    }

    /** Change l'heure de l'alarme ; armée, elle se recale sur la nouvelle heure. */
    fun setAlarmTime(secondsSinceMidnight: Int) {
        val value = normalizedClock(secondsSinceMidnight)
        _snapshot.value = if (mode == Mode.ALARM && state == State.RUNNING) {
            _snapshot.value.copy(alarmTime = value, elapsed = 0.0, runStartMillis = System.currentTimeMillis(), targetSeconds = secondsUntil(value))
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

    /** Passe en alarme à cette heure et l'arme (demande en langage naturel). */
    fun arm(alarmTime: Int) {
        if (mode != Mode.ALARM) setMode(Mode.ALARM)
        reset()
        _snapshot.value = _snapshot.value.copy(alarmTime = normalizedClock(alarmTime))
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
    fun adoptNoteSetting(newMode: Mode, seconds: Int) {
        if (state != State.STOPPED) return
        val current = _snapshot.value
        _snapshot.value = when (newMode) {
            Mode.ALARM -> {
                val clock = normalizedClock(seconds)
                if (current.mode == Mode.ALARM && current.alarmTime == clock) return
                current.copy(mode = Mode.ALARM, alarmTime = clock)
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
        when (state) {
            // Une alarme ne se met pas en pause : on la désarme.
            State.RUNNING -> if (mode == Mode.ALARM) reset() else pause()
            State.STOPPED, State.PAUSED -> start()
            State.FINISHED -> { reset(); start() }
        }
    }

    fun start() {
        if (state == State.RUNNING) return
        finishedLate = false
        stopSound()
        if (mode == Mode.ALARM) _snapshot.value = _snapshot.value.copy(elapsed = 0.0, targetSeconds = secondsUntil(alarmTime))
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

    fun reset() {
        finishedLate = false
        tickJob?.cancel(); tickJob = null
        stopSound()
        _snapshot.value = _snapshot.value.copy(state = State.STOPPED, elapsed = 0.0, runStartMillis = null)
        persist()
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
                delay(100)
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
        _snapshot.value = _snapshot.value.copy(state = State.FINISHED, elapsed = targetSeconds, runStartMillis = null)
        persist()
        playSound()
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
            next = if (saved.mode != Mode.STOPWATCH && elapsedNow >= saved.targetSeconds) {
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
        fun secondsUntil(secondsSinceMidnight: Int, now: ZonedDateTime = ZonedDateTime.now()): Double {
            val value = normalizedClock(secondsSinceMidnight)
            val time = LocalTime.of(value / 3600, (value % 3600) / 60)
            val from = now.toInstant()
            for (days in 0L..2L) {
                val wall = now.toLocalDate().plusDays(days).atTime(time)
                val offsets = now.zone.rules.getValidOffsets(wall)
                // Aucun décalage valable : heure sautée, décalée de la durée du saut.
                val instants = if (offsets.isEmpty()) listOf(wall.atZone(now.zone).toInstant()) else offsets.map { wall.toInstant(it) }
                instants.sorted().firstOrNull { it.isAfter(from) }?.let {
                    return maxOf(1.0, Duration.between(from, it).toMillis() / 1000.0)
                }
            }
            return 24 * 3600.0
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
            if (session.state == TimerSession.State.FINISHED) {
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
    fun recordFired(noteUUID: String) {
        if (sessions.containsKey(noteUUID)) return
        val all = stored().toMutableMap()
        val saved = all[noteUUID] ?: return
        if (saved.state != TimerSession.State.RUNNING || saved.mode == TimerSession.Mode.STOPWATCH) return
        all[noteUUID] = saved.copy(state = TimerSession.State.FINISHED, elapsed = saved.targetSeconds, runStartMillis = null, soundPlaying = false)
        save(all)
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
                    alarmTime = o.optInt("alarmTime", 7 * 3600)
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
                .put("alarmTime", s.alarmTime))
        }
        prefs()?.edit()?.putString(KEY, root.toString())?.apply()
    }

    companion object {
        val shared = TimerRegistry()
        private const val PREFS = "alphanote_timers"
        private const val KEY = "timerSessionsV1"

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
                    if (Reminders.isReminderLine(line) || line.trim().startsWith("//")) continue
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
        private fun settingWord(line: String): String? =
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
            val line = timerLine(mode, seconds)
            val index = lines.indexOfFirst { settingWord(it) != null }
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
