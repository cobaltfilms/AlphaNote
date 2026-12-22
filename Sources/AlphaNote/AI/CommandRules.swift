import Foundation

/// Ce que fait Entrée dans la barre ⌘K, décidé par le code seul (décision 1
/// du 21 décembre 2026) : des règles déterministes, essayées dans cet ordre,
/// sans aucun modèle. Une demande qu'aucune règle ne reconnaît va dans la
/// note « Boîte de réception » (décision 4) ; les modèles ne font ensuite que
/// suggérer un mode, jamais appliqué sans confirmation.
///
/// Un mot d'appel (« calcule », « combien », « liste », « courses »,
/// « minuteur », « alarme », « rappel »…) garde son pouvoir ; sans lui, seule
/// une phrase qui n'est QUE l'heure ou la durée, le calcul ou les éléments
/// compte : « dîner chez Anne à 20h », « Anne arrive le 24/12 », « Anne,
/// Marc, Léa viennent samedi » vont dans la Boîte de réception.
///
/// Les règles ignorent la note ouverte : la même phrase fait la même chose
/// partout. Mêmes règles qu'Android (ai/CommandRules.kt), mêmes cas :
/// docs/vectors/command-bar-v1.json.
enum CommandRule: String, Equatable, Sendable {
    /// Un lien seul : la recette de la page, en liste (décision 15 : sans JEV).
    case bareLink = "bare-link"
    /// Un rappel daté demandé comme tel (« rappel », « rappelle-moi », « alarme … demain »).
    case reminder
    case timer
    case math
    case list
    /// « passe cette note en code », ou une demande d'écrire du code (refusée).
    case code
    /// « traduis en anglais », « résume cette note », « réécris plus court »,
    /// « corrige les fautes » (décision 11) : la note de la demande est
    /// rédigée par un moteur, montrée dans un aperçu, jamais écrite d'office.
    case writing

    /// Le mode appliqué, comme avant, pour la règle (la rédaction n'en change aucun).
    var mode: NoteMode {
        switch self {
        case .bareLink, .list: return .list
        case .reminder, .timer: return .timer
        case .math: return .math
        case .code: return .code
        case .writing: return .plain
        }
    }

    /// La pastille de la barre pendant la saisie : ce que fera Entrée. Même
    /// texte sur Android (`CommandRule.pillText`).
    static func pillText(for rule: CommandRule?) -> String {
        guard let rule else { return "BOÎTE ?" }
        if rule == .writing { return "RÉDIGER ?" }
        return "\(rule.mode.label) ?"
    }

    /// Nil : aucune règle, la demande va dans la Boîte de réception.
    static func match(_ question: String, now: Date = Date()) -> CommandRule? {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if KeywordIntentRouter.isBareLink(text) { return .bareLink }
        // La phrase entière est une demande de rédaction (« résumé en 3 points »
        // n'est pas un calcul) ; « je dois traduire le contrat » n'en est pas une.
        if WritingRequest.parse(text) != nil { return .writing }
        // Avant les rappels : « dans 45 jours » est une date, « 2 To à 400 Mo/s »
        // une durée. Seule une phrase entière faite de nombres, d'unités et de
        // mots de calcul compte (« Anne arrive le 24/12 » n'en est pas une).
        if QuantityCalculator(today: .current(now)).recognises(text) { return .math }
        if ReminderRequest.parse(text, now: now, requireMarker: true) != nil { return .reminder }
        // Avant les listes et les calculs : « écris une fonction qui trie une
        // liste » n'est pas une liste, c'est du code qu'AlphaNote n'écrit pas.
        if isCodeRequest(text) { return .code }
        let folded = AIStore.folded(text)
        if matches(KeywordIntentRouter.timerMarkers, folded) || matches(strictTimer, folded) { return .timer }
        if matches(KeywordIntentRouter.mathMarkers, folded) || AIStore.looksLikeCurrencyConversion(text)
            || matches(strictConversion, folded) || isStrictArithmetic(text) {
            return .math
        }
        if matches(KeywordIntentRouter.listMarkers, folded) || isItemsOnly(text) { return .list }
        return nil
    }

    /// « à 20h », « 25 min », « 1h30 », « dans 10 minutes » : la phrase entière.
    static let strictTimer = #"^(?:(?:a|vers|pour|at|dans|pendant|in)\s+)?(?:\d{1,2}\s*(?:h|:)\s*\d{0,2}|\d{1,2}\s*(?:am|pm)|midi|minuit|\d+\s*(?:heures?|hours?|h|minutes?|mins?|mn|secondes?|seconds?|secs?)(?:\s*\d{1,2}\s*(?:minutes?|mins?|mn|m|secondes?|seconds?|secs?|s)?)?)\s*$"#
    /// « 12 km to mi » : la phrase entière.
    static let strictConversion = #"^[-+]?\d+(?:[.,]\d+)?\s*[a-z°"'²³$€£¥]+\s+(?:to|in|en)\s+[a-z°"'²³$€£¥]+\s*=?\s*\??$"#

    /// « 3 x 12 », « 24/12 = », « 1920x1080 », « 3 × 12 € », « 1 250,50 € + 300 € » :
    /// rien que des nombres, des opérateurs et des symboles de devise.
    static func isStrictArithmetic(_ question: String) -> Bool {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        return matches(#"^[0-9\s.,()+\-*/^x×÷%=?€$£¥]+$"#, text) && matches(#"\d\s*[€$£¥]?\s*[+\-*/^x×÷]\s*[€$£¥]?\s*[\d(]"#, text)
    }

    /// « tomates, pâtes, huile » : au moins trois éléments courts (trois mots
    /// au plus), sans nom propre après le premier (« Anne, Marc, Léa viennent »).
    static func isItemsOnly(_ question: String) -> Bool {
        let parts = question.components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard parts.count >= 3 else { return false }
        for (index, part) in parts.enumerated() {
            if part.split(whereSeparator: \.isWhitespace).count > 3 { return false }
            if index > 0, part.first?.isUppercase == true { return false }
        }
        return true
    }

    /// « passe cette note en code », « mode code », « écris une fonction
    /// python », « génère un script » : une commande explicite, pas un mot
    /// « code » perdu dans une phrase.
    static func isCodeRequest(_ question: String) -> Bool {
        let text = AIStore.folded(question)
        return matches(#"(?<![\p{L}])(?:en|mode)\s+code(?![\p{L}])"#, text) || matches(writeCode, text)
    }

    private static let writeCode = #"^\s*(?:ecris|ecrire|ecrit|genere|generer|code|coder|programme|programmer|fais|faire|cree|creer|write|generate)(?:[- ]?moi)?\s+(?:une?\s+|du\s+|des\s+|a\s+|an\s+|some\s+)?(?:fonction|function|script|code|programme|program|classe|class|methode|method|requete\s+sql|sql\s+query|regex|expression\s+reguliere)(?![\p{L}])"#

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}
