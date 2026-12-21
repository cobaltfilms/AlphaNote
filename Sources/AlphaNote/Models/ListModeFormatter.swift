import Foundation

enum ListModeFormatter {
    /// Met une note au format liste : l'en-tête « list » (ou « list: … ») en
    /// première ligne. Le texte est gardé tel quel (lignes vides entre les
    /// groupes, retraits, puces) ; seules les énumérations d'une ligne
    /// (« pain, lait ») deviennent des lignes, et seulement si `splitCommas`.
    /// Par défaut (nil) : seulement pour une note qui n'a pas encore d'en-tête
    /// de liste ; une liste garde ses lignes.
    ///
    /// Jamais coupées : une virgule entre deux chiffres (« 1,5 kg »), une ligne
    /// à puce, un commentaire, un titre, un rappel, un thème, une pièce jointe.
    /// Mêmes règles que `domain/ListModeFormatter.kt` (Android). L'en-tête est
    /// toujours posé : `forceListHeader` est gardé pour les appelants.
    static func normalizeForListMode(content: String, forceListHeader: Bool, splitCommas: Bool? = nil) -> String {
        // Une fin de ligne Windows (\r\n) est un seul saut de ligne.
        let rawLines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        let headerIndex = rawLines.firstIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let firstLine = headerIndex.map { rawLines[$0].trimmingCharacters(in: .whitespaces) } ?? ""
        let hasListHeader = isListHeader(firstLine)

        let headerLine = hasListHeader ? firstLine : "list"
        var bodySource = rawLines
        if hasListHeader, let headerIndex { bodySource = Array(rawLines[(headerIndex + 1)...]) }
        let split = splitCommas ?? !hasListHeader

        var bodyLines: [String] = []
        for line in bodySource {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if split, !keepsItsCommas(trimmed), let items = items(in: trimmed) {
                bodyLines.append(contentsOf: items)
            } else {
                bodyLines.append(line)
            }
        }
        // Lignes vides du début et de la fin : sans objet. Celles du milieu
        // séparent des groupes : gardées.
        while let first = bodyLines.first, first.trimmingCharacters(in: .whitespaces).isEmpty { bodyLines.removeFirst() }
        while let last = bodyLines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { bodyLines.removeLast() }

        if headerLine.lowercased() == "list",
           bodyLines.count == 1,
           bodyLines[0].trimmingCharacters(in: .whitespaces).lowercased() == "list" {
            bodyLines.removeAll()
        }

        if bodyLines.isEmpty {
            return headerLine
        }

        return ([headerLine] + bodyLines).joined(separator: "\n")
    }

    /// Lignes que la mise en liste ne coupe jamais aux virgules.
    private static func keepsItsCommas(_ trimmed: String) -> Bool {
        isComment(trimmed) || isHeading(trimmed) || isBullet(trimmed)
            || Reminders.isReminderLine(trimmed) || NoteThemes.isThemeLine(trimmed)
            || !NoteAttachments.names(in: trimmed).isEmpty
    }

    /// Les éléments d'une ligne coupée à chaque virgule, sauf entre deux
    /// chiffres (« 1,5 kg »). Nil : rien à couper, la ligne reste telle quelle.
    private static func items(in trimmed: String) -> [String]? {
        let characters = Array(trimmed)
        var parts: [String] = []
        var current = ""
        for (index, character) in characters.enumerated() {
            let decimal = character == "," && index > 0 && index + 1 < characters.count
                && characters[index - 1].isASCIIDigit && characters[index + 1].isASCIIDigit
            if character == ",", !decimal {
                parts.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        guard !parts.isEmpty else { return nil }
        parts.append(current)
        let items = parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return items.isEmpty ? nil : items
    }

    static func isListHeader(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed == "list" || trimmed.hasPrefix("list:")
    }

    static func isComment(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("//")
    }

    static func isHeading(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("###") || trimmed.hasPrefix("##") || trimmed.hasPrefix("#")
    }

    /// Élément à puce (« - », « * », « • » suivis d'un espace), case cochée comprise.
    static func isBullet(_ line: String) -> Bool {
        line.range(of: #"^\s*[-*•]\s"#, options: .regularExpression) != nil
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
