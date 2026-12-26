package be.cobaltfilms.alphanote.services

import android.Manifest
import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import be.cobaltfilms.alphanote.MainActivity
import be.cobaltfilms.alphanote.R
import be.cobaltfilms.alphanote.data.NoteRepository
import be.cobaltfilms.alphanote.domain.NoteAttachments
import be.cobaltfilms.alphanote.meetings.MeetingFinisher
import be.cobaltfilms.alphanote.meetings.MeetingFolder
import be.cobaltfilms.alphanote.meetings.MeetingNotes
import be.cobaltfilms.alphanote.meetings.MeetingRules
import be.cobaltfilms.alphanote.meetings.MeetingSession
import be.cobaltfilms.alphanote.meetings.MeetingTranscript
import be.cobaltfilms.alphanote.meetings.StoredMeetingNotes
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.UUID

/**
 * La réunion en cours (0.11.0, docs/REUNIONS.md) : une seule, tenue par le
 * processus et non par un écran. [MeetingService] la garde en vie écran
 * éteint. Le son s'écrit en PCM brut dans un dossier de travail privé ;
 * [MeetingFinisher] le joint à la note à la fin, ou au lancement suivant.
 *
 * Toutes les méthodes s'appellent depuis le fil principal.
 */
@SuppressLint("StaticFieldLeak") // contexte de l'application
object MeetingRecorder {
    private lateinit var app: Context
    private val main = Handler(Looper.getMainLooper())
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    /** Une réunion se termine à la fois. */
    private val finishing = Mutex()

    private var capture: AudioCapture? = null
    private var transcriber: LiveTranscriber? = null
    private var folder: MeetingFolder? = null

    /** Début de l'enregistrement, en `SystemClock.elapsedRealtime()` ; null : rien ne s'enregistre. */
    var startedAt by mutableStateOf<Long?>(null)
        private set
    /** Fin en cours : encodage, ajout à la note (réunion terminée, ou récupérée au lancement). */
    var isFinishing by mutableStateOf(false)
        private set
    /** Les derniers mots transcrits. */
    var transcript by mutableStateOf("")
        private set
    /** Pourquoi il n'y a pas (ou plus) de transcription. */
    var transcriptionIssue by mutableStateOf<String?>(null)
        private set

    val isRecording: Boolean get() = startedAt != null
    val isActive: Boolean get() = isRecording || isFinishing

    /** Note de chaque réunion pas encore ajoutée, par dossier de travail : le nettoyage des notes vides les garde. */
    private val awaited = mutableMapOf<File, String>()

    /** L'app ouverte, qui connaît la frappe en cours ; null : la base seule. */
    var screen: MeetingNotes? = null
    /** Ce que l'app doit dire, gardé jusqu'à ce qu'elle soit là pour le montrer. */
    val messages = Channel<String>(Channel.UNLIMITED)

    private val root: File get() = File(app.noBackupFilesDir, "meetings")

    fun attach(context: Context) {
        app = context.applicationContext
        MeetingFolder.all(root).forEach { awaited[it.directory] = it.read()?.noteUuid.orEmpty() }
    }

    fun isRecording(noteUuid: String): Boolean = noteUuid in awaited.values

    /** Démarre dans cette note (autorisation micro déjà accordée, app à l'écran). Rend pourquoi rien n'a démarré, ou null. */
    fun start(noteUuid: String): String? {
        if (isFinishing) return "La réunion précédente se termine : réessaie dans un instant."
        if (isRecording) return "Une réunion est déjà en cours."
        if (ContextCompat.checkSelfPermission(app, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            return "Micro non autorisé. Autorise AlphaNote dans les réglages de l'appareil."
        }
        if (NoteAttachments.directory(NoteAttachments.root(app), noteUuid) == null) return "Enregistrement impossible : identifiant de note invalide."
        val folder = MeetingFolder(File(root, UUID.randomUUID().toString().lowercase()))
        val capture = try {
            AudioCapture.start({ rate ->
                folder.create(MeetingSession(noteUuid, sampleRate = rate))
                RawWriter(folder.pcm)
            }) { main.post { stop(interrupted = true) } }
        } catch (failure: IOException) {
            folder.delete()
            return failure.message ?: "Impossible de démarrer le microphone."
        }
        this.folder = folder
        this.capture = capture
        awaited[folder.directory] = noteUuid
        // Une suppression reçue par la synchro attend la fin : la note peut revivre, avec ses autres fichiers.
        NoteAttachments.Recordings.begin(noteUuid)
        transcript = ""
        transcriptionIssue = null
        startedAt = SystemClock.elapsedRealtime()
        transcriber = LiveTranscriber(
            app, capture.sampleRate,
            onText = { transcript = it },
            onIssue = { transcriptionIssue = it },
            attach = { capture.sink = it },
            position = { capture.recordedSeconds },
            onPiece = { text, start, end -> folder.append(MeetingTranscript.Segment(start, end, null, text)) }
        ).also { it.start() }
        try {
            ContextCompat.startForegroundService(app, Intent(app, MeetingService::class.java))
        } catch (_: Exception) {
            cancel()
            return "Android refuse l'enregistrement en arrière-plan : la réunion n'a pas démarré."
        }
        return null
    }

    /** Termine : l'audio et la transcription rejoignent la note où la réunion a commencé. */
    fun stop(interrupted: Boolean = false) {
        val capture = capture ?: return
        val folder = folder ?: return
        val transcriber = transcriber
        this.capture = null
        this.transcriber = null
        startedAt = null
        isFinishing = true
        MeetingService.refresh()
        scope.launch {
            withContext(Dispatchers.IO) { capture.finish() }
            transcriber?.finish()
            finish(folder, interrupted = interrupted, recovered = false)
            this@MeetingRecorder.folder = null
            isFinishing = false
            MeetingService.refresh()
        }
    }

    /** Abandonne (note supprimée ici) : rien n'est gardé. */
    fun cancel() {
        val capture = capture ?: return
        val folder = folder ?: return
        transcriber?.cancel()
        this.capture = null
        this.transcriber = null
        this.folder = null
        startedAt = null
        MeetingService.refresh()
        val note = awaited.remove(folder.directory)
        scope.launch {
            // Le fil de capture d'abord : il écrit encore dans le dossier.
            withContext(Dispatchers.IO) { capture.finish(); folder.delete() }
            note?.let { release(it) }
        }
    }

    /** Au lancement : les réunions qu'un arrêt de l'app a laissées dans leur dossier de travail. */
    fun recover() {
        if (isActive || awaited.isEmpty()) return
        isFinishing = true
        scope.launch {
            withContext(Dispatchers.IO) { MeetingFolder.all(root) }.forEach { finish(it, interrupted = false, recovered = true) }
            isFinishing = false
        }
    }

    private suspend fun finish(folder: MeetingFolder, interrupted: Boolean, recovered: Boolean) = finishing.withLock {
        val message = try {
            MeetingFinisher(NoteAttachments.root(app), DeviceIdentity.currentDeviceId(app), ::encode)
                .finish(folder, screen ?: StoredMeetingNotes(NoteRepository(app)), transcriptionIssue, interrupted, recovered)
        } catch (_: Exception) {
            // Base ou disque en échec : le dossier de travail est toujours là.
            MeetingRules.KEPT
        }
        message?.let { messages.trySend(it) }
        if (!folder.directory.exists()) awaited.remove(folder.directory)?.let { if (!recovered) release(it) }
    }

    /** Une suppression reçue pendant la réunion est faite si la note est toujours supprimée. */
    private suspend fun release(noteUuid: String) {
        withContext(Dispatchers.IO) {
            NoteAttachments.Recordings.finish(noteUuid) { NoteRepository(app).getNoteByUuid(noteUuid)?.isDeleted ?: true }
        }
    }

    /** PCM 16 bits mono → m4a (AAC, 32 kbit/s). Bloquant. */
    internal fun encode(pcm: File, sampleRate: Int, target: File): Boolean {
        val writer = try { AacFileWriter(target, sampleRate, bitRate = 32_000) } catch (_: Exception) { return false }
        val written = runCatching {
            pcm.inputStream().use { input ->
                val buffer = ByteArray(16_000)
                // Coupé net, le fichier peut finir au milieu d'un échantillon : l'octet seul est laissé.
                var left = pcm.length() / 2 * 2
                while (left > 0) {
                    val size = minOf(left, buffer.size.toLong()).toInt()
                    var read = 0
                    while (read < size) {
                        val count = input.read(buffer, read, size - read)
                        if (count < 0) throw IOException("Fichier audio plus court qu'annoncé.")
                        read += count
                    }
                    writer.write(buffer, size)
                    left -= size
                }
            }
        }.isSuccess
        return writer.finish() && written
    }

    /** Du PCM brut, écrit au fil de l'eau : un arrêt de l'app n'en perd rien. */
    private class RawWriter(file: File) : PcmWriter {
        private val output = FileOutputStream(file)
        override fun write(pcm: ByteArray, length: Int) = output.write(pcm, 0, length)
        override fun finish(): Boolean = runCatching { output.fd.sync(); output.close() }.isSuccess
    }
}

/** Garde la réunion en vie écran éteint ou app quittée : notification permanente, avec « Terminer ». */
class MeetingService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            MeetingRecorder.stop()
        } else {
            instance = this
            try {
                ServiceCompat.startForeground(this, NOTIFICATION_ID, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            } catch (_: Exception) {
                // Sans ce service, Android couperait le micro dès que l'app quitte l'écran.
                MeetingRecorder.messages.trySend("Android refuse l'enregistrement en arrière-plan : la réunion s'est arrêtée.")
                MeetingRecorder.stop()
            }
            // L'encodage de fin doit aussi avancer écran éteint. Relâché par onDestroy.
            if (wakeLock == null) {
                @SuppressLint("WakelockTimeout")
                wakeLock = getSystemService(PowerManager::class.java)?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "alphanote:meeting")?.apply { acquire() }
            }
        }
        if (!MeetingRecorder.isActive) stopSelf()
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        wakeLock?.release()
        wakeLock = null
        super.onDestroy()
    }

    private fun notification(): android.app.Notification {
        getSystemService(NotificationManager::class.java)
            ?.createNotificationChannel(NotificationChannel(CHANNEL, "Réunion en cours", NotificationManager.IMPORTANCE_LOW))
        val immutable = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        val builder = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentIntent(PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), immutable))
            .setOngoing(true)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
        val startedAt = MeetingRecorder.startedAt
            ?: return builder.setContentTitle("Réunion terminée").setContentText("L'audio se prépare…").build()
        return builder.setContentTitle("Réunion en cours").setContentText("AlphaNote enregistre le micro.")
            .setUsesChronometer(true).setWhen(System.currentTimeMillis() - (SystemClock.elapsedRealtime() - startedAt))
            .addAction(0, "Terminer", PendingIntent.getService(this, 1, Intent(this, MeetingService::class.java).setAction(ACTION_STOP), immutable))
            .build()
    }

    companion object {
        private const val ACTION_STOP = "be.cobaltfilms.alphanote.MEETING_STOP"
        private const val CHANNEL = "meeting"
        private const val NOTIFICATION_ID = 4301
        /** Le service au premier plan ; null avant son démarrage (il lit alors l'état lui-même). */
        @SuppressLint("StaticFieldLeak") private var instance: MeetingService? = null

        /** La réunion a changé d'état : notification à jour, ou fin du service. */
        internal fun refresh() {
            val service = instance ?: return
            if (!MeetingRecorder.isActive) { service.stopSelf(); return }
            runCatching { service.getSystemService(NotificationManager::class.java)?.notify(NOTIFICATION_ID, service.notification()) }
        }
    }
}
