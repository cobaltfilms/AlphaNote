import Foundation
import SwiftUI

/// Message transitoire affiché en bas de la fenêtre (routage de mode, sync…).
struct Toast: Equatable, Identifiable {
    let id = UUID()
    let text: String
    let symbol: String
    /// Boutons du message (barre ⌘K : « Annuler », « Appliquer : … »).
    var actions: [ToastAction] = []
}

/// Bouton d'un toast : ce qu'il fait est dans `NoteStore.perform(_:)`.
/// Chaque bouton porte l'identifiant de l'action pour laquelle il s'est
/// affiché : un vieux toast ne défait pas une action plus récente.
enum ToastAction: Equatable, Hashable {
    /// Défait la dernière action de la barre ⌘K.
    case undoBarAction(UUID)
    /// Applique le mode suggéré, puis retire la demande de la Boîte de réception.
    case applySuggestion(NoteMode, UUID)
    /// Retire le texte reconnu dans une image (décision 10).
    case undoImageText(UUID)
    /// Rend leur rayon d'avant aux notes qu'on vient de ranger.
    case undoFiling(UUID)

    var label: String {
        switch self {
        case .undoBarAction, .undoFiling: return "Annuler"
        case .undoImageText: return "Retirer le texte"
        case let .applySuggestion(mode, _): return "Appliquer : \(mode.label)"
        }
    }

    var isUndo: Bool {
        switch self {
        case .undoBarAction, .undoImageText, .undoFiling: return true
        case .applySuggestion: return false
        }
    }
}

@MainActor
final class NoteStore: ObservableObject {
    @Published var notes: [Note] = []
    @Published var archivedNotes: [Note] = []
    @Published var currentIndex: Int = 0 {
        didSet { trackOpenNote() }
    }

    // État IA — géré par AIStore, publié ici pour SwiftUI.
    @Published var isAIProcessing = false
    @Published var lastRoute: ModeDecision?
    @Published var aiStatusMessage: String?
    /// La barre ⌘K demande l'heure d'un rappel (décision 8) : ses choix.
    @Published var reminderChoice: AIStore.ReminderChoice?
    /// Rédaction demandée à la barre (décision 11) : l'aperçu, avant toute écriture.
    @Published var writingPreview: AIStore.WritingPreview?
    @Published var semanticSearchResults: [SemanticSearchHit] = []

    @Published var toast: Toast?

    /// Augmente quand la note ouverte disparaît au rechargement après une
    /// synchro (supprimée ou archivée sur un autre appareil) : l'éditeur
    /// iOS se ferme ; le Mac ouvre la note suivante.
    @Published private(set) var openNoteRemovedElsewhere = 0
    /// La dernière lecture des notes a échoué (base abîmée ou verrouillée) :
    /// la liste vide n'en dit rien.
    private var notesUnreadable = false

    /// uuid → rayon (choisi, ou proposé par `ThemeSorter`).
    /// Recalculé hors du fil principal après chaque changement.
    @Published private(set) var themeByUUID: [String: String] = [:]
    /// Ordre des rayons affichés : fixé à l'ouverture, il ne bouge pas sous le doigt.
    @Published private(set) var shelfOrder: [String] = []
    /// Note vide créée dans un rayon : elle y va dès la première frappe, pas
    /// avant (une note rangée n'est jamais vide, le nettoyage la garderait).
    @Published private(set) var pendingShelf: PendingShelf?
    /// Dernier rangement fait ici, pour « Annuler ».
    private var lastFiling: Filing?
    private var themeTask: Task<Void, Never>?

    /// Une note sécurisée attend le coffre (fermé ou sans mot de passe) : elle
    /// reste en mémoire, jamais écrite en clair. L'interface propose d'ouvrir.
    @Published var vaultNeedsUnlock = false
    var vaultKeyring = VaultKeyring.shared
    /// Dossier des pièces jointes (les tests le remplacent par un dossier temporaire).
    var attachmentsRoot: URL = NoteAttachments.rootDirectory
    /// Notes retenues en mémoire en attendant le coffre, par id.
    private var heldVaultNotes: [Int64: Note] = [:]
    /// Notes qui viennent d'entrer au coffre : après écriture de la version
    /// chiffrée, le journal SQLite est purgé de l'ancienne version en clair.
    private var journalPurgeAfterSave: Set<Int64> = []

    @AppStorage("archivedNoteIDs") private var legacyArchivedNoteIDsStorage: String = "[]"
    @AppStorage("archivedIDsMigratedToDatabase") private var archivedIDsMigratedToDatabase: Bool = false
    @AppStorage(AISettingsKeys.enabled) private var aiEnabled = false

    lazy var aiStore = AIStore(noteStore: self)

    /// Sauvegardes différées : une écriture SQLite par note au plus toutes les
    /// `saveDelay`, et jamais une par frappe.
    private var pendingNotes: [Int64: Note] = [:]
    private var pendingSaveTasks: [Int64: Task<Void, Never>] = [:]
    private let saveDelay: UInt64 = 400_000_000
    private var toastTask: Task<Void, Never>?

    var isAIEnabled: Bool { aiEnabled }

    var currentNote: Note? {
        guard !notes.isEmpty, currentIndex >= 0, currentIndex < notes.count else { return nil }
        return notes[currentIndex]
    }

    // MARK: - Chargement

    /// Lancement, synchro, import. Le texte des notes n'est jamais réécrit ici.
    func loadNotes() {
        migrateLegacyArchiveIDsIfNeeded()
        reloadKeepingOpenNote()
        dismissReminderChoiceIfOriginGone()
        reconcileTimers()
        let snapshot = notes + archivedNotes
        Task.detached(priority: .utility) {
            for note in snapshot where !note.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await SemanticSearchFeature().index(note: note)
            }
        }
    }

    /// Au lancement et après chaque synchro : chaque minuteur ou alarme en
    /// marche reprend vie, même si sa note n'est pas affichée ; celui d'une
    /// note supprimée, archivée ou qui n'est plus un minuteur (ici ou sur un
    /// autre appareil) s'arrête. Sur le Mac, un minuteur terminé pendant que
    /// l'app était fermée est signalé une fois (sur iPhone, la notification
    /// système a déjà sonné).
    private func reconcileTimers() {
        // Lecture de la base en échec : la liste est vide sans l'être
        // vraiment, tout arrêter perdrait les minuteurs en marche.
        guard !notesUnreadable else { return }
        let live = Set(notes.filter { $0.keyword == NoteMode.timer.rawValue }.map(\.uuid))
        // Repli (base en mémoire, ou dossier par défaut parce que le dossier
        // choisi est inaccessible) : les vraies notes n'y sont pas, leurs
        // minuteurs en marche seraient arrêtés et oubliés. Ils sont gardés.
        let missed = TimerRegistry.shared.restoreAll(liveTimerNotes: live,
                                                     keepingOthers: !DatabaseManager.shared.isChosenDatabaseOpen)
        reconcileRepeatingAlarms()
        #if os(macOS)
        guard let first = missed.first else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateFormat = "HH:mm"
        let title = notes.first(where: { $0.uuid == first.noteUUID })?.effectiveTitle ?? ""
        // Rien n'a sonné, l'app était fermée : il s'est terminé.
        let (what, ended) = first.mode == .alarm ? ("L'alarme", "s'est terminée") : ("Le minuteur", "s'est terminé")
        let name = title.isEmpty ? "" : " « \(title.count > 40 ? String(title.prefix(40)) + "…" : title) »"
        let others = missed.count > 1 ? " (et \(missed.count - 1) autre\(missed.count > 2 ? "s" : ""))" : ""
        showToast("\(what)\(name)\(others) \(ended) à \(formatter.string(from: first.end)) pendant qu'AlphaNote était fermée.",
                  symbol: "bell.badge", duration: 12)
        #endif
    }

    /// Alarmes répétées (« alarm 07:00 chaque jour ») : armées d'après le
    /// texte sur chaque appareil, sans attendre qu'on touche « Armer » ici ;
    /// la répétition retirée (ici ou ailleurs), l'alarme qu'elle armait est
    /// désarmée. Une note du coffre n'en a jamais (texte chiffré).
    private func reconcileRepeatingAlarms() {
        for note in notes where note.keyword == NoteMode.timer.rawValue && !note.isVault {
            if let days = Self.alarmRepeatDays(content: note.content) {
                let clock = Self.timerParameters(content: note.content).seconds
                TimerRegistry.shared.ensureRepeating(noteUUID: note.uuid, alarmTime: clock, days: days)
            } else {
                TimerRegistry.shared.dropRepeat(noteUUID: note.uuid)
            }
        }
    }

    // MARK: Arrêter une répétition

    /// Les boutons « Arrêter » des notifications (rappel répété, alarme
    /// répétée) passent par cette liste : la note est réécrite, la synchro
    /// porte l'arrêt aux autres appareils. À appeler une fois, par la liste.
    func handleStopRequests() {
        ReminderScheduler.shared.onStopRepeat = { [weak self] uuid, anchor in
            if anchor == ReminderScheduler.alarmAnchor { self?.stopAlarmRepeat(noteUUID: uuid) } else { self?.stopRepeat(noteUUID: uuid, anchor: anchor) }
        }
    }

    /// « Arrêter » sur un rappel répété : sa ligne perd la répétition et la date de fin.
    @discardableResult
    func stopRepeat(noteUUID: String, anchor: String) -> Bool {
        flushPendingSaves()
        guard let note = (notes + archivedNotes).first(where: { $0.uuid == noteUUID }), !note.isVault else {
            showToast("Note introuvable (supprimée ou dans le coffre) : rien à arrêter.", symbol: "bell.slash")
            return false
        }
        guard let content = Reminders.withoutRepeat(note.content, stamp: anchor) else {
            showToast("Cette répétition est déjà arrêtée.", symbol: "bell.slash")
            return false
        }
        var updated = note
        updated.content = content
        // Écrite comme une modification de la barre : la note ouverte se met à
        // jour (le texte affiché ne peut pas réécrire la répétition), la synchro
        // et les rappels suivent (`updateNote` reprogramme la note, une fois).
        updateNote(updated)
        showToast("Répétition arrêtée : le rappel ne reviendra plus.", symbol: "bell.slash")
        return true
    }

    /// « Arrêter la répétition » d'une alarme répétée : la ligne garde son
    /// heure, l'alarme armée par la répétition est désarmée.
    @discardableResult
    func stopAlarmRepeat(noteUUID: String) -> Bool {
        flushPendingSaves()
        guard let note = notes.first(where: { $0.uuid == noteUUID }), !note.isVault else {
            showToast("Note introuvable (supprimée, archivée ou dans le coffre) : rien à arrêter.", symbol: "alarm")
            return false
        }
        guard let content = Self.withoutAlarmRepeat(note.content) else {
            showToast("Cette répétition est déjà arrêtée.", symbol: "alarm")
            return false
        }
        var updated = note
        updated.content = content
        updateNote(updated)
        TimerRegistry.shared.dropRepeat(noteUUID: noteUUID)
        showToast("Répétition de l'alarme arrêtée.", symbol: "alarm")
        return true
    }

    /// La note quitte le mode minuteur : son minuteur s'arrête, et c'est dit
    /// s'il tournait.
    private func stopTimer(of note: Note, because reason: String) {
        if TimerRegistry.shared.discard(noteUUID: note.uuid) {
            showToast("Minuteur arrêté : \(reason).", symbol: "timer")
        }
    }

    /// Toast d'archivage : dit aussi les minuteurs arrêtés avec les notes
    /// (`archiveNote` et `archiveNotes` les rendent, sans toast à elles).
    static func archivedToast(count: Int, stoppedTimers: Int) -> String {
        if count == 1 { return stoppedTimers > 0 ? "Note archivée — son minuteur est arrêté." : "Note archivée" }
        let stopped = stoppedTimers == 0 ? "" : stoppedTimers == 1 ? " — un minuteur arrêté" : " — \(stoppedTimers) minuteurs arrêtés"
        return "\(count) note(s) archivée(s)\(stopped)"
    }

    // MARK: - Création

    @discardableResult
    func addNote(content: String = "", onShelf shelf: String? = nil) -> Note? {
        // Une note sécurisée naît vide puis passe par updateNote (chiffrement).
        let protect = Note(content: content).isVault && !VaultEnvelope.isSealed(content)
        var created = Note.create(Note.shelvingTypedLine(Note(content: protect ? "" : content, position: nextPosition())))
        if protect, created.id != nil {
            created.content = content
            updateNote(created)
        }
        guard let createdID = created.id else {
            reloadNotes()
            return nil
        }
        pendingShelf = NoteShelves.normalizedName(shelf).flatMap { name in
            created.isDisposable ? PendingShelf(noteUUID: created.uuid, name: name) : nil
        }
        SyncEngine.shared.notifyLocalChange()
        reloadNotes(selecting: createdID)
        return created
    }

    func createNote(keyword: String, content: String) -> Bool {
        let protect = Note(content: content).isVault && !VaultEnvelope.isSealed(content)
        var note = Note(content: protect ? "" : content, keyword: keyword, position: nextPosition())
        note = Note.create(Note.shelvingTypedLine(note))
        guard let createdID = note.id else { return false }
        if protect {
            note.content = content
            updateNote(note)
        }
        SyncEngine.shared.notifyLocalChange()
        reloadNotes(selecting: createdID)
        return true
    }

    /// Note créée sans quitter la note ouverte (Boîte de réception de la barre ⌘K).
    @discardableResult
    func createNoteKeepingSelection(content: String) -> Note? {
        let created = Note.create(Note.shelvingTypedLine(Note(content: content, position: nextPosition())))
        guard created.id != nil else { return nil }
        SyncEngine.shared.notifyLocalChange()
        reloadNotes(selecting: currentNote?.id)
        return created
    }

    private func nextPosition() -> Int {
        ((notes + archivedNotes).map(\.position).max() ?? -1) + 1
    }

    // MARK: - Sélection

    func selectNote(id: Int64) {
        guard let index = notes.firstIndex(where: { $0.id == id }) else { return }
        flushPendingSaves()
        overflowOrigin = nil
        currentIndex = index
    }

    /// Note créée en allant au-delà de la dernière, et la note quittée : en
    /// revenant en arrière depuis elle, encore vide, on retrouve la note quittée.
    private var overflowOrigin: (created: Int64, origin: Int64)?

    func navigateNext() {
        guard !notes.isEmpty else { addNote(); return }
        if deleteCurrentNoteIfEmptyAndSelectAdjacent(preferPrevious: false) { return }
        flushPendingSaves()
        if currentIndex < notes.count - 1 {
            currentIndex += 1
            overflowOrigin = nil
        } else {
            let origin = currentNote?.id
            if let created = addNote()?.id, let origin { overflowOrigin = (created, origin) }
        }
    }

    func navigatePrevious() {
        guard !notes.isEmpty else { addNote(); return }
        if deleteCurrentNoteIfEmptyAndSelectAdjacent(preferPrevious: true) { return }
        flushPendingSaves()
        overflowOrigin = nil
        if currentIndex > 0 {
            currentIndex -= 1
        }
    }

    // MARK: - Édition

    /// Mise à jour en mémoire immédiate, écriture disque différée.
    func edit(_ note: Note) {
        var updated = note
        updated.detectKeyword()
        forgetBarActionIfVault(updated)
        updated.updatedAt = Date()
        updated.lastModifiedByDeviceId = DeviceIdentity.currentDeviceID
        guard let storable = storableVersion(of: updated, unseal: false) else {
            takePendingShelf(&updated)
            holdUntilVaultOpens(updated)
            return
        }
        updated = storable
        releaseHeld(updated.id)
        takePendingShelf(&updated)
        replaceInMemory(updated)

        guard let id = updated.id else { return }
        pendingNotes[id] = updated
        pendingSaveTasks[id]?.cancel()
        pendingSaveTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: self?.saveDelay ?? 400_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.persistPending(id: id) }
        }
    }

    /// Mise à jour immédiate (actions explicites : renommer, archiver, épingler…).
    /// `unseal` : sortie volontaire du coffre (changement de mode), le texte
    /// peut alors redevenir clair.
    func updateNote(_ note: Note, unseal: Bool = false) {
        var updated = note
        updated.detectKeyword()
        forgetBarActionIfVault(updated)
        updated.lastModifiedByDeviceId = DeviceIdentity.currentDeviceID
        guard let storable = storableVersion(of: updated, unseal: unseal) else {
            // Le texte attend le coffre ; titre, épingle, archive et rayon sont
            // écrits tout de suite, jamais le texte.
            Note.updateMetadata(updated)
            takePendingShelf(&updated)
            holdUntilVaultOpens(updated)
            // Écrits, donc annoncés à la synchro comme toute modification.
            SyncEngine.shared.notifyLocalChange()
            return
        }
        updated = storable
        releaseHeld(updated.id)
        if let id = updated.id {
            pendingSaveTasks[id]?.cancel()
            pendingSaveTasks[id] = nil
            pendingNotes[id] = nil
        }
        Note.update(updated)
        purgeJournalIfNeeded(updated.id)
        takePendingShelf(&updated)
        updated.updatedAt = Date()
        replaceInMemory(updated)
        SyncEngine.shared.notifyLocalChange()
        ReminderScheduler.shared.sync(note: updated)
        Task.detached(priority: .utility) { await SemanticSearchFeature().index(note: updated) }
    }

    // MARK: - Notes sécurisées

    /// Version écrivable sur disque et synchronisable : le corps d'une note
    /// sécurisée y est toujours chiffré. Nil quand il faudrait chiffrer mais
    /// que le coffre est fermé.
    private func storableVersion(of note: Note, unseal: Bool) -> Note? {
        // Une note déjà au coffre y reste pendant la frappe, même si son
        // en-tête « vault » est momentanément effacé.
        let previous = note.id.flatMap { id in (notes + archivedNotes).first { $0.id == id } }
        // Une note retenue l'est parce qu'elle devait être chiffrée : sa copie
        // en mémoire est en clair, mais elle reste au coffre.
        let wasVault = (previous?.isVault ?? false) || note.id.flatMap { heldVaultNotes[$0] } != nil
        let wantsVault = note.keyword == VaultEnvelope.keyword || (wasVault && !unseal)
        guard wantsVault, !VaultEnvelope.isSealed(note.content) else { return note }
        guard let sealed = vaultKeyring.seal(note.content) else { return nil }
        // Première version chiffrée sur disque : l'ancienne était en clair.
        let wasSealedOnDisk = previous.map { VaultEnvelope.isSealed($0.content) } ?? false
        if !wasSealedOnDisk, let id = note.id { journalPurgeAfterSave.insert(id) }
        var protected = note
        protected.content = sealed
        return protected
    }

    private func purgeJournalIfNeeded(_ id: Int64?) {
        guard let id, journalPurgeAfterSave.remove(id) != nil else { return }
        DatabaseManager.shared.purgeJournal()
    }

    private func holdUntilVaultOpens(_ note: Note) {
        if let id = note.id {
            pendingSaveTasks[id]?.cancel()
            pendingSaveTasks[id] = nil
            pendingNotes[id] = nil
            heldVaultNotes[id] = note
        }
        replaceInMemory(note)
        vaultNeedsUnlock = true
    }

    /// Note du coffre, telle qu'en mémoire : en-tête « vault », texte scellé,
    /// ou note qui attend le coffre (sa copie est en clair).
    private func isInVault(_ note: Note) -> Bool {
        note.isVault || note.id.flatMap { heldVaultNotes[$0] } != nil
    }

    /// La ligne de la base ; si la note attend le coffre, sa copie en mémoire
    /// (son texte n'est pas sur disque) avec le rayon de la base.
    private func keepingHeldText(_ row: Note) -> Note {
        guard let id = row.id, var held = heldVaultNotes[id] else { return row }
        held.shelf = row.shelf
        held.shelfUpdatedAt = row.shelfUpdatedAt
        heldVaultNotes[id] = held
        return held
    }

    /// Texte à interpréter en Markdown. Nil : un mode qui a son propre
    /// affichage, ou une note du coffre fermée.
    func markdownBody(of note: Note) -> String? {
        let inVault = isInVault(note)
        guard NoteMarkdown.applies(to: note), !inVault || vaultKeyring.isUnlocked, let text = plaintext(of: note) else { return nil }
        return NoteMarkdown.body(of: NoteAttachments.visibleText(text), inVault: inVault)
    }

    /// La note n'attend plus le coffre (écrite, sortie du coffre ou
    /// supprimée) : sa copie retenue ne doit plus revenir à un rechargement.
    private func releaseHeld(_ id: Int64?) {
        guard let id, heldVaultNotes.removeValue(forKey: id) != nil else { return }
        vaultNeedsUnlock = !heldVaultNotes.isEmpty
    }

    /// Texte à montrer dans l'éditeur. Nil : note sécurisée et coffre fermé.
    func plaintext(of note: Note) -> String? {
        guard VaultEnvelope.isSealed(note.content) else { return note.content }
        return vaultKeyring.open(note.content)
    }

    static let unopenableMessage = "Cette note a été chiffrée avec un autre mot de passe maître : elle ne s'ouvre pas sur cet appareil et reste intacte."

    /// Coffre ouvert, et pourtant la note ne s'ouvre pas : elle a été chiffrée
    /// avec un autre mot de passe maître (ou son enveloppe est abîmée). Elle
    /// reste en lecture seule, intacte.
    func isUnopenable(_ note: Note) -> Bool {
        vaultKeyring.isUnlocked && VaultEnvelope.isSealed(note.content) && vaultKeyring.open(note.content) == nil
    }

    /// Mise en place sur un deuxième appareil : notes que ce mot de passe n'ouvre pas.
    static func unopenableNotice(_ count: Int) -> String? {
        switch count {
        case ...0: return nil
        case 1: return "Coffre ouvert. Une note sécurisée a été chiffrée avec un autre mot de passe maître : elle reste intacte, mais ne s'ouvre pas ici."
        default: return "Coffre ouvert. \(count) notes sécurisées ont été chiffrées avec un autre mot de passe maître : elles restent intactes, mais ne s'ouvrent pas ici."
        }
    }

    /// Texte de note sécurisée pas encore chiffré, coffre fermé : importé, il
    /// n'existerait qu'en mémoire, perdu si l'app est fermée. Le partage attend
    /// l'ouverture du coffre.
    func mustWaitForVault(_ content: String) -> Bool {
        !vaultKeyring.isUnlocked && Note(content: content).isVault && !VaultEnvelope.isSealed(content)
    }

    enum SharedTextImport: Equatable { case created, waitsForVault, failed }

    /// Un texte de la boîte de partage (iOS) : la note est créée, ou le texte
    /// attend l'ouverture du coffre (son fichier reste alors dans la boîte).
    /// Appelé à l'activation et à l'ouverture du coffre (`didUnlock`).
    func importSharedText(_ text: String) -> SharedTextImport {
        if mustWaitForVault(text) { return .waitsForVault }
        return addNote(content: text) == nil ? .failed : .created
    }

    /// Coffre ouvert : les notes retenues en mémoire sont chiffrées et écrites.
    func sealHeldVaultNotes() {
        for note in Array(heldVaultNotes.values) {
            // Supprimée entre-temps (ici ou par une synchro) : elle ne revient pas.
            guard let id = note.id, let row = Note.fetchByID(id), !row.isDeleted else {
                releaseHeld(note.id)
                continue
            }
            // Encore retenue pendant l'écriture : chiffrée même si son en-tête
            // « vault » a été effacé ; libérée une fois écrite.
            updateNote(note)
        }
        vaultNeedsUnlock = !heldVaultNotes.isEmpty
        sealClearVaultNotes()
    }

    /// Rattrape, coffre ouvert, les notes sécurisées restées en clair (import,
    /// synchro, copie faite par une ancienne version) et les enveloppes de
    /// l'ancien format dont la ligne de titre garde du texte (fins de ligne
    /// Windows) : toutes sont chiffrées comme une note tapée ici.
    private func sealClearVaultNotes() {
        for note in Note.fetchAll() {
            if VaultEnvelope.needsResealing(note.content) {
                guard let id = note.id, let plain = vaultKeyring.open(note.content) else { continue }
                var clear = note
                clear.content = plain
                journalPurgeAfterSave.insert(id)  // l'ancienne ligne de titre était lisible
                updateNote(clear)
            } else if note.keyword == VaultEnvelope.keyword, !VaultEnvelope.isSealed(note.content) {
                updateNote(note)
            }
        }
    }

    /// Contenus scellés connus (pour vérifier un mot de passe maître saisi
    /// sur un nouvel appareil).
    var sealedVaultContents: [String] {
        (notes + archivedNotes).map(\.content).filter(VaultEnvelope.isSealed)
    }

    func flushPendingSaves() {
        for id in Array(pendingNotes.keys) {
            pendingSaveTasks[id]?.cancel()
            persistPending(id: id)
        }
    }

    private func persistPending(id: Int64) {
        pendingSaveTasks[id] = nil
        guard let note = pendingNotes.removeValue(forKey: id) else { return }
        // Le texte seulement : une copie en mémoire restée en retard sur une
        // synchro ne ramène pas en arrière le titre, l'épingle ou l'archive.
        Note.updateText(note)
        purgeJournalIfNeeded(id)
        SyncEngine.shared.notifyLocalChange()
        ReminderScheduler.shared.sync(note: note)
        Task.detached(priority: .utility) { await SemanticSearchFeature().index(note: note) }
    }

    private func replaceInMemory(_ note: Note) {
        if let index = notes.firstIndex(where: { $0.id == note.id }) {
            notes[index] = note
        } else if let index = archivedNotes.firstIndex(where: { $0.id == note.id }) {
            archivedNotes[index] = note
        }
        scheduleThemeRefresh()
    }

    // MARK: - Rayons

    struct PendingShelf: Equatable {
        let noteUUID: String
        let name: String
    }

    private struct Filing {
        let id: UUID
        /// Le rayon d'avant et celui donné : une note rangée ailleurs depuis n'est pas touchée.
        let notes: [(uuid: String, before: String?, after: String?)]
    }

    /// Rayon d'une note : choisi, sinon proposé, sinon nil.
    func theme(of note: Note) -> String? { ShelfBar.shelf(of: note, themes: themeByUUID) }

    /// Rayon où ira cette note vide à la première frappe.
    func awaitedShelf(of note: Note) -> String? {
        pendingShelf.flatMap { $0.noteUUID == note.uuid && note.shelf == nil ? $0.name : nil }
    }

    /// Les rayons des notes actives, dans l'ordre affiché.
    func shelfEntries(choice: ShelfChoice) -> [ShelfBar.Entry] {
        ShelfBar.entries(notes, themes: themeByUUID, previous: shelfOrder, choice: choice)
    }

    /// La liste se ferme : à la prochaine ouverture, du plus rempli au moins rempli.
    func resetShelfOrder() {
        shelfOrder = themeByUUID.isEmpty ? [] : ShelfBar.entries(notes, themes: themeByUUID, previous: [], choice: .all).map(\.name)
    }

    private func appendNewShelves() {
        let known = Set(shelfOrder.map(NoteThemes.key))
        let added = shelfEntries(choice: .all).map(\.name).filter { !known.contains(NoteThemes.key($0)) }
        if !added.isEmpty { shelfOrder += added }
    }

    private func takePendingShelf(_ note: inout Note) {
        // Encore vide : pas encore.
        guard let pending = pendingShelf, pending.noteUUID == note.uuid, !note.isDisposable else { return }
        pendingShelf = nil
        guard note.shelf == nil, Note.setShelf(pending.name, forUUID: note.uuid), let stored = Note.fetchByUUID(note.uuid) else { return }
        note.shelf = stored.shelf
        note.shelfUpdatedAt = stored.shelfUpdatedAt
        themeByUUID[note.uuid] = stored.shelf
    }

    /// Range une note à la main, avec « Annuler ». Nil : la retire de son rayon.
    /// Un nom déjà pris (« cuisine ») garde son écriture (« Cuisine »).
    func fileNote(_ note: Note, on shelf: String?) {
        // Pas encore rangée (note vide créée dans un rayon) : elle n'ira nulle part.
        if shelf == nil, awaitedShelf(of: note) != nil { pendingShelf = nil; return }
        let name = NoteShelves.normalizedName(shelf).map { name in
            themeNames.first { NoteThemes.key($0) == NoteThemes.key(name) } ?? name
        }
        let before = (notes + archivedNotes).first { $0.uuid == note.uuid }?.shelf
        guard before != name else { return }
        setTheme(name, for: note)
        let id = UUID()
        lastFiling = Filing(id: id, notes: [(note.uuid, before, name)])
        showToast(name.map { "Rangée dans \($0)" } ?? "Retirée du rayon", symbol: "tag",
                  duration: 6, actions: [.undoFiling(id)])
    }

    func undoFiling(expected: UUID) {
        guard let filing = lastFiling, filing.id == expected else { return }
        lastFiling = nil
        flushPendingSaves()
        var restored = 0
        for entry in filing.notes {
            guard let fresh = Note.fetchByUUID(entry.uuid), !fresh.isDeleted, fresh.shelf == entry.after,
                  Note.setShelf(entry.before, forUUID: entry.uuid) else { continue }
            themeByUUID[entry.uuid] = entry.before
            restored += 1
        }
        guard restored > 0 else { return }
        SyncEngine.shared.notifyLocalChange()
        reloadNotes(selecting: currentNote?.id)
        scheduleThemeRefresh(delay: 0)
    }

    /// La note ouverte et son texte à l'ouverture : une ligne « thème : X »
    /// tapée depuis devient l'étagère quand on la quitte (`leaveOpenNote`).
    private var openedNote: (id: Int64, baseline: String)?

    /// Suit la note ouverte : en changer, c'est quitter la précédente.
    private func trackOpenNote() {
        let current = currentNote
        guard current?.id != openedNote?.id else { return }
        if let previous = openedNote { absorbTypedShelfLine(id: previous.id, baseline: previous.baseline) }
        openedNote = current.flatMap { note in note.id.map { ($0, note.content) } }
    }

    /// On quitte la note ouverte sans en ouvrir une autre (fenêtre cachée,
    /// app quittée, retour à la liste sur iPhone) : sa ligne « thème : X »
    /// tapée devient l'étagère, et la note reste ouverte avec ce texte comme départ.
    func leaveOpenNote() {
        guard let opened = openedNote else { return }
        absorbTypedShelfLine(id: opened.id, baseline: opened.baseline)
        openedNote = currentNote.flatMap { note in note.id.map { ($0, note.content) } }
    }

    private func absorbTypedShelfLine(id: Int64, baseline: String) {
        if pendingNotes[id] != nil {
            pendingSaveTasks[id]?.cancel()
            persistPending(id: id)
        }
        guard let absorbed = Note.absorbTypedShelfLine(id: id, baseline: baseline) else { return }
        replaceInMemory(absorbed)
        SyncEngine.shared.notifyLocalChange()
    }

    /// Rayons présents, archives comprises, par ordre alphabétique.
    var themeNames: [String] {
        var seen: [String: String] = [:]
        for name in themeByUUID.values where seen[NoteThemes.key(name)] == nil {
            seen[NoteThemes.key(name)] = name
        }
        return seen.keys.sorted().compactMap { seen[$0] }
    }

    /// Range la note dans un rayon (`nil` : l'en retire, il redevient
    /// proposé). Seule l'étagère change : ni le texte, ni sa date, ni l'appareil.
    /// Une note du coffre se range aussi coffre fermé.
    func setTheme(_ theme: String?, for note: Note) {
        flushPendingSaves()
        guard let id = note.id else { return }
        if pendingShelf?.noteUUID == note.uuid { pendingShelf = nil }
        // Une ligne « thème : … » tapée et pas encore absorbée passe d'abord :
        // sinon, en quittant la note, elle remplacerait le choix fait ici.
        if !isInVault(note), openedNote?.id == id, let baseline = openedNote?.baseline {
            absorbTypedShelfLine(id: id, baseline: baseline)
            openedNote = currentNote.flatMap { note in note.id.map { ($0, note.content) } }
        }
        guard let fresh = (notes + archivedNotes).first(where: { $0.id == id }),
              Note.setShelf(theme, forUUID: fresh.uuid) else { return }
        if let stored = Note.fetchByID(id) {
            replaceInMemory(keepingHeldText(stored))
            // Tout de suite à l'écran, sans attendre le classement.
            themeByUUID[stored.uuid] = stored.shelf
            appendNewShelves()
        }
        scheduleThemeRefresh(delay: 0)
        SyncEngine.shared.notifyLocalChange()
    }

    private var sortableItems: [ThemeSorter.Item] {
        (notes + archivedNotes).map { ThemeSorter.item(for: $0, inVault: isInVault($0)) }
    }

    /// Recalcul différé : une frappe ne relance pas le classement à chaque lettre.
    private func scheduleThemeRefresh(delay: UInt64 = 600_000_000) {
        themeTask?.cancel()
        themeTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            guard !Task.isCancelled, let self else { return }
            let items = self.sortableItems
            let themes = await Task.detached(priority: .utility) { ThemeSorter.assign(items) }.value
            guard !Task.isCancelled else { return }
            if themes != self.themeByUUID { self.themeByUUID = themes }
            self.appendNewShelves()
        }
    }

    // MARK: - Rangement par JEV (à la demande)

    struct ClassificationProgress: Equatable {
        let done: Int
        let total: Int
    }

    /// Non nil pendant un rangement par JEV.
    @Published private(set) var classification: ClassificationProgress?

    /// Notes qu'un rangement par JEV enverrait au serveur.
    var jevCandidateCount: Int {
        ThemeClassificationFeature.candidates(notesOutsideVault, themes: themeByUUID).count
    }

    /// Rayons de l'utilisateur dont le nom serait proposé au serveur.
    var jevCustomShelves: [String] { ThemeClassificationFeature.customNames(notesOutsideVault) }

    /// Une note qui attend le coffre est en clair en mémoire : écartée aussi.
    private var notesOutsideVault: [Note] { (notes + archivedNotes).filter { !isInVault($0) } }

    /// Adresse du serveur de décision, pour le dire avant d'envoyer quoi que
    /// ce soit. Lue dans les réglages seulement : pas de lecture du trousseau.
    var jevServerName: String? {
        let url = (UserDefaults.standard.string(forKey: AISettingsKeys.jevURL) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return url.isEmpty ? nil : url
    }

    /// Un rangement par JEV peut partir : IA activée et adresse indiquée.
    var canClassifyWithJEV: Bool { isAIEnabled && jevServerName != nil }

    /// Envoie au serveur JEV les notes de « Sans rayon » (jamais celles du
    /// coffre, ni celles qui semblent contenir une donnée sensible) et range
    /// chacune dans le rayon décidé (`Note.setShelf` : le rayon seul, jamais le
    /// texte). Déclenché par l'utilisateur seulement, autant de fois qu'il veut.
    func classifyWithJEV(transport: JEVTransport = URLSessionJEVTransport()) async {
        guard classification == nil else { return }
        guard isAIEnabled, let config = JEVClient.config() else {
            showToast("Active l'IA et indique le serveur JEV dans Réglages › IA.", symbol: "exclamationmark.triangle")
            return
        }
        flushPendingSaves()
        // Levé tout de suite : une seconde demande ne part pas en parallèle.
        classification = ClassificationProgress(done: 0, total: 0)
        // Rayons recalculés sur le texte de maintenant, pas ceux du dernier affichage.
        let items = sortableItems
        let themes = await Task.detached(priority: .userInitiated) { ThemeSorter.assign(items) }.value
        let candidates = ThemeClassificationFeature.candidates(notesOutsideVault, themes: themes)
        guard !candidates.isEmpty else {
            classification = nil
            showToast(ThemeClassificationFeature.nothingToSend, symbol: "tag")
            return
        }
        classification = ClassificationProgress(done: 0, total: candidates.count)
        let outcome = await ThemeClassificationFeature().classify(candidates, custom: jevCustomShelves, config: config, transport: transport) { [weak self] done, total in
            await self?.setClassification(done: done, total: total)
        }
        classification = nil

        flushPendingSaves()
        var filed: [(uuid: String, before: String?, after: String?)] = []
        for (uuid, theme) in outcome.themes {
            // Relue : la note a pu être rangée à la main ou supprimée entre-temps.
            guard let fresh = Note.fetchByUUID(uuid), !fresh.isDeleted, !fresh.isVault, fresh.shelf == nil,
                  Note.setShelf(theme, forUUID: uuid) else { continue }
            filed.append((uuid, nil, theme))
            themeByUUID[uuid] = theme
        }
        var actions: [ToastAction] = []
        if !filed.isEmpty {
            SyncEngine.shared.notifyLocalChange()
            reloadNotes(selecting: currentNote?.id)
            let id = UUID()
            lastFiling = Filing(id: id, notes: filed)
            actions = [.undoFiling(id)]
        }
        let summary = ThemeClassificationFeature.summary(shelves: filed.compactMap(\.after), unsorted: outcome.unsorted, failed: outcome.failed)
        showToast(outcome.error.map { summary + " " + $0 } ?? summary,
                  symbol: outcome.error == nil ? "sparkles" : "exclamationmark.triangle", duration: 10, actions: actions)
    }

    private func setClassification(done: Int, total: Int) {
        classification = ClassificationProgress(done: done, total: total)
    }

    // MARK: - Tri en série

    /// Rend le nombre de minuteurs en marche arrêtés avec les notes.
    @discardableResult
    func archiveNotes(_ batch: [Note]) -> Int {
        var stoppedTimers = 0
        flushPendingSaves()
        for var note in batch where !note.archived {
            note.archived = true
            if TimerRegistry.shared.discard(noteUUID: note.uuid) { stoppedTimers += 1 }
            if isInVault(note) {
                // Note sécurisée : le chemin d'une seule note. Elle attend le
                // coffre ? Seule l'archive est écrite, jamais son texte.
                updateNote(note)
            } else {
                Note.update(note)
                // Archivée : ses rappels répétés ne sonnent plus.
                ReminderScheduler.shared.sync(note: note)
            }
        }
        SyncEngine.shared.notifyLocalChange()
        reloadNotes(selecting: currentNote?.id)
        return stoppedTimers
    }

    func deleteNotes(_ batch: [Note]) {
        flushPendingSaves()
        let selection = currentNote.flatMap { current in batch.contains(where: { $0.id == current.id }) ? nil : current.id }
        for note in batch {
            releaseHeld(note.id)
            Note.delete(note)
            voiceNoteTargetDeleted(note.uuid)
            NoteAttachments.removeAll(noteUUID: note.uuid)
            TimerRegistry.shared.discard(noteUUID: note.uuid)
            ReminderScheduler.shared.sync(noteUUID: note.uuid, title: "", content: "", isVault: false)
            let uuid = note.uuid
            Task.detached(priority: .utility) { await EmbeddingStore.shared.removeEmbedding(noteUUID: uuid) }
        }
        SyncEngine.shared.notifyLocalChange()
        reloadNotes(selecting: selection)
    }

    // MARK: - Notes vocales

    /// Une note vocale qui s'enregistre, ou se termine, dans une note.
    private struct VoiceNoteSession {
        let noteUUID: String
        /// La note a été supprimée ici, à la main : l'enregistrement s'arrête.
        let onNoteDeleted: () -> Void
    }

    /// Registre des notes vocales en cours, du départ jusqu'à l'ajout du
    /// résultat. Tous les nettoyages le consultent : la note d'un
    /// enregistrement n'est jamais supprimée parce qu'elle est vide (notes
    /// vides à la fermeture, navigation), ni sans confirmation.
    private var voiceNoteSessions: [UUID: VoiceNoteSession] = [:]

    /// À appeler avant de démarrer l'enregistrement ; `endVoiceNote` quand
    /// son résultat est ajouté, ou qu'il est abandonné ou n'a pas démarré.
    func beginVoiceNote(noteUUID: String, onNoteDeleted: @escaping () -> Void = {}) -> UUID {
        let token = UUID()
        voiceNoteSessions[token] = VoiceNoteSession(noteUUID: noteUUID, onNoteDeleted: onNoteDeleted)
        // Une suppression reçue par la synchro attend la fin de l'enregistrement
        // pour effacer le dossier de la note (le fichier s'y écrit).
        NoteAttachments.Recordings.begin(noteUUID: noteUUID)
        return token
    }

    func endVoiceNote(_ token: UUID?) {
        guard let token, let session = voiceNoteSessions.removeValue(forKey: token) else { return }
        finishRecording(in: session.noteUUID)
    }

    /// Plus d'enregistrement dans cette note : une suppression reçue pendant
    /// ce temps efface maintenant ses pièces jointes, si la note est toujours
    /// supprimée (une note vocale ajoutée a pu la faire revivre).
    private func finishRecording(in noteUUID: String) {
        guard let root = NoteAttachments.Recordings.end(noteUUID: noteUUID) else { return }
        if Note.fetchByUUID(noteUUID)?.isDeleted ?? true {
            NoteAttachments.removeAll(noteUUID: noteUUID, root: root)
        }
    }

    func isRecordingVoiceNote(in noteUUID: String) -> Bool {
        voiceNoteSessions.values.contains { $0.noteUUID == noteUUID }
    }

    /// Supprimable sans confirmation, et par les nettoyages : vide
    /// (`Note.isDisposable`) et sans note vocale en cours.
    func isDisposable(_ note: Note) -> Bool {
        note.isDisposable && !isRecordingVoiceNote(in: note.uuid)
    }

    /// Note supprimée ici, à la main : ses enregistrements en cours s'arrêtent.
    private func voiceNoteTargetDeleted(_ noteUUID: String) {
        for (token, session) in voiceNoteSessions where session.noteUUID == noteUUID {
            voiceNoteSessions[token] = nil
            // Supprimée ici : ses pièces jointes partent tout de suite (deleteNotes).
            _ = NoteAttachments.Recordings.end(noteUUID: noteUUID)
            session.onNoteDeleted()
        }
    }

    /// Ce qu'est devenue une note vocale terminée.
    enum VoiceNoteOutcome: Equatable {
        /// Ajoutée à sa note.
        case added
        /// Sa note avait été supprimée sur un autre appareil pendant
        /// l'enregistrement : elle revit avec lui (comme après une frappe).
        case revived
        /// Comme `revived`, mais la suppression reçue a emporté le fichier
        /// audio : seule la transcription est gardée.
        case revivedAudioLost
        /// Sa note a été supprimée ici : l'enregistrement n'est pas gardé.
        case noteDeleted
        /// Sa note est passée au coffre : l'audio, qui n'y serait pas chiffré,
        /// n'est pas gardé.
        case vault
    }

    /// Le toast de fin d'une note vocale : ce qui a été gardé et, sans texte,
    /// pourquoi (une reconnaissance refusée n'est pas « aucune parole
    /// reconnue »). Même texte sur Mac et iPhone ; Android dit la même chose.
    nonisolated static func voiceNoteMessage(_ outcome: VoiceNoteOutcome, transcript: String, issue: String?, interrupted: Bool) -> String {
        let prefix = interrupted ? "Le micro s'est interrompu. " : ""
        switch outcome {
        case .noteDeleted:
            return prefix + "La note a été supprimée : l'enregistrement n'a pas été gardé."
        case .vault:
            return prefix + "La note est passée au coffre : l'enregistrement, qui n'y serait pas chiffré, n'a pas été gardé."
        case .revived:
            return prefix + "La note avait été supprimée sur un autre appareil : elle revit avec la note vocale."
        case .revivedAudioLost:
            return prefix + "La note avait été supprimée sur un autre appareil : elle revit avec la transcription, mais l'audio a été perdu."
        case .added:
            if !transcript.isEmpty { return prefix + "Note vocale ajoutée et transcrite." }
            switch issue {
            case VoiceNoteRecorder.notAuthorizedIssue:
                return prefix + "Note vocale ajoutée sans texte : reconnaissance vocale non autorisée."
            case VoiceNoteRecorder.unavailableIssue:
                return prefix + "Note vocale ajoutée sans texte : transcription indisponible pour cette langue."
            default:
                return prefix + "Note vocale ajoutée, sans transcription (aucune parole reconnue)."
            }
        }
    }

    /// Ajoute à la note l'enregistrement terminé : transcription dans le texte,
    /// référence du fichier en fin de note. Le résultat dit ce qui a été gardé.
    @discardableResult
    func addVoiceNote(_ result: VoiceNoteResult) -> VoiceNoteOutcome {
        flushPendingSaves()
        let names = [result.audioName, result.transcriptName].compactMap { $0 }
        func discard() { names.forEach { NoteAttachments.remove(noteUUID: result.noteUUID, name: $0, root: attachmentsRoot) } }
        func added(to content: String) -> String {
            let text = NoteAttachments.addingVoiceNote(to: content, audioName: result.audioName, transcript: result.transcript)
            return result.transcriptName.map { text + "\n" + NoteAttachments.markdown($0) } ?? text
        }
        if var note = (notes + archivedNotes).first(where: { $0.uuid == result.noteUUID }) {
            guard !isInVault(note) else {
                discard()
                return .vault
            }
            note.content = added(to: note.content)
            updateNote(note)
            return .added
        }
        // Plus dans la liste : supprimée pendant l'enregistrement. Ailleurs,
        // l'enregistrement, plus récent, la fait revivre ; ici, c'était voulu.
        guard var row = Note.fetchByUUID(result.noteUUID), row.isDeleted, !row.isVault,
              row.lastModifiedByDeviceId != DeviceIdentity.currentDeviceID else {
            discard()
            return .noteDeleted
        }
        // La suppression reçue a pu emporter le dossier de la note, et l'audio
        // avec : pas de référence vers un fichier absent, seule la
        // transcription revit (rien à garder sans elle).
        let lost = names.filter { name in
            !(NoteAttachments.fileURL(noteUUID: result.noteUUID, name: name, root: attachmentsRoot)
                .map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
        }
        let audioKept = !lost.contains(result.audioName)
        let transcript = ExternalText.transcript(result.transcript)
        guard audioKept || !transcript.isEmpty else { return .noteDeleted }
        row.isDeleted = false
        row.deletedAt = nil
        row.content = added(to: row.content)
        for name in lost { row.content = NoteAttachments.removingReference(name, from: row.content) }
        updateNote(row)
        reloadNotes(selecting: currentNote?.id)
        return audioKept ? .revived : .revivedAudioLost
    }

    /// La transcription d'un enregistrement de la note, à la place de `old`
    /// (retranscrit). Faux : la note n'est plus là ou est passée au coffre.
    func attachTranscript(_ name: String, replacing old: String?, noteUUID: String) -> Bool {
        flushPendingSaves()
        guard var note = (notes + archivedNotes).first(where: { $0.uuid == noteUUID }), !isInVault(note) else {
            NoteAttachments.remove(noteUUID: noteUUID, name: name, root: attachmentsRoot)
            return false
        }
        if let old { note.content = NoteAttachments.removingReference(old, from: note.content) }
        note.content = NoteAttachments.withImages(NoteAttachments.visibleText(note.content),
                                                  content: note.content + "\n" + NoteAttachments.markdown(name))
        updateNote(note)
        if let old { NoteAttachments.remove(noteUUID: noteUUID, name: old, root: attachmentsRoot) }
        return true
    }

    /// « Ajouter à la note » dans l'aperçu d'un compte rendu : sous les notes
    /// de l'utilisateur, annulable. Rend pourquoi rien n'est écrit, ou nil.
    func addMeetingReport(_ text: String, engine: String, noteUUID: String) -> String? {
        flushPendingSaves()
        if let refusal = aiStore.insertMeetingReport(text, noteUUID: noteUUID) { return refusal }
        showToast("Compte rendu ajouté sous tes notes (\(engine)). À relire.", symbol: "text.badge.checkmark",
                  duration: Self.undoToastDuration, actions: Self.toastActions(for: aiStore.lastAction))
        return nil
    }

    /// Supprime un enregistrement (fichier et référence) ; la transcription,
    /// devenue du texte de la note, reste.
    func removeVoiceNote(named name: String, from note: Note) {
        flushPendingSaves()
        guard var fresh = (notes + archivedNotes).first(where: { $0.uuid == note.uuid }) else { return }
        fresh.content = NoteAttachments.removingReference(name, from: fresh.content)
        updateNote(fresh)
        NoteAttachments.remove(noteUUID: note.uuid, name: name)
    }

    // MARK: - Images et texte reconnu (décision 10)

    /// Retire une image (fichier et ligne) ; le texte reconnu, devenu du texte de la note, reste.
    func removeImage(named name: String, from note: Note) {
        removeVoiceNote(named: name, from: note)
    }

    /// Moteur du texte des images : Vision sur l'appareil (les tests en donnent un faux).
    var imageTextRecognizer: any ImageTextRecognizing = VisionTextRecognizer()
    /// Réglages lus par la reconnaissance (les tests donnent les leurs).
    var imageTextDefaults: UserDefaults = .standard
    /// Le dernier texte d'image écrit, pour « Retirer le texte » (en mémoire seulement).
    private var lastImageText: (id: UUID, noteUUID: String, block: String)?
    /// File des imports d'images : un import à la fois, dans l'ordre des
    /// images, lecture, réduction et reconnaissance hors du fil principal.
    private var imageImportChain: Task<Void, Never>?

    /// Une image à joindre : ses octets (collage, sélecteur) ou un fichier (glisser, « Ajouter une image… »).
    enum ImageSource: Sendable, Equatable {
        case data(Data)
        case file(URL)
    }

    /// Ce qu'un import d'images a donné (pour le message).
    struct ImageImportReport: Equatable {
        var added: [String] = []
        var unreadable = 0
        var tooLarge = 0
        /// Au-delà de `maxImagesAtOnce`, laissées de côté.
        var skipped = 0
        /// Refus de la note (coffre, minuteur, introuvable) : rien n'est joint.
        var refused: String?
    }

    nonisolated static let maxImagesAtOnce = 10
    /// Un fichier plus lourd n'est pas lu (une photo ordinaire pèse 2 à 15 Mo).
    nonisolated static let maxImageBytes = 50 * 1024 * 1024

    /// Pourquoi cette note ne prend pas d'image, nil si elle en prend.
    /// Coffre : le fichier y resterait en clair. Minuteur : un texte reconnu
    /// pourrait changer son réglage (même règle qu'Android).
    func imageRefusal(noteUUID uuid: String) -> String? {
        guard let note = (notes + archivedNotes).first(where: { $0.uuid == uuid }) else {
            return "La note n'est plus là : l'image n'est pas ajoutée."
        }
        if isInVault(note) { return "Les images restent en clair : pas dans une note du coffre." }
        if note.keyword == NoteMode.timer.rawValue { return "Pas d'image dans une note minuteur." }
        return nil
    }

    /// Ajoute des images à une note (sélecteur, collage, glisser-déposer,
    /// « Ajouter une image… ») : chacune est lue et réduite hors du fil
    /// principal, copiée dans le stockage de l'app, sa ligne rejoint les
    /// pièces jointes en fin de note (toujours la note qui possède le fichier,
    /// même si une autre est ouverte entre-temps), puis son texte est reconnu
    /// (réglage « Reconnaître le texte des images ») et écrit dans l'ordre des
    /// images. Les imports passent l'un après l'autre. Le message dit ce qui
    /// n'a pas été ajouté.
    @discardableResult
    func importImages(_ sources: [ImageSource], toNoteUUID uuid: String) async -> ImageImportReport {
        let previous = imageImportChain
        let run = Task { @MainActor [weak self] () -> ImageImportReport in
            await previous?.value
            guard let self else { return ImageImportReport() }
            return await self.runImageImport(sources, noteUUID: uuid)
        }
        imageImportChain = Task { _ = await run.value }
        let report = await run.value
        if let message = Self.imageImportMessage(report) {
            showToast(message, symbol: report.refused != nil ? "lock" : "exclamationmark.triangle",
                      duration: Self.toastDuration(for: message, failure: true))
        }
        return report
    }

    nonisolated static func imageImportMessage(_ report: ImageImportReport) -> String? {
        if let refused = report.refused, report.added.isEmpty { return refused }
        var parts: [String] = []
        if report.unreadable > 0 { parts.append(report.unreadable == 1 ? "1 image illisible" : "\(report.unreadable) images illisibles") }
        if report.tooLarge > 0 {
            parts.append("\(report.tooLarge) trop lourde\(report.tooLarge > 1 ? "s" : "") (plus de \(maxImageBytes / 1_048_576) Mo)")
        }
        if report.skipped > 0 { parts.append("\(maxImagesAtOnce) images au plus à la fois : \(report.skipped) laissée\(report.skipped > 1 ? "s" : "") de côté") }
        if let refused = report.refused { parts.append(refused) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ") + "."
    }

    private enum LoadedImage: Sendable {
        case imported(name: String, data: Data)
        case unreadable
        case tooLarge
    }

    /// Lecture, réduction et copie d'une image : hors du fil principal.
    nonisolated private static func loadImage(_ source: ImageSource, noteUUID: String, root: URL) -> LoadedImage {
        let data: Data
        switch source {
        case let .data(bytes):
            data = bytes
        case let .file(url):
            if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > maxImageBytes { return .tooLarge }
            guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return .unreadable }
            data = bytes
        }
        guard data.count <= maxImageBytes else { return .tooLarge }
        guard let name = NoteAttachments.importImage(data, noteUUID: noteUUID, root: root) else { return .unreadable }
        return .imported(name: name, data: data)
    }

    private func runImageImport(_ sources: [ImageSource], noteUUID uuid: String) async -> ImageImportReport {
        var report = ImageImportReport()
        report.skipped = max(0, sources.count - Self.maxImagesAtOnce)
        let root = attachmentsRoot
        for source in sources.prefix(Self.maxImagesAtOnce) {
            if let refusal = imageRefusal(noteUUID: uuid) {
                report.refused = refusal
                break
            }
            let loaded = await Task.detached(priority: .userInitiated) { Self.loadImage(source, noteUUID: uuid, root: root) }.value
            guard case let .imported(name, data) = loaded else {
                if case .tooLarge = loaded { report.tooLarge += 1 } else { report.unreadable += 1 }
                continue
            }
            guard attachImage(name, toNoteUUID: uuid) else {
                NoteAttachments.remove(noteUUID: uuid, name: name, root: root)
                report.refused = imageRefusal(noteUUID: uuid) ?? "La note a changé : l'image n'est pas ajoutée."
                break
            }
            report.added.append(name)
            // Une image à la fois : les textes s'écrivent dans l'ordre des images.
            if ImageText.isEnabled(imageTextDefaults) {
                let raw = await imageTextRecognizer.recognize(data)
                insertRecognizedText(raw, image: name, noteUUID: uuid)
            }
        }
        return report
    }

    /// La ligne de l'image rejoint les pièces jointes de la note, relue au
    /// moment d'écrire (le texte tapé entre-temps est gardé).
    private func attachImage(_ name: String, toNoteUUID uuid: String) -> Bool {
        flushPendingSaves()
        guard imageRefusal(noteUUID: uuid) == nil,
              var current = (notes + archivedNotes).first(where: { $0.uuid == uuid }) else { return false }
        current.content = NoteAttachments.withImages(NoteAttachments.visibleText(current.content),
                                                     content: current.content + "\n" + NoteAttachments.markdown(name))
        updateNote(current)
        return true
    }

    /// Écrit le texte reconnu sous la note, là où est l'image maintenant. Rien
    /// si le réglage a été coupé entre-temps, si l'image n'a pas de texte, si
    /// la note est passée au coffre ou au minuteur, ou si l'image n'y est
    /// plus. Vrai si écrit. Un message de la barre ⌘K encore affiché garde ses
    /// boutons : « Retirer le texte » s'y ajoute.
    @discardableResult
    func insertRecognizedText(_ raw: String?, image name: String, noteUUID: String) -> Bool {
        guard ImageText.isEnabled(imageTextDefaults), let raw, let block = ImageText.block(from: raw) else { return false }
        flushPendingSaves()
        guard imageRefusal(noteUUID: noteUUID) == nil,
              var note = (notes + archivedNotes).first(where: { $0.uuid == noteUUID }),
              let content = ImageText.inserting(block, forImage: name, into: note.content) else { return false }
        note.content = content
        updateNote(note)
        let id = UUID()
        lastImageText = (id, noteUUID, block)
        let done = "Texte de l'image ajouté sous la note."
        if let live = toast, live.actions.contains(where: { if case .undoImageText = $0 { return false } else { return true } }) {
            let actions = live.actions.filter { if case .undoImageText = $0 { return false } else { return true } }
            showToast("\(live.text) — Texte de l'image ajouté.", symbol: live.symbol,
                      duration: Self.undoToastDuration, actions: actions + [.undoImageText(id)])
        } else {
            showToast(done, symbol: "text.viewfinder", duration: Self.undoToastDuration, actions: [.undoImageText(id)])
        }
        return true
    }

    /// « Retirer le texte » du toast : retire le texte reconnu, s'il est encore là tel quel.
    func undoImageText(expected: UUID) {
        guard let last = lastImageText, last.id == expected else {
            showToast("Ce texte d'image n'est plus le dernier : rien n'est fait.", symbol: "arrow.uturn.backward")
            return
        }
        lastImageText = nil
        flushPendingSaves()
        guard var note = (notes + archivedNotes).first(where: { $0.uuid == last.noteUUID }), !isInVault(note),
              let content = ImageText.removing(last.block, from: note.content) else {
            showToast("Le texte de l'image a changé depuis : rien n'est annulé.", symbol: "arrow.uturn.backward")
            return
        }
        note.content = content
        updateNote(note)
        showToast("Texte de l'image retiré.", symbol: "arrow.uturn.backward")
    }

    // MARK: - Actions sur une note

    func togglePin(_ note: Note) {
        var updated = note
        updated.isPinned.toggle()
        updateNote(updated)
        reloadNotes(selecting: currentNote?.id)
    }

    /// Rend vrai si un minuteur en marche a été arrêté avec la note.
    @discardableResult
    func archiveNote(_ note: Note) -> Bool {
        var updated = note
        updated.archived = true
        let stoppedTimer = TimerRegistry.shared.discard(noteUUID: note.uuid)
        updateNote(updated)
        let nextSelection = note.id == currentNote?.id ? adjacentNoteID(forDeletedNoteID: note.id) : currentNote?.id
        reloadNotes(selecting: nextSelection)
        return stoppedTimer
    }

    func unarchiveNote(_ note: Note) {
        var updated = note
        updated.archived = false
        updateNote(updated)
        reloadNotes(selecting: note.id)
        // Désarchivée : ses rappels répétés (updateNote) et son alarme répétée reprennent.
        reconcileRepeatingAlarms()
    }

    func duplicateNote(_ note: Note) {
        flushPendingSaves()
        var duplicated = note
        let copiedFromVault = isInVault(note)
        // Note sécurisée pas encore chiffrée (elle attend le coffre) : la
        // copie est chiffrée, ou pas faite. Jamais de copie en clair.
        if isInVault(duplicated), !VaultEnvelope.isSealed(duplicated.content) {
            guard let sealed = vaultKeyring.seal(duplicated.content) else {
                showToast("Ouvre le coffre pour dupliquer cette note.", symbol: "lock.fill")
                return
            }
            duplicated.content = sealed
        }
        duplicated.id = nil
        duplicated.uuid = UUID().uuidString.lowercased()
        // Les images et notes vocales sont des fichiers rangés par UUID : la
        // copie reçoit les siens (sans eux, ses références ne mènent nulle
        // part). Une note sécurisée n'a pas de références lisibles : rien à copier.
        if !copiedFromVault {
            duplicated.content = NoteAttachments.copyingAttachments(
                of: duplicated.content, from: note.uuid, to: duplicated.uuid, root: attachmentsRoot)
        }
        duplicated.createdAt = Date()
        duplicated.updatedAt = Date()
        duplicated.archived = false
        duplicated.isPinned = false
        duplicated.isDeleted = false
        duplicated.deletedAt = nil
        duplicated.lastSyncedAt = nil
        duplicated.lastModifiedByDeviceId = DeviceIdentity.currentDeviceID
        duplicated.aiSummary = ""
        duplicated.aiLastProcessedAt = nil
        duplicated.position = nextPosition()
        // La copie reste sur la même étagère, rangée maintenant.
        duplicated.shelfUpdatedAt = duplicated.shelf == nil ? nil : CloudNoteDTO.wholeMilliseconds(Date())

        let created = Note.create(duplicated)
        guard let createdID = created.id else {
            NoteAttachments.removeAll(noteUUID: duplicated.uuid, root: attachmentsRoot)
            reloadNotes()
            return
        }
        SyncEngine.shared.notifyLocalChange()
        reloadNotes(selecting: createdID)
    }

    /// Renomme la note que désigne `note` : sa version à jour (frappe en attente
    /// comprise), pas la copie que gardait la vue (champ de titre d'une note
    /// qu'on vient de quitter, alerte « Renommer »), qui réécrirait un texte
    /// ancien. Une note qui n'est plus là (supprimée entre-temps) n'est pas récrite.
    func renameNote(_ note: Note, to newTitle: String) {
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = note.id, var updated = (notes + archivedNotes).first(where: { $0.id == id }),
              updated.title != title else { return }
        updated.title = title
        updateNote(updated)
    }

    func deleteNote(_ note: Note) {
        if let id = note.id {
            pendingSaveTasks[id]?.cancel()
            pendingSaveTasks[id] = nil
            pendingNotes[id] = nil
        }
        let nextSelection = note.id == currentNote?.id ? adjacentNoteID(forDeletedNoteID: note.id) : currentNote?.id
        releaseHeld(note.id)
        Note.delete(note)
        voiceNoteTargetDeleted(note.uuid)
        NoteAttachments.removeAll(noteUUID: note.uuid)
        TimerRegistry.shared.discard(noteUUID: note.uuid)
        ReminderScheduler.shared.sync(noteUUID: note.uuid, title: "", content: "", isVault: false)
        Task.detached(priority: .utility) { await EmbeddingStore.shared.removeEmbedding(noteUUID: note.uuid) }
        SyncEngine.shared.notifyLocalChange()
        reloadNotes(selecting: nextSelection)
    }

    /// Nettoyage des notes vides (réglage « auto-cleanup »), déclenché quand la
    /// fenêtre se cache. La note courante vide est gardée si elle est seule ;
    /// une note titrée, épinglée ou qui reçoit une note vocale n'est pas vide.
    func deleteEmptyNotes() {
        flushPendingSaves()
        let empties = notes.filter(isDisposable)
        guard !empties.isEmpty, empties.count < notes.count || notes.count > 1 else { return }
        let selectedID = currentNote.flatMap { current in
            empties.contains(where: { $0.id == current.id }) ? nil : current.id
        }
        // Vide ici ne veut pas dire vide en base : une synchro a pu la remplir
        // depuis. La suppression relit la base et ne l'emporte jamais sur un
        // texte tapé ailleurs (`Note.deleteIfStillBlank`).
        for note in empties where Note.deleteIfStillBlank(note) {
            releaseHeld(note.id)
            TimerRegistry.shared.discard(noteUUID: note.uuid)
        }
        SyncEngine.shared.notifyLocalChange()
        reloadNotes(selecting: selectedID)
    }

    // MARK: - Modes

    /// Change le mode de la note courante en réécrivant sa première ligne.
    func setMode(_ mode: NoteMode, for note: Note) {
        var updated = note
        if VaultEnvelope.isSealed(note.content) {
            guard let plain = vaultKeyring.open(note.content) else {
                if vaultKeyring.isUnlocked {
                    showToast(Self.unopenableMessage, symbol: "lock.trianglebadge.exclamationmark")
                } else {
                    vaultNeedsUnlock = true
                    showToast("Ouvre le coffre pour changer le mode de cette note.", symbol: "lock.fill")
                }
                return
            }
            updated.content = plain
        }
        var lines = updated.content.components(separatedBy: .newlines)
        let firstTrimmed = lines.first?.trimmingCharacters(in: .whitespaces) ?? ""
        let hasHeader = Note.knownKeywords.contains(firstTrimmed.lowercased())
            || Note.knownKeywords.contains(firstTrimmed.split(separator: ":", maxSplits: 1).first.map { String($0).trimmingCharacters(in: .whitespaces).lowercased() } ?? "")

        var suffix = ""
        if hasHeader, let colon = firstTrimmed.firstIndex(of: ":") {
            suffix = String(firstTrimmed[firstTrimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        if hasHeader { lines.removeFirst() }

        switch mode {
        case .plain:
            break
        case .math, .list, .timer, .code, .vault:
            let header = suffix.isEmpty ? mode.rawValue : "\(mode.rawValue): \(suffix)"
            lines.insert(header, at: 0)
        }

        updated.content = lines.joined(separator: "\n")
        if mode == .list {
            // Conversion : les énumérations deviennent des lignes. Une note
            // déjà en liste garde les siennes.
            updated.content = ListModeFormatter.normalizeForListMode(content: updated.content, forceListHeader: true,
                                                                      splitCommas: note.keyword != NoteMode.list.rawValue)
        }
        if mode == .timer, lines.count == 1 {
            updated.content += "\ncountdown 10:00"
        }
        if mode == .math {
            // Passer en math est une modification faite ici : les résultats sont
            // calculés (l'éditeur montre la note reçue telle qu'elle est arrivée).
            updated.content = MathInlineApplier.withResults(updated.content, evaluator: MathDocumentEvaluator())
        }
        if mode != .timer { stopTimer(of: note, because: "la note n'est plus en mode minuteur") }
        updateNote(updated, unseal: mode != .vault)
    }

    func convertCurrentNoteToList() {
        guard let note = currentNote else { return }
        setMode(.list, for: note)
    }

    /// Une note qui passe au coffre : l'annulation de la barre ne garde pas son texte en clair.
    private func forgetBarActionIfVault(_ note: Note) {
        if note.isVault, let id = note.id { aiStore.forgetAction(touching: id) }
    }

    // MARK: - Toast

    func showToast(_ text: String, symbol: String = "info.circle", duration: TimeInterval = 4, actions: [ToastAction] = []) {
        toastTask?.cancel()
        toast = Toast(text: text, symbol: symbol, actions: actions)
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.toast = nil }
        }
    }

    // MARK: - IA (délégation à AIStore)

    /// `.unchanged` : rien n'est écrit, la barre garde la demande pour qu'on la corrige.
    @discardableResult
    func routeQuestion(_ question: String) async -> AIStore.RouteResult {
        flushPendingSaves()
        aiStatusMessage = nil
        let result = await aiStore.routeQuestion(question)
        showRouteToast(result)
        return result
    }

    /// Le message de la demande, avec « Annuler » (et « Appliquer : … » pour
    /// une suggestion) pendant 10 s au moins quand une note a été écrite.
    private func showRouteToast(_ result: AIStore.RouteResult) {
        guard result != .cancelled, result != .asking, result != .previewing, let message = aiStatusMessage else { return }
        let failed = result == .unchanged || lastRoute?.echec != nil
        let actions = result == .applied ? Self.toastActions(for: aiStore.lastAction) : []
        var duration = Self.toastDuration(for: message, failure: failed)
        if !actions.isEmpty { duration = max(duration, Self.undoToastDuration) }
        let symbol = aiStore.lastAction?.wentToInbox == true && result == .applied ? "tray.and.arrow.down" : Self.routeSymbol(lastRoute)
        showToast(message, symbol: symbol, duration: duration, actions: actions)
    }

    /// Le temps d'annuler une action de la barre.
    nonisolated static let undoToastDuration: TimeInterval = 10

    nonisolated static func toastActions(for action: AIStore.BarAction?) -> [ToastAction] {
        guard let action else { return [] }
        return (action.suggestion.map { [.applySuggestion($0.mode, action.id)] } ?? []) + [.undoBarAction(action.id)]
    }

    /// Un bouton de toast (ou l'article de menu « Annuler l'action de la barre »).
    func perform(_ action: ToastAction) async {
        toastTask?.cancel()
        toast = nil
        switch action {
        case let .undoBarAction(id):
            undoBarAction(expected: id)
        case let .undoImageText(id):
            undoImageText(expected: id)
        case let .undoFiling(id):
            undoFiling(expected: id)
        case let .applySuggestion(_, id):
            // Une demande en cours : le bouton est ignoré.
            guard !isAIProcessing else { return }
            flushPendingSaves()
            aiStatusMessage = nil
            let result = await aiStore.applySuggestion(expected: id)
            showRouteToast(result)
        }
    }

    /// Défait la dernière action de la barre ⌘K, si ses notes n'ont pas changé depuis.
    /// `expected` : l'action du toast ; sans lui (menu), la dernière.
    func undoBarAction(expected: UUID? = nil) {
        let message = aiStore.undoLastAction(expected: expected)
        showToast(message, symbol: "arrow.uturn.backward", duration: Self.toastDuration(for: message, failure: false))
    }

    var canUndoBarAction: Bool { aiStore.lastAction != nil }

    /// Un choix de la question « à quelle heure ? » : le rappel est créé
    /// (« Annuler » pendant 10 s). `.applied` : la barre se ferme.
    @discardableResult
    func chooseReminderTime(_ date: Date, expected: UUID? = nil) async -> AIStore.RouteResult {
        flushPendingSaves()
        aiStatusMessage = nil
        let result = await aiStore.chooseReminderTime(date, expected: expected)
        showRouteToast(result)
        return result
    }

    /// Notes rechargées (synchro, autre base) : une question dont la note
    /// d'origine n'est plus là, ou est passée au coffre, disparaît.
    func dismissReminderChoiceIfOriginGone() {
        guard let choice = reminderChoice else { return }
        let origin = (notes + archivedNotes).first { $0.id == choice.originNoteID }
        if origin == nil || origin?.uuid != choice.originUUID || origin?.isVault == true { reminderChoice = nil }
    }

    /// Échap ou ✕ devant la question : rien n'est créé, le brouillon reste.
    func dismissReminderChoice() {
        aiStore.dismissReminderChoice()
    }

    /// « Remplacer la note » / « Insérer en dessous » dans l'aperçu de rédaction
    /// (« Annuler » pendant 10 s ensuite).
    func applyWriting(_ choice: AIStore.WritingChoice, expected: UUID) {
        flushPendingSaves()
        aiStatusMessage = nil
        let result = aiStore.applyWriting(choice, expected: expected)
        showRouteToast(result)
    }

    /// « Envoyer au serveur JEV » après l'échec d'Apple Intelligence : le seul consentement à l'envoi.
    func sendWritingToServer(expected: UUID) {
        aiStore.sendWritingToServer(expected: expected)
    }

    /// Échap ou « Annuler » dans l'aperçu : la rédaction s'arrête, rien n'est écrit.
    func cancelWriting() {
        aiStore.cancelWriting(byUser: true)
    }

    /// Échap ou ✕ pendant une demande : elle n'écrira rien.
    func cancelRouting() {
        reminderChoice = nil
        guard isAIProcessing else { return }
        aiStore.cancelPendingRoute()
        showToast("Demande annulée : rien n'est écrit.", symbol: "xmark.circle")
    }

    /// Le serveur a échoué (même si le modèle local a répondu) : symbole d'alerte.
    nonisolated static func routeSymbol(_ decision: ModeDecision?) -> String {
        if decision?.echec != nil { return "exclamationmark.triangle" }
        return decision?.source == .jev ? "sparkles" : "text.magnifyingglass"
    }

    /// Le temps de lire : 4 s au moins, 8 s pour un échec, plus pour un long message.
    nonisolated static func toastDuration(for text: String, failure: Bool) -> TimeInterval {
        min(20, max(failure ? 8 : 4, Double(text.count) / 15))
    }

    func semanticSearch(query: String, includeArchived: Bool = false) async {
        await aiStore.semanticSearch(query: query, includeArchived: includeArchived)
    }

    // MARK: - Minuteur

    func timerParameters(for note: Note) -> (mode: TimerSession.Mode, seconds: Int) {
        // Note du coffre : le réglage est dans le texte en clair, pas dans l'enveloppe.
        Self.timerParameters(content: plaintext(of: note) ?? note.content)
    }

    /// Mode et réglage lus dans la note. Pour une alarme (« alarm 07:30 »),
    /// `seconds` est l'heure, en secondes depuis minuit. Seule la ligne de
    /// réglage compte (celle qu'écrit `contentWithTimerLine`) : une ligne de
    /// rappel ou un commentaire qui contient une heure ne change pas le
    /// minuteur. Une ancienne note sans ligne de réglage est lue en entier,
    /// sans ses rappels ni ses commentaires. Mêmes règles qu'Android
    /// (TimerRegistry.parameters) : docs/vectors/timer-notes.json.
    static func timerParameters(content: String) -> (mode: TimerSession.Mode, seconds: Int) {
        let lines = content.components(separatedBy: .newlines)
        var mode: TimerSession.Mode = .countdown
        var seconds: Int64?
        if let setting = lines.first(where: { timerSettingWord(of: $0) != nil }) {
            mode = timerSettingWord(of: setting).flatMap { TimerSession.Mode(keyword: $0) } ?? .countdown
            seconds = timerSetting(in: setting, alarm: mode == .alarm)
        } else {
            var pair: (Int64, Int64)?
            // Une ligne citée (« > … », texte reconnu dans une image) n'est que du texte.
            for line in lines where !Reminders.isReminderLine(line)
                && !line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
                && !line.trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                if let detected = TimerSession.Mode(keyword: line) { mode = detected }
                if let numbers = timerNumbers(#"(\d+):(\d{1,2})"#, in: line) { pair = (numbers[0], numbers[1]) }
            }
            seconds = pair.map { mode == .alarm ? $0.0 * 3600 + $0.1 * 60 : $0.0 * 60 + $0.1 }
        }
        // Valeur démesurée : illisible, comme sur Android (entiers 32 bits).
        if let value = seconds, value > Int64(Int32.max) { seconds = nil }
        if mode == .alarm {
            return (mode, TimerSession.normalizedClock(seconds.map { Int($0) } ?? 7 * 3600))
        }
        return (mode, seconds.map { Int($0) } ?? 600)
    }

    // MARK: Alarme répétée (21 décembre 2026)

    /// La ligne qui répète une alarme, sous la ligne de réglage :
    /// « répéter : chaque jour », « répéter : chaque lundi et jeudi ».
    /// Sur sa propre ligne, une version 0.7.0 qui réécrit la ligne de réglage
    /// (« alarm 07:15 ») ne peut pas l'effacer.
    nonisolated static let alarmRepeatPattern = #"^\s*r[ée]p[ée]ter\s*:\s*(.+?)\s*$"#

    /// La ligne « répéter : … » (son indice et sa répétition).
    private static func alarmRepeatLine(_ lines: [String]) -> (index: Int, rule: String)? {
        guard let regex = try? NSRegularExpression(pattern: alarmRepeatPattern, options: [.caseInsensitive]) else { return nil }
        for (index, line) in lines.enumerated() {
            if let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let range = Range(match.range(at: 1), in: line) {
                return (index, String(line[range]))
            }
        }
        return nil
    }

    private static func alarmDays(_ rule: String) -> Set<Int>? {
        switch ReminderRepeat.parseRule(rule) {
        case .days(1)?: return Set(1...7)
        case let .weekly(days)? where !days.isEmpty: return days
        default: return nil
        }
    }

    /// Les jours ISO où sonne l'alarme d'une note minuteur (les sept pour
    /// « chaque jour »), ou nil pour une alarme simple. Seuls « chaque jour »
    /// et des jours de la semaine comptent. Lu sur la ligne « répéter : … », ou
    /// dans l'ancienne forme écrite un temps sur la ligne de réglage
    /// (« alarm 07:00 chaque jour »). L'heure est lue par `timerParameters`
    /// comme avant : la version 0.7.0 y lit une alarme ordinaire.
    static func alarmRepeatDays(content: String) -> Set<Int>? {
        guard alarmSettingSplit(content) != nil else { return nil }
        let lines = content.components(separatedBy: "\n")
        if let line = alarmRepeatLine(lines) { return alarmDays(line.rule) }
        return alarmSettingSplit(content).flatMap { alarmDays($0.1) }
    }

    /// « alarm 07:00 » + « répéter : chaque jour » : le texte écrit par l'app.
    static func repeatingAlarmContent(clock: Int, days: Set<Int>) -> String {
        let rule = days.count == 7 ? ReminderRepeat(rule: .days(1)) : ReminderRepeat(rule: .weekly(days))
        return "timer\nalarm \(TimerSession.clock(clock))\nrépéter : \(rule.text)"
    }

    /// « Arrêter la répétition » : la ligne « répéter » part (ou, ancienne
    /// forme, les jours de la ligne de réglage) ; l'heure reste. Nil : pas
    /// d'alarme répétée dans la note.
    static func withoutAlarmRepeat(_ content: String) -> String? {
        guard alarmRepeatDays(content: content) != nil else { return nil }
        var lines = content.components(separatedBy: "\n")
        if let line = alarmRepeatLine(lines) {
            lines.remove(at: line.index)
            return lines.joined(separator: "\n")
        }
        guard let (head, _) = alarmSettingSplit(content),
              let index = lines.firstIndex(where: { timerSettingWord(of: $0) != nil }) else { return nil }
        lines[index] = head
        return lines.joined(separator: "\n")
    }

    /// La ligne de réglage d'une alarme coupée après l'heure : (« alarm 07:00 », « chaque jour »).
    private static func alarmSettingSplit(_ content: String) -> (String, String)? {
        guard let line = content.components(separatedBy: "\n").first(where: { timerSettingWord(of: $0) != nil }),
              timerSettingWord(of: line).flatMap({ TimerSession.Mode(keyword: $0) }) == .alarm,
              let regex = try? NSRegularExpression(pattern: #"(\d+):(\d{1,2})|(?<!\d)(\d{1,2})\s*h\s*(\d{1,2})?(?!\d)"#),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let clock = Range(match.range, in: line) else { return nil }
        return (String(line[..<clock.upperBound]), String(line[clock.upperBound...]))
    }

    nonisolated static let timerModeWords = ["countdown", "stopwatch", "alarm", "alarme", "pomodoro", "minuteur", "chrono"]

    /// Le mot de mode qui ouvre une ligne de réglage (« countdown 4:30 »), ou nil.
    nonisolated static func timerSettingWord(of line: String) -> String? {
        let first = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().split(separator: " ").first.map(String.init) ?? ""
        return timerModeWords.contains(first) ? first : nil
    }

    /// Réglage d'une ligne : « 4:30 », « 1:30:00 » (durée) ; « 07:30 », « 7h30 » (alarme).
    private static func timerSetting(in line: String, alarm: Bool) -> Int64? {
        if alarm {
            let numbers = timerNumbers(#"(\d+):(\d{1,2})"#, in: line)
                ?? timerNumbers(#"(?<!\d)(\d{1,2})\s*h\s*(\d{1,2})?(?!\d)"#, in: line)
            return numbers.map { $0[0] * 3600 + $0[1] * 60 }
        }
        if let numbers = timerNumbers(#"(\d+):(\d{1,2}):(\d{1,2})"#, in: line) {
            return numbers[0] * 3600 + numbers[1] * 60 + numbers[2]
        }
        return timerNumbers(#"(\d+):(\d{1,2})"#, in: line).map { $0[0] * 60 + $0[1] }
    }

    /// Nombres des groupes de la première correspondance (0 pour un groupe
    /// absent) ; nil sans correspondance ou pour un nombre hors des entiers 32 bits.
    private static func timerNumbers(_ pattern: String, in line: String) -> [Int64]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
        var numbers: [Int64] = []
        for index in 1..<match.numberOfRanges {
            guard let range = Range(match.range(at: index), in: line) else { numbers.append(0); continue }
            guard let value = Int32(line[range]) else { return nil }
            numbers.append(Int64(value))
        }
        return numbers
    }

    /// Réglage du minuteur reporté dans la note (« countdown 4:30 ») : l'aperçu
    /// de la liste le montre, la synchro et le redémarrage le gardent.
    func updateTimerLine(noteID: Int64?, mode: TimerSession.Mode, seconds: TimeInterval) {
        // Note du coffre : la ligne va dans le texte en clair (rechiffré par
        // edit), jamais dans l'enveloppe. Coffre fermé : rien à écrire.
        guard let noteID, let note = (notes + archivedNotes).first(where: { $0.id == noteID }),
              let text = plaintext(of: note) else { return }
        let content = Self.contentWithTimerLine(text, mode: mode, seconds: Int(seconds.rounded()))
        guard content != text else { return }
        var updated = note
        updated.content = content
        edit(updated)
    }

    static func timerLine(mode: TimerSession.Mode, seconds: Int) -> String {
        switch mode {
        case .stopwatch: return mode.rawValue
        case .alarm: return "\(mode.rawValue) \(TimerSession.clock(seconds))"
        case .countdown: return "\(mode.rawValue) \(seconds / 60):" + String(format: "%02d", seconds % 60)
        }
    }

    /// Remplace la ligne de réglage (première ligne qui commence par un mode),
    /// ou l'ajoute sous l'en-tête ; le reste de la note n'est pas touché.
    static func contentWithTimerLine(_ content: String, mode: TimerSession.Mode, seconds: Int) -> String {
        var lines = content.components(separatedBy: "\n")
        let line = timerLine(mode: mode, seconds: seconds)
        if let index = lines.firstIndex(where: { timerSettingWord(of: $0) != nil }) {
            // Alarme répétée : l'heure change, la répétition reste.
            let repeatWords = mode == .alarm && alarmRepeatDays(content: content) != nil
                ? alarmSettingSplit(content).map { $0.1 } ?? "" : ""
            lines[index] = line + repeatWords
        } else {
            let headerIndex = lines.first.map { $0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("timer") } == true ? 1 : 0
            lines.insert(line, at: min(headerIndex, lines.count))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Privé

    private func reloadNotes(selecting selectedID: Int64? = nil) {
        // Une frappe pas encore écrite l'est d'abord : sinon la copie relue,
        // sans les derniers mots, serait réécrite à la frappe suivante.
        flushPendingSaves()
        let openID = currentNote?.id
        let read = Note.fetchAllIfReadable()
        notesUnreadable = read == nil
        // Une note qui attend le coffre n'est pas sur disque : on garde la
        // version en mémoire.
        let allNotes = (read ?? []).map(keepingHeldText)
        notes = allNotes.filter { !$0.archived }
        archivedNotes = allNotes.filter { $0.archived }
        scheduleThemeRefresh(delay: themeByUUID.isEmpty ? 0 : 150_000_000)

        if notes.isEmpty {
            let created = Note.create(Note(position: 0))
            notes = [created]
            currentIndex = 0
            return
        }

        // La note demandée, sinon la note ouverte, retrouvées par leur id :
        // une note reçue par synchro décale les positions.
        for id in [selectedID, openID].compactMap({ $0 }) {
            if let index = notes.firstIndex(where: { $0.id == id }) {
                currentIndex = index
                return
            }
        }
        currentIndex = min(max(currentIndex, 0), notes.count - 1)
    }

    /// Rechargement après une écriture faite ailleurs (synchro, import) : la
    /// note ouverte reste ouverte. Supprimée ou archivée sur un autre appareil,
    /// c'est la note qui la suivait qui s'ouvre, et c'est dit.
    private func reloadKeepingOpenNote() {
        guard let open = currentNote, let openID = open.id else {
            reloadNotes()
            return
        }
        // Ses voisines dans la liste d'avant : les suivantes, puis les précédentes.
        let after = notes.drop(while: { $0.id != openID }).dropFirst()
        let before = notes.prefix(while: { $0.id != openID }).reversed()
        let neighbours = (Array(after) + Array(before)).compactMap(\.id)

        reloadNotes()
        guard currentNote?.id != openID else { return }

        if let next = neighbours.lazy.compactMap({ id in self.notes.firstIndex { $0.id == id } }).first {
            currentIndex = next
        }
        openNoteRemovedElsewhere += 1
        // Nommée : sur iPhone, la liste peut être à l'écran quand c'est dit.
        let title = open.effectiveTitle
        let subject = title.isEmpty ? "La note ouverte" : "La note « \(title.count > 40 ? String(title.prefix(40)) + "…" : title) »"
        if archivedNotes.contains(where: { $0.id == openID }) {
            showToast("\(subject) a été archivée sur un autre appareil.", symbol: "archivebox")
        } else {
            showToast("\(subject) a été supprimée sur un autre appareil.", symbol: "trash")
        }
    }

    private var legacyArchivedNoteIDs: Set<Int64> {
        guard let data = legacyArchivedNoteIDsStorage.data(using: .utf8),
              let ids = try? JSONDecoder().decode([Int64].self, from: data) else { return [] }
        return Set(ids)
    }

    private func migrateLegacyArchiveIDsIfNeeded() {
        guard !archivedIDsMigratedToDatabase else { return }
        let archivedIDs = legacyArchivedNoteIDs
        guard !archivedIDs.isEmpty else {
            archivedIDsMigratedToDatabase = true
            return
        }
        for var note in Note.fetchAllIncludingDeleted() where archivedIDs.contains(note.id ?? -1) && !note.archived {
            note.archived = true
            Note.update(note)
        }
        legacyArchivedNoteIDsStorage = "[]"
        archivedIDsMigratedToDatabase = true
    }

    private func adjacentNoteID(forDeletedNoteID noteID: Int64?) -> Int64? {
        guard let noteID, let deletedIndex = notes.firstIndex(where: { $0.id == noteID }) else {
            return currentNote?.id
        }
        if deletedIndex + 1 < notes.count { return notes[deletedIndex + 1].id }
        if deletedIndex - 1 >= 0 { return notes[deletedIndex - 1].id }
        return nil
    }

    /// Quitter une note vide la supprime (même règle que le nettoyage : vide,
    /// sans note vocale en cours, encore vide en base et venue d'ici).
    private func deleteCurrentNoteIfEmptyAndSelectAdjacent(preferPrevious: Bool) -> Bool {
        guard let current = currentNote, isDisposable(current) else {
            return false
        }
        // Revenir en arrière depuis la note créée au-delà de la dernière
        // ramène à la note quittée.
        let origin = overflowOrigin.flatMap { $0.created == current.id ? $0.origin : nil }
        overflowOrigin = nil
        let preferredID = (preferPrevious ? origin : nil)
            ?? (preferPrevious ? notes[safe: currentIndex - 1]?.id : notes[safe: currentIndex + 1]?.id)
        let fallbackID = preferPrevious ? notes[safe: currentIndex + 1]?.id : notes[safe: currentIndex - 1]?.id

        // La base fait foi : une synchro a pu la remplir depuis.
        flushPendingSaves()
        guard Note.deleteIfStillBlank(current) else { return false }
        releaseHeld(current.id)
        TimerRegistry.shared.discard(noteUUID: current.uuid)
        SyncEngine.shared.notifyLocalChange()
        reloadNotes(selecting: preferredID ?? fallbackID)
        return true
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
