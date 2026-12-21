import Foundation

/// Règles de texte de l'éditeur unique, sans AppKit ni UIKit : en-tête de mode,
/// éléments cochés, bascule d'une case, puces. Partagées par l'éditeur macOS et
/// l'éditeur iOS pour qu'ils se comportent pareil (Android : NoteEditor.kt).
enum EditorTextRules {
    static func detectMode(in content: String) -> NoteMode {
        var probe = Note(content: content)
        probe.detectKeyword()
        return NoteMode(rawValue: probe.keyword) ?? .plain
    }

    static func isModeHeader(_ trimmed: String) -> Bool {
        let lower = trimmed.lowercased()
        return Note.knownKeywords.contains(lower)
            || Note.knownKeywords.contains(where: { lower.hasPrefix("\($0):") })
    }

    static func isChecked(_ trimmed: String, trigger: String) -> Bool {
        trimmed.range(of: trigger, options: [.caseInsensitive, .anchored, .backwards]) != nil
    }

    /// Ligne qui a une case en mode liste. Pas de case pour une ligne vide,
    /// l'en-tête de mode (première ligne), un titre « # », un commentaire « // »,
    /// ni pour les lignes qui ont leur propre sens : rappel, thème, pièce jointe.
    /// Les cocher y ajoutait le déclencheur : le rappel était annulé sans un mot,
    /// le thème renommé, l'image sortie des pièces jointes. Seule exception : un
    /// rappel déjà coché (une ancienne version y a ajouté le déclencheur) garde
    /// sa case, cochée, pour qu'on puisse le décocher (w5-p4). Même règle
    /// qu'Android (EditorDecorations.isListItem), cas partagés dans
    /// docs/vectors/list-items.json.
    static func isListItem(_ line: String, isFirstLine: Bool = false, trigger rawTrigger: String = "/x") -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !(isFirstLine && isModeHeader(trimmed)) else { return false }
        if ListModeFormatter.isHeading(trimmed) || ListModeFormatter.isComment(trimmed) { return false }
        if Reminders.isReminderLine(trimmed) {
            return isChecked(trimmed, trigger: rawTrigger.isEmpty ? "/x" : rawTrigger)
        }
        return !NoteThemes.isThemeLine(trimmed) && !NoteAttachments.isImageLine(trimmed)
    }

    /// Correction automatique (et vérification orthographique) du clavier : pour
    /// le texte et les listes seulement ; jamais en math, en code ni au coffre
    /// (le clavier apprendrait les mots d'une note sécurisée). Même table qu'Android.
    static func usesAutocorrection(_ mode: NoteMode) -> Bool {
        mode == .plain || mode == .list
    }

    /// Majuscule automatique en début de phrase, sauf en math et en code. Même table qu'Android.
    static func usesAutoCapitalization(_ mode: NoteMode) -> Bool {
        mode != .math && mode != .code
    }

    /// Ligne de liste après un clic sur sa case : ajoute ou retire le déclencheur.
    static func toggledListLine(_ line: String, trigger rawTrigger: String) -> String {
        let trigger = rawTrigger.isEmpty ? "/x" : rawTrigger
        let trimmedTrailing = line.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        if isChecked(trimmedTrailing.trimmingCharacters(in: .whitespaces), trigger: trigger),
           let range = trimmedTrailing.range(of: trigger, options: [.caseInsensitive, .backwards]) {
            return String(trimmedTrailing[..<range.lowerBound])
                .replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
        }
        return trimmedTrailing.isEmpty ? trigger : "\(trimmedTrailing) \(trigger)"
    }

    /// Puce en tête de ligne (« - », « * », « • » suivis d'une espace), s'il y en a une.
    static func bulletMarker(in line: String) -> String? {
        guard let marker = line.range(of: #"^\s*[-*•]\s"#, options: .regularExpression) else { return nil }
        return String(line[marker])
    }

    /// Vrai si la ligne n'est qu'une puce vide (Entrée la retire au lieu d'en ajouter une).
    static func isEmptyBullet(_ line: String) -> Bool {
        guard let marker = bulletMarker(in: line) else { return false }
        return line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces).isEmpty
    }

    static let numberRegex = try! NSRegularExpression(pattern: "(?<![\\p{L}_])[-+]?\\d+(?:[.,]\\d+)?")
    static let unitRegex = try! NSRegularExpression(pattern: "(?i)\\b(usd|eur|gbp|jpy|chf|cad|kg|g|mg|lb|oz|km|m|cm|mm|mi|yd|ft|in|sqm|sqft|ha|acre|l|ml|gal|qt|pt|cup|°c|°f|k|min|h|s)\\b")

    static func variableRegex(_ name: String) -> NSRegularExpression? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        return try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}_])\(escaped)(?![\\p{L}\\p{N}_])", options: [.caseInsensitive])
    }
}

/// Coloration des nombres, unités et variables du mode math, partagée par les
/// éditeurs macOS et iOS. Chaque motif parcourt le texte une seule fois (au lieu
/// d'une fois par ligne et par variable) et le motif d'une variable est compilé
/// une fois puis gardé d'une frappe à l'autre : la décoration suit la longueur de
/// la note (w5-p1). Mêmes plages qu'avant : aucun motif ne franchit une fin de
/// ligne, et une fin de ligne n'est ni une lettre ni un chiffre.
struct MathHighlighter {
    struct Highlights {
        var numbers: [NSRange] = []
        var units: [NSRange] = []
        var variables: [NSRange] = []
    }

    private var variableRegexes: [String: NSRegularExpression] = [:]

    /// `lines` : plages (UTF-16, croissantes) des lignes de calcul à colorer.
    mutating func highlights(in text: String, lines: [NSRange], variableNames: Set<String>) -> Highlights {
        variableRegexes = variableRegexes.filter { variableNames.contains($0.key) }
        guard !lines.isEmpty else { return Highlights() }
        // Copie UTF-16 faite une fois : le moteur ne reconvertit pas le texte à chaque motif.
        let utf16 = Array(text.utf16)
        let source = NSString(characters: utf16, length: utf16.count) as String
        let span = NSRange(location: lines[0].location, length: NSMaxRange(lines[lines.count - 1]) - lines[0].location)

        var result = Highlights()
        result.numbers = Self.matches(EditorTextRules.numberRegex, in: source, span: span, lines: lines)
        result.units = Self.matches(EditorTextRules.unitRegex, in: source, span: span, lines: lines)
        for name in variableNames.sorted() {
            let regex: NSRegularExpression
            if let cached = variableRegexes[name] {
                regex = cached
            } else {
                guard let compiled = EditorTextRules.variableRegex(name) else { continue }
                variableRegexes[name] = compiled
                regex = compiled
            }
            result.variables += Self.matches(regex, in: source, span: span, lines: lines)
        }
        return result
    }

    /// Correspondances du motif qui tombent dans une des lignes (fusion de deux listes triées).
    private static func matches(_ regex: NSRegularExpression, in source: String, span: NSRange, lines: [NSRange]) -> [NSRange] {
        var kept: [NSRange] = []
        var lineIndex = 0
        for match in regex.matches(in: source, options: [], range: span) {
            let range = match.range
            while lineIndex < lines.count, NSMaxRange(lines[lineIndex]) < NSMaxRange(range) { lineIndex += 1 }
            guard lineIndex < lines.count else { break }
            let line = lines[lineIndex]
            if range.location >= line.location, NSMaxRange(range) <= NSMaxRange(line) { kept.append(range) }
        }
        return kept
    }
}
