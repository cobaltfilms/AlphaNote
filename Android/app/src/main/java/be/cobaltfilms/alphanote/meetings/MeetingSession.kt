package be.cobaltfilms.alphanote.meetings

import be.cobaltfilms.alphanote.data.NoteRepository
import be.cobaltfilms.alphanote.domain.NoteAttachments
import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.services.VoiceNoteRules
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/** Ce qu'il faut savoir pour finir une réunion, même après un arrêt de l'app. Les noms des fichiers joints sont fixés dès le départ : finir deux fois n'ajoute rien deux fois. */
data class MeetingSession(
    val noteUuid: String,
    val audioName: String = NoteAttachments.newAudioName(),
    val transcriptName: String = NoteAttachments.newTranscriptName(),
    val startedAt: Instant = Instant.now(),
    val sampleRate: Int = 16_000,
    val locale: String = Locale.getDefault().toLanguageTag()
)

/**
 * Dossier de travail d'une réunion (`noBackupFilesDir/meetings/<uuid>/`) : le
 * son en PCM brut (16 bits, mono, petit-boutiste, sans en-tête), lisible même
 * coupé net, `session.json`, et les passages transcrits, une ligne chacun.
 */
class MeetingFolder(val directory: File) {
    val pcm = File(directory, "audio.pcm")
    /** Le m4a, tant qu'il n'a pas rejoint la note. */
    val encoded = File(directory, "audio.m4a")
    private val sessionFile = File(directory, "session.json")
    private val segmentsFile = File(directory, "segments.jsonl")

    /** @throws java.io.IOException disque plein : l'enregistrement ne démarre pas. */
    fun create(session: MeetingSession) {
        directory.mkdirs()
        val json = JSONObject()
            .put("note", session.noteUuid).put("audio", session.audioName).put("transcript", session.transcriptName)
            .put("startedAt", session.startedAt.toEpochMilli()).put("sampleRate", session.sampleRate).put("locale", session.locale)
        FileOutputStream(sessionFile).use { it.write(json.toString().toByteArray()); it.fd.sync() }
    }

    /** Null : absent ou illisible. */
    fun read(): MeetingSession? = runCatching {
        val json = JSONObject(sessionFile.readText())
        MeetingSession(json.getString("note"), json.getString("audio"), json.getString("transcript"),
            Instant.ofEpochMilli(json.getLong("startedAt")), json.getInt("sampleRate"), json.getString("locale"))
    }.getOrNull()

    /** Écrit tout de suite : un arrêt de l'app ne perd que la phrase en cours. */
    fun append(segment: MeetingTranscript.Segment) {
        runCatching { segmentsFile.appendText(MeetingTranscript.encode(segment).toString() + "\n") }
    }

    /** Une ligne coupée par l'arrêt de l'app est passée. */
    fun segments(): List<MeetingTranscript.Segment> = runCatching { segmentsFile.readLines() }.getOrDefault(emptyList())
        .mapNotNull { line -> runCatching { MeetingTranscript.decodeSegment(Json.parseToJsonElement(line) as JsonObject) }.getOrNull() }

    fun seconds(sampleRate: Int): Double = (pcm.length() / 2).toDouble() / sampleRate

    fun delete() { directory.deleteRecursively() }

    companion object {
        fun all(root: File): List<MeetingFolder> = root.listFiles { file -> file.isDirectory }.orEmpty().sorted().map(::MeetingFolder)
    }
}

/** Règles d'une réunion, sans Android (testées sur la JVM). */
object MeetingRules {
    enum class Outcome {
        /** Ajoutée à sa note. */
        ADDED,
        /** Sa note avait été supprimée sur un autre appareil : elle revit avec elle. */
        REVIVED,
        /** Sa note n'est plus du texte simple (liste, calcul…) : la réunion a sa propre note. */
        NEW_NOTE,
        /** Sa note a été supprimée ici : l'enregistrement n'est pas gardé. */
        NOTE_DELETED,
        /** Sa note est passée au coffre : l'audio n'y serait pas chiffré, il n'est pas gardé. */
        VAULT
    }

    const val TOO_SHORT = "Enregistrement trop court : rien n'a été gardé."
    const val KEPT = "La réunion n'a pas pu être ajoutée à la note : l'enregistrement est gardé sur ce téléphone, AlphaNote réessaie au prochain lancement."

    private fun isPlain(note: Note): Boolean = !note.isVault && note.keyword.isEmpty()

    /** Pourquoi une réunion ne peut pas s'enregistrer dans cette note, ou null. */
    fun refusal(note: Note, vault: Boolean): String? = when {
        vault || note.isVault -> "Pas de réunion dans une note sécurisée : l'audio ne serait pas chiffré."
        !isPlain(note) -> "Une réunion s'enregistre dans une note de texte, pas dans une liste, un calcul, du code ou un minuteur."
        else -> null
    }

    /** Mêmes règles que les notes vocales ([VoiceNoteRules.outcome]) ; l'audio, hors du dossier de la note, est toujours là. */
    fun outcome(row: Note?, waitingVault: Boolean, deviceId: String): Outcome =
        when (VoiceNoteRules.outcome(row, waitingVault, deviceId)) {
            VoiceNoteRules.Outcome.NOTE_DELETED -> Outcome.NOTE_DELETED
            VoiceNoteRules.Outcome.VAULT -> Outcome.VAULT
            VoiceNoteRules.Outcome.ADDED -> if (isPlain(checkNotNull(row))) Outcome.ADDED else Outcome.NEW_NOTE
            VoiceNoteRules.Outcome.REVIVED, VoiceNoteRules.Outcome.REVIVED_AUDIO_LOST ->
                if (isPlain(checkNotNull(row))) Outcome.REVIVED else Outcome.NEW_NOTE
        }

    /** « Réunion du 26 décembre 2026, 14:05 ». */
    fun title(startedAt: Instant, zone: ZoneId = ZoneId.systemDefault()): String =
        "Réunion du " + DateTimeFormatter.ofPattern("d MMMM yyyy, HH:mm", Locale.FRENCH).format(startedAt.atZone(zone))

    /**
     * La note avec ses pièces jointes de réunion, en fin de note ; le texte tapé
     * ne change pas. Vide et sans titre, elle reçoit [title]. Null : ce n'est
     * plus une note de texte simple.
     */
    fun added(note: Note, names: List<String>, title: String): Note? {
        if (!isPlain(note)) return null
        val empty = note.title.isBlank() && NoteAttachments.visibleText(note.content).isBlank()
        return note.copy(
            content = names.fold(note.content, NoteAttachments::addingImage),
            title = if (empty) title else note.title, isDeleted = false, deletedAt = null
        )
    }

    /** Le message de fin : ce qui a été gardé, et pourquoi le texte manque. */
    fun message(outcome: Outcome, transcribed: Boolean, issue: String?, interrupted: Boolean, recovered: Boolean): String {
        val prefix = when {
            recovered -> "Une réunion interrompue a été récupérée. "
            interrupted -> "Le micro s'est interrompu. "
            else -> ""
        }
        val stopped = issue != null && issue != VoiceNoteRules.SILENCE
        val text = when {
            transcribed && recovered -> "avec sa transcription jusqu'à l'arrêt de l'app."
            transcribed && stopped -> "avec une transcription incomplète : elle s'est arrêtée en cours de route."
            transcribed -> "avec sa transcription."
            recovered -> "sans transcription : rien n'avait été transcrit avant l'arrêt de l'app."
            stopped -> "sans texte : transcription indisponible sur cet appareil."
            else -> "sans transcription (aucune parole reconnue)."
        }
        return prefix + when (outcome) {
            Outcome.ADDED -> "Réunion ajoutée à la note, $text"
            Outcome.REVIVED -> "La note avait été supprimée sur un autre appareil : elle revit avec la réunion, $text"
            Outcome.NEW_NOTE -> "La réunion est dans une nouvelle note, $text"
            Outcome.NOTE_DELETED -> "La note a été supprimée : l'enregistrement de la réunion n'a pas été gardé."
            Outcome.VAULT -> "La note est passée au coffre : l'enregistrement de la réunion, qui n'y serait pas chiffré, n'a pas été gardé."
        }
    }
}

/** Les notes vues par une réunion qui se termine : par l'écran ouvert (une frappe en cours n'est pas perdue), sinon par la base. */
interface MeetingNotes {
    /** La note telle qu'enregistrée ; null : effacée. */
    suspend fun row(uuid: String): Note?
    fun isWaitingForVault(note: Note): Boolean
    /** Écrit ce que [change] rend de la note telle qu'elle est maintenant (null : rien). */
    suspend fun write(uuid: String, change: (Note) -> Note?)
    suspend fun create(uuid: String, title: String, content: String)
}

/** Aucun écran ouvert : la base seule. */
class StoredMeetingNotes(private val repository: NoteRepository) : MeetingNotes {
    override suspend fun row(uuid: String): Note? = repository.getNoteByUuid(uuid)
    override fun isWaitingForVault(note: Note): Boolean = false
    override suspend fun write(uuid: String, change: (Note) -> Note?) {
        repository.getNoteByUuid(uuid)?.let(change)?.let { repository.updateNote(it) }
    }
    override suspend fun create(uuid: String, title: String, content: String) {
        repository.createNote(content = content, title = title, uuid = uuid)
    }
}

/**
 * Finit une réunion, juste après l'arrêt ou au lancement suivant (app arrêtée
 * entre-temps) : encode le son, joint l'audio et la transcription à la note,
 * vérifie qu'elle les a, et seulement alors efface le dossier de travail.
 *
 * @param attachments dossier des pièces jointes
 * @param encode PCM, taux, m4a à écrire ; faux : rien d'utilisable n'est écrit
 */
class MeetingFinisher(
    private val attachments: File, private val deviceId: String, private val encode: (File, Int, File) -> Boolean
) {
    /** Le message à montrer ; null : rien à dire (dossier vide, ou réunion déjà ajoutée). */
    suspend fun finish(folder: MeetingFolder, notes: MeetingNotes, issue: String? = null, interrupted: Boolean = false, recovered: Boolean = false): String? {
        val known = withContext(Dispatchers.IO) { folder.read() }
        // session.json illisible : le son est gardé quand même, dans sa propre note.
        val session = known ?: MeetingSession(noteUuid = "", startedAt = Instant.ofEpochMilli(folder.pcm.lastModified()))
        if (folder.seconds(session.sampleRate) < MIN_SECONDS) {
            withContext(Dispatchers.IO) { folder.delete() }
            return if (recovered) null else MeetingRules.TOO_SHORT
        }
        val ownNote = folder.directory.name
        if (holds(notes.row(session.noteUuid), session) || holds(notes.row(ownNote), session)) {
            withContext(Dispatchers.IO) { folder.delete() }
            return null
        }
        if (!withContext(Dispatchers.IO) { encode(folder.pcm, session.sampleRate, folder.encoded) }) return MeetingRules.KEPT

        // Lue après l'encodage, qui prend du temps : la note a pu changer.
        val row = notes.row(session.noteUuid)
        val outcome = if (known == null) MeetingRules.Outcome.NEW_NOTE
            else MeetingRules.outcome(row, row != null && notes.isWaitingForVault(row), deviceId)
        val segments = withContext(Dispatchers.IO) { folder.segments() }
        val message = MeetingRules.message(outcome, segments.isNotEmpty(), issue, interrupted, recovered)
        if (outcome != MeetingRules.Outcome.NOTE_DELETED && outcome != MeetingRules.Outcome.VAULT) {
            val uuid = if (outcome == MeetingRules.Outcome.NEW_NOTE) ownNote else session.noteUuid
            if (!withContext(Dispatchers.IO) { runCatching { place(folder, session, segments, uuid) }.getOrDefault(false) }) return MeetingRules.KEPT
            val names = listOfNotNull(session.audioName, session.transcriptName.takeIf { segments.isNotEmpty() })
            val title = MeetingRules.title(session.startedAt)
            if (outcome == MeetingRules.Outcome.NEW_NOTE) notes.create(uuid, title, names.fold("", NoteAttachments::addingImage))
            else notes.write(uuid) { MeetingRules.added(it, names, title) }
            // Rien n'est effacé avant d'avoir relu la note avec son audio.
            if (!holds(notes.row(uuid), session)) return MeetingRules.KEPT
        }
        withContext(Dispatchers.IO) { folder.delete() }
        return message
    }

    private fun holds(note: Note?, session: MeetingSession): Boolean =
        note != null && !note.isDeleted && session.audioName in NoteAttachments.audioNames(note.content)

    private fun place(folder: MeetingFolder, session: MeetingSession, segments: List<MeetingTranscript.Segment>, noteUuid: String): Boolean {
        val audio = NoteAttachments.fileIn(attachments, noteUuid, session.audioName) ?: return false
        val transcript = NoteAttachments.fileIn(attachments, noteUuid, session.transcriptName) ?: return false
        audio.parentFile?.mkdirs()
        if (segments.isNotEmpty()) {
            transcript.writeText(MeetingTranscript(session.audioName, session.startedAt, folder.seconds(session.sampleRate), session.locale, segments).encoded())
        }
        return folder.encoded.renameTo(audio)
    }

    private companion object {
        /** En dessous, c'est un appui par erreur (comme une note vocale). */
        const val MIN_SECONDS = 0.7
    }
}
