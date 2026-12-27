import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Vue principale : une surface d'écriture, une barre d'outils minimale, la
/// liste des notes en volet superposé (⌥⌘L), la demande en langage naturel en
/// champ éphémère (⌘K) et un toast pour les retours. Pas de compteur, pas de
/// panneau permanent : l'écran appartient au texte.
struct NoteListView: View {
    @StateObject fileprivate var store = NoteStore()
    @StateObject private var speechRecognizer = SpeechRecognizer()
    @StateObject private var voiceRecorder = VoiceNoteRecorder()
    @StateObject private var voicePlayer = VoiceNotePlayer()
    @ObservedObject private var meetings = MeetingController.shared
    @State private var isStartingMeeting = false
    @ObservedObject private var vault = VaultKeyring.shared

    @AppStorage("fontSize") private var fontSize: Double = 14
    @AppStorage("listCheckTrigger") private var listCheckTrigger: String = "/x"
    @AppStorage(AppDelegate.autoCleanupKey) private var autoCleanup = true

    @AppStorage(NoteWindowController.sidebarVisibleKey) private var isSidebarVisible = false
    @AppStorage(ColorTheme.storageKey) private var colorTheme = ColorTheme.or.rawValue
    @AppStorage(ShelfTint.storageKey) private var shelfTints = ""
    @AppStorage(NoteMarkdown.storageKey) private var markdownNotes = ""
    @State private var isCommandVisible = false
    @State private var showArchived = false
    @State private var searchQuery = ""
    @State private var commandDraft = ""
    @State private var isRouting = false
    /// Demande en cours : Échap ou ✕ l'annulent.
    @State private var routeTask: Task<Void, Never>?
    /// Dictée abandonnée (✕, Échap, note vocale) : son texte, même arrivé en
    /// retard, n'est ni affiché ni envoyé.
    @State private var dictationCancelled = false
    @State private var dictationError: SpeechRecognizerError?
    /// Note vocale en cours, dans le registre du NoteStore (`beginVoiceNote`).
    @State private var voiceSession: UUID?
    /// Fin de note vocale en cours (arrêt, transcription, ajout) : ⌘Q l'attend.
    @State private var voiceFinish: Task<Void, Never>?
    @State private var renamingNote: Note?
    @State private var reminderNote: Note?
    @State private var renameDraft = ""
    @State private var confirmDelete: Note?
    @AppStorage(NoteGrouping.storageKey) private var groupingRaw = NoteGrouping.recent.rawValue
    /// Nombre de notes et serveur, calculés au clic sur « Ranger avec JEV… »
    /// (pas à chaque rendu : ni lecture du trousseau ni parcours des notes).
    @State private var jevPrompt: JEVPrompt?
    /// Rayon montré, gardé d'une ouverture à l'autre.
    @AppStorage(ShelfChoice.storageKey) private var shelfRaw = ShelfChoice.all.raw
    @State private var showsAllShelves = false
    /// Rayon survolé par une note qu'on y dépose.
    @State private var dropTarget: ShelfChoice?
    @State private var bulkDelete: [Note] = []
    @State private var themingNote: Note?
    @State private var collapsedThemes: Set<String> = []

    @FocusState private var isSearchFocused: Bool
    @FocusState private var isCommandFocused: Bool

    var body: some View {
        // Les couleurs du thème sont lues à la création des vues : changer de
        // thème reconstruit l'arbre (les notes et l'état ci-dessus restent).
        mainLayers
            .id(colorTheme)
            .tint(Palette.accentColor)
            .animation(.spring(response: 0.28, dampingFraction: 0.86), value: isSidebarVisible)
            .animation(.spring(response: 0.24, dampingFraction: 0.9), value: isCommandVisible)
            .animation(.easeInOut(duration: 0.2), value: store.toast)
            .onAppear {
                store.loadNotes()
                store.handleStopRequests()
                // Une réunion que l'app n'a pas pu finir (quittée, plantée).
                meetings.recover(store: store)
                // Micro arrêté seul (appel, micro débranché) : on garde ce qui a été capté.
                voiceRecorder.onInterrupted = { finishVoiceNote(interrupted: true) }
                // Après la mise à jour du protocole Wi-Fi : les anciens appairages
                // ont été effacés. Dit une fois, ici, sans ouvrir les Réglages.
                if UserDefaults.standard.bool(forKey: LANSyncServer.enabledKey), LANSyncServer.shared.pairing.takeRepairingNotice() {
                    store.showToast(LANPairing.repairingNotice, symbol: "lock.shield", duration: 12)
                }
            }
            .modifier(NotificationHandlers(view: self))
            // La barre de lecture suit la note affichée : une autre note, plus de lecture.
            .onChange(of: store.currentNote?.uuid) { _, _ in
                voicePlayer.stop()
                // Une autre note : la question d'un rappel ne vaut plus.
                store.dismissReminderChoice()
            }
            // « Appliquer : … » qui demande l'heure : la barre s'ouvre sur la question.
            .onChange(of: store.reminderChoice?.id) { _, id in
                guard id != nil, let choice = store.reminderChoice, !isCommandVisible else { return }
                commandDraft = choice.question
                isCommandVisible = true
            }
            .onChange(of: speechRecognizer.transcript) { _, newValue in
                if !newValue.isEmpty, !dictationCancelled { commandDraft = newValue }
            }
            .onChange(of: speechRecognizer.isListening) { _, listening in
                if AIStore.shouldSubmitDictation(isListening: listening, draft: commandDraft,
                                                 isRouting: isRouting, cancelled: dictationCancelled) {
                    submitCommand()
                }
            }
            .sheet(item: $renamingNote) { note in renameSheet(for: note) }
            // Rédaction demandée à la barre (décision 11) : rien n'est écrit sans un choix.
            .sheet(item: store.writingPreviewBinding) { preview in
                WritingPreviewView(opened: preview).environmentObject(store)
            }
            .modifier(MeetingSheets(isStarting: $isStartingMeeting, store: store))
            .sheet(item: $reminderNote) { note in
                ReminderSheet(
                    onAdd: { at, kinds in addReminder(to: note, at: at, kinds: kinds); reminderNote = nil },
                    onCancel: { reminderNote = nil }
                )
            }
            .sheet(item: $themingNote) { note in
                ShelfSheet(note: note, store: store) { themingNote = nil }
            }
            .alert("Ranger avec JEV ?", isPresented: Binding(get: { jevPrompt != nil }, set: { if !$0 { jevPrompt = nil } }),
                   presenting: jevPrompt) { _ in
                Button("Envoyer et ranger") { Task { await store.classifyWithJEV() } }
                Button("Annuler", role: .cancel) {}
            } message: { prompt in
                Text(ThemeClassificationFeature.confirmation(count: prompt.count, server: prompt.server, custom: prompt.shelves))
            }
            .alert("Supprimer \(bulkDelete.count) note(s) ?", isPresented: Binding(get: { !bulkDelete.isEmpty }, set: { if !$0 { bulkDelete = [] } })) {
                Button("Supprimer", role: .destructive) { store.deleteNotes(bulkDelete); bulkDelete = [] }
                Button("Annuler", role: .cancel) { bulkDelete = [] }
            } message: {
                Text("Elles disparaissent de tous tes appareils à la prochaine synchro. Archiver les garde de côté sans les supprimer.")
            }
            .alert("Supprimer cette note ?", isPresented: deleteAlertBinding, presenting: confirmDelete) { note in
                Button("Supprimer", role: .destructive) { store.deleteNote(note) }
                Button("Annuler", role: .cancel) {}
            } message: { note in
                Text(store.isRecordingVoiceNote(in: note.uuid)
                     ? "« \(displayTitle(note)) » sera supprimée, et la note vocale en cours d'enregistrement abandonnée."
                     : "« \(displayTitle(note)) » sera supprimée. Les notes vides se suppriment sans confirmation.")
            }
            .alert("Reconnaissance vocale", isPresented: Binding(get: { dictationError != nil }, set: { if !$0 { dictationError = nil } }),
                   presenting: dictationError) { error in
                // Seul un refus d'accès se règle dans Confidentialité.
                if case .notAuthorized = error {
                    Button("Ouvrir les Réglages Système") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Button("Annuler", role: .cancel) {}
                } else {
                    Button("OK", role: .cancel) {}
                }
            } message: { error in
                Text(Self.dictationMessage(error))
            }
    }

    private var deleteAlertBinding: Binding<Bool> {
        Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })
    }

    /// Deux colonnes : le volet des notes (optionnel, persistant) pousse
    /// l'éditeur au lieu de le recouvrir ; la demande ⌘K et le toast flottent
    /// uniquement au-dessus de la colonne éditeur.
    private var mainLayers: some View {
        HStack(spacing: 0) {
            if isSidebarVisible {
                sidebarPane
                    .frame(width: Self.sidebarWidth)
                    .transition(.move(edge: .leading))
                Rectangle()
                    .fill(Palette.lineColor)
                    .frame(width: 1)
            }
            editorColumn
        }
        .background(Palette.contentColor)
        .ignoresSafeArea()
    }

    private static let sidebarWidth: CGFloat = 260

    private var editorColumn: some View {
        ZStack(alignment: .top) {
            Palette.contentColor

            VStack(spacing: 0) {
                topBar
                if let note = store.currentNote, let shelf = store.awaitedShelf(of: note) {
                    Text("Elle ira dans \(shelf) dès la première frappe.")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.secondaryColor)
                        .padding(.top, 6)
                }
                if voiceRecorder.isRecording {
                    VoiceRecordingBanner(recorder: voiceRecorder, onStop: { finishVoiceNote() }, onCancel: cancelVoiceNote)
                }
                if meetings.isRecording { MeetingBanner().environmentObject(store) }
                editorArea
                if let note = store.currentNote, !note.isVault {
                    let images = NoteAttachments.imageNames(in: note.content)
                    if !images.isEmpty {
                        NoteImageStrip(noteUUID: note.uuid, names: images) { name in
                            store.removeImage(named: name, from: note)
                            store.showToast("Image retirée", symbol: "trash")
                        }
                    }
                    let recordings = NoteAttachments.audioNames(in: note.content)
                    if !recordings.isEmpty {
                        VoiceNoteStrip(noteUUID: note.uuid, names: recordings, player: voicePlayer,
                                       meetings: meetings.meetingAudio(in: note, root: store.attachmentsRoot),
                                       onTranscribe: meetings.transcribing(note, store: store)) { name in
                            store.removeVoiceNote(named: name, from: note)
                            store.showToast("Enregistrement supprimé", symbol: "trash")
                        }
                    }
                    MeetingStrip(note: note).environmentObject(store).id(note.uuid)
                }
            }

            if isCommandVisible {
                VStack(spacing: 8) {
                    commandField
                    // L'heure du rappel manque : la barre demande (décision 8).
                    if let choice = store.reminderChoice {
                        ReminderChoiceView(choice: choice, onChoose: { chooseReminderTime($0, for: choice) },
                                           onDismiss: { store.dismissReminderChoice() })
                            .transition(.opacity)
                    }
                }
                .padding(.top, 44)
                .padding(.horizontal, 16)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            toastView
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    /// Les commandes de menu et de l'AppDelegate arrivent par notifications.
    private struct NotificationHandlers: ViewModifier {
        let view: NoteListView

        func body(content: Content) -> some View {
            let center = NotificationCenter.default
            // En deux temps : une seule chaîne est trop longue pour le vérificateur de types.
            let first = content
                .onReceive(center.publisher(for: .alphaNoteCreateNote)) { _ in view.createNote() }
                .onReceive(center.publisher(for: .alphaNoteToggleSidebar)) { _ in view.toggleSidebar() }
                .onReceive(center.publisher(for: .alphaNoteFocusSearch)) { _ in view.openSearch() }
                .onReceive(center.publisher(for: .alphaNoteToggleCommandField)) { _ in view.toggleCommandField() }
                .onReceive(center.publisher(for: .alphaNoteUndoBarAction)) { _ in view.store.undoBarAction() }
                .onReceive(center.publisher(for: .alphaNoteConvertToList)) { _ in view.store.convertCurrentNoteToList() }
                .onReceive(center.publisher(for: .alphaNoteToggleVoiceNote)) { _ in view.toggleVoiceNote() }
                .onReceive(center.publisher(for: .alphaNoteToggleMeeting)) { _ in view.toggleMeeting() }
                .onReceive(center.publisher(for: .alphaNoteAddImage)) { _ in view.chooseImages() }
            return first
                .onReceive(center.publisher(for: .alphaNoteToggleMarkdown)) { _ in view.toggleMarkdown() }
                .onReceive(center.publisher(for: .alphaNoteNavigateNext)) { _ in view.store.navigateNext() }
                .onReceive(center.publisher(for: .alphaNoteNavigatePrevious)) { _ in view.store.navigatePrevious() }
                .onReceive(center.publisher(for: .alphaNoteNextShelf)) { _ in view.stepShelf(by: 1) }
                .onReceive(center.publisher(for: .alphaNotePreviousShelf)) { _ in view.stepShelf(by: -1) }
                .onReceive(center.publisher(for: .alphaNoteTogglePin)) { _ in view.togglePinCurrent() }
                .onReceive(center.publisher(for: .alphaNoteArchiveCurrent)) { _ in view.archiveCurrent() }
                .onReceive(center.publisher(for: .alphaNoteDeleteCurrent)) { _ in view.deleteCurrent() }
                .onReceive(center.publisher(for: .alphaNoteSetMode)) { notification in view.setMode(notification.object as? NoteMode) }
                .onReceive(center.publisher(for: .alphaNoteDidSync)) { _ in view.store.flushPendingSaves(); view.store.loadNotes() }
                .onReceive(center.publisher(for: .alphaNoteWindowWillHide)) { _ in view.windowWillHide() }
                .onReceive(center.publisher(for: .alphaNoteEscape)) { _ in view.handleEscape() }
        }
    }

    fileprivate func openSearch() {
        isSidebarVisible = true
        DispatchQueue.main.async { isSearchFocused = true }
    }

    fileprivate func togglePinCurrent() {
        if let note = store.currentNote { store.togglePin(note) }
    }

    fileprivate func archiveCurrent() {
        guard let note = store.currentNote else { return }
        let stoppedTimer = store.archiveNote(note)
        store.showToast(NoteStore.archivedToast(count: 1, stoppedTimers: stoppedTimer ? 1 : 0), symbol: "archivebox")
    }

    fileprivate func deleteCurrent() {
        if let note = store.currentNote { requestDelete(note) }
    }

    /// Une note de texte, au coffre ou non : les autres modes ont leur propre mise en forme.
    fileprivate func toggleMarkdown() {
        guard let note = store.currentNote, let body = store.markdownBody(of: note), !NoteMarkdown.isBlank(body) else { return }
        markdownBinding(for: note).wrappedValue.toggle()
    }

    private func markdownBinding(for note: Note) -> Binding<Bool> {
        Binding(get: { interpretedBody(of: note) != nil },
                set: { markdownNotes = NoteMarkdown.setting($0, for: note.uuid, in: markdownNotes) })
    }

    /// Texte à montrer interprété ; nil : la note s'ouvre dans l'éditeur.
    private func interpretedBody(of note: Note) -> String? {
        guard NoteMarkdown.isInterpreted(note.uuid, in: markdownNotes), let body = store.markdownBody(of: note),
              !NoteMarkdown.isBlank(body) else { return nil }
        return body
    }

    fileprivate func setMode(_ mode: NoteMode?) {
        guard let mode, let note = store.currentNote else { return }
        store.setMode(mode, for: note)
    }

    // MARK: - Réunion

    /// Termine la réunion en cours, ou ouvre la feuille de départ.
    fileprivate func toggleMeeting() {
        if meetings.isRecording {
            meetings.finish()
        } else if voiceRecorder.isRecording {
            store.showToast("Termine d'abord la note vocale.", symbol: "mic")
        } else {
            abandonDictation()
            voicePlayer.stop()
            isStartingMeeting = true
        }
    }

    // MARK: - Images (lot F)

    /// « Ajouter une image… » (menu Notes) : une ou plusieurs images du disque.
    fileprivate func chooseImages() {
        guard let note = store.currentNote else { return }
        if let refusal = store.imageRefusal(noteUUID: note.uuid) {
            store.showToast(refusal, symbol: "lock")
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Ajouter"
        guard panel.runModal() == .OK else { return }
        addImages(panel.urls.map { .file($0) })
    }

    /// Images collées, déposées ou choisies : jointes à la note ouverte, une
    /// à la fois hors du fil principal, puis leur texte reconnu sur le Mac
    /// (Réglages › Général). Le message dit ce qui n'a pas été ajouté.
    private func addImages(_ images: [NoteStore.ImageSource]) {
        guard let note = store.currentNote else { return }
        Task { await store.importImages(images, toNoteUUID: note.uuid) }
    }

    // MARK: - Note vocale

    /// Démarre une note vocale dans la note courante, ou termine celle en cours.
    fileprivate func toggleVoiceNote() {
        if voiceRecorder.isRecording {
            finishVoiceNote()
            return
        }
        guard !voiceRecorder.isStarting else { return }
        guard let note = store.currentNote else { return }
        guard !note.isVault else {
            store.showToast("Pas de note vocale dans une note sécurisée : l'audio ne serait pas chiffré.", symbol: "lock.fill")
            return
        }
        // Le minuteur remplace le texte à l'écran : la transcription n'y serait pas visible.
        guard note.keyword != "timer" else {
            store.showToast("Pas de note vocale dans un minuteur : le texte transcrit n'y serait pas visible.", symbol: "timer")
            return
        }
        abandonDictation()
        voicePlayer.stop()
        // Inscrite avant le départ : aucun nettoyage ne supprime la note,
        // même vide, tant que l'enregistrement n'y est pas ajouté.
        let session = store.beginVoiceNote(noteUUID: note.uuid) { [voiceRecorder, store] in
            voiceRecorder.cancel()
            store.showToast("Note supprimée : l'enregistrement en cours est abandonné.", symbol: "mic.slash")
        }
        voiceSession = session
        Task {
            if await voiceRecorder.start(noteUUID: note.uuid) {
                // ⌘Q pendant l'enregistrement : il est terminé et ajouté avant
                // de quitter. Posée seulement une fois parti : un départ raté
                // (l'enregistrement précédent se termine encore) ne retire pas
                // la garde de celui-là.
                QuitDuringVoiceNote.arm(for: session) { await finishVoiceNoteBeforeQuit() }
            } else {
                store.endVoiceNote(session)
                if voiceSession == session { voiceSession = nil }
                store.showToast(voiceRecorder.error ?? "Enregistrement impossible.", symbol: "mic.slash")
            }
        }
    }

    /// L'enregistrement rejoint la note où il a commencé, même si une autre
    /// note est affichée entre-temps ; le toast dit ce qui a été gardé.
    @discardableResult
    private func finishVoiceNote(interrupted: Bool = false) -> Task<Void, Never>? {
        if let voiceFinish { return voiceFinish }
        guard voiceRecorder.isRecording else { return nil }
        let session = voiceSession
        voiceSession = nil
        let task = Task {
            defer {
                store.endVoiceNote(session)
                voiceFinish = nil
                QuitDuringVoiceNote.disarm(session)
            }
            guard let result = await voiceRecorder.stop() else {
                store.showToast("Enregistrement trop court : rien n'a été gardé.", symbol: "mic.slash")
                return
            }
            let outcome = store.addVoiceNote(result)
            let kept = outcome == .added || outcome == .revived || outcome == .revivedAudioLost
            store.showToast(NoteStore.voiceNoteMessage(outcome, transcript: result.transcript,
                                                       issue: voiceRecorder.transcriptionIssue, interrupted: interrupted),
                            symbol: kept ? "waveform" : "mic.slash")
        }
        voiceFinish = task
        return task
    }

    /// ⌘Q pendant une note vocale : la termine, ou attend la fin déjà lancée.
    private func finishVoiceNoteBeforeQuit() async {
        await finishVoiceNote()?.value
    }

    /// « Annuler » dans la bannière : rien n'est gardé, c'est voulu.
    private func cancelVoiceNote() {
        voiceRecorder.cancel()
        store.endVoiceNote(voiceSession)
        QuitDuringVoiceNote.disarm(voiceSession)
        voiceSession = nil
    }

    fileprivate func windowWillHide() {
        store.flushPendingSaves()
        // Fenêtre cachée ou app quittée : on quitte la note, une ligne
        // « thème : X » tapée devient l'étagère.
        store.leaveOpenNote()
        // Une lecture ne continue pas, fenêtre cachée, sans rien pour l'arrêter.
        voicePlayer.stop()
        if autoCleanup { store.deleteEmptyNotes() }
        store.resetShelfOrder()
        closeOverlays()
    }

    // MARK: - Barre supérieure

    private var topBar: some View {
        GeometryReader { proxy in topBar(width: proxy.size.width) }
            .frame(height: 38)
    }

    private func topBar(width: CGFloat) -> some View {
        HStack(spacing: 10) {
            Button { toggleSidebar() } label: {
                Image(systemName: "sidebar.leading")
                    .font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.secondaryColor)
            .help("Liste des notes (⌥⌘L)")

            if let note = store.currentNote {
                HStack(spacing: 6) {
                    if note.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Palette.accent2Color)
                    }
                    NoteTitleField(note: note, font: .system(size: 12, weight: .medium)) { edited, title in
                        store.renameNote(edited, to: title)
                    }
                    .foregroundStyle(Palette.secondaryColor)
                    .frame(maxWidth: 260, alignment: .leading)
                }
            }

            Spacer(minLength: 8)

            if let note = store.currentNote {
                if voiceRecorder.isRecording || (!note.isVault && note.keyword != "timer") {
                    Button { toggleVoiceNote() } label: {
                        Image(systemName: voiceRecorder.isRecording ? "stop.circle.fill" : "mic")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(voiceRecorder.isRecording ? Color.red : Palette.secondaryColor)
                    }
                    .buttonStyle(.plain)
                    .help(voiceRecorder.isRecording ? "Terminer la note vocale (⌥⌘R)" : "Note vocale : enregistrer et transcrire (⌥⌘R)")
                    .accessibilityIdentifier("voiceNoteButton")
                }
                if !meetings.isRecording {
                    Button { toggleMeeting() } label: {
                        Image(systemName: "person.wave.2")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Palette.secondaryColor)
                    }
                    .buttonStyle(.plain)
                    .help("Réunion : enregistrer, transcrire et résumer, ou importer un fichier audio (⌥⌘U)")
                    .accessibilityLabel("Réunion")
                    .accessibilityIdentifier("meetingButton")
                }
                let chosen = note.shelf ?? store.awaitedShelf(of: note)
                ShelfTag(chosen: chosen, proposed: chosen == nil ? store.theme(of: note) : nil) { themingNote = note }
                    .frame(maxWidth: 150, alignment: .trailing)
                    .help("Rayon de la note")
                if let body = store.markdownBody(of: note) {
                    MarkdownSwitch(isInterpreted: markdownBinding(for: note), compact: width < 620,
                                   font: .system(size: 9, weight: .bold))
                        .disabled(NoteMarkdown.isBlank(body))
                        .opacity(NoteMarkdown.isBlank(body) ? 0.4 : 1)
                }
                modeChip(for: note)
                noteMenu(for: note)
            }

            Button { createNote() } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.accent2Color)
            .help(newNoteShelf.map { "Nouvelle note dans \($0) (⌥⌘N)" } ?? "Nouvelle note (⌥⌘N)")
        }
        .padding(.leading, isSidebarVisible ? 14 : 76) // feux tricolores
        .padding(.trailing, 14)
        .frame(height: 38)
        .background(Palette.windowColor)
    }

    private func modeChip(for note: Note) -> some View {
        let mode = NoteMode(rawValue: note.keyword) ?? .plain
        return Menu {
            ForEach(NoteMode.allCases, id: \.self) { candidate in
                Button {
                    store.setMode(candidate, for: note)
                } label: {
                    Label(candidate.title, systemImage: candidate.symbol)
                }
                .disabled(candidate == mode)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: mode.symbol)
                    .font(.system(size: 9, weight: .bold))
                Text(mode.label)
                    .font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(ModePalette.foreground(mode))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule(style: .continuous).fill(ModePalette.background(mode)))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Mode de la note — la première ligne (math, list, code, timer) le change aussi")
    }

    /// Ajoute une ligne de rappel à la note : relecture de la version à jour (après les sauvegardes en attente).
    private func addReminder(to note: Note, at: Date, kinds: Set<ReminderKind>) {
        store.flushPendingSaves()
        guard var fresh = Note.fetchByUUID(note.uuid), !fresh.isVault else { return }
        fresh.content = Reminders.withReminder(fresh.content, at: at, kinds: kinds)
        store.updateNote(fresh)
        let stamp = Reminders.formatter().string(from: at)
        store.showToast("Rappel ajouté : \(stamp)", symbol: "bell")
        ReminderScheduler.shared.checkPermission { allowed in
            guard allowed == false else { return }
            store.showToast("Rappel ajouté (\(stamp)), mais les notifications d'AlphaNote sont refusées : "
                            + "autorise-les dans Réglages Système › Notifications, sinon il ne s'affichera pas.",
                            symbol: "bell.slash", duration: 12)
        }
    }

    private func noteMenu(for note: Note) -> some View {
        Menu {
            Button { toggleCommandField() } label: { Label("Demande en langage naturel…", systemImage: "sparkles") }
            Divider()
            Button { store.togglePin(note) } label: {
                Label(note.isPinned ? "Désépingler" : "Épingler", systemImage: note.isPinned ? "pin.slash" : "pin")
            }
            Button { beginRename(note) } label: { Label("Renommer…", systemImage: "pencil") }
            if !note.isVault { Button { reminderNote = note } label: { Label("Rappel…", systemImage: "bell") } }
            Button { themingNote = note } label: { Label("Ranger dans un rayon…", systemImage: "tag") }
            Button { store.duplicateNote(note) } label: { Label("Dupliquer", systemImage: "plus.square.on.square") }
            Button { copyNote(note) } label: { Label("Copier le contenu", systemImage: "doc.on.doc") }
                .disabled(store.plaintext(of: note) == nil)
            if note.isVault, vault.isUnlocked {
                Button { vault.lockNow() } label: { Label("Verrouiller le coffre", systemImage: "lock") }
            }
            Divider()
            Button {
                let stoppedTimer = store.archiveNote(note)
                store.showToast(NoteStore.archivedToast(count: 1, stoppedTimers: stoppedTimer ? 1 : 0), symbol: "archivebox")
            } label: {
                Label("Archiver", systemImage: "archivebox")
            }
            Button(role: .destructive) { requestDelete(note) } label: { Label("Supprimer", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.secondaryColor)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    // MARK: - Zone d'édition

    @ViewBuilder
    private var editorArea: some View {
        if let note = store.currentNote {
            ZStack {
                switch Self.editorKind(for: note, vaultUnlocked: vault.isUnlocked, unopenable: store.isUnopenable(note)) {
                case .timer:
                    timerView(for: note)
                        .id(note.uuid)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .vaultLock:
                    // Note sécurisée, coffre fermé (ou pas encore de mot de
                    // passe : la note attend en mémoire d'être chiffrée), ou
                    // chiffrée avec un autre mot de passe maître.
                    VaultLockView(title: note.effectiveTitle)
                        .environmentObject(store)
                        .id(note.uuid)
                case .editor:
                    // Interprété : l'éditeur reste dessous, avec son historique d'annulation.
                    let body = interpretedBody(of: note)
                    let interpreted = body != nil
                    NoteEditorView(
                        text: contentBinding(for: note),
                        mode: NoteMode(rawValue: note.keyword) ?? .plain,
                        fontSize: fontSize,
                        checkTrigger: listCheckTrigger,
                        isActive: !interpreted,
                        onEscape: handleEscape,
                        // Coller ou déposer une image : pièce jointe, texte reconnu (lot F).
                        onImages: store.imageRefusal(noteUUID: note.uuid) != nil ? nil : { addImages($0) }
                    )
                    .id(note.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(interpreted ? 0 : 1)
                    .accessibilityHidden(interpreted)
                    if let body {
                        MarkdownNoteView(text: body, fontSize: fontSize) { line in
                            let content = contentBinding(for: note)
                            if let toggled = NoteMarkdown.toggledTask(content.wrappedValue, line: line) { content.wrappedValue = toggled }
                        }
                        .equatable()
                        .id(note.uuid)
                    }
                }

                TrackpadSwipeMonitorView(
                    onSwipeLeft: { store.navigateNext() },
                    onSwipeRight: { store.navigatePrevious() }
                )
                .allowsHitTesting(false)
            }
        } else {
            Spacer()
        }
    }

    enum EditorKind: Equatable { case timer, vaultLock, editor }

    /// Ce qui occupe la zone d'édition. Le coffre d'abord : une note
    /// sécurisée dont la première ligne est « timer » reste fermée tant que le
    /// coffre l'est (même ordre qu'iOS et Android).
    static func editorKind(for note: Note, vaultUnlocked: Bool, unopenable: Bool) -> EditorKind {
        if note.isVault, !vaultUnlocked || unopenable { return .vaultLock }
        if note.keyword == "timer" { return .timer }
        return .editor
    }

    private func timerView(for note: Note) -> TimerNoteView {
        let parameters = store.timerParameters(for: note)
        let session = TimerRegistry.shared.session(for: note.uuid, defaultMode: parameters.mode, defaultSeconds: parameters.seconds)
        return TimerNoteView(session: session, noteSetting: parameters,
                             noteRepeatDays: note.isVault ? nil : NoteStore.alarmRepeatDays(content: note.content)) { mode, seconds in
            store.updateTimerLine(noteID: note.id, mode: mode, seconds: seconds)
        }
    }

    private func contentBinding(for note: Note) -> Binding<String> {
        Binding(
            get: {
                // Les lignes de pièces jointes ne s'affichent pas dans le texte,
                // comme sur iPhone et Android : notes vocales en barre de lecture
                // et images en vignettes sous l'éditeur (NoteImageStrip), ni
                // modifiables ni cochables par erreur ici.
                guard let id = note.id, let current = store.notes.first(where: { $0.id == id }) else {
                    return NoteAttachments.visibleText(store.plaintext(of: note) ?? "")
                }
                // Note sécurisée : déchiffrée pour l'affichage seulement.
                return NoteAttachments.visibleText(store.plaintext(of: current) ?? "")
            },
            set: { typed in
                guard let id = note.id, var current = store.notes.first(where: { $0.id == id }),
                      let stored = store.plaintext(of: current) else { return }
                let newValue = NoteAttachments.withImages(typed, content: stored)
                guard stored != newValue else { return }
                current.content = newValue
                store.edit(current)
            }
        )
    }

    // MARK: - Champ de demande (⌘K)

    private var commandField: some View {
        // Les mêmes règles que celles qui agissent ; rien de reconnu : Boîte de réception.
        let rule = CommandRule.match(commandDraft)
        let preview = rule?.mode ?? .plain
        return HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.accent2Color)

            TextField("Demande : « minuteur 25 min », « courses : pain, lait », « 12 km to mi »…", text: $commandDraft)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($isCommandFocused)
                .onSubmit(submitCommand)
                // Échap devant la question d'un rappel : la question seule
                // disparaît, rien n'est créé, le brouillon reste.
                .onExitCommand { if store.reminderChoice != nil { store.dismissReminderChoice() } else { closeCommandField() } }
                // Le brouillon change : la question ne vaut plus pour lui.
                .onChange(of: commandDraft) { _, draft in
                    if let choice = store.reminderChoice, draft.trimmingCharacters(in: .whitespacesAndNewlines) != choice.question {
                        store.dismissReminderChoice()
                    }
                }

            if !commandDraft.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(CommandRule.pillText(for: rule))
                    .help(rule == nil ? "Aucune règle ne reconnaît la demande : elle ira dans la note « Boîte de réception »."
                          : rule == .writing ? "Entrée rédige la note (traduire, résumer, réécrire) et montre un aperçu avant d'écrire." : "Ce que fera Entrée")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(ModePalette.foreground(preview))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(ModePalette.background(preview)))
            }

            if isRouting || speechRecognizer.isListening {
                ProgressView().controlSize(.small)
            }

            Button {
                Task {
                    if speechRecognizer.isListening {
                        speechRecognizer.stopListening()
                    } else {
                        dictationCancelled = false
                        // startListening() ne lève pas : les échecs arrivent par `error`.
                        try? await speechRecognizer.startListening()
                        if let error = speechRecognizer.error { dictationError = error }
                    }
                }
            } label: {
                Image(systemName: speechRecognizer.isListening ? "waveform.circle.fill" : "mic.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(speechRecognizer.isListening ? Palette.dangerColor : Palette.secondaryColor)
                    .symbolEffect(.pulse, isActive: speechRecognizer.isListening)
            }
            .buttonStyle(.plain)
            .help(speechRecognizer.isListening ? "Arrêter l'écoute" : "Dicter")

            Button { closeCommandField() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondaryColor.opacity(0.7))
            }
            .buttonStyle(.plain)
            .help(isRouting ? "Annuler la demande (Échap)" : "Fermer (Échap)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Palette.fieldColor)
                .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Palette.accentColor.opacity(0.6), lineWidth: 1)
        )
        .onAppear { DispatchQueue.main.async { isCommandFocused = true } }
    }

    /// Une demande appliquée ferme le champ ; sinon la demande y reste, pour
    /// la corriger, et le message dit pourquoi rien n'a été écrit.
    private func submitCommand() {
        guard !isRouting else { return }
        let question = commandDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { closeCommandField(); return }
        isRouting = true
        routeTask = Task {
            let result = await store.routeQuestion(question)
            guard !Task.isCancelled, result != .cancelled else { return }
            isRouting = false
            routeTask = nil
            // Rédaction : l'aperçu prend la suite, la barre se ferme.
            if result == .applied || result == .previewing {
                commandDraft = ""
                closeCommandField()
            }
        }
    }

    /// Un choix de la question : le rappel est créé (« Annuler » 10 s), la barre se ferme.
    private func chooseReminderTime(_ date: Date, for choice: AIStore.ReminderChoice) {
        Task {
            let result = await store.chooseReminderTime(date, expected: choice.id)
            if result == .applied {
                commandDraft = ""
                closeCommandField()
            }
        }
    }

    /// Échap ou ✕ pendant l'attente : la demande n'écrira rien.
    private func cancelRouting() {
        guard isRouting else { return }
        routeTask?.cancel()
        routeTask = nil
        store.cancelRouting()
        isRouting = false
    }

    /// Dictée abandonnée : ni affichée ni envoyée, même si la reconnaissance
    /// rend son texte après coup.
    private func abandonDictation() {
        guard speechRecognizer.isListening else { return }
        dictationCancelled = true
        commandDraft = ""
        speechRecognizer.cancelListening()
    }

    static func dictationMessage(_ error: SpeechRecognizerError) -> String {
        switch error {
        case .notAuthorized:
            return "AlphaNote a besoin du microphone et de la reconnaissance vocale. Active-les dans Réglages Système › Confidentialité et sécurité."
        case .audioEngineFailedToStart:
            return "Impossible d'accéder au microphone : aucun micro n'est disponible ou il est déjà utilisé. Vérifie l'entrée dans Réglages Système › Son."
        case .notAvailable:
            return "La reconnaissance vocale n'est pas disponible pour le moment (langue non prise en charge ou service indisponible)."
        default:
            return error.errorDescription ?? "La dictée a échoué."
        }
    }

    fileprivate func toggleCommandField() {
        if isCommandVisible { closeCommandField() } else { isCommandVisible = true }
    }

    private func closeCommandField() {
        abandonDictation()
        cancelRouting()
        store.dismissReminderChoice()
        isCommandVisible = false
        refocusEditor()
    }

    // MARK: - Volet des notes

    private var sidebarPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.secondaryColor)
                TextField("Rechercher", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($isSearchFocused)
                    .onSubmit { openFirstResultOrSearch() }
                    .onExitCommand { closeSidebar() }
                    .onMoveCommand { direction in moveSelection(direction) }
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                        store.semanticSearchResults = []
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.secondaryColor)
                }
                Menu {
                    Picker("Trier la liste", selection: $groupingRaw) {
                        ForEach(NoteGrouping.allCases, id: \.rawValue) { mode in
                            Label(mode.title, systemImage: mode.symbol).tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: grouping == .recent ? "line.3.horizontal.decrease" : grouping.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(grouping == .recent ? Palette.secondaryColor : Palette.accentColor)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Trier la liste : \(grouping.title.lowercased())")
                .accessibilityIdentifier("groupingMenu")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.fieldColor))
            .padding(.horizontal, 12)
            .padding(.top, 44) // sous les feux tricolores
            .padding(.bottom, 8)
            .onChange(of: searchQuery) { _, newValue in
                if newValue.trimmingCharacters(in: .whitespaces).isEmpty {
                    store.semanticSearchResults = []
                } else {
                    Task { await store.semanticSearch(query: newValue) }
                }
            }

            if !isSearching {
                shelfColumn
                Divider().padding(.horizontal, 12)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if !isSearching {
                            ShelfNotice(choice: shelf, unsorted: unsortedCount, progress: store.classification, askJEV: askToClassifyWithJEV)
                                .font(.system(size: 11))
                                .padding(.horizontal, 12)
                                .padding(.top, 8)
                                .padding(.bottom, 2)
                        }
                        let pinned = filteredNotes.filter(\.isPinned)
                        let others = settledNotes(filteredNotes.filter { !$0.isPinned })
                        let proposed = proposedNotes(filteredNotes.filter { !$0.isPinned })

                        if !pinned.isEmpty {
                            sectionHeader("Épinglées", systemImage: "pin.fill")
                            ForEach(pinned, id: \.id) { note in noteRow(note, archived: false) }
                        }
                        if isGrouped {
                            ForEach(groupedSections(of: others), id: \.title) { section in
                                groupHeader(section.title, notes: section.notes)
                                if !collapsedThemes.contains(collapseKey(section.title)) {
                                    ForEach(section.notes, id: \.id) { note in noteRow(note, archived: false) }
                                }
                            }
                        } else if !others.isEmpty {
                            if !pinned.isEmpty { sectionHeader("Notes", systemImage: nil) }
                            ForEach(others, id: \.id) { note in noteRow(note, archived: false) }
                        }
                        if !proposed.isEmpty {
                            sectionHeader("Proposées", systemImage: "tag")
                            ForEach(proposed, id: \.id) { note in noteRow(note, archived: false) }
                        }
                        let nearby = nearbyNotes
                        if !nearby.isEmpty {
                            sectionHeader("Notes proches", systemImage: "text.magnifyingglass")
                            ForEach(nearby, id: \.id) { note in noteRow(note, archived: false) }
                        }
                        if filteredNotes.isEmpty && nearby.isEmpty {
                            Text(isSearching ? "Aucun résultat dans toutes les notes" : shelf == .unsorted ? "Tout est rangé." : "Aucune note ici")
                                .font(.system(size: 12))
                                .foregroundStyle(Palette.secondaryColor)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                        }

                        let archives = store.archivedNotes.filter(isShown)
                        if !archives.isEmpty {
                            Button {
                                withAnimation(.easeInOut(duration: 0.15)) { showArchived.toggle() }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: showArchived ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 9, weight: .bold))
                                    Text("Archives · \(archives.count)")
                                        .font(.system(size: 11, weight: .semibold))
                                    Spacer()
                                }
                                .foregroundStyle(Palette.secondaryColor)
                                .padding(.horizontal, 12)
                                .padding(.top, 12)
                                .padding(.bottom, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if showArchived {
                                ForEach(archives, id: \.id) { note in noteRow(note, archived: true) }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                }
                // Un autre rayon se lit depuis le haut.
                .id(shelfRaw)
                .onChange(of: store.currentIndex) { _, _ in
                    if let id = store.currentNote?.id {
                        withAnimation(.easeInOut(duration: 0.15)) { proxy.scrollTo(id, anchor: .center) }
                    }
                }
            }

            Divider()
            HStack {
                Text(store.classification.map { "JEV range les notes : \($0.done)/\($0.total)" }
                     ?? "\(filteredNotes.count) note\(filteredNotes.count > 1 ? "s" : "")")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(store.classification == nil ? Palette.secondaryColor : Palette.accentColor)
                Spacer()
                Button {
                    NotificationCenter.default.post(name: .alphaNoteOpenSettings, object: nil)
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.secondaryColor)
                .help("Réglages (⌘,)")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(maxHeight: .infinity)
        .background(Palette.sidebarColor)
    }

    /// ↑ / ↓ dans le champ de recherche : change la note sélectionnée sans
    /// quitter le volet (ordre d'affichage : épinglées puis les autres).
    private func moveSelection(_ direction: MoveCommandDirection) {
        let ordered = orderedSidebarNotes
        guard !ordered.isEmpty else { return }
        let currentID = store.currentNote?.id
        let index = ordered.firstIndex(where: { $0.id == currentID })
        let target: Int
        switch direction {
        case .down: target = index.map { min($0 + 1, ordered.count - 1) } ?? 0
        case .up: target = index.map { max($0 - 1, 0) } ?? 0
        default: return
        }
        if let id = ordered[target].id { store.selectNote(id: id) }
    }

    /// Entrée dans la recherche : ouvre le premier résultat (déjà filtré au fil
    /// de la frappe) et rend le focus à l'éditeur.
    private func openFirstResultOrSearch() {
        let ordered = orderedSidebarNotes
        if let first = ordered.first, let id = first.id {
            store.selectNote(id: id)
            refocusEditor()
        } else {
            Task { await store.semanticSearch(query: searchQuery) }
        }
    }

    // MARK: - Rayons

    private var isSearching: Bool { !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var shelf: ShelfChoice { ShelfChoice(raw: shelfRaw) }

    private var unsortedCount: Int { ShelfBar.unsortedCount(store.notes, themes: store.themeByUUID) }

    /// Rayon où ira une nouvelle note : celui qu'on voit, volet ouvert et hors recherche.
    private var newNoteShelf: String? { isSidebarVisible && !isSearching ? shelf.shelfName : nil }

    fileprivate func createNote() {
        store.addNote(onShelf: newNoteShelf)
        closeOverlays()
    }

    fileprivate func stepShelf(by delta: Int) {
        // Volet fermé : l'ouvrir d'abord, sinon le changement ne se verrait pas.
        guard isSidebarVisible else { isSidebarVisible = true; return }
        searchQuery = ""
        shelfRaw = ShelfBar.step(from: shelf, by: delta, names: store.shelfEntries(choice: shelf).map(\.name)).raw
    }

    private func isShown(_ note: Note) -> Bool {
        isSearching ? ShelfBar.matches(note, query: searchQuery, themes: store.themeByUUID)
            : ShelfBar.contains(note, in: shelf, themes: store.themeByUUID)
    }

    /// Dans un rayon : les notes qu'on y a rangées, à part de celles qu'il propose.
    private func settledNotes(_ notes: [Note]) -> [Note] {
        isSearching || shelf.shelfName == nil ? notes : notes.filter { $0.shelf != nil }
    }

    private func proposedNotes(_ notes: [Note]) -> [Note] {
        isSearching || shelf.shelfName == nil ? [] : notes.filter { $0.shelf == nil }
    }

    /// Toutes les notes, les rayons, Sans rayon : toujours en haut du volet.
    private var shelfColumn: some View {
        let entries = store.shelfEntries(choice: shelf)
        let shown = ShelfBar.visible(entries, choice: shelf, expanded: showsAllShelves)
        let rows = VStack(alignment: .leading, spacing: 1) {
            shelfRow(.all, title: "Toutes les notes", symbol: "tray.2", count: store.notes.count)
            ForEach(shown) { entry in
                shelfRow(.shelf(entry.name), title: entry.name,
                         symbol: entry.id == NoteThemes.key(SensitiveText.shelf) ? "lock.open.fill" : "tag.fill", count: entry.count)
            }
            if entries.count > ShelfBar.maxVisible {
                Button { withAnimation(.easeInOut(duration: 0.15)) { showsAllShelves.toggle() } } label: {
                    Text(showsAllShelves ? "Moins de rayons" : "Tous les rayons… (\(entries.count))")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.secondaryColor)
                        .padding(.leading, 30)
                        .padding(.vertical, 3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            shelfRow(.unsorted, title: ShelfBar.unsortedTitle, symbol: "questionmark", count: unsortedCount)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
        // Fenêtre basse ou beaucoup de rayons : ils défilent, les notes gardent leur place.
        return ViewThatFits(in: .vertical) {
            rows
            ScrollView { rows }
        }
        .frame(maxHeight: showsAllShelves ? 300 : 270)
        .fixedSize(horizontal: false, vertical: entries.count <= ShelfBar.maxVisible)
    }

    private func shelfRow(_ place: ShelfChoice, title: String, symbol: String, count: Int) -> some View {
        let selected = shelf.isSame(as: place)
        let targeted = dropTarget.map { $0.isSame(as: place) } ?? false
        // « Toutes » porte l'accent du thème, chaque rayon sa couleur, « Sans rayon » le gris.
        let tint: ShelfTint? = place == .all ? nil : place.shelfName.map { ShelfTint.tint(for: $0, in: shelfTints) } ?? .gris
        return Button { shelfRaw = place.raw } label: {
            HStack(spacing: 7) {
                if let tint {
                    ShelfIcon(tint: tint, symbol: symbol)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 17, height: 17)
                        .foregroundStyle(Palette.accentColor)
                }
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(Palette.textColor)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(count)")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(Palette.secondaryColor)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected ? tint.map(Palette.washColor) ?? Palette.selectionColor : .clear))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(tint.map(Palette.inkColor) ?? Palette.accentColor, lineWidth: targeted ? 1.5 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu { if let name = place.shelfName { ShelfTintPicker(shelf: name) } }
        .onDrop(of: place == .all ? [] : [Self.noteDragType], isTargeted: Binding(
            get: { targeted },
            set: { inside in
                if inside { dropTarget = place } else if targeted { dropTarget = nil }
            }
        )) { providers in drop(providers, on: place) }
    }

    /// Type propre à l'app : déposée sur le texte, une note n'y écrit rien.
    private static let noteDragType = UTType(exportedAs: "be.cobaltfilms.alphanote.note")

    private func dragItem(for note: Note) -> NSItemProvider {
        let provider = NSItemProvider()
        let uuid = note.uuid
        provider.registerDataRepresentation(forTypeIdentifier: Self.noteDragType.identifier, visibility: .ownProcess) { done in
            done(Data(uuid.utf8), nil)
            return nil
        }
        return provider
    }

    private func drop(_ providers: [NSItemProvider], on place: ShelfChoice) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: Self.noteDragType.identifier) { data, _ in
            guard let uuid = data.map({ String(decoding: $0, as: UTF8.self) }) else { return }
            Task { @MainActor in
                guard let note = (store.notes + store.archivedNotes).first(where: { $0.uuid == uuid }) else { return }
                store.fileNote(note, on: place.shelfName)
            }
        }
        return true
    }

    // MARK: - Tri de la liste

    private var grouping: NoteGrouping { NoteGrouping(rawValue: groupingRaw) ?? .recent }

    /// La liste est rangée en sections hors recherche (une recherche traverse tout).
    private var isGrouped: Bool {
        grouping != .recent && !isSearching
    }

    private func groupedSections(of notes: [Note]) -> [(title: String, notes: [Note])] {
        let byUUID = Dictionary(notes.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        return NoteOrganizer.sections(notes, grouping: grouping).map { section in
            (section.title, section.noteUUIDs.compactMap { byUUID[$0] })
        }
    }

    /// Une section repliée dans un mode ne l'est pas dans un autre.
    private func collapseKey(_ title: String) -> String { grouping.rawValue + "/" + NoteThemes.key(title) }

    /// Notes dans l'ordre affiché (flèches et Entrée du champ de recherche).
    private var orderedSidebarNotes: [Note] {
        let pinned = filteredNotes.filter(\.isPinned)
        let unpinned = filteredNotes.filter { !$0.isPinned }
        let others = settledNotes(unpinned), proposed = proposedNotes(unpinned)
        guard isGrouped else { return pinned + others + proposed + nearbyNotes }
        return pinned + groupedSections(of: others)
            .filter { !collapsedThemes.contains(collapseKey($0.title)) }
            .flatMap(\.notes) + proposed
    }

    private func groupHeader(_ title: String, notes: [Note]) -> some View {
        let key = collapseKey(title)
        let collapsed = collapsedThemes.contains(key)
        let muted = title == NoteOrganizer.keepTitle
        return HStack(spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    if collapsed { collapsedThemes.remove(key) } else { collapsedThemes.insert(key) }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                    Text(title.uppercased())
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.6)
                        .lineLimit(1)
                    Text("\(notes.count)")
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .opacity(0.7)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Tri à faire : agir sur toute la section d'un coup.
            if grouping == .triage, title != NoteOrganizer.keepTitle {
                Menu {
                    Button("Archiver ces \(notes.count) notes") {
                        let stoppedTimers = store.archiveNotes(notes)
                        store.showToast(NoteStore.archivedToast(count: notes.count, stoppedTimers: stoppedTimers), symbol: "archivebox")
                    }
                    Button("Supprimer ces \(notes.count) notes…", role: .destructive) { bulkDelete = notes }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 10, weight: .bold))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Archiver ou supprimer toute la section")
            }
        }
        .foregroundStyle(muted ? Palette.secondaryColor : Palette.accentColor)
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private func sectionHeader(_ title: String, systemImage: String?) -> some View {
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage).font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.accent2Color)
            }
            Text(title.uppercased())
                .font(.system(size: 10, weight: .bold))
                .tracking(0.6)
            Spacer()
        }
        .foregroundStyle(Palette.secondaryColor)
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private func noteRow(_ note: Note, archived: Bool) -> some View {
        let selected = !archived && note.id == store.currentNote?.id
        let mode = NoteMode(rawValue: note.keyword) ?? .plain
        return HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(ModePalette.foreground(mode))
                .frame(width: 7, height: 7)
                .padding(.top, 5)
                .opacity(mode == .plain ? 0.35 : 1)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(displayTitle(note))
                        .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(Palette.textColor)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(Self.shortDate(note.updatedAt))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.secondaryColor.opacity(0.85))
                        .monospacedDigit()
                }
                Text(preview(for: note))
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondaryColor)
                    .lineLimit(2)
                // Dans un rayon, son nom sur chaque ligne n'apprendrait rien.
                if isSearching || shelf == .all, let name = store.theme(of: note) {
                    ShelfLabel(name: name, isChosen: note.shelf != nil)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Palette.selectionColor : Color.clear)
        )
        .opacity(archived ? 0.7 : 1)
        .id(note.id)
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onDrag { dragItem(for: note) }
        .onTapGesture {
            if archived {
                store.unarchiveNote(note)
            } else if let id = note.id {
                store.selectNote(id: id)
            }
            refocusEditor()
        }
        .contextMenu {
            Button(note.isPinned ? "Désépingler" : "Épingler") { store.togglePin(note) }
            Button("Renommer…") { beginRename(note) }
            if !note.isVault { Button("Rappel…") { reminderNote = note } }
            Button("Ranger dans un rayon…") { themingNote = note }
            Button("Dupliquer") { store.duplicateNote(note) }
            if archived {
                Button("Désarchiver") { store.unarchiveNote(note) }
            } else {
                Button("Archiver") {
                    // Sans toast d'habitude ; un minuteur arrêté avec la note est dit.
                    if store.archiveNote(note) {
                        store.showToast(NoteStore.archivedToast(count: 1, stoppedTimers: 1), symbol: "archivebox")
                    }
                }
            }
            Divider()
            Button("Supprimer", role: .destructive) { requestDelete(note) }
        }
    }

    /// Hors recherche : le rayon choisi. En recherche : toutes les notes.
    private var filteredNotes: [Note] { store.notes.filter(isShown) }

    /// Notes qui partagent un mot avec la recherche (accents et pluriel
    /// ignorés) sans contenir le texte tapé : à part, sous « Notes proches ».
    private var nearbyNotes: [Note] {
        guard !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let textIDs = Set(filteredNotes.map(\.uuid))
        let live = Dictionary(store.notes.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        return store.semanticSearchResults.compactMap { live[$0.note.uuid] }.filter { !textIDs.contains($0.uuid) && !$0.isVault }
    }

    /// Rien à envoyer sans IA ni adresse : on le dit tout de suite, au lieu de
    /// demander une confirmation pour refuser ensuite.
    private func askToClassifyWithJEV() {
        guard store.canClassifyWithJEV else {
            store.showToast("Active l'IA et indique le serveur JEV dans Réglages › IA.", symbol: "exclamationmark.triangle")
            return
        }
        guard store.jevCandidateCount > 0 else {
            store.showToast(ThemeClassificationFeature.nothingToSend, symbol: "tag")
            return
        }
        jevPrompt = JEVPrompt(count: store.jevCandidateCount, server: store.jevServerName ?? "ton serveur JEV",
                              shelves: store.jevCustomShelves)
    }

    fileprivate func toggleSidebar() {
        if isSidebarVisible { closeSidebar() } else {
            isCommandVisible = false
            store.dismissReminderChoice()
            isSidebarVisible = true
            DispatchQueue.main.async { isSearchFocused = true }
        }
    }

    private func closeSidebar() {
        isSidebarVisible = false
        refocusEditor()
    }

    /// Le volet est un état persistant, pas une superposition : seuls le champ
    /// ⌘K et la dictée se ferment ici.
    fileprivate func closeOverlays() {
        abandonDictation()
        cancelRouting()
        store.dismissReminderChoice()
        isCommandVisible = false
    }

    fileprivate func handleEscape() {
        if isCommandVisible, store.reminderChoice != nil {
            store.dismissReminderChoice()
        } else if isCommandVisible {
            closeCommandField()
        } else {
            NotificationCenter.default.post(name: .alphaNoteHideWindow, object: nil)
        }
    }

    private func refocusEditor() {
        DispatchQueue.main.async {
            guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }),
                  let textView = firstTextView(in: window.contentView) else { return }
            window.makeFirstResponder(textView)
        }
    }

    private func firstTextView(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let textView = view as? NoteTextView { return textView }
        for subview in view.subviews {
            if let found = firstTextView(in: subview) { return found }
        }
        return nil
    }

    // MARK: - Toast

    @ViewBuilder
    private var toastView: some View {
        if let toast = store.toast {
            VStack {
                Spacer()
                HStack(spacing: 8) {
                    Image(systemName: toast.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.accentColor)
                    // Message entier : un diagnostic coupé ne se relit nulle part.
                    Text(toast.text)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.textColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 520, alignment: .leading)
                    // « Annuler », « Appliquer : … » : action de la barre ⌘K.
                    ForEach(toast.actions, id: \.self) { action in
                        Button(action.label) { Task { await store.perform(action) } }
                            .buttonStyle(.borderless)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.accentColor)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Palette.fieldColor)
                        .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
                )
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.lineColor, lineWidth: 1))
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .onTapGesture { store.toast = nil }
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: - Divers

    /// Date courte façon liste de notes : heure si aujourd'hui, « hier »,
    /// jour de la semaine dans les 7 jours, sinon « 23 oct. ».
    static func shortDate(_ date: Date, now: Date = Date()) -> String {
        NoteFormatting.shortDate(date, now: now)
    }

    private func displayTitle(_ note: Note) -> String {
        NoteFormatting.displayTitle(note)
    }

    private func preview(for note: Note) -> String {
        NoteFormatting.preview(for: note)
    }

    private func beginRename(_ note: Note) {
        renameDraft = note.title.isEmpty ? displayTitle(note) : note.title
        renamingNote = note
    }

    /// Une note vide (ni texte, ni titre, ni épingle, ni note vocale en cours)
    /// part sans confirmation ; les autres la demandent.
    fileprivate func requestDelete(_ note: Note) {
        if store.isDisposable(note) {
            store.deleteNote(note)
        } else {
            confirmDelete = note
        }
    }

    private func copyNote(_ note: Note) {
        // Note sécurisée fermée : rien n'est copié, et le presse-papiers garde
        // ce qu'il contenait.
        guard let text = store.plaintext(of: note) else {
            store.showToast("Ouvre le coffre pour copier cette note.", symbol: "lock.fill")
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        store.showToast("Contenu copié", symbol: "doc.on.doc")
    }

    private func renameSheet(for note: Note) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Renommer la note").font(.headline)
            TextField("Nom (vide = première ligne)", text: $renameDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit { store.renameNote(note, to: renameDraft); renamingNote = nil }
            HStack {
                Spacer()
                Button("Annuler") { renamingNote = nil }
                Button("Enregistrer") {
                    store.renameNote(note, to: renameDraft)
                    renamingNote = nil
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 340)
    }
}

// MARK: - Swipe trackpad

private struct TrackpadSwipeMonitorView: NSViewRepresentable {
    let onSwipeLeft: () -> Void
    let onSwipeRight: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSwipeLeft: onSwipeLeft, onSwipeRight: onSwipeRight)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.attach(to: nsView)
        context.coordinator.onSwipeLeft = onSwipeLeft
        context.coordinator.onSwipeRight = onSwipeRight
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Coordinator {
        var onSwipeLeft: () -> Void
        var onSwipeRight: () -> Void
        private weak var view: NSView?
        private var monitor: Any?
        private var tracker = SwipeGestureTracker()

        init(onSwipeLeft: @escaping () -> Void, onSwipeRight: @escaping () -> Void) {
            self.onSwipeLeft = onSwipeLeft
            self.onSwipeRight = onSwipeRight
        }

        deinit { detach() }

        func attach(to view: NSView) {
            self.view = view
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.handle(event)
                return event
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            tracker = SwipeGestureTracker()
        }

        private func handle(_ event: NSEvent) {
            guard let hostWindow = view?.window, event.window === hostWindow else { return }
            switch tracker.handle(phase: event.phase, momentumPhase: event.momentumPhase,
                                  precise: event.hasPreciseScrollingDeltas,
                                  dx: event.scrollingDeltaX, dy: event.scrollingDeltaY) {
            case .right?: onSwipeRight()
            case .left?: onSwipeLeft()
            case nil: break
            }
        }
    }
}

/// Swipe horizontal à deux doigts : une note par geste.
struct SwipeGestureTracker {
    enum Direction: Equatable { case left, right }

    static let threshold: CGFloat = 110
    static let dominance: CGFloat = 1.4
    private var accumulated: CGFloat = 0
    private var didTrigger = false

    /// Un événement de défilement de la fenêtre ; rend le swipe reconnu.
    /// Seuls comptent les doigts posés sur le trackpad (ou la Magic Mouse) :
    /// l'inertie qui suit le geste et les molettes de souris (sans phase, sans
    /// fin) ne changent jamais de note. Un geste ne change qu'une note : le
    /// compte repart au geste suivant, pas à la fin de celui-ci.
    mutating func handle(phase: NSEvent.Phase, momentumPhase: NSEvent.Phase, precise: Bool,
                         dx: CGFloat, dy: CGFloat) -> Direction? {
        guard precise, momentumPhase.isEmpty, !phase.isEmpty else { return nil }
        if phase.contains(.began) || phase.contains(.mayBegin) { reset() }
        guard abs(dx) > 0.5, abs(dx) > abs(dy) * Self.dominance else { return nil }
        accumulated += dx
        guard !didTrigger, abs(accumulated) >= Self.threshold else { return nil }
        didTrigger = true
        return accumulated > 0 ? .right : .left
    }

    private mutating func reset() {
        accumulated = 0
        didTrigger = false
    }
}

extension Notification.Name {
    static let alphaNoteCreateNote = Notification.Name("alphaNoteCreateNote")
    static let alphaNoteToggleSidebar = Notification.Name("alphaNoteToggleSidebar")
    static let alphaNoteFocusSearch = Notification.Name("alphaNoteFocusSearch")
    static let alphaNoteToggleMarkdown = Notification.Name("alphaNoteToggleMarkdown")
    static let alphaNoteToggleCommandField = Notification.Name("alphaNoteToggleCommandField")
    static let alphaNoteUndoBarAction = Notification.Name("alphaNoteUndoBarAction")
    static let alphaNoteConvertToList = Notification.Name("alphaNoteConvertToList")
    static let alphaNoteToggleVoiceNote = Notification.Name("alphaNoteToggleVoiceNote")
    static let alphaNoteToggleMeeting = Notification.Name("alphaNoteToggleMeeting")
    static let alphaNoteAddImage = Notification.Name("alphaNoteAddImage")
    static let alphaNoteNavigateNext = Notification.Name("alphaNoteNavigateNext")
    static let alphaNoteNavigatePrevious = Notification.Name("alphaNoteNavigatePrevious")
    static let alphaNoteNextShelf = Notification.Name("alphaNoteNextShelf")
    static let alphaNotePreviousShelf = Notification.Name("alphaNotePreviousShelf")
    static let alphaNoteTogglePin = Notification.Name("alphaNoteTogglePin")
    static let alphaNoteArchiveCurrent = Notification.Name("alphaNoteArchiveCurrent")
    static let alphaNoteDeleteCurrent = Notification.Name("alphaNoteDeleteCurrent")
    static let alphaNoteSetMode = Notification.Name("alphaNoteSetMode")
    static let alphaNoteOpenHelpCenter = Notification.Name("alphaNoteOpenHelpCenter")
    static let alphaNoteCheckForUpdates = Notification.Name("alphaNoteCheckForUpdates")
    static let alphaNoteOpenSettings = Notification.Name("alphaNoteOpenSettings")
}

/// Ce que « Ranger avec JEV ? » annonce : calculé au clic, pas à chaque rendu.
private struct JEVPrompt {
    let count: Int
    let server: String
    /// Rayons de l'utilisateur proposés avec les autres.
    let shelves: [String]
}
