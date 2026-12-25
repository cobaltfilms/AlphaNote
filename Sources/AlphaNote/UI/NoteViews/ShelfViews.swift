import SwiftUI

/// Étiquette d'un rayon : pleine quand il est choisi, en pointillé avec un
/// « ? » quand il est seulement proposé (ou attendu, pour une note encore vide).
struct ShelfLabel: View {
    let name: String
    let isChosen: Bool
    var font: Font = .system(size: 9.5, weight: .medium)
    @AppStorage(ShelfTint.storageKey) private var tints = ""

    var body: some View {
        let tint = ShelfTint.tint(for: name, in: tints)
        return Text(isChosen ? name : name + " ?")
            .font(font)
            .lineLimit(1)
            .foregroundStyle(Palette.inkColor(tint))
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule(style: .continuous).fill(isChosen ? Palette.washColor(tint) : .clear))
            .overlay(Capsule(style: .continuous)
                .strokeBorder(Palette.inkColor(tint).opacity(isChosen ? 0 : 0.55), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
            .accessibilityLabel(isChosen ? "Rayon \(name)" : "Rayon proposé : \(name)")
    }
}

/// L'icône d'un rayon : une petite tuile pastel, comme dans les Réglages d'Apple.
struct ShelfIcon: View {
    let tint: ShelfTint
    var symbol = "tag.fill"
    var size: CGFloat = 17

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.52, weight: .semibold))
            .foregroundStyle(Palette.onPastelColor.opacity(0.8))
            .frame(width: size, height: size)
            .background(Palette.pastelColor(tint), in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Le rayon de la note ouverte, à toucher pour en changer.
struct ShelfTag: View {
    let chosen: String?
    let proposed: String?
    var font: Font = .system(size: 10.5, weight: .semibold)
    let action: () -> Void
    @AppStorage(ShelfTint.storageKey) private var tints = ""

    var body: some View {
        // Sans rayon du tout : gris, comme « Sans rayon » dans la barre.
        let tint = (chosen ?? proposed).map { ShelfTint.tint(for: $0, in: tints) } ?? .gris
        return Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "tag").font(font)
                Text(chosen ?? proposed.map { $0 + " ?" } ?? "Ranger…").font(font).lineLimit(1)
            }
            .foregroundStyle(Palette.inkColor(tint))
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(Capsule(style: .continuous).fill(chosen == nil ? .clear : Palette.washColor(tint)))
            .overlay(Capsule(style: .continuous)
                .strokeBorder(Palette.inkColor(tint).opacity(chosen == nil ? 0.55 : 0), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(chosen.map { "Rayon : \($0)" } ?? proposed.map { "Rayon proposé : \($0)" } ?? "Ranger la note dans un rayon")
        .accessibilityIdentifier("shelfTag")
    }
}

/// Le choix de couleur d'un rayon, dans le menu du rayon ou des Réglages.
struct ShelfTintPicker: View {
    let shelf: String
    @AppStorage(ShelfTint.storageKey) private var tints = ""

    var body: some View {
        Picker("Couleur de « \(shelf) »", selection: Binding(
            get: { ShelfTint.tint(for: shelf, in: tints) },
            set: { tints = ShelfTint.setting($0, for: shelf, in: tints) }
        )) {
            ForEach(ShelfTint.allCases) { tint in
                Label { Text(tint.label) } icon: { Self.swatch(tint) }.tag(tint)
            }
        }
        .pickerStyle(.inline)
        if ShelfTint.tint(for: shelf, in: tints) != ShelfTint.original(for: shelf) {
            Button("Couleur d'origine") { tints = ShelfTint.setting(nil, for: shelf, in: tints) }
        }
    }

    /// Une image et non une forme : un menu ne garde la couleur que d'une image.
    private static func swatch(_ tint: ShelfTint) -> Image {
        #if os(macOS)
        let image = NSImage(size: NSSize(width: 13, height: 13), flipped: false) { rect in
            Palette.pastel(tint).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
        return Image(nsImage: image)
        #else
        let size = CGSize(width: 22, height: 22)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            Palette.pastel(tint).setFill()
            context.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1))
        }
        return Image(uiImage: image.withRenderingMode(.alwaysOriginal))
        #endif
    }
}

/// Réglages › Apparence : une ligne par rayon, sa couleur à droite.
struct ShelfTintSettings: View {
    @AppStorage(ShelfTint.storageKey) private var tints = ""
    @State private var shelves: [String] = []

    var body: some View {
        Section {
            ForEach(shelves, id: \.self) { shelf in
                let tint = ShelfTint.tint(for: shelf, in: tints)
                LabeledContent {
                    Menu { ShelfTintPicker(shelf: shelf) } label: { Text(tint.label) }
                        .fixedSize()
                        .accessibilityLabel("Couleur de \(shelf) : \(tint.label)")
                } label: {
                    ShelfLabel(name: shelf, isChosen: true, font: .callout.weight(.medium))
                }
            }
            if !ShelfTint.choices(in: tints).isEmpty {
                Button("Remettre les couleurs d'origine") { tints = "" }
            }
        } header: {
            Text("Couleurs des rayons")
        } footer: {
            HelpNote("Réglage de cet appareil. Aussi dans la liste des notes : \(Self.gesture) sur un rayon.")
        }
        .onAppear { shelves = ShelfTintSettings.names(Note.fetchAll().compactMap(\.shelf)) }
    }

    #if os(macOS)
    private static let gesture = "clic droit"
    #else
    private static let gesture = "appui long"
    #endif

    /// Les rayons utilisés, et ceux que l'app propose d'elle-même.
    static func names(_ used: [String]) -> [String] {
        let all = used + ThemeSorter.catalog.map(\.name) + [SensitiveText.shelf]
        let byKey = Dictionary(all.map { (NoteThemes.key($0), $0) }, uniquingKeysWith: { first, _ in first })
        return byKey.keys.sorted().compactMap { byKey[$0] }
    }
}

/// Choix du rayon d'une note : le rayon proposé d'abord, les autres, un
/// nouveau, ou aucun (il redevient alors celui que le classement propose).
struct ShelfSheet: View {
    /// Rayon choisi, ou attendu par une note encore vide.
    let chosen: String?
    let proposed: String?
    let shelves: [String]
    let onPick: (String?) -> Void
    let onCancel: () -> Void

    @State private var draft = ""
    @AppStorage(ShelfTint.storageKey) private var tints = ""

    private var ordered: [String] {
        guard chosen == nil, let proposed else { return shelves }
        return [proposed] + shelves.filter { NoteThemes.key($0) != NoteThemes.key(proposed) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ranger dans un rayon").font(.headline)
            if !ordered.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(ordered, id: \.self) { shelf in row(shelf) }
                    }
                }
                .frame(maxHeight: 260)
            }
            HStack {
                TextField("Nouveau rayon", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(commitDraft)
                Button("Créer", action: commitDraft)
                    .disabled(NoteThemes.normalized(draft).isEmpty)
            }
            HStack {
                if chosen != nil {
                    Button("Retirer du rayon") { onPick(nil) }
                }
                Spacer()
                Button("Annuler", action: onCancel)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        #if os(macOS)
        .frame(width: 340)
        #endif
    }

    private func row(_ shelf: String) -> some View {
        let isChosen = chosen.map(NoteThemes.key) == NoteThemes.key(shelf)
        let isProposed = chosen == nil && proposed.map(NoteThemes.key) == NoteThemes.key(shelf)
        return Button { onPick(shelf) } label: {
            HStack {
                ShelfIcon(tint: ShelfTint.tint(for: shelf, in: tints), size: 20)
                Text(shelf)
                Spacer()
                if isChosen { Image(systemName: "checkmark").foregroundStyle(.secondary) }
                if isProposed { Text("proposé").font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func commitDraft() {
        let name = NoteThemes.normalized(draft)
        if !name.isEmpty { onPick(name) }
    }
}

extension ShelfSheet {
    /// Le choix pour une note du store, rangée avec « Annuler ».
    @MainActor
    init(note: Note, store: NoteStore, onDone: @escaping () -> Void) {
        let live = (store.notes + store.archivedNotes).first { $0.uuid == note.uuid } ?? note
        let chosen = live.shelf ?? store.awaitedShelf(of: live)
        self.init(chosen: chosen, proposed: chosen == nil ? store.theme(of: live) : nil, shelves: store.themeNames,
                  onPick: { store.fileNote(live, on: $0); onDone() }, onCancel: onDone)
    }
}

/// En tête de « Sans rayon » (JEV à la demande) et de « À sécuriser » (que faire).
struct ShelfNotice: View {
    let choice: ShelfChoice
    let unsorted: Int
    let progress: NoteStore.ClassificationProgress?
    let askJEV: () -> Void

    var body: some View {
        if choice == .unsorted, unsorted > 0 || progress != nil {
            Button(action: askJEV) {
                Label(progress.map { $0.total == 0 ? "JEV range les notes…" : "JEV range les notes : \($0.done)/\($0.total)" } ?? "Ranger avec JEV…",
                      systemImage: "sparkles")
                    .monospacedDigit()
            }
            .tint(Palette.accent2Color)
            .disabled(progress != nil)
            .accessibilityIdentifier("classifyWithJEV")
        } else if choice.isSame(as: .shelf(SensitiveText.shelf)) {
            Text("Mot de passe, code ou numéro écrit en clair. Le mode Coffre chiffre la note. Reconnues sur l'appareil, ces notes ne partent jamais au serveur JEV.")
                .foregroundStyle(Palette.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
