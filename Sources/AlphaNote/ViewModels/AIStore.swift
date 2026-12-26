import Foundation
import SwiftUI

/// Gère la barre ⌘K et la recherche sémantique.
/// Le code décide ce que fait Entrée (`CommandRule`, décision 1 du
/// 21 décembre 2026) ; une demande qu'aucune règle ne reconnaît va dans la
/// note « Boîte de réception », et les modèles (classifieur local, JEV si le
/// réglage le permet) ne font que suggérer un mode, appliqué seulement sur
/// confirmation (« Appliquer : … »). Chaque action de la barre peut être
/// annulée (`undoLastAction`) : ce qu'elle a changé est gardé en mémoire
/// seulement, jamais sur disque (règle du coffre).
@MainActor
final class AIStore {
    /// Ce qu'une demande ⌘K a donné.
    enum RouteResult: Equatable {
        /// Une note a été écrite (ou créée).
        case applied
        /// Rien n'est écrit : le message dit pourquoi, la demande peut rester dans le champ.
        case unchanged
        /// Demande annulée (Échap, ✕) ou remplacée par une autre : rien n'est écrit.
        case cancelled
        /// L'heure du rappel manque ou n'est pas sûre (décision 8) : la barre
        /// montre les choix (`NoteStore.reminderChoice`), rien n'est écrit, le
        /// brouillon reste dans le champ.
        case asking
        /// Rédaction demandée (décision 11) : l'aperçu s'ouvre
        /// (`NoteStore.writingPreview`), rien n'est écrit sans un choix.
        case previewing
    }

    /// Ce qu'une demande de rédaction a donné, montré avant toute écriture.
    /// En mémoire seulement ; jamais pour une note du coffre.
    struct WritingPreview: Identifiable, Equatable {
        enum State: Equatable {
            case generating
            case ready(WritingFeature.Result)
            case failed(String)
            /// Apple Intelligence a échoué ; le serveur JEV n'a rien reçu. Il ne
            /// reçoit la note que sur « Envoyer au serveur JEV ».
            case deviceFailed(String)
        }

        let id = UUID()
        let request: WritingRequest
        let question: String
        let noteID: Int64
        let noteUUID: String
        let noteTitle: String
        /// Le texte de la note au moment de la demande : « Remplacer » refuse s'il a changé depuis.
        let originalContent: String
        /// Le texte envoyé au moteur (sans en-tête ni lignes de pilotage).
        let sentText: String
        var state: State
        /// Pourquoi un choix n'a rien écrit (la note a changé…), l'aperçu restant ouvert.
        var notice: String?
        /// L'entrée du journal ⌘K de la demande (décision 13), nil s'il est coupé.
        var journalID: String?
    }

    enum WritingChoice: Equatable {
        case replace
        case insertBelow
    }

    /// Rappel en attente d'une heure : la question, et d'où venait la demande.
    /// En mémoire seulement ; une demande faite depuis une note du coffre n'en a jamais.
    struct ReminderChoice: Equatable, Identifiable {
        let id = UUID()
        let question: String
        let originNoteID: Int64
        /// Vérifié au rechargement des notes : une autre base peut réutiliser l'id.
        var originUUID = ""
        let ask: ReminderQuestion
        /// L'entrée du journal ⌘K de la demande, nil s'il est coupé.
        var journalID: String?
    }

    /// Ce que l'application d'un mode a fait : le détail affiché, et si une note a changé.
    struct Outcome: Equatable {
        let detail: String
        let wroteNote: Bool
        /// Rien n'est écrit : l'app demande l'heure du rappel.
        var asks = false

        static func wrote(_ detail: String) -> Outcome { Outcome(detail: detail, wroteNote: true) }
        static func unchanged(_ detail: String) -> Outcome { Outcome(detail: detail, wroteNote: false) }
        static let asking = Outcome(detail: "", wroteNote: false, asks: true)
    }

    /// Arrêt avant d'écrire : demande annulée (`outcome == nil`) ou note devenue inaccessible.
    private struct Stop: Error {
        let outcome: Outcome?
    }

    /// Titre exact de la note qui reçoit les demandes non reconnues (décision 4).
    nonisolated static let inboxTitle = "Boîte de réception"

    /// Mode proposé par un modèle pour une demande notée dans la Boîte de
    /// réception : jamais appliqué sans « Appliquer : … ».
    struct Suggestion: Equatable, Sendable {
        let mode: NoteMode
        let source: RouteSource

        var buttonLabel: String { "Appliquer : \(mode.label)" }
    }

    /// Ce qu'une action de la barre a changé, pour l'annuler. En mémoire
    /// seulement : sur disque, ce texte de note sortirait du format scellé du coffre.
    /// Seules les notes que l'action a elle-même écrites ou créées y figurent
    /// (relevées là où elle écrit) : une note changée par une synchro entre-temps
    /// n'est jamais défaite.
    struct BarAction: Equatable {
        /// Lie les boutons d'un toast à l'action pour laquelle il s'est affiché.
        let id = UUID()
        /// La note d'où venait la demande (rouverte après l'annulation).
        let originNoteID: Int64
        let question: String
        /// Note modifiée → texte d'avant et texte écrit par l'action.
        var edited: [Int64: Edit] = [:]
        /// Note créée → ce que l'action a écrit (texte, titre, épingle, archive).
        var created: [Int64: Created] = [:]
        /// Notes dont l'action a armé l'alarme.
        var armedTimers: [String] = []
        /// La demande est allée dans la Boîte de réception ; un modèle propose ce mode.
        var suggestion: Suggestion?
        var wentToInbox = false
        /// Suggestion appliquée : l'annuler remet aussi la demande dans la Boîte de réception.
        var restoreToInbox = false
        /// L'entrée du journal ⌘K de la demande (décision 13), nil s'il est coupé.
        var journalID: String?

        struct Edit: Equatable {
            let before: String
            var after: String
        }

        struct Created: Equatable {
            var content: String
            var title: String
            var isPinned: Bool
            var archived: Bool
        }

        func touches(_ noteID: Int64) -> Bool { edited[noteID] != nil || created[noteID] != nil }

        var isEmpty: Bool { edited.isEmpty && created.isEmpty && armedTimers.isEmpty }
    }

    private unowned let noteStore: NoteStore
    private let routing = ModeRoutingFeature()
    private let localClassifier: (String) -> LocalModeClassifier.Decision?
    /// La dernière action de la barre, annulable.
    private(set) var lastAction: BarAction?
    /// L'action en cours d'écriture : chaque écriture de la barre s'y inscrit.
    private var pending: BarAction?
    private let mathEvaluator = MathEvaluator()
    private let converter: Converter
    private let formulas: FormulaDraftFeature
    private let writer: WritingFeature
    /// La rédaction en cours (aperçu ouvert) ; annulée par Échap / « Annuler ».
    private(set) var writingTask: Task<Void, Never>?
    /// Transport vers JEV : le vrai réseau, remplacé dans les tests (jamais de serveur réel).
    private let transport: JEVTransport
    private let now: () -> Date
    /// Numéro de la dernière demande : une demande annulée ou remplacée n'écrit plus rien.
    private var generation = 0
    /// Journal local des demandes (décision 13) : ne note rien tant qu'il est coupé.
    let journal: CommandJournal

    init(
        noteStore: NoteStore,
        converter: Converter = Converter(),
        formulas: FormulaDraftFeature = FormulaDraftFeature(),
        writer: WritingFeature = WritingFeature(),
        transport: JEVTransport = URLSessionJEVTransport(),
        now: @escaping () -> Date = Date.init,
        localClassifier: @escaping (String) -> LocalModeClassifier.Decision? = { LocalModeClassifier.shared.classify($0) },
        journal: CommandJournal? = nil
    ) {
        self.noteStore = noteStore
        self.journal = journal ?? .shared
        self.localClassifier = localClassifier
        self.converter = converter
        self.formulas = formulas
        self.writer = writer
        self.transport = transport
        self.now = now
    }

    private var notes: [Note] {
        get { noteStore.notes }
        set { noteStore.notes = newValue }
    }

    private var archivedNotes: [Note] {
        get { noteStore.archivedNotes }
        set { noteStore.archivedNotes = newValue }
    }

    private var currentNote: Note? {
        noteStore.currentNote
    }

    // MARK: - Routage de mode

    @discardableResult
    func routeQuestion(_ question: String) async -> RouteResult {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unchanged }
        guard let note = currentNote, let noteID = note.id else {
            noteStore.aiStatusMessage = "Aucune note courante sélectionnée."
            return .unchanged
        }
        // Une note sécurisée ne sort jamais de l'appareil, même la demande ;
        // elle n'est pas non plus notée dans le journal ⌘K (rien n'est appelé ici).
        guard !note.isVault else {
            noteStore.aiStatusMessage = "Note sécurisée : la barre de commande et l'IA n'y ont pas accès."
            return .unchanged
        }

        generation += 1
        let request = generation
        noteStore.reminderChoice = nil
        noteStore.isAIProcessing = true
        defer { if request == generation { noteStore.isAIProcessing = false } }

        // 1. Les règles du code décident : aucun modèle n'est appelé quand
        // l'une d'elles reconnaît la demande (un lien seul compris, décision 15).
        if let rule = CommandRule.match(trimmed, now: now()) {
            if rule == .writing {
                // Rédaction coupée : la phrase va dans la Boîte de réception, sans modèle.
                guard WritingFeature.isEnabled else {
                    noteStore.lastRoute = ModeDecision(mode: .plain, source: .motsCles)
                    let outcome = recordAction(originNoteID: noteID, question: trimmed) { appendToInbox(trimmed) }
                    let entry = log(trimmed, .inbox, rule: rule, wrote: outcome.wroteNote)
                    if outcome.wroteNote { lastAction?.journalID = entry }
                    noteStore.aiStatusMessage = outcome.wroteNote ? WritingFeature.disabledInboxMessage : outcome.detail
                    return outcome.wroteNote ? .applied : .unchanged
                }
                let result = startWriting(trimmed, noteID: noteID)
                let entry = log(trimmed, result == .previewing ? .writing : .rule, rule: rule, wrote: false)
                if result == .previewing { noteStore.writingPreview?.journalID = entry }
                return result
            }
            let decision = ModeDecision(mode: rule.mode, source: .motsCles)
            noteStore.lastRoute = decision
            // Le serveur (et donc le trousseau) n'est lu que pour rédiger une formule.
            let server = rule == .math ? Self.currentServer() : nil
            guard let outcome = await perform(decision: decision, question: trimmed, noteID: noteID, request: request,
                                              server: server) else {
                log(trimmed, .cancelled, rule: rule, wrote: false)
                return .cancelled
            }
            if outcome.asks {
                noteStore.reminderChoice?.journalID = log(trimmed, .asks, rule: rule, wrote: false)
                return .asking
            }
            let entry = log(trimmed, .rule, rule: rule, wrote: outcome.wroteNote)
            if outcome.wroteNote { lastAction?.journalID = entry }
            noteStore.aiStatusMessage = Self.message(for: decision, detail: outcome.detail)
            return outcome.wroteNote ? .applied : .unchanged
        }

        // 2. Aucune règle : un modèle peut suggérer un mode (JEV seulement si
        // le réglage le permet), puis la demande est notée telle quelle dans
        // la Boîte de réception, jamais dans la note ouverte.
        let allowServer = UserDefaults.standard.bool(forKey: AISettingsKeys.sendUnrecognisedToJEV)
        let server = allowServer ? Self.currentServer() : nil
        // La note ouverte ne suggère rien : seuls les modèles suggèrent.
        let guess = await routing.route(question: trimmed, noteKeyword: nil, config: server,
                                        transport: transport, local: localClassifier)
        guard isCurrent(request) else {
            log(trimmed, .cancelled, rule: nil, wrote: false)
            return .cancelled
        }
        let suggestion = Self.suggestion(from: guess)
        noteStore.lastRoute = ModeDecision(mode: .plain, source: suggestion?.source ?? .motsCles, echec: guess.echec)
        let outcome = recordAction(originNoteID: noteID, question: trimmed) { appendToInbox(trimmed) }
        let entry = log(trimmed, .inbox, rule: nil, wrote: outcome.wroteNote, suggestion: suggestion)
        if outcome.wroteNote { lastAction?.journalID = entry }
        if outcome.wroteNote, suggestion != nil {
            lastAction?.suggestion = suggestion
        }
        noteStore.aiStatusMessage = Self.inboxMessage(detail: outcome.detail, suggestion: outcome.wroteNote ? suggestion : nil,
                                                      echec: guess.echec)
        return outcome.wroteNote ? .applied : .unchanged
    }

    // MARK: - Journal ⌘K (décision 13)

    /// Note la demande dans le journal local, s'il est activé. La demande vient
    /// toujours d'une note hors coffre (`routeQuestion` refuse les autres
    /// avant) ; la garde est redite ici. Interne pour que les tests l'atteignent.
    @discardableResult
    func log(_ text: String, _ outcome: CommandJournal.Outcome, rule: CommandRule?, wrote: Bool,
                     suggestion: Suggestion? = nil) -> String? {
        journal.record(text, outcome: outcome, rule: rule?.rawValue, wrote: wrote,
                       suggestion: suggestion.map(Self.journalSuggestion), fromVault: currentNote?.isVault ?? true)
    }

    nonisolated static func journalSuggestion(_ suggestion: Suggestion) -> CommandJournal.Suggestion {
        CommandJournal.Suggestion(mode: suggestion.mode.rawValue, source: suggestion.source == .jev ? "jev" : "local")
    }

    /// Un modèle qui répond « texte » (ou rien) ne suggère rien ; les
    /// mots-clés ne sont pas un modèle et ne suggèrent rien non plus.
    nonisolated static func suggestion(from decision: ModeDecision) -> Suggestion? {
        guard decision.source != .motsCles else { return nil }
        switch decision.mode {
        case .plain, .vault: return nil
        default: return Suggestion(mode: decision.mode, source: decision.source)
        }
    }

    nonisolated static func inboxMessage(detail: String, suggestion: Suggestion?, echec: String?) -> String {
        var message = detail
        if let suggestion {
            message += " Suggestion (\(suggestion.source.label)) : \(suggestion.mode.label)."
        }
        if let echec { message += " (JEV : \(echec))" }
        return message
    }

    // MARK: - Boîte de réception

    /// Ajoute la demande, comme un nouveau paragraphe, à la note « Boîte de
    /// réception » (créée au besoin, en texte). Jamais une note du coffre,
    /// archivée ou minuteur ; la note ouverte reste ouverte.
    private func appendToInbox(_ text: String) -> Outcome {
        if var inbox = notes.first(where: Self.isInbox) {
            let before = inbox.content
            inbox.content = Self.inboxContent(appending: text, to: inbox.content)
            save(inbox, before: before)
            return .wrote("Ajouté à la \(Self.inboxTitle).")
        }
        guard let created = noteStore.createNoteKeepingSelection(content: Self.inboxContent(appending: text, to: "")) else {
            return .unchanged("Création de la note « \(Self.inboxTitle) » impossible — rien n'est écrit.")
        }
        didCreate(created.id)
        return .wrote("Ajouté à la \(Self.inboxTitle) (note créée).")
    }

    nonisolated static func isInbox(_ note: Note) -> Bool {
        !note.isVault && !note.archived && !note.isDeleted && note.keyword.isEmpty
            && note.effectiveTitle == inboxTitle
    }

    /// Le texte en nouveau paragraphe. Une note vide reçoit d'abord le titre
    /// en première ligne : la demande ne peut pas devenir un en-tête de mode
    /// (« code », « list: … »).
    nonisolated static func inboxContent(appending text: String, to content: String) -> String {
        var base = content
        while let last = base.last, last.isWhitespace { base.removeLast() }
        if base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { base = inboxTitle }
        return "\(base)\n\n\(text)"
    }

    // MARK: - Annuler

    /// Applique une décision en gardant ce qu'elle change, pour « Annuler ».
    private func perform(decision: ModeDecision, question: String, noteID: Int64, request: Int,
                         server: JEVConfig?) async -> Outcome? {
        pending = BarAction(originNoteID: noteID, question: question)
        defer { pending = nil }
        let outcome = await apply(decision: decision, question: question, noteID: noteID, request: request, server: server)
        if let outcome, outcome.wroteNote, let action = pending, !action.isEmpty { lastAction = action }
        return outcome
    }

    private func recordAction(originNoteID: Int64, question: String, _ write: () -> Outcome) -> Outcome {
        pending = BarAction(originNoteID: originNoteID, question: question)
        pending?.wentToInbox = true
        defer { pending = nil }
        let outcome = write()
        if outcome.wroteNote, let action = pending, !action.isEmpty { lastAction = action }
        return outcome
    }

    private func live(_ id: Int64) -> Note? {
        (notes + archivedNotes).first { $0.id == id }
    }

    /// Écrit la note et inscrit, pour « Annuler », le texte d'avant et celui écrit.
    private func save(_ note: Note, before: String) {
        noteStore.updateNote(note)
        guard let id = note.id else { return }
        record(edit: id, before: before)
    }

    private func record(edit id: Int64, before: String) {
        guard pending != nil, let written = live(id), !written.isVault else { return }
        if pending?.created[id] != nil {
            pending?.created[id]?.content = written.content
        } else if pending?.edited[id] != nil {
            pending?.edited[id]?.after = written.content
        } else {
            pending?.edited[id] = .init(before: before, after: written.content)
        }
    }

    private func didCreate(_ id: Int64?) {
        guard pending != nil, let id, let note = live(id), !note.isVault else { return }
        pending?.created[id] = .init(content: note.content, title: note.title, isPinned: note.isPinned, archived: note.archived)
    }

    /// La raison de refuser l'annulation, nil si elle est possible.
    private func undoBlocker(_ action: BarAction) -> String? {
        noteStore.flushPendingSaves()
        for (id, edit) in action.edited {
            guard let note = live(id), !note.isVault, note.content == edit.after else {
                return "La note a changé depuis l'action : rien n'est annulé."
            }
        }
        for (id, written) in action.created {
            if let note = live(id), note.isVault || note.content != written.content || note.title != written.title
                || note.isPinned != written.isPinned || note.archived != written.archived {
                return "La note créée par l'action a changé depuis : rien n'est annulé."
            }
        }
        return nil
    }

    /// Défait les écritures de l'action (sans toucher à la sélection).
    private func revert(_ action: BarAction) {
        for uuid in action.armedTimers { TimerRegistry.shared.discard(noteUUID: uuid) }
        for (id, edit) in action.edited {
            guard var note = live(id) else { continue }
            // Une note vide devenue minuteur redevient vide : son minuteur part avec.
            if Note(content: edit.after).keyword == NoteMode.timer.rawValue { TimerRegistry.shared.discard(noteUUID: note.uuid) }
            note.content = edit.before
            noteStore.updateNote(note)
        }
        for id in action.created.keys {
            if let note = live(id) { noteStore.deleteNote(note) }
        }
    }

    /// Défait la dernière action de la barre si les notes qu'elle a écrites
    /// n'ont pas changé depuis : texte rendu, note créée supprimée, alarme
    /// désarmée (un rappel disparaît avec sa ligne). Sinon rien n'est touché.
    /// `expected` : l'action pour laquelle le bouton s'est affiché ; une autre
    /// action survenue depuis n'est pas défaite par un vieux bouton.
    @discardableResult
    func undoLastAction(expected: UUID? = nil) -> String {
        guard let action = lastAction else { return "Aucune action de la barre à annuler." }
        if let expected, expected != action.id { return Self.staleActionMessage }
        if let blocker = undoBlocker(action) { return blocker }
        lastAction = nil
        revert(action)
        journal.mark(action.journalID, .annuler)
        var message = action.wentToInbox ? "Ajout à la \(Self.inboxTitle) annulé." : "Action de la barre annulée."
        if action.restoreToInbox {
            _ = appendToInbox(action.question) // hors de toute action : pas inscrit
            message += " La demande est remise dans la \(Self.inboxTitle)."
        }
        noteStore.selectNote(id: action.originNoteID)
        return message
    }

    nonisolated static let staleActionMessage = "Cette action n'est plus la dernière : rien n'est fait."

    /// La note est passée au coffre : l'action qui la touche est oubliée, son
    /// texte ne reste pas en mémoire en clair.
    func forgetAction(touching noteID: Int64) {
        if noteStore.writingPreview?.noteID == noteID { cancelWriting() }
        if lastAction?.touches(noteID) == true { lastAction = nil }
        if pending?.touches(noteID) == true { pending?.edited[noteID] = nil; pending?.created[noteID] = nil }
    }

    /// « Appliquer : … » : applique le mode suggéré à la note d'où venait la
    /// demande, puis, seulement si une note a été écrite, retire la demande
    /// de la Boîte de réception. Sinon elle y reste, et le message dit pourquoi.
    func applySuggestion(expected: UUID? = nil) async -> RouteResult {
        guard !noteStore.isAIProcessing else { return .cancelled }
        guard let action = lastAction, let suggestion = action.suggestion else {
            noteStore.aiStatusMessage = "Aucune suggestion à appliquer."
            return .unchanged
        }
        if let expected, expected != action.id {
            noteStore.aiStatusMessage = Self.staleActionMessage
            return .unchanged
        }
        if undoBlocker(action) != nil {
            noteStore.aiStatusMessage = "La \(Self.inboxTitle) a changé depuis : la suggestion n'est pas appliquée."
            return .unchanged
        }
        guard let origin = live(action.originNoteID), !origin.isVault else {
            noteStore.aiStatusMessage = "La note de la demande n'est plus là : la suggestion n'est pas appliquée."
            return .unchanged
        }
        generation += 1
        let request = generation
        noteStore.isAIProcessing = true
        defer { if request == generation { noteStore.isAIProcessing = false } }
        let decision = ModeDecision(mode: suggestion.mode, source: suggestion.source)
        noteStore.lastRoute = decision
        let server = suggestion.mode == .math ? Self.currentServer() : nil
        guard let outcome = await perform(decision: decision, question: action.question, noteID: action.originNoteID,
                                          request: request, server: server) else {
            return .cancelled
        }
        // L'heure manque : la question s'affiche, la demande reste dans la Boîte de réception.
        if outcome.asks { return .asking }
        var detail = outcome.detail
        if outcome.wroteNote {
            journal.mark(action.journalID, .appliquer)
            if lastAction?.id != action.id { lastAction?.journalID = action.journalID }
        }
        if outcome.wroteNote, lastAction?.id != action.id {
            if undoBlocker(action) == nil {
                revert(action)
                lastAction?.restoreToInbox = true
            } else {
                detail += " (La \(Self.inboxTitle) a changé : la demande y reste.)"
            }
        } else if !outcome.wroteNote {
            detail += " La demande reste dans la \(Self.inboxTitle)."
        }
        noteStore.aiStatusMessage = Self.message(for: decision, detail: detail)
        return outcome.wroteNote ? .applied : .unchanged
    }

    /// Échap ou ✕ pendant l'attente : la demande en cours n'écrira rien,
    /// même si sa réponse arrive plus tard.
    func cancelPendingRoute() {
        generation += 1
        noteStore.isAIProcessing = false
    }

    // MARK: - Rédaction (décision 11)

    /// « traduis en anglais », « résume », « réécris plus court », « corrige
    /// les fautes » : le texte utile de la note part vers le moteur (Apple
    /// Intelligence d'abord, JEV ensuite s'il est activé), et l'aperçu montre
    /// le résultat. Rien n'est écrit ici.
    /// Interne (et non privée) pour que les tests l'atteignent sans la garde de `routeQuestion`.
    func startWriting(_ question: String, noteID: Int64) -> RouteResult {
        guard let request = WritingRequest.parse(question) else { return .unchanged }
        noteStore.lastRoute = ModeDecision(mode: .plain, source: .motsCles)
        guard WritingFeature.isEnabled else {
            noteStore.aiStatusMessage = WritingFeature.disabledMessage
            return .unchanged
        }
        noteStore.flushPendingSaves()
        guard let note = live(noteID), !note.isVault else {
            noteStore.aiStatusMessage = "Note sécurisée : la barre de commande et l'IA n'y ont pas accès."
            return .unchanged
        }
        if let refusal = WritingFeature.refusal(forKeyword: note.keyword) {
            noteStore.aiStatusMessage = refusal
            return .unchanged
        }
        let text = WritingFeature.parts(of: note.content, keyword: note.keyword).text
        if let refusal = WritingFeature.inputRefusal(text) {
            noteStore.aiStatusMessage = refusal
            return .unchanged
        }
        let server = Self.currentServer()
        guard writer.hasWriter(server: server) else {
            noteStore.aiStatusMessage = WritingFeature.noEngineMessage
            return .unchanged
        }
        cancelWriting()
        let preview = WritingPreview(request: request, question: question, noteID: noteID, noteUUID: note.uuid,
                                     noteTitle: note.effectiveTitle, originalContent: note.content, sentText: text,
                                     state: .generating)
        noteStore.writingPreview = preview
        let id = preview.id
        let writer = self.writer
        let transport = self.transport
        let engine = FormulaDraftFeature.preferredEngine
        writingTask = Task { [weak self] in
            let outcome = await writer.write(request, text: text, server: server, engine: engine, transport: transport)
            // Annulée (Échap, « Annuler ») ou remplacée : rien n'est montré, rien n'est écrit.
            guard let self, !Task.isCancelled, self.noteStore.writingPreview?.id == id else { return }
            switch outcome {
            case let .ok(result): self.noteStore.writingPreview?.state = .ready(result)
            case let .failed(message): self.noteStore.writingPreview?.state = .failed(message)
            case let .deviceFailed(message):
                // Le serveur pourrait essayer ; il ne reçoit rien sans ce choix.
                let server = AIStore.currentServer() != nil
                self.noteStore.writingPreview?.state = server ? .deviceFailed(message) : .failed(message)
            }
        }
        return .previewing
    }

    /// « Envoyer au serveur JEV », après l'échec d'Apple Intelligence : le
    /// seul chemin par lequel le texte de la note part au serveur quand
    /// l'appareil devait rédiger d'abord. `expected` : l'aperçu du bouton.
    func sendWritingToServer(expected: UUID) {
        guard let preview = noteStore.writingPreview, preview.id == expected,
              case .deviceFailed = preview.state else { return }
        guard let server = Self.currentServer() else {
            noteStore.writingPreview?.state = .failed(WritingFeature.noEngineMessage)
            return
        }
        noteStore.writingPreview?.state = .generating
        noteStore.writingPreview?.notice = nil
        let writer = self.writer
        let transport = self.transport
        let request = preview.request
        let text = preview.sentText
        writingTask?.cancel()
        writingTask = Task { [weak self] in
            let outcome = await writer.write(request, text: text, config: server, transport: transport)
            guard let self, !Task.isCancelled, self.noteStore.writingPreview?.id == expected else { return }
            switch outcome {
            case let .ok(result): self.noteStore.writingPreview?.state = .ready(result)
            case let .erreur(message): self.noteStore.writingPreview?.state = .failed(message)
            }
        }
    }

    /// Échap ou « Annuler » dans l'aperçu : la rédaction s'arrête, sa réponse
    /// tardive n'est ni montrée ni écrite.
    /// `byUser` : Échap ou « Annuler » de l'aperçu (noté « annuler » au journal ⌘K).
    func cancelWriting(byUser: Bool = false) {
        if byUser { journal.mark(noteStore.writingPreview?.journalID, .annuler) }
        writingTask?.cancel()
        writingTask = nil
        noteStore.writingPreview = nil
    }

    /// « Remplacer la note » ou « Insérer en dessous » : écrit le texte de
    /// l'aperçu dans la note de la demande, annulable comme toute action de la
    /// barre. Remplacer refuse si la note a changé pendant la rédaction.
    /// `expected` : l'aperçu dont vient le bouton.
    @discardableResult
    func applyWriting(_ choice: WritingChoice, expected: UUID) -> RouteResult {
        guard let preview = noteStore.writingPreview, preview.id == expected,
              case let .ready(result) = preview.state else { return .unchanged }
        noteStore.flushPendingSaves()
        guard let note = live(preview.noteID), note.uuid == preview.noteUUID, !note.isVault else {
            noteStore.writingPreview?.notice = "La note de la demande n'est plus là (ou est passée au coffre) : rien n'est écrit."
            return .unchanged
        }
        // La note a pu devenir minuteur ou calcul pendant la rédaction.
        if let refusal = WritingFeature.refusal(forKeyword: note.keyword) {
            noteStore.writingPreview?.notice = refusal.replacingOccurrences(of: "rien n'est envoyé", with: "rien n'est écrit")
            return .unchanged
        }
        let written: String?
        switch choice {
        case .replace:
            guard note.content == preview.originalContent else {
                noteStore.writingPreview?.notice = "La note a changé pendant la rédaction : rien n'est remplacé. « Insérer en dessous » ou « Copier » restent possibles."
                return .unchanged
            }
            written = WritingFeature.replaced(content: note.content, keyword: note.keyword, with: result.text)
        case .insertBelow:
            written = WritingFeature.inserted(content: note.content, adding: result.text)
        }
        guard let content = written else {
            noteStore.writingPreview?.notice = WritingFeature.modeChangeMessage
            return .unchanged
        }
        noteStore.writingPreview = nil
        writingTask = nil
        pending = BarAction(originNoteID: preview.noteID, question: preview.question)
        defer { pending = nil }
        var updated = note
        updated.content = content
        updated.detectKeyword()
        save(updated, before: note.content)
        if var action = pending, !action.isEmpty {
            action.journalID = preview.journalID
            lastAction = action
        }
        journal.mark(preview.journalID, .appliquer)
        let done = choice == .replace ? "note remplacée" : "texte inséré sous la note"
        noteStore.aiStatusMessage = "\(preview.request.label) par \(result.engine.label) — \(done). À relire."
        return .applied
    }

    /// Le compte rendu d'une réunion, écrit comme « Insérer en dessous » et
    /// annulable de la même façon. Rend pourquoi rien n'est écrit, ou nil.
    func insertMeetingReport(_ text: String, noteUUID: String) -> String? {
        guard let note = (notes + archivedNotes).first(where: { $0.uuid == noteUUID }), let id = note.id, !note.isVault else {
            return "La note de la réunion n'est plus là (ou est passée au coffre) : rien n'est écrit."
        }
        guard WritingFeature.refusal(forKeyword: note.keyword) == nil,
              let content = WritingFeature.inserted(content: note.content, adding: text) else {
            return "La note n'est plus une note de texte : rien n'est écrit. « Copier » reste possible."
        }
        pending = BarAction(originNoteID: id, question: "")
        defer { pending = nil }
        var updated = note
        updated.content = content
        updated.detectKeyword()
        save(updated, before: note.content)
        if let action = pending, !action.isEmpty { lastAction = action }
        return nil
    }

    // MARK: - Heure du rappel choisie (décision 8)

    /// Un choix de la question : le rappel est écrit et programmé comme un
    /// rappel tapé avec son heure, annulable comme toute action de la barre.
    /// `expected` : la question pour laquelle le bouton s'est affiché.
    func chooseReminderTime(_ date: Date, expected: UUID? = nil) async -> RouteResult {
        guard let choice = noteStore.reminderChoice else { return .cancelled }
        if let expected, expected != choice.id { return .cancelled }
        // Heure passée (la question est restée ouverte) : la question reste, pour en choisir une autre.
        guard date > now() else {
            noteStore.aiStatusMessage = "Cette heure est déjà passée : choisis-en une autre."
            return .unchanged
        }
        noteStore.reminderChoice = nil
        generation += 1
        let request = generation
        let decision = ModeDecision(mode: .timer, source: .motsCles)
        noteStore.lastRoute = decision
        pending = BarAction(originNoteID: choice.originNoteID, question: choice.question)
        defer { pending = nil }
        let outcome: Outcome
        do {
            let chosen: ReminderRequest = choice.ask.repeating.map { .repeating(at: date, text: choice.ask.text, rule: $0) }
                ?? .reminder(at: date, text: choice.ask.text)
            outcome = try applyReminder(chosen, noteID: choice.originNoteID, request: request)
        } catch let stop as Stop {
            guard let stopped = stop.outcome else { return .cancelled }
            outcome = stopped
        } catch {
            return .cancelled
        }
        if outcome.wroteNote, var action = pending, !action.isEmpty {
            action.journalID = choice.journalID
            lastAction = action
        }
        if outcome.wroteNote { journal.mark(choice.journalID, .appliquer) }
        noteStore.aiStatusMessage = Self.message(for: decision, detail: outcome.detail)
        return outcome.wroteNote ? .applied : .unchanged
    }

    /// Échap, ✕ ou une autre demande : la question disparaît, rien n'est créé.
    func dismissReminderChoice() {
        noteStore.reminderChoice = nil
    }

    /// « Mode X via source — détail », et la raison de l'échec du serveur
    /// quelle que soit la source qui a répondu à sa place.
    nonisolated static func message(for decision: ModeDecision, detail: String) -> String {
        var message = "Mode \(decision.mode.label) via \(decision.source.label) — \(detail)"
        if let echec = decision.echec {
            message += " (JEV : \(echec))"
        }
        return message
    }

    /// Fin de la dictée dans la barre : envoyer ce qui a été dit, sauf si la
    /// dictée a été abandonnée (✕, Échap) ou qu'une demande est déjà en cours.
    nonisolated static func shouldSubmitDictation(isListening: Bool, draft: String, isRouting: Bool, cancelled: Bool) -> Bool {
        !isListening && !cancelled && !isRouting && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func isCurrent(_ request: Int) -> Bool {
        request == generation && !Task.isCancelled
    }

    /// La note telle qu'elle est au moment d'écrire, relue par son id : le
    /// texte tapé pendant l'attente est gardé, et une demande faite depuis une
    /// note n'écrit jamais dans celle qu'on a ouverte depuis.
    private func liveNote(_ id: Int64, request: Int) throws -> Note {
        guard isCurrent(request) else { throw Stop(outcome: nil) }
        noteStore.flushPendingSaves()
        guard let note = (notes + archivedNotes).first(where: { $0.id == id }) else {
            throw Stop(outcome: .unchanged("La note a été supprimée pendant la demande : rien n'est écrit."))
        }
        guard !note.isVault else {
            throw Stop(outcome: .unchanged("La note est passée au coffre pendant la demande : rien n'est écrit."))
        }
        return note
    }

    /// Serveur JEV de la demande : nil si l'IA est coupée ou sans adresse.
    nonisolated static func currentServer() -> JEVConfig? {
        AIFeatureGate.isEnabled ? JEVClient.config() : nil
    }

    /// Nil : demande annulée, rien n'est écrit. `server` : la configuration
    /// déjà lue pour cette demande (sinon elle est lue ici).
    func apply(decision: ModeDecision, question: String, noteID: Int64, request: Int,
               server: JEVConfig? = AIStore.currentServer()) async -> Outcome? {
        do {
            switch decision.mode {
            case .math:
                return try await applyMath(question: question, noteID: noteID, request: request, server: server)
            case .list:
                return try await applyList(question: question, noteID: noteID, request: request)
            case .timer:
                if let reminder = ReminderRequest.parse(question, now: now()) {
                    return try applyReminder(reminder, noteID: noteID, request: request)
                }
                return try applyTimer(question: question, noteID: noteID, request: request)
            case .code:
                return try applyCode(question: question, noteID: noteID, request: request)
            case .plain, .vault:
                // Jamais appelé par la barre (une demande non reconnue va dans
                // la Boîte de réception) ; un rappel daté explicite reste un rappel.
                if let reminder = ReminderRequest.parse(question, now: now(), requireMarker: true) {
                    return try applyReminder(reminder, noteID: noteID, request: request)
                }
                return .unchanged("Aucun mode appliqué : note inchangée. AlphaNote sait calculer, faire une liste, un minuteur, un rappel daté ou passer la note en code.")
            }
        } catch let stop as Stop {
            return stop.outcome
        } catch {
            return nil
        }
    }

    // MARK: - Calcul

    /// Ordre : expression déjà écrite → conversion → formule rédigée par
    /// l'IA (seule exception au contrat JEV) → dernier recours déterministe.
    private func applyMath(question: String, noteID: Int64, request: Int, server: JEVConfig?) async throws -> Outcome {
        // TVA, dates, tailles, débits, images, timecode : la phrase est notée
        // telle quelle et la note la calcule (QuantityCalculator), sans IA.
        // Une TVA sans taux écrit reçoit le taux du réglage s'il n'est pas 21 %.
        let phrase = QuantityCalculator.cleanedQuestion(question)
        if QuantityCalculator(today: .current(now())).recognises(phrase) {
            let line = QuantityCalculator.commandLine(phrase, vatRate: MathSettings.vatRate, style: .system)
            return try writeMathBlock("\(line) =", noteID: noteID, request: request,
                                      done: "Calcul noté, résultat calculé par la note.")
        }
        if let expression = strictExpression(from: question) {
            return try writeMathBlock("\(expression) =", noteID: noteID, request: request,
                                      done: "Expression notée, résultat calculé par la note.")
        }

        if converter.convert(question) != nil {
            return try writeMathBlock(Self.conversionExpressionCandidate(from: question), noteID: noteID, request: request,
                                      done: "Conversion notée.")
        }

        // Devise sans taux en cache : la note affiche le résultat dès que les
        // taux arrivent. Aucune IA ne connaît un taux du jour.
        if Self.looksLikeCurrencyConversion(question) {
            let line = question.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "= "))
            return try writeMathBlock("\(line) =", noteID: noteID, request: request,
                                      done: "Conversion notée — le résultat s'affiche dès que les taux sont chargés.")
        }

        var draftFailure: String?
        if FormulaDraftFeature.isEnabled, formulas.hasDrafter(server: server) {
            switch await formulas.draft(question: question, server: server, engine: FormulaDraftFeature.preferredEngine,
                                        transport: transport) {
            case let .ok(draft):
                let origin = draft.model.map { "IA (\($0))" } ?? "IA"
                let header = "// \(String(question.prefix(80))) — formule proposée par l'\(origin), à vérifier"
                return try writeMathBlock(([header] + draft.lines).joined(separator: "\n"), noteID: noteID, request: request,
                                          done: "Formule rédigée par l'\(origin) et calculée par la note — vérifie-la.")
            case let .erreur(message):
                guard isCurrent(request) else { throw Stop(outcome: nil) }
                draftFailure = message
            }
        }

        if let expression = numericFragment(from: question) {
            return try writeMathBlock("\(expression) =", noteID: noteID, request: request,
                                      done: "Expression notée, résultat calculé par la note." + (draftFailure.map { " (\($0))" } ?? ""))
        }

        // L'échec de la rédaction (donnée manquante, formule rejetée…) est la raison utile.
        return .unchanged(draftFailure.map { "\($0) Note inchangée." } ?? "Aucune expression évaluable trouvée — note inchangée.")
    }

    private func writeMathBlock(_ block: String, noteID: Int64, request: Int, done: String) throws -> Outcome {
        let trimmed = block.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .unchanged("Rien à calculer — note inchangée.") }
        var updated = try liveNote(noteID, request: request)
        let before = updated.content

        if updated.keyword == "math" {
            updated.content += "\n\(trimmed)"
        } else if updated.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            updated.content = "math: Calcul\n\(trimmed)"
        } else {
            updated.content = "math: Calcul\n\(trimmed)\n\n\(updated.content)"
        }
        // Écriture faite ici : les résultats sont calculés tout de suite.
        // L'éditeur montre ensuite la note telle quelle, comme une version reçue.
        updated.content = MathInlineApplier.withResults(updated.content, evaluator: MathDocumentEvaluator(converter: converter))
        updated.detectKeyword()
        save(updated, before: before)
        return .wrote(done)
    }

    // MARK: - Listes

    /// Ce qu'une demande de liste fait à la note. Jamais d'écrasement : une
    /// note de texte garde son texte, les éléments vont dans une nouvelle note.
    enum ListEdit: Equatable {
        /// Nouveau texte de la note : liste complétée, ou note vide devenue liste.
        case update(String)
        /// La note n'est pas une liste : la liste va dans une nouvelle note.
        case newNote(String)
        /// La note entière passe en liste, chaque ligne gardée (comme « Mode › Liste »).
        case convert
        /// Rien à écrire, et pourquoi.
        case nothing(String)
    }

    nonisolated static func listEdit(question: String, content: String, keyword: String) -> ListEdit {
        let isList = keyword == "list"
        let isEmpty = content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isListConversionRequest(question) {
            if isList { return .nothing("La note est déjà une liste.") }
            return isEmpty ? .update("list") : .convert
        }
        let items = listItems(from: question)
        guard !items.isEmpty else {
            return .nothing("Aucun élément reconnu dans la demande — note inchangée. Exemple : « courses : pain, lait ».")
        }
        let body = items.map { "* \($0)" }.joined(separator: "\n")
        if isList {
            return .update(ListModeFormatter.normalizeForListMode(content: listWithHeader(content) + "\n" + body, forceListHeader: true))
        }
        let list = ListModeFormatter.normalizeForListMode(content: "list: \(listTitle(from: question))\n\(body)", forceListHeader: true)
        return isEmpty ? .update(list) : .newNote(list)
    }

    /// Recette lue sur une page : ajoutée sous son titre à une liste en
    /// cours, écrite dans une note vide, sinon dans une nouvelle note.
    nonisolated static func recipeEdit(title: String, ingredients: [String], url: URL, content: String, keyword: String) -> ListEdit {
        let body = ingredients.map { "* \($0)" }.joined(separator: "\n")
        // Source en fin de liste : l'aperçu de la note montre les ingrédients.
        let source = "// \(url.absoluteString)"
        if keyword == "list", !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .update(ListModeFormatter.normalizeForListMode(
                content: "\(listWithHeader(content))\n# \(title)\n\(body)\n\(source)", forceListHeader: true))
        }
        let block = ListModeFormatter.normalizeForListMode(content: "list: \(title)\n\(body)\n\(source)", forceListHeader: true)
        return content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .update(block) : .newNote(block)
    }

    private func applyList(question: String, noteID: Int64, request: Int) async throws -> Outcome {
        if let url = URLDetector.extractURLs(from: question).first {
            return try await applyRecipe(url: url, noteID: noteID, request: request)
        }
        let note = try liveNote(noteID, request: request)
        let wasEmpty = note.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return write(Self.listEdit(question: question, content: note.content, keyword: note.keyword), to: note,
                     updated: wasEmpty ? "Liste écrite dans la note." : "Éléments ajoutés à la liste.",
                     created: "Liste écrite dans une nouvelle note — la note ouverte reste intacte.")
    }

    /// Ingrédients lus dans les données structurées de la page (schema.org),
    /// sans IA. Une page sans recette structurée laisse la note intacte.
    private func applyRecipe(url original: URL, noteID: Int64, request: Int) async throws -> Outcome {
        let url = URLDetector.fetchable(original)
        let host = url.host?.replacingOccurrences(of: #"^www\."#, with: "", options: .regularExpression) ?? url.absoluteString
        let fetched = await RecipeIngredientExtractor.fetch(url)
        let note = try liveNote(noteID, request: request)
        switch fetched {
        case let .success(recipe):
            let read = "\(recipe.ingredients.count) ingrédient(s) lus sur \(host)"
            let edit = Self.recipeEdit(title: recipe.title ?? "Recette", ingredients: recipe.ingredients, url: url,
                                       content: note.content, keyword: note.keyword)
            return write(edit, to: note, updated: "\(read).", created: "\(read), dans une nouvelle note.")
        case let .failure(failure):
            return .unchanged("Recette illisible sur \(host) : \(failure.message) — note inchangée.")
        }
    }

    private func write(_ edit: ListEdit, to note: Note, updated: String, created: String) -> Outcome {
        switch edit {
        case let .update(content):
            var changed = note
            changed.content = content
            changed.detectKeyword()
            save(changed, before: note.content)
            return .wrote(updated)
        case let .newNote(content):
            guard noteStore.createNote(keyword: "list", content: content) else {
                return .unchanged("Création de la note impossible — rien n'est écrit.")
            }
            didCreate(currentNote?.id)
            return .wrote(created)
        case .convert:
            noteStore.setMode(.list, for: note)
            if let id = note.id { record(edit: id, before: note.content) }
            return .wrote("Note convertie en liste, chaque ligne gardée.")
        case let .nothing(reason):
            return .unchanged(reason)
        }
    }

    // MARK: - Minuteur et rappels

    private func applyTimer(question: String, noteID: Int64, request: Int) throws -> Outcome {
        guard let (timerType, totalSeconds) = KeywordIntentRouter.parseTimerRequest(question) else {
            return .unchanged(KeywordIntentRouter.unreadableTimerMessage(question))
        }
        // Une alarme sans heure dans la demande est créée à 7h sans être armée.
        let arms = timerType == .alarm && KeywordIntentRouter.armsAlarm(question)

        let content: String
        let label: String
        switch timerType {
        case .countdown:
            let min = totalSeconds / 60
            let sec = totalSeconds % 60
            content = "timer\ncountdown \(min):\(String(format: "%02d", sec))"
            label = sec == 0 ? "Minuteur \(min) min" : min == 0 ? "Minuteur \(sec) sec" : "Minuteur \(min) min \(sec) sec"
        case .stopwatch:
            content = "timer\nstopwatch"
            label = "Chronomètre"
        case .alarm:
            let clock = TimerSession.clock(totalSeconds)
            content = "timer\nalarm \(clock)"
            label = "Alarme \(clock)"
        }

        // Note vide (ouverte pour la demande) : elle devient le minuteur, au
        // lieu d'en créer une autre et de laisser une note vide derrière.
        let note = try liveNote(noteID, request: request)
        if note.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var updated = note
            updated.content = content
            save(updated, before: note.content)
            if arms { armAlarm(totalSeconds, noteUUID: updated.uuid) }
            return .wrote(timerConfirmation(timerType, label: label, armed: arms))
        }
        guard noteStore.createNote(keyword: "timer", content: content) else {
            return .unchanged("Création impossible.")
        }
        didCreate(currentNote?.id)
        if arms, let created = currentNote { armAlarm(totalSeconds, noteUUID: created.uuid) }
        return .wrote(timerConfirmation(timerType, label: label, armed: arms))
    }

    /// Rappel daté : une ligne de rappel ordinaire (`Reminders`), sous le
    /// texte de la tâche, programmée comme celles de « Rappel… ». Une note
    /// vide le reçoit ; sinon il va dans une nouvelle note.
    private func applyReminder(_ reminder: ReminderRequest, noteID: Int64, request: Int) throws -> Outcome {
        switch reminder {
        case let .unreadable(reason):
            return .unchanged("\(reason) Rien n'est programmé.")
        case let .ask(question):
            // Rien n'est écrit : la barre demande l'heure (décision 8).
            let note = try liveNote(noteID, request: request)
            guard let id = note.id else { return .unchanged("Aucune note courante sélectionnée.") }
            noteStore.reminderChoice = ReminderChoice(question: pending?.question ?? question.text, originNoteID: id,
                                                      originUUID: note.uuid, ask: question)
            return .asking
        case let .alarm(clock, days):
            return try applyRepeatingAlarm(clock: clock, days: days, noteID: noteID, request: request)
        case let .reminder(at, text, stamp), let .repeating(at, text, _, stamp):
            var repeating: ReminderRepeat?
            if case let .repeating(_, _, rule, _) = reminder { repeating = rule }
            let line = Reminders.line(at: at, kinds: ReminderRequest.defaultKinds, repeating: repeating, stamp: stamp)
            let content = "\(text.isEmpty ? "Rappel" : text)\n\(line)"
            let note = try liveNote(noteID, request: request)
            if note.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                var updated = note
                updated.content = content
                save(updated, before: note.content) // programme aussi le rappel
            } else {
                guard noteStore.createNote(keyword: "", content: content) else {
                    return .unchanged("Création de la note impossible — rien n'est programmé.")
                }
                didCreate(currentNote?.id)
                if let created = currentNote { ReminderScheduler.shared.sync(note: created) }
            }
            let what = text.isEmpty ? "" : " : \(text)"
            // Notifications refusées : le rappel est écrit, mais ne s'affichera pas.
            let refused = ReminderScheduler.shared.notificationsAllowed == false
                ? " Mais les notifications d'AlphaNote sont refusées : autorise-les dans les réglages du système, sinon il ne s'affichera pas."
                : ""
            if let repeating {
                let end = repeating.untilText.map { ", \($0)" } ?? ""
                return .wrote("Rappel répété programmé, \(repeating.text)\(end), à partir du \(ReminderRequest.describe(at))\(what).\(refused)")
            }
            return .wrote("Rappel programmé \(ReminderRequest.describe(at))\(what).\(refused)")
        }
    }

    /// « réveille-moi tous les jours à 7h » : une note minuteur dont la ligne de
    /// réglage porte la répétition (« alarm 07:00 chaque jour »), armée tout de
    /// suite ; chaque appareil l'arme aussi d'après le texte, à la synchro.
    private func applyRepeatingAlarm(clock: Int, days: Set<Int>, noteID: Int64, request: Int) throws -> Outcome {
        let rule = days.count == 7 ? ReminderRepeat(rule: .days(1)) : ReminderRepeat(rule: .weekly(days))
        let time = TimerSession.clock(clock)
        let content = NoteStore.repeatingAlarmContent(clock: clock, days: days)
        let label = "Alarme \(time) \(rule.text)"
        let note = try liveNote(noteID, request: request)
        let uuid: String
        if note.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var updated = note
            updated.content = content
            save(updated, before: note.content)
            uuid = updated.uuid
        } else {
            guard noteStore.createNote(keyword: "timer", content: content), let created = currentNote else {
                return .unchanged("Création impossible.")
            }
            didCreate(created.id)
            uuid = created.uuid
        }
        pending?.armedTimers.append(uuid)
        TimerRegistry.shared.forgetDisarmed(uuid)
        TimerRegistry.shared.session(for: uuid, defaultMode: .alarm, defaultSeconds: clock).arm(alarmTime: clock, repeatDays: days)
        return .wrote("\(label) armée.")
    }

    /// Une alarme demandée est armée tout de suite : on n'attend pas qu'on
    /// appuie sur « Armer » pour qu'elle sonne.
    private func armAlarm(_ alarmTime: Int, noteUUID: String) {
        pending?.armedTimers.append(noteUUID)
        TimerRegistry.shared
            .session(for: noteUUID, defaultMode: .alarm, defaultSeconds: alarmTime)
            .arm(alarmTime: alarmTime)
    }

    private func timerConfirmation(_ type: KeywordIntentRouter.TimerType, label: String, armed: Bool) -> String {
        guard type == .alarm else { return "\(label) créé." }
        return armed ? "\(label) armée." : "\(label) créée, pas armée : la demande ne donne pas d'heure. Règle-la, puis Armer."
    }

    // MARK: - Code

    /// AlphaNote n'écrit pas de code : le mode code n'affiche que la note
    /// elle-même comme du code, quand la demande en parle ou qu'elle est vide.
    private func applyCode(question: String, noteID: Int64, request: Int) throws -> Outcome {
        var updated = try liveNote(noteID, request: request)
        let before = updated.content
        guard updated.keyword != "code" else {
            return .unchanged("La note est déjà en code.")
        }
        let isEmpty = updated.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard isEmpty || Self.asksToShowNoteAsCode(question) else {
            return .unchanged("AlphaNote n'écrit pas de code : note inchangée. Pour afficher cette note comme du code : « passe cette note en code ».")
        }
        updated.content = isEmpty ? "code" : "code\n\(updated.content)"
        updated.detectKeyword()
        save(updated, before: before)
        return .wrote(isEmpty ? "Note passée en code — AlphaNote n'écrit pas le code lui-même." : "Note convertie en code.")
    }

    nonisolated static func asksToShowNoteAsCode(_ question: String) -> Bool {
        refersToNote(question) || folded(question).range(of: #"(?<![\p{L}])(?:en|mode)\s+code(?![\p{L}])"#, options: .regularExpression) != nil
    }

    // MARK: - Recherche sémantique

    /// `includeArchived` : vrai seulement là où les archives sont affichées
    /// avec les résultats (iOS) ; ailleurs, une note archivée prendrait une
    /// place parmi les résultats sans jamais être montrée.
    func semanticSearch(query: String, includeArchived: Bool) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            noteStore.semanticSearchResults = []
            return
        }
        let candidates = includeArchived ? notes + archivedNotes : notes
        noteStore.semanticSearchResults = await SemanticSearchFeature().search(query: trimmed, notes: candidates, topK: 6)
    }

    // MARK: - Helpers déterministes

    /// Minuscules, sans accents, apostrophe droite.
    nonisolated static func folded(_ text: String) -> String {
        text.replacingOccurrences(of: "’", with: "'")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
            .lowercased()
    }

    /// La demande parle de la note elle-même : « cette note », « ce texte », « ça ».
    nonisolated static func refersToNote(_ question: String) -> Bool {
        folded(question).range(
            of: #"(?<![\p{L}])(?:(?:cette|cet|ce|la|ma|mon|le)\s+(?:note|texte|contenu)|ca|cela|ceci)(?![\p{L}])"#,
            options: .regularExpression
        ) != nil
    }

    /// « transforme cette note en liste », « mets ça en liste », « en liste » :
    /// la note entière, pas des éléments à ajouter.
    nonisolated static func isListConversionRequest(_ question: String) -> Bool {
        let text = folded(question).trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: #"(?<![\p{L}])(?:liste|checklist|check-list|todo|to-do)(?![\p{L}])"#, options: .regularExpression) != nil,
              !text.contains(":"), !text.contains(",") else { return false }
        if refersToNote(text) { return true }
        return text.range(
            of: #"^(?:(?:passe|passer|mets|met|mettre|transforme|transformer|convertis|convertir|change|changer|bascule|formate)\s+)?(?:en\s+|mode\s+|sous\s+forme\s+de\s+)?(?:une\s+)?(?:liste|checklist|check-list|todo|to-do)(?:\s+(?:stp|svp|a\s+puces))?[\s.!]*$"#,
            options: .regularExpression
        ) != nil
    }

    nonisolated private static let leadVerb = #"^\s*(?:fais|fait|faire|cr[ée]e|cr[ée]er|cree|creer|donne|g[ée]n[èe]re|genere|ajoute|ajouter|rajoute|mets|met|mettre|note|noter|[ée]cris|ecris|[ée]crire|pr[ée]pare|prepare|pr[ée]parer|ach[èe]te|achete|acheter)(?:[- ]?moi)?\s+"#
    nonisolated private static let leadList = #"^\s*(?:(?:une?|la|ma|mes|les|des|nos|notre|cette)\s+)?(?:liste|checklist|check-list|todo|to-do|courses|t[âa]ches)(?:\s+(?:de|des|du|pour)\s+(?:courses|t[âa]ches|choses\s+[àa]\s+faire|ingr[ée]dients))?(?![\p{L}])"#
    nonisolated private static let leadDestination = #"^\s*(?:à|a|dans|sur)\s+(?:ma|mes|la|le|les|notre|nos|une?)\s+(?:liste|checklist|todo|to-do|courses)(?![\p{L}])"#

    /// Éléments d'une demande de liste. Après « : », « avec » ou
    /// « contenant », la suite seulement ; sinon la phrase d'appel (verbe,
    /// « -moi », « une liste de courses »…) est retirée en entier. S'il ne
    /// reste rien d'énumérable (« une checklist pour le tournage »), aucun.
    nonisolated static func listItems(from text: String) -> [String] {
        var raw = text.replacingOccurrences(of: "’", with: "'")
        if let colon = raw.firstIndex(of: ":") {
            raw = String(raw[raw.index(after: colon)...])
        } else if let range = raw.range(of: #"(?i)(?<![\p{L}])(?:avec|contenant)(?![\p{L}])"#, options: .regularExpression) {
            raw = String(raw[range.upperBound...])
        } else {
            raw = raw.replacingOccurrences(of: leadVerb, with: "", options: [.regularExpression, .caseInsensitive])
            let withoutList = raw.replacingOccurrences(of: leadList, with: "", options: [.regularExpression, .caseInsensitive])
            if withoutList != raw {
                raw = withoutList.trimmingCharacters(in: .whitespacesAndNewlines)
                let enumerates = raw.range(of: #"(?i)[,;|]|\s+et\s+"#, options: .regularExpression) != nil
                let qualifier = #"(?i)^(?:(?:de|du|des|pour|à|a|sur)(?![\p{L}])|d')"#
                if raw.range(of: qualifier, options: .regularExpression) != nil {
                    // « liste de pain, lait » : des éléments ; « liste des tâches de demain » : un titre.
                    guard enumerates else { return [] }
                    raw = raw.replacingOccurrences(of: #"(?i)^(?:(?:de|du|des)(?![\p{L}])|d')\s*"#, with: "", options: .regularExpression)
                }
            }
            raw = raw.replacingOccurrences(of: leadDestination, with: "", options: [.regularExpression, .caseInsensitive])
        }

        let cleaned = raw
            // « … à mes courses », « … dans la liste » : la destination, pas un élément.
            .replacingOccurrences(of: #"(?i)\s+(à|a|dans|sur|pour)\s+(ma|mes|la|le|les|notre|nos|une?)\s+(liste|checklist|todo|to-do|courses)\b.*$"#,
                                  with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[;|]+"#, with: ",", options: .regularExpression)
            .replacingOccurrences(of: #"\s+et\s+"#, with: ", ", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let parts = cleaned
            .components(separatedBy: ",")
            .map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            }
            .filter { part in
                guard part.count >= 2 else { return false }
                let folded = part.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                if folded.hasPrefix("je veux") || folded.hasPrefix("stp") || folded.hasPrefix("svp") {
                    return false
                }
                return true
            }

        return Array(NSOrderedSet(array: parts)) as? [String] ?? parts
    }

    /// Titre générique, comme Android : la demande entière ferait un titre bavard.
    nonisolated static func listTitle(from question: String) -> String {
        let lower = question.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        if lower.contains("course") { return "Courses" }
        if lower.contains("ingredient") { return "Ingrédients" }
        if lower.contains("tache") || lower.contains("todo") { return "Tâches" }
        return "Liste"
    }

    /// La note entière (en-tête compris) : les nouveaux éléments s'ajoutent à
    /// la suite, ils ne remplacent pas la liste existante.
    nonisolated static func ensureListHeader(_ note: Note) -> String {
        listWithHeader(note.content)
    }

    nonisolated static func listWithHeader(_ content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = trimmed.components(separatedBy: .newlines).first ?? ""
        return ListModeFormatter.isListHeader(first) ? trimmed : "list\n\(trimmed)"
    }

    /// « 100 USD to EUR », « $100 en eur », « 50 € to usd » : une conversion de devises,
    /// même sans taux en cache (comme Android, `Converter.looksLikeCurrencyConversion`).
    /// Un mot de trois lettres qui n'est pas une devise (« abc ») n'en est pas une.
    nonisolated static func looksLikeCurrencyConversion(_ question: String) -> Bool {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = currencyQuestion.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
        else { return false }
        func group(_ index: Int) -> String {
            let range = match.range(at: index)
            return range.location == NSNotFound ? "" : (text as NSString).substring(with: range)
        }
        func isCurrency(_ token: String) -> Bool {
            token.count == 1 || CurrencyRateService.knownCodes.contains(token.uppercased())
        }
        let target = group(3)
        guard isCurrency(target) else { return false }
        let leading = group(1), trailing = group(2)
        return !leading.isEmpty || (!trailing.isEmpty && isCurrency(trailing))
    }

    nonisolated private static let currencyQuestion = try! NSRegularExpression(
        pattern: #"^([$€£¥]?)\s*[-+]?[0-9]+(?:[.,][0-9]+)?\s*([A-Za-z]{3}|[$€£¥])?\s+(?:to|in|en)\s+([A-Za-z]{3}|[$€£¥])\s*=?$"#,
        options: [.caseInsensitive]
    )

    /// La demande, débarrassée des mots d'appel, est déjà une expression
    /// complète : aucun mot inconnu (l'évaluateur les ignorerait en silence,
    /// « aire d'un cercle de rayon 3 » donnerait 3).
    private func strictExpression(from question: String) -> String? {
        let stripped = question
            .replacingOccurrences(of: #"(?i)\b(calcule|calcul|combien|resultat|résultat|donne|fait|font)\b"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "?", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty,
              stripped.rangeOfCharacter(from: .decimalDigits) != nil,
              mathEvaluator.evaluate(stripped) != nil else { return nil }
        // « 3 x 12 » : x entre deux nombres est le signe de multiplication,
        // comme pour l'évaluateur — ce n'est pas un mot.
        let words = stripped
            .replacingOccurrences(of: Self.timesSign, with: " * ", options: .regularExpression)
            .components(separatedBy: CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: "_")).inverted)
            .filter { $0.first?.isLetter == true || $0.first == "_" }
        // « of » fait partie de la syntaxe de l'évaluateur (« 50% of 200 »).
        guard words.allSatisfy({ MathEvaluator.isKnownName($0) || $0.lowercased() == "of" }) else { return nil }
        return stripped
    }

    nonisolated private static let timesSign = #"(?<=[\d\)%])\s*[xX]\s*(?=[\d\(])"#

    /// Dernier recours sans IA : le premier fragment purement numérique qui
    /// contient un opérateur (« 12*8 stp » → « 12*8 », « 3 x 12 »).
    private func numericFragment(from question: String) -> String? {
        guard let range = question.range(of: #"[0-9\(][0-9\(\)\+\-\*\/\^\.\,\sxX×÷]*[0-9\)]"#, options: .regularExpression) else {
            return nil
        }
        let expression = String(question[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard expression.rangeOfCharacter(from: CharacterSet(charactersIn: "+-*/^xX×÷")) != nil,
              mathEvaluator.evaluate(expression) != nil else { return nil }
        return expression
    }

    /// Ligne écrite dans la note pour une conversion que le convertisseur a lue : la demande
    /// débarrassée des mots d'appel, terminée par « = » (sans quoi aucun résultat ne s'affiche).
    nonisolated static func conversionExpressionCandidate(from question: String) -> String {
        let pattern = #"[-+]?\d+(?:[.,]\d+)?\s*[a-zA-Z°"'\u00B2\u00B3]+\s*(?:to|in|en)\s*[a-zA-Z°"'\u00B2\u00B3]+"#
        if let range = question.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
            let expression = String(question[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !expression.isEmpty {
                return "\(expression) ="
            }
        }
        // « $100 to EUR », « 50 € en usd » : la demande est elle-même la conversion que le
        // convertisseur vient de lire ; une ligne sans « = » n'afficherait aucun résultat.
        let line = question.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "=?")))
        return "\(line) ="
    }
}
