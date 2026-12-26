import SwiftUI
import PhotosUI

/// Écran d'une note : l'éditeur unique, la puce de mode, le minuteur (mode
/// timer), les images jointes et la barre de commande. Suit toujours la note
/// courante du NoteStore : une demande « minuteur 5 min » qui crée une note
/// l'affiche aussitôt, comme sur macOS et Android.
struct NoteEditScreen: View {
    @EnvironmentObject private var store: NoteStore
    @ObservedObject private var vault = VaultKeyring.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @AppStorage(AppSettings.fontSizeKey) private var fontSize = 17.0
    @AppStorage(AppSettings.listCheckTriggerKey) private var checkTrigger = "/x"
    @AppStorage(AppSettings.confirmDeleteKey) private var confirmDelete = true

    @AppStorage(NoteMarkdown.storageKey) private var markdownNotes = ""

    @State private var editorFocused = false
    @State private var renaming: Note?
    @State private var renameDraft = ""
    @State private var deleting: Note?
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var sharing: ShareContent?
    @State private var viewing: AttachmentRef?
    @State private var theming: Note?
    @StateObject private var voiceRecorder = VoiceNoteRecorder()
    @StateObject private var voicePlayer = VoiceNotePlayer()
    @ObservedObject private var meetings = MeetingController.shared
    @State private var isStartingMeeting = false
    /// Note vocale en cours, dans le registre du NoteStore (`beginVoiceNote`).
    @State private var voiceSession: UUID?
    /// Fin de note vocale en cours (arrêt, transcription, ajout).
    @State private var voiceFinish: Task<Void, Never>?
    /// Augmente au départ d'une note vocale : la barre abandonne sa dictée.
    @State private var abandonDictation = 0

    var body: some View {
        Group {
            if let note = store.currentNote {
                content(for: note)
            } else {
                ContentUnavailableView("Aucune note", systemImage: "note.text")
            }
        }
        .background(Palette.contentColor.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .overlay(alignment: .bottom) {
            if let toast = store.toast {
                ToastView(toast: toast).padding(.bottom, 84)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.toast)
        .photosPicker(isPresented: $showPhotoPicker, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            Task { await addImage(from: item) }
        }
        .alert("Renommer la note", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Titre", text: $renameDraft)
            Button("Renommer") {
                if let note = renaming { store.renameNote(note, to: renameDraft) }
                renaming = nil
            }
            Button("Annuler", role: .cancel) { renaming = nil }
        } message: {
            Text("Un titre vide reprend la première ligne.")
        }
        .confirmationDialog("Supprimer cette note ?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Supprimer", role: .destructive) {
                if let note = deleting { delete(note) }
                deleting = nil
            }
        } message: {
            if let note = deleting, store.isRecordingVoiceNote(in: note.uuid) {
                Text("La note vocale en cours d'enregistrement sera abandonnée.")
            }
        }
        .sheet(item: $sharing) { content in
            ActivityView(items: content.items).presentationDetents([.medium, .large])
        }
        // Rédaction demandée à la barre (décision 11) : rien n'est écrit sans un choix.
        .sheet(item: store.writingPreviewBinding) { preview in
            NavigationStack {
                WritingPreviewView(opened: preview)
            }
            .presentationDetents([.medium, .large])
            .environmentObject(store)
        }
        .modifier(MeetingSheets(isStarting: $isStartingMeeting, store: store))
        .fullScreenCover(item: $viewing) { ref in
            ImageViewer(ref: ref) {
                removeImage(ref)
                viewing = nil
            }
        }
        .sheet(item: $theming) { note in
            ShelfSheet(note: note, store: store) { theming = nil }
                .presentationDetents([.medium, .large])
        }
        // Supprimée ou archivée sur un autre appareil (synchro) : retour à la
        // liste, qui le dit, plutôt qu'une autre note sous le curseur.
        .onChange(of: store.openNoteRemovedElsewhere) { _, _ in dismiss() }
        // La barre de lecture suit la note affichée : une autre note, plus de lecture.
        .onChange(of: store.currentNote?.uuid) { _, _ in voicePlayer.stop() }
        // Micro arrêté seul (appel, micro débranché) : on garde ce qui a été capté.
        .onAppear { voiceRecorder.onInterrupted = { finishVoiceNote(interrupted: true) } }
        .onDisappear {
            store.flushPendingSaves()
            // Retour à la liste : une ligne « thème : X » tapée devient l'étagère.
            store.leaveOpenNote()
            voicePlayer.stop()
            // Quitter l'écran termine la note vocale : elle n'est pas perdue.
            if voiceRecorder.isRecording { finishVoiceNote() }
            // L'écran parti, plus rien à prévenir (et pas de cycle enregistreur → écran).
            voiceRecorder.onInterrupted = nil
        }
    }

    @ViewBuilder
    private func content(for note: Note) -> some View {
        let mode = NoteMode(rawValue: note.keyword) ?? .plain
        if note.isVault, !vault.isUnlocked || store.isUnopenable(note) {
            // Coffre fermé (ou pas encore de mot de passe maître), ou note
            // chiffrée avec un autre mot de passe maître (lecture seule).
            VaultLockView(title: note.effectiveTitle)
        } else {
            editor(for: note, mode: mode)
        }
    }

    @ViewBuilder
    private func editor(for note: Note, mode: NoteMode) -> some View {
        VStack(spacing: 0) {
            NoteTitleField(note: note, font: .title3.weight(.semibold)) { edited, title in
                store.renameNote(edited, to: title)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 4)
            let awaited = store.awaitedShelf(of: note)
            HStack(spacing: 8) {
                ShelfTag(chosen: note.shelf ?? awaited, proposed: note.shelf == nil ? store.theme(of: note) : nil,
                         font: .caption.weight(.semibold)) { theming = note }
                if let awaited {
                    Text("Elle ira dans \(awaited) dès la première frappe.")
                        .font(.caption2)
                        .foregroundStyle(Palette.secondaryColor)
                }
                Spacer(minLength: 0)
                if let body = store.markdownBody(of: note) {
                    MarkdownSwitch(isInterpreted: markdownBinding(for: note), font: .caption.weight(.semibold))
                        .disabled(NoteMarkdown.isBlank(body))
                        .opacity(NoteMarkdown.isBlank(body) ? 0.4 : 1)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
            if voiceRecorder.isRecording {
                VoiceRecordingBanner(recorder: voiceRecorder, onStop: { finishVoiceNote() }, onCancel: cancelVoiceNote)
            }
            if meetings.isRecording { MeetingBanner() }
            // iPhone en paysage (hauteur compacte) : le minuteur à gauche, la note à
            // droite, chacun sur toute la hauteur ; sinon l'un sous l'autre. Le même
            // conteneur dans les deux cas : tourner l'appareil garde l'éditeur (son
            // historique, le clavier).
            let sideBySide = mode == .timer && verticalSizeClass == .compact
            let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                if mode == .timer {
                    // Le minuteur (cadran de 220 pt, préréglages, boutons) fait plus de
                    // 500 pt. Là où il tient (iPad, iPhone en portrait) il prend sa
                    // hauteur naturelle et l'éditeur garde le reste ; sinon (paysage,
                    // petit écran) il défile, au lieu de pousser ses boutons sous
                    // l'éditeur. La hauteur naturelle (fixedSize) est nécessaire : la vue
                    // du minuteur est souple (maxHeight infini) et, prioritaire, elle
                    // prendrait tout. La priorité fait juger « ça tient » sur l'espace
                    // restant, pas sur la moitié. L'éditeur garde un minimum (plus bas).
                    ViewThatFits(in: .vertical) {
                        timerView(for: note)
                            .padding(.vertical, 12)
                            .fixedSize(horizontal: false, vertical: true)
                        ScrollView { timerView(for: note).padding(.vertical, 12) }
                    }
                    .frame(maxWidth: sideBySide ? 400 : .infinity)
                    .layoutPriority(1)
                    Divider()
                }
                // Interprété : l'éditeur reste dessous, avec son historique d'annulation.
                let body = interpretedBody(of: note)
                let interpreted = body != nil
                NoteTextView(text: contentBinding, fontSize: fontSize, checkTrigger: checkTrigger, isFocused: $editorFocused,
                             // Coller une image : comme « Ajouter une image » (jamais dans le coffre).
                             onPasteImage: note.isVault || note.keyword == NoteMode.timer.rawValue ? nil : { data in addImage(data, to: note) })
                    // Sous un minuteur qui défile, le texte de la note reste visible (3 lignes).
                    .frame(minHeight: mode == .timer && !sideBySide ? 72 : nil)
                    // Un éditeur (et son historique d'annulation) par note : annuler ne
                    // peut pas écrire la frappe d'une autre note dans celle-ci.
                    .id(note.uuid)
                    .opacity(interpreted ? 0 : 1)
                    .allowsHitTesting(!interpreted)
                    .accessibilityHidden(interpreted)
                    .overlay {
                        if let body {
                            MarkdownNoteView(text: body, fontSize: fontSize) { line in
                                let text = contentBinding.wrappedValue
                                if let toggled = NoteMarkdown.toggledTask(text, line: line) { contentBinding.wrappedValue = toggled }
                            }
                            .equatable()
                            .id(note.uuid)
                        }
                    }
            }
            let images = note.isVault ? [] : NoteAttachments.imageNames(in: note.content)
            if !images.isEmpty {
                ImageStrip(noteUUID: note.uuid, names: images) { name in
                    viewing = AttachmentRef(noteUUID: note.uuid, name: name)
                }
            }
            let recordings = note.isVault ? [] : NoteAttachments.audioNames(in: note.content)
            if !recordings.isEmpty {
                VoiceNoteStrip(noteUUID: note.uuid, names: recordings, player: voicePlayer,
                               meetings: meetings.meetingAudio(in: note, root: store.attachmentsRoot),
                               onTranscribe: meetings.transcribing(note, store: store)) { name in
                    store.removeVoiceNote(named: name, from: note)
                    store.showToast("Enregistrement supprimé", symbol: "trash")
                }
            }
            if !note.isVault { MeetingStrip(note: note).id(note.uuid) }
            // Une note sécurisée ne passe jamais par l'IA : pas de barre.
            if !note.isVault {
                CommandBar(abandonDictation: abandonDictation)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Palette.windowColor)
            }
        }
    }

    private func timerView(for note: Note) -> some View {
        let parameters = store.timerParameters(for: note)
        let session = TimerRegistry.shared.session(for: note.uuid, defaultMode: parameters.mode, defaultSeconds: parameters.seconds)
        // Espacements resserrés : le minuteur tient en portrait sur iPhone, et en
        // paysage sur iPad, avec quelques lignes de la note.
        return TimerNoteView(session: session, noteSetting: parameters,
                             noteRepeatDays: note.isVault ? nil : NoteStore.alarmRepeatDays(content: note.content),
                             compact: true) { mode, seconds in
            store.updateTimerLine(noteID: note.id, mode: mode, seconds: seconds)
        }
        .id(note.uuid)
    }

    private func markdownBinding(for note: Note) -> Binding<Bool> {
        Binding(get: { interpretedBody(of: note) != nil }, set: { interpreted in
            if interpreted { editorFocused = false; hideKeyboard() }
            markdownNotes = NoteMarkdown.setting(interpreted, for: note.uuid, in: markdownNotes)
        })
    }

    /// Texte à montrer interprété ; nil : la note s'ouvre dans l'éditeur.
    private func interpretedBody(of note: Note) -> String? {
        guard NoteMarkdown.isInterpreted(note.uuid, in: markdownNotes), let body = store.markdownBody(of: note),
              !NoteMarkdown.isBlank(body) else { return nil }
        return body
    }

    private var contentBinding: Binding<String> {
        Binding(
            // Note sécurisée : déchiffrée pour l'affichage seulement ; le store
            // la rechiffre à l'écriture.
            // Les lignes d'images ne s'affichent pas dans le texte (galerie à part).
            get: { store.currentNote.flatMap(store.plaintext(of:)).map(NoteAttachments.visibleText) ?? "" },
            set: { typed in
                guard var note = store.currentNote, let current = store.plaintext(of: note) else { return }
                let newValue = NoteAttachments.withImages(typed, content: current)
                guard current != newValue else { return }
                note.content = newValue
                store.edit(note)
            }
        )
    }

    // MARK: - Barre d'outils

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            if let note = store.currentNote {
                modeChip(for: note)
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if editorFocused {
                Button("OK") { editorFocused = false; hideKeyboard() }
            }
            if let note = store.currentNote, voiceRecorder.isRecording || (!note.isVault && note.keyword != "timer") {
                Button { toggleVoiceNote() } label: {
                    Image(systemName: voiceRecorder.isRecording ? "stop.circle.fill" : "mic")
                        .foregroundStyle(voiceRecorder.isRecording ? Color.red : Palette.accentColor)
                }
                .accessibilityLabel(voiceRecorder.isRecording ? "Terminer la note vocale" : "Note vocale")
                .accessibilityIdentifier("voiceNoteButton")
            }
            if let note = store.currentNote {
                Menu {
                    noteMenu(for: note)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    private func modeChip(for note: Note) -> some View {
        let current = NoteMode(rawValue: note.keyword) ?? .plain
        return Menu {
            ForEach(NoteMode.allCases, id: \.self) { mode in
                Button {
                    store.setMode(mode, for: note)
                } label: {
                    if mode == current {
                        Label(mode.label.capitalized, systemImage: "checkmark")
                    } else {
                        Text(mode.label.capitalized)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(Palette.modeColor(current)).frame(width: 8, height: 8)
                Text(current.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ModePalette.foreground(current))
                Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(ModePalette.background(current), in: Capsule())
        }
        .accessibilityLabel("Mode de la note : \(current.label)")
    }

    @ViewBuilder
    private func noteMenu(for note: Note) -> some View {
        if note.isVault {
            if vault.isUnlocked {
                Button { vault.lockNow() } label: { Label("Verrouiller le coffre", systemImage: "lock") }
            }
        } else {
            // Les images restent en clair sur l'appareil : pas dans le coffre.
            // Pas dans une note minuteur : un texte reconnu changerait son réglage (comme Android).
            if note.keyword != NoteMode.timer.rawValue {
                Button { showPhotoPicker = true } label: { Label("Ajouter une image", systemImage: "photo.badge.plus") }
            }
            if !meetings.isRecording {
                Button {
                    guard !voiceRecorder.isRecording else {
                        store.showToast("Termine d'abord la note vocale.", symbol: "mic")
                        return
                    }
                    voicePlayer.stop()
                    abandonDictation += 1
                    editorFocused = false
                    hideKeyboard()
                    isStartingMeeting = true
                } label: { Label("Réunion…", systemImage: "person.wave.2") }
            }
        }
        Button { theming = note } label: { Label("Ranger dans un rayon…", systemImage: "tag") }
        Button { share(note) } label: { Label("Partager", systemImage: "square.and.arrow.up") }
            .disabled(store.plaintext(of: note) == nil)
        Button {
            UIPasteboard.general.string = store.plaintext(of: note)
            store.showToast("Contenu copié", symbol: "doc.on.doc")
        } label: { Label("Copier le contenu", systemImage: "doc.on.doc") }
            .disabled(store.plaintext(of: note) == nil)
        Divider()
        Button {
            renameDraft = note.title.isEmpty ? NoteFormatting.displayTitle(note) : note.title
            renaming = note
        } label: { Label("Renommer", systemImage: "pencil") }
        Button { store.togglePin(note) } label: {
            Label(note.isPinned ? "Désépingler" : "Épingler", systemImage: note.isPinned ? "pin.slash" : "pin")
        }
        Button { store.duplicateNote(note) } label: { Label("Dupliquer", systemImage: "plus.square.on.square") }
        Button {
            // Sans toast d'habitude ; un minuteur arrêté avec la note est dit
            // (le toast s'affiche sur la liste, une fois l'éditeur fermé).
            if store.archiveNote(note) {
                store.showToast(NoteStore.archivedToast(count: 1, stoppedTimers: 1), symbol: "archivebox")
            }
            dismiss()
        } label: { Label("Archiver", systemImage: "archivebox") }
        Divider()
        Button(role: .destructive) {
            // Vide (ni texte, ni titre, ni épingle, ni note vocale en cours) : sans confirmation.
            if confirmDelete, !store.isDisposable(note) {
                deleting = note
            } else {
                delete(note)
            }
        } label: { Label("Supprimer", systemImage: "trash") }
    }

    private func delete(_ note: Note) {
        for name in NoteAttachments.names(in: note.content) {
            NoteAttachments.remove(noteUUID: note.uuid, name: name)
        }
        store.deleteNote(note)
        dismiss()
    }

    // MARK: - Note vocale

    private func toggleVoiceNote() {
        if voiceRecorder.isRecording {
            finishVoiceNote()
            return
        }
        guard !voiceRecorder.isStarting else { return }
        guard let note = store.currentNote, !note.isVault, note.keyword != "timer" else { return }
        voicePlayer.stop()
        // Dictée en cours dans la barre : abandonnée, rien n'est envoyé.
        abandonDictation += 1
        editorFocused = false
        hideKeyboard()
        // Inscrite avant le départ : aucun nettoyage ne supprime la note,
        // même vide, tant que l'enregistrement n'y est pas ajouté.
        let recorder = voiceRecorder
        let store = self.store
        let session = store.beginVoiceNote(noteUUID: note.uuid) {
            recorder.cancel()
            store.showToast("Note supprimée : l'enregistrement en cours est abandonné.", symbol: "mic.slash")
        }
        voiceSession = session
        Task {
            if await !recorder.start(noteUUID: note.uuid) {
                store.endVoiceNote(session)
                if voiceSession == session { voiceSession = nil }
                store.showToast(recorder.error ?? "Enregistrement impossible.", symbol: "mic.slash")
            }
        }
    }

    /// L'enregistrement rejoint la note où il a commencé (l'écran a pu se
    /// fermer entre-temps) ; le toast dit ce qui a été gardé.
    private func finishVoiceNote(interrupted: Bool = false) {
        // Une seule fin par enregistrement (Terminer, puis fermeture de l'écran) :
        // la seconde disait « trop court » d'un enregistrement bel et bien gardé.
        guard voiceFinish == nil, voiceRecorder.isRecording else { return }
        let recorder = voiceRecorder
        let store = self.store
        let session = voiceSession
        voiceSession = nil
        voiceFinish = Task {
            defer {
                store.endVoiceNote(session)
                voiceFinish = nil
            }
            guard let result = await recorder.stop() else {
                store.showToast("Enregistrement trop court : rien n'a été gardé.", symbol: "mic.slash")
                return
            }
            let outcome = store.addVoiceNote(result)
            let kept = outcome == .added || outcome == .revived || outcome == .revivedAudioLost
            store.showToast(NoteStore.voiceNoteMessage(outcome, transcript: result.transcript,
                                                       issue: recorder.transcriptionIssue, interrupted: interrupted),
                            symbol: kept ? "waveform" : "mic.slash")
        }
    }

    /// « Annuler » dans la bannière : rien n'est gardé, c'est voulu.
    private func cancelVoiceNote() {
        voiceRecorder.cancel()
        store.endVoiceNote(voiceSession)
        voiceSession = nil
    }

    // MARK: - Images

    private func addImage(from item: PhotosPickerItem) async {
        guard let note = store.currentNote,
              let data = try? await item.loadTransferable(type: Data.self) else {
            store.showToast("Image illisible", symbol: "exclamationmark.triangle")
            return
        }
        addImage(data, to: note)
    }

    /// Image choisie ou collée : jointe à la note (références groupées en fin
    /// de note, que l'éditeur cache), puis son texte reconnu sur l'appareil.
    /// Jamais dans le coffre ni dans une note minuteur (message).
    private func addImage(_ data: Data, to note: Note) {
        if let refusal = store.imageRefusal(noteUUID: note.uuid) {
            store.showToast(refusal, symbol: "lock")
            return
        }
        Task { await store.importImages([.data(data)], toNoteUUID: note.uuid) }
    }

    private func removeImage(_ ref: AttachmentRef) {
        guard var note = store.currentNote, note.uuid == ref.noteUUID else { return }
        note.content = NoteAttachments.removingReference(ref.name, from: note.content)
        store.updateNote(note)
        NoteAttachments.remove(noteUUID: ref.noteUUID, name: ref.name)
    }

    // MARK: - Partage

    /// Titre + texte sans les lignes d'images, et les images en pièces jointes
    /// (comme le partage Android).
    private func share(_ note: Note) {
        store.flushPendingSaves()
        guard let plain = store.plaintext(of: note) else { return }
        let body = NoteAttachments.textWithoutImages(plain)
        let title = NoteFormatting.displayTitle(note)
        let text = body.hasPrefix(title) || NoteFormatting.withoutHeadingMark(body).hasPrefix(title) ? body : "\(title)\n\n\(body)"
        var items: [Any] = [text]
        for name in NoteAttachments.names(in: note.content) {
            if let url = NoteAttachments.fileURL(noteUUID: note.uuid, name: name),
               FileManager.default.fileExists(atPath: url.path) { items.append(url) }
        }
        sharing = ShareContent(items: items)
    }
}

struct ShareContent: Identifiable {
    let id = UUID()
    let items: [Any]
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

@MainActor
func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}
