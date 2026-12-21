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
import be.cobaltfilms.alphanote.domain.Reminders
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
    private const val KEY_SOUND = "sound"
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

    internal fun sync(
        prefs: SharedPreferences, alarms: ReminderAlarms, noteUUID: String, title: String, content: String, sound: AlarmSound,
        nowMillis: Long = System.currentTimeMillis(), zone: ZoneId = ZoneId.systemDefault()
    ) {
        val key = key(noteUUID)
        val previous = prefs.getStringSet(key, emptySet()).orEmpty()

        val scheduled = mutableSetOf<String>()
        for (reminder in Reminders.parse(content)) {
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
        if (scheduled == previous && !soundChanged && (keepsKey || !prefs.contains(key))) return
        val editor = prefs.edit()
        if (keepsKey) editor.putStringSet(key, scheduled) else editor.remove(key)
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
        withReminders.forEach { sync(prefs, alarms, it.uuid, it.effectiveTitle, it.content, sound, nowMillis, zone) }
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
            for (reminder in Reminders.parse(note.content)) {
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
        for (gone in missed) {
            val notification = NotificationCompat.Builder(context, channelId)
                .setSmallIcon(R.drawable.ic_launcher_foreground)
                .setContentTitle(gone.title.ifBlank { "Rappel" })
                .setContentText(missedText(gone.reminder.at, today, atLaunch))
                .setCategory(NotificationCompat.CATEGORY_REMINDER)
                .setContentIntent(open)
                .setAutoCancel(true)
                .build()
            runCatching { manager.notify(gone.noteUUID, (gone.noteUUID + gone.reminder.at).hashCode(), notification) }
        }
    }

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private const val CODES_PREFIX = "codes_"
    private fun key(noteUUID: String) = "$CODES_PREFIX$noteUUID"
    /** Code de requête de l'alarme d'un rappel, enregistré tant qu'elle est suivie. */
    private fun code(noteUUID: String, reminder: Reminder) = "$noteUUID|${reminder.at}".hashCode()

    /** AlarmManager : alarme exacte quand c'est permis, sinon approchée. */
    private class SystemAlarms(private val context: Context) : ReminderAlarms {
        private val manager: AlarmManager? = context.getSystemService(AlarmManager::class.java)

        override fun cancel(noteUUID: String, code: Int) {
            manager?.cancel(fireIntent(context, noteUUID, code, null, null, null))
        }

        /** Le PendingIntent de l'alarme existe encore : un arrêt forcé ou un redémarrage les retire tous. */
        override fun isArmed(noteUUID: String, code: Int): Boolean =
            PendingIntent.getBroadcast(context, code, fireIntentOf(context, noteUUID, code), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_NO_CREATE) != null

        override fun schedule(noteUUID: String, code: Int, title: String, reminder: Reminder, sound: AlarmSound, atMillis: Long) {
            val manager = manager ?: return
            val fire = fireIntent(context, noteUUID, code, title, reminder, sound)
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
        title: String?, reminder: Reminder?, sound: AlarmSound?
    ): PendingIntent {
        val intent = fireIntentOf(context, noteUUID, code)
            .putExtra(EXTRA_NOTE, noteUUID)
            .putExtra(EXTRA_TITLE, title)
            .putExtra(EXTRA_AT, reminder?.at?.toString())
            .putExtra(EXTRA_KINDS, reminder?.kinds?.map { it.raw }?.toTypedArray())
            .putExtra(EXTRA_SOUND, sound?.raw)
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
        val notification = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle(intent.getStringExtra(EXTRA_TITLE)?.ifBlank { null } ?: "Rappel")
            .setContentText(at?.let { "Rappel de ${it.toLocalTime()}" } ?: "AlphaNote")
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        runCatching { manager.notify(noteUUID, (noteUUID + at).hashCode(), notification) }
    }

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
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == ReminderScheduler.ACTION_FIRE) ReminderScheduler.show(context, intent)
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
