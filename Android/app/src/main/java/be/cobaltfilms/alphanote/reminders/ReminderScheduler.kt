package be.cobaltfilms.alphanote.reminders

import android.app.AlarmManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.media.AudioAttributes
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import be.cobaltfilms.alphanote.MainActivity
import be.cobaltfilms.alphanote.R
import be.cobaltfilms.alphanote.data.NoteRepository
import be.cobaltfilms.alphanote.domain.Reminder
import be.cobaltfilms.alphanote.domain.ReminderKind
import be.cobaltfilms.alphanote.domain.ReminderRepeat
import be.cobaltfilms.alphanote.domain.Reminders
import be.cobaltfilms.alphanote.domain.lastMissed
import be.cobaltfilms.alphanote.domain.occurrences
import java.time.Instant
import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.timer.AlarmSound
import be.cobaltfilms.alphanote.timer.TimerRegistry
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/** Ce que le planificateur demande à AlarmManager (remplacé par un faux en test). */
internal interface ReminderAlarms {
    fun cancel(noteUUID: String, code: Int)
    fun schedule(noteUUID: String, code: Int, title: String, reminder: Reminder, sound: AlarmSound, atMillis: Long)
    /** L'alarme est encore armée (pas annulée par un arrêt forcé ou un redémarrage). */
    fun isArmed(noteUUID: String, code: Int): Boolean = false
}

/**
 * Rappels de notes (0.6.0). Chaque rappel du texte devient une alarme système
 * (AlarmManager.setAlarmClock, comme les minuteurs) : elle se déclenche même
 * écran éteint et app fermée. Les alarmes d'une note sont remplacées à chaque
 * sauvegarde ; elles sont reprogrammées au démarrage de l'app et après un redémarrage.
 */
object ReminderScheduler {
    private const val PREFS = "alphanote_reminders"
    internal const val ACTION_FIRE = "be.cobaltfilms.alphanote.REMINDER_FIRE"
    private const val EXTRA_NOTE = "note"
    private const val EXTRA_TITLE = "title"
    private const val EXTRA_AT = "at"
    private const val EXTRA_KINDS = "kinds"
    private const val EXTRA_SOUND = "sound"
    /** Ancre d'un rappel répété (« 2026-12-21 07:00 ») : le bouton « Arrêter » la retire. */
    private const val EXTRA_STAMP = "stamp"
    internal const val ACTION_STOP_REPEAT = "be.cobaltfilms.alphanote.REMINDER_STOP_REPEAT"
    private const val EXTRA_NOTIFICATION = "notification"
    /** Répétition d'un rappel répété (« chaque jour, jusqu'au 2027-01-31 ») : la suivante est armée dès la sonnerie. */
    private const val EXTRA_RULE = "rule"
    /** Instant de l'occurrence (ms) : distingue les deux 02:30 du passage à l'heure d'hiver. */
    private const val EXTRA_OCCURRENCE = "occurrence"
    private const val KEY_SOUND = "sound"
    /** Réglage « Afficher le texte des rappels sur l'écran verrouillé » (décision 7) : désactivé par défaut. */
    private const val KEY_SHOW_WORDS = "show_words_on_lock_screen"

    /** Lu à l'heure du rappel, sans attendre (récepteur d'alarme). */
    fun showsWordsOnLockScreen(context: Context): Boolean = prefs(context).getBoolean(KEY_SHOW_WORDS, false)

    fun setShowsWordsOnLockScreen(context: Context, show: Boolean) {
        prefs(context).edit().putBoolean(KEY_SHOW_WORDS, show).apply()
    }
    /** Une alarme approchée peut arriver quelques minutes après l'heure ; une heure suffit largement. */
    private const val PAST_GRACE_MILLIS = 60 * 60 * 1000L

    /** Remplace les alarmes de la note par celles de [content]. Un texte vide les supprime toutes. */
    fun sync(context: Context, noteUUID: String, title: String, content: String, sound: AlarmSound) {
        sync(prefs(context), SystemAlarms(context), noteUUID, title, content, sound)
    }

    /** Reprogramme les rappels de toutes les notes (démarrage de l'app, redémarrage du téléphone, synchro). */
    suspend fun rescheduleAll(context: Context, repository: NoteRepository) {
        val prefs = prefs(context)
        rescheduleAll(prefs, SystemAlarms(context), repository.getAllNotDeleted(), AlarmSound.fromRaw(prefs.getString(KEY_SOUND, null)))
    }

    /**
     * Après une synchro : rappels reprogrammés, minuteurs des notes supprimées
     * ou changées ailleurs arrêtés. Un échec ici ne doit jamais casser la
     * synchro, déjà faite.
     */
    suspend fun afterSync(context: Context, repository: NoteRepository) {
        try {
            rescheduleAll(context, repository)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            android.util.Log.w("ReminderScheduler", "Rappels non reprogrammés après la synchro", error)
        }
        TimerRegistry.shared.reconcile(context, repository)
    }

    /** [archived] : une note archivée ne programme aucun rappel répété (désarchivée, ils reprennent). */
    fun sync(context: Context, noteUUID: String, title: String, content: String, sound: AlarmSound, archived: Boolean) {
        sync(prefs(context), SystemAlarms(context), noteUUID, title, content, sound, archived = archived)
    }

    internal fun sync(
        prefs: SharedPreferences, alarms: ReminderAlarms, noteUUID: String, title: String, content: String, sound: AlarmSound,
        nowMillis: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault(), archived: Boolean = false
    ) {
        val key = key(noteUUID)
        val previous = prefs.getStringSet(key, emptySet()).orEmpty()

        val scheduled = mutableSetOf<String>()
        val previousArmed = prefs.getStringSet(armedKey(noteUUID), emptySet()).orEmpty()
        val armed = mutableSetOf<String>()
        for (reminder in Reminders.parse(content)) {
            if (reminder.repeating != null) {
                // Note archivée : la répétition s'arrête (Paul, 21 décembre 2026) ; son alarme est annulée.
                if (archived) continue
                // Rappel répété : une seule alarme, pour la prochaine occurrence
                // (réarmée quand elle sonne, au lancement, au démarrage, après
                // une synchro, au changement de fuseau).
                val now = Instant.ofEpochMilli(nowMillis)
                // La précédente, passée depuis peu : son alarme approchée peut encore arriver.
                reminder.lastMissed(now.minusMillis(PAST_GRACE_MILLIS), now, zone)?.let { recent ->
                    val code = occurrenceCode(noteUUID, recent)
                    if (code.toString() in previous) {
                        scheduled += code.toString()
                        armed += previousArmed.filter { it.startsWith("$code|") }
                    }
                }
                val next = reminder.occurrences(now, limit = 1, zone = zone).firstOrNull() ?: continue
                val local = next.atZone(zone).toLocalDateTime()
                val code = occurrenceCode(noteUUID, next)
                alarms.schedule(noteUUID, code, title, reminder.copy(at = local, anchorStamp = reminder.stamp), sound, next.toEpochMilli())
                scheduled += code.toString()
                armed += "$code|${reminder.stamp}|$next"
                continue
            }
            val millis = Reminders.instant(reminder.at, zone).toEpochMilli()
            val code = code(noteUUID, reminder)
            if (millis <= nowMillis) {
                // Heure passée : pas reprogrammé. Son alarme n'est peut-être pas
                // encore arrivée (approchée, retardée de quelques minutes) : une
                // sauvegarde ou une synchro à ce moment-là ne l'annule pas.
                if (code.toString() in previous && nowMillis - millis < PAST_GRACE_MILLIS) scheduled += code.toString()
                continue
            }
            alarms.schedule(noteUUID, code, title, reminder, sound, millis)
            scheduled += code.toString()
        }
        // Seules les alarmes des rappels qui ne sont plus dans le texte sont
        // annulées ; une alarme reprogrammée remplace la précédente (même
        // PendingIntent). Même règle que ReminderScheduler.sync sur Mac et iPhone.
        (previous - scheduled).forEach { code -> code.toIntOrNull()?.let { alarms.cancel(noteUUID, it) } }
        // Une note sans rappel ne laisse pas de clé : le fichier ne grossit pas
        // d'une entrée vide par note enregistrée.
        val keepsKey = scheduled.isNotEmpty()
        val soundChanged = keepsKey && prefs.getString(KEY_SOUND, null) != sound.raw
        val armedChanged = armed != previousArmed
        if (scheduled == previous && !soundChanged && !armedChanged && (keepsKey || !prefs.contains(key))) return
        val editor = prefs.edit()
        if (keepsKey) editor.putStringSet(key, scheduled) else editor.remove(key)
        // L'occurrence armée de chaque rappel répété, pour dire la dernière manquée.
        if (armed.isNotEmpty()) editor.putStringSet(armedKey(noteUUID), armed) else editor.remove(armedKey(noteUUID))
        if (soundChanged) editor.putString(KEY_SOUND, sound.raw)
        editor.apply()
    }

    /**
     * Toutes les notes : leurs rappels sont reprogrammés, et ceux des notes
     * supprimées, mises au coffre ou dont le rappel a été retiré (ici ou sur
     * un autre appareil) sont annulés.
     */
    internal fun rescheduleAll(
        prefs: SharedPreferences, alarms: ReminderAlarms, notes: List<Note>, sound: AlarmSound,
        nowMillis: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault()
    ) {
        val withReminders = notes.filter { !it.isVault && it.content.contains("rappel", ignoreCase = true) }
        withReminders.forEach { sync(prefs, alarms, it.uuid, it.effectiveTitle, it.content, sound, nowMillis, zone, archived = it.archived) }
        val kept = withReminders.map { it.uuid }.toSet()
        prefs.all.keys.filter { it.startsWith(CODES_PREFIX) }.map { it.removePrefix(CODES_PREFIX) }
            .filter { it !in kept }
            .forEach { sync(prefs, alarms, it, "", "", sound, nowMillis, zone) }
    }

    /** Un rappel dont l'heure est passée téléphone éteint : AlarmManager l'a oublié au redémarrage. */
    internal data class Missed(val noteUUID: String, val title: String, val reminder: Reminder)

    /**
     * L'alarme du rappel a sonné : son code n'est plus suivi. Au redémarrage,
     * un code encore enregistré pour une heure passée est donc un rappel qui
     * n'a pas sonné ([takeMissed]).
     */
    internal fun recordFired(prefs: SharedPreferences, noteUUID: String, code: Int) {
        val key = key(noteUUID)
        val codes = prefs.getStringSet(key, null) ?: return
        if (code.toString() !in codes) return
        val left = codes - code.toString()
        val editor = prefs.edit()
        if (left.isEmpty()) editor.remove(key) else editor.putStringSet(key, left)
        val armed = prefs.getStringSet(armedKey(noteUUID), null)
        if (armed != null) {
            val keptArmed = armed.filterNot { it.startsWith("$code|") }.toSet()
            if (keptArmed.isEmpty()) editor.remove(armedKey(noteUUID)) else editor.putStringSet(armedKey(noteUUID), keptArmed)
        }
        editor.apply()
    }

    /**
     * Redémarrage du téléphone, avant de reprogrammer : un rappel programmé
     * (son code est enregistré) dont l'heure est passée n'a pas sonné. Rendu
     * pour être dit une fois : son code est retiré, comme s'il avait sonné.
     * Une note du coffre n'est jamais dite (son titre resterait sur l'écran
     * verrouillé).
     */
    internal fun takeMissed(
        prefs: SharedPreferences, notes: List<Note>,
        nowMillis: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault(),
        stillArmed: (noteUUID: String, code: Int) -> Boolean = { _, _ -> false }
    ): List<Missed> {
        val missed = mutableListOf<Missed>()
        for (note in notes) {
            if (note.isVault) continue
            val codes = prefs.getStringSet(key(note.uuid), null) ?: continue
            val armedEntries = prefs.getStringSet(armedKey(note.uuid), null).orEmpty()
            for (reminder in Reminders.parse(note.content)) {
                if (reminder.repeating != null) {
                    // Rappel répété : seule la dernière occurrence passée depuis
                    // celle qui était armée est dite, une fois.
                    for (entry in armedEntries) {
                        val parts = entry.split('|')
                        if (parts.size != 3 || parts[1] != reminder.stamp || parts[0] !in codes) continue
                        val code = parts[0].toIntOrNull() ?: continue
                        val armedInstant = armedOccurrence(parts[2], zone) ?: continue
                        if (armedInstant.toEpochMilli() > nowMillis || stillArmed(note.uuid, code)) continue
                        val last = reminder.lastMissed(armedInstant, Instant.ofEpochMilli(nowMillis), zone)
                        if (last != null) missed += Missed(note.uuid, note.effectiveTitle, reminder.copy(at = last.atZone(zone).toLocalDateTime()))
                        recordFired(prefs, note.uuid, code)
                    }
                    continue
                }
                val code = code(note.uuid, reminder)
                if (code.toString() !in codes || Reminders.instant(reminder.at, zone).toEpochMilli() > nowMillis) continue
                // Alarme encore armée (approchée, en retard de quelques minutes) : elle sonnera.
                if (stillArmed(note.uuid, code)) continue
                missed += Missed(note.uuid, note.effectiveTitle, reminder)
                recordFired(prefs, note.uuid, code)
            }
        }
        return missed.sortedBy { it.reminder.at }
    }

    /**
     * Lancement de l'app (w5-a4) : un arrêt forcé (Réglages › Forcer l'arrêt,
     * certains gestionnaires de batterie) annule les alarmes de l'app sans
     * redémarrer le téléphone, et l'app arrêtée ne reçoit pas non plus le
     * redémarrage. Un rappel suivi dont l'heure est passée et dont l'alarme
     * n'est plus armée n'a donc pas sonné : dit une fois, comme au redémarrage.
     * Une alarme encore armée (processus seulement relancé) sonnera : rien.
     */
    internal fun takeMissedAtLaunch(
        prefs: SharedPreferences, alarms: ReminderAlarms, notes: List<Note>,
        nowMillis: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault()
    ): List<Missed> = takeMissed(prefs, notes, nowMillis, zone, alarms::isArmed)

    /** Texte de la notification d'un rappel manqué : l'heure, et le jour quand ce n'est pas aujourd'hui. */
    internal fun missedText(at: LocalDateTime, today: LocalDate, atLaunch: Boolean = false): String {
        val clock = at.format(DateTimeFormatter.ofPattern("HH:mm"))
        val day = if (at.toLocalDate() == today) "de" else "du ${at.format(DateTimeFormatter.ofPattern("d MMMM", Locale.FRENCH))} à"
        return "Rappel $day $clock manqué — " + if (atLaunch) "AlphaNote était arrêtée" else "le téléphone était éteint"
    }

    /**
     * Redémarrage du téléphone : les rappels passés pendant qu'il était
     * éteint sont dits, une fois, sans sonnerie (comme les minuteurs,
     * TimerAlarms.notifyMissed). [atLaunch] : lancement de l'app, avant de
     * reprogrammer (arrêt forcé, voir [takeMissedAtLaunch]).
     */
    suspend fun notifyMissed(context: Context, repository: NoteRepository, atLaunch: Boolean = false) {
        val notes = repository.getAllNotDeleted()
        val missed = if (atLaunch) takeMissedAtLaunch(prefs(context), SystemAlarms(context), notes) else takeMissed(prefs(context), notes)
        if (missed.isEmpty()) return
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        val channelId = "rappel_manque"
        if (manager.getNotificationChannel(channelId) == null) {
            manager.createNotificationChannel(
                NotificationChannel(channelId, "Rappels manqués", NotificationManager.IMPORTANCE_DEFAULT).apply { setSound(null, null) }
            )
        }
        val open = PendingIntent.getActivity(
            context, 0, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val today = LocalDate.now()
        val showWords = showsWordsOnLockScreen(context)
        for (gone in missed) {
            val text = ReminderNotificationText.build(gone.title, missedText(gone.reminder.at, today, atLaunch), showWords)
            val notification = NotificationCompat.Builder(context, channelId)
                .setSmallIcon(R.drawable.ic_launcher_foreground)
                .setContentTitle(text.title)
                .setContentText(text.body)
                .setCategory(NotificationCompat.CATEGORY_REMINDER)
                .setContentIntent(open)
                .setAutoCancel(true)
                .setVisibility(visibility(text))
                .build()
            runCatching { manager.notify(gone.noteUUID, (gone.noteUUID + gone.reminder.at).hashCode(), notification) }
        }
    }

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private const val CODES_PREFIX = "codes_"
    private fun key(noteUUID: String) = "$CODES_PREFIX$noteUUID"
    /** Occurrences armées des rappels répétés d'une note : « code|ancre|occurrence ». */
    private fun armedKey(noteUUID: String) = "armed_$noteUUID"
    /** Code de requête de l'alarme d'un rappel, enregistré tant qu'elle est suivie. */
    private fun code(noteUUID: String, reminder: Reminder) = code(noteUUID, reminder.at)
    /** Code de l'alarme d'un rappel simple (uuid|date haché). */
    internal fun code(noteUUID: String, at: LocalDateTime) = "$noteUUID|$at".hashCode()

    /**
     * Code de l'alarme d'une occurrence d'un rappel répété : son instant, pas
     * son heure affichée. Les deux 02:30 du passage à l'heure d'hiver (toutes
     * les 30 minutes) ont ainsi chacune leur alarme et leur enregistrement.
     */
    internal fun occurrenceCode(noteUUID: String, at: Instant) = "$noteUUID|@${at.epochSecond}".hashCode()

    /** L'occurrence d'une entrée « code|ancre|occurrence » : un instant (ou, écrit avant, une heure locale). */
    private fun armedOccurrence(raw: String, zone: ZoneId): Instant? =
        runCatching { Instant.parse(raw) }.getOrNull()
            ?: runCatching { Reminders.instant(LocalDateTime.parse(raw), zone) }.getOrNull()

    /**
     * Un rappel répété vient de sonner (ReminderReceiver) : son occurrence
     * suivante est armée tout de suite, d'après ce que porte l'alarme
     * (ancre, répétition, natures), avant de relire toutes les notes. Ainsi
     * la base lente ou un processus tué ne perd pas la suivante. Rend son instant.
     */
    internal fun armNext(
        prefs: SharedPreferences, alarms: ReminderAlarms, noteUUID: String, title: String,
        stamp: String, rule: String, kinds: Set<ReminderKind>, firedAtMillis: Long?, sound: AlarmSound,
        nowMillis: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault()
    ): Instant? {
        val anchor = Reminders.parse("rappel $stamp : notification").singleOrNull()?.at ?: return null
        val pieces = rule.split(',')
        val repeating = pieces.firstNotNullOfOrNull { ReminderRepeat.parseRule(it) }
            ?.let { ReminderRepeat(it, pieces.firstNotNullOfOrNull { piece -> ReminderRepeat.parseUntil(piece) }) } ?: return null
        val reminder = Reminder(anchor, kinds.ifEmpty { setOf(ReminderKind.NOTIFICATION) }, repeating)
        // Après l'occurrence qui vient de sonner (même arrivée un peu en avance), jamais elle.
        val after = Instant.ofEpochMilli(maxOf(nowMillis, firedAtMillis ?: nowMillis))
        val next = reminder.occurrences(after, limit = 1, zone = zone).firstOrNull() ?: return null
        val code = occurrenceCode(noteUUID, next)
        alarms.schedule(noteUUID, code, title, reminder.copy(at = next.atZone(zone).toLocalDateTime(), anchorStamp = stamp), sound, next.toEpochMilli())
        val editor = prefs.edit()
        editor.putStringSet(key(noteUUID), prefs.getStringSet(key(noteUUID), emptySet()).orEmpty() + code.toString())
        editor.putStringSet(armedKey(noteUUID), prefs.getStringSet(armedKey(noteUUID), emptySet()).orEmpty() + "$code|$stamp|$next")
        editor.apply()
        return next
    }

    /** [armNext] d'après l'alarme qui vient de sonner. */
    internal fun armNext(context: Context, intent: Intent) {
        val noteUUID = intent.getStringExtra(EXTRA_NOTE) ?: return
        val stamp = intent.getStringExtra(EXTRA_STAMP) ?: return
        val rule = intent.getStringExtra(EXTRA_RULE) ?: return
        val kinds = intent.getStringArrayExtra(EXTRA_KINDS).orEmpty().mapNotNull { ReminderKind.fromRaw(it) }.toSet()
        val fired = intent.getLongExtra(EXTRA_OCCURRENCE, -1L).takeIf { it >= 0 }
        armNext(prefs(context), SystemAlarms(context), noteUUID, intent.getStringExtra(EXTRA_TITLE).orEmpty(), stamp, rule, kinds, fired,
            AlarmSound.fromRaw(intent.getStringExtra(EXTRA_SOUND)))
    }

    /** AlarmManager : alarme exacte quand c'est permis, sinon approchée. */
    private class SystemAlarms(private val context: Context) : ReminderAlarms {
        private val manager: AlarmManager? = context.getSystemService(AlarmManager::class.java)

        override fun cancel(noteUUID: String, code: Int) {
            manager?.cancel(fireIntent(context, noteUUID, code, null, null, null, null))
        }

        /** Le PendingIntent de l'alarme existe encore : un arrêt forcé ou un redémarrage les retire tous. */
        override fun isArmed(noteUUID: String, code: Int): Boolean =
            PendingIntent.getBroadcast(context, code, fireIntentOf(context, noteUUID, code), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_NO_CREATE) != null

        override fun schedule(noteUUID: String, code: Int, title: String, reminder: Reminder, sound: AlarmSound, atMillis: Long) {
            val manager = manager ?: return
            val fire = fireIntent(context, noteUUID, code, title, reminder, sound, atMillis)
            val show = PendingIntent.getActivity(
                context, 0, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            // Android 12 et 12L : « Alarmes et rappels » peut être retiré à
            // l'app ; setAlarmClock lèverait alors une SecurityException (et
            // l'app planterait à chaque lancement). Comme les minuteurs, une
            // alarme approchée prend le relais.
            val exact = Build.VERSION.SDK_INT < Build.VERSION_CODES.S || manager.canScheduleExactAlarms()
            try {
                if (exact) manager.setAlarmClock(AlarmManager.AlarmClockInfo(atMillis, show), fire)
                else manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atMillis, fire)
            } catch (refused: SecurityException) {
                runCatching { manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atMillis, fire) }
            }
        }
    }

    /**
     * PendingIntent d'une alarme. Le code de requête et l'URI identifient l'alarme ;
     * les extras ne servent qu'à l'affichage quand elle sonne.
     */
    private fun fireIntent(
        context: Context, noteUUID: String, code: Int,
        title: String?, reminder: Reminder?, sound: AlarmSound?, atMillis: Long?
    ): PendingIntent {
        val intent = fireIntentOf(context, noteUUID, code)
            .putExtra(EXTRA_NOTE, noteUUID)
            .putExtra(EXTRA_TITLE, title)
            .putExtra(EXTRA_AT, reminder?.at?.toString())
            .putExtra(EXTRA_KINDS, reminder?.kinds?.map { it.raw }?.toTypedArray())
            .putExtra(EXTRA_SOUND, sound?.raw)
            .putExtra(EXTRA_STAMP, reminder?.takeIf { it.repeating != null }?.let { it.anchorStamp ?: it.stamp })
            .putExtra(EXTRA_RULE, reminder?.repeating?.pieces?.joinToString(", "))
            .apply { if (reminder?.repeating != null && atMillis != null) putExtra(EXTRA_OCCURRENCE, atMillis) }
        return PendingIntent.getBroadcast(context, code, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }

    /** Ce qui identifie l'alarme d'un rappel (Intent.filterEquals) : récepteur, action et URI ; pas les extras. */
    private fun fireIntentOf(context: Context, noteUUID: String, code: Int): Intent =
        Intent(context, ReminderReceiver::class.java)
            .setAction(ACTION_FIRE)
            .setData(Uri.parse("alphanote-reminder://$noteUUID/$code"))

    /** Affiche le rappel : notification, avec sonnerie et/ou vibration selon les natures demandées. */
    internal fun show(context: Context, intent: Intent) {
        val noteUUID = intent.getStringExtra(EXTRA_NOTE) ?: return
        // Sonné : plus suivi, il ne passera pas pour manqué au redémarrage.
        intent.data?.lastPathSegment?.toIntOrNull()?.let { recordFired(prefs(context), noteUUID, it) }
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        val kinds = intent.getStringArrayExtra(EXTRA_KINDS).orEmpty()
            .mapNotNull { ReminderKind.fromRaw(it) }.toSet()
        val sound = AlarmSound.fromRaw(intent.getStringExtra(EXTRA_SOUND))
        val channelId = channel(context, manager, kinds, sound)
        val at = intent.getStringExtra(EXTRA_AT)?.let { runCatching { LocalDateTime.parse(it) }.getOrNull() }

        val open = PendingIntent.getActivity(
            context, 0, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        // Les mots du rappel : le titre affiché de la note (la tâche, pour un rappel de la barre).
        val showWords = showsWordsOnLockScreen(context)
        val words = intent.getStringExtra(EXTRA_TITLE).orEmpty()
        val text = if (at != null) ReminderNotificationText.build(words, at, showWords)
            else ReminderNotificationText.build(words, "AlphaNote", showWords)
        val stamp = intent.getStringExtra(EXTRA_STAMP)
        // Une notification par occurrence : les deux 02:30 d'octobre ont chacune la leur.
        val occurrence = intent.getLongExtra(EXTRA_OCCURRENCE, -1L)
        val notificationId = if (occurrence >= 0) (noteUUID + "@" + occurrence).hashCode() else (noteUUID + at).hashCode()
        val builder = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle(text.title)
            .setContentText(text.body)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setContentIntent(open)
            .setAutoCancel(true)
            .setVisibility(visibility(text))
        // Rappel répété : « Arrêter » retire la répétition de la note (synchronisée partout).
        for (label in actions(stamp)) {
            val stop = PendingIntent.getBroadcast(
                context, notificationId,
                Intent(context, ReminderReceiver::class.java).setAction(ACTION_STOP_REPEAT)
                    .setData(Uri.parse("alphanote-reminder-stop://$noteUUID/$notificationId"))
                    .putExtra(EXTRA_NOTE, noteUUID).putExtra(EXTRA_STAMP, stamp).putExtra(EXTRA_NOTIFICATION, notificationId),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            )
            builder.addAction(0, label, stop)
        }
        runCatching { manager.notify(noteUUID, notificationId, builder.build()) }
    }

    /** Les boutons de la notification : « Arrêter » pour un rappel répété ([stamp] : son ancre), rien sinon. */
    internal fun actions(stamp: String?): List<String> = if (stamp.isNullOrEmpty()) emptyList() else listOf("Arrêter")

    /** Le rappel qui vient de sonner se répète : la suivante est à armer. */
    internal fun isRepeating(intent: Intent): Boolean = !intent.getStringExtra(EXTRA_STAMP).isNullOrEmpty()

    /**
     * « Arrêter » : la ligne de cette ancre perd sa répétition, la note est
     * enregistrée (elle partira à la prochaine synchro, et les autres appareils
     * cessent aussi) et ses rappels reprogrammés. Rend le nouveau texte, ou
     * null s'il n'y avait rien à arrêter (déjà arrêté ailleurs, note au coffre).
     */
    internal suspend fun stopRepeat(repository: NoteRepository, noteUUID: String, stamp: String): Note? =
        (stopRepeatOutcome(repository, noteUUID, stamp) as? RepeatStop.Outcome.Stopped)?.note

    /** Comme [stopRepeat], en disant pourquoi rien n'a été écrit. */
    internal suspend fun stopRepeatOutcome(repository: NoteRepository, noteUUID: String, stamp: String): RepeatStop.Outcome {
        // Une note supprimée (dans la corbeille de la synchro) ou au coffre n'est jamais réécrite.
        val note = repository.getNoteByUuid(noteUUID)?.takeIf { !it.isDeleted && !it.isVault } ?: return RepeatStop.Outcome.NotFound
        val content = Reminders.withoutRepeat(note.content, stamp) ?: return RepeatStop.Outcome.AlreadyStopped
        return RepeatStop.Outcome.Stopped(repository.updateNote(note.copy(content = content)))
    }

    /**
     * Le bouton « Arrêter » touché (ReminderReceiver) : la note est réécrite
     * une fois, ses rappels reprogrammés, puis une synchro part tout de suite
     * ([requestSync]) pour que les autres appareils cessent aussi. Note
     * introuvable : [notFound] le dit.
     */
    internal suspend fun handleStopRepeat(
        repository: NoteRepository, prefs: SharedPreferences, alarms: ReminderAlarms, noteUUID: String, stamp: String,
        requestSync: suspend () -> Unit, notFound: () -> Unit,
        nowMillis: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault()
    ): RepeatStop.Outcome {
        val outcome = stopRepeatOutcome(repository, noteUUID, stamp)
        when (outcome) {
            is RepeatStop.Outcome.Stopped -> {
                val note = outcome.note
                sync(prefs, alarms, noteUUID, note.effectiveTitle, note.content, AlarmSound.fromRaw(prefs.getString(KEY_SOUND, null)),
                    nowMillis, zone, archived = note.archived)
                requestSync()
            }
            RepeatStop.Outcome.NotFound -> notFound()
            RepeatStop.Outcome.AlreadyStopped -> Unit
        }
        return outcome
    }

    internal suspend fun onStopRepeat(context: Context, intent: Intent) {
        val noteUUID = intent.getStringExtra(EXTRA_NOTE) ?: return
        val stamp = intent.getStringExtra(EXTRA_STAMP) ?: return
        context.getSystemService(NotificationManager::class.java)
            ?.cancel(noteUUID, intent.getIntExtra(EXTRA_NOTIFICATION, 0))
        handleStopRepeat(NoteRepository(context), prefs(context), SystemAlarms(context), noteUUID, stamp,
            requestSync = { RepeatStop.requestSync(context) }, notFound = { RepeatStop.notifyNotFound(context) })
    }

    /**
     * Décision 7 : réglage activé, les mots sont visibles partout ; sinon le
     * contenu posté est déjà générique (« Rappel AlphaNote »).
     */
    internal fun visibility(text: ReminderNotificationText): Int =
        if (text.publicVisibility) NotificationCompat.VISIBILITY_PUBLIC else NotificationCompat.VISIBILITY_PRIVATE

    /**
     * Canal selon les natures : la sonnerie et la vibration sont fixées par le canal
     * (Android ne permet pas de les changer ensuite), donc un canal par combinaison.
     */
    private fun channel(context: Context, manager: NotificationManager, kinds: Set<ReminderKind>, sound: AlarmSound): String {
        val vibrate = ReminderKind.VIBRATION in kinds
        val ring = ReminderKind.SONNERIE in kinds
        val id = when {
            ring -> "rappel_sonnerie_${sound.raw}${if (vibrate) "_vib" else ""}"
            vibrate -> "rappel_vibration"
            else -> "rappel_silencieux"
        }
        if (manager.getNotificationChannel(id) != null) return id
        val channel = NotificationChannel(id, channelName(ring, vibrate, sound), NotificationManager.IMPORTANCE_HIGH)
        if (ring) {
            channel.setSound(
                sound.uri(context),
                AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
            )
        } else {
            channel.setSound(null, null)
        }
        channel.enableVibration(vibrate)
        if (vibrate) channel.vibrationPattern = longArrayOf(0, 500, 200, 500)
        manager.createNotificationChannel(channel)
        return id
    }

    private fun channelName(ring: Boolean, vibrate: Boolean, sound: AlarmSound): String = when {
        ring && vibrate -> "Rappels (${sound.label}, vibration)"
        ring -> "Rappels (${sound.label})"
        vibrate -> "Rappels (vibration)"
        else -> "Rappels (notification)"
    }
}

/** Déclenchement d'une alarme de rappel. Non exporté : seul AlarmManager l'appelle. */
class ReminderReceiver : BroadcastReceiver() {
    @OptIn(kotlinx.coroutines.DelicateCoroutinesApi::class)
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext
        when (intent.action) {
            ReminderScheduler.ACTION_FIRE -> {
                ReminderScheduler.show(context, intent)
                if (!ReminderScheduler.isRepeating(intent)) return
                // Rappel répété : l'occurrence suivante est armée tout de suite,
                // d'après l'alarme elle-même, puis toutes les notes sont relues.
                runCatching { ReminderScheduler.armNext(app, intent) }
                val pending = goAsync()
                kotlinx.coroutines.GlobalScope.launch(kotlinx.coroutines.Dispatchers.IO) {
                    try { runCatching { ReminderScheduler.rescheduleAll(app, NoteRepository(app)) } } finally { pending.finish() }
                }
            }
            ReminderScheduler.ACTION_STOP_REPEAT -> {
                val pending = goAsync()
                kotlinx.coroutines.GlobalScope.launch(kotlinx.coroutines.Dispatchers.IO) {
                    try { runCatching { ReminderScheduler.onStopRepeat(app, intent) } } finally { pending.finish() }
                }
            }
        }
    }
}

/**
 * Après un redémarrage (ou une mise à jour de l'app), AlarmManager oublie
 * tout : on reprogramme les rappels et les minuteurs en marche ; un rappel
 * ou un minuteur dont l'heure est passée téléphone éteint est signalé.
 * Fuseau horaire ou heure changés : les rappels, écrits en heure locale,
 * sont recalés.
 */
class ReminderBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action
        val restart = action == Intent.ACTION_BOOT_COMPLETED || action == Intent.ACTION_MY_PACKAGE_REPLACED
        if (!restart && action != Intent.ACTION_TIMEZONE_CHANGED && action != Intent.ACTION_TIME_CHANGED) return
        val app = context.applicationContext
        val pending = goAsync()
        kotlinx.coroutines.GlobalScope.launch(kotlinx.coroutines.Dispatchers.IO) {
            try {
                val repository = NoteRepository(app)
                // Téléphone éteint : les rappels passés entre-temps sont dits avant d'être oubliés.
                if (action == Intent.ACTION_BOOT_COMPLETED) runCatching { ReminderScheduler.notifyMissed(app, repository) }
                runCatching { ReminderScheduler.rescheduleAll(app, repository) }
                if (restart) TimerRegistry.shared.reconcile(app, repository, notifyMissed = true)
                // Fuseau changé : les alarmes armées « à 7h » se recalent sur l'heure du lieu.
                else if (action == Intent.ACTION_TIMEZONE_CHANGED) TimerRegistry.shared.reconcile(app, repository, followTimeZone = true)
            } finally {
                pending.finish()
            }
        }
    }
}
