import XCTest
@testable import AlphaNote

private struct FakeJEVTransport: JEVTransport {
    let data: Data
    func post(url: URL, body: Data, delaiMs: Int, headers: [String: String]) async throws -> Data { data }
}

private struct ThrowingJEVTransport: JEVTransport {
    let error: Error
    func post(url: URL, body: Data, delaiMs: Int, headers: [String: String]) async throws -> Data { throw error }
}

/// Garde les en-têtes reçus pour vérifier l'envoi du jeton d'accès.
private final class RecordingJEVTransport: JEVTransport, @unchecked Sendable {
    let data: Data
    private(set) var headers: [String: String] = [:]
    private(set) var called = false
    init(data: Data) { self.data = data }
    func post(url: URL, body: Data, delaiMs: Int, headers: [String: String]) async throws -> Data {
        self.headers = headers
        called = true
        return data
    }
}

private func jevJSON(_ results: [[String: Any]]) -> Data {
    try! JSONSerialization.data(withJSONObject: ["results": results])
}

final class JEVClientTests: XCTestCase {
    private let config = JEVConfig(url: "http://test.local:8096", delaiMs: 5_000)

    // MARK: - Schéma

    func testEmptySchemaIsRejected() {
        XCTAssertNotNil(JEVClient.verifierSchema([:]))
    }

    func testFieldWithoutDescriptionIsRejected() {
        let schema: JEVSchema = ["mode": .string(choices: ["math", "plain"], description: "  ")]
        XCTAssertNotNil(JEVClient.verifierSchema(schema))
    }

    func testEnumWithTooFewChoicesIsRejected() {
        let schema: JEVSchema = ["mode": .string(choices: ["math"], description: "un mode")]
        XCTAssertNotNil(JEVClient.verifierSchema(schema))
    }

    func testUnboundedIntegerIsRejected() {
        let schema: JEVSchema = ["score": .integer(description: "score", minimum: 10, maximum: 10)]
        XCTAssertNotNil(JEVClient.verifierSchema(schema))
    }

    func testValidSchemaPasses() {
        XCTAssertNil(JEVClient.verifierSchema(ModeRoutingFeature.schema))
    }

    // MARK: - Décision

    func testMissingConfigIsAFrankError() async {
        UserDefaults.standard.removeObject(forKey: AISettingsKeys.jevURL)
        let outcome = await JEVClient.decider(
            instructions: "x",
            schema: ModeRoutingFeature.schema,
            fragments: ["12 * 8"],
            transport: FakeJEVTransport(data: jevJSON([["decision": ["mode": "math"]]]))
        )
        guard case let .erreur(message) = outcome else {
            return XCTFail("Attendu .erreur, reçu \(outcome)")
        }
        XCTAssertFalse(message.isEmpty)
    }

    func testHappyPathReturnsDecision() async {
        let outcome = await JEVClient.decider(
            config: config,
            instructions: ModeRoutingFeature.instructions,
            schema: ModeRoutingFeature.schema,
            fragments: ["12 * 8"],
            transport: FakeJEVTransport(data: jevJSON([["decision": ["mode": "math"]]]))
        )
        guard case let .ok(decisions) = outcome else {
            return XCTFail("Attendu .ok, reçu \(outcome)")
        }
        XCTAssertEqual(decisions.first?["mode"], .string("math"))
    }

    func testIncompleteResponseIsAnError() async {
        let outcome = await JEVClient.decider(
            config: config,
            instructions: ModeRoutingFeature.instructions,
            schema: ModeRoutingFeature.schema,
            fragments: ["12 * 8", "courses: riz, poulet"],
            transport: FakeJEVTransport(data: jevJSON([["decision": ["mode": "math"]]]))
        )
        guard case .erreur = outcome else {
            return XCTFail("Une réponse incomplète doit être un échec, reçu \(outcome)")
        }
    }

    func testUnreachableServerIsAnError() async {
        let outcome = await JEVClient.decider(
            config: config,
            instructions: ModeRoutingFeature.instructions,
            schema: ModeRoutingFeature.schema,
            fragments: ["12 * 8"],
            transport: ThrowingJEVTransport(error: JEVTransportError.http(status: 503))
        )
        guard case .erreur = outcome else {
            return XCTFail("Attendu .erreur, reçu \(outcome)")
        }
    }

    // MARK: - Lecture de la réponse

    func testLireReponseIgnoresValuesOutsideEnumOrType() {
        let brut: [String: Any] = ["results": [["decision": ["mode": "pas_un_mode", "inconnu": 1]]]]
        let decisions = JEVClient.lireReponse(brut, schema: ModeRoutingFeature.schema, attendus: 1)
        XCTAssertNil(decisions.first?["mode"])
    }

    func testLireReponseCoercesTypesAndKeepsOrder() {
        let schema: JEVSchema = [
            "mode": .string(choices: ["math", "plain"], description: "mode"),
            "sûr": .boolean(description: "confiance"),
            "score": .integer(description: "score", minimum: 0, maximum: 100)
        ]
        let brut: [String: Any] = [
            "results": [
                ["decision": ["mode": "math", "sûr": true, "score": 42.0]],
                ["decision": ["mode": "plain"]]
            ]
        ]
        let decisions = JEVClient.lireReponse(brut, schema: schema, attendus: 2)
        XCTAssertEqual(decisions.count, 2)
        XCTAssertEqual(decisions[0]["mode"], .string("math"))
        XCTAssertEqual(decisions[0]["sûr"], .boolean(true))
        XCTAssertEqual(decisions[0]["score"], .integer(42))
        XCTAssertEqual(decisions[1]["mode"], .string("plain"))
        XCTAssertNil(decisions[1]["score"])
    }

    // MARK: - Routage de mode

    /// Sans serveur configuré : le modèle embarqué décide (plus les mots-clés).
    func testModeRoutingFallsBackToLocalModelWhenJEVUnconfigured() async {
        UserDefaults.standard.set(true, forKey: AISettingsKeys.enabled)
        UserDefaults.standard.removeObject(forKey: AISettingsKeys.jevURL)
        let decision = await ModeRoutingFeature().route(question: "12 * 8", noteKeyword: nil, config: JEVClient.config())
        XCTAssertEqual(decision.mode, .math)
        XCTAssertEqual(decision.source, .local)
    }

    // MARK: - Jeton Cloudflare Access

    func testAccessTokenIsSentAsCloudflareHeaders() async {
        var protected = config
        protected.access = JEVAccessToken(clientID: "abc.access", clientSecret: "s3cret")
        let transport = RecordingJEVTransport(data: jevJSON([["decision": ["mode": "math"]]]))
        _ = await JEVClient.decider(config: protected, instructions: ModeRoutingFeature.instructions,
                                    schema: ModeRoutingFeature.schema, fragments: ["12 * 8"], transport: transport)
        XCTAssertEqual(transport.headers["CF-Access-Client-Id"], "abc.access")
        XCTAssertEqual(transport.headers["CF-Access-Client-Secret"], "s3cret")
    }

    func testNoTokenSendsNoHeaders() async {
        let transport = RecordingJEVTransport(data: jevJSON([["decision": ["mode": "math"]]]))
        _ = await JEVClient.decider(config: config, instructions: ModeRoutingFeature.instructions,
                                    schema: ModeRoutingFeature.schema, fragments: ["12 * 8"], transport: transport)
        XCTAssertTrue(transport.headers.isEmpty)
    }

    func testForbiddenPointsToAccessToken() async {
        let outcome = await JEVClient.decider(config: config, instructions: ModeRoutingFeature.instructions,
                                              schema: ModeRoutingFeature.schema, fragments: ["12 * 8"],
                                              transport: ThrowingJEVTransport(error: JEVTransportError.http(status: 403)))
        guard case let .erreur(message) = outcome else { return XCTFail("attendu : erreur") }
        XCTAssertTrue(message.contains("jeton d'accès"), message)
    }

    /// Jeton refusé, modèle local qui répond : la décision porte la raison (ai-6).
    func testRoutingKeepsTheServerFailureWhenTheLocalModelAnswers() async {
        let decision = await ModeRoutingFeature().route(
            question: "minuteur 25 minutes", noteKeyword: nil, config: config,
            transport: ThrowingJEVTransport(error: JEVTransportError.http(status: 403))
        )
        XCTAssertEqual(decision.source, .local)
        XCTAssertTrue(decision.echec?.contains("jeton d'accès") == true, "\(String(describing: decision.echec))")
        XCTAssertTrue(AIStore.message(for: decision, detail: "x").contains("(JEV : "))
    }

    // MARK: - Serveur injoignable (ai-10)

    override func tearDown() {
        JEVReachability.forget()
        JEVReachability.now = { Date() }
        JEVAccessToken.store = .keychain
        super.tearDown()
    }

    /// Après un serveur injoignable, les demandes suivantes ne l'attendent pas
    /// à nouveau pendant deux minutes, et le message dit pourquoi.
    func testUnreachableServerIsNotWaitedForAgain() async throws {
        let failing = await JEVClient.decider(config: config, instructions: ModeRoutingFeature.instructions,
                                              schema: ModeRoutingFeature.schema, fragments: ["12 * 8"],
                                              transport: ThrowingJEVTransport(error: URLError(.cannotConnectToHost)))
        guard case .erreur = failing else { return XCTFail("échec attendu") }

        let transport = RecordingJEVTransport(data: jevJSON([["decision": ["mode": "math"]]]))
        let skipped = await JEVClient.decider(config: config, instructions: ModeRoutingFeature.instructions,
                                              schema: ModeRoutingFeature.schema, fragments: ["12 * 8"], transport: transport)
        guard case let .erreur(message) = skipped else { return XCTFail("le serveur ne doit pas être réessayé") }
        XCTAssertTrue(message.contains("injoignable il y a moins de 2 min"), message)
        XCTAssertTrue(transport.headers.isEmpty && !transport.called)

        let later = Date().addingTimeInterval(JEVReachability.memory + 1)
        JEVReachability.now = { later }
        let retried = await JEVClient.decider(config: config, instructions: ModeRoutingFeature.instructions,
                                              schema: ModeRoutingFeature.schema, fragments: ["12 * 8"], transport: transport)
        guard case .ok = retried else { return XCTFail("réessayé après le délai") }
        XCTAssertTrue(transport.called)
    }

    /// Un refus HTTP répond vite : il n'est pas mis de côté.
    func testHTTPRefusalIsNotRemembered() async {
        _ = await JEVClient.decider(config: config, instructions: ModeRoutingFeature.instructions,
                                    schema: ModeRoutingFeature.schema, fragments: ["12 * 8"],
                                    transport: ThrowingJEVTransport(error: JEVTransportError.http(status: 403)))
        XCTAssertNil(JEVReachability.recentFailure(url: config.url, serveur: "le serveur"))
        XCTAssertNil(JEVReachability.recentFailure(url: "http://autre.local", serveur: "le serveur"))
    }

    // MARK: - Réglages : moteur affiché, test du serveur (ai-18, ai-20)

    /// Interrupteur activé sans URL : c'est le modèle local qui suggère, et l'écran le dit.
    /// Avec une URL, JEV ne suggère que si le réglage « demandes non reconnues » est activé.
    func testClassificationEngineNeedsAnURL() {
        XCTAssertEqual(AISettingsView.classificationEngine(enabled: true, url: " ", sendsUnrecognised: true).name, "Modèle local (aucune URL)")
        XCTAssertEqual(AISettingsView.classificationEngine(enabled: false, url: "http://test.local", sendsUnrecognised: true).name, "Modèle local")
        XCTAssertEqual(AISettingsView.classificationEngine(enabled: true, url: "http://test.local", sendsUnrecognised: false).name, "Modèle local")
        XCTAssertEqual(AISettingsView.classificationEngine(enabled: true, url: "http://test.local", sendsUnrecognised: true).name, "Serveur JEV")
    }

    func testServerProbeChecksTheReturnedMode() async {
        let wrong = await JEVServerProbe.decision(config: config, transport: FakeJEVTransport(data: jevJSON([["decision": ["mode": "plain"]]])))
        XCTAssertFalse(wrong.ok)
        XCTAssertTrue(wrong.message.contains("attendu : timer"), wrong.message)
        let right = await JEVServerProbe.decision(config: config, transport: FakeJEVTransport(data: jevJSON([["decision": ["mode": "timer"]]])))
        XCTAssertTrue(right.ok, right.message)
        XCTAssertTrue(right.message.contains("→ timer"), right.message)
    }

    /// La route des formules est une autre route : son échec est dit à part.
    func testFormulaProbeReportsAMissingChatRoute() async {
        let probe = await JEVServerProbe.formula(config: config, transport: ThrowingJEVTransport(error: JEVTransportError.http(status: 404)))
        XCTAssertFalse(probe.ok)
        let chat = try! JSONSerialization.data(withJSONObject: [
            "model": "/models/test.gguf",
            "choices": [["message": ["role": "assistant", "content": #"{"lignes": ["aire: 2^2 ="]}"#]]]
        ])
        let ok = await JEVServerProbe.formula(config: config, transport: FakeJEVTransport(data: chat))
        XCTAssertTrue(ok.ok, ok.message)
        XCTAssertTrue(ok.message.contains("aire: 2^2 ="), ok.message)
    }

    // MARK: - Secret du jeton (ai-11, ai-16)

    /// Trousseau en mémoire : jamais le vrai trousseau dans les tests.
    private final class MemorySecrets: @unchecked Sendable {
        var items: [String: String] = [:]
        var reads = 0
        var refuses = false
        /// Trousseau verrouillé ou invite refusée : la lecture échoue.
        var refusesReads = false

        var store: JEVAccessToken.SecretStore {
            JEVAccessToken.SecretStore(
                read: { id in
                    self.reads += 1
                    if self.refusesReads { throw KeychainServiceError.osStatus(-128) }
                    return self.items[id]
                },
                write: { secret, id in
                    if self.refuses { throw KeychainServiceError.osStatus(-25293) }
                    self.items[id] = secret
                },
                delete: { id in self.items[id] = nil }
            )
        }
    }

    private func suite() throws -> UserDefaults {
        let name = "jev-token-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    /// Le secret est lu une fois, pas à chaque demande ou rendu d'écran.
    func testSecretIsReadOnce() throws {
        let secrets = MemorySecrets()
        secrets.items["abc.access"] = "s3cret"
        JEVAccessToken.store = secrets.store
        let defaults = try suite()
        defaults.set("abc.access", forKey: JEVAccessToken.clientIDKey)
        for _ in 0..<10 {
            XCTAssertEqual(JEVAccessToken.load(defaults: defaults)?.clientSecret, "s3cret")
        }
        XCTAssertEqual(secrets.reads, 1)
    }

    /// Changer d'identifiant retire l'ancien élément ; un refus du trousseau est dit.
    func testSaveReplacesTheOldItemAndReportsRefusal() throws {
        let secrets = MemorySecrets()
        JEVAccessToken.store = secrets.store
        let defaults = try suite()
        XCTAssertTrue(JEVAccessToken.save(clientID: "ancien.access", secret: "s1", defaults: defaults))
        XCTAssertTrue(JEVAccessToken.save(clientID: "nouveau.access", secret: "s2", defaults: defaults))
        XCTAssertEqual(secrets.items, ["nouveau.access": "s2"])
        XCTAssertEqual(JEVAccessToken.load(defaults: defaults)?.clientSecret, "s2")
        XCTAssertEqual(secrets.reads, 0, "le secret enregistré est gardé en mémoire")

        secrets.refuses = true
        XCTAssertFalse(JEVAccessToken.save(clientID: "nouveau.access", secret: "s3", defaults: defaults))
    }

    /// Une lecture refusée (trousseau verrouillé, invite refusée) n'est pas
    /// gardée comme « pas de secret » : la demande suivante relit (ai-H4).
    func testRefusedReadIsRetriedAtTheNextRequest() throws {
        let secrets = MemorySecrets()
        secrets.items["abc.access"] = "s3cret"
        secrets.refusesReads = true
        JEVAccessToken.store = secrets.store
        let defaults = try suite()
        defaults.set("abc.access", forKey: JEVAccessToken.clientIDKey)
        XCTAssertNil(JEVAccessToken.load(defaults: defaults))
        secrets.refusesReads = false
        XCTAssertEqual(JEVAccessToken.load(defaults: defaults)?.clientSecret, "s3cret")
        XCTAssertEqual(JEVAccessToken.load(defaults: defaults)?.clientSecret, "s3cret")
        XCTAssertEqual(secrets.reads, 2, "un secret lu est gardé, un refus ne l'est pas")
    }

    /// Secret refusé : la demande ne part pas sans jeton, le refus est dit
    /// (barre, rangement, formules) ; la demande suivante relit le trousseau.
    func testRefusedReadStopsTheRequestAndSaysWhy() async throws {
        let secrets = MemorySecrets()
        secrets.items["abc.access"] = "s3cret"
        secrets.refusesReads = true
        JEVAccessToken.store = secrets.store
        let defaults = try suite()
        defaults.set("abc.access", forKey: JEVAccessToken.clientIDKey)
        defaults.set("http://test.local:8096", forKey: AISettingsKeys.jevURL)

        let refused = try XCTUnwrap(JEVClient.config(defaults: defaults))
        XCTAssertNil(refused.access)
        XCTAssertEqual(refused.accessRefusal, JEVAccessToken.readRefusedMessage)
        let transport = RecordingJEVTransport(data: jevJSON([["decision": ["mode": "timer"]]]))
        let routed = await ModeRoutingFeature().route(question: "minuteur 5 minutes", noteKeyword: nil, config: refused,
                                                      transport: transport, local: { _ in nil })
        XCTAssertFalse(transport.called, "rien ne part sans le jeton")
        XCTAssertEqual(routed.echec, JEVAccessToken.readRefusedMessage)
        let formula = await FormulaDraftFeature(onDevice: .unavailable).draft(question: "aire d'un carré de côté 2",
                                                                              config: refused, transport: transport)
        guard case let .erreur(message) = formula else { return XCTFail("attendu : erreur") }
        XCTAssertEqual(message, JEVAccessToken.readRefusedMessage)
        XCTAssertFalse(transport.called)
        XCTAssertTrue(JEVAccessToken.readSecret(clientID: "abc.access").refused)

        secrets.refusesReads = false
        let config = try XCTUnwrap(JEVClient.config(defaults: defaults))
        XCTAssertNil(config.accessRefusal)
        _ = await ModeRoutingFeature().route(question: "minuteur 5 minutes", noteKeyword: nil, config: config,
                                             transport: transport, local: { _ in nil })
        XCTAssertEqual(transport.headers["CF-Access-Client-Secret"], "s3cret")
    }
}
