package be.cobaltfilms.alphanote.meetings

import be.cobaltfilms.alphanote.ai.JEVConfig
import be.cobaltfilms.alphanote.ai.JEVTransport
import be.cobaltfilms.alphanote.ai.JevReachability
import be.cobaltfilms.alphanote.model.Note
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.time.Instant

/** Le compte rendu demandé au serveur : ce qui part, ce qui est signalé, ce qui s'écrit. Faux serveur. */
@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class MeetingReportFlowTest {
    private val config = JEVConfig("http://jev.local:8096", 1000)
    private val note = Note(id = 7, uuid = "n", content = "budget du film\n![audio](att:a.m4a)\n![transcription](att:t.transcript.json)")

    @Before fun forget() = JevReachability.forget()

    private fun transcript(vararg texts: String) = MeetingTranscript("a.m4a", Instant.EPOCH, 60.0, "fr-BE",
        texts.mapIndexed { index, text -> MeetingTranscript.Segment(index * 100.0, index * 100.0 + 9, null, text) })

    /** Répond à chaque demande par le texte suivant ; garde les requêtes. */
    private class Server(vararg answers: String) : JEVTransport {
        private val answers = ArrayDeque(answers.toList())
        val bodies = mutableListOf<JSONObject>()
        override suspend fun post(url: String, body: String, delaiMs: Int, headers: Map<String, String>): String {
            bodies += JSONObject(body)
            val choice = JSONObject().put("message", JSONObject().put("content", answers.removeFirst()))
            return JSONObject().put("model", "/models/qwen-32b.gguf").put("choices", JSONArray().put(choice)).toString()
        }
    }

    private fun result(flow: MeetingReportFlow) = (flow.preview.value!!.state as MeetingReportPreview.State.Ready).result

    @Test fun nothingLeavesBeforeTheTapAndTheReportGoesBelowTheText() = runTest {
        val flow = MeetingReportFlow()
        val server = Server("{\"resume\": \"Le budget passe à 45 euros.\", \"decisions\": [\"Budget validé\"]}")
        flow.open(note, transcript("Le budget est validé."))
        assertEquals(MeetingReportPreview.State.Asking, flow.preview.value!!.state)
        assertTrue(server.bodies.isEmpty())

        flow.send(note.content, config, server)
        val messages = server.bodies.single().getJSONArray("messages")
        assertEquals(MeetingReport.SERVER_PART_PROMPT, messages.getJSONObject(0).getString("content"))
        assertEquals("${MeetingReport.NOTES_HEADER}\nbudget du film\n\n${MeetingReport.TRANSCRIPT_HEADER}\n[0:00] Le budget est validé.",
            messages.getJSONObject(1).getString("content"))
        // « 45 » n'a pas été dit ; le « 32 » du nom du modèle n'est pas signalé.
        assertEquals(listOf("À vérifier, jamais entendu tel quel : 45."), result(flow).warnings)
        val text = result(flow).text
        assertTrue(text, text.startsWith("## Compte rendu\n*Rédigé par Serveur JEV — qwen-32b.gguf, à relire.*"))

        var written: String? = null
        assertTrue(flow.add { id, change -> assertEquals(7L, id); written = change(note); written != null })
        assertEquals("budget du film\n\n$text\n![audio](att:a.m4a)\n![transcription](att:t.transcript.json)", written)
        assertNull(flow.preview.value)
        assertEquals("un second compte rendu ne relit pas le premier", "budget du film", MeetingReportFlow.typedNotes(written!!))
    }

    @Test fun unreadPartIsSaidAndSummariesAreCondensed() = runTest {
        val long = "mot ".repeat(300).trim()
        val flow = MeetingReportFlow().apply { open(note, transcript(long, long, long)) }
        flow.send(note.content, config, Server("{\"resume\": \"Un.\"}", "pas du JSON", "{\"resume\": \"Trois.\"}", "<think>…</think>Un et trois."))
        assertEquals(listOf("Partie non lue — à partir de 1:40 : réponse du serveur illisible."), result(flow).warnings)
        assertTrue(result(flow).text.endsWith("### Résumé\nUn et trois.\n\n*Incomplet : 1 partie sur 3 n'a pas été lue.*"))
    }

    @Test fun cancelledReportIsNeitherShownNorWritten() = runTest {
        val answer = CompletableDeferred<String>()
        val flow = MeetingReportFlow().apply { open(note, transcript("Bonjour.")) }
        val job = launch { flow.send(note.content, config) { _, _, _, _ -> answer.await() } }
        runCurrent()
        job.cancel()
        flow.close()
        answer.complete("{}")
        runCurrent()
        assertNull(flow.preview.value)
        assertFalse(flow.add { _, _ -> error("rien à écrire") })
    }

    /** Note devenue une liste : rien n'est écrit, l'aperçu reste pour « Copier ». */
    @Test fun refusedNoteKeepsThePreview() = runTest {
        val flow = MeetingReportFlow().apply { open(note, transcript("Bonjour.")) }
        flow.send(note.content, config, Server("{\"resume\": \"Bref.\"}"))
        assertFalse(flow.add { _, change -> change(note.copy(content = "list\n- pain", keyword = "list")) != null })
        assertEquals(MeetingReportFlow.REFUSED, flow.preview.value!!.notice)
        assertTrue(result(flow).text.contains("Bref."))
    }
}
