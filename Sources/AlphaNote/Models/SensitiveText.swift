import Foundation

/// Données sensibles écrites en clair dans une note : mot de passe, code
/// d'accès, clé, numéro de carte, de compte ou de pièce d'identité.
///
/// Reconnues **sur l'appareil**, par des règles, sans réseau : une telle note
/// est proposée au rayon « À sécuriser » (`ThemeSorter`) et ne part jamais au
/// serveur JEV (`ThemeClassificationFeature.candidates`). Au doute, la note est
/// gardée ici : se tromper dans ce sens ne coûte qu'un rayon proposé.
///
/// Mêmes règles qu'Android (`domain/SensitiveText.kt`), vérifiées par
/// docs/vectors/sensitive-notes.json.
enum SensitiveText {
    /// Rayon proposé à ces notes.
    static let shelf = "À sécuriser"

    static func isSensitive(title: String, content: String) -> Bool {
        let text = (title + "\n" + content)
            .replacingOccurrences(of: #"\p{Zs}"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\u{2019}", with: "'")
        return hasKey(text) || hasNumber(text) || hasLabelledSecret(text)
    }

    // MARK: - Clés et jetons

    private static let keys: [NSRegularExpression] = [
        #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#,
        #"\bsk[-_][A-Za-z0-9_-]{20,}"#,
        #"\bgh[pousr]_[A-Za-z0-9]{30,}"#,
        #"\bgithub_pat_[A-Za-z0-9_]{30,}"#,
        #"\bglpat-[A-Za-z0-9_-]{20,}"#,
        #"\bAKIA[0-9A-Z]{16}\b"#,
        #"\bxox[abprs]-[A-Za-z0-9-]{10,}"#,
        #"\bAIza[A-Za-z0-9_-]{35}"#,
        #"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}"#,
        // Adresse qui porte un mot de passe : « rtsp://nom:secret@… ».
        #"://[^/\s:@]+:[^/\s@]+@"#,
    ].map(regex)

    private static func hasKey(_ text: String) -> Bool { keys.contains { first($0, in: text) != nil } }

    // MARK: - Numéros vérifiables

    private static let card = regex(#"(?<![0-9-])(?:(?:[0-9]{4}[ -]?){3}[0-9]{4}|3[47][0-9]{2}[ -]?[0-9]{6}[ -]?[0-9]{5})(?![0-9])"#)
    private static let cardBrand = regex(#"^(?:4[0-9]{15}|5[1-5][0-9]{14}|2[2-7][0-9]{14}|6(?:011|4[4-9][0-9]|5[0-9]{2})[0-9]{12}|3[47][0-9]{13})$"#)
    private static let iban = regex(#"(?<![A-Z0-9])([A-Z]{2})[0-9]{2}(?: ?[A-Z0-9]){11,30}"#)
    private static let ibanLengths = [
        "AT": 20, "BE": 16, "CH": 21, "DE": 22, "DK": 18, "ES": 24, "FI": 18, "FR": 27, "GB": 22,
        "IE": 22, "IT": 27, "LU": 20, "MC": 27, "NL": 18, "NO": 15, "PL": 28, "PT": 25, "SE": 24,
    ]
    /// Registre national belge : « 85.01.01-001.12 ».
    private static let belgianID = regex(#"(?<![0-9])([0-9]{2})[. ]?([0-9]{2})[. ]?([0-9]{2})[-. ]([0-9]{3})[. ]([0-9]{2})(?![0-9])"#)
    /// Sécurité sociale française : 13 chiffres et une clé.
    private static let frenchID = regex(#"(?<![0-9])([12]) ?([0-9]{2}) ?([0-9]{2}) ?([0-9]{2}) ?([0-9]{3}) ?([0-9]{3}) ?([0-9]{2})(?![0-9])"#)

    private static func hasNumber(_ text: String) -> Bool {
        for match in all(card, in: text) {
            let digits = match.filter { $0 != " " && $0 != "-" }
            if first(cardBrand, in: digits) != nil, passesLuhn(digits) { return true }
        }
        for match in all(iban, in: text.uppercased()) {
            let compact = match.filter { $0 != " " }
            guard let length = ibanLengths[String(compact.prefix(2))], compact.count >= length else { continue }
            let account = compact.prefix(length)
            if mod97(account.dropFirst(4) + account.prefix(4)) == 1 { return true }
        }
        for match in all(belgianID, in: text) {
            let digits = match.filter { $0.isASCII && $0.isNumber }
            let number = digits.dropLast(2), check = Int(digits.suffix(2)) ?? -1
            // Né en 2000 ou après : un 2 devant le numéro.
            if 97 - mod97(number) == check || 97 - mod97("2" + number) == check { return true }
        }
        for match in all(frenchID, in: text) {
            let digits = match.filter { $0.isASCII && $0.isNumber }
            if 97 - mod97(digits.dropLast(2)) == Int(digits.suffix(2)) ?? -1 { return true }
        }
        return false
    }

    private static func passesLuhn(_ digits: String) -> Bool {
        var sum = 0
        for (index, character) in digits.reversed().enumerated() {
            guard let digit = character.wholeNumberValue else { return false }
            let doubled = index % 2 == 1 ? digit * 2 : digit
            sum += doubled > 9 ? doubled - 9 : doubled
        }
        return sum % 10 == 0
    }

    /// Reste modulo 97, lettres comprises (A = 10 … Z = 35, règle des IBAN).
    private static func mod97(_ text: some StringProtocol) -> Int {
        var rest = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 48...57: rest = (rest * 10 + Int(scalar.value) - 48) % 97
            case 65...90: rest = (rest * 100 + Int(scalar.value) - 55) % 97
            default: return -1
            }
        }
        return rest
    }

    // MARK: - « Mot de passe : … »

    private static let words = #"(?: [a-z][a-z'-]*)"#
    private static let label = "(?:mots? de passe|mdp|password|passwd|passphrase|pwd|digicode"
        + "|cle (?:wi-?fi|wep|wpa2?|api|d'acces|secrete)|api[ _-]?key|secret[ _-]?key"
        + "|code (?:pin|puk|secret|d'acces|d'entree|de securite|(?:de l'|d')?alarme|(?:de la |du |de l')?(?:porte|portail|coffre|immeuble|garage|carte|wi-?fi)))"
    /// « mot de passe du routeur : valeur ».
    private static let labelled = regex(#"(?<![a-z0-9])"# + label + words + #"{0,4} ?[:=] ?(\S.*)$"#)
    /// « code pin 4821 », « le mot de passe est Xy12 ».
    private static let adjacent = regex(#"(?<![a-z0-9])"# + label + words + #"{0,2} ([^ ]*[0-9][^ ]*)"#)
    /// Un libellé seul sur sa ligne : la valeur est à la ligne suivante.
    private static let alone = regex("^(?:[a-z'-]+ ){0,3}" + label + words + "{0,4} ?:?$")
    private static let shortCode = regex(#"(?<![a-z0-9])(?:pin|puk|cvv|cvc)(?: code)? ?[:=]? ?[0-9]{3,8}(?![0-9])"#)
    /// Libellés plus vagues : la valeur doit avoir l'allure d'une clé.
    private static let vague = regex(#"(?<![a-z0-9])(?:wi-?fi|token|jeton|secret)"# + words + #"{0,4} ?[:=] ?(\S+)"#)
    private static let vagueAlone = regex("^(?:[a-z'-]+ ){0,3}wi-?fi" + words + "{0,4} ?:?$")
    private static let identity = regex(#"(?:(?:numero|n°|no) ?(?:de la |de |du |d')?(?:passeport|carte d'identite|registre national|securite sociale|permis)|registre national|(?<![a-z])niss(?![a-z])|(?:passeport|carte d'identite) ?(?:n°|numero))(.*)$"#)

    private static let bullet = regex(#"^(?:[-*•] ?|\[[ x]?\] ?)+"#)
    private static let dateOrTime = regex(#"^(?:(?:19|20)[0-9]{2}|[0-9]{1,2}[/.:h][0-9]{0,2}(?:[/.:][0-9]{2,4})?|[0-9]{4}-[0-9]{2}-[0-9]{2})$"#)
    private static let notAValue = regex(#"^(?:\$\{?[a-z_][a-z0-9_]*\}?|<[^>]*>|[a-z_.]+\(.*\)?|[a-z]+://.*|\.{2,}|…|\?+|-+|_+|\*+)$"#)
    private static let spacedDigits = regex(#"^[0-9][0-9 -]{3,}$"#)
    /// Mots qui parlent d'un mot de passe sans l'écrire.
    private static let plainWords: Set<String> = [
        "oublie", "oubliee", "perdu", "perdue", "inconnu", "changer", "change", "changee", "modifie", "aucun", "vide",
        "demander", "voir", "idem", "pareil", "forgotten", "unknown", "reset", "todo", "expired", "expire",
        "string", "text", "varchar", "null", "none", "true", "false", "bool", "optional", "required", "input",
    ]

    private static func hasLabelledSecret(_ text: String) -> Bool {
        let lines = text.components(separatedBy: "\n").compactMap { raw -> String? in
            let folded = raw.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
                .lowercased().trimmingCharacters(in: .whitespaces)
            let line = bullet.stringByReplacingMatches(in: folded, range: range(folded), withTemplate: "")
                .trimmingCharacters(in: .whitespaces)
            return line.isEmpty ? nil : line
        }
        for (index, line) in lines.enumerated() {
            if first(shortCode, in: line) != nil { return true }
            if let value = capture(labelled, in: line), isSecret(value) { return true }
            if let raw = capture(adjacent, in: line), first(notAValue, in: raw) == nil,
               trimmed(raw).count >= 4, !isDateOrTime(trimmed(raw)) { return true }
            if let raw = capture(vague, in: line), looksLikeKey(raw) { return true }
            if let rest = capture(identity, in: line),
               rest.split(separator: " ").map({ trimmed(String($0)) }).contains(where: { $0.filter(isDigit).count >= 5 && !isDateOrTime($0) }) { return true }
            guard index + 1 < lines.count, !lines[index + 1].contains(" ") else { continue }
            let next = lines[index + 1]
            if first(alone, in: line) != nil, next.count >= 4, next.contains(where: { !$0.isLetter }),
               !isDateOrTime(next), first(notAValue, in: next) == nil { return true }
            if first(vagueAlone, in: line) != nil, looksLikeKey(next) { return true }
        }
        return false
    }

    /// La valeur d'un « mot de passe : … » : un code, ou un mot seul qui ne dit pas autre chose.
    private static func isSecret(_ value: String) -> Bool {
        if first(spacedDigits, in: value) != nil { return true }
        let words = value.split(separator: " ").map(String.init)
        // Lu tel quel : « getpass.getpass() » sans ses parenthèses aurait l'air d'un mot.
        guard let raw = words.first, first(notAValue, in: raw) == nil else { return false }
        let tokens = words.map(trimmed), token = tokens[0]
        if token.count >= 4, token.contains(where: isDigit), !isDateOrTime(token) { return true }
        if tokens.count == 1 { return token.count >= 4 && !isDateOrTime(token) && !plainWords.contains(token) }
        return tokens.contains { $0.count >= 6 && $0.contains(where: isDigit) && $0.contains(where: isLatin) }
    }

    /// Huit caractères au moins, avec des lettres et des chiffres.
    private static func looksLikeKey(_ raw: String) -> Bool {
        let token = trimmed(raw)
        return token.count >= 8 && token.contains(where: isDigit) && token.contains(where: isLatin) && first(notAValue, in: raw) == nil
    }

    // MARK: - Outils

    private static func isDigit(_ character: Character) -> Bool { ("0"..."9").contains(character) }
    private static func isLatin(_ character: Character) -> Bool { ("a"..."z").contains(character) }
    private static func isDateOrTime(_ token: String) -> Bool { first(dateOrTime, in: token) != nil }
    private static func trimmed(_ token: String) -> String { token.trimmingCharacters(in: CharacterSet(charactersIn: ",;.()\"'«»")) }

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
    private static func range(_ text: String) -> NSRange { NSRange(text.startIndex..., in: text) }

    private static func first(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        regex.firstMatch(in: text, range: range(text))
    }

    private static func capture(_ regex: NSRegularExpression, in text: String) -> String? {
        first(regex, in: text).flatMap { Range($0.range(at: 1), in: text) }.map { String(text[$0]) }
    }

    private static func all(_ regex: NSRegularExpression, in text: String) -> [String] {
        regex.matches(in: text, range: range(text)).compactMap { Range($0.range, in: text) }.map { String(text[$0]) }
    }
}
