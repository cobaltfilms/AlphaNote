package be.cobaltfilms.alphanote.ai

import be.cobaltfilms.alphanote.model.Note
import java.time.LocalDateTime
import java.util.concurrent.atomic.AtomicLong

/**
 * Mode proposé par un modèle pour une demande notée dans la Boîte de
 * réception : jamais appliqué sans « Appliquer : … » (décision 2).
 */
data class Suggestion(val mode: NoteMode, val source: RouteSource) {
    val buttonLabel: String get() = "Appliquer : ${mode.label}"
}

/** Ce que décide la barre pour une demande, avant toute écriture. */
sealed class BarPlan {
    /** Une règle du code a reconnu la demande : elle s'applique, aucun modèle n'est appelé. */
    data class Rule(val rule: CommandRule, val decision: ModeDecision) : BarPlan()
    /** Aucune règle : la demande va dans la Boîte de réception ; [decision] dit qui a suggéré quoi. */
    data class Inbox(val suggestion: Suggestion?, val decision: ModeDecision) : BarPlan()
}

/** Ce qu'une écriture de la barre a donné : le détail affiché, et si une note a changé. */
data class BarOutcome(val detail: String, val wrote: Boolean)

/**
 * Le code décide ce que fait Entrée (décision 1 du 21 décembre 2026). Port de
 * la partie de AIStore.routeQuestion (Swift) qui choisit : règles d'abord,
 * sinon suggestion d'un modèle (JEV seulement si [server] est donné, c'est-à-dire
 * si le réglage « Envoyer à JEV les demandes non reconnues » est activé).
 */
object CommandBarPlanner {
    suspend fun plan(
        question: String, now: LocalDateTime, server: JEVConfig?,
        transport: JEVTransport = OkHttpJEVTransport,
        local: ((String) -> LocalModeClassifier.Decision?)? = null
    ): BarPlan {
        val trimmed = question.trim()
        CommandRule.match(trimmed, now)?.let { return BarPlan.Rule(it, ModeDecision(it.mode, RouteSource.MOTS_CLES)) }
        // Les suggestions viennent des modèles seulement : ni le mode de la note
        // ouverte, ni les mots-clés (qui ne sont pas un modèle).
        val guess = ModeRoutingFeature.route(trimmed, null, server, transport, local)
        val suggestion = suggestion(guess)
        return BarPlan.Inbox(suggestion, ModeDecision(NoteMode.PLAIN, suggestion?.source ?: RouteSource.MOTS_CLES, guess.echec))
    }

    /** Un modèle qui répond « texte » (ou rien) ne suggère rien ; les mots-clés non plus. */
    fun suggestion(decision: ModeDecision): Suggestion? = when {
        decision.mode == NoteMode.PLAIN || decision.mode == NoteMode.VAULT -> null
        decision.source == RouteSource.MOTS_CLES -> null
        else -> Suggestion(decision.mode, decision.source)
    }

    fun inboxMessage(detail: String, suggestion: Suggestion?, echec: String?): String {
        var message = detail
        suggestion?.let { message += " Suggestion (${it.source.label}) : ${it.mode.label}." }
        echec?.let { message += " (JEV : $it)" }
        return message
    }
}

/** La note « Boîte de réception », qui reçoit les demandes non reconnues (décision 4). */
object CommandInbox {
    const val TITLE = "Boîte de réception"

    /** Une note de texte seulement : jamais du coffre (ni en attente du coffre), archivée ou supprimée. */
    fun isInbox(note: Note, waitingForVault: (Long) -> Boolean = { false }): Boolean =
        !note.isVault && !note.archived && !note.isDeleted && note.keyword.isEmpty() &&
            !waitingForVault(note.id) && note.effectiveTitle == TITLE

    fun find(notes: List<Note>, waitingForVault: (Long) -> Boolean = { false }): Note? =
        notes.firstOrNull { isInbox(it, waitingForVault) }

    /**
     * Le texte en nouveau paragraphe. Une note vide reçoit d'abord le titre en
     * première ligne : la demande ne peut pas devenir un en-tête de mode
     * (« code », « list: … »).
     */
    fun content(appending: String, to: String): String {
        var base = to.trimEnd()
        if (base.isBlank()) base = TITLE
        return "$base\n\n$appending"
    }
}

/**
 * Ce qu'une action de la barre a changé, pour « Annuler ». En mémoire
 * seulement : sur disque, ce texte de note sortirait du format scellé du coffre.
 * Seules les notes que l'action a écrites y sont, relevées là où elle les écrit.
 */
data class BarAction(
    /** Unique : un bouton de toast ne vaut que pour l'action qui l'a montré. */
    val id: Long,
    /** La note d'où venait la demande (rouverte après l'annulation) ; null : aucune note ouverte. */
    val originNoteId: Long?,
    val question: String,
    /** Note modifiée → texte d'avant et texte écrit par l'action. */
    val edited: Map<Long, Edit> = emptyMap(),
    /** Note créée → ce que l'action a écrit. */
    val created: Map<Long, Created> = emptyMap(),
    /** Notes (uuid) dont l'action a armé l'alarme. */
    val armedTimers: List<String> = emptyList(),
    val suggestion: Suggestion? = null,
    val wentToInbox: Boolean = false,
    /** « Appliquer : … » a retiré la demande de la Boîte de réception : l'annuler l'y remet. */
    val restoreToInbox: Boolean = false
) {
    data class Edit(val before: String, val after: String)
    data class Created(val content: String, val title: String, val isPinned: Boolean, val archived: Boolean) {
        fun isUnchanged(note: Note): Boolean =
            !note.isVault && note.content == content && note.title == title && note.isPinned == isPinned && note.archived == archived
    }

    val noteIds: Set<Long> get() = edited.keys + created.keys

    /** Ce que l'annulation fera, ou pourquoi elle refuse. */
    sealed class UndoPlan {
        data class Refused(val message: String) : UndoPlan()
        data class Apply(
            val restore: Map<Long, String>, val delete: List<Long>, val discardTimers: List<String>, val message: String
        ) : UndoPlan()
    }

    /**
     * [current] : les notes telles qu'elles sont maintenant, par id (absente :
     * supprimée depuis). Refus si une note écrite par l'action a changé depuis.
     */
    fun undoPlan(current: Map<Long, Note>): UndoPlan {
        for ((id, edit) in edited) {
            val note = current[id]
            if (note == null || note.isVault || note.content != edit.after) return UndoPlan.Refused(CHANGED)
        }
        for ((id, written) in created) {
            val note = current[id] ?: continue
            if (!written.isUnchanged(note)) return UndoPlan.Refused(CREATED_CHANGED)
        }
        // Une note vide devenue minuteur redevient vide : son minuteur part avec.
        val becameTimers = edited.filter { (_, edit) ->
            Note(content = edit.after).detectKeyword() == NoteMode.TIMER.keyword
        }.keys.mapNotNull { current[it]?.uuid }
        return UndoPlan.Apply(
            restore = edited.mapValues { it.value.before },
            delete = created.keys.filter { current.containsKey(it) },
            discardTimers = (armedTimers + becameTimers).distinct(),
            message = when {
                wentToInbox -> "Ajout à la ${CommandInbox.TITLE} annulé."
                restoreToInbox -> "Action de la barre annulée — la demande est revenue dans la ${CommandInbox.TITLE}."
                else -> "Action de la barre annulée."
            }
        )
    }

    companion object {
        const val CHANGED = "La note a changé depuis l'action : rien n'est annulé."
        const val CREATED_CHANGED = "La note créée par l'action a changé depuis : rien n'est annulé."
        const val NOTHING = "Aucune action de la barre à annuler."
        const val STALE = "Cette action n'est plus la dernière : rien n'est fait."
        const val INBOX_CHANGED = "La ${CommandInbox.TITLE} a changé depuis : la suggestion n'est pas appliquée."
        const val NO_SUGGESTION = "Aucune suggestion à appliquer."
        const val ORIGIN_GONE = "La note de la demande n'est plus là : la suggestion n'est pas appliquée."
        const val STAYS_IN_INBOX = "La demande reste dans la ${CommandInbox.TITLE}."

        private val ids = AtomicLong(0)
        fun nextId(): Long = ids.incrementAndGet()
    }
}

/**
 * Ce qu'une action écrit, relevé aux points d'écriture (remplacement d'une note,
 * création, Boîte de réception, alarme armée) : une note changée par la synchro
 * pendant la demande n'y est jamais.
 */
class BarRecorder {
    private val edited = linkedMapOf<Long, BarAction.Edit>()
    private val created = linkedMapOf<Long, BarAction.Created>()
    private val armed = mutableListOf<String>()

    /** [before] : le texte lu juste avant d'écrire ; [after] : celui écrit. */
    fun updated(id: Long, before: String, after: String) {
        if (id <= 0) return
        // Une note créée par la même action reste « créée », avec son dernier texte.
        created[id]?.let { created[id] = it.copy(content = after); return }
        val first = edited[id]?.before ?: before
        if (first == after) edited.remove(id) else edited[id] = BarAction.Edit(first, after)
    }

    fun created(note: Note) {
        if (note.id <= 0 || note.isVault) return
        created[note.id] = BarAction.Created(note.content, note.title, note.isPinned, note.archived)
    }

    fun armed(uuid: String) { armed += uuid }

    fun build(originNoteId: Long?, question: String, inbox: Boolean): BarAction? {
        if (edited.isEmpty() && created.isEmpty() && armed.isEmpty()) return null
        return BarAction(BarAction.nextId(), originNoteId, question, edited.toMap(), created.toMap(), armed.toList(), wentToInbox = inbox)
    }
}

/** Les notes, telles que la barre les lit et les écrit (NoteViewModel ; une mémoire dans les tests). */
interface BarNotes {
    /** Notes non supprimées, archivées comprises. */
    suspend fun all(): List<Note>
    /** Écrit le texte ; rend la note écrite. */
    suspend fun update(note: Note, content: String): Note
    suspend fun create(content: String): Note
    suspend fun delete(note: Note)
    fun isWaitingForVault(id: Long): Boolean
    fun discardTimer(uuid: String)
    /** Après l'annulation : rouvrir la note de la demande. */
    fun reopen(id: Long)
}

/** Bouton du message d'une action de la barre (environ 10 s), lié à l'action qui l'a montré. */
sealed class BarToastAction(val label: String) {
    abstract val actionId: Long

    /** Défait l'action. */
    data class Undo(override val actionId: Long) : BarToastAction("Annuler")
    /** Applique le mode suggéré ; la demande quitte la Boîte de réception si le mode a écrit. */
    data class ApplySuggestion(val mode: NoteMode, override val actionId: Long) : BarToastAction("Appliquer : ${mode.label}")

    companion object {
        /** Le temps d'annuler une action de la barre. */
        const val DURATION_MS = 10_000L

        fun forAction(action: BarAction?): List<BarToastAction> {
            action ?: return emptyList()
            return listOfNotNull(action.suggestion?.let { ApplySuggestion(it.mode, action.id) }) + Undo(action.id)
        }
    }
}

/** Message d'une action de la barre, avec ses boutons. */
data class BarToast(val text: String, val actions: List<BarToastAction>)

/**
 * La dernière action de la barre et ce qu'on peut en faire : Boîte de
 * réception, « Annuler », « Appliquer : … ». En mémoire seulement.
 */
class CommandBarSession(private val notes: BarNotes) {
    var lastAction: BarAction? = null
        private set
    /** Actif pendant une écriture de la barre ([perform]). */
    var recorder: BarRecorder? = null
        private set

    fun isLast(actionId: Long): Boolean = lastAction?.id == actionId

    /** Écrit par [write] en relevant ce qu'il écrit. null : demande annulée. */
    suspend fun perform(originNoteId: Long?, question: String, inbox: Boolean, write: suspend () -> BarOutcome?): BarOutcome? {
        val rec = BarRecorder()
        recorder = rec
        try {
            val outcome = write()
            if (outcome?.wrote == true) lastAction = rec.build(originNoteId, question, inbox)
            return outcome
        } finally {
            if (recorder === rec) recorder = null
        }
    }

    /**
     * Ajoute la demande, comme un nouveau paragraphe, à la note « Boîte de
     * réception » (créée au besoin, en texte). Jamais une note du coffre,
     * en attente du coffre, archivée ou d'un autre mode.
     */
    suspend fun appendToInbox(text: String): BarOutcome {
        val inbox = CommandInbox.find(notes.all(), notes::isWaitingForVault)
        if (inbox != null) {
            val content = CommandInbox.content(text, inbox.content)
            val saved = notes.update(inbox, content)
            recorder?.updated(inbox.id, inbox.content, saved.content)
            return BarOutcome("Ajouté à la ${CommandInbox.TITLE}.", wrote = true)
        }
        val created = notes.create(CommandInbox.content(text, ""))
        recorder?.created(created)
        return BarOutcome("Ajouté à la ${CommandInbox.TITLE} (note créée).", wrote = true)
    }

    /** La suggestion à ajouter à l'action de la Boîte de réception qui vient d'être écrite. */
    fun suggest(suggestion: Suggestion?) {
        if (suggestion != null) lastAction = lastAction?.takeIf { it.wentToInbox }?.copy(suggestion = suggestion) ?: lastAction
    }

    /** Défait l'action [actionId] si c'est la dernière et que ses notes n'ont pas changé. Rend (fait, message). */
    suspend fun undo(actionId: Long? = null): Pair<Boolean, String> {
        val action = lastAction ?: return false to BarAction.NOTHING
        if (actionId != null && action.id != actionId) return false to BarAction.STALE
        val (done, message) = revert(action)
        if (done) action.originNoteId?.let(notes::reopen)
        return done to message
    }

    private suspend fun revert(action: BarAction): Pair<Boolean, String> {
        // Une note en attente du coffre n'est jamais récrite en clair : l'action est oubliée.
        if (action.noteIds.any(notes::isWaitingForVault)) {
            lastAction = null
            return false to BarAction.CHANGED
        }
        val current = notes.all().associateBy { it.id }
        return when (val plan = action.undoPlan(current)) {
            is BarAction.UndoPlan.Refused -> false to plan.message
            is BarAction.UndoPlan.Apply -> {
                lastAction = null
                plan.discardTimers.forEach(notes::discardTimer)
                for ((id, before) in plan.restore) current[id]?.let { notes.update(it, before) }
                for (id in plan.delete) current[id]?.let { notes.delete(it) }
                // La demande retirée par « Appliquer » revient dans la Boîte de réception.
                if (action.restoreToInbox) appendToInbox(action.question)
                true to plan.message
            }
        }
    }

    /**
     * « Appliquer : … » : le mode suggéré s'applique d'abord à la note de la
     * demande ([applyMode], relevé comme une action). S'il n'écrit rien, la
     * demande reste dans la Boîte de réception ; s'il écrit, elle en est retirée,
     * et annuler l'y remet.
     */
    suspend fun applySuggestion(actionId: Long, originAvailable: suspend (Long?) -> Boolean,
                                applyMode: suspend (BarAction, Suggestion) -> BarOutcome?): BarOutcome? {
        val inboxAction = lastAction
        if (inboxAction == null || inboxAction.id != actionId) return BarOutcome(BarAction.STALE, wrote = false)
        val suggestion = inboxAction.suggestion ?: return BarOutcome(BarAction.NO_SUGGESTION, wrote = false)
        if (inboxAction.undoPlan(notes.all().associateBy { it.id }) is BarAction.UndoPlan.Refused) {
            return BarOutcome(BarAction.INBOX_CHANGED, wrote = false)
        }
        if (!originAvailable(inboxAction.originNoteId)) return BarOutcome(BarAction.ORIGIN_GONE, wrote = false)
        val outcome = perform(inboxAction.originNoteId, inboxAction.question, inbox = false) { applyMode(inboxAction, suggestion) }
            ?: run { lastAction = inboxAction; return null }
        if (!outcome.wrote) {
            // Rien d'écrit : la demande reste dans la Boîte de réception, et « Annuler » vaut pour elle.
            lastAction = inboxAction
            return BarOutcome("${outcome.detail} ${BarAction.STAYS_IN_INBOX}", wrote = false)
        }
        val applied = lastAction
        val reverted = revert(inboxAction).first
        lastAction = applied?.copy(restoreToInbox = reverted)
        return outcome
    }

    /** Une note passée au coffre : l'action qui la touche est oubliée, ses textes avec. */
    fun forgetVaultNotes(notes: List<Note>) {
        val action = lastAction ?: return
        val ids = action.noteIds
        if (notes.any { it.id in ids && it.isVault }) lastAction = null
    }

    fun forgetNote(id: Long) {
        if (lastAction?.noteIds?.contains(id) == true) lastAction = null
    }
}
