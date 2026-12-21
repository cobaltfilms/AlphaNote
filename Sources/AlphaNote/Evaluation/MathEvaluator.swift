import Foundation

/// Évaluateur arithmétique sûr (descente récursive, jamais NSExpression).
///
/// Supporte : + - * / ^, parenthèses, pourcentage familier (« 50% of 200 »,
/// « 100 - 20% »), factorielle `5!`, fonctions usuelles (`sqrt`, `abs`,
/// `round`, `floor`, `ceil`, `ln`, `log`, `log2`, `exp`, `sin`, `cos`, `tan`,
/// `min`, `max`), la constante `pi`/`π`, la multiplication implicite
/// (`2(3+4)`, `3 pi`), la virgule décimale (« 1,5 »), les milliers « 1 500 »
/// et « 1.000,50 », la notation scientifique (`1e-3`) et les exposants `²` `³`.
/// Le signe moins porte sur la puissance : `-2^2` vaut -4, `(-2)^2` vaut 4.
///
/// Les mots inconnus (« 5 pommes + 3 ») sont ignorés : le calcul reste
/// tolérant aux unités et annotations. Un mot inconnu suivi d'une parenthèse
/// est une fonction inconnue → l'expression est rejetée.
final class MathEvaluator {

    /// Imbrication maximale (parenthèses, arguments de fonction, signes
    /// unaires, puissances en chaîne). L'analyse est récursive : sans borne,
    /// une note de 20 000 « ( » faisait déborder la pile et planter l'app.
    static let maxDepth = 64

    // MARK: - API

    /// Évalue une expression. Retourne nil si elle n'est pas analysable.
    func evaluate(_ expression: String) -> Double? {
        guard let tokens = tokenize(normalize(expression)), !tokens.isEmpty else { return nil }
        var pos = 0
        do {
            let result = try parseExpression(tokens, &pos)
            guard pos == tokens.count, result.isFinite else { return nil }
            return result
        } catch {
            return nil
        }
    }

    // MARK: - Jetons

    private enum Token: Equatable {
        case number(Double)
        /// Pourcentage littéral déjà divisé par 100 (« 20% » → 0.2) : relatif
        /// quand il est seul à droite d'un + ou d'un − (« 100 - 20% » = 80).
        case percentNumber(Double)
        case percent
        case factorial
        case `operator`(String)
        case lparen, rparen
        case comma
        case identifier(String)

        var isBinaryOperator: Bool {
            if case .operator = self { return true }
            return false
        }
    }

    private static let functions: [String: ([Double]) -> Double?] = [
        "sqrt": { a in a.count == 1 && a[0] >= 0 ? a[0].squareRoot() : nil },
        "abs": { a in a.count == 1 ? Swift.abs(a[0]) : nil },
        // Les égalités s'arrondissent à l'écart de zéro (Android : même règle).
        "round": { a in a.count == 1 ? a[0].rounded(.toNearestOrAwayFromZero) : nil },
        "floor": { a in a.count == 1 ? a[0].rounded(.down) : nil },
        "ceil": { a in a.count == 1 ? a[0].rounded(.up) : nil },
        "ln": { a in a.count == 1 && a[0] > 0 ? Foundation.log(a[0]) : nil },
        "log": { a in a.count == 1 && a[0] > 0 ? Foundation.log10(a[0]) : nil },
        "log2": { a in a.count == 1 && a[0] > 0 ? Foundation.log2(a[0]) : nil },
        "exp": { a in a.count == 1 ? Foundation.exp(a[0]) : nil },
        "sin": { a in a.count == 1 ? Foundation.sin(a[0]) : nil },
        "cos": { a in a.count == 1 ? Foundation.cos(a[0]) : nil },
        "tan": { a in a.count == 1 ? Foundation.tan(a[0]) : nil },
        // Un argument qui n'est pas un nombre (« 0/0 ») ne donne aucun résultat, où qu'il soit
        // dans la liste (min() et max() de Swift le sautaient selon sa place ; Android : même règle).
        "min": { a in a.isEmpty || a.contains(where: \.isNaN) ? nil : a.min() },
        "max": { a in a.isEmpty || a.contains(where: \.isNaN) ? nil : a.max() }
    ]

    /// « pi », « π » : un nom que l'évaluateur connaît sans définition.
    static func isConstant(_ name: String) -> Bool {
        constants[name.lowercased()] != nil
    }

    private static let constants: [String: Double] = [
        "pi": Double.pi,
        "π": Double.pi
    ]

    /// Nom de fonction ou de constante que l'évaluateur connaît.
    static func isKnownName(_ name: String) -> Bool {
        let key = name.lowercased()
        return functions[key] != nil || constants[key] != nil
    }

    // MARK: - Normalisation

    private func normalize(_ input: String) -> String {
        var expression = input
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "**", with: "^")
            .replacingOccurrences(of: "−", with: "-")

        expression = NumberText.normalizeGrouping(expression)

        // « 3² », « (1+1)³ » : exposants en chiffres supérieurs.
        expression = expression
            .replacingOccurrences(of: #"(?<=[0-9)])²"#, with: "^2", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=[0-9)])³"#, with: "^3", options: .regularExpression)

        expression = Self.separateFunctionArguments(expression)

        // Virgule décimale entre deux chiffres (« 1,5 »).
        expression = expression.replacingOccurrences(
            of: #"(?<=[0-9]),(?=[0-9])"#, with: ".", options: .regularExpression
        )

        // « 2 x 3 » → « 2 * 3 » (x comme signe de multiplication).
        if let regex = try? NSRegularExpression(pattern: "(?<=[0-9]|\\)|%)\\s*[xX]\\s*(?=[0-9]|\\(|[A-Za-z_π])") {
            expression = regex.stringByReplacingMatches(
                in: expression,
                options: [],
                range: NSRange(expression.startIndex..., in: expression),
                withTemplate: "*"
            )
        }

        return expression
    }

    /// « max(3,5) » : une virgule entre deux chiffres est ici un séparateur
    /// d'arguments quand tous les séparateurs de l'appel sont de cette forme
    /// (sinon « max(3,5) » se lirait max(3.5) = 3.5, et « max(1,7,3) » rien).
    /// « max(1,5; 2) » et « max(1,5, 2) » gardent la virgule décimale.
    /// Même règle sur Android (docs/vectors/math-notes.json).
    static func separateFunctionArguments(_ text: String) -> String {
        var chars = Array(text)
        // Une seule passe : chaque parenthèse ouverte garde ses virgules et son « ; »,
        // et l'appel est décidé à sa parenthèse fermante (jamais relu en entier).
        struct Frame { var isCall: Bool; var commas: [Int] = []; var hasSemicolon = false }
        var stack: [Frame] = []
        for index in chars.indices {
            let ch = chars[index]
            if ch == "(" {
                var isCall = false
                if index >= 3 {
                    let name = String(chars[index - 3..<index]).lowercased()
                    let boundary = index == 3 || !(chars[index - 4].isLetter || chars[index - 4] == "_")
                    isCall = (name == "min" || name == "max") && boundary
                }
                stack.append(Frame(isCall: isCall))
            } else if ch == ")" {
                guard let frame = stack.popLast() else { continue }
                guard frame.isCall, !frame.hasSemicolon, !frame.commas.isEmpty else { continue }
                let allBetweenDigits = frame.commas.allSatisfy { position in
                    position > 0 && position + 1 < chars.count
                        && chars[position - 1].isASCIIDigit && chars[position + 1].isASCIIDigit
                }
                if allBetweenDigits {
                    for position in frame.commas { chars[position] = ";" }
                }
            } else if ch == ";", !stack.isEmpty {
                stack[stack.count - 1].hasSemicolon = true
            } else if ch == ",", !stack.isEmpty {
                stack[stack.count - 1].commas.append(index)
            }
        }
        return String(chars)
    }

    // MARK: - Tokenizer

    /// Nil quand un nombre n'est pas lisible (« 1.7.3 ») : l'expression est
    /// rejetée, jamais calculée sans lui.
    private func tokenize(_ input: String) -> [Token]? {
        var raw: [Token] = []
        let chars = Array(input)
        let count = chars.count
        var index = 0

        while index < count {
            let ch = chars[index]

            if ch.isASCIIDigit || ch == "." {
                // Nombre : chiffres et points, puis exposant (« 1e-3 », « 2.5E3 »).
                var number = ""
                while index < count, chars[index].isASCIIDigit || chars[index] == "." {
                    number.append(chars[index]); index += 1
                }
                if index < count, chars[index] == "e" || chars[index] == "E" {
                    var cursor = index + 1
                    if cursor < count, chars[cursor] == "+" || chars[cursor] == "-" { cursor += 1 }
                    if cursor < count, chars[cursor].isASCIIDigit {
                        while cursor < count, chars[cursor].isASCIIDigit { cursor += 1 }
                        number += String(chars[index..<cursor])
                        index = cursor
                    }
                }
                if let value = Double(number) {
                    raw.append(.number(value))
                } else if number.contains(where: { $0.isASCIIDigit }) {
                    return nil
                } // un point seul (fin de phrase) est ignoré
                continue
            }

            if ch.isLetter || ch == "_" || ch == "π" {
                var word = ""
                while index < count, chars[index].isLetter || chars[index] == "_" || chars[index] == "π" {
                    word.append(chars[index]); index += 1
                }
                // « log2 » : les chiffres font partie du nom d'une fonction connue.
                var cursor = index
                while cursor < count, chars[cursor].isASCIIDigit { cursor += 1 }
                if cursor > index, Self.functions[(word + String(chars[index..<cursor])).lowercased()] != nil {
                    word += String(chars[index..<cursor])
                    index = cursor
                }
                raw.append(.identifier(word.lowercased()))
                continue
            }

            switch ch {
            case "%": raw.append(.percent)
            case "!": raw.append(.factorial)
            case "+", "*", "/", "^": raw.append(.operator(String(ch)))
            case "-": raw.append(.operator("-"))
            case "(": raw.append(.lparen)
            case ")": raw.append(.rparen)
            case ",", ";": raw.append(.comma)
            default: break // espaces, symboles monétaires, etc.
            }
            index += 1
        }

        // « of » = multiplication ; mots inconnus ignorés ; fonctions et
        // constantes conservées.
        var cleaned: [Token] = []
        for (position, token) in raw.enumerated() {
            guard case let .identifier(name) = token else {
                cleaned.append(token)
                continue
            }
            if name == "of" {
                cleaned.append(.operator("*"))
            } else if Self.functions[name] != nil || Self.constants[name] != nil {
                cleaned.append(token)
            } else if position + 1 < raw.count, raw[position + 1] == .lparen {
                cleaned.append(token) // fonction inconnue → échec au parsing
            }
        }

        // « 50% » → 0.5, « 50% 200 » → 0.5 * 200 ; « (10+5)% » reste un
        // pourcentage postfixe, lu à l'analyse. Ailleurs un « % » est ignoré.
        var final: [Token] = []
        var position = 0
        while position < cleaned.count {
            let token = cleaned[position]
            if case .percent = token {
                var applied = false
                if let last = final.indices.last {
                    if case let .number(value) = final[last] {
                        final[last] = .percentNumber(value / 100)
                        applied = true
                    } else if final[last] == .rparen {
                        final.append(.percent)
                        applied = true
                    }
                }
                if applied, position + 1 < cleaned.count {
                    switch cleaned[position + 1] {
                    case .number, .lparen: final.append(.operator("*"))
                    default: break
                    }
                }
            } else {
                final.append(token)
            }
            position += 1
        }

        return final
    }

    // MARK: - Analyse

    private func parseExpression(_ tokens: [Token], _ pos: inout Int, depth: Int = 0) throws -> Double {
        guard depth <= Self.maxDepth else { throw ParseError.tooDeep }
        var result = try parseTerm(tokens, &pos, depth: depth)
        while pos < tokens.count, case let .operator(op) = tokens[pos], op == "+" || op == "-" {
            pos += 1
            let rhsStart = pos
            let rhs = try parseTerm(tokens, &pos, depth: depth)
            var relative = false
            if pos == rhsStart + 1, case .percentNumber = tokens[rhsStart] { relative = true }
            // « 200 - (10+5)% » : un pourcentage entre parenthèses, seul à droite.
            if !relative, pos - rhsStart >= 4, tokens[rhsStart] == .lparen, tokens[pos - 1] == .percent,
               Self.closingParen(of: rhsStart, in: tokens) == pos - 2 { relative = true }
            let delta = relative ? result * rhs : rhs
            result = op == "+" ? result + delta : result - delta
        }
        return result
    }

    private func parseTerm(_ tokens: [Token], _ pos: inout Int, depth: Int) throws -> Double {
        var result = try parseUnary(tokens, &pos, depth: depth)
        while pos < tokens.count {
            if case let .operator(op) = tokens[pos], op == "*" || op == "/" {
                pos += 1
                let rhs = try parseUnary(tokens, &pos, depth: depth)
                result = op == "*" ? result * rhs : result / rhs
            } else if tokens[pos] == .lparen || isIdentifier(tokens[pos]) {
                // Multiplication implicite : « 2(3+4) », « 3 pi ».
                let rhs = try parsePower(tokens, &pos, depth: depth)
                result *= rhs
            } else {
                break
            }
        }
        return result
    }

    /// Le signe moins porte sur la puissance entière : -2^2 = -(2^2).
    private func parseUnary(_ tokens: [Token], _ pos: inout Int, depth: Int) throws -> Double {
        guard depth <= Self.maxDepth else { throw ParseError.tooDeep }
        if pos < tokens.count, case .operator("-") = tokens[pos] {
            pos += 1
            return -(try parseUnary(tokens, &pos, depth: depth + 1))
        }
        if pos < tokens.count, case .operator("+") = tokens[pos] {
            pos += 1
            return try parseUnary(tokens, &pos, depth: depth + 1)
        }
        return try parsePower(tokens, &pos, depth: depth)
    }

    private func parsePower(_ tokens: [Token], _ pos: inout Int, depth: Int) throws -> Double {
        guard depth <= Self.maxDepth else { throw ParseError.tooDeep }
        let base = try parsePostfix(tokens, &pos, depth: depth)
        if pos < tokens.count, case .operator("^") = tokens[pos] {
            pos += 1
            // L'exposant peut porter un signe (2^-1) ; associatif à droite.
            let exponent = try parseUnary(tokens, &pos, depth: depth + 1)
            return Foundation.pow(base, exponent)
        }
        return base
    }

    private func parsePostfix(_ tokens: [Token], _ pos: inout Int, depth: Int) throws -> Double {
        var value = try parsePrimary(tokens, &pos, depth: depth)
        while pos < tokens.count {
            if tokens[pos] == .factorial {
                pos += 1
                value = try factorial(value)
            } else if tokens[pos] == .percent {
                pos += 1
                value /= 100
            } else {
                break
            }
        }
        return value
    }

    private func parsePrimary(_ tokens: [Token], _ pos: inout Int, depth: Int) throws -> Double {
        guard pos < tokens.count else { throw ParseError.unexpectedEnd }

        switch tokens[pos] {
        case let .number(value):
            pos += 1
            return value

        case let .percentNumber(value):
            pos += 1
            return value

        case .lparen:
            pos += 1
            let result = try parseExpression(tokens, &pos, depth: depth + 1)
            guard pos < tokens.count, tokens[pos] == .rparen else { throw ParseError.missingParen }
            pos += 1
            return result

        case let .identifier(name):
            pos += 1
            if let constant = Self.constants[name] {
                return constant
            }
            guard pos < tokens.count, tokens[pos] == .lparen else { throw ParseError.unknownIdentifier }
            pos += 1
            var arguments: [Double] = []
            if pos < tokens.count, tokens[pos] == .rparen {
                pos += 1
            } else {
                while true {
                    arguments.append(try parseExpression(tokens, &pos, depth: depth + 1))
                    guard pos < tokens.count else { throw ParseError.missingParen }
                    if tokens[pos] == .comma {
                        pos += 1
                        continue
                    }
                    if tokens[pos] == .rparen {
                        pos += 1
                        break
                    }
                    throw ParseError.unexpectedToken
                }
            }
            guard let function = Self.functions[name], let value = function(arguments) else {
                throw ParseError.unknownIdentifier
            }
            return value

        default:
            throw ParseError.unexpectedToken
        }
    }

    private func factorial(_ value: Double) throws -> Double {
        guard value >= 0, value == value.rounded(), value <= 170 else { throw ParseError.unexpectedToken }
        var result = 1.0
        var n = 2.0
        while n <= value {
            result *= n
            n += 1
        }
        return result
    }

    /// Position de la parenthèse fermante qui répond à l'ouvrante de `start`.
    private static func closingParen(of start: Int, in tokens: [Token]) -> Int? {
        var depth = 0
        for position in start..<tokens.count {
            if tokens[position] == .lparen { depth += 1 }
            else if tokens[position] == .rparen {
                depth -= 1
                if depth == 0 { return position }
            }
        }
        return nil
    }

    private func isIdentifier(_ token: Token) -> Bool {
        if case .identifier = token { return true }
        return false
    }

    enum ParseError: Error {
        case unexpectedEnd
        case missingParen
        case unexpectedToken
        case unknownIdentifier
        case tooDeep
    }
}

private extension Character {
    /// Chiffre 0-9 seulement : `isNumber` accepte aussi « ² », « ½ », les chiffres arabes.
    var isASCIIDigit: Bool { self >= "0" && self <= "9" }
}
