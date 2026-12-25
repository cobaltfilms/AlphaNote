package be.cobaltfilms.alphanote.ai

import be.cobaltfilms.alphanote.model.Note
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * Ce qui part vers JEV, champ par champ, pour chaque fonction qui lui parle :
 * la barre de commande (classement, puis formule), « Ranger avec JEV » et
 * « Tester le serveur ». Le contenu des notes ne part que pour le rangement
 * demandé (titre et début des notes sans rayon), jamais celui d'une note
 * sécurisée, d'une note supprimée, ni au-delà de l'extrait. Faux transport :
 * aucun réseau. Mêmes cas que JEVPayloadLeakTests.swift (macOS, iOS).
 *
 * La barre ne part pas depuis une note sécurisée : NoteViewModel.routeQuestion
 * s'arrête avant CommandBarPlanner (note.isVault ou currentIsVault), et
 * n'envoie que la demande tapée (trimmed), seulement si aucune règle ne la reconnaît.
 */
class JEVPayloadLeakTest {
    private val config = JEVConfig("http://jev.local:8096", 1000)

    private class Request(val path: String, val body: JSONObject)

    /** Garde chaque requête et répond comme un serveur JEV. */
    private class Recording(val decision: JSONObject) : JEVTransport {
        val requests = mutableListOf<Request>()

        override suspend fun post(url: String, body: String, delaiMs: Int, headers: Map<String, String>): String {
            val path = url.substringAfter("//").substringAfter('/', "").let { "/$it" }
            val json = JSONObject(body)
            synchronized(requests) { requests.add(Request(path, json)) }
            if (path == "/v1/chat/completions") {
                return JSONObject()
                    .put("model", "/models/test.gguf")
                    .put("choices", JSONArray().put(JSONObject().put("message",
                        JSONObject().put("role", "assistant").put("content", """{"lignes": ["aire: 2^2 ="]}"""))))
                    .toString()
            }
            val results = JSONArray()
            repeat(json.optJSONArray("contexts")?.length() ?: 0) { results.put(JSONObject().put("decision", decision)) }
            return JSONObject().put("results", results).toString()
        }
    }

    @Before fun forgetFailures() = JevReachability.forget()
    @After fun forgetAgain() = JevReachability.forget()

    /** Toutes les chaînes d'un corps JSON, clés comprises. */
    private fun strings(value: Any?): List<String> = when (value) {
        is String -> listOf(value)
        is JSONArray -> (0 until value.length()).flatMap { strings(value.get(it)) }
        is JSONObject -> value.keys().asSequence().toList().flatMap { listOf(it) + strings(value.get(it)) }
        else -> emptyList()
    }

    private fun assertNothingLeaks(requests: List<Request>, secrets: List<String>) {
        for (request in requests) for (text in strings(request.body)) for (secret in secrets) {
            assertFalse("« $secret » est parti vers ${request.path}", text.contains(secret))
        }
    }

    /** Corps de /v1/decision : exactement instructions, schéma, fragments et température. */
    private fun assertDecisionBody(body: JSONObject, instructions: String, field: String) {
        assertEquals(listOf("contexts", "instructions", "schema", "temperature"), body.keys().asSequence().sorted().toList())
        assertEquals(instructions, body.getString("instructions"))
        assertEquals(listOf(field), body.getJSONObject("schema").keys().asSequence().toList())
        assertEquals(1.0, body.getDouble("temperature"), 0.0)
    }

    /** Corps de /v1/chat/completions : la consigne fixe et la demande, rien d'autre. */
    private fun assertChatBody(body: JSONObject, question: String) {
        assertEquals(listOf("max_tokens", "messages", "temperature"), body.keys().asSequence().sorted().toList())
        val messages = body.getJSONArray("messages")
        assertEquals(2, messages.length())
        assertEquals(listOf("system", FormulaDraftFeature.systemPrompt),
            listOf(messages.getJSONObject(0).getString("role"), messages.getJSONObject(0).getString("content")))
        assertEquals(listOf("user", question),
            listOf(messages.getJSONObject(1).getString("role"), messages.getJSONObject(1).getString("content")))
        assertEquals(2, messages.getJSONObject(0).length())
        assertEquals(2, messages.getJSONObject(1).length())
        assertEquals(0, body.getInt("temperature"))
        assertEquals(4_000, body.getInt("max_tokens"))
    }

    private fun contexts(request: Request): List<String> {
        val array = request.body.getJSONArray("contexts")
        return (0 until array.length()).map(array::getString)
    }

    private val privateWords = listOf("ABC-123", "9876", "Banque")

    // ---- Barre de commande ----

    /**
     * Une demande non reconnue, réglage « Envoyer à JEV les demandes non
     * reconnues » activé : seule la demande part. Une demande reconnue par une
     * règle ne part pas du tout (décision 1).
     */
    @Test fun barRequestSendsOnlyTheQuestion() = runBlocking {
        val transport = Recording(JSONObject().put("mode", "timer"))
        val now = java.time.LocalDateTime.of(2030, 12, 20, 8, 0)
        CommandBarPlanner.plan("  minuteur 5 minutes ", now, config, transport) { null }
        assertTrue(transport.requests.isEmpty())
        val plan = CommandBarPlanner.plan("  sortir le linge ", now, config, transport) { null } as BarPlan.Inbox
        assertEquals(RouteSource.JEV, plan.suggestion?.source)
        assertEquals(listOf("/v1/decision"), transport.requests.map { it.path })
        assertDecisionBody(transport.requests[0].body, ModeRoutingFeature.instructions, "mode")
        assertEquals(listOf("sortir le linge"), contexts(transport.requests[0]))
    }

    @Test fun formulaRequestSendsOnlyTheQuestion() = runBlocking {
        val transport = Recording(JSONObject().put("mode", "math"))
        val question = "aire d'un carré de côté 2"
        val outcome = FormulaDraftFeature.draft(question, config, transport)
        assertTrue(outcome.toString(), outcome is JEVOutcome.Ok)
        assertEquals(listOf("/v1/chat/completions"), transport.requests.map { it.path })
        assertChatBody(transport.requests[0].body, question)
    }

    // ---- Ranger avec JEV ----

    @Test fun shelfClassificationSendsOnlyTheDocumentedExcerpts() = runBlocking {
        val recipe = Note(uuid = "recette", content = "Tarte aux pommes\nfarine, beurre, sucre")
        val long = Note(uuid = "long", content = "Journal de bord\n" + "a".repeat(ThemeClassificationFeature.EXCERPT_LENGTH) + " FIN-AU-DELA")
        val photo = Note(uuid = "photo", content = "Photo du devis\n![image](att:devis-T-12.jpg)")
        val archived = Note(uuid = "archivee", content = "Archivée mais à ranger", archived = true)
        val notes = listOf(
            recipe, long, photo, archived,
            // Rangée : son étagère, hors du texte (une ligne « thème : » n'est plus le thème).
            Note(uuid = "rangee", content = "Déjà rangée R-55", shelf = "Cuisine", shelfUpdatedAt = 1L),
            Note(uuid = "proposee", content = "Proposée P-31"),
            Note(uuid = "sensible", content = "Box du salon\nmdp : Soleil-K-88"),
            Note(uuid = "coffre", content = "vault: Banque\ncode 9876", keyword = "vault"),
            Note(uuid = "supprimee", content = "Supprimée S-77 pour de bon", isDeleted = true),
        )
        val candidates = ThemeClassificationFeature.candidates(notes, mapOf("proposee" to "Cuisine"))
        assertEquals(setOf("recette", "long", "photo", "archivee"), candidates.map { it.uuid }.toSet())
        val expected = candidates.map(ThemeClassificationFeature::fragment)

        val transport = Recording(JSONObject().put("rayon", "cuisine"))
        ThemeClassificationFeature.classify(candidates, config, transport)

        assertTrue(transport.requests.isNotEmpty())
        for (request in transport.requests) {
            assertEquals("/v1/decision", request.path)
            assertDecisionBody(request.body, ThemeClassificationFeature.instructions, "rayon")
        }
        val sent = transport.requests.flatMap(::contexts)
        assertEquals(expected.sorted(), sent.sorted())
        for (context in sent) {
            assertTrue(context, context.length <= ThemeClassificationFeature.EXCERPT_LENGTH + 1)
            assertFalse(context, context.contains("thème :"))
        }
        assertNothingLeaks(transport.requests, privateWords + listOf("R-55", "S-77", "P-31", "K-88", "FIN-AU-DELA", "att:", "T-12"))
    }

    // ---- Tester le serveur ----

    @Test fun serverProbeSendsOnlyItsFixedSentences() = runBlocking {
        val transport = Recording(JSONObject().put("mode", "timer"))
        val decision = JevServerProbe.decision(config, transport)
        val formula = JevServerProbe.formula(config, transport)
        assertTrue(decision.message, decision.ok)
        assertTrue(formula.message, formula.ok)
        assertEquals(listOf("/v1/decision", "/v1/chat/completions"), transport.requests.map { it.path })
        assertDecisionBody(transport.requests[0].body, ModeRoutingFeature.instructions, "mode")
        assertEquals(listOf(JevServerProbe.DECISION_FRAGMENT), contexts(transport.requests[0]))
        assertChatBody(transport.requests[1].body, JevServerProbe.FORMULA_QUESTION)
    }

    // ---- Rédaction (décision 11) ----

    /** Notes en mémoire, comme la base de NoteViewModel. */
    private class Memory : BarNotes {
        val notes = linkedMapOf<Long, Note>()
        private var nextId = 1L
        fun add(content: String): Note =
            Note(id = nextId++, uuid = "u-$nextId", content = content, keyword = Note(content = content).detectKeyword()).also { notes[it.id] = it }
        override suspend fun all(): List<Note> = notes.values.toList()
        override suspend fun update(note: Note, content: String): Note = note.copy(content = content).also { notes[it.id] = it }
        override suspend fun create(content: String): Note = add(content)
        override suspend fun delete(note: Note) { notes.remove(note.id) }
        override fun isWaitingForVault(id: Long): Boolean = false
        override fun discardTimer(uuid: String) {}
        override fun reopen(id: Long) {}
    }

    /**
     * Traduire, résumer, réécrire : la consigne fixe et le texte utile de la
     * note de la demande, rien d'autre — ni les autres notes, ni l'en-tête de
     * mode, ni les lignes de rappel ou de thème.
     */
    @Test fun writingSendsOnlyTheFixedPromptAndTheNoteText() = runBlocking {
        val memory = Memory()
        for (content in listOf("Compte bancaire identifiant ABC-123", "vault: Banque\ncode 9876")) memory.add(content)
        memory.add("Notes de chantier PRIV-88")
        val note = memory.add("list: Courses\n* pain\nrappel 2026-12-24 09:00 : notification\nthème : Cuisine\n* lait")
        val transport = Recording(JSONObject())
        val flow = WritingBarFlow(CommandBarSession(memory), memory)
        val opened = flow.start("traduis en anglais", note, true, config) as WritingBarFlow.Start.Opened
        flow.generate(opened, transport)

        assertEquals(listOf("/v1/chat/completions"), transport.requests.map { it.path })
        val body = transport.requests[0].body
        assertEquals(listOf("max_tokens", "messages", "temperature"), body.keys().asSequence().sorted().toList())
        val messages = body.getJSONArray("messages")
        assertEquals(2, messages.length())
        assertEquals(WritingRequest.parse("traduis en anglais")!!.instructions, messages.getJSONObject(0).getString("content"))
        assertEquals("system", messages.getJSONObject(0).getString("role"))
        assertEquals("user", messages.getJSONObject(1).getString("role"))
        assertEquals("* pain\n* lait", messages.getJSONObject(1).getString("content"))
        assertEquals(0, body.getInt("temperature"))
        assertEquals(WritingFeature.MAX_TOKENS, body.getInt("max_tokens"))
        assertNothingLeaks(transport.requests, privateWords + listOf("PRIV-88", "chantier", "Courses", "rappel", "Cuisine"))
    }

    /** IA coupée ou sans serveur (config null), note du coffre : rien ne part. */
    @Test fun writingWithoutServerOrFromTheVaultSendsNothing() = runBlocking {
        val memory = Memory()
        val transport = Recording(JSONObject())
        val flow = WritingBarFlow(CommandBarSession(memory), memory)
        val plain = memory.add("Un texte à traduire")
        assertTrue(flow.start("traduis en anglais", plain, true, AISettings(enabled = false, jevUrl = config.url).config) is WritingBarFlow.Start.Refused)
        assertTrue(flow.start("traduis en anglais", plain, true, AISettings(enabled = true, jevUrl = "").config) is WritingBarFlow.Start.Refused)
        val vault = memory.add("vault: Banque\ncode 9876")
        assertTrue(flow.start("traduis en anglais", vault, true, config) is WritingBarFlow.Start.Refused)
        assertTrue(WritingFeature.write(WritingRequest.parse("résume")!!, "texte", null, transport) is JEVOutcome.Erreur)
        assertTrue(transport.requests.isEmpty())
    }

    /** Chaque action : la consigne système envoyée est exactement celle que Réglages › IA montre. */
    @Test fun everyWritingActionSendsTheShownPrompt() = runBlocking {
        for (question in listOf("traduis en anglais", "résume", "résumé en 3 points", "réécris plus court", "réécris plus formel",
            "réécris plus simple", "reformule", "corrige les fautes")) {
            val memory = Memory()
            val note = memory.add("Un texte à traiter")
            val transport = Recording(JSONObject())
            val flow = WritingBarFlow(CommandBarSession(memory), memory)
            val opened = flow.start(question, note, true, config) as WritingBarFlow.Start.Opened
            flow.generate(opened, transport)
            val messages = transport.requests.single().body.getJSONArray("messages")
            val request = WritingRequest.parse(question)!!
            assertEquals(question, WritingRequest.shownPrompt(request.action), messages.getJSONObject(0).getString("content"))
            assertEquals(question, request.instructions, messages.getJSONObject(0).getString("content"))
            assertEquals(question, "Un texte à traiter", messages.getJSONObject(1).getString("content"))
        }
    }
}
