package be.cobaltfilms.alphanote.ai

import be.cobaltfilms.alphanote.model.Note
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.time.LocalDateTime

/**
 * La barre : les règles décident (aucun modèle appelé), une demande non
 * reconnue va dans la Boîte de réception, un modèle ne fait que suggérer, et
 * chaque action s'annule. Mêmes cas que CommandRequestTests.swift.
 * NoteViewModel n'est pas instanciable en test JVM : la logique est dans
 * ai/CommandBar.kt (CommandBarSession), sur des notes en mémoire ; le
 * NoteViewModel n'y ajoute que l'écriture en base, les rappels et l'écran.
 */
class CommandBarTest {
    private val now = LocalDateTime.of(2030, 12, 20, 8, 0)
    private val config = JEVConfig("http://jev.local:8096", 1000)

    private class Recording(val mode: String) : JEVTransport {
        val contexts = mutableListOf<List<String>>()
        override suspend fun post(url: String, body: String, delaiMs: Int, headers: Map<String, String>): String {
            val json = JSONObject(body)
            val array = json.getJSONArray("contexts")
            contexts += (0 until array.length()).map(array::getString)
            val results = JSONArray()
            repeat(array.length()) { results.put(JSONObject().put("decision", JSONObject().put("mode", mode))) }
            return JSONObject().put("results", results).toString()
        }
    }

    /** Notes en mémoire, comme la base de NoteViewModel. */
    private class Memory : BarNotes {
        val notes = linkedMapOf<Long, Note>()
        val waiting = mutableSetOf<Long>()
        val discarded = mutableListOf<String>()
        val reopened = mutableListOf<Long>()
        private var nextId = 100L

        fun add(content: String, id: Long = nextId++, isPinned: Boolean = false): Note =
            Note(id = id, uuid = "uuid-$id", content = content, keyword = Note(content = content).detectKeyword(), isPinned = isPinned)
                .also { notes[id] = it }

        fun content(id: Long): String? = notes[id]?.content

        override suspend fun all(): List<Note> = notes.values.filter { !it.isDeleted }
        override suspend fun update(note: Note, content: String): Note =
            note.copy(content = content, keyword = Note(content = content).detectKeyword()).also { notes[it.id] = it }
        override suspend fun create(content: String): Note = add(content)
        override suspend fun delete(note: Note) { notes.remove(note.id) }
        override fun isWaitingForVault(id: Long): Boolean = id in waiting
        override fun discardTimer(uuid: String) { discarded += uuid }
        override fun reopen(id: Long) { reopened += id }
    }

    /** Ce que fait NoteViewModel.replaceCurrent : écrire, et relever le texte lu avant et celui écrit. */
    private suspend fun write(memory: Memory, session: CommandBarSession, id: Long, content: String): BarOutcome {
        val before = memory.notes.getValue(id)
        val saved = memory.update(before, content)
        session.recorder?.updated(id, before.content, saved.content)
        return BarOutcome("écrit", wrote = true)
    }

    @Before fun forget() = JevReachability.forget()
    @After fun forgetAgain() = JevReachability.forget()

    // ---- Règles et suggestions ----

    /** Une règle reconnaît la demande : ni JEV ni le modèle local ne sont appelés (décisions 1 et 15). */
    @Test
    fun ruleMatchCallsNoModel() = runBlocking {
        val transport = Recording("plain")
        var localCalls = 0
        val local: (String) -> LocalModeClassifier.Decision? = { localCalls++; LocalModeClassifier.Decision(NoteMode.MATH, 0.99f) }
        for (question in listOf("minuteur 5 minutes", "courses : pain, lait", "https://www.marmiton.org/recettes/recette_crepes.aspx",
            "12 km to mi", "rappelle-moi demain à 9h d'appeler Marc")) {
            val plan = CommandBarPlanner.plan(question, now, config, transport, local)
            assertTrue(question, plan is BarPlan.Rule)
            assertEquals(RouteSource.MOTS_CLES, (plan as BarPlan.Rule).decision.source)
        }
        assertTrue(transport.contexts.isEmpty())
        assertEquals(0, localCalls)
        val link = CommandBarPlanner.plan(" https://cuisine.example/tarte ", now, config, transport, local) as BarPlan.Rule
        assertEquals(CommandRule.BARE_LINK, link.rule)
        assertEquals(NoteMode.LIST, link.decision.mode)
    }

    /** Non reconnue, réglage coupé (pas de serveur) : rien ne part, le modèle local suggère. */
    @Test
    fun unrecognisedWithoutTheSettingStaysOnThePhone() = runBlocking {
        val transport = Recording("list")
        val plan = CommandBarPlanner.plan("pain et beurre", now, null, transport) {
            LocalModeClassifier.Decision(NoteMode.LIST, 0.9f)
        } as BarPlan.Inbox
        assertTrue(transport.contexts.isEmpty())
        assertEquals(Suggestion(NoteMode.LIST, RouteSource.LOCAL), plan.suggestion)
        assertEquals("Appliquer : LISTE", plan.suggestion?.buttonLabel)
    }

    /** Les mots-clés ne sont pas un modèle : ils ne suggèrent rien (ici, un lien dans une phrase). */
    @Test
    fun keywordsNeverSuggest() = runBlocking {
        val plan = CommandBarPlanner.plan("lire cet article https://example.com/article plus tard", now, null) { null } as BarPlan.Inbox
        assertNull(plan.suggestion)
        assertNull(CommandBarPlanner.suggestion(ModeDecision(NoteMode.LIST, RouteSource.MOTS_CLES)))
    }

    /** Réglage activé : seule la demande part vers JEV, qui suggère. « texte » ne suggère rien. */
    @Test
    fun unrecognisedWithTheSettingSendsOnlyTheQuestion() = runBlocking {
        val transport = Recording("math")
        val plan = CommandBarPlanner.plan("  aire d'un carré de côté 2 ", now, config, transport) { null } as BarPlan.Inbox
        assertEquals(listOf(listOf("aire d'un carré de côté 2")), transport.contexts)
        assertEquals(Suggestion(NoteMode.MATH, RouteSource.JEV), plan.suggestion)
        val plain = CommandBarPlanner.plan("je pense donc je suis", now, config, Recording("plain")) { null } as BarPlan.Inbox
        assertNull(plain.suggestion)
        assertEquals(NoteMode.PLAIN, plain.decision.mode)
    }

    @Test
    fun inboxMessageSaysWhereAndWhatIsSuggested() {
        assertEquals("Ajouté à la Boîte de réception. Suggestion (modèle local) : LISTE. (JEV : hors ligne)",
            CommandBarPlanner.inboxMessage("Ajouté à la Boîte de réception.", Suggestion(NoteMode.LIST, RouteSource.LOCAL), "hors ligne"))
    }

    // ---- Boîte de réception ----

    /** Trouvée par son titre, en texte seulement : jamais au coffre (ni en attente), archivée, liste ou minuteur. */
    @Test
    fun inboxIsAPlainNoteOutsideTheVault() {
        val open = Note(id = 1, content = "Réunion lundi")
        val vault = Note(id = 2, content = "vault: Boîte de réception\nx", keyword = "vault")
        val archived = Note(id = 3, content = "Boîte de réception\n\nvieux", archived = true)
        val list = Note(id = 4, content = "list: Boîte de réception\n* x", keyword = "list")
        val waiting = Note(id = 5, content = "Boîte de réception\n\nen attente du coffre")
        assertNull(CommandInbox.find(listOf(open, vault, archived, list, waiting)) { it == 5L })
        val inbox = Note(id = 6, content = "Boîte de réception\n\nidée 1\n\n")
        assertEquals(inbox, CommandInbox.find(listOf(open, vault, archived, list, waiting, inbox)) { it == 5L })
        assertEquals("Boîte de réception\n\nidée 1\n\nidée 2", CommandInbox.content("idée 2", inbox.content))
        // Une note créée commence par le titre : « code » seul ne devient pas un en-tête de mode.
        assertEquals("Boîte de réception\n\ncode", CommandInbox.content("code", ""))
        assertEquals("", Note(content = CommandInbox.content("code", "")).detectKeyword())
    }

    /** La première demande crée la Boîte de réception, la suivante y ajoute un paragraphe ; la note ouverte reste intacte. */
    @Test
    fun unrecognisedRequestsGoToOneInbox() = runBlocking {
        val memory = Memory()
        val open = memory.add("Idées", id = 1)
        val session = CommandBarSession(memory)
        val first = session.perform(open.id, "appeler le garagiste", inbox = true) { session.appendToInbox("appeler le garagiste") }!!
        assertEquals("Ajouté à la Boîte de réception (note créée).", first.detail)
        val inboxId = memory.notes.values.single { it.id != 1L }.id
        assertEquals("Boîte de réception\n\nappeler le garagiste", memory.content(inboxId))
        session.perform(open.id, "acheter un cadeau", inbox = true) { session.appendToInbox("acheter un cadeau") }
        assertEquals("Boîte de réception\n\nappeler le garagiste\n\nacheter un cadeau", memory.content(inboxId))
        assertEquals(2, memory.notes.size)
        assertEquals("Idées", memory.content(1))
        // Annuler retire seulement le dernier ajout, et rouvre la note de la demande.
        assertEquals(true to "Ajout à la Boîte de réception annulé.", session.undo())
        assertEquals("Boîte de réception\n\nappeler le garagiste", memory.content(inboxId))
        assertEquals(listOf(1L), memory.reopened)
    }

    // ---- Annuler ----

    /**
     * Seules les notes écrites par l'action sont relevées : une note changée par la
     * synchro pendant la demande n'est ni relevée ni rendue.
     */
    @Test
    fun onlyNotesWrittenByTheActionAreRecorded() = runBlocking {
        val memory = Memory()
        memory.add("", id = 1)
        memory.add("Notes de chantier", id = 2)
        val session = CommandBarSession(memory)
        session.perform(1, "minuteur 5 min", inbox = false) {
            memory.update(memory.notes.getValue(2), "Notes de chantier\nreçu par la synchro")
            write(memory, session, 1, "timer\ncountdown 5:00")
        }
        val action = session.lastAction!!
        assertEquals(setOf(1L), action.noteIds)
        assertEquals(true to "Action de la barre annulée.", session.undo())
        assertEquals("", memory.content(1))
        assertEquals("Notes de chantier\nreçu par la synchro", memory.content(2))
        assertEquals(listOf("uuid-1"), memory.discarded)
    }

    /** Annuler refuse quand la note écrite a changé, ou quand la note créée a été modifiée ou épinglée. */
    @Test
    fun undoRefusesAfterAnyChange() = runBlocking {
        val memory = Memory()
        memory.add("Idées", id = 1)
        val session = CommandBarSession(memory)
        session.perform(1, "courses : pain", inbox = false) {
            memory.add("list: Courses\n* pain").also { session.recorder?.created(it) }
            BarOutcome("créée", wrote = true)
        }
        val created = memory.notes.values.single { it.id != 1L }
        memory.notes[created.id] = created.copy(isPinned = true)
        assertEquals(false to BarAction.CREATED_CHANGED, session.undo())
        assertTrue(memory.notes.containsKey(created.id))

        session.perform(1, "q", inbox = false) { write(memory, session, 1, "math: Calcul\n2 + 2 = 4\n\nIdées") }
        memory.update(memory.notes.getValue(1), "math: Calcul\n2 + 2 = 4\n\nIdées\ntapé ensuite")
        assertEquals(false to BarAction.CHANGED, session.undo())
        assertEquals("math: Calcul\n2 + 2 = 4\n\nIdées\ntapé ensuite", memory.content(1))
    }

    /** Un bouton vaut pour l'action qui l'a montré : une action plus ancienne n'est plus annulée. */
    @Test
    fun staleToastButtonsDoNothing() = runBlocking {
        val memory = Memory()
        memory.add("Idées", id = 1)
        val session = CommandBarSession(memory)
        session.perform(1, "a", inbox = true) { session.appendToInbox("a") }
        val old = session.lastAction!!.id
        session.perform(1, "b", inbox = true) { session.appendToInbox("b") }
        assertEquals(false to BarAction.STALE, session.undo(old))
        assertEquals(BarOutcome(BarAction.STALE, wrote = false), session.applySuggestion(old, { true }) { _, _ -> error("pas appelé") })
        assertTrue(memory.notes.values.any { it.content.endsWith("a\n\nb") })
        assertEquals(listOf(BarToastAction.Undo(session.lastAction!!.id)), BarToastAction.forAction(session.lastAction))
    }

    // ---- Appliquer une suggestion ----

    private suspend fun inboxWithSuggestion(memory: Memory, session: CommandBarSession, question: String): BarAction {
        session.perform(1, question, inbox = true) { session.appendToInbox(question) }
        session.suggest(Suggestion(NoteMode.LIST, RouteSource.LOCAL))
        return session.lastAction!!
    }

    /** Le mode écrit : la demande quitte la Boîte de réception ; annuler rend la note et remet la demande. */
    @Test
    fun appliedSuggestionLeavesTheInboxAndUndoPutsItBack() = runBlocking {
        val memory = Memory()
        memory.add("", id = 1)
        val session = CommandBarSession(memory)
        val inbox = inboxWithSuggestion(memory, session, "pain et beurre")
        assertEquals(listOf(BarToastAction.ApplySuggestion(NoteMode.LIST, inbox.id), BarToastAction.Undo(inbox.id)),
            BarToastAction.forAction(inbox))
        val outcome = session.applySuggestion(inbox.id, { true }) { action, _ ->
            write(memory, session, action.originNoteId!!, "list: Liste\n* pain\n* beurre")
        }!!
        assertTrue(outcome.wrote)
        assertEquals("list: Liste\n* pain\n* beurre", memory.content(1))
        assertEquals(1, memory.notes.size) // la Boîte de réception créée par la demande est retirée
        assertTrue(session.lastAction!!.restoreToInbox)

        val (done, message) = session.undo()
        assertTrue(message, done)
        assertEquals("", memory.content(1))
        assertEquals("Boîte de réception\n\npain et beurre", memory.notes.values.single { it.id != 1L }.content)
    }

    /** Le mode n'écrit rien : la demande reste dans la Boîte de réception, et « Annuler » vaut toujours pour elle. */
    @Test
    fun suggestionThatWritesNothingKeepsTheInbox() = runBlocking {
        val memory = Memory()
        memory.add("Idées", id = 1)
        val session = CommandBarSession(memory)
        val inbox = inboxWithSuggestion(memory, session, "appeler Marc")
        val outcome = session.applySuggestion(inbox.id, { true }) { _, _ -> BarOutcome("Durée non reconnue.", wrote = false) }!!
        assertFalse(outcome.wrote)
        assertEquals("Durée non reconnue. La demande reste dans la Boîte de réception.", outcome.detail)
        assertEquals(inbox, session.lastAction)
        assertEquals("Idées", memory.content(1))
        assertTrue(memory.notes.values.any { it.content == "Boîte de réception\n\nappeler Marc" })
    }

    /** La Boîte de réception a changé depuis : rien n'est appliqué ; la note de la demande disparue non plus. */
    @Test
    fun suggestionRefusedWhenTheInboxChangedOrTheOriginIsGone() = runBlocking {
        val memory = Memory()
        memory.add("Idées", id = 1)
        val session = CommandBarSession(memory)
        val inbox = inboxWithSuggestion(memory, session, "appeler Marc")
        val inboxNote = memory.notes.values.single { it.id != 1L }
        memory.update(inboxNote, inboxNote.content + "\nretouché")
        var applied = false
        assertEquals(BarOutcome(BarAction.INBOX_CHANGED, wrote = false),
            session.applySuggestion(inbox.id, { true }) { _, _ -> applied = true; null })
        memory.update(memory.notes.getValue(inboxNote.id), "Boîte de réception\n\nappeler Marc")
        assertEquals(BarOutcome(BarAction.ORIGIN_GONE, wrote = false),
            session.applySuggestion(inbox.id, { false }) { _, _ -> applied = true; null })
        assertFalse(applied)
    }

    // ---- Coffre ----

    /** Une note passée au coffre, ou qui l'attend : l'action qui la touche est oubliée, rien n'est récrit en clair. */
    @Test
    fun vaultNotesAreForgottenAndNeverRewritten() = runBlocking {
        val memory = Memory()
        memory.add("", id = 1)
        val session = CommandBarSession(memory)
        session.perform(1, "q", inbox = false) { write(memory, session, 1, "timer\ncountdown 5:00") }
        memory.waiting += 1L
        assertEquals(false to BarAction.CHANGED, session.undo())
        assertNull(session.lastAction)
        assertEquals("timer\ncountdown 5:00", memory.content(1))

        memory.waiting.clear()
        session.perform(1, "q", inbox = false) { write(memory, session, 1, "list\n* a") }
        assertNotNull(session.lastAction)
        session.forgetVaultNotes(listOf(Note(id = 1, content = "vault\nsecret", keyword = "vault")))
        assertNull(session.lastAction)

        // Une note créée au coffre n'est jamais relevée.
        val recorder = BarRecorder()
        recorder.created(Note(id = 9, content = "vault: x\ny", keyword = "vault"))
        assertNull(recorder.build(1, "q", inbox = false))
    }

    // ---- Heure du rappel demandée (décision 8, lot B) ----

    /** L'heure manque : la règle reconnaît le rappel, mais rien n'est écrit avant le choix. */
    @Test
    fun missingTimeAsksAndWritesNothing() = runBlocking {
        val memory = Memory()
        val session = CommandBarSession(memory)
        val choices = ReminderChoiceState()
        val question = "rappelle-moi d'appeler Marc demain"
        val plan = CommandBarPlanner.plan(question, now, server = null) { null }
        assertTrue(plan is BarPlan.Rule && plan.rule == CommandRule.REMINDER)
        val ask = be.cobaltfilms.alphanote.domain.ReminderRequest.parse(question, now)
        assertTrue("$ask", ask is be.cobaltfilms.alphanote.domain.ReminderRequest.Ask)
        val outcome = session.perform(null, question, inbox = false) {
            choices.ask(question, null, (ask as be.cobaltfilms.alphanote.domain.ReminderRequest.Ask).question)
            BarOutcome.ASKING
        }
        assertEquals(BarOutcome.ASKING, outcome)
        assertNull(session.lastAction)
        assertTrue(memory.notes.isEmpty())
        assertEquals("Appeler Marc", choices.choice.value?.ask?.text)
    }

    /** Un choix crée le rappel, relevé comme une action : « Annuler » supprime la note créée. */
    @Test
    fun chosenTimeIsAnUndoableAction() = runBlocking {
        val memory = Memory()
        val session = CommandBarSession(memory)
        val choices = ReminderChoiceState()
        val ask = (be.cobaltfilms.alphanote.domain.ReminderRequest.parse("rappel demain : pain", now) as be.cobaltfilms.alphanote.domain.ReminderRequest.Ask).question
        val pending = choices.ask("rappel demain : pain", null, ask)
        val taken = choices.take(pending.id)
        assertNotNull(taken)
        // Une seule fois : un second toucher ne crée pas un second rappel.
        assertNull(choices.take(pending.id))
        assertNull(choices.choice.value)
        val at = ask.options[1]
        assertNull(ReminderChoiceState.refusal(at, now))
        val outcome = session.perform(taken!!.originNoteId, taken.question, inbox = false) {
            val content = be.cobaltfilms.alphanote.ui.screens.NoteViewModel.reminderContent(
                be.cobaltfilms.alphanote.domain.ReminderRequest.Reminder(at, taken.ask.text))
            session.recorder?.created(memory.create(content))
            BarOutcome("Rappel programmé.", wrote = true)
        }
        assertEquals(true, outcome?.wrote)
        assertEquals(1, memory.notes.size)
        assertTrue(memory.notes.values.single().content.endsWith(": notification, sonnerie, vibration"))
        assertTrue(session.undo(session.lastAction!!.id).first)
        assertTrue(memory.notes.isEmpty())
    }

    /** Échap, ✕, un brouillon modifié ou une autre question : rien n'est créé. */
    @Test
    fun dismissedOrStaleChoiceCreatesNothing() {
        val choices = ReminderChoiceState()
        val ask = (be.cobaltfilms.alphanote.domain.ReminderRequest.parse("rappel demain : pain", now) as be.cobaltfilms.alphanote.domain.ReminderRequest.Ask).question
        val first = choices.ask("rappel demain : pain", 1L, ask)
        choices.dismiss()
        assertNull(choices.take(first.id))
        val second = choices.ask("rappel demain : pain", 1L, ask)
        val third = choices.ask("rappel demain : pain", 1L, ask)
        assertNull(choices.take(second.id))
        assertNotNull(choices.take(third.id))
        assertEquals(ReminderChoiceState.PAST, ReminderChoiceState.refusal(now.minusMinutes(1), now))
    }
}
