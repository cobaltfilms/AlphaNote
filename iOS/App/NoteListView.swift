import SwiftUI

/// Liste des notes : Épinglées, Notes, puis Archives repliables, dans l'ordre
/// du NoteStore (épinglées, puis date de création décroissante). Même contenu
/// que NoteListScreen.kt sur Android.
struct NoteListView: View {
    @EnvironmentObject private var store: NoteStore
    @ObservedObject private var sync = SyncEngine.shared
    @AppStorage(AppSettings.autoCleanupKey) private var autoCleanup = true
    @AppStorage(AppSettings.confirmDeleteKey) private var confirmDelete = true

    @Binding var showSettings: Bool
    @State private var showEditor = false
    @State private var showArchives = false
    @State private var search = ""
    @State private var renaming: Note?
    @State private var renameDraft = ""
    @State private var deleting: Note?
    @AppStorage(NoteGrouping.storageKey) private var groupingRaw = NoteGrouping.recent.rawValue
    /// Nombre de notes et serveur, calculés au toucher de « Ranger avec JEV… »
    /// (pas à chaque rendu : ni lecture du trousseau ni parcours des notes).
    @State private var jevPrompt: JEVPrompt?
    @State private var bulkDelete: [Note] = []
    @State private var theming: Note?
    @State private var collapsedThemes: Set<String> = []

    var body: some View {
        NavigationStack {
            List {
                if search.isEmpty {
                    let pinned = store.notes.filter(\.isPinned)
                    let others = store.notes.filter { !$0.isPinned }
                    if !pinned.isEmpty {
                        Section("Épinglées") { rows(pinned) }
                    }
                    if grouping != .recent {
                        ForEach(groupedSections(of: others), id: \.title) { section in
                            Section {
                                DisclosureGroup(isExpanded: expansion(of: section.title)) {
                                    rows(section.notes)
                                } label: {
                                    Text("\(section.title) · \(section.notes.count)")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(section.title == NoteThemes.none || section.title == NoteOrganizer.keepTitle
                                                         ? Palette.secondaryColor : Palette.accentColor)
                                        // Tri à faire : agir sur toute la section d'un coup.
                                        .contextMenu {
                                            if grouping == .triage, section.title != NoteOrganizer.keepTitle {
                                                Button {
                                                    let stoppedTimers = store.archiveNotes(section.notes)
                                                    store.showToast(NoteStore.archivedToast(count: section.notes.count, stoppedTimers: stoppedTimers),
                                                                    symbol: "archivebox")
                                                } label: { Label("Archiver ces \(section.notes.count) notes", systemImage: "archivebox") }
                                                Button(role: .destructive) { bulkDelete = section.notes } label: {
                                                    Label("Supprimer ces \(section.notes.count) notes…", systemImage: "trash")
                                                }
                                            }
                                        }
                                }
                            }
                        }
                    } else {
                        Section(pinned.isEmpty ? "" : "Notes") { rows(others) }
                    }
                    if !store.archivedNotes.isEmpty {
                        Section {
                            DisclosureGroup("Archives · \(store.archivedNotes.count)", isExpanded: $showArchives) {
                                rows(store.archivedNotes.sorted { $0.updatedAt > $1.updatedAt })
                            }
                        }
                    }
                    Section {
                        Text(store.classification.map { "JEV range les notes : \($0.done)/\($0.total)" } ?? countLabel)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .listRowBackground(Color.clear)
                    }
                } else {
                    searchResults
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.windowColor.ignoresSafeArea())
            .navigationTitle("AlphaNote")
            .searchable(text: $search, prompt: "Rechercher")
            .task(id: search) {
                let query = search.trimmingCharacters(in: .whitespaces)
                guard query.count >= 2 else { return }
                try? await Task.sleep(nanoseconds: 250_000_000)
                // Les archives font partie des résultats ici : elles sont cherchées aussi.
                await store.semanticSearch(query: query, includeArchived: true)
            }
            .refreshable { SyncEngine.shared.runManualSync() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Réglages")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Ranger la liste", selection: $groupingRaw) {
                            ForEach(NoteGrouping.allCases, id: \.rawValue) { mode in
                                Label(mode.title, systemImage: mode.symbol).tag(mode.rawValue)
                            }
                        }
                        Divider()
                        Button { askToClassifyWithJEV() } label: { Label("Ranger avec JEV…", systemImage: "sparkles") }
                            .disabled(store.classification != nil)
                    } label: {
                        Image(systemName: grouping == .recent ? "line.3.horizontal.decrease" : grouping.symbol)
                    }
                    .accessibilityLabel("Ranger la liste : \(grouping.title)")
                    .accessibilityIdentifier("groupingMenu")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    syncIndicator
                }
            }
            .overlay(alignment: .bottomTrailing) {
                // Bouton flottant, comme le FAB d'Android.
                Button {
                    store.addNote()
                    showEditor = true
                } label: {
                    Image(systemName: "plus")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Palette.contentColor)
                        .frame(width: 58, height: 58)
                        .background(Palette.accentColor, in: Circle())
                        .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
                }
                .accessibilityLabel("Nouvelle note")
                .padding(.trailing, 20)
                .padding(.bottom, 12)
            }
            .navigationDestination(isPresented: $showEditor) {
                NoteEditScreen()
            }
            .alert("Renommer la note", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Titre", text: $renameDraft)
                Button("Renommer") {
                    if let note = renaming { store.renameNote(note, to: renameDraft) }
                    renaming = nil
                }
                Button("Annuler", role: .cancel) { renaming = nil }
            }
            .sheet(item: $theming) { note in
                ThemeSheet(
                    current: store.theme(of: note),
                    isExplicit: note.shelf != nil,
                    themes: store.themeNames,
                    onPick: { theme in store.setTheme(theme, for: note); theming = nil },
                    onCancel: { theming = nil }
                )
                .presentationDetents([.medium, .large])
            }
            .alert("Ranger avec JEV ?", isPresented: Binding(get: { jevPrompt != nil }, set: { if !$0 { jevPrompt = nil } }),
                   presenting: jevPrompt) { _ in
                Button("Envoyer et ranger") { Task { await store.classifyWithJEV() } }
                Button("Annuler", role: .cancel) {}
            } message: { prompt in
                Text("Le titre et le début de \(prompt.count) note(s) sans thème seront envoyés à \(prompt.server), qui choisit un rayon pour chacune. Le rayon devient l'étagère de la note, son texte ne change pas. Les notes sécurisées et celles qui sont déjà sur une étagère ne partent pas.")
            }
            .alert("Supprimer \(bulkDelete.count) note(s) ?", isPresented: Binding(get: { !bulkDelete.isEmpty }, set: { if !$0 { bulkDelete = [] } })) {
                Button("Supprimer", role: .destructive) { store.deleteNotes(bulkDelete); bulkDelete = [] }
                Button("Annuler", role: .cancel) { bulkDelete = [] }
            } message: {
                Text("Elles disparaissent de tous tes appareils à la prochaine synchro. Archiver les garde de côté sans les supprimer.")
            }
            .confirmationDialog("Supprimer cette note ?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) {
                    if let note = deleting { delete(note) }
                    deleting = nil
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = store.toast, !showEditor {
                ToastView(toast: toast).padding(.bottom, 90)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: store.toast)
        .onAppear {
            // Comme Android : les notes vides disparaissent à l'ouverture de la liste.
            if autoCleanup { store.deleteEmptyNotes() }
        }
        .onChange(of: showEditor) { _, isShown in
            // Retour à la liste : les notes vides disparaissent (réglage).
            if !isShown, autoCleanup { store.deleteEmptyNotes() }
        }
    }

    private var countLabel: String {
        let count = store.notes.count
        return count == 1 ? "1 note" : "\(count) notes"
    }

    // MARK: - Thèmes

    private var grouping: NoteGrouping { NoteGrouping(rawValue: groupingRaw) ?? .recent }

    private func groupedSections(of notes: [Note]) -> [(title: String, notes: [Note])] {
        let byUUID = Dictionary(notes.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        return NoteOrganizer.sections(notes, grouping: grouping, themes: store.themeByUUID).map { section in
            (section.title, section.noteUUIDs.compactMap { byUUID[$0] })
        }
    }

    private func expansion(of title: String) -> Binding<Bool> {
        // Une section repliée dans un mode ne l'est pas dans un autre.
        let key = grouping.rawValue + "/" + NoteThemes.key(title)
        return Binding(
            get: { !collapsedThemes.contains(key) },
            set: { expanded in
                if expanded { collapsedThemes.remove(key) } else { collapsedThemes.insert(key) }
            }
        )
    }

    // MARK: - Lignes

    @ViewBuilder
    private func rows(_ notes: [Note]) -> some View {
        ForEach(notes, id: \.uuid) { note in
            row(note)
        }
    }

    private func row(_ note: Note) -> some View {
        let mode = NoteMode(rawValue: note.keyword) ?? .plain
        return Button { open(note) } label: {
            HStack(alignment: .top, spacing: 10) {
                Circle()
                    .fill(Palette.modeColor(mode))
                    .frame(width: 8, height: 8)
                    .padding(.top, 7)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(NoteFormatting.displayTitle(note))
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Palette.textColor)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(NoteFormatting.shortDate(note.updatedAt))
                            .font(.caption)
                            .foregroundStyle(Palette.secondaryColor)
                    }
                    Text(NoteFormatting.preview(for: note))
                        .font(.subheadline)
                        .foregroundStyle(Palette.secondaryColor)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, 2)
        }
        .listRowBackground(Palette.contentColor)
        .contextMenu { menu(for: note) }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { requestDelete(note) } label: { Label("Supprimer", systemImage: "trash") }
            if note.archived {
                Button { store.unarchiveNote(note) } label: { Label("Désarchiver", systemImage: "tray.and.arrow.up") }
            } else {
                Button { archive(note) } label: { Label("Archiver", systemImage: "archivebox") }
                    .tint(Palette.accent2Color)
            }
        }
        .swipeActions(edge: .leading) {
            if !note.archived {
                Button { store.togglePin(note) } label: {
                    Label(note.isPinned ? "Désépingler" : "Épingler", systemImage: note.isPinned ? "pin.slash" : "pin")
                }
                .tint(Palette.accentColor)
            }
        }
    }

    @ViewBuilder
    private func menu(for note: Note) -> some View {
        if note.archived {
            Button { store.unarchiveNote(note) } label: { Label("Désarchiver", systemImage: "tray.and.arrow.up") }
        } else {
            Button { store.togglePin(note) } label: {
                Label(note.isPinned ? "Désépingler" : "Épingler", systemImage: note.isPinned ? "pin.slash" : "pin")
            }
            Button {
                renameDraft = note.title.isEmpty ? NoteFormatting.displayTitle(note) : note.title
                renaming = note
            } label: { Label("Renommer", systemImage: "pencil") }
            if !note.isVault {
                Button { theming = note } label: { Label("Thème…", systemImage: "tag") }
            }
            Button { store.duplicateNote(note) } label: { Label("Dupliquer", systemImage: "plus.square.on.square") }
            Button { archive(note) } label: { Label("Archiver", systemImage: "archivebox") }
        }
        Button(role: .destructive) { requestDelete(note) } label: { Label("Supprimer", systemImage: "trash") }
    }

    // MARK: - Recherche

    /// Correspondances exactes (titre, contenu) d'abord, puis les notes proches
    /// au sens de la recherche sémantique locale.
    @ViewBuilder
    private var searchResults: some View {
        let query = search.trimmingCharacters(in: .whitespaces)
        let all = store.notes + store.archivedNotes
        // Note sécurisée : seul son titre est cherchable.
        let exact = all.filter {
            ($0.isVault ? $0.effectiveTitle : $0.content).localizedCaseInsensitiveContains(query)
                || $0.title.localizedCaseInsensitiveContains(query)
                || ($0.shelf?.localizedCaseInsensitiveContains(query) ?? false)
        }
        let exactIDs = Set(exact.map(\.uuid))
        let liveByUUID = Dictionary(all.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        // Notes qui partagent un mot avec la recherche (accents et pluriel ignorés).
        let semantic = query.count >= 2
            ? store.semanticSearchResults.compactMap { liveByUUID[$0.note.uuid] }.filter { !exactIDs.contains($0.uuid) }
            : []

        if exact.isEmpty && semantic.isEmpty {
            ContentUnavailableView.search(text: query)
                .listRowBackground(Color.clear)
        }
        if !exact.isEmpty {
            Section("Correspondances") { rows(exact) }
        }
        if !semantic.isEmpty {
            Section("Notes proches") { rows(semantic) }
        }
    }

    /// Rien à envoyer sans IA ni adresse : on le dit tout de suite, au lieu de
    /// demander une confirmation pour refuser ensuite.
    private func askToClassifyWithJEV() {
        guard store.canClassifyWithJEV else {
            store.showToast("Active l'IA et indique le serveur JEV dans Réglages › IA.", symbol: "exclamationmark.triangle")
            return
        }
        jevPrompt = JEVPrompt(count: store.jevCandidateCount, server: store.jevServerName ?? "ton serveur JEV")
    }

    // MARK: - Synchro

    @ViewBuilder
    private var syncIndicator: some View {
        switch sync.status {
        case .syncing:
            ProgressView()
        case .error(let message):
            Button { store.showToast(message, symbol: "exclamationmark.icloud") } label: {
                Image(systemName: "exclamationmark.icloud").foregroundStyle(.orange)
            }
            .accessibilityLabel("Erreur de synchronisation")
        default:
            EmptyView()
        }
    }

    // MARK: - Actions

    private func open(_ note: Note) {
        guard let id = note.id else { return }
        if note.archived {
            store.unarchiveNote(note)
        }
        store.selectNote(id: id)
        showEditor = true
    }

    /// Une note vide (ni texte, ni titre, ni épingle, ni note vocale en cours)
    /// part sans confirmation ; les autres la demandent (réglage).
    private func requestDelete(_ note: Note) {
        if confirmDelete, !store.isDisposable(note) {
            deleting = note
        } else {
            delete(note)
        }
    }

    private func delete(_ note: Note) {
        for name in NoteAttachments.names(in: note.content) {
            NoteAttachments.remove(noteUUID: note.uuid, name: name)
        }
        store.deleteNote(note)
    }

    /// Sans toast d'habitude ; un minuteur arrêté avec la note est dit.
    private func archive(_ note: Note) {
        if store.archiveNote(note) {
            store.showToast(NoteStore.archivedToast(count: 1, stoppedTimers: 1), symbol: "archivebox")
        }
    }
}

/// Ce que « Ranger avec JEV ? » annonce : calculé au toucher, pas à chaque rendu.
private struct JEVPrompt {
    let count: Int
    let server: String
}
