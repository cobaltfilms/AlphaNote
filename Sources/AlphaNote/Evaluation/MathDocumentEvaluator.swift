import Foundation

/// Évalue une note en mode `math` ligne par ligne : variables (`nom: expr`),
/// résultats inline (`expr =`), unités et devises, pourcentages relatifs.
/// Logique pure, sans AppKit, testable : l'éditeur ne fait que comparer les
/// lignes transformées aux lignes d'origine et remplacer celles qui changent.
/// Même logique, mêmes textes sur Android : cas communs dans
/// docs/vectors/math-notes.json.
struct MathDocumentEvaluator {
    struct LineOutcome: Equatable {
        let index: Int
        let original: String
        let transformed: String
        var changed: Bool { original != transformed }
    }

    private let evaluator = MathEvaluator()
    private let converter: Converter
    /// « Aujourd'hui » (nil : la date du jour, lue une fois par passage) et
    /// l'écriture des nombres (nil : la langue du système) : fixés par les tests.
    private let today: QuantityCalculator.Day?
    private let numberStyle: NumberStyle?

    init(converter: Converter = Converter(), today: QuantityCalculator.Day? = nil, numberStyle: NumberStyle? = nil) {
        self.converter = converter
        self.today = today
        self.numberStyle = numberStyle
    }

    /// Le moteur des grandeurs d'un passage : une date du jour, une écriture des nombres.
    private func quantityCalculator() -> QuantityCalculator {
        QuantityCalculator(today: today ?? .current(), style: numberStyle ?? .system)
    }

    // MARK: - API

    /// Les lignes de la note, coupées comme le fait l'éditeur de texte : à
    /// chaque `\n`, `\r`, U+2028… (« \r\n » compte pour deux coupures, d'où une
    /// ligne vide entre les deux). `MathInlineApplier` repère les lignes dans le
    /// texte avec cette même coupure, jamais avec une autre.
    static func lines(of content: String) -> [String] {
        content.components(separatedBy: .newlines)
    }

    func evaluate(content: String) -> [LineOutcome] {
        let lines = Self.lines(of: content)
        var variables: [String: Double] = [:]
        var variableUnits: [String: String] = [:]
        var percentVariables = Set<String>()
        var ratioVariables = Set<String>()
        // Noms définis par une ligne « nom = valeur » (pas « nom: valeur ») : une ligne
        // « nom = autre valeur » plus bas les redéfinit au lieu de réafficher l'ancienne.
        var equalDefined = Set<String>()
        var outcomes: [LineOutcome] = []
        let quantities = quantityCalculator()

        func evaluate(_ expression: String, forcePercentOutput: Bool = false) -> Result? {
            evaluateExpression(
                expression,
                variables: variables,
                variableUnits: variableUnits,
                percentVariables: percentVariables,
                forcePercentOutput: forcePercentOutput,
                quantities: quantities
            )
        }

        func define(_ name: String, expression: String, result: Result, byEquals: Bool = false) {
            guard let numeric = result.numericValue else { return }
            let key = name.lowercased()
            variables[key] = numeric
            if byEquals { equalDefined.insert(key) } else { equalDefined.remove(key) }
            // Pourcentage seulement s'il est écrit comme tel (« 15% »), pas quand
            // le « % » est déjà appliqué (« 200 - 15% » est un montant).
            if Self.isPercentDefinition(expression, percentVariables: percentVariables) {
                percentVariables.insert(key)
            } else {
                percentVariables.remove(key)
            }
            // Rapport de deux grandeurs de même nature : affiché en %, mais
            // utilisé comme un nombre.
            if shouldTreatAsUnitlessRatio(expression: expression, variableUnits: variableUnits) {
                ratioVariables.insert(key)
            } else {
                ratioVariables.remove(key)
            }
            if let unitHint = result.unitHint {
                variableUnits[key] = unitHint
            } else {
                variableUnits.removeValue(forKey: key)
            }
        }

        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty || trimmed.hasPrefix("//") || (index == 0 && Self.isMathHeader(trimmed)) {
                outcomes.append(LineOutcome(index: index, original: line, transformed: line))
                continue
            }

            if let assignment = Self.parseVariableAssignment(from: line) {
                let result = evaluate(assignment.expression)
                if let result { define(assignment.name, expression: assignment.expression, result: result) }

                // « nom: expr = » affiche aussi le résultat, ou vide un résultat
                // devenu faux (expression inévaluable), comme une ligne « expr = » :
                // seulement si ce qui suit le « = » ressemble à un résultat et que
                // l'expression ressemble à un calcul. « rdv: lundi = 14h » reste tel quel.
                if assignment.showsResult {
                    let equalIndex = line.firstIndex(of: "=")!
                    let prefix = String(line[..<equalIndex]).trimmingCharacters(in: .whitespaces)
                    let tail = String(line[line.index(after: equalIndex)...])
                    let transformed: String
                    if let result {
                        transformed = Self.sameResult(tail, result.display) ? line : "\(prefix) = \(result.display)"
                    } else if Self.looksLikeResult(tail, lhs: assignment.expression),
                              looksComputable(assignment.expression, variables: variables, variableUnits: variableUnits) {
                        transformed = "\(prefix) ="
                    } else {
                        transformed = line
                    }
                    outcomes.append(LineOutcome(index: index, original: line, transformed: transformed))
                } else {
                    outcomes.append(LineOutcome(index: index, original: line, transformed: line))
                }
                continue
            }

            if let equalIndex = line.firstIndex(of: "=") {
                let lhs = String(line[..<equalIndex]).trimmingCharacters(in: .whitespaces)
                guard !lhs.isEmpty else {
                    outcomes.append(LineOutcome(index: index, original: line, transformed: line))
                    continue
                }
                let tail = String(line[line.index(after: equalIndex)...])

                let key = lhs.lowercased()
                let tailValue = Self.isVariableName(lhs) ? evaluate(tail) : nil
                let tailDefinition = tailValue?.numericValue != nil ? tailValue : nil
                let current = evaluate(lhs, forcePercentOutput: percentVariables.contains(key) || ratioVariables.contains(key))
                // « x = 7 » après « x = 5 » (ou « pi = 3 ») : une nouvelle définition, le nombre
                // tapé reste. Sauf si ce qui suit le « = » est justement ce que la note écrirait
                // (« tiers = 0.3333 » après « tiers = 1/3 ») : c'est un résultat, pas une valeur
                // arrondie à reprendre pour la suite.
                let redefinable = equalDefined.contains(key) || (variables[key] == nil && MathEvaluator.isConstant(key))
                if let tailDefinition, redefinable, !Self.sameResult(tail, current?.display) {
                    define(lhs, expression: tail, result: tailDefinition, byEquals: true)
                    outcomes.append(LineOutcome(index: index, original: line, transformed: line))
                } else if let current {
                    // Le résultat déjà écrit dans l'autre écriture (« 148.5 Go » reçu
                    // d'un appareil en anglais) reste tel quel : pas de va-et-vient.
                    let transformed = Self.sameResult(tail, current.display) ? line : "\(lhs) = \(current.display)"
                    outcomes.append(LineOutcome(index: index, original: line, transformed: transformed))
                } else if let tailDefinition {
                    // « x = 5 », « Réunion = 14h » : une définition, pas un résultat périmé.
                    define(lhs, expression: tail, result: tailDefinition, byEquals: true)
                    outcomes.append(LineOutcome(index: index, original: line, transformed: line))
                } else if Self.looksLikeResult(tail, lhs: lhs) {
                    // Expression devenue inévaluable : on vide le résultat qu'elle avait.
                    outcomes.append(LineOutcome(index: index, original: line, transformed: "\(lhs) ="))
                } else {
                    // Texte écrit à la main après « = » : jamais effacé.
                    outcomes.append(LineOutcome(index: index, original: line, transformed: line))
                }
                continue
            }

            outcomes.append(LineOutcome(index: index, original: line, transformed: line))
        }

        return outcomes
    }

    func transformed(content: String) -> String {
        evaluate(content: content).map(\.transformed).joined(separator: "\n")
    }

    /// Noms de variables définis dans la note (pour la coloration).
    func variableNames(in content: String) -> Set<String> {
        var names = Set<String>()
        for (index, line) in Self.lines(of: content).enumerated() {
            if index == 0, Self.isMathHeader(line.trimmingCharacters(in: .whitespaces)) { continue }
            if let assignment = Self.parseVariableAssignment(from: line) {
                names.insert(assignment.name)
            }
        }
        return names
    }

    static func isMathHeader(_ line: String) -> Bool {
        let lowercased = line.lowercased()
        return lowercased == "math" || lowercased.hasPrefix("math:")
    }

    static func isModeKeyword(_ name: String) -> Bool {
        Note.knownKeywords.contains(name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// Un nom de variable est un mot (lettres, chiffres décimaux, espaces, _), pas une
    /// expression : « côté² » est le carré de « côté », jamais un nom.
    static func isVariableName(_ name: String) -> Bool {
        !name.isEmpty && !isModeKeyword(name)
            && name.range(of: #"^[\p{L}_][\p{L}\p{Nd}_ ]*$"#, options: .regularExpression) != nil
    }

    /// Vrai si le texte après « = » ressemble à un résultat écrit par la note
    /// (nombre avec unité, devise ou %, « … », « ⚠︎ … »), donc à vider quand
    /// l'expression ne s'évalue plus ; faux pour du texte tapé à la main.
    /// `lhs` : la partie avant « = ». Les écritures propres aux grandeurs
    /// (« 1 h 30 min », « 12:30:00:00 », « jeudi 4 février 2027 », « Mo/s »)
    /// ne comptent que si elle a un chiffre, un opérateur ou un mot de calcul :
    /// « Livraison = jeudi 4 février 2027 », « Pause = 12:30:00:00 » sont du texte.
    static func looksLikeResult(_ tail: String, lhs: String? = nil) -> Bool {
        let text = NumberText.normalizeGrouping(tail.trimmingCharacters(in: .whitespacesAndNewlines))
        if text.isEmpty { return false }
        if text == "…" || text.hasPrefix("⚠︎") { return true }
        if text.range(
            of: #"^[-+]?[0-9]+(?:[.,][0-9]+)?(?:[eE][-+]?[0-9]+)?\s*(?:%|[€$£¥]|[A-Za-z°²³µμ"']{1,12})?$"#,
            options: .regularExpression
        ) != nil {
            return true
        }
        if let lhs, !lhsComputes(lhs) { return false }
        // « 1 h 23 min 20 s », « 01:32:15:00 », « 27,5 Mo/s », « jeudi 4 février 2027 » (QuantityCalculator).
        return text.range(of: #"^-?[0-9]+(?:[.,][0-9]+)? (?:j|h|min|s)(?: [0-9]+(?:[.,][0-9]+)? (?:h|min|s))+$"#, options: .regularExpression) != nil
            || text.range(of: #"^-?[0-9]{2,}:[0-9]{2}:[0-9]{2}:[0-9]{2}$"#, options: .regularExpression) != nil
            || text.range(of: #"^(?:lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche) [0-9]{1,2}(?:er)? \p{L}+ [0-9]{4}$"#, options: .regularExpression) != nil
            || text.range(of: #"^[-+]?[0-9]+(?:[.,][0-9]+)?\s*[A-Za-z]{1,6}/s$"#, options: .regularExpression) != nil
    }

    /// Un chiffre, un opérateur ou un mot des calculs de grandeurs.
    private static func lhsComputes(_ lhs: String) -> Bool {
        if lhs.contains(where: { ($0 >= "0" && $0 <= "9") || "+-*/×÷()".contains($0) }) { return true }
        return QuantityCalculator.fold(lhs).range(
            of: #"(?<![a-z])(?:en|in|to|a|fps|ips|timecode|tc|jusqu|dans|entre|between|until|ago|il y a)(?![a-z])"#,
            options: .regularExpression
        ) != nil
    }

    /// Vrai si le texte après « = » est déjà ce résultat, dans l'une ou l'autre
    /// écriture des nombres (« 148.5 Go » et « 148,5 Go », « 132840 images » et
    /// « 132 840 images ») : la ligne n'est pas réécrite. Sans cette règle, deux
    /// appareils de langues différentes se renverraient la note sans fin.
    static func sameResult(_ tail: String, _ display: String?) -> Bool {
        guard let display else { return false }
        let written = tail.trimmingCharacters(in: .whitespacesAndNewlines)
        if written == display { return true }
        return canonicalNumbers(written) == canonicalNumbers(display)
    }

    /// Les nombres d'un texte en écriture à point, sans séparateur de milliers.
    static func canonicalNumbers(_ text: String) -> String {
        NumberText.normalizeGrouping(text)
            .replacingOccurrences(of: #"(?<=[0-9]),(?=[0-9])"#, with: ".", options: .regularExpression)
    }

    /// Vrai si le texte a la forme d'un calcul : un opérateur, et un chiffre ou le nom
    /// d'une variable connue. « a * 2 » ou « prix + b » (prix défini) en ont la forme ;
    /// « lundi », « lundi-mardi » ou « rien » sont des mots, pas un calcul à vider.
    private func looksComputable(_ expression: String, variables: [String: Double], variableUnits: [String: String]) -> Bool {
        guard expression.contains(where: { "+-*/^%×÷!()".contains($0) }) else { return false }
        if expression.contains(where: { $0 >= "0" && $0 <= "9" }) { return true }
        guard let substituted = substituteVariables(in: expression, variables: variables, variableUnits: variableUnits) else { return true }
        return substituted != expression
    }

    /// « 15% » seul, ou le nom d'un pourcentage déjà défini.
    static func isPercentDefinition(_ expression: String, percentVariables: Set<String>) -> Bool {
        let text = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.range(of: #"^[-+]?[0-9]+(?:[.,][0-9]+)?\s*%$"#, options: .regularExpression) != nil { return true }
        return percentVariables.contains(text.lowercased())
    }

    struct Assignment {
        let name: String
        let expression: String
        /// Vrai pour « nom: expr = » (le résultat est affiché après le `=`).
        let showsResult: Bool
    }

    static func parseVariableAssignment(from line: String) -> Assignment? {
        guard let colonIndex = line.firstIndex(of: ":") else { return nil }

        let name = String(line[..<colonIndex]).trimmingCharacters(in: .whitespaces)
        guard isVariableName(name) else { return nil }
        // « durée entre 01:00:00:00 et … » : le deux-points est celui d'un timecode ou d'une heure.
        if name.last?.isNumber == true,
           line[line.index(after: colonIndex)...].range(of: #"^[0-9]{2}:[0-9]{2}"#, options: .regularExpression) != nil {
            return nil
        }

        var expression = String(line[line.index(after: colonIndex)...]).trimmingCharacters(in: .whitespaces)
        var showsResult = false
        if let equalIndex = expression.firstIndex(of: "=") {
            expression = String(expression[..<equalIndex]).trimmingCharacters(in: .whitespaces)
            showsResult = true
        }
        guard !expression.isEmpty else { return nil }

        return Assignment(name: name, expression: expression, showsResult: showsResult)
    }

    // MARK: - Évaluation d'une expression

    struct Result {
        let display: String
        let numericValue: Double?
        let unitHint: String?
        var isError = false
    }

    func evaluateExpression(
        _ expression: String,
        variables: [String: Double] = [:],
        variableUnits: [String: String] = [:],
        percentVariables: Set<String> = [],
        forcePercentOutput: Bool = false,
        quantities given: QuantityCalculator? = nil
    ) -> Result? {
        let quantities = given ?? quantityCalculator()
        let style = quantities.style
        let grouped = NumberText.normalizeGrouping(expression)
        let expanded = expandRelativePercentVariables(in: grouped, percentVariables: percentVariables)
        // « tva », « ht », « ttc » sont les mots d'une phrase de TVA, jamais des
        // variables : « ht: 50 » ne change pas « 100 HT en TTC ».
        // « tva: 6% » puis « TVA sur 250 » garde la variable (un taux, comme « tva of 200 »).
        var usable = variables
        if !Self.vatWords.isDisjoint(with: variables.keys), let kind = QuantityCalculator.vatPhrase(expanded) {
            for word in Self.vatWords where kind == .convert || !["tva", "vat"].contains(word) {
                usable.removeValue(forKey: word)
            }
        }
        // nil : une variable à unité élevée à une puissance sans unité correspondante (« km » au cube).
        guard let substituted = substituteVariables(in: expanded, variables: usable, variableUnits: variableUnits) else { return nil }
        // « 50 dm² » : un mot à exposant collé à un nombre est une unité, pas un mot
        // à ignorer ; inconnue, elle tomberait en silence (« 2 m² + 50 dm² = 52 m² »).
        if hasUnknownPoweredUnit(in: substituted) { return nil }

        // TVA, dates, tailles, débits, images et timecode : un moteur à dimensions
        // (QuantityCalculator). Il ne prend que les lignes qu'il reconnaît en entier.
        if let result = quantities.evaluate(substituted) {
            return forcePercentOutput && !result.isError && result.unitHint == nil
                ? Result(display: "\(NumberText.format((result.numericValue ?? 0) * 100, style: style))%", numericValue: result.numericValue, unitHint: nil)
                : result
        }

        // Les variables ont leur unité dans le texte (« 5 km ») : conversion,
        // somme de longueurs de natures différentes… tout passe par le même chemin.
        switch converter.attempt(substituted, style: style) {
        case let .converted(conversion):
            return Result(display: conversion.display, numericValue: conversion.value, unitHint: conversion.unit)
        case .waitingForRate:
            // Taux pas encore chargé : on affiche une attente plutôt qu'un résultat faux.
            return Result(display: "…", numericValue: nil, unitHint: nil)
        case .rateUnavailable:
            return Result(display: "⚠︎ taux indisponible", numericValue: nil, unitHint: nil, isError: true)
        case .none:
            break
        }

        // « 10 km + 5 km to mi » : le calcul d'abord, puis la conversion du total.
        if let split = converter.splitConversion(substituted.trimmingCharacters(in: .whitespacesAndNewlines)),
           let left = evaluateArithmetic(split.left, original: grouped, variableUnits: variableUnits, percentVariables: percentVariables,
                                         forcePercentOutput: false, style: style) {
            if left.isError { return left }
            if let value = left.numericValue, let unit = left.unitHint {
                let literal = "\(NumberText.plain(value)) \(UnitCatalog.display(unit)) to \(split.right)"
                switch converter.attempt(literal, style: style) {
                case let .converted(conversion):
                    return Result(display: conversion.display, numericValue: conversion.value, unitHint: conversion.unit)
                case .waitingForRate:
                    return Result(display: "…", numericValue: nil, unitHint: nil)
                case .rateUnavailable:
                    return Result(display: "⚠︎ taux indisponible", numericValue: nil, unitHint: nil, isError: true)
                case .none:
                    return Result(display: "⚠︎ unités incompatibles", numericValue: nil, unitHint: nil, isError: true)
                }
            }
            // Rien à convertir : pas d'unité au départ (« 5 to cm », « x to cm » avec x
            // sans unité, « 5 pommes to cm ») ou une unité inconnue (« 5 dm to cm »).
            // Pas de résultat, plutôt que le nombre recopié comme s'il était converti.
            if left.numericValue != nil, left.unitHint == nil { return nil }
        }

        return evaluateArithmetic(
            substituted, original: grouped, variableUnits: variableUnits,
            percentVariables: percentVariables, forcePercentOutput: forcePercentOutput, style: style
        )
    }

    private static let vatWords: Set<String> = ["tva", "ht", "ttc", "htva", "tvac", "tvai", "vat"]

    /// Le calcul lui-même : unités et devises ramenées à une seule, puis évaluation.
    private func evaluateArithmetic(
        _ substituted: String,
        original: String,
        variableUnits: [String: String],
        percentVariables: Set<String>,
        forcePercentOutput: Bool,
        style: NumberStyle
    ) -> Result? {
        let hints = detectExplicitUnitHints(in: substituted)
        // L'unité écrite dans la ligne l'emporte sur celle d'une variable ;
        // sinon la première qui apparaît (jamais l'ordre d'un dictionnaire).
        let typed = detectExplicitUnitHints(in: original)
        let preferred = typed.first(where: { hints.contains($0) }) ?? hints.first

        var target: String?
        if hints.isEmpty {
            target = nil
        } else if Self.areCompatible(hints) {
            target = preferred
        } else {
            // Nature différente : refusé entre termes d'une somme (« 3 km + 2 l »),
            // permis dans un produit ou un quotient (« 8 h * 25 € », « 100 km / 2 h »).
            var kinds = Set<String>()
            for term in splitTopLevelAddSub(substituted).terms {
                let termHints = detectExplicitUnitHints(in: term)
                if let first = termHints.first, Self.areCompatible(termHints) { kinds.insert(Self.kind(of: first)) }
            }
            if kinds.count > 1 {
                return Result(display: "⚠︎ unités incompatibles", numericValue: nil, unitHint: nil, isError: true)
            }
            // Une seule devise dans le produit : le résultat est dans cette devise.
            let currencies = hints.filter { UnitCatalog.family(of: $0) == "currency" }
            let codes = Set(currencies.map(UnitCatalog.currencyCode(for:)))
            target = codes.count == 1 ? currencies.first : nil
        }

        var label = target
        if shouldTreatAsUnitlessRatio(expression: original, variableUnits: variableUnits) { label = nil }

        let normalized = normalizeUnitLiterals(in: substituted, targetUnit: target)
        guard let value = evaluator.evaluate(sanitize(normalized)) else { return nil }

        let display = forcePercentOutput ? "\(NumberText.format(value * 100, style: style))%" : formatWithUnit(value, unitHint: label, style: style)
        return Result(display: display, numericValue: value, unitHint: label)
    }

    /// Mêmes unités : une seule famille connue (et une seule devise).
    private static func areCompatible(_ hints: [String]) -> Bool {
        let families = Set(hints.map { UnitCatalog.family(of: $0) })
        guard families.count == 1, let family = families.first, family != "unknown" else { return false }
        if family == "currency" { return Set(hints.map(UnitCatalog.currencyCode(for:))).count == 1 }
        return true
    }

    private static func kind(of hint: String) -> String {
        let family = UnitCatalog.family(of: hint)
        return family == "currency" ? "currency:\(UnitCatalog.currencyCode(for: hint))" : family
    }

    // MARK: - Variables

    /// Remplace chaque variable par sa valeur, d'un seul passage (une valeur
    /// substituée n'est jamais relue comme un nom), plus long nom d'abord :
    /// « prix ht » avant « prix ». Un nombre décimal, jamais « 1.2E7 » ; avec
    /// son unité s'il en a une (« 5 km »), entre parenthèses s'il est négatif.
    /// Une variable à unité élevée au carré ou au cube (« côté² », « d^3 ») est
    /// calculée ici : « 4 m » puis « ² » donnerait 4 m², pas 16 m². nil quand la
    /// puissance n'a pas d'unité (« km » au cube, une devise, une autre puissance).
    private func substituteVariables(in expression: String, variables: [String: Double], variableUnits: [String: String]) -> String? {
        guard !variables.isEmpty else { return expression }
        let names = variables.keys.sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
        let chars = Array(expression)
        var output = ""
        var index = 0

        // Chiffres décimaux seulement : « a² » est le carré de « a » (² est un nombre, pas un chiffre).
        func isWordCharacter(_ ch: Character) -> Bool {
            ch.isLetter || ch == "_" || ch.unicodeScalars.allSatisfy { $0.properties.generalCategory == .decimalNumber }
        }

        while index < chars.count {
            var replaced = false
            if index == 0 || !isWordCharacter(chars[index - 1]) {
                for name in names {
                    let length = name.count
                    guard index + length <= chars.count,
                          String(chars[index..<index + length]).lowercased() == name,
                          index + length == chars.count || !isWordCharacter(chars[index + length]),
                          let value = variables[name] else { continue }
                    // « m: 5 » puis « 3 m to cm » : après un nombre, « m » est l'unité ;
                    // « c: 5 » puis « 30 °C » : après le degré aussi.
                    if UnitCatalog.canonical(name) != nil, Self.followsNumber(chars, before: index) { continue }
                    if let unit = variableUnits[name], !unit.isEmpty,
                       let power = Self.powerSuffix(chars, from: index + length) {
                        guard let exponent = power.exponent, let powered = UnitCatalog.power(of: unit, exponent) else { return nil }
                        let raised = exponent == 2 ? value * value : value * value * value
                        output += Self.literal(raised, unit: powered)
                        index = power.end
                    } else {
                        output += Self.literal(value, unit: variableUnits[name])
                        index += length
                    }
                    replaced = true
                    break
                }
            }
            if !replaced {
                output.append(chars[index])
                index += 1
            }
        }
        return output
    }

    /// Une puissance écrite juste après un nom : « ² », « ³ », « ^2 », « ^ 3 ».
    /// `exponent` est nil quand ce n'est ni 2 ni 3 (« ^4 », « ^(2) », « ^-1 »).
    private static func powerSuffix(_ chars: [Character], from start: Int) -> (exponent: Int?, end: Int)? {
        guard let power = singlePowerSuffix(chars, from: start) else { return nil }
        // Une deuxième puissance de suite (« d²² », « d^2^2 ») n'a pas d'unité non plus.
        if power.exponent != nil, singlePowerSuffix(chars, from: power.end) != nil { return (nil, power.end) }
        return power
    }

    private static func singlePowerSuffix(_ chars: [Character], from start: Int) -> (exponent: Int?, end: Int)? {
        guard start < chars.count else { return nil }
        if chars[start] == "²" { return (2, start + 1) }
        if chars[start] == "³" { return (3, start + 1) }
        var cursor = start
        while cursor < chars.count, chars[cursor].isWhitespace { cursor += 1 }
        guard cursor < chars.count, chars[cursor] == "^" else { return nil }
        cursor += 1
        while cursor < chars.count, chars[cursor].isWhitespace { cursor += 1 }
        let digitsStart = cursor
        while cursor < chars.count, chars[cursor] >= "0", chars[cursor] <= "9" { cursor += 1 }
        let digits = String(chars[digitsStart..<cursor])
        // « ^2,5 » ou « ^2.5 » : une autre puissance, pas le carré.
        let decimal = cursor + 1 < chars.count && (chars[cursor] == "." || chars[cursor] == ",") && chars[cursor + 1] >= "0" && chars[cursor + 1] <= "9"
        guard (digits == "2" || digits == "3"), !decimal else { return (nil, cursor) }
        return (digits == "2" ? 2 : 3, cursor)
    }

    private static func followsNumber(_ chars: [Character], before index: Int) -> Bool {
        var cursor = index - 1
        while cursor >= 0, chars[cursor].isWhitespace { cursor -= 1 }
        return cursor >= 0 && (chars[cursor] >= "0" && chars[cursor] <= "9" || chars[cursor] == "°")
    }

    private static func literal(_ value: Double, unit: String?) -> String {
        let number = NumberText.plain(value)
        guard let unit, !unit.isEmpty else {
            return value < 0 ? "(\(number))" : number
        }
        let text = ["€", "$", "£", "¥"].contains(unit) ? "\(number)\(unit)" : "\(number) \(UnitCatalog.display(unit))"
        return value < 0 ? "(\(text))" : text
    }

    private func expandRelativePercentVariables(in expression: String, percentVariables: Set<String>) -> String {
        guard !percentVariables.isEmpty else { return expression }
        let parts = splitTopLevelAddSub(expression)
        guard !parts.operators.isEmpty else { return expression }

        var result = parts.terms[0]
        for (index, op) in parts.operators.enumerated() {
            let rhs = parts.terms[index + 1]
            if isPercentVariableTerm(rhs, percentVariables: percentVariables) {
                result = "(\(result) \(op) (\(result) * \(rhs)))"
            } else {
                result = "(\(result) \(op) \(rhs))"
            }
        }
        return result
    }

    private func splitTopLevelAddSub(_ expression: String) -> (terms: [String], operators: [String]) {
        var terms: [String] = []
        var operators: [String] = []
        var depth = 0
        var current = ""
        var previousNonSpace: Character?
        let chars = Array(expression)

        for (index, char) in chars.enumerated() {
            if char == "(" { depth += 1; current.append(char); previousNonSpace = char; continue }
            if char == ")" { depth = max(0, depth - 1); current.append(char); previousNonSpace = char; continue }

            if depth == 0, char == "+" || char == "-" {
                let isUnary = previousNonSpace == nil || "(+-*/^".contains(previousNonSpace!)
                if !isUnary, !Self.isExponentSign(chars, at: index) {
                    terms.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                    operators.append(String(char))
                    current = ""
                    previousNonSpace = nil
                    continue
                }
            }
            current.append(char)
            if !char.isWhitespace { previousNonSpace = char }
        }
        terms.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
        return (terms, operators)
    }

    /// Le signe d'un exposant (« 1e-5 », « 2.5E+3 ») : collé à un « e » qui suit
    /// un chiffre, et suivi d'un chiffre. Il fait partie du nombre.
    private static func isExponentSign(_ chars: [Character], at index: Int) -> Bool {
        func isDigit(_ position: Int) -> Bool {
            position >= 0 && position < chars.count && chars[position] >= "0" && chars[position] <= "9"
        }
        return index >= 2 && (chars[index - 1] == "e" || chars[index - 1] == "E") && isDigit(index - 2) && isDigit(index + 1)
    }

    private func isPercentVariableTerm(_ term: String, percentVariables: Set<String>) -> Bool {
        var candidate = term.trimmingCharacters(in: .whitespacesAndNewlines)
        while candidate.hasPrefix("("), candidate.hasSuffix(")"), candidate.count >= 2 {
            candidate.removeFirst(); candidate.removeLast()
            candidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Un nom peut contenir des espaces (« taux tva »).
        guard candidate.range(of: #"^[\p{L}_][\p{L}\p{N}_ ]*$"#, options: .regularExpression) != nil else { return false }
        return percentVariables.contains(candidate.lowercased())
    }

    private func sanitize(_ expression: String) -> String {
        expression
            .replacingOccurrences(of: "€", with: "")
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: "£", with: "")
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Unités

    /// Un nombre suivi de son unité : « 12,5 km », « 100€ », « 20 °C ».
    private static let unitLiteral = try! NSRegularExpression(
        pattern: "([-+]?\(NumberText.numberPattern))\\s*(€|\\$|£|¥|￥|[A-Za-z°²³µμ]+)"
    )

    /// Un nombre suivi d'un mot à exposant (« 50 dm² ») que le catalogue ne connaît
    /// pas. « 3² » (pas de lettre) et les unités connues (« 5 m² ») ne comptent pas.
    private func hasUnknownPoweredUnit(in expression: String) -> Bool {
        for match in Self.unitLiteral.matches(in: expression, range: NSRange(expression.startIndex..., in: expression)) {
            guard let range = Range(match.range(at: 2), in: expression) else { continue }
            let token = expression[range]
            if token.contains(where: { $0 == "²" || $0 == "³" }), token.contains(where: \.isLetter),
               UnitCatalog.canonical(String(token)) == nil {
                return true
            }
        }
        return false
    }

    private func detectExplicitUnitHints(in expression: String) -> [String] {
        var hints: [String] = []
        for match in Self.unitLiteral.matches(in: expression, range: NSRange(expression.startIndex..., in: expression)) {
            guard let range = Range(match.range(at: 2), in: expression) else { continue }
            if let canonical = UnitCatalog.canonical(String(expression[range])), !hints.contains(canonical) {
                hints.append(canonical)
            }
        }
        return hints
    }

    private func variableRegex(_ name: String) -> NSRegularExpression? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let escaped = NSRegularExpression.escapedPattern(for: trimmed)
        return try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{Nd}_])\(escaped)(?![\\p{L}\\p{Nd}_])", options: [.caseInsensitive])
    }

    private func shouldTreatAsUnitlessRatio(expression: String, variableUnits: [String: String]) -> Bool {
        guard expression.contains("/") else { return false }
        var matched: [String] = []
        for name in variableUnits.keys.sorted() {
            guard let unit = variableUnits[name],
                  let regex = variableRegex(name),
                  UnitCatalog.family(of: unit) != "unknown" else { continue }
            let count = regex.numberOfMatches(in: expression, range: NSRange(expression.startIndex..., in: expression))
            matched.append(contentsOf: Array(repeating: unit, count: count))
        }
        guard matched.count >= 2 else { return false }
        return Set(matched.map { UnitCatalog.family(of: $0) }).count == 1
    }

    /// Réécrit chaque « nombre unité » dans l'unité cible, en pleine précision
    /// (jamais arrondi à 4 décimales avant le calcul). Un « + » collé au nombre
    /// (« 100€+50€ ») est l'opérateur : il reste.
    private func normalizeUnitLiterals(in expression: String, targetUnit: String?) -> String {
        guard let target = targetUnit, UnitCatalog.family(of: target) != "unknown" else { return expression }
        let targetFamily = UnitCatalog.family(of: target)

        var result = expression
        for match in Self.unitLiteral.matches(in: expression, range: NSRange(expression.startIndex..., in: expression)).reversed() {
            guard let valueRange = Range(match.range(at: 1), in: expression),
                  let unitRange = Range(match.range(at: 2), in: expression),
                  let fullRange = Range(match.range, in: result),
                  let value = Double(expression[valueRange].replacingOccurrences(of: ",", with: ".")),
                  let source = UnitCatalog.canonical(String(expression[unitRange])),
                  UnitCatalog.family(of: source) == targetFamily else {
                continue
            }

            let converted: Double
            if targetFamily == "currency" {
                guard UnitCatalog.currencyCode(for: source) == UnitCatalog.currencyCode(for: target) else { continue }
                converted = value
            } else {
                guard let other = UnitCatalog.convert(value, from: source, to: target) else { continue }
                converted = other
            }
            let sign = expression[valueRange].hasPrefix("+") ? "+" : ""
            result.replaceSubrange(fullRange, with: sign + NumberText.plain(converted))
        }
        return result
    }

    // MARK: - Format

    private func formatWithUnit(_ value: Double, unitHint: String?, style: NumberStyle) -> String {
        let number = NumberText.format(value, style: style)
        guard let unitHint, !unitHint.isEmpty else { return number }
        if ["€", "$", "£", "¥"].contains(unitHint) { return "\(number)\(unitHint)" }
        return "\(number) \(UnitCatalog.display(unitHint))"
    }

    /// L'écriture à point (les cas de docs/vectors/math-notes.json « format »).
    static func format(_ value: Double) -> String {
        NumberText.format(value)
    }
}
