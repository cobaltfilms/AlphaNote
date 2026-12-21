import Foundation

/// Seule exception au contrat JEV (décision de Paul, 2026-10-24) : en mode
/// math, le modèle du serveur peut RÉDIGER une formule à partir d'une demande
/// en mots (« aire d'un cercle de rayon 3 »). Garde-fous :
/// - la formule n'est gardée que si l'évaluateur local la calcule, et chaque
///   mot doit être une fonction connue, `pi` ou une variable définie juste
///   au-dessus (l'évaluateur ignorerait sinon les mots inconnus en silence) ;
/// - aucune donnée inventée : chaque nombre vient de la demande ou d'une
///   conversion universelle (une mensualité devinée donnait un résultat faux
///   mais bien calculé) ; s'il manque une donnée, le modèle le dit ;
/// - elle est écrite sous un commentaire qui dit qu'elle vient de l'IA ;
/// - un échec est franc : rien n'est écrit et l'écran dit pourquoi.
struct FormulaDraftFeature {

    struct Draft: Equatable, Sendable {
        /// Lignes de la note math : `nom: expr` pour les intermédiaires, la
        /// dernière (`expr =` ou `nom: expr =`) affiche le résultat.
        let lines: [String]
        let model: String?
    }

    static let systemPrompt = """
    Tu traduis une demande en formule pour la note math d'AlphaNote.
    Réponds uniquement en JSON : {"lignes": ["...", "..."]}.
    Règles :
    - Chaque ligne intermédiaire définit une variable : "nom: expression". Noms en minuscules sans accent, lettres, chiffres et _ uniquement.
    - La dernière ligne donne le résultat : "nom: expression =" (sans le résultat).
    - Convertis vers l'unité demandée (m³ → litres : × 1000 ; minutes → heures : / 60).
    - Opérateurs : + - * / ^ ( ). Décimales avec un point. Pourcentages en décimal (3 % → 0.03).
    - Fonctions : sqrt abs round floor ceil ln log log2 exp sin cos tan min max ; constante pi. Angles en radians.
    - Aucun autre mot, aucune unité, aucun commentaire.
    - N'invente jamais une donnée. Chaque nombre vient de la demande, ou d'une conversion ou constante universelle (60 minutes par heure, 1000 litres par m³, g = 9.81). Un montant, un taux, une durée, une distance ou une vitesse absents de la demande ne se devinent pas.
    - S'il manque une donnée pour calculer, ne rends aucune formule : réponds {"manque": "la donnée qui manque"}.
    - Ne réclame que l'indispensable : sans taux d'intérêt, de taxe ou de remise dans la demande, calcule sans.
    Exemple : "mensualité d'un prêt de 200000 à 3 % sur 20 ans" →
    {"lignes": ["taux: 0.03 / 12", "mois: 20 * 12", "mensualite: 200000 * taux / (1 - (1 + taux)^(-mois)) ="]}
    Exemple : "combien de mois pour rembourser 8000 à raison de 250 par mois" →
    {"lignes": ["mois: 8000 / 250 ="]}
    Exemple : "combien de temps pour rembourser 8000 euros" →
    {"manque": "le montant remboursé chaque mois"}
    """

    /// Le modèle réfléchit avant de répondre (Qwen3 « thinking ») : 7 à 20 s
    /// au lieu d'une, mais sans réflexion il se trompait sur des formules
    /// simples (secondes par semaine, m³ → litres). D'où un délai propre.
    static let minimumDelaiMs = 60_000

    static let maxLines = 8

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: AISettingsKeys.formulaDraftEnabled) as? Bool ?? true
    }

    /// Qui rédige en premier quand l'appareil et un serveur JEV le peuvent
    /// tous les deux : choix de l'utilisateur (Réglages › IA). Par défaut
    /// l'appareil, hors ligne ; le serveur ne reçoit alors la demande qu'en
    /// secours. Rien n'est envoyé au serveur d'abord sans qu'on l'ait choisi.
    enum Engine: String, CaseIterable, Sendable {
        case device = "appareil"
        case server = "serveur"
    }

    static var preferredEngine: Engine {
        UserDefaults.standard.string(forKey: AISettingsKeys.formulaEngine).flatMap(Engine.init(rawValue:)) ?? .device
    }

    /// Rédacteur sur l'appareil (Apple Intelligence) ; remplaçable dans les
    /// tests, qui ne doivent jamais dépendre du modèle réel.
    struct OnDeviceDrafter: Sendable {
        let name: String
        let isAvailable: @Sendable () -> Bool
        let draft: @Sendable (String) async -> JEVOutcome<[String]>

        static let appleIntelligence = OnDeviceDrafter(
            name: AppleFormulaDrafter.modelName,
            isAvailable: { AppleFormulaDrafter.isAvailable },
            draft: { await AppleFormulaDrafter.draft(question: $0) }
        )
        static let unavailable = OnDeviceDrafter(name: "", isAvailable: { false }, draft: { _ in .erreur("") })
    }

    var onDevice: OnDeviceDrafter = .appleIntelligence

    /// Une source capable de rédiger : Apple Intelligence sur l'appareil, ou
    /// un serveur JEV configuré (et activé).
    var hasDrafter: Bool {
        onDevice.isAvailable() || (AIFeatureGate.isEnabled && JEVClient.config() != nil)
    }

    /// Même question, avec la configuration déjà lue pour la demande (nil :
    /// pas de serveur) : pas de nouvelle lecture du trousseau.
    func hasDrafter(server: JEVConfig?) -> Bool {
        onDevice.isAvailable() || server != nil
    }

    /// Réglages lus une fois : serveur (s'il est activé et configuré) et
    /// moteur préféré.
    func draft(
        question: String,
        transport: JEVTransport = URLSessionJEVTransport()
    ) async -> JEVOutcome<Draft> {
        let server = AIFeatureGate.isEnabled ? JEVClient.config() : nil
        return await draft(question: question, server: server, engine: Self.preferredEngine, transport: transport)
    }

    /// Le moteur choisi d'abord, l'autre en secours — y compris quand la
    /// formule du premier est rejetée par les garde-fous. Chaque formule est
    /// contrôlée de la même façon, quel que soit le moteur.
    func draft(
        question: String,
        server: JEVConfig?,
        engine: Engine,
        transport: JEVTransport = URLSessionJEVTransport()
    ) async -> JEVOutcome<Draft> {
        let device = onDevice.isAvailable()
        guard device || server != nil else {
            return .erreur("Aucun moteur ne peut rédiger la formule : ni Apple Intelligence sur cet appareil, ni serveur JEV.")
        }
        guard let server else { return await draftOnDevice(question: question) }
        guard device else { return await draft(question: question, config: server, transport: transport) }

        let serverFirst = engine == .server
        let first: JEVOutcome<Draft>
        if serverFirst {
            first = await draft(question: question, config: server, transport: transport)
        } else {
            first = await draftOnDevice(question: question)
        }
        guard case let .erreur(firstFailure) = first else { return first }
        if Task.isCancelled { return first }
        let second: JEVOutcome<Draft>
        if serverFirst {
            second = await draftOnDevice(question: question)
        } else {
            second = await draft(question: question, config: server, transport: transport)
        }
        guard case let .erreur(secondFailure) = second else { return second }
        // Une donnée manquante est la réponse la plus utile : elle dit quoi ajouter.
        if Self.isMissingData(firstFailure) { return first }
        if Self.isMissingData(secondFailure) { return second }
        return .erreur("\(firstFailure) Secours (\(serverFirst ? onDevice.name : "serveur JEV")) : \(secondFailure)")
    }

    private func draftOnDevice(question: String) async -> JEVOutcome<Draft> {
        switch await onDevice.draft(question) {
        case let .ok(lines):
            if let fault = Self.validate(lines, question: question) {
                return .erreur("Formule proposée par \(onDevice.name) rejetée : \(fault).")
            }
            return .ok(Draft(lines: lines, model: onDevice.name))
        case let .erreur(message):
            return .erreur(message)
        }
    }

    static func isMissingData(_ message: String) -> Bool {
        message.hasPrefix("Il manque une donnée")
    }

    func draft(
        question: String,
        config: JEVConfig,
        transport: JEVTransport = URLSessionJEVTransport()
    ) async -> JEVOutcome<Draft> {
        if let refusal = config.accessRefusal {
            return .erreur(refusal)
        }
        // Adresse sans http:// ni https:// : même message que JEVClient (w5-s2).
        if CleartextPolicy.jevRefusal(config.url) == CleartextPolicy.jevSchemeMissing {
            return .erreur(CleartextPolicy.jevSchemeMissing)
        }
        guard let url = URL(string: config.url + "/v1/chat/completions") else {
            return .erreur("L'URL du serveur IA est invalide.")
        }
        if let recent = JEVReachability.recentFailure(url: config.url, serveur: "le serveur IA") {
            return .erreur(recent)
        }
        let body: [String: Any] = [
            "messages": [
                ["role": "system", "content": Self.systemPrompt],
                ["role": "user", "content": question]
            ],
            "temperature": 0,
            "max_tokens": 4_000
        ]

        let data: Data
        do {
            data = try await transport.post(
                url: url,
                body: try JSONSerialization.data(withJSONObject: body),
                delaiMs: max(config.delaiMs, Self.minimumDelaiMs),
                headers: config.headers
            )
            JEVReachability.record(url: config.url, error: nil)
        } catch let error as JEVTransportError {
            return .erreur(error.message(serveur: "le serveur IA"))
        } catch {
            JEVReachability.record(url: config.url, error: error)
            return .erreur("Le serveur IA n'a pas répondu.")
        }

        guard let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = ((response["choices"] as? [Any])?.first as? [String: Any])
                .flatMap({ $0["message"] as? [String: Any] })?["content"] as? String else {
            return .erreur("Réponse du serveur IA illisible.")
        }
        let model = (response["model"] as? String).map { ($0 as NSString).lastPathComponent }

        switch Self.parseLines(content) {
        case let .ok(lines):
            if let fault = Self.validate(lines, question: question) {
                return .erreur("Formule de l'IA rejetée : \(fault).")
            }
            return .ok(Draft(lines: lines, model: model))
        case let .erreur(message):
            return .erreur(message)
        }
    }

    // MARK: - Lecture et contrôle (purs, testés)

    static func parseLines(_ content: String) -> JEVOutcome<[String]> {
        // Un éventuel bloc <think>…</think> ou des balises ``` autour du JSON.
        var text = content.replacingOccurrences(of: #"(?s)<think>.*?</think>"#, with: "", options: .regularExpression)
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") {
            text = String(text[start...end])
        }
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .erreur("L'IA n'a pas rendu de formule.")
        }
        if let missing = missingDataMessage(object["manque"] as? String) {
            return .erreur(missing)
        }
        guard let raw = object["lignes"] as? [Any] else {
            return .erreur("L'IA n'a pas rendu de formule.")
        }
        let lines = raw.compactMap { $0 as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else {
            return .erreur("L'IA n'a pas rendu de formule.")
        }
        return .ok(lines)
    }

    /// La demande ne donne pas de quoi calculer : le modèle nomme ce qui
    /// manque au lieu de l'inventer. nil s'il ne manque rien.
    static func missingDataMessage(_ missing: String?) -> String? {
        let what = (missing ?? "").trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        guard !what.isEmpty, !["aucune", "aucun", "rien", "non", "-"].contains(what.lowercased()) else { return nil }
        return "Il manque une donnée pour calculer : \(what)."
    }

    /// nil si la formule est acceptable, sinon la raison du rejet. Avec la
    /// demande, chaque nombre de la formule doit en venir (ou être universel).
    static func validate(_ lines: [String], question: String? = nil) -> String? {
        let known = question.map { KnownNumbers(question: $0) }
        guard lines.count <= maxLines else { return "trop de lignes" }
        guard let last = lines.last, last.hasSuffix("=") else { return "pas de ligne de résultat" }

        var defined = Set<String>()
        for (index, line) in lines.enumerated() {
            let isLast = index == lines.count - 1
            let expression: String
            if isLast, let assignment = MathDocumentEvaluator.parseVariableAssignment(from: line) {
                guard assignment.showsResult else { return "pas de ligne de résultat" }
                expression = assignment.expression
            } else if isLast {
                expression = String(line.dropLast()).trimmingCharacters(in: .whitespaces)
                guard !expression.contains("=") else { return "ligne de résultat mal formée" }
            } else {
                guard let assignment = MathDocumentEvaluator.parseVariableAssignment(from: line),
                      !assignment.showsResult,
                      assignment.name.range(of: #"^[a-z_][a-z0-9_]*$"#, options: .regularExpression) != nil else {
                    return "« \(line) » n'est pas une variable valide"
                }
                guard !MathEvaluator.isKnownName(assignment.name) else {
                    return "« \(assignment.name) » est un nom réservé"
                }
                expression = assignment.expression
            }
            guard !expression.isEmpty else { return "expression vide" }
            if let unknown = unknownWord(in: expression, defined: defined) {
                return "mot inconnu « \(unknown) »"
            }
            if let invented = known?.firstInvented(in: expression) {
                return "valeur absente de la demande « \(invented) »"
            }
            if !isLast, let assignment = MathDocumentEvaluator.parseVariableAssignment(from: line) {
                defined.insert(assignment.name)
            }
        }

        // La note doit effectivement calculer la dernière ligne.
        let outcomes = MathDocumentEvaluator().evaluate(content: (["math"] + lines).joined(separator: "\n"))
        guard let result = outcomes.last?.transformed,
              let equal = result.lastIndex(of: "="),
              !result[result.index(after: equal)...].trimmingCharacters(in: .whitespaces).isEmpty else {
            return "le calcul n'aboutit pas"
        }
        return nil
    }

    private static func unknownWord(in expression: String, defined: Set<String>) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"[\p{L}_][\p{L}\p{N}_]*"#) else { return nil }
        let nsExpression = expression as NSString
        for match in regex.matches(in: expression, range: NSRange(location: 0, length: nsExpression.length)) {
            let word = nsExpression.substring(with: match.range)
            if !defined.contains(word) && !MathEvaluator.isKnownName(word) {
                return word
            }
        }
        return nil
    }

    // MARK: - Nombres : rien d'inventé

    /// Les nombres qu'une formule a le droit de contenir : ceux de la demande
    /// (et leurs écritures en pourcentage ou en heures décimales), les petits
    /// entiers, les puissances de dix et les conversions universelles. Le
    /// reste est une donnée que le modèle a devinée.
    struct KnownNumbers {
        /// Conversions et constantes : temps, angles, octets, fractions,
        /// g, km/h ↔ m/s, températures, pouce, mile.
        static let universal: [Double] = [
            24, 30, 31, 52, 60, 90, 180, 360, 365, 366, 1024, 3600, 86400,
            0.5, 0.25, 0.75,
            9.81, 9.8, 3.6, 1.8, 32, 273.15, 2.54, 1.609
        ]
        static let smallIntegerLimit = 12.0

        /// Nombres écrits en lettres au-delà des petits entiers : on ne sait
        /// pas les relire, la demande n'est alors pas contrôlée.
        private static let spelledOut = try? NSRegularExpression(
            pattern: #"\b(treize|quatorze|quinze|seize|vingt|trente|quarante|cinquante|soixante|septante|huitante|octante|nonante|cents?|mille|millions?|milliards?|dizaines?|vingtaine|trentaine|quarantaine|cinquantaine|soixantaine|centaines?|milliers?)\b"#,
            options: [.caseInsensitive]
        )
        private static let grouped = try? NSRegularExpression(pattern: #"\d{1,3}(?:[ \u00A0\u202F]\d{3})+(?:[.,]\d+)?"#)
        private static let plain = try? NSRegularExpression(pattern: #"\d+(?:[.,]\d+)?"#)

        let values: [Double]
        let isVerifiable: Bool

        init(question: String) {
            let text = question as NSString
            let whole = NSRange(location: 0, length: text.length)
            isVerifiable = Self.spelledOut?.firstMatch(in: question, range: whole) == nil

            var found: [Double] = []
            // « 200 000 » vaut 200000 ; « 200.000 » aussi, à côté de 200.
            for match in Self.grouped?.matches(in: question, range: whole) ?? [] {
                let digits = text.substring(with: match.range)
                    .replacingOccurrences(of: #"[ \u00A0\u202F]"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: ",", with: ".")
                if let value = Double(digits) { found.append(value) }
            }
            for match in Self.plain?.matches(in: question, range: whole) ?? [] {
                let raw = text.substring(with: match.range).replacingOccurrences(of: ",", with: ".")
                if let value = Double(raw) { found.append(value) }
                let parts = raw.split(separator: ".")
                if parts.count == 2, parts[1].count == 3, let value = Double(parts.joined()) { found.append(value) }
            }

            var derived = found
            for value in found {
                derived += [value / 100, 1 + value / 100, 1 - value / 100] // « 15 % » → 0.15, 1.15, 0.85
                if question.range(of: "demi", options: .caseInsensitive) != nil { derived.append(value + 0.5) }
                for minutes in found where minutes < 60 { derived.append(value + minutes / 60) } // « 1 h 30 » → 1.5
            }
            values = derived
        }

        /// Premier nombre de l'expression qui ne vient ni de la demande ni
        /// d'une conversion universelle, tel qu'il est écrit.
        func firstInvented(in expression: String) -> String? {
            guard isVerifiable,
                  let regex = try? NSRegularExpression(pattern: #"[\p{L}_][\p{L}\p{N}_]*|\d+(?:[.,]\d+)?"#) else { return nil }
            let text = expression as NSString
            for match in regex.matches(in: expression, range: NSRange(location: 0, length: text.length)) {
                let token = text.substring(with: match.range)
                guard token.first?.isNumber == true else { continue } // nom de variable (« volume_m3 »)
                let parts = token.split(separator: ",").map(String.init)
                if parts.count == 2 {
                    // « 12,50 » (décimale) ou « max(3,4) » (deux arguments).
                    if allows(parts.joined(separator: ".")) || (allows(parts[0]) && allows(parts[1])) { continue }
                } else if allows(token) {
                    continue
                }
                return token
            }
            return nil
        }

        private func allows(_ literal: String) -> Bool {
            guard let value = Double(literal) else { return false }
            if value == value.rounded(), value >= 0, value <= Self.smallIntegerLimit { return true }
            if value > 0 {
                let power = log10(value)
                if abs(power - power.rounded()) < 1e-9 { return true }
            }
            return (Self.universal + values).contains { abs($0 - value) <= 1e-9 * max(1, abs(value)) }
        }
    }
}
