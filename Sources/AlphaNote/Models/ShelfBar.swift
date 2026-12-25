import Foundation

/// Ce que montre la liste : toutes les notes, un rayon, ou celles qui n'en ont pas.
enum ShelfChoice: Hashable, Sendable {
    case all, unsorted, shelf(String)

    static let storageKey = "noteShelf"
    private static let prefix = "shelf:"

    /// Valeur enregistrée ; inconnue ou absente : toutes les notes.
    init(raw: String) {
        if raw == "none" {
            self = .unsorted
        } else if raw.hasPrefix(Self.prefix), let name = NoteShelves.normalizedName(String(raw.dropFirst(Self.prefix.count))) {
            self = .shelf(name)
        } else {
            self = .all
        }
    }

    var raw: String {
        switch self {
        case .all: return "all"
        case .unsorted: return "none"
        case let .shelf(name): return Self.prefix + name
        }
    }

    /// Nom du rayon montré, nil pour « Toutes » et « Sans rayon ».
    var shelfName: String? {
        if case let .shelf(name) = self { return name }
        return nil
    }

    /// Le même endroit (« Cuisine » et « cuisine » sont un seul rayon).
    func isSame(as other: ShelfChoice) -> Bool {
        switch (self, other) {
        case (.all, .all), (.unsorted, .unsorted): return true
        case let (.shelf(lhs), .shelf(rhs)): return NoteThemes.key(lhs) == NoteThemes.key(rhs)
        default: return false
        }
    }
}

/// La barre des rayons : ce qu'elle montre et dans quel ordre. `themes` est
/// uuid → rayon choisi ou proposé (`ThemeSorter`). Une note du coffre n'a
/// jamais de rayon : elle n'est que dans « Toutes ». Mêmes règles qu'Android
/// (`domain/ShelfBar.kt`), vérifiées par docs/vectors/shelf-bar-v1.json.
enum ShelfBar {
    struct Entry: Equatable, Sendable, Identifiable {
        let name: String
        /// Notes actives du rayon (les archives ne comptent pas).
        let count: Int
        var id: String { NoteThemes.key(name) }
    }

    static let unsortedTitle = "Sans rayon"
    /// Rayons montrés sans tout déplier.
    static let maxVisible = 8

    static func shelf(of note: Note, themes: [String: String]) -> String? {
        note.isVault ? nil : note.shelf ?? themes[note.uuid]
    }

    static func contains(_ note: Note, in choice: ShelfChoice, themes: [String: String]) -> Bool {
        switch choice {
        case .all: return true
        case .unsorted: return !note.isVault && shelf(of: note, themes: themes) == nil
        case let .shelf(name): return shelf(of: note, themes: themes).map(NoteThemes.key) == NoteThemes.key(name)
        }
    }

    /// La recherche traverse toutes les notes : texte, titre et nom du rayon.
    /// Note du coffre : seul son titre est cherchable.
    static func matches(_ note: Note, query: String, themes: [String: String]) -> Bool {
        let lower = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return true }
        return (note.isVault ? note.effectiveTitle : note.content).lowercased().contains(lower)
            || note.title.lowercased().contains(lower)
            || (shelf(of: note, themes: themes)?.lowercased().contains(lower) ?? false)
    }

    /// Rayons des notes actives. `previous` est l'ordre déjà affiché : il ne
    /// bouge pas sous le doigt, un nouveau rayon s'ajoute à la fin. Sans lui :
    /// du plus rempli au moins rempli. Le rayon choisi reste, même vide.
    static func entries(_ active: [Note], themes: [String: String], previous: [String], choice: ShelfChoice) -> [Entry] {
        var names: [String: String] = [:]
        var counts: [String: Int] = [:]
        for note in active {
            guard let name = shelf(of: note, themes: themes) else { continue }
            let key = NoteThemes.key(name)
            counts[key, default: 0] += 1
            // Deux écritures d'un même rayon : la première dans l'ordre des points de code.
            if let known = names[key], !NoteShelves.codePointsPrecede(name, known) { continue }
            names[key] = name
        }
        if let chosen = choice.shelfName, names[NoteThemes.key(chosen)] == nil { names[NoteThemes.key(chosen)] = chosen }
        let kept = previous.map(NoteThemes.key).filter { names[$0] != nil }
        let added = names.keys.filter { !kept.contains($0) }.sorted {
            let lhs = counts[$0] ?? 0, rhs = counts[$1] ?? 0
            return lhs != rhs ? lhs > rhs : NoteShelves.codePointsPrecede($0, $1)
        }
        return (kept + added).map { Entry(name: names[$0] ?? $0, count: counts[$0] ?? 0) }
    }

    static func unsortedCount(_ active: [Note], themes: [String: String]) -> Int {
        active.filter { contains($0, in: .unsorted, themes: themes) }.count
    }

    /// Les premiers rayons, le rayon choisi toujours compris.
    static func visible(_ entries: [Entry], choice: ShelfChoice, expanded: Bool = false) -> [Entry] {
        guard !expanded, entries.count > maxVisible else { return entries }
        let head = entries.prefix(maxVisible)
        guard let chosen = choice.shelfName.map(NoteThemes.key), !head.contains(where: { $0.id == chosen }),
              let entry = entries.first(where: { $0.id == chosen }) else { return Array(head) }
        return head.dropLast() + [entry]
    }

    /// Rayon suivant ou précédent : Toutes, les rayons, Sans rayon, puis on recommence.
    static func step(from choice: ShelfChoice, by delta: Int, names: [String]) -> ShelfChoice {
        let places: [ShelfChoice] = [.all] + names.map(ShelfChoice.shelf) + [.unsorted]
        let index = places.firstIndex { $0.isSame(as: choice) } ?? 0
        return places[((index + delta) % places.count + places.count) % places.count]
    }
}
