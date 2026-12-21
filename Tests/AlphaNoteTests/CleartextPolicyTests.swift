import XCTest
@testable import AlphaNote

/// JEV en clair (http://) seulement sur le réseau local ou Tailscale : mêmes
/// cas que CleartextPolicyTest.kt côté Android (docs/vectors/cleartext-hosts.json).
/// Aucun appel réseau : le refus a lieu avant tout envoi.
final class CleartextPolicyTests: XCTestCase {

    private func vectors() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/cleartext-hosts.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    func testHostClassesFollowTheSharedVectors() throws {
        let vectors = try vectors()
        var failures: [String] = []
        func each(_ key: String, _ check: (String) -> Bool) throws {
            let hosts = try XCTUnwrap(vectors[key] as? [String], key)
            XCTAssertFalse(hosts.isEmpty, key)
            for host in hosts where !check(host) { failures.append("\(key) : « \(host) »") }
        }
        try each("local") { CleartextPolicy.isLocalNetwork($0) }
        try each("public") { !CleartextPolicy.isLocalNetwork($0) && !CleartextPolicy.isLoopback($0) }
        try each("loopback") { CleartextPolicy.isLoopback($0) && CleartextPolicy.isLocalNetwork($0) }
        try each("notLoopback") { !CleartextPolicy.isLoopback($0) }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testJEVAddressesOverHTTPMustBeLocal() {
        for url in ["https://jev.example.org", "http://192.168.1.20:8096", "http://[fd12:3456::1]:8096",
                    "http://100.64.0.7:8096", "http://jev.tail1234.ts.net", "http://serveur.local:8096", "HTTP://localhost:8096", ""] {
            XCTAssertNil(CleartextPolicy.jevRefusal(url), url)
        }
        for url in ["http://jev.example.org", "http://8.8.8.8:8096", "http://134744072", "http://[2001:db8::1]:8096"] {
            XCTAssertEqual(CleartextPolicy.jevRefusal(url), CleartextPolicy.jevHTTPRefused, url)
        }
    }

    /// Une adresse saisie sans http:// ni https:// (« jev.local:8096 » se lit
    /// comme le schéma « jev.local ») : le message dit ce qui manque, pas que
    /// le clair est refusé (w5-s2). Mêmes cas qu'Android (vecteurs partagés).
    func testJEVAddressWithoutSchemeAsksForOne() async throws {
        let addresses = try XCTUnwrap(vectors()["jevWithoutScheme"] as? [String])
        XCTAssertFalse(addresses.isEmpty)
        for address in addresses {
            XCTAssertEqual(CleartextPolicy.jevRefusal(address), CleartextPolicy.jevSchemeMissing, address)
        }
        // Le même message à l'envoi, avant tout appel réseau, y compris pour
        // « 192.168.1.20:8096 », que Foundation ne sait pas lire du tout.
        for address in addresses {
            JEVReachability.forget()
            let config = JEVConfig(url: address, delaiMs: 1_000)
            let outcome = await JEVClient.decider(config: config,
                                                  instructions: ModeRoutingFeature.instructions, schema: ModeRoutingFeature.schema,
                                                  fragments: ["minuteur 5 minutes"], transport: URLSessionJEVTransport())
            guard case let .erreur(message) = outcome else { XCTFail("attendu : erreur, \(address)"); continue }
            XCTAssertEqual(message, CleartextPolicy.jevSchemeMissing, address)
            let formula = await FormulaDraftFeature(onDevice: .unavailable).draft(question: "aire d'un carré de côté 2", config: config,
                                                                                  transport: URLSessionJEVTransport())
            guard case let .erreur(formulaMessage) = formula else { XCTFail("attendu : erreur, \(address)"); continue }
            XCTAssertEqual(formulaMessage, CleartextPolicy.jevSchemeMissing, address)
        }
    }

    /// Le vrai transport refuse avant tout envoi : ni la demande ni le jeton
    /// Cloudflare Access ne partent en clair vers un hôte public.
    func testTransportRefusesCleartextToAPublicHostBeforeSending() async throws {
        let url = try XCTUnwrap(URL(string: "http://jev.example.org/v1/decision"))
        do {
            _ = try await URLSessionJEVTransport().post(url: url, body: Data("{}".utf8), delaiMs: 1_000,
                                                        headers: ["CF-Access-Client-Secret": "x"])
            XCTFail("attendu : refus")
        } catch JEVTransportError.cleartextRefused {
        }
    }

    /// Le refus est dit en clair, par la même voie que les autres échecs de JEV
    /// (barre de commande, test du serveur, rangement, formules).
    func testFeaturesReportTheRefusal() async {
        JEVReachability.forget()
        let config = JEVConfig(url: "http://jev.example.org", delaiMs: 1_000)
        let decision = await JEVClient.decider(config: config, instructions: ModeRoutingFeature.instructions,
                                               schema: ModeRoutingFeature.schema, fragments: ["12 * 8"],
                                               transport: URLSessionJEVTransport())
        guard case let .erreur(message) = decision else { return XCTFail("attendu : erreur") }
        XCTAssertEqual(message, CleartextPolicy.jevHTTPRefused)

        let routed = await ModeRoutingFeature().route(question: "minuteur 5 minutes", noteKeyword: nil, config: config,
                                                      transport: URLSessionJEVTransport(), local: { _ in nil })
        XCTAssertEqual(routed.echec, CleartextPolicy.jevHTTPRefused)
        XCTAssertTrue(AIStore.message(for: routed, detail: "x").contains(CleartextPolicy.jevHTTPRefused))

        let probe = await JEVServerProbe.decision(config: config, transport: URLSessionJEVTransport())
        XCTAssertFalse(probe.ok)
        XCTAssertEqual(probe.message, CleartextPolicy.jevHTTPRefused)

        let formula = await FormulaDraftFeature(onDevice: .unavailable).draft(question: "aire d'un carré de côté 2", config: config,
                                                                              transport: URLSessionJEVTransport())
        guard case let .erreur(formulaMessage) = formula else { return XCTFail("attendu : erreur") }
        XCTAssertEqual(formulaMessage, CleartextPolicy.jevHTTPRefused)
        XCTAssertNil(JEVReachability.recentFailure(url: config.url, serveur: "le serveur"), "un refus n'est pas une panne")
    }
}

/// Faux serveur JEV derrière `URLProtocol` (w5-s1) : il renvoie ailleurs
/// (307, qui garde méthode et corps) et note chaque requête reçue, avec la
/// présence du jeton Cloudflare Access. Rien ne sort sur le réseau.
final class RedirectingJEVProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var redirects: [String: String] = [:]
    nonisolated(unsafe) private static var log: [String] = []

    static func reset(redirects map: [String: String]) {
        lock.lock(); defer { lock.unlock() }
        redirects = map
        log = []
    }

    /// « URL [jeton] » pour chaque requête reçue.
    static var requests: [String] {
        lock.lock(); defer { lock.unlock() }
        return log
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let target: String? = Self.lock.withLock {
            Self.log.append(url.absoluteString + (request.value(forHTTPHeaderField: "CF-Access-Client-Secret") != nil ? " [jeton]" : ""))
            return Self.redirects[url.absoluteString]
        }
        if let target, let next = URL(string: target) {
            let response = HTTPURLResponse(url: url, statusCode: 307, httpVersion: "HTTP/1.1", headerFields: ["Location": target])!
            var redirected = request
            redirected.url = next
            client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
            // Redirection refusée par le délégué : la réponse 307 est la réponse finale.
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"results":[{"decision":{"mode":"timer"}}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Une redirection ne remet jamais le jeton Cloudflare Access ni la demande
/// (extraits de notes compris) à un autre hôte ou en clair hors du réseau
/// local (w5-s1). Mêmes cas que JevRedirectTest.kt côté Android.
final class JEVRedirectTests: XCTestCase {
    private let token = ["CF-Access-Client-Id": "id-de-test", "CF-Access-Client-Secret": "secret-de-test"]

    private func transport() -> URLSessionJEVTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedirectingJEVProtocol.self]
        return URLSessionJEVTransport(session: URLSession(configuration: configuration))
    }

    private func post(_ from: String, redirectingTo to: String) async -> Error? {
        RedirectingJEVProtocol.reset(redirects: [from: to])
        do {
            _ = try await transport().post(url: URL(string: from)!, body: Data("{}".utf8), delaiMs: 2_000, headers: token)
            return nil
        } catch {
            return error
        }
    }

    func testRedirectToCleartextIsRefusedBeforeSending() async {
        let from = "https://jev.example.org/v1/decision"
        let error = await post(from, redirectingTo: "http://jev.example.org/v1/decision")
        guard case let .refused(message)? = error as? JEVTransportError else { return XCTFail("attendu : refus, reçu \(String(describing: error))") }
        XCTAssertEqual(message, JEVRedirectPolicy.cleartextRefused)
        XCTAssertEqual(RedirectingJEVProtocol.requests, [from + " [jeton]"], "rien n'est renvoyé en clair")
    }

    func testRedirectToAnotherHostIsRefusedBeforeSending() async {
        let from = "https://jev.example.org/v1/decision"
        let error = await post(from, redirectingTo: "https://autre.example.net/v1/decision")
        guard case let .refused(message)? = error as? JEVTransportError else { return XCTFail("attendu : refus, reçu \(String(describing: error))") }
        XCTAssertEqual(message, JEVRedirectPolicy.otherHostRefused(host: "autre.example.net"))
        XCTAssertEqual(RedirectingJEVProtocol.requests, [from + " [jeton]"], "rien ne part vers l'autre hôte")
    }

    /// La page de connexion de Cloudflare Access reste « accès refusé » (jeton
    /// absent ou faux), sans lui envoyer le jeton.
    func testCloudflareAccessLoginIsAnAccessRefusal() async {
        let from = "https://jev.example.org/v1/decision"
        let error = await post(from, redirectingTo: "https://equipe.cloudflareaccess.com/cdn-cgi/access/login")
        guard case .http(403)? = error as? JEVTransportError else { return XCTFail("attendu : 403, reçu \(String(describing: error))") }
        XCTAssertEqual(RedirectingJEVProtocol.requests, [from + " [jeton]"])
    }

    /// Même hôte, passage en https:// : suivi, comme avant.
    func testRedirectOnTheSameHostIsFollowed() async {
        let from = "http://192.168.1.20:8096/v1/decision"
        let error = await post(from, redirectingTo: "https://192.168.1.20:8443/v1/decision")
        XCTAssertNil(error)
        XCTAssertEqual(RedirectingJEVProtocol.requests, [from + " [jeton]", "https://192.168.1.20:8443/v1/decision [jeton]"])
    }

    /// Le refus est dit par la même voie que les autres échecs de JEV.
    func testTheRefusalIsShownToTheUser() async {
        JEVReachability.forget()
        let from = "https://jev.example.org/v1/decision"
        RedirectingJEVProtocol.reset(redirects: [from: "http://jev.example.org/v1/decision"])
        let config = JEVConfig(url: "https://jev.example.org", delaiMs: 2_000)
        let outcome = await JEVClient.decider(config: config, instructions: ModeRoutingFeature.instructions,
                                              schema: ModeRoutingFeature.schema, fragments: ["minuteur 5 minutes"], transport: transport())
        guard case let .erreur(message) = outcome else { return XCTFail("attendu : erreur") }
        XCTAssertEqual(message, JEVRedirectPolicy.cleartextRefused)

        RedirectingJEVProtocol.reset(redirects: ["https://jev.example.org/v1/chat/completions": "https://autre.example.net/v1/chat/completions"])
        let formula = await FormulaDraftFeature(onDevice: .unavailable).draft(question: "aire d'un carré de côté 2", config: config, transport: transport())
        guard case let .erreur(formulaMessage) = formula else { return XCTFail("attendu : erreur") }
        XCTAssertEqual(formulaMessage, JEVRedirectPolicy.otherHostRefused(host: "autre.example.net"))
        XCTAssertNil(JEVReachability.recentFailure(url: config.url, serveur: "le serveur"), "un refus n'est pas une panne")
    }
}
