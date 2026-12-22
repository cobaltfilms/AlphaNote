package be.cobaltfilms.alphanote.ai

import be.cobaltfilms.alphanote.model.Note
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.net.ConnectException
import java.net.SocketTimeoutException

/**
 * Rédaction à la demande (décision 11) : la règle, les consignes, le découpage
 * de la note, l'aperçu puis l'écriture annulable. Faux transport, notes en
 * mémoire : aucun serveur. Mêmes cas que WritingFeatureTests.swift ; les
 * transformations de texte sont dans docs/vectors/writing-v1.json, lues ici
 * comme sur Mac et iPhone.
 */
class WritingFeatureTest {
    private val config = JEVConfig("http://jev.local:8096", 1000)

    /** Répond comme un serveur JEV, avec [answer] ; garde les requêtes. */
    private class Server(val answer: Any?, val finishReason: String? = null) : JEVTransport {
        val bodies = mutableListOf<JSONObject>()
        override suspend fun post(url: String, body: String, delaiMs: Int, headers: Map<String, String>): String {
            bodies += JSONObject(body)
            val choice = JSONObject().put("message", JSONObject().put("content", answer ?: JSONObject.NULL))
            finishReason?.let { choice.put("finish_reason", it) }
            return JSONObject().put("model", "/models/qwen.gguf").put("choices", JSONArray().put(choice)).toString()
        }
    }

    private class Memory : BarNotes {
        val notes = linkedMapOf<Long, Note>()
        var writes = 0
        private var nextId = 1L
        fun add(content: String): Note =
            Note(id = nextId++, uuid = "uuid-$nextId", content = content, keyword = Note(content = content).detectKeyword()).also { notes[it.id] = it }
        override suspend fun all(): List<Note> = notes.values.toList()
        override suspend fun update(note: Note, content: String): Note {
            writes++
            return note.copy(content = content, keyword = Note(content = content).detectKeyword()).also { notes[it.id] = it }
        }
        override suspend fun create(content: String): Note = add(content)
        override suspend fun delete(note: Note) { notes.remove(note.id) }
        override fun isWaitingForVault(id: Long): Boolean = false
        override fun discardTimer(uuid: String) {}
        override fun reopen(id: Long) {}
    }

    @Before fun forget() = JevReachability.forget()
    @After fun forgetAgain() = JevReachability.forget()

    // ---- Vecteurs partagés (docs/vectors/writing-v1.json) ----

    private fun vectors(): JSONObject {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/writing-v1.json")
            if (file.isFile) return JSONObject(file.readText())
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/writing-v1.json introuvable")
    }

    private fun actionKey(action: WritingRequest.Action?): String? = when (action) {
        null -> null
        is WritingRequest.Action.Translate -> "translate:${action.language}"
        is WritingRequest.Action.Summarize -> action.points?.let { "summarize:$it" } ?: "summarize"
        is WritingRequest.Action.Rewrite -> "rewrite:" + action.style.name.lowercase()
        WritingRequest.Action.Correct -> "correct"
    }

    private fun action(key: String): WritingRequest.Action {
        val (name, value) = key.split(":").let { it[0] to it.getOrNull(1) }
        return when (name) {
            "translate" -> WritingRequest.Action.Translate(value!!)
            "summarize" -> WritingRequest.Action.Summarize(value?.toInt())
            "rewrite" -> WritingRequest.Action.Rewrite(WritingRequest.Style.valueOf(value!!.uppercase()))
            else -> WritingRequest.Action.Correct
        }
    }

    private fun JSONObject.nullableString(key: String): String? = if (isNull(key)) null else getString(key)

    @Test fun sharedVectors() {
        val root = vectors()
        val failures = mutableListOf<String>()

        val templates = root.getJSONObject("templates")
        assertEquals(templates.getString("translate"), WritingRequest.TRANSLATE_PROMPT)
        assertEquals(templates.getString("summarize"), WritingRequest.SUMMARIZE_PROMPT)
        assertEquals(templates.getString("rewrite"), WritingRequest.REWRITE_PROMPT)
        assertEquals(templates.getString("correct"), WritingRequest.CORRECT_PROMPT)
        assertEquals(templates.getString("summaryPointsForm"), WritingRequest.SUMMARY_POINTS_FORM)
        assertEquals(templates.getString("summaryFreeForm"), WritingRequest.SUMMARY_FREE_FORM)
        val styles = templates.getJSONObject("styles")
        for (style in WritingRequest.Style.entries) assertEquals(styles.getString(style.name.lowercase()), style.instruction)

        val prompts = root.getJSONObject("prompts")
        for (key in prompts.keys()) {
            val request = WritingRequest(action(key))
            if (request.instructions != prompts.getString(key)) failures += "prompt $key"
            if (WritingRequest.shownPrompt(request.action) != prompts.getString(key)) failures += "consigne montrée $key"
        }

        val parse = root.getJSONArray("parse")
        for (i in 0 until parse.length()) {
            val item = parse.getJSONObject(i)
            val question = item.getString("question")
            val got = actionKey(WritingRequest.parse(question)?.action)
            if (got != item.nullableString("action")) failures += "parse « $question » : attendu ${item.nullableString("action")}, obtenu $got"
        }

        val sent = root.getJSONArray("sent")
        for (i in 0 until sent.length()) {
            val item = sent.getJSONObject(i)
            val content = item.getString("content")
            val got = WritingFeature.parts(content, Note(content = content).detectKeyword()).text
            if (got != item.getString("sent")) failures += "sent « $content » : obtenu « $got »"
        }

        val results = root.getJSONArray("results")
        for (i in 0 until results.length()) {
            val item = results.getJSONObject(i)
            val got = (WritingFeature.shown(item.getString("raw"), item.getString("input")) as? JEVOutcome.Ok)?.value
            if (got != item.nullableString("shown")) failures += "results « ${item.getString("raw")} » : obtenu « $got »"
        }

        val replace = root.getJSONArray("replace")
        for (i in 0 until replace.length()) {
            val item = replace.getJSONObject(i)
            val content = item.getString("content")
            val got = WritingFeature.replaced(content, Note(content = content).detectKeyword(), item.getString("shown"))
            if (got != item.getString("written")) failures += "replace « $content » : obtenu « $got »"
        }

        val insert = root.getJSONArray("insert")
        for (i in 0 until insert.length()) {
            val item = insert.getJSONObject(i)
            val got = WritingFeature.inserted(item.getString("content"), item.getString("shown"))
            if (got != item.getString("written")) failures += "insert « ${item.getString("content")} » : obtenu « $got »"
        }

        val limit = root.getJSONArray("limit")
        for (i in 0 until limit.length()) {
            val item = limit.getJSONObject(i)
            val text = item.getString("repeat").repeat(item.getInt("count"))
            val refused = WritingFeature.inputRefusal(text) != null
            if (refused != item.getBoolean("refused")) failures += "limit ${item.getString("repeat")} × ${item.getInt("count")}"
        }
        assertEquals(emptyList<String>(), failures)
    }

    // ---- Règle, consignes, messages ----

    @Test fun ambiguousBareWordsAndPill() {
        for (word in listOf("résumé", "summary", "fix", "correct", "relis", "shorten", "simplify")) {
            assertNull(word, WritingRequest.parse(word))
            assertEquals(word, "BOÎTE ?", CommandRule.pillText(CommandRule.match(word)))
        }
        assertEquals("RÉDIGER ?", CommandRule.pillText(CommandRule.match("traduis en anglais")))
        assertEquals("RÉDIGER ?", CommandRule.pillText(CommandRule.WRITING))
        assertEquals("BOÎTE ?", CommandRule.pillText(null))
        assertEquals("${CommandRule.TIMER.mode.label} ?", CommandRule.pillText(CommandRule.match("minuteur 25 min")))
    }

    @Test fun shownPromptsAreWhatIsSent() {
        assertEquals(listOf("Traduire", "Résumer", "Réécrire", "Corriger"), WritingRequest.promptsForSettings.map { it.title })
        for (question in listOf("traduis en allemand", "résume", "résumé en 3 points", "réécris plus court", "reformule", "corrige les fautes")) {
            val request = WritingRequest.parse(question)!!
            assertEquals(question, request.instructions, WritingRequest.shownPrompt(request.action))
        }
        assertEquals("8\u00A0000", WritingFeature.grouped(8_000))
        assertEquals("La note fait 8\u00A0005 caractères : la rédaction en accepte 8\u00A0000 au plus. Rien n'est envoyé.",
            WritingFeature.inputRefusal("a".repeat(8_005)))
    }

    // ---- Réponse du serveur ----

    @Test fun unusableRepliesAreNeverWritable() = runBlocking {
        val request = WritingRequest.parse("résume")!!
        val nullContent = WritingFeature.write(request, "Texte", config, Server(null))
        assertEquals(JEVOutcome.Erreur("Réponse du serveur IA illisible."), nullContent)
        assertEquals(JEVOutcome.Erreur(WritingFeature.TRUNCATED_MESSAGE),
            WritingFeature.write(request, "Texte", config, Server("Résumé coupé", finishReason = "length")))
        assertEquals(JEVOutcome.Erreur(WritingFeature.REASONING_ONLY_MESSAGE),
            WritingFeature.write(request, "Texte", config, Server("<think>je réfléchis encore")))
        assertEquals(JEVOutcome.Erreur(WritingFeature.NOTHING_USABLE_MESSAGE),
            WritingFeature.write(request, "Texte", config, Server("rappel 2027-01-01 09:00 : notification")))
        val ok = WritingFeature.write(request, "Texte", config, Server("Court.", finishReason = "stop")) as JEVOutcome.Ok
        assertEquals("Court.", ok.value.text)
        assertEquals(JEVOutcome.Erreur(WritingFeature.INVALID_URL_MESSAGE),
            WritingFeature.write(request, "Texte", JEVConfig("http://exa mple", 1000), Server("x")))
    }

    @Test fun timeoutDoesNotMarkTheServerUnreachable() = runBlocking {
        val request = WritingRequest.parse("résume")!!
        WritingFeature.write(request, "Texte", config) { _, _, _, _ -> throw SocketTimeoutException("lent") }
        assertNull(JevReachability.recentFailure(config.url, "le serveur IA"))
        WritingFeature.write(request, "Texte", config) { _, _, _, _ -> throw ConnectException("refusé") }
        assertTrue(JevReachability.recentFailure(config.url, "le serveur IA") != null)
    }

    // ---- Barre, aperçu, annulation ----

    @Test fun refusalsSendNothing() = runBlocking {
        val memory = Memory()
        val flow = WritingBarFlow(CommandBarSession(memory), memory)
        val server = Server("x")
        fun refused(start: WritingBarFlow.Start) = (start as WritingBarFlow.Start.Refused).message
        assertEquals(WritingFeature.NO_ENGINE_MESSAGE, refused(flow.start("résume", memory.add("Texte"), true, null)))
        // Rédaction désactivée : la phrase va dans la Boîte de réception (rien ne part).
        assertEquals(WritingBarFlow.Start.ToInbox, flow.start("résume", memory.add("Texte"), false, config))
        assertTrue(refused(flow.start("résume", memory.add("timer\ncountdown 5:00"), true, config)).contains("minuteur"))
        assertTrue(refused(flow.start("résume", memory.add("math\n2+2 ="), true, config)).contains("calcul"))
        assertTrue(refused(flow.start("résume", memory.add("vault\nsecret"), true, config)).contains("sécurisée"))
        assertTrue(refused(flow.start("résume", memory.add("x".repeat(8_001)), true, config)).contains("8\u00A0001"))
        assertNull(flow.preview.value)
        assertTrue(WritingFeature.write(WritingRequest.parse("résume")!!, "x".repeat(8_001), config, server) is JEVOutcome.Erreur)
        assertTrue(server.bodies.isEmpty())
    }

    @Test fun previewThenReplaceIsUndoable() = runBlocking {
        val memory = Memory()
        val session = CommandBarSession(memory)
        val flow = WritingBarFlow(session, memory)
        val note = memory.add("Bonjour tout le monde\nrappel 2026-12-24 09:00 : notification")
        val opened = flow.start("traduis en anglais", note, true, config) as WritingBarFlow.Start.Opened
        assertEquals("Bonjour tout le monde", opened.text)
        flow.generate(opened, Server("Hello everyone\nrappel 2027-01-01 09:00 : notification"))
        val ready = flow.preview.value!!.state as WritingPreview.State.Ready
        assertEquals("Serveur JEV — qwen.gguf", ready.result.engineLabel)
        // L'aperçu montre exactement ce qui sera écrit (la ligne de rappel inventée est déjà retirée).
        assertEquals("Hello everyone", ready.result.text)
        assertEquals(note.content, memory.notes[note.id]!!.content)
        assertTrue(flow.apply(WritingChoice.REPLACE, opened.preview.id)!!.wrote)
        assertEquals("Hello everyone\nrappel 2026-12-24 09:00 : notification", memory.notes[note.id]!!.content)
        assertEquals(listOf(BarToastAction.Undo(session.lastAction!!.id)), BarToastAction.forAction(session.lastAction))
        assertTrue(session.undo().first)
        assertEquals(note.content, memory.notes[note.id]!!.content)
    }

    @Test fun doubleTapWritesOnce() = runBlocking {
        val memory = Memory()
        val flow = WritingBarFlow(CommandBarSession(memory), memory)
        val note = memory.add("Texte")
        val opened = flow.start("résume", note, true, config) as WritingBarFlow.Start.Opened
        flow.generate(opened, Server("Résumé"))
        assertTrue(flow.claim(opened.preview.id))
        assertFalse("second appui", flow.claim(opened.preview.id))
        val first = async { flow.apply(WritingChoice.INSERT_BELOW, opened.preview.id) }
        val second = async { flow.apply(WritingChoice.INSERT_BELOW, opened.preview.id) }
        assertTrue(first.await()!!.wrote)
        assertNull(second.await())
        assertEquals(1, memory.writes)
        assertEquals("Texte\n\nRésumé", memory.notes[note.id]!!.content)
    }

    @Test fun replaceRefusedWhenTheNoteChangedInsertStillWorks() = runBlocking {
        val memory = Memory()
        val flow = WritingBarFlow(CommandBarSession(memory), memory)
        val note = memory.add("Texte avec des fote")
        val opened = flow.start("corrige les fautes", note, true, config) as WritingBarFlow.Start.Opened
        flow.generate(opened, Server("Texte avec des fautes"))
        memory.update(note, "Texte avec des fote\ntapé pendant l'attente")
        assertNull(flow.apply(WritingChoice.REPLACE, opened.preview.id))
        assertEquals(WritingBarFlow.CHANGED, flow.preview.value?.notice)
        assertFalse(flow.preview.value!!.applying)
        assertTrue(flow.apply(WritingChoice.INSERT_BELOW, opened.preview.id)!!.wrote)
        assertEquals("Texte avec des fote\ntapé pendant l'attente\n\nTexte avec des fautes", memory.notes[note.id]!!.content)
    }

    @Test fun insertRefusedWhenTheNoteBecameATimer() = runBlocking {
        val memory = Memory()
        val flow = WritingBarFlow(CommandBarSession(memory), memory)
        val note = memory.add("Texte")
        val opened = flow.start("résume", note, true, config) as WritingBarFlow.Start.Opened
        flow.generate(opened, Server("Résumé"))
        memory.update(note, "timer\ncountdown 5:00")
        val writes = memory.writes
        assertNull(flow.apply(WritingChoice.INSERT_BELOW, opened.preview.id))
        assertTrue(flow.preview.value!!.notice!!.contains("minuteur"))
        assertEquals(writes, memory.writes)
        assertEquals("timer\ncountdown 5:00", memory.notes[note.id]!!.content)
    }

    /** Comme NoteViewModel : la rédaction tourne dans un job ; Annuler l'arrête, sa réponse n'est jamais montrée ni écrite. */
    @Test fun cancellingTheWritingJobWritesNothing() = runBlocking {
        val memory = Memory()
        val flow = WritingBarFlow(CommandBarSession(memory), memory)
        val note = memory.add("Un texte")
        val reached = CompletableDeferred<Unit>()
        var finished = false
        val slow = JEVTransport { _, _, _, _ ->
            reached.complete(Unit)
            delay(60_000)
            finished = true
            JSONObject().put("choices", JSONArray().put(JSONObject().put("message", JSONObject().put("content", "tard")))).toString()
        }
        val opened = flow.start("résume", note, true, config) as WritingBarFlow.Start.Opened
        val job = launch { flow.generate(opened, slow) }
        reached.await()
        job.cancel()
        flow.cancel(opened.preview.id)
        job.join()
        yield()
        assertTrue(job.isCancelled)
        assertFalse(finished)
        assertNull(flow.preview.value)
        assertNull(flow.apply(WritingChoice.REPLACE, opened.preview.id))
        assertEquals("Un texte", memory.notes[note.id]!!.content)
        assertEquals(0, memory.writes)
    }

    @Test fun lateOrReplacedRepliesAreDropped() = runBlocking {
        val memory = Memory()
        val flow = WritingBarFlow(CommandBarSession(memory), memory)
        val note = memory.add("Un texte")
        val opened = flow.start("résume", note, true, config) as WritingBarFlow.Start.Opened
        flow.cancel()
        flow.generate(opened, Server("Résumé tardif"))
        assertNull(flow.preview.value)
        val first = flow.start("résume", note, true, config) as WritingBarFlow.Start.Opened
        val second = flow.start("réécris plus court", note, true, config) as WritingBarFlow.Start.Opened
        flow.generate(first, Server("ancien"))
        assertTrue(flow.preview.value?.id == second.preview.id && flow.preview.value?.state is WritingPreview.State.Generating)
        // Une note passée au coffre ferme son aperçu.
        flow.forgetNote(note.id)
        assertNull(flow.preview.value)
    }
}
