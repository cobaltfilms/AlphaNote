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
    /// Rayon montré, gardé d'une ouverture à l'autre.
    @AppStorage(ShelfChoice.storageKey) private var shelfRaw = ShelfChoice.all.raw
    @State private var showsAllShelves = false
    @AppStorage(ShelfTint.storageKey) private var shelfTints = ""
    @Environment(\.scenePhase) private var scenePhase
    @State private var collapsedThemes: Set<String> = []

    var body: some View {
        NavigationStack {
            List {
                if !isSearching {
                    let shown = store.notes.filter(isShown)
                    let pinned = shown.filter(\.isPinned)
                    let unpinned = shown.filter { !$0.isPinned }
                    // Dans un rayon : les notes qu'on y a rangées, puis celles qu'il propose.
                    let others = shelf.shelfName == nil ? unpinned : unpinned.filter { $0.shelf != nil }
                    let proposed = shelf.shelfName == nil ? [] : unpinned.filter { $0.shelf == nil }
                    if showsNotice {
                        Section {
                            ShelfNotice(choice: shelf, unsorted: unsortedCount, progress: store.classification, askJEV: askToClassifyWithJEV)
                                .font(.footnote)
                                .listRowBackground(Palette.contentColor)
                        }
                    }
                    if shown.isEmpty {
                        Text(shelf == .unsorted ? "Tout est rangé." : "Aucune note ici")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                    }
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
                                        .foregroundStyle(section.title == NoteOrganizer.keepTitle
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
                    } else if !others.isEmpty {
                        Section(pinned.isEmpty ? "" : "Notes") { rows(others) }
                    }
                    if !proposed.isEmpty {
                        Section("Proposées") { rows(proposed) }
                    }
                    let archives = store.archivedNotes.filter(isShown)
                    if !archives.isEmpty {
                        Section {
                            DisclosureGroup("Archives · \(archives.count)", isExpanded: $showArchives) {
                                rows(archives.sorted { $0.updatedAt > $1.updatedAt })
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
            // Un autre rayon se lit depuis le haut.
            .id(shelfRaw)
            .scrollContentBackground(.hidden)
            .safeAreaInset(edge: .top, spacing: 0) {
                // Hors de la liste : les rayons restent visibles quand elle défile.
                if !isSearching {
                    shelfBar
                        .padding(.vertical, 6)
                        // Pas au-delà de la rangée : le fond recouvrirait le grand titre.
                        .background(Palette.windowColor, ignoresSafeAreaEdges: [])
                }
            }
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
                        Picker("Trier la liste", selection: $groupingRaw) {
                            ForEach(NoteGrouping.allCases, id: \.rawValue) { mode in
                                Label(mode.title, systemImage: mode.symbol).tag(mode.rawValue)
                            }
                        }
                    } label: {
                        Image(systemName: grouping == .recent ? "line.3.horizontal.decrease" : grouping.symbol)
                    }
                    .accessibilityLabel("Trier la liste : \(grouping.title)")
                    .accessibilityIdentifier("groupingMenu")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    syncIndicator
                }
            }
            .overlay(alignment: .bottomTrailing) {
                // Bouton flottant, comme le FAB d'Android.
                Button {
                    store.addNote(onShelf: isSearching ? nil : shelf.shelfName)
                    showEditor = true
                } label: {
                    Image(systemName: "plus")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Palette.onPastelColor)
                        .frame(width: 58, height: 58)
                        .background(Palette.accent2Pastel, in: Circle())
                        .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
                }
                .accessibilityLabel(isSearching ? "Nouvelle note" : shelf.shelfName.map { "Nouvelle note dans \($0)" } ?? "Nouvelle note")
                .accessibilityIdentifier("newNote")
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
                ShelfSheet(note: note, store: store) { theming = nil }
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showsAllShelves) { allShelves }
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
        .onChange(of: scenePhase) { _, phase in
            // App quittée : à la prochaine ouverture, du plus rempli au moins rempli.
            if phase == .background { store.resetShelfOrder() }
        }
        .onChange(of: showEditor) { _, isShown in
            // Retour à la liste : les notes vides disparaissent (réglage).
            if !isShown, autoCleanup { store.deleteEmptyNotes() }
        }
    }

    private var countLabel: String {
        let count = store.notes.filter(isShown).count
        return count == 1 ? "1 note" : "\(count) notes"
    }

    // MARK: - Rayons

    private var isSearching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }
    private var shelf: ShelfChoice { ShelfChoice(raw: shelfRaw) }
    private var unsortedCount: Int { ShelfBar.unsortedCount(store.notes, themes: store.themeByUUID) }
    private var showsNotice: Bool {
        shelf == .unsorted ? unsortedCount > 0 || store.classification != nil : shelf.isSame(as: .shelf(SensitiveText.shelf))
    }

    private func isShown(_ note: Note) -> Bool { ShelfBar.contains(note, in: shelf, themes: store.themeByUUID) }

    /// Toutes, les rayons, Sans rayon : toujours sous la recherche. La puce choisie reste à l'écran.
    private var shelfBar: some View {
        let entries = store.shelfEntries(choice: shelf)
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip(.all, title: "Toutes", count: store.notes.count)
                    ForEach(ShelfBar.visible(entries, choice: shelf)) { entry in
                        chip(.shelf(entry.name), title: entry.name, count: entry.count)
                    }
                    if entries.count > ShelfBar.maxVisible {
                        Button("Tous les rayons…") { showsAllShelves = true }
                            .font(.subheadline)
                            .buttonStyle(.plain)
                            .foregroundStyle(Palette.accentColor)
                            .padding(.horizontal, 6)
                    }
                    chip(.unsorted, title: ShelfBar.unsortedTitle, count: unsortedCount)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
            }
            .onChange(of: shelfRaw) { _, _ in withAnimation { proxy.scrollTo(chipID(shelf), anchor: .center) } }
            // Les rayons proposés arrivent après la première image : la puce choisie bouge avec eux.
            .task(id: entries.count) {
                try? await Task.sleep(for: .milliseconds(50))
                proxy.scrollTo(chipID(shelf), anchor: .center)
            }
        }
    }

    private func chipID(_ place: ShelfChoice) -> String { place.shelfName.map { "shelf:" + NoteThemes.key($0) } ?? place.raw }

    private func chip(_ place: ShelfChoice, title: String, count: Int) -> some View {
        let selected = shelf.isSame(as: place)
        // « Toutes » porte l'accent du thème, chaque rayon sa couleur, « Sans rayon » le gris.
        let tint: ShelfTint? = place == .all ? nil : place.shelfName.map { ShelfTint.tint(for: $0, in: shelfTints) } ?? .gris
        return Button { shelfRaw = place.raw } label: {
            HStack(spacing: 5) {
                Text(title).fontWeight(selected ? .semibold : .regular).lineLimit(1)
                Text("\(count)").font(.caption).monospacedDigit().opacity(0.75)
            }
            .font(.subheadline)
            .foregroundStyle(tint.map { selected ? Palette.onPastelColor : Palette.inkColor($0) } ?? (selected ? Palette.contentColor : Palette.accentColor))
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .background(tint.map { selected ? Palette.pastelColor($0) : Palette.washColor($0) } ?? (selected ? Palette.accentColor : Palette.contentColor), in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.lineColor, lineWidth: selected || tint != nil ? 0 : 1))
            // 44 pt à toucher, 34 pt à voir.
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { if let name = place.shelfName { ShelfTintPicker(shelf: name) } }
        .id(chipID(place))
        .accessibilityLabel("\(title), \(count) note\(count > 1 ? "s" : "")")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var allShelves: some View {
        NavigationStack {
            List(store.shelfEntries(choice: shelf)) { entry in
                Button {
                    shelfRaw = ShelfChoice.shelf(entry.name).raw
                    showsAllShelves = false
                } label: {
                    HStack {
                        ShelfIcon(tint: ShelfTint.tint(for: entry.name, in: shelfTints), size: 26)
                        Text(entry.name).foregroundStyle(Palette.textColor)
                        Spacer()
                        if shelf.isSame(as: .shelf(entry.name)) { Image(systemName: "checkmark").foregroundStyle(Palette.accentColor) }
                        Text("\(entry.count)").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
            .navigationTitle("Tous les rayons")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fermer") { showsAllShelves = false } } }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Tri

    private var grouping: NoteGrouping { NoteGrouping(rawValue: groupingRaw) ?? .recent }

    private func groupedSections(of notes: [Note]) -> [(title: String, notes: [Note])] {
        let byUUID = Dictionary(notes.map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })
        return NoteOrganizer.sections(notes, grouping: grouping).map { section in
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
                    // Dans un rayon, son nom sur chaque ligne n'apprendrait rien.
                    if isSearching || shelf == .all, let name = store.theme(of: note) {
                        ShelfLabel(name: name, isChosen: note.shelf != nil, font: .caption2.weight(.medium))
                    }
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
                    .tint(Palette.swipeColor)
            }
        }
        .swipeActions(edge: .leading) {
            if !note.archived {
                Button { store.togglePin(note) } label: {
                    Label(note.isPinned ? "Désépingler" : "Épingler", systemImage: note.isPinned ? "pin.slash" : "pin")
                }
                .tint(Palette.accentColor)
            }
            Button { theming = note } label: { Label("Ranger", systemImage: "tag") }
                .tint(Palette.swipeColor)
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
            Button { theming = note } label: { Label("Ranger dans un rayon…", systemImage: "tag") }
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
        let exact = all.filter { ShelfBar.matches($0, query: query, themes: store.themeByUUID) }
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
        guard store.jevCandidateCount > 0 else {
            store.showToast(ThemeClassificationFeature.nothingToSend, symbol: "tag")
            return
        }
        jevPrompt = JEVPrompt(count: store.jevCandidateCount, server: store.jevServerName ?? "ton serveur JEV",
                              shelves: store.jevCustomShelves)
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
    /// Rayons de l'utilisateur proposés avec les autres.
    let shelves: [String]
}
