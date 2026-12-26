package be.cobaltfilms.alphanote.meetings

import be.cobaltfilms.alphanote.data.MemoryNoteDao
import be.cobaltfilms.alphanote.data.NoteRepository
import be.cobaltfilms.alphanote.domain.NoteAttachments
import be.cobaltfilms.alphanote.meetings.MeetingRules.Outcome
import be.cobaltfilms.alphanote.model.Note
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.time.Instant
import java.time.ZoneOffset

/** Une réunion n'est jamais perdue : fin normale, reprise après un arrêt de l'app, note changée entre-temps. */
class MeetingFinisherTest {
    @get:Rule val temporary = TemporaryFolder()

    private val dao = MemoryNoteDao()
    private val repository = NoteRepository(dao, deviceIdProvider = { "phone" }, journalPurger = {})
    private val attachments by lazy { temporary.newFolder("attachments") }
    private val started = Instant.parse("2026-12-26T13:05:00Z")

    private fun finisher(encodes: Boolean = true) = MeetingFinisher(attachments, "phone") { pcm, _, target ->
        if (encodes) target.writeText("m4a ${pcm.length()}")
        encodes
    }

    /** Dossier laissé par un arrêt net : un octet de trop, une ligne de transcription coupée. */
    private fun folder(note: String, seconds: Int = 3): MeetingFolder {
        val folder = MeetingFolder(File(temporary.root, "meetings/work-$note"))
        folder.create(MeetingSession(note, "a.m4a", "t.transcript.json", started, 16_000, "fr-BE"))
        folder.pcm.writeBytes(ByteArray(seconds * 32_000 + 1))
        folder.append(MeetingTranscript.Segment(0.5, 2.0, null, "Bonjour à tous."))
        File(folder.directory, "segments.jsonl").appendText("{\"end\":3,\"sta")
        return folder
    }

    @Test fun recoveredMeetingJoinsItsNoteThenLeaves() = runTest {
        val note = repository.createNote("Budget ?  \n- Zoé\n![image](att:photo.jpg)")
        val folder = folder(note.uuid)
        val message = finisher().finish(folder, StoredMeetingNotes(repository), recovered = true)

        val saved = dao.getById(note.id)!!
        assertEquals("le texte tapé ne change pas",
            "Budget ?  \n- Zoé\n![image](att:photo.jpg)\n![audio](att:a.m4a)\n![transcription](att:t.transcript.json)", saved.content)
        assertEquals("", saved.title)
        assertEquals("m4a 96001", NoteAttachments.fileIn(attachments, note.uuid, "a.m4a")!!.readText())
        val transcript = MeetingTranscript.load(attachments, note.uuid, "t.transcript.json")!!
        assertEquals("[0:00] Bonjour à tous.", transcript.plainText)
        assertEquals("a.m4a", transcript.audio)
        assertEquals(3.0, transcript.duration, 0.001)
        assertEquals("Une réunion interrompue a été récupérée. Réunion ajoutée à la note, avec sa transcription jusqu'à l'arrêt de l'app.", message)
        assertFalse(folder.directory.exists())
    }

    /** Arrêt de l'app entre l'ajout à la note et l'effacement du dossier : rien n'est ajouté deux fois. */
    @Test fun finishingTwiceAddsNothing() = runTest {
        val note = repository.createNote("Texte")
        finisher().finish(folder(note.uuid), StoredMeetingNotes(repository))
        val content = dao.getById(note.id)!!.content
        val again = folder(note.uuid)
        assertNull(finisher().finish(again, StoredMeetingNotes(repository), recovered = true))
        assertEquals(content, dao.getById(note.id)!!.content)
        assertFalse(again.directory.exists())
    }

    @Test fun recordingStaysWhenItCannotBeSaved() = runTest {
        val note = repository.createNote("Texte")
        val folder = folder(note.uuid)
        assertEquals(MeetingRules.KEPT, finisher(encodes = false).finish(folder, StoredMeetingNotes(repository)))
        assertTrue(folder.pcm.exists())
        // La note refuse l'écriture (elle vient de changer) : pareil.
        val refusing = object : MeetingNotes by StoredMeetingNotes(repository) {
            override suspend fun write(uuid: String, change: (Note) -> Note?) {}
        }
        assertEquals(MeetingRules.KEPT, finisher().finish(folder, refusing))
        assertTrue(folder.pcm.exists())
        assertEquals("Texte", dao.getById(note.id)!!.content)
    }

    @Test fun meetingGetsItsOwnNoteWhenItsNoteBecameAList() = runTest {
        val list = repository.createNote("list\n- pain")
        val folder = folder(list.uuid)
        finisher().finish(folder, StoredMeetingNotes(repository))
        assertEquals("list\n- pain", dao.getById(list.id)!!.content)
        val own = dao.getByUuid(folder.directory.name)!!
        assertEquals(MeetingRules.title(started), own.title)
        assertEquals(listOf("a.m4a"), NoteAttachments.audioNames(own.content))
        assertNotNull(MeetingTranscript.load(attachments, own.uuid, "t.transcript.json"))
        // session.json illisible : le son est gardé aussi.
        val broken = folder("perdu")
        File(broken.directory, "session.json").writeText("")
        finisher().finish(broken, StoredMeetingNotes(repository), recovered = true)
        assertEquals(1, NoteAttachments.audioNames(dao.getByUuid(broken.directory.name)!!.content).size)
    }

    @Test fun outcomeFollowsVoiceNoteRules() {
        val note = Note(content = "Réunion", lastModifiedByDeviceId = "phone")
        val deletedOnTheMac = note.copy(isDeleted = true, deletedAt = 1L, lastModifiedByDeviceId = "mac")
        fun outcome(row: Note?, waiting: Boolean = false) = MeetingRules.outcome(row, waiting, "phone")
        assertEquals(Outcome.ADDED, outcome(note))
        assertEquals(Outcome.NOTE_DELETED, outcome(null))
        assertEquals(Outcome.NOTE_DELETED, outcome(note.copy(isDeleted = true)))
        assertEquals(Outcome.REVIVED, outcome(deletedOnTheMac))
        assertEquals(Outcome.VAULT, outcome(note.copy(content = "vault\nsecret", keyword = "vault")))
        assertEquals(Outcome.VAULT, outcome(note, waiting = true))
        for (keyword in listOf("list", "math", "code", "timer")) {
            assertEquals(Outcome.NEW_NOTE, outcome(note.copy(keyword = keyword)))
            assertNotNull(MeetingRules.refusal(note.copy(keyword = keyword), vault = false))
        }
        assertNotNull(MeetingRules.refusal(note, vault = true))
        assertNull(MeetingRules.refusal(note, vault = false))
        assertFalse(MeetingRules.added(deletedOnTheMac, listOf("a.m4a"), "T")!!.isDeleted)
    }

    @Test fun emptyUntitledNoteGetsATitle() {
        val title = MeetingRules.title(started, ZoneOffset.ofHours(1))
        assertEquals("Réunion du 26 décembre 2026, 14:05", title)
        assertEquals(title, MeetingRules.added(Note(content = " \n"), listOf("a.m4a"), title)!!.title)
        assertEquals("Mon titre", MeetingRules.added(Note(title = "Mon titre"), listOf("a.m4a"), title)!!.title)
        assertEquals("", MeetingRules.added(Note(content = "Déjà du texte"), listOf("a.m4a"), title)!!.title)
    }
}
