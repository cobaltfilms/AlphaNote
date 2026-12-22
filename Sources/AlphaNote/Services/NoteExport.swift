import Foundation

/// Exports des notes (Réglages › Export, macOS).
///
/// Un export n'écrase jamais rien : le Markdown va dans un dossier neuf, créé à
/// chaque fois à l'intérieur du dossier choisi (le fichier d'un utilisateur qui
/// porte le même nom qu'une note n'est pas touché), et chaque écriture refuse
/// de remplacer un fichier existant.
enum NoteExport {
    struct MarkdownResult {
        /// Dossier créé pour cet export.
        let folder: URL
        let written: Int
        /// Notes dont le fichier n'a pas pu être écrit (disque plein, droits…).
        let failed: Int
    }

    /// JSON au même format que la synchronisation et que les exports d'iOS et
    /// d'Android (`CloudNoteDTO`).
    static func jsonData(for notes: [Note]) throws -> Data {
        let encoder = CloudJSONCoder.makeEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(notes.map(CloudNoteDTO.init(note:)))
    }

    /// Un fichier `.md` par note, dans « AlphaNote export <date> » (suivi de
    /// « 2 », « 3 »… si ce dossier existe déjà), à l'intérieur de `parent`.
    static func exportMarkdown(_ notes: [Note], into parent: URL, date: Date = Date()) -> MarkdownResult {
        guard let folder = newFolder(in: parent, date: date) else {
            return MarkdownResult(folder: parent, written: 0, failed: notes.count)
        }
        var used = Set<String>()
        var written = 0
        for note in notes {
            let name = markdownFileName(title: note.effectiveTitle, fallbackID: note.id ?? 0, used: &used)
            do {
                try Data(NoteShelves.markdownText(of: note).utf8).write(to: folder.appendingPathComponent(name), options: [.withoutOverwriting])
                written += 1
            } catch {
                continue
            }
        }
        return MarkdownResult(folder: folder, written: written, failed: notes.count - written)
    }

    /// Nom de fichier d'une note : sans séparateur de chemin, sans point initial
    /// (un fichier caché), 60 caractères au plus, jamais deux fois le même
    /// (sans tenir compte de la casse : le disque d'un Mac ne la distingue pas).
    static func markdownFileName(title: String, fallbackID: Int64, used: inout Set<String>) -> String {
        var base = title.replacingOccurrences(of: #"[/:\\]"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasPrefix(".") { base.removeFirst() }
        base = String(base.prefix(60)).trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = "Note \(fallbackID)" }
        var name = base
        var counter = 2
        while used.contains(name.lowercased()) {
            name = "\(base) \(counter)"
            counter += 1
        }
        used.insert(name.lowercased())
        return name + ".md"
    }

    /// Crée le dossier de l'export (jamais un dossier qui existe déjà).
    private static func newFolder(in parent: URL, date: Date) -> URL? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let base = "AlphaNote export \(formatter.string(from: date))"
        for counter in 1...200 {
            let url = parent.appendingPathComponent(counter == 1 ? base : "\(base) \(counter)", isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) { continue }
            if (try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)) != nil { return url }
        }
        return nil
    }
}
