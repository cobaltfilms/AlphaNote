import Foundation

/// Unit conversion + currency conversion.
/// Les unités viennent de `UnitCatalog` (même table qu'Android), les nombres
/// s'écrivent par `NumberText` : un même calcul donne le même texte partout.
final class Converter {

    /// Résultat d'une conversion : le texte écrit dans la note, et la valeur
    /// en pleine précision (une variable définie par une conversion garde ses
    /// décimales, pas seulement les quatre affichées).
    struct Conversion {
        let display: String
        let value: Double
        /// Unité du résultat (jeton canonique), nil pour une devise hors table.
        let unit: String?
    }

    enum Attempt {
        case converted(Conversion)
        /// Paire de devises reconnue, taux pas encore chargé.
        case waitingForRate
        /// Paire de devises reconnue, que les fournisseurs ne cotent pas.
        case rateUnavailable
        case none
    }

    // MARK: - Public API

    /// Convert a natural-language conversion expression.
    /// Examples: "12 km to mi", "10\" to cm", "100 USD to EUR", "$10 to JPY"
    func convert(_ expression: String) -> String? {
        if case let .converted(conversion) = attempt(expression) { return conversion.display }
        return nil
    }

    /// `style` : écriture du nombre du résultat (point par défaut, virgule pour une langue à virgule).
    func attempt(_ expression: String, style: NumberStyle = .dot) -> Attempt {
        let cleaned = NumberText.normalizeGrouping(expression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let split = splitConversion(cleaned),
              let parse = parseLeftHandValue(split.left) else {
            return .none
        }
        let toRaw = normalizeToken(split.right)

        if let unit = convertUnit(value: parse.value, from: parse.unit, to: toRaw, style: style) {
            return .converted(unit)
        }
        return convertCurrency(value: parse.value, from: parse.currency, to: toRaw, style: style)
    }

    /// Convertit une valeur entre deux unités de la même famille, nil sinon.
    func convertValue(_ value: Double, from: String, to: String) -> Double? {
        guard let source = UnitCatalog.canonical(from), let target = UnitCatalog.canonical(to) else { return nil }
        return UnitCatalog.convert(value, from: source, to: target)
    }

    // MARK: - Parsing

    private static let separator = try! NSRegularExpression(pattern: "(?i)\\s+(to|in|en)(?=\\s)")
    private static let leadingNumber = try! NSRegularExpression(pattern: "[-+]?\(NumberText.numberPattern)")

    /// Coupe au DERNIER « to / in / en » dont la partie droite est une unité ou
    /// une devise connue : « 10 in to cm » se lit 10 pouces en cm, pas « 10 »
    /// puis « to cm ». Nil si aucune coupure ne mène à une unité. (Le blanc
    /// qui suit le mot n'est pas consommé : « in to » reste lisible.)
    func splitConversion(_ expression: String) -> (left: String, right: String)? {
        let ns = expression as NSString
        let matches = Self.separator.matches(in: expression, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            let left = ns.substring(to: match.range.location).trimmingCharacters(in: .whitespaces)
            let right = ns.substring(from: match.range.location + match.range.length).trimmingCharacters(in: .whitespaces)
            guard !left.isEmpty, !right.isEmpty, isConversionTarget(right) else { continue }
            return (left, right)
        }
        return nil
    }

    private func isConversionTarget(_ right: String) -> Bool {
        let token = normalizeToken(right)
        if UnitCatalog.canonical(token) != nil { return true }
        return !currencyFromSymbol(token).isEmpty || isCurrencyCode(token.uppercased())
    }

    private func isCurrencyCode(_ code: String) -> Bool {
        code.count == 3 && CurrencyRateService.knownCodes.contains(code)
    }

    private func parseLeftHandValue(_ left: String) -> (value: Double, unit: String, currency: String)? {
        let nsLeft = left as NSString
        guard let numberMatch = Self.leadingNumber.firstMatch(in: left, range: NSRange(location: 0, length: nsLeft.length)) else {
            return nil
        }

        let numberText = nsLeft.substring(with: numberMatch.range).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(numberText) else {
            return nil
        }

        let numberRange = numberMatch.range
        let before = nsLeft.substring(with: NSRange(location: 0, length: numberRange.location)).trimmingCharacters(in: .whitespaces)
        let afterStart = numberRange.location + numberRange.length
        let after = nsLeft.substring(with: NSRange(location: afterStart, length: nsLeft.length - afterStart)).trimmingCharacters(in: .whitespaces)

        let symbolCurrency = currencyFromSymbol(before.isEmpty ? after : before)
        let fromCurrency = symbolCurrency.isEmpty ? normalizeCurrency(before.isEmpty ? after : before) : symbolCurrency
        let fromUnitRaw = normalizeToken(after.isEmpty ? before : after)

        return (value, fromUnitRaw, fromCurrency)
    }

    // MARK: - Unit Conversion

    private func convertUnit(value: Double, from: String, to: String, style: NumberStyle) -> Conversion? {
        guard let source = UnitCatalog.canonical(from), let target = UnitCatalog.canonical(to),
              let converted = UnitCatalog.convert(value, from: source, to: target),
              converted.isFinite else {
            return nil
        }
        let label = UnitCatalog.family(of: target) == "temperature" ? UnitCatalog.display(target) : to
        return Conversion(display: "\(NumberText.format(converted, style: style)) \(label)", value: converted, unit: target)
    }

    // MARK: - Currency Conversion

    private let rateService: CurrencyRateService

    init(rateService: CurrencyRateService = .shared) {
        self.rateService = rateService
    }

    /// Conversion de devises sans jamais bloquer : taux lu dans le cache
    /// (`CurrencyRateService`), « en attente » si absent — le service télécharge
    /// alors en arrière-plan et notifie `alphaNoteCurrencyRatesDidUpdate`.
    private func convertCurrency(value: Double, from: String, to: String, style: NumberStyle) -> Attempt {
        let fromCode = from.uppercased()
        let symbolTarget = currencyFromSymbol(to)
        let toCode = symbolTarget.isEmpty ? to.uppercased() : symbolTarget
        guard isCurrencyCode(fromCode), isCurrencyCode(toCode) else { return .none }

        let rate: Double
        if fromCode == toCode {
            rate = 1
        } else if let known = rateService.rate(from: fromCode, to: toCode) {
            rate = known
        } else {
            return rateService.isUnavailable(from: fromCode, to: toCode) ? .rateUnavailable : .waitingForRate
        }
        let result = value * rate
        guard result.isFinite else { return .none }
        return .converted(Conversion(
            display: "\(NumberText.format(result, style: style)) \(toCode)",
            value: result,
            unit: UnitCatalog.canonical(toCode)
        ))
    }

    // MARK: - Helpers

    private func currencyFromSymbol(_ token: String) -> String {
        switch token.trimmingCharacters(in: .whitespaces) {
        case "$": return "USD"
        case "€": return "EUR"
        case "£": return "GBP"
        case "¥", "￥": return "JPY"
        default: return ""
        }
    }

    private func normalizeCurrency(_ token: String) -> String {
        let value = token
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()

        if value.count == 3, value.allSatisfy({ $0.isLetter }) {
            return value
        }

        return ""
    }

    private func normalizeToken(_ token: String) -> String {
        token
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
    }
}
