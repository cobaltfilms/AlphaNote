import Foundation

/// Lecture du Markdown d'une note de texte : le texte n'est jamais modifié,
/// sauf une case cochée (`toggledTask`). Écrit à la main, sans bibliothèque ni
/// expression régulière, pour donner la même chose que sur Android
/// (`domain/NoteMarkdown.kt`) : docs/vectors/markdown-v1.json.
///
/// Écarts voulus avec CommonMark, pour des notes : un retour à la ligne reste
/// un retour à la ligne ; un retrait de quatre espaces n'est pas du code ; « • »
/// est une puce ; une étoile entre deux chiffres (« 2*3*4 ») reste une étoile.
/// Le HTML reste du texte, et une image distante n'est jamais chargée : son
/// adresse devient un lien.
enum NoteMarkdown {
    enum Kind: String { case heading, paragraph, bullet, ordered, task, quote, code, rule, table }
    enum Alignment: String { case leading, center, trailing }

    struct Block: Equatable, Identifiable {
        var kind: Kind
        /// Ligne du texte où commence le bloc (une seule par bloc).
        var line: Int
        /// Titre : 1 à 6. Liste : profondeur, 0 en haut. Citation : 1 et plus.
        var level = 0
        var text = ""
        /// Numéro tel qu'écrit (« 3. ») ; langage d'un bloc de code.
        var marker = ""
        var checked = false
        /// Tableau : l'en-tête, puis les lignes, toutes de même longueur.
        var rows: [[String]] = []
        var alignments: [Alignment] = []
        var id: Int { line }
        var isListItem: Bool { kind == .bullet || kind == .ordered || kind == .task }
    }

    struct Style: Equatable {
        var bold = false, italic = false, strike = false, code = false
        var link: String?
    }

    struct Span: Equatable {
        var text: String
        var style = Style()
    }

    // MARK: Blocs

    static func blocks(_ text: String) -> [Block] {
        let lines = text.components(separatedBy: "\n").map { Array($0.utf16) }
        var blocks: [Block] = []
        /// Retraits des listes ouvertes, du plus à gauche au plus à droite.
        var indents: [Int] = []
        var previousIsBlank = true
        var index = 0
        while index < lines.count {
            let line = Line(lines[index])
            defer { index += 1 }
            if line.rest.isEmpty { previousIsBlank = true; continue }
            defer { previousIsBlank = false }

            if let fence = line.fence {
                var content: [String] = []
                let start = index
                index += 1
                while index < lines.count, !Line(lines[index]).closes(fence) {
                    content.append(string(withoutReturn(lines[index])))
                    index += 1
                }
                blocks.append(Block(kind: .code, line: start, text: content.joined(separator: "\n"), marker: fence.info))
                indents = []
                continue
            }
            if let heading = line.heading {
                blocks.append(Block(kind: .heading, line: index, level: heading.level, text: heading.text))
                indents = []
                continue
            }
            if line.isRule {
                blocks.append(Block(kind: .rule, line: index))
                indents = []
                continue
            }
            if let quote = line.quote {
                if !previousIsBlank, let last = blocks.last, last.kind == .quote, last.level == quote.level {
                    blocks[blocks.count - 1].text += "\n" + quote.text
                } else {
                    blocks.append(Block(kind: .quote, line: index, level: quote.level, text: quote.text))
                }
                indents = []
                continue
            }
            if let item = line.item {
                while let last = indents.last, last > line.indent { indents.removeLast() }
                if indents.last.map({ line.indent >= $0 + 2 }) ?? true { indents.append(line.indent) }
                blocks.append(Block(kind: item.kind, line: index, level: indents.count - 1, text: item.text,
                                    marker: item.marker, checked: item.checked))
                continue
            }
            if index + 1 < lines.count, let table = Line(lines[index + 1]).tableAlignments {
                let header = line.cells
                if line.hasPipe, header.count == table.count {
                    var block = Block(kind: .table, line: index, rows: [header], alignments: table)
                    index += 2
                    while index < lines.count {
                        let row = Line(lines[index])
                        guard row.hasPipe else { break }
                        block.rows.append(Array((row.cells + Array(repeating: "", count: table.count)).prefix(table.count)))
                        index += 1
                    }
                    index -= 1
                    blocks.append(block)
                    indents = []
                    continue
                }
            }
            let words = string(line.rest)
            if !previousIsBlank, let last = blocks.last, last.kind == .paragraph || (last.isListItem && line.indent >= 2) {
                blocks[blocks.count - 1].text += "\n" + words
            } else {
                blocks.append(Block(kind: .paragraph, line: index, text: words))
                indents = []
            }
        }
        return blocks
    }

    /// Le texte avec la case de la ligne `line` cochée ou décochée ; nil si
    /// cette ligne n'a pas (ou plus) de case.
    static func toggledTask(_ text: String, line: Int) -> String? {
        var lines = text.components(separatedBy: "\n")
        guard lines.indices.contains(line) else { return nil }
        var units = Array(lines[line].utf16)
        guard let item = Line(units).item, item.kind == .task else { return nil }
        units[item.box] = item.checked ? U.space : U.x
        lines[line] = string(units)
        return lines.joined(separator: "\n")
    }

    // MARK: Dans une ligne

    static func spans(_ text: String) -> [Span] {
        var parser = InlineParser(Array(text.utf16))
        parser.parse(0, parser.units.count, Style(), nesting: 0)
        return parser.spans
    }

    // MARK: Réglage

    /// Notes montrées interprétées sur cet appareil (réglage local, pas dans la note).
    static let storageKey = "markdownNotes"
    private static let keptNotes = 500

    /// Les notes de texte, au coffre ou non ; les autres modes ont leur propre affichage.
    static func applies(to note: Note) -> Bool {
        let mode = NoteMode(rawValue: note.keyword) ?? .plain
        return mode == .plain || mode == .vault
    }

    /// Le texte à interpréter. Note du coffre (déchiffrée) : sans sa ligne
    /// « vault: … », déjà montrée comme titre. Une ligne vide la remplace, pour
    /// que les cases gardent leur numéro de ligne (`toggledTask`).
    static func body(of text: String, inVault: Bool) -> String {
        guard inVault else { return text }
        let (header, rest) = VaultEnvelope.split(text)
        return Note.detectedKeyword(in: header) == VaultEnvelope.keyword ? rest : text
    }

    /// Rien à interpréter (`body` vide) : la note s'ouvre dans l'éditeur.
    static func isBlank(_ body: String) -> Bool { body.allSatisfy(\.isWhitespace) }

    static func isInterpreted(_ uuid: String, in raw: String) -> Bool {
        raw.components(separatedBy: ",").contains(uuid)
    }

    static func setting(_ interpreted: Bool, for uuid: String, in raw: String) -> String {
        var all = raw.components(separatedBy: ",").filter { !$0.isEmpty && $0 != uuid }
        if interpreted { all.append(uuid) }
        return all.suffix(keptNotes).joined(separator: ",")
    }
}

// MARK: - Caractères

/// Unités UTF-16, comme les chaînes de Kotlin.
private enum U {
    static let tab: UInt16 = 9, newline: UInt16 = 10, carriageReturn: UInt16 = 13, space: UInt16 = 32
    static let bang: UInt16 = 33, quote: UInt16 = 34, hash: UInt16 = 35, apostrophe: UInt16 = 39
    static let open: UInt16 = 40, close: UInt16 = 41, star: UInt16 = 42, plus: UInt16 = 43, dash: UInt16 = 45, dot: UInt16 = 46
    static let colon: UInt16 = 58, less: UInt16 = 60, greater: UInt16 = 62
    static let bracket: UInt16 = 91, backslash: UInt16 = 92, endBracket: UInt16 = 93, underscore: UInt16 = 95, backtick: UInt16 = 96
    static let x: UInt16 = 120, pipe: UInt16 = 124, brace: UInt16 = 125, tilde: UInt16 = 126, bullet: UInt16 = 0x2022

    static func isBlank(_ unit: UInt16) -> Bool { unit == space || unit == tab }
    static func isSpace(_ unit: UInt16) -> Bool { isBlank(unit) || unit == newline || unit == 0xA0 || unit == 0x202F }
    static func isDigit(_ unit: UInt16) -> Bool { unit >= 48 && unit <= 57 }
    static func isPunctuation(_ unit: UInt16) -> Bool {
        (33...47).contains(unit) || (58...64).contains(unit) || (91...96).contains(unit) || (123...126).contains(unit)
    }
    /// Lettre ou chiffre, au sens de `Char.isLetterOrDigit` en Kotlin.
    static func isWord(_ unit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber: return true
        default: return false
        }
    }
}

private func string(_ units: some Collection<UInt16>) -> String { String(decoding: units, as: UTF16.self) }

private func withoutReturn(_ units: [UInt16]) -> [UInt16] {
    units.last == U.carriageReturn ? Array(units.dropLast()) : units
}

private func trimmed(_ units: ArraySlice<UInt16>) -> ArraySlice<UInt16> {
    var slice = units
    while let first = slice.first, U.isBlank(first) { slice.removeFirst() }
    while let last = slice.last, U.isBlank(last) { slice.removeLast() }
    return slice
}

// MARK: - Ligne

private struct Line {
    struct Item { var kind: NoteMarkdown.Kind; var text: String; var marker = ""; var checked = false; var box = 0 }
    struct Fence { var unit: UInt16; var count: Int; var info: String }

    /// Retrait en colonnes (une tabulation en vaut quatre).
    private(set) var indent = 0
    /// La ligne sans ses blancs de bord ; ses indices sont ceux de la ligne.
    let rest: ArraySlice<UInt16>

    init(_ units: [UInt16]) {
        let line = withoutReturn(units)
        for unit in line {
            guard U.isBlank(unit) else { break }
            indent += unit == U.tab ? 4 : 1
        }
        rest = trimmed(line[...])
    }

    private func run(_ unit: UInt16) -> Int { rest.prefix { $0 == unit }.count }

    var heading: (level: Int, text: String)? {
        let level = run(U.hash)
        guard (1...6).contains(level) else { return nil }
        let after = rest.dropFirst(level)
        guard let first = after.first, U.isBlank(first) else { return nil }
        var text = trimmed(after)
        // « ## Titre ## » : les dièses de fin ne sont pas du titre.
        let closing = text.reversed().prefix { $0 == U.hash }.count
        if closing > 0 {
            let before = text.dropLast(closing)
            if before.last.map(U.isBlank) ?? false { text = trimmed(before) }
        }
        return (level, string(text))
    }

    var fence: Fence? {
        guard let unit = rest.first, unit == U.backtick || unit == U.tilde else { return nil }
        let count = run(unit)
        let info = trimmed(rest.dropFirst(count))
        guard count >= 3, !(unit == U.backtick && info.contains(U.backtick)) else { return nil }
        return Fence(unit: unit, count: count, info: string(info))
    }

    func closes(_ fence: Fence) -> Bool {
        rest.count >= fence.count && rest.allSatisfy { $0 == fence.unit }
    }

    var isRule: Bool {
        guard let unit = rest.first, unit == U.dash || unit == U.star || unit == U.underscore else { return false }
        return rest.allSatisfy { $0 == unit || U.isBlank($0) } && rest.filter { $0 == unit }.count >= 3
    }

    var quote: (level: Int, text: String)? {
        var level = 0
        var left = rest
        while left.first == U.greater {
            level += 1
            left = trimmed(left.dropFirst())
        }
        return level == 0 ? nil : (level, string(left))
    }

    var item: Item? {
        guard let first = rest.first else { return nil }
        if first == U.dash || first == U.star || first == U.plus || first == U.bullet {
            let after = rest.dropFirst()
            guard let blank = after.first, U.isBlank(blank) else { return nil }
            let content = trimmed(after)
            let start = content.startIndex
            if content.count >= 3, content[start] == U.bracket, content[start + 2] == U.endBracket,
               content.count == 3 || U.isBlank(content[start + 3]) {
                let mark = content[start + 1]
                if mark == U.space || mark == U.x || mark == U.x - 32 {
                    return Item(kind: .task, text: string(trimmed(content.dropFirst(3))), checked: mark != U.space, box: start + 1)
                }
            }
            return Item(kind: .bullet, text: string(content))
        }
        let digits = rest.prefix(while: U.isDigit).count
        guard (1...9).contains(digits) else { return nil }
        let after = rest.dropFirst(digits)
        guard let sign = after.first, sign == U.dot || sign == U.close,
              let blank = after.dropFirst().first, U.isBlank(blank) else { return nil }
        return Item(kind: .ordered, text: string(trimmed(after.dropFirst())), marker: string(rest.prefix(digits + 1)))
    }

    // MARK: Tableau

    /// Coupée aux « | » non protégés par « \ ».
    private var pieces: [ArraySlice<UInt16>] {
        var pieces: [ArraySlice<UInt16>] = []
        var start = rest.startIndex
        var index = start
        while index < rest.endIndex {
            if rest[index] == U.backslash { index += 2; continue }
            if rest[index] == U.pipe { pieces.append(rest[start..<index]); start = index + 1 }
            index += 1
        }
        pieces.append(rest[start...])
        return pieces
    }

    var hasPipe: Bool { pieces.count > 1 }

    var cells: [String] {
        var all = pieces.map(trimmed)
        if all.count > 1, all[0].isEmpty { all.removeFirst() }
        if all.count > 1, all[all.count - 1].isEmpty { all.removeLast() }
        return all.map { string($0) }
    }

    /// « | --- | :-: | --: | » : la ligne qui fait un tableau de celle d'avant.
    var tableAlignments: [NoteMarkdown.Alignment]? {
        guard rest.contains(U.pipe), rest.allSatisfy({ $0 == U.pipe || $0 == U.dash || $0 == U.colon || U.isBlank($0) }) else { return nil }
        var result: [NoteMarkdown.Alignment] = []
        for cell in cells {
            let left = cell.hasPrefix(":"), right = cell.hasSuffix(":")
            let dashes = cell.dropFirst(left ? 1 : 0).dropLast(right ? 1 : 0)
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            result.append(left && right ? .center : right ? .trailing : .leading)
        }
        return result
    }
}

// MARK: - Styles dans la ligne

/// Une passe de gauche à droite. Le travail reste proportionnel au texte : un
/// marqueur sans fermeture n'est cherché qu'une fois, et l'imbrication est limitée.
private struct InlineParser {
    let units: [UInt16]
    private(set) var spans: [NoteMarkdown.Span] = []
    /// Début d'un `code` → sa fin et la longueur de ses accents graves.
    private var codes: [Int: (end: Int, ticks: Int)] = [:]

    private static let maxNesting = 10
    private static let maxLinkText = 500
    private static let maxAddress = 2_000

    init(_ units: [UInt16]) {
        self.units = units
        findCodes()
    }

    private func run(at index: Int, to end: Int) -> Int {
        var next = index
        while next < end, units[next] == units[index] { next += 1 }
        return next - index
    }

    private mutating func findCodes() {
        var starts: [Int: [Int]] = [:]
        var index = 0
        while index < units.count {
            guard units[index] == U.backtick else { index += 1; continue }
            let count = run(at: index, to: units.count)
            starts[count, default: []].append(index)
            index += count
        }
        guard !starts.isEmpty else { return }
        var used: [Int: Int] = [:]
        index = 0
        while index < units.count {
            if units[index] == U.backslash { index += 2; continue }
            guard units[index] == U.backtick else { index += 1; continue }
            let count = run(at: index, to: units.count)
            let candidates = starts[count] ?? []
            var next = used[count] ?? 0
            while next < candidates.count, candidates[next] <= index { next += 1 }
            used[count] = next
            if next < candidates.count {
                codes[index] = (candidates[next] + count, count)
                index = candidates[next] + count
            } else {
                index += count
            }
        }
    }

    private mutating func emit(_ text: ArraySlice<UInt16>, _ style: NoteMarkdown.Style) {
        guard !text.isEmpty else { return }
        if let last = spans.last, last.style == style {
            spans[spans.count - 1].text += string(text)
        } else {
            spans.append(NoteMarkdown.Span(text: string(text), style: style))
        }
    }

    mutating func parse(_ start: Int, _ end: Int, _ style: NoteMarkdown.Style, nesting: Int) {
        var index = start
        /// Début du texte ordinaire pas encore écrit.
        var plain = start
        /// Marqueurs déjà cherchés en vain plus à gauche : pas de fermeture à droite non plus.
        var hopeless = Set<Int>()

        while index < end {
            let unit = units[index]
            if unit == U.backslash, index + 1 < end, U.isPunctuation(units[index + 1]) || units[index + 1] == U.newline {
                emit(units[plain..<index], style)
                plain = index + 1
                index += 2
                continue
            }
            if unit == U.backtick {
                if let code = codes[index], code.end <= end {
                    emit(units[plain..<index], style)
                    var content = units[(index + code.ticks)..<(code.end - code.ticks)]
                    if content.count > 2, content.first == U.space, content.last == U.space, content.contains(where: { $0 != U.space }) {
                        content = content.dropFirst().dropLast()
                    }
                    var coded = style
                    coded.code = true
                    emit(content, coded)
                    index = code.end
                    plain = index
                } else {
                    index += run(at: index, to: end)
                }
                continue
            }
            if style.link == nil {
                let isImage = unit == U.bang && index + 1 < end && units[index + 1] == U.bracket
                if isImage || unit == U.bracket, let link = link(at: isImage ? index + 1 : index, to: end) {
                    emit(units[plain..<index], style)
                    var linked = style
                    linked.link = link.address
                    if link.text.isEmpty {
                        emit(Array(link.address.utf16)[...], linked)
                    } else {
                        parse(link.text.lowerBound, link.text.upperBound, linked, nesting: nesting + 1)
                    }
                    index = link.end
                    plain = index
                    continue
                }
                let isWrapped = unit == U.less
                if isWrapped || index == 0 || !U.isWord(units[index - 1]),
                   let address = address(at: isWrapped ? index + 1 : index, to: end),
                   !isWrapped || (address.end < end && units[address.end] == U.greater) {
                    emit(units[plain..<index], style)
                    var linked = style
                    linked.link = address.url
                    emit(units[(isWrapped ? index + 1 : index)..<address.end], linked)
                    index = isWrapped ? address.end + 1 : address.end
                    plain = index
                    continue
                }
            }
            if unit == U.star || unit == U.underscore || unit == U.tilde {
                let count = run(at: index, to: end)
                if nesting < Self.maxNesting, opens(index, count, end),
                   let found = closing(index, count, end, &hopeless) {
                    emit(units[plain..<index], style)
                    var inner = style
                    if unit == U.tilde { inner.strike = true } else {
                        if found.length >= 2 { inner.bold = true }
                        if found.length != 2 { inner.italic = true }
                    }
                    parse(index + found.length, found.at, inner, nesting: nesting + 1)
                    index = found.at + found.length
                    plain = index
                } else {
                    index += count
                }
                continue
            }
            index += 1
        }
        emit(units[min(plain, end)..<end], style)
    }

    // MARK: Gras, italique, barré

    private func opens(_ index: Int, _ count: Int, _ end: Int) -> Bool {
        let unit = units[index]
        guard index + count < end, !U.isSpace(units[index + count]) else { return false }
        if unit == U.tilde { return count == 2 }
        guard count <= 3 else { return false }
        if unit == U.underscore { return index == 0 || !U.isWord(units[index - 1]) }
        return !isMultiplication(index, count)
    }

    /// « 2*3 » : une multiplication, pas un marqueur.
    private func isMultiplication(_ index: Int, _ count: Int) -> Bool {
        count == 1 && index > 0 && index + 1 < units.count && U.isDigit(units[index - 1]) && U.isDigit(units[index + 1])
    }

    private func closing(_ index: Int, _ count: Int, _ end: Int, _ hopeless: inout Set<Int>) -> (at: Int, length: Int)? {
        let unit = units[index]
        for length in count == 3 ? [3, 1, 2] : [count] {
            let key = Int(unit) * 4 + length
            guard !hopeless.contains(key) else { continue }
            if let at = closer(unit, length, from: index + length, to: end) { return (at, length) }
            hopeless.insert(key)
        }
        return nil
    }

    private func closer(_ unit: UInt16, _ length: Int, from: Int, to end: Int) -> Int? {
        var index = from
        while index < end {
            if units[index] == U.backslash { index += 2; continue }
            if units[index] == U.backtick {
                index = codes[index]?.end ?? index + run(at: index, to: end)
                continue
            }
            guard units[index] == unit else { index += 1; continue }
            let count = run(at: index, to: end)
            let next = index + count
            if count >= length, !(length == 1 && count == 2), index > from, !U.isSpace(units[index - 1]),
               unit != U.tilde || count == 2,
               unit != U.underscore || next >= units.count || !U.isWord(units[next]),
               unit != U.star || !isMultiplication(index, count) {
                return next - length
            }
            index = next
        }
        return nil
    }

    // MARK: Liens

    /// Adresses qu'une note peut ouvrir ; les autres restent du texte.
    private func safe(_ address: ArraySlice<UInt16>) -> String? {
        guard !address.contains(where: { U.isSpace($0) || $0 < 32 }) else { return nil }
        let text = string(address)
        let lower = text.lowercased()
        for scheme in ["https://", "http://", "mailto:"] where lower.hasPrefix(scheme) && lower.count > scheme.count { return text }
        return lower.hasPrefix("www.") && lower.count > 4 ? "https://" + text : nil
    }

    private func link(at start: Int, to end: Int) -> (text: Range<Int>, address: String, end: Int)? {
        var depth = 0
        var index = start
        let limit = min(end, start + Self.maxLinkText)
        while index < limit {
            let unit = units[index]
            if unit == U.backslash { index += 2; continue }
            if let code = codes[index] { index = code.end; continue }
            if unit == U.bracket { depth += 1 }
            if unit == U.endBracket { depth -= 1; if depth == 0 { break } }
            index += 1
        }
        guard index < limit, index + 1 < end, units[index + 1] == U.open else { return nil }
        let text = (start + 1)..<index
        index += 2
        let last = min(end, index + Self.maxAddress)
        while index < last, U.isBlank(units[index]) { index += 1 }
        let address: ArraySlice<UInt16>
        if index < last, units[index] == U.less {
            let from = index + 1
            while index < last, units[index] != U.greater { index += 1 }
            guard index < last else { return nil }
            address = units[from..<index]
            index += 1
        } else {
            let from = index
            var open = 0
            while index < last, !U.isSpace(units[index]) {
                if units[index] == U.open { open += 1 }
                if units[index] == U.close { if open == 0 { break }; open -= 1 }
                index += 1
            }
            address = units[from..<index]
        }
        while index < last, U.isBlank(units[index]) { index += 1 }
        // Titre facultatif : [texte](adresse "titre").
        if index < last, units[index] == U.quote || units[index] == U.apostrophe {
            let sign = units[index]
            index += 1
            while index < last, units[index] != sign { index += 1 }
            index += 1
            while index < last, U.isBlank(units[index]) { index += 1 }
        }
        guard index < last, units[index] == U.close, let url = safe(address) else { return nil }
        return (text, url, index + 1)
    }

    /// Adresse web écrite telle quelle. La ponctuation qui la suit n'en fait
    /// pas partie, une parenthèse fermante seulement si elle ne ferme rien.
    private func address(at start: Int, to end: Int) -> (url: String, end: Int)? {
        guard start < end, let prefix = [Array("https://".utf16), Array("http://".utf16), Array("www.".utf16)].first(where: { prefix in
            start + prefix.count <= end && zip(prefix, units[start...]).allSatisfy { wanted, unit in
                unit == wanted || ((65...90).contains(unit) && unit + 32 == wanted)
            }
        }) else { return nil }
        var index = start
        var opened = 0, closed = 0
        while index < end, !U.isSpace(units[index]), ![U.less, U.greater, U.quote, U.backtick].contains(units[index]) {
            if units[index] == U.open { opened += 1 }
            if units[index] == U.close { closed += 1 }
            index += 1
        }
        let trailing = Set(".,;:!?]*_~".utf16).union([U.brace])
        while index > start {
            let last = units[index - 1]
            if last == U.close, closed > opened { closed -= 1 } else if !trailing.contains(last) { break }
            index -= 1
        }
        guard index > start + prefix.count, let url = safe(units[start..<index]) else { return nil }
        return (url, index)
    }
}
