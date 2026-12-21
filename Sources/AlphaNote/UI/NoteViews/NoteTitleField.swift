import SwiftUI

/// Titre de la note, modifiable sur place (macOS : barre du haut ; iOS : en
/// tête de la note). Vide = titre automatique (première ligne), affiché en
/// gris comme indication.
///
/// Un champ par note (`.id`) : quand la note affichée change avant Entrée ou
/// la perte du focus (⌥⌘→, balayage, clic dans la liste), le champ de la note
/// quittée écrit son titre à cette note-là en disparaissant ; le titre tapé
/// n'est plus remplacé par celui de la note suivante (ni écrit à celle-ci).
struct NoteTitleField: View {
    let note: Note
    var font: Font = .body.weight(.semibold)
    /// La note éditée (celle du champ, pas forcément celle affichée maintenant) et son nouveau titre.
    let onRename: (Note, String) -> Void

    var body: some View {
        Field(note: note, font: font, onRename: onRename)
            .id(note.id)
    }

    private struct Field: View {
        let note: Note
        let font: Font
        let onRename: (Note, String) -> Void

        @State private var draft = ""
        @FocusState private var focused: Bool

        var body: some View {
            TextField(NoteFormatting.displayTitle(note), text: $draft)
                .textFieldStyle(.plain)
                .font(font)
                .lineLimit(1)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
                .onAppear { draft = note.title }
                .onDisappear(perform: commit)
                .onChange(of: note.title) { _, title in if !focused { draft = title } }
                .accessibilityIdentifier("noteTitle")
                .help("Titre de la note — vide : la première ligne")
        }

        private func commit() {
            let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed != note.title else { return }
            onRename(note, trimmed)
        }
    }
}
