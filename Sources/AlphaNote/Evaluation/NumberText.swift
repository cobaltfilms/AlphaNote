import Foundation

/// Écriture et lecture des nombres du mode math, identiques sur Mac, iOS et
/// Android (cas communs : docs/vectors/math-notes.json). Les résultats sont
/// écrits dans le texte de la note et synchronisés : deux appareils qui
/// formatent autrement le même résultat se réécriraient l'un l'autre.
enum NumberText {
    /// Un nombre : entier ou décimal (point ou virgule), exposant facultatif.
    /// Chiffres ASCII seulement (`\d` accepte aussi les chiffres arabes en ICU, pas en Java).
    static let numberPattern = "[0-9]+(?:[.,][0-9]+)?(?:[eE][-+]?[0-9]+)?"

    // MARK: - Lecture

    private static let groupedNumber = try! NSRegularExpression(
        pattern: "(?<![0-9.,])[0-9]{1,3}(?:[ \\u00A0\\u2009\\u202F][0-9]{3}(?![0-9]))+(?:,[0-9]+|\\.[0-9]+)?"
    )
    private static let dottedThousands = try! NSRegularExpression(
        pattern: "(?<![0-9.,])[0-9]{1,3}(?:\\.[0-9]{3})+(?=,[0-9])"
    )

    /// Milliers à la française : « 1 500 », « 1 000,5 » (espaces, insécable,
    /// fine insécable) et « 1.000,50 » deviennent « 1500 », « 1000,5 »,
    /// « 1000,50 ». « 1.000 » seul reste un décimal.
    static func normalizeGrouping(_ text: String) -> String {
        var result = text
        for regex in [groupedNumber, dottedThousands] {
            let ns = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let mutable = NSMutableString(string: result)
            for match in matches.reversed() {
                let piece = ns.substring(with: match.range)
                let cleaned = piece.filter { !" \u{00A0}\u{2009}\u{202F}".contains($0) }
                let joined = regex === dottedThousands ? cleaned.replacingOccurrences(of: ".", with: "") : cleaned
                mutable.replaceCharacters(in: match.range, with: joined)
            }
            result = mutable as String
        }
        return result
    }

    // MARK: - Écriture

    /// Seuils sous lesquels on écrit plus de décimales (4 chiffres significatifs).
    private static let smallThresholds: [Double] = [1e-5, 1e-6, 1e-7, 1e-8, 1e-9, 1e-10, 1e-11]

    /// Texte d'un résultat : entier sans décimales, sinon 4 décimales (la valeur
    /// binaire exacte arrondie, égalité au pair) sans zéros inutiles ; sous
    /// 0,0001, 4 chiffres significatifs (« 1 mg en kg » = 0.000001, jamais 0 ni -0).
    /// À partir de 1e15 : 15 chiffres significatifs au plus, puis des zéros
    /// (« 1e20 km en mm » = 100000000000000000000000000, pas les chiffres du binaire).
    static func format(_ value: Double) -> String {
        if !value.isFinite { return String(value) }
        if value == value.rounded(.down), Swift.abs(value) < 1e15 { return String(Int64(value)) }
        if Swift.abs(value) >= 1e15 { return large(value) }
        let magnitude = Swift.abs(value)
        var decimals = 4
        if magnitude < 1e-4 {
            decimals = 8 + smallThresholds.filter { magnitude < $0 }.count
        }
        var formatted = String(format: "%.\(decimals)f", value)
        while formatted.last == "0" { formatted.removeLast() }
        if formatted.last == "." { formatted.removeLast() }
        return formatted == "-0" ? "0" : formatted
    }

    /// 15 chiffres significatifs (la valeur binaire exacte arrondie, égalité au
    /// pair : `%.14e`), puis autant de zéros qu'il en faut. Un double n'a pas 16
    /// chiffres exacts : les suivants ne diraient rien du calcul.
    private static func large(_ value: Double) -> String {
        let scientific = String(format: "%.14e", value) // « -1.23456789012346e+19 »
        guard let marker = scientific.firstIndex(of: "e"),
              let exponent = Int(scientific[scientific.index(after: marker)...]) else { return scientific }
        let digits = scientific[..<marker].filter(\.isNumber)
        return (value < 0 ? "-" : "") + digits + String(repeating: "0", count: max(0, exponent - 14))
    }

    /// Nombre en pleine précision, décimal sans exposant (« 0.00001 », jamais
    /// « 1e-05 ») : c'est ce texte qui revient dans une expression.
    static func plain(_ value: Double) -> String {
        if value == 0 { return "0" }
        guard value.isFinite else { return String(value) }
        let text = "\(Swift.abs(value))"
        var digits = text
        var exponent = 0
        if let marker = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            digits = String(text[..<marker])
            exponent = Int(text[text.index(after: marker)...].replacingOccurrences(of: "+", with: "")) ?? 0
        }
        var whole = digits
        var fraction = ""
        if let dot = digits.firstIndex(of: ".") {
            whole = String(digits[..<dot])
            fraction = String(digits[digits.index(after: dot)...])
        }
        var all = whole + fraction
        var pointAt = whole.count + exponent
        if pointAt <= 0 {
            all = String(repeating: "0", count: -pointAt) + all
            pointAt = 0
        } else if pointAt > all.count {
            all += String(repeating: "0", count: pointAt - all.count)
        }
        var integerPart = String(all.prefix(pointAt))
        var fractionPart = String(all.dropFirst(pointAt))
        while fractionPart.last == "0" { fractionPart.removeLast() }
        while integerPart.count > 1, integerPart.first == "0" { integerPart.removeFirst() }
        if integerPart.isEmpty { integerPart = "0" }
        let sign = value < 0 ? "-" : ""
        return fractionPart.isEmpty ? sign + integerPart : sign + integerPart + "." + fractionPart
    }
}
