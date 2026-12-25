import SwiftUI

/// Étiquette d'un rayon : pleine quand il est choisi, en pointillé avec un
/// « ? » quand il est seulement proposé (ou attendu, pour une note encore vide).
struct ShelfLabel: View {
    let name: String
    let isChosen: Bool
    var font: Font = .system(size: 9.5, weight: .medium)

    var body: some View {
        Text(isChosen ? name : name + " ?")
            .font(font)
            .lineLimit(1)
            .foregroundStyle(isChosen ? Palette.accentColor : Palette.secondaryColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule(style: .continuous).fill(isChosen ? Palette.accentColor.opacity(0.12) : .clear))
            .overlay(Capsule(style: .continuous)
                .strokeBorder(Palette.secondaryColor.opacity(isChosen ? 0 : 0.55), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
            .accessibilityLabel(isChosen ? "Rayon \(name)" : "Rayon proposé : \(name)")
    }
}

/// Le rayon de la note ouverte, à toucher pour en changer.
struct ShelfTag: View {
    let chosen: String?
    let proposed: String?
    var font: Font = .system(size: 10.5, weight: .semibold)
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "tag").font(font)
                Text(chosen ?? proposed.map { $0 + " ?" } ?? "Ranger…").font(font).lineLimit(1)
            }
            .foregroundStyle(chosen == nil ? Palette.secondaryColor : Palette.accentColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(Capsule(style: .continuous).fill(chosen == nil ? .clear : Palette.accentColor.opacity(0.12)))
            .overlay(Capsule(style: .continuous)
                .strokeBorder(Palette.secondaryColor.opacity(chosen == nil ? 0.55 : 0), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(chosen.map { "Rayon : \($0)" } ?? proposed.map { "Rayon proposé : \($0)" } ?? "Ranger la note dans un rayon")
        .accessibilityIdentifier("shelfTag")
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
            .disabled(progress != nil)
            .accessibilityIdentifier("classifyWithJEV")
        } else if choice.isSame(as: .shelf(SensitiveText.shelf)) {
            Text("Mot de passe, code ou numéro écrit en clair. Le mode Coffre chiffre la note. Reconnues sur l'appareil, ces notes ne partent jamais au serveur JEV.")
                .foregroundStyle(Palette.secondaryColor)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
