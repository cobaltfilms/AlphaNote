import Foundation

/// Client du serveur de décision « JEV » (jevai.net) — port fidèle de
/// cockpit/src/lib/jev.ts.
///
/// Le serveur **classe** selon un schéma strict, il ne rédige jamais.
/// Règles tirées de l'étalonnage cockpit, à ne pas oublier :
///   · le modèle répond « sûr à 99 % » même quand il se trompe — la
///     probabilité ne sert jamais, seule, à décider ;
///   · la qualité des descriptions du schéma fait presque tout le résultat ;
///   · une réponse incomplète est un échec, pas un demi-succès ;
///   · un serveur injoignable n'empêche jamais AlphaNote de tourner : il
///     retire seulement une aide, et l'écran le dit.

enum JEVValue: Equatable, Sendable {
    case string(String)
    case boolean(Bool)
    case integer(Int)
    case number(Double)
}

enum JEVField: Sendable {
    case string(choices: [String], description: String)
    case boolean(description: String)
    case integer(description: String, minimum: Int, maximum: Int)
    case number(description: String, minimum: Double, maximum: Double)

    var description: String {
        switch self {
        case let .string(_, description): return description
        case let .boolean(description): return description
        case let .integer(description, _, _): return description
        case let .number(description, _, _): return description
        }
    }

    fileprivate var json: [String: Any] {
        switch self {
        case let .string(choices, description):
            return ["type": "enum", "choices": choices, "description": description]
        case let .boolean(description):
            return ["type": "boolean", "description": description]
        case let .integer(description, minimum, maximum):
            return ["type": "integer", "description": description, "minimum": minimum, "maximum": maximum]
        case let .number(description, minimum, maximum):
            return ["type": "number", "description": description, "minimum": minimum, "maximum": maximum]
        }
    }
}

typealias JEVSchema = [String: JEVField]
typealias JEVDecision = [String: JEVValue]

enum JEVOutcome<T>: Sendable where T: Sendable {
    case ok(T)
    case erreur(String)
}

struct JEVConfig: Sendable {
    let url: String
    let delaiMs: Int
    var access: JEVAccessToken? = nil
    /// Le trousseau a refusé le secret du jeton : aucune demande ne part (le
    /// serveur la refuserait), le message dit pourquoi.
    var accessRefusal: String? = nil

    /// En-têtes ajoutés à chaque requête (jeton Cloudflare Access).
    var headers: [String: String] { access?.headers ?? [:] }
}

protocol JEVTransport: Sendable {
    func post(url: URL, body: Data, delaiMs: Int, headers: [String: String]) async throws -> Data
}

/// Où AlphaNote accepte de parler à JEV en clair (`http://`).
///
/// L'app iOS laisse le trafic en clair ouvert (NSAllowsArbitraryLoads) parce
/// que JEV tourne en http:// sur le réseau local ou Tailscale, qu'ATS ne
/// classe pas comme local ; macOS ne le borne pas non plus. C'est donc ici
/// que l'app le borne : la demande, les extraits de notes et le jeton
/// Cloudflare Access ne partent en clair que vers une adresse locale ou
/// Tailscale, en https:// partout ailleurs. Mêmes règles qu'Android
/// (`services/CleartextPolicy.kt`), cas partagés dans
/// docs/vectors/cleartext-hosts.json. Nextcloud a sa propre règle, plus
/// stricte (`NextcloudWebDAVClient` : boucle locale seulement).
enum CleartextPolicy {
    static let jevHTTPRefused = "En http://, le serveur JEV doit être sur le réseau local ou Tailscale ; sinon, utilisez https://."
    /// Adresse saisie sans http:// ni https:// : Foundation lit « jev.local:8096 »
    /// comme le schéma « jev.local », sans hôte (w5-s2).
    static let jevSchemeMissing = "L'adresse du serveur JEV doit commencer par http:// ou https://."

    /// Message de refus si une requête vers `url` partirait en clair hors du
    /// réseau local, sinon nil (https://, ou http:// vers un hôte local).
    static func jevRefusal(_ url: URL) -> String? {
        switch url.scheme?.lowercased() {
        case "https": return nil
        case "http": return isLocalNetwork(url.host ?? "") ? nil : jevHTTPRefused
        default: return jevSchemeMissing
        }
    }

    /// Même règle pour une adresse saisie (réglages) ; nil si elle est vide ou illisible.
    static func jevRefusal(_ url: String) -> String? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowered = trimmed.lowercased()
        guard lowered.hasPrefix("http://") || lowered.hasPrefix("https://") else { return jevSchemeMissing }
        guard let parsed = URL(string: trimmed) else { return nil }
        return jevRefusal(parsed)
    }

    /// `localhost`, 127.0.0.0/8, ::1.
    static func isLoopback(_ host: String) -> Bool {
        let h = normalize(host)
        if h == "localhost" || h.hasSuffix(".localhost") || h == "::1" { return true }
        return ipv4(h)?.first == 127
    }

    /// Boucle locale, réseau privé (RFC 1918, lien local, IPv6 ULA / lien local),
    /// Tailscale (100.64.0.0/10, `*.ts.net`), noms mDNS `.local`, `.home.arpa`,
    /// ou nom sans point. Aucun appel DNS : un nom public qui pointe vers une
    /// adresse privée n'en fait pas partie.
    static func isLocalNetwork(_ host: String) -> Bool {
        let h = normalize(host)
        if h.isEmpty { return false }
        if isLoopback(h) { return true }
        if let bytes = ipv4(h) {
            let (a, b) = (bytes[0], bytes[1])
            return a == 10
                || (a == 172 && (16...31).contains(b))
                || (a == 192 && b == 168)
                || (a == 169 && b == 254)
                || (a == 100 && (64...127).contains(b))
        }
        if h.contains(":") {
            // fc00::/7 et fe80::/10 : le premier groupe a ses quatre chiffres
            // (« fc::1 » est 00fc::1, pas une adresse locale unique).
            guard h.split(separator: ":", omittingEmptySubsequences: false).first?.count == 4 else { return false }
            return ["fc", "fd", "fe8", "fe9", "fea", "feb"].contains { h.hasPrefix($0) }
        }
        // « 134744072 », « 0x8080808 », « 010.0.0.1 », « 127.1 » : pas des noms
        // locaux. Le résolveur peut les lire comme une adresse IPv4 écrite à
        // l'ancienne (ici 8.8.8.8, 8.0.0.1…), donc publique.
        if isNumericForm(h) { return false }
        return !h.contains(".") || h.hasSuffix(".local") || h.hasSuffix(".home.arpa") || h.hasSuffix(".ts.net")
    }

    private static let digits = Set("0123456789")
    private static let hexDigits = Set("0123456789abcdef")

    /// Hôte fait seulement de nombres (décimal, octal « 0… », hexadécimal « 0x… »), avec ou sans points.
    private static func isNumericForm(_ host: String) -> Bool {
        host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && (part.allSatisfy(digits.contains)
                || (part.hasPrefix("0x") && part.dropFirst(2).allSatisfy(hexDigits.contains)))
        }
    }

    private static func normalize(_ host: String) -> String {
        var h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if h.hasPrefix("[") { h.removeFirst() }
        if h.hasSuffix("]") { h.removeLast() }
        while h.hasSuffix(".") { h.removeLast() }
        return h.lowercased()
    }

    /// Décimal strict : ni signe, ni zéro de tête (« 010 » serait de l'octal
    /// pour le résolveur, donc une autre adresse que celle classée ici).
    private static func ipv4(_ host: String) -> [Int]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var bytes: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(digits.contains),
                  part.count == 1 || part.first != "0", let value = Int(part), value <= 255 else { return nil }
            bytes.append(value)
        }
        return bytes
    }
}

/// Redirections d'une demande JEV (w5-s1). URLSession les suit d'office et
/// remet au nouvel hôte les en-têtes ajoutés (jeton Cloudflare Access) et, en
/// 307/308, le corps (la demande, des extraits de notes). Une redirection est
/// donc suivie seulement si elle reste sur le même hôte et respecte la règle
/// du clair (`CleartextPolicy`) ; sinon la demande s'arrête là, rien n'est
/// renvoyé. Mêmes règles qu'Android (`JevRedirectPolicy`, JEVClient.kt).
enum JEVRedirectPolicy {
    static let cleartextRefused = "Le serveur JEV redirige vers une adresse en http:// hors du réseau local : demande arrêtée, rien n'a été renvoyé en clair."

    static func otherHostRefused(host: String) -> String {
        "Le serveur JEV redirige vers un autre serveur (\(host)) : demande arrêtée, ni le jeton d'accès ni la demande ne lui ont été envoyés. Vérifiez l'adresse dans les réglages IA."
    }

    /// Nil si la redirection de `original` vers `target` peut être suivie.
    /// La page de connexion de Cloudflare Access (jeton absent ou faux) est
    /// un refus d'accès (403), comme avant.
    static func refusal(from original: URL, to target: URL) -> JEVTransportError? {
        let host = normalized(target.host)
        if host == "cloudflareaccess.com" || host.hasSuffix(".cloudflareaccess.com") { return .http(status: 403) }
        if CleartextPolicy.jevRefusal(target) != nil { return .refused(cleartextRefused) }
        if host != normalized(original.host) { return .refused(otherHostRefused(host: target.host ?? "")) }
        return nil
    }

    private static func normalized(_ host: String?) -> String {
        var h = (host ?? "").lowercased()
        while h.hasSuffix(".") { h.removeLast() }
        return h
    }
}

/// Délégué d'une seule demande : applique `JEVRedirectPolicy` et retient le refus.
private final class JEVRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let original: URL
    private let lock = NSLock()
    private var _refusal: JEVTransportError?

    init(original: URL) { self.original = original }

    var refusal: JEVTransportError? { lock.withLock { _refusal } }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let target = request.url else { return completionHandler(nil) }
        if let refusal = JEVRedirectPolicy.refusal(from: original, to: target) {
            lock.withLock { _refusal = refusal }
            completionHandler(nil)
        } else {
            completionHandler(request)
        }
    }
}

struct URLSessionJEVTransport: JEVTransport {
    /// Remplaçable dans les tests (faux serveur `URLProtocol`) : jamais le réseau.
    var session: URLSession = .shared

    func post(url: URL, body: Data, delaiMs: Int, headers: [String: String]) async throws -> Data {
        // La demande et le jeton Cloudflare Access ne partent jamais en clair
        // vers Internet : http:// seulement sur le réseau local ou Tailscale.
        if let refusal = CleartextPolicy.jevRefusal(url) {
            throw refusal == CleartextPolicy.jevHTTPRefused ? JEVTransportError.cleartextRefused : .refused(refusal)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = body
        request.timeoutInterval = TimeInterval(delaiMs) / 1000
        let redirects = JEVRedirectGuard(original: url)
        let (data, response) = try await session.data(for: request, delegate: redirects)
        if let refusal = redirects.refusal { throw refusal }
        // Sans jeton valide, Cloudflare Access renvoie vers sa page de connexion.
        if response.url?.host?.hasSuffix("cloudflareaccess.com") == true {
            throw JEVTransportError.http(status: 403)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw JEVTransportError.http(status: http.statusCode)
        }
        return data
    }
}

enum JEVTransportError: Error {
    case http(status: Int)
    /// http:// vers un hôte public : refusé avant tout envoi (`CleartextPolicy`).
    case cleartextRefused
    /// Refusé avant tout envoi, le message dit pourquoi (adresse sans
    /// http:// ni https://, redirection vers un autre hôte ou en clair).
    case refused(String)

    func message(serveur: String) -> String {
        switch self {
        case .cleartextRefused:
            return CleartextPolicy.jevHTTPRefused
        case let .refused(message):
            return message
        case .http(401), .http(403):
            return "Accès refusé par \(serveur) : vérifie le jeton d'accès dans les réglages IA."
        case let .http(status):
            return "\(serveur.prefix(1).uppercased() + serveur.dropFirst()) a répondu \(status)."
        }
    }
}

/// Un serveur injoignable (délai dépassé, hôte introuvable, connexion
/// refusée) est mis de côté quelques minutes : les demandes suivantes ne
/// l'attendent pas à nouveau tout le délai, et l'écran dit pourquoi.
/// « Tester le serveur » (Réglages › IA) l'oublie aussitôt.
enum JEVReachability {
    static let memory: TimeInterval = 120

    private static let lock = NSLock()
    nonisolated(unsafe) private static var failures: [String: Date] = [:]
    /// Horloge remplaçable dans les tests.
    nonisolated(unsafe) static var now: @Sendable () -> Date = { Date() }

    /// Message à montrer si le serveur a été injoignable il y a peu, sinon nil.
    static func recentFailure(url: String, serveur: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard let date = failures[key(url)] else { return nil }
        guard now().timeIntervalSince(date) < memory else {
            failures[key(url)] = nil
            return nil
        }
        return "\(serveur.prefix(1).uppercased() + serveur.dropFirst()) était injoignable il y a moins de \(Int(memory / 60)) min : pas réessayé (Réglages › IA › Tester le serveur)."
    }

    /// Note l'issue d'un appel : seules les pannes de connexion comptent (un
    /// refus HTTP répond vite, il n'y a rien à épargner).
    static func record(url: String, error: Error?) {
        lock.lock(); defer { lock.unlock() }
        if let error {
            if isUnreachable(error) { failures[key(url)] = now() }
        } else {
            failures[key(url)] = nil
        }
    }

    static func forget(url: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let url { failures[key(url)] = nil } else { failures.removeAll() }
    }

    static func isUnreachable(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        return [.timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed,
                .notConnectedToInternet, .networkConnectionLost].contains(urlError.code)
    }

    private static func key(_ url: String) -> String {
        url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
    }
}

/// « Tester le serveur » (Réglages › IA) : une décision dont on connaît la
/// bonne réponse, et à part (un appel au modèle, 7 à 20 s) une formule, par
/// la même route que les vraies demandes. Avec la configuration saisie.
enum JEVServerProbe {
    static let decisionFragment = "minuteur 5 minutes"
    static let expectedMode = NoteMode.timer
    static let formulaQuestion = "aire d'un carré de côté 2"

    static func decision(config: JEVConfig, transport: JEVTransport = URLSessionJEVTransport()) async -> (message: String, ok: Bool) {
        JEVReachability.forget(url: config.url)
        switch await JEVClient.decider(config: config, instructions: ModeRoutingFeature.instructions,
                                       schema: ModeRoutingFeature.schema, fragments: [decisionFragment], transport: transport) {
        case let .ok(decisions):
            guard case let .string(mode)? = decisions.first?["mode"] else {
                return ("Le serveur répond, mais sans mode.", false)
            }
            guard mode == expectedMode.rawValue else {
                return ("« \(decisionFragment) » → \(mode) : le serveur répond mais classe mal (attendu : \(expectedMode.rawValue)).", false)
            }
            return ("« \(decisionFragment) » → \(mode) : serveur joignable, décision juste.", true)
        case let .erreur(message):
            return (message, false)
        }
    }

    static func formula(
        config: JEVConfig,
        transport: JEVTransport = URLSessionJEVTransport(),
        clock: () -> Date = Date.init
    ) async -> (message: String, ok: Bool) {
        JEVReachability.forget(url: config.url)
        let start = clock()
        switch await FormulaDraftFeature(onDevice: .unavailable).draft(question: formulaQuestion, config: config, transport: transport) {
        case let .ok(draft):
            let seconds = Int(clock().timeIntervalSince(start).rounded())
            let model = draft.model.map { ", \($0)" } ?? ""
            return ("« \(formulaQuestion) » → \(draft.lines.joined(separator: " ; ")) (\(seconds) s\(model)).", true)
        case let .erreur(message):
            return (message, false)
        }
    }
}

enum JEVClient {
    /// Configuration lue à chaque appel : nil quand aucun serveur de décision
    /// n'est configuré. AlphaNote s'en passe alors, et le dit à l'écran.
    static func config(defaults: UserDefaults = .standard) -> JEVConfig? {
        guard let raw = defaults.string(forKey: AISettingsKeys.jevURL),
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let delai = defaults.object(forKey: AISettingsKeys.jevDelaiMs) as? Int ?? AISettingsKeys.jevDelaiMsDefault
        let access = JEVAccessToken.lookup(defaults: defaults)
        return JEVConfig(
            url: raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/+$", with: "", options: .regularExpression),
            delaiMs: delai > 0 ? delai : AISettingsKeys.jevDelaiMsDefault,
            access: access.token,
            accessRefusal: access.refused ? JEVAccessToken.readRefusedMessage : nil
        )
    }

    /// Le serveur refuse un champ enum sans description (HTTP 400). Mieux vaut
    /// le voir ici, où le message dit lequel, que dans une erreur réseau opaque.
    static func verifierSchema(_ schema: JEVSchema) -> String? {
        if schema.isEmpty {
            return "Le schéma ne décrit aucun champ."
        }
        for (nom, champ) in schema {
            if champ.description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "Le champ « \(nom) » n'a pas de description."
            }
            switch champ {
            case let .string(choices, _):
                if choices.count < 2 {
                    return "Le champ « \(nom) » doit proposer au moins deux valeurs."
                }
            case let .integer(description, minimum, maximum):
                _ = description
                if minimum >= maximum {
                    return "Le champ « \(nom) » doit borner ses valeurs."
                }
            case let .number(_, minimum, maximum):
                if minimum >= maximum {
                    return "Le champ « \(nom) » doit borner ses valeurs."
                }
            case .boolean:
                break
            }
        }
        return nil
    }

    /// Classe des fragments en un seul appel. Une réponse incomplète est un
    /// échec, pas un demi-succès : mieux vaut retomber franchement sur les
    /// mots-clés, et le dire.
    static func decider(
        instructions: String,
        schema: JEVSchema,
        fragments: [String],
        transport: JEVTransport = URLSessionJEVTransport()
    ) async -> JEVOutcome<[JEVDecision]> {
        guard let config = config() else {
            return .erreur("Aucun serveur de décision configuré.")
        }
        return await decider(config: config, instructions: instructions, schema: schema, fragments: fragments, transport: transport)
    }

    static func decider(
        config: JEVConfig,
        instructions: String,
        schema: JEVSchema,
        fragments: [String],
        transport: JEVTransport = URLSessionJEVTransport()
    ) async -> JEVOutcome<[JEVDecision]> {
        if fragments.isEmpty {
            return .ok([])
        }
        if let faute = verifierSchema(schema) {
            return .erreur(faute)
        }
        if let refusal = config.accessRefusal {
            return .erreur(refusal)
        }

        let body: [String: Any] = [
            "instructions": instructions,
            "schema": schema.mapValues { $0.json },
            "contexts": fragments,
            "temperature": 1.0
        ]

        // Sans http:// ni https://, Foundation ne lit pas « 192.168.1.20:8096 » :
        // dire ce qui manque plutôt que « invalide » (w5-s2).
        if CleartextPolicy.jevRefusal(config.url) == CleartextPolicy.jevSchemeMissing {
            return .erreur(CleartextPolicy.jevSchemeMissing)
        }
        guard let url = URL(string: config.url + "/v1/decision") else {
            return .erreur("L'URL du serveur de décision est invalide.")
        }
        if let recent = JEVReachability.recentFailure(url: config.url, serveur: "le serveur de décision") {
            return .erreur(recent)
        }

        do {
            let bodyData = try JSONSerialization.data(withJSONObject: body)
            let data: Data
            do {
                data = try await transport.post(url: url, body: bodyData, delaiMs: config.delaiMs, headers: config.headers)
                JEVReachability.record(url: config.url, error: nil)
            } catch {
                JEVReachability.record(url: config.url, error: error)
                throw error
            }
            let brut = try JSONSerialization.jsonObject(with: data)
            let rendus = (brut as? [String: Any])?["results"] as? [Any]
            let rendusCount = rendus?.count ?? 0
            if rendusCount < fragments.count {
                return .erreur("Le serveur de décision n'a répondu que pour \(rendusCount) fragment(s) sur \(fragments.count).")
            }
            return .ok(lireReponse(brut, schema: schema, attendus: fragments.count))
        } catch let error as JEVTransportError {
            return .erreur(error.message(serveur: "le serveur de décision"))
        } catch {
            return .erreur("Le serveur de décision n'a pas répondu.")
        }
    }

    /// Remet la réponse à plat : une décision par fragment, dans l'ordre des
    /// fragments envoyés. Un champ manquant ou d'un type inattendu est ignoré —
    /// l'appelant traite l'absence comme il traite un serveur muet.
    static func lireReponse(_ brut: Any, schema: JEVSchema, attendus: Int) -> [JEVDecision] {
        let results = (brut as? [String: Any])?["results"] as? [[String: Any]] ?? []
        var out: [JEVDecision] = []
        for index in 0..<attendus {
            let decisionBrute = index < results.count ? (results[index]["decision"] as? [String: Any] ?? [:]) : [:]
            var decision: JEVDecision = [:]
            for (nom, champ) in schema {
                guard let valeur = decisionBrute[nom] else { continue }
                switch champ {
                case let .string(choices, _):
                    if let chaine = valeur as? String, choices.contains(chaine) {
                        decision[nom] = .string(chaine)
                    }
                case .boolean:
                    if let booleen = valeur as? Bool {
                        decision[nom] = .boolean(booleen)
                    }
                case .integer:
                    if let entier = valeur as? Int {
                        decision[nom] = .integer(entier)
                    } else if let nombre = valeur as? Double {
                        decision[nom] = .integer(Int(nombre.rounded()))
                    }
                case .number:
                    if let nombre = valeur as? Double {
                        decision[nom] = .number(nombre)
                    } else if let entier = valeur as? Int {
                        decision[nom] = .number(Double(entier))
                    }
                }
            }
            out.append(decision)
        }
        return out
    }
}
