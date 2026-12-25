import XCTest
@testable import AlphaNote

/// Ce qui part vers JEV, champ par champ, pour chaque fonction qui lui parle :
/// la barre de commande (classement, puis formule), « Ranger avec JEV » et
/// « Tester le serveur ». Le contenu des notes ne part que pour le rangement
/// demandé (titre et début des notes sans thème), jamais celui d'une note
/// sécurisée, jamais un texte pas encore enregistré, jamais ailleurs. Faux
/// transport, base en mémoire : aucun réseau. Mêmes cas que
/// JEVPayloadLeakTest.kt (Android).
@MainActor
final class JEVPayloadLeakTests: XCTestCase {
    private var store: NoteStore!
    private let serverURL = "http://jev.local:8096"

    /// Garde chaque requête et répond comme un serveur JEV.
    private final class RecordingTransport: JEVTransport, @unchecked Sendable {
        struct Request {
            let path: String
            let body: [String: Any]
        }

        private let lock = NSLock()
        private var recorded: [Request] = []
        let decision: [String: Any]

        init(decision: [String: Any]) { self.decision = decision }

        var requests: [Request] { lock.withLock { recorded } }

        func post(url: URL, body: Data, delaiMs: Int, headers: [String: String]) async throws -> Data {
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            lock.withLock { recorded.append(Request(path: url.path, body: json)) }
            if url.path == "/v1/chat/completions" {
                return try JSONSerialization.data(withJSONObject: [
                    "model": "/models/test.gguf",
                    "choices": [["message": ["role": "assistant", "content": #"{"lignes": ["aire: 2^2 ="]}"#]]]
                ])
            }
            let contexts = json["contexts"] as? [Any] ?? []
            return try JSONSerialization.data(withJSONObject: ["results": contexts.map { _ in ["decision": decision] }])
        }
    }

    override func setUp() async throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: AISettingsKeys.enabled)
        defaults.set(serverURL, forKey: AISettingsKeys.jevURL)
        defaults.set(false, forKey: AISettingsKeys.formulaDraftEnabled)
        // Pas d'identifiant : aucune lecture du trousseau.
        defaults.removeObject(forKey: JEVAccessToken.clientIDKey)
        JEVReachability.forget()
        store = NoteStore()
        store.loadNotes()
    }

    override func tearDown() async throws {
        let defaults = UserDefaults.standard
        for key in [AISettingsKeys.enabled, AISettingsKeys.jevURL, AISettingsKeys.formulaDraftEnabled, AISettingsKeys.formulaEngine,
                    AISettingsKeys.sendUnrecognisedToJEV, AISettingsKeys.writingEnabled] {
            defaults.removeObject(forKey: key)
        }
        JEVReachability.forget()
    }

    // MARK: - Outils

    /// Toutes les chaînes d'un corps JSON, clés comprises.
    private func strings(in value: Any) -> [String] {
        switch value {
        case let text as String: return [text]
        case let array as [Any]: return array.flatMap(strings(in:))
        case let object as [String: Any]: return object.keys + object.values.flatMap(strings(in:))
        default: return []
        }
    }

    private func assertNothingLeaks(_ requests: [RecordingTransport.Request], _ secrets: [String],
                                    file: StaticString = #filePath, line: UInt = #line) {
        for request in requests {
            for text in strings(in: request.body) {
                for secret in secrets where text.contains(secret) {
                    XCTFail("« \(secret) » est parti vers \(request.path)", file: file, line: line)
                }
            }
        }
    }

    /// Corps de /v1/decision : exactement instructions, schéma, fragments et température.
    private func assertDecisionBody(_ body: [String: Any], instructions: String, field: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(body.keys.sorted(), ["contexts", "instructions", "schema", "temperature"], file: file, line: line)
        XCTAssertEqual(body["instructions"] as? String, instructions, file: file, line: line)
        XCTAssertEqual((body["schema"] as? [String: Any])?.keys.sorted(), [field], file: file, line: line)
        XCTAssertEqual(body["temperature"] as? Double, 1, file: file, line: line)
    }

    /// Corps de /v1/chat/completions : la consigne fixe et la demande, rien d'autre.
    private func assertChatBody(_ body: [String: Any], question: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(body.keys.sorted(), ["max_tokens", "messages", "temperature"], file: file, line: line)
        let messages = body["messages"] as? [[String: String]]
        XCTAssertEqual(messages, [["role": "system", "content": FormulaDraftFeature.systemPrompt],
                                  ["role": "user", "content": question]], file: file, line: line)
    }

    private func contexts(_ request: RecordingTransport.Request) -> [String] {
        request.body["contexts"] as? [String] ?? []
    }

    /// Notes qu'aucune demande de la barre n'envoie : une autre note, une note
    /// sécurisée (ici gardée en mémoire, sans coffre ouvert).
    private let privateNotes = ["Compte bancaire identifiant ABC-123", "vault: Banque\ncode 9876"]
    private let privateWords = ["ABC-123", "9876", "Banque"]

    // MARK: - Barre de commande

    /// Une demande de la barre lit le secret du jeton une seule fois, même
    /// quand le trousseau refuse (le refus n'est pas gardé) : avant, le
    /// classement, `hasDrafter` puis la rédaction de la formule relisaient
    /// chacun (trois invites du trousseau) (w5-s3). Rien ne part sans le jeton.
    func testBarRequestReadsTheKeychainOnce() async throws {
        final class Reads: @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            func add() { lock.withLock { count += 1 } }
            var value: Int { lock.withLock { count } }
        }
        let reads = Reads()
        JEVAccessToken.store = JEVAccessToken.SecretStore(
            read: { _ in reads.add(); throw KeychainServiceError.osStatus(-25293) },
            write: { _, _ in }, delete: { _ in })
        let defaults = UserDefaults.standard
        defaults.set("abc.access", forKey: JEVAccessToken.clientIDKey)
        defaults.set(true, forKey: AISettingsKeys.formulaDraftEnabled)
        defaults.set(FormulaDraftFeature.Engine.server.rawValue, forKey: AISettingsKeys.formulaEngine)
        defer {
            defaults.removeObject(forKey: JEVAccessToken.clientIDKey)
            JEVAccessToken.store = .keychain
        }
        _ = try XCTUnwrap(store.addNote(content: "Calculs"))
        let transport = RecordingTransport(decision: ["mode": "math"])
        store.aiStore = AIStore(noteStore: store, formulas: FormulaDraftFeature(onDevice: .unavailable), transport: transport)

        await store.aiStore.routeQuestion("calcule l'aire d'un carré de côté 2")

        XCTAssertEqual(store.lastRoute?.mode, .math, "la rédaction de la formule est bien tentée")
        XCTAssertEqual(reads.value, 1, "une lecture du trousseau par demande")
        XCTAssertTrue(transport.requests.isEmpty, "rien ne part sans le jeton")
        XCTAssertTrue(store.aiStatusMessage?.contains(JEVAccessToken.readRefusedMessage) == true, "\(store.aiStatusMessage ?? "")")

        // La demande suivante relit (un refus n'est jamais gardé).
        await store.aiStore.routeQuestion("calcule l'aire d'un carré de côté 3")
        XCTAssertEqual(reads.value, 2)
    }

    /// Seule la demande envoyée part, et seulement une demande non reconnue
    /// avec le réglage « Envoyer à JEV les demandes non reconnues » : ni la
    /// note ouverte, ni le texte tapé pas encore enregistré, ni les autres
    /// notes, ni la Boîte de réception.
    func testBarRequestSendsOnlyTheSubmittedQuestion() async throws {
        UserDefaults.standard.set(true, forKey: AISettingsKeys.sendUnrecognisedToJEV)
        for content in privateNotes { _ = store.addNote(content: content) }
        _ = store.addNote(content: "Boîte de réception\n\nidée secrète INBOX-7")
        var current = try XCTUnwrap(store.addNote(content: "Réunion lundi\nBudget confidentiel"))
        current.content += "\nbrouillon pas encore enregistré QQ-42"
        store.edit(current)
        let transport = RecordingTransport(decision: ["mode": "timer"])
        store.aiStore = AIStore(noteStore: store, transport: transport, localClassifier: { _ in nil })

        await store.aiStore.routeQuestion("  appeler le garagiste ")

        let sent = transport.requests
        XCTAssertEqual(sent.map(\.path), ["/v1/decision"])
        assertDecisionBody(sent[0].body, instructions: ModeRoutingFeature.instructions, field: "mode")
        XCTAssertEqual(contexts(sent[0]), ["appeler le garagiste"])
        assertNothingLeaks(sent, privateWords + ["Réunion lundi", "Budget confidentiel", "QQ-42", "INBOX-7"])
        XCTAssertEqual(store.aiStore.lastAction?.suggestion, AIStore.Suggestion(mode: .timer, source: .jev))
    }

    /// Décision 5 : sans le réglage, une demande non reconnue ne part pas.
    /// Décisions 1 et 15 : une demande reconnue par une règle (un lien seul
    /// compris) ne part jamais, même avec le réglage.
    func testRulesAndUnrecognisedRequestsStayOnTheDevice() async throws {
        _ = try XCTUnwrap(store.addNote(content: "Idées"))
        let transport = RecordingTransport(decision: ["mode": "list"])
        store.aiStore = AIStore(noteStore: store, transport: transport, localClassifier: { _ in nil })

        await store.aiStore.routeQuestion("appeler le garagiste")
        XCTAssertTrue(transport.requests.isEmpty, "réglage désactivé par défaut")

        UserDefaults.standard.set(true, forKey: AISettingsKeys.sendUnrecognisedToJEV)
        for question in ["minuteur 5 minutes", "courses : pain, lait", "12 km to mi", "passe cette note en code",
                         "https://cuisine.invalid/tarte"] {
            store.aiStore = AIStore(noteStore: store, transport: transport, localClassifier: { _ in
                XCTFail("aucun modèle quand une règle décide : \(question)"); return nil
            })
            await store.aiStore.routeQuestion(question)
            XCTAssertTrue(transport.requests.isEmpty, question)
        }
    }

    /// Depuis une note sécurisée, même la demande ne part pas.
    func testBarRequestFromAVaultNoteSendsNothing() async throws {
        let vault = try XCTUnwrap(store.addNote(content: "vault: Banque\ncode 9876"))
        XCTAssertEqual(store.currentNote?.id, vault.id)
        XCTAssertEqual(store.currentNote?.isVault, true)
        let transport = RecordingTransport(decision: ["mode": "timer"])
        store.aiStore = AIStore(noteStore: store, transport: transport)

        await store.aiStore.routeQuestion("minuteur 5 minutes")

        XCTAssertTrue(transport.requests.isEmpty)
    }

    /// Classée calcul, une formule en mots est rédigée par le serveur : il
    /// reçoit la consigne fixe et la demande, jamais la note.
    func testFormulaRequestSendsOnlyTheQuestion() async throws {
        UserDefaults.standard.set(true, forKey: AISettingsKeys.formulaDraftEnabled)
        UserDefaults.standard.set(FormulaDraftFeature.Engine.server.rawValue, forKey: AISettingsKeys.formulaEngine)
        for content in privateNotes { _ = store.addNote(content: content) }
        _ = try XCTUnwrap(store.addNote(content: "Notes de chantier PRIV-88"))
        let transport = RecordingTransport(decision: ["mode": "math"])
        store.aiStore = AIStore(noteStore: store, formulas: FormulaDraftFeature(onDevice: .unavailable), transport: transport)

        // Reconnue par la règle des calculs : pas de classement, la formule seule part.
        let question = "calcule l'aire d'un carré de côté 2"
        await store.aiStore.routeQuestion(question)

        let sent = transport.requests
        XCTAssertEqual(sent.map(\.path), ["/v1/chat/completions"])
        assertChatBody(sent[0].body, question: question)
        XCTAssertEqual(sent[0].body["temperature"] as? Int, 0)
        XCTAssertEqual(sent[0].body["max_tokens"] as? Int, 4_000)
        assertNothingLeaks(sent, privateWords + ["PRIV-88", "chantier"])
    }

    // MARK: - Rédaction (décision 11)

    /// « traduis en anglais » rédigé par le serveur : il reçoit la consigne
    /// fixe et le texte utile de la note de la demande, rien d'autre — ni les
    /// autres notes, ni l'en-tête, ni les lignes de rappel ou de thème.
    func testWritingSendsOnlyTheNoteTextAndTheFixedPrompt() async throws {
        for content in privateNotes { _ = store.addNote(content: content) }
        _ = store.addNote(content: "Notes de chantier PRIV-88")
        _ = try XCTUnwrap(store.addNote(content: "list: Courses\n* pain\n* lait\nrappel 2030-01-01 09:00 : notification\nthème : Cuisine"))
        let transport = RecordingTransport(decision: ["mode": "plain"])
        store.aiStore = AIStore(noteStore: store, writer: WritingFeature(onDevice: .unavailable), transport: transport,
                                localClassifier: { _ in nil })

        let result = await store.aiStore.routeQuestion("traduis cette note en anglais")
        await store.aiStore.writingTask?.value

        XCTAssertEqual(result, .previewing)
        let sent = transport.requests
        XCTAssertEqual(sent.map(\.path), ["/v1/chat/completions"])
        XCTAssertEqual(sent[0].body.keys.sorted(), ["max_tokens", "messages", "temperature"])
        XCTAssertEqual(sent[0].body["messages"] as? [[String: String]], [
            ["role": "system", "content": WritingRequest(action: .translate(language: "anglais")).instructions],
            ["role": "user", "content": "* pain\n* lait"]
        ])
        XCTAssertEqual(sent[0].body["temperature"] as? Int, 0)
        XCTAssertEqual(sent[0].body["max_tokens"] as? Int, WritingFeature.maxTokens)
        assertNothingLeaks(sent, privateWords + ["PRIV-88", "Courses", "rappel", "Cuisine", "traduis cette note"])
    }

    /// Chaque action envoie, en message système, exactement la consigne que
    /// Réglages › IA montre (variables remplacées), et la note en message utilisateur.
    func testEveryWritingActionSendsItsShownPrompt() async throws {
        let shown = Dictionary(uniqueKeysWithValues: WritingRequest.promptsForSettings.map { ($0.title, $0.prompt) })
        let cases: [(String, String)] = [
            ("traduis en anglais", shown["Traduire"]!.replacingOccurrences(of: "{langue}", with: "anglais")),
            ("résume", shown["Résumer"]!.replacingOccurrences(of: "{forme}", with: WritingRequest.summaryFreeForm)),
            ("résumé en 3 points", shown["Résumer"]!.replacingOccurrences(
                of: "{forme}", with: WritingRequest.summaryPointsForm.replacingOccurrences(of: "{n}", with: "3"))),
            ("réécris plus court", shown["Réécrire"]!.replacingOccurrences(of: "{style}", with: "en plus court")),
            ("réécris plus formel", shown["Réécrire"]!.replacingOccurrences(of: "{style}", with: "dans un style plus formel")),
            ("réécris plus simple", shown["Réécrire"]!.replacingOccurrences(of: "{style}", with: "en plus simple")),
            ("reformule", shown["Réécrire"]!.replacingOccurrences(of: "{style}", with: "en plus clair")),
            ("corrige les fautes", shown["Corriger"]!)
        ]
        _ = try XCTUnwrap(store.addNote(content: "Texte de la note"))
        for (question, prompt) in cases {
            let transport = RecordingTransport(decision: ["mode": "plain"])
            store.aiStore = AIStore(noteStore: store, writer: WritingFeature(onDevice: .unavailable), transport: transport,
                                    localClassifier: { _ in nil })
            await store.aiStore.routeQuestion(question)
            await store.aiStore.writingTask?.value
            store.cancelWriting()
            XCTAssertEqual(transport.requests.count, 1, question)
            XCTAssertEqual(transport.requests.first?.body["messages"] as? [[String: String]],
                           [["role": "system", "content": prompt], ["role": "user", "content": "Texte de la note"]], question)
        }
    }

    /// IA coupée, ou sans adresse de serveur : rien ne part (sans Apple
    /// Intelligence, la barre dit qu'aucun moteur n'est disponible). Une note
    /// du coffre n'est jamais lue.
    func testWritingSendsNothingWithoutServerOrFromTheVault() async throws {
        _ = try XCTUnwrap(store.addNote(content: "Texte à traduire SECRET-1"))
        let transport = RecordingTransport(decision: ["mode": "plain"])
        store.aiStore = AIStore(noteStore: store, writer: WritingFeature(onDevice: .unavailable), transport: transport)

        UserDefaults.standard.set(false, forKey: AISettingsKeys.enabled)
        let r1 = await store.aiStore.routeQuestion("traduis en anglais")
        XCTAssertEqual(r1, .unchanged)
        XCTAssertEqual(store.aiStatusMessage, WritingFeature.noEngineMessage)

        UserDefaults.standard.set(true, forKey: AISettingsKeys.enabled)
        UserDefaults.standard.set("", forKey: AISettingsKeys.jevURL)
        let r2 = await store.aiStore.routeQuestion("résume")
        XCTAssertEqual(r2, .unchanged)

        UserDefaults.standard.set(serverURL, forKey: AISettingsKeys.jevURL)
        _ = try XCTUnwrap(store.addNote(content: "vault: Banque\ncode 9876"))
        XCTAssertEqual(store.currentNote?.isVault, true)
        let r3 = await store.aiStore.routeQuestion("résume")
        XCTAssertEqual(r3, .unchanged)

        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertNil(store.writingPreview)
    }

    // MARK: - Ranger avec JEV

    /// Seules les notes sans rayon partent, et d'elles seulement le titre et le
    /// début du texte utile : ni note sécurisée, ni note rangée ou proposée, ni
    /// note à donnée sensible, ni note supprimée, ni pièce jointe, ni texte au-delà de l'extrait.
    func testShelfClassificationSendsOnlyTheDocumentedExcerpts() async throws {
        _ = store.addNote(content: "Tarte P-31 aux pommes\nfarine, beurre, sucre")  // proposée : Cuisine
        _ = store.addNote(content: "Box du salon\nmdp : Soleil-K-88")
        let plain = try XCTUnwrap(store.addNote(content: "Rappeler Jeanne demain matin"))
        let long = try XCTUnwrap(store.addNote(content: "Journal de bord\n" + String(repeating: "a", count: ThemeClassificationFeature.excerptLength) + " FIN-AU-DELA"))
        let photo = try XCTUnwrap(store.addNote(content: "Photo du devis\n![image](att:devis-T-12.jpg)"))
        let archived = try XCTUnwrap(store.addNote(content: "Archivée mais à ranger"))
        store.archiveNote(try XCTUnwrap(store.notes.first { $0.id == archived.id }))
        _ = store.addNote(content: "Déjà rangée R-55\nthème : Cuisine")
        _ = store.addNote(content: "vault: Banque\ncode 9876")
        let deleted = try XCTUnwrap(store.addNote(content: "Supprimée S-77 pour de bon"))
        Note.delete(deleted)  // en base seulement : aucun dossier de pièces jointes touché
        store.loadNotes()

        let candidates = ThemeClassificationFeature.candidates(store.notes + store.archivedNotes, themes: ThemeSorter.assign((store.notes + store.archivedNotes).filter { !$0.isVault }.map {
            ThemeSorter.Item(uuid: $0.uuid, title: $0.title, content: $0.content, keyword: $0.keyword, shelf: $0.shelf)
        }))
        XCTAssertEqual(Set(candidates.map(\.uuid)), Set([plain, long, photo, archived].map(\.uuid)))
        let expected = candidates.map(ThemeClassificationFeature.fragment(for:))

        let transport = RecordingTransport(decision: ["rayon": "cuisine"])
        await store.classifyWithJEV(transport: transport)

        let sent = transport.requests
        XCTAssertFalse(sent.isEmpty)
        for request in sent {
            XCTAssertEqual(request.path, "/v1/decision")
            assertDecisionBody(request.body, instructions: ThemeClassificationFeature.instructions, field: "rayon")
        }
        XCTAssertEqual(sent.flatMap(contexts).sorted(), expected.sorted())
        for context in sent.flatMap(contexts) {
            XCTAssertLessThanOrEqual(context.count, ThemeClassificationFeature.excerptLength + 1)
            XCTAssertFalse(context.contains("thème :"), context)
        }
        assertNothingLeaks(sent, privateWords + ["R-55", "S-77", "P-31", "K-88", "FIN-AU-DELA", "att:", "T-12"])
    }

    // MARK: - Tester le serveur

    /// Le test du serveur envoie ses propres phrases, jamais une note.
    func testServerProbeSendsOnlyItsFixedSentences() async throws {
        for content in privateNotes { _ = store.addNote(content: content) }
        let config = JEVConfig(url: serverURL, delaiMs: 1_000)
        let transport = RecordingTransport(decision: ["mode": "timer"])

        let decision = await JEVServerProbe.decision(config: config, transport: transport)
        let formula = await JEVServerProbe.formula(config: config, transport: transport)

        XCTAssertTrue(decision.ok, decision.message)
        XCTAssertTrue(formula.ok, formula.message)
        let sent = transport.requests
        XCTAssertEqual(sent.map(\.path), ["/v1/decision", "/v1/chat/completions"])
        assertDecisionBody(sent[0].body, instructions: ModeRoutingFeature.instructions, field: "mode")
        XCTAssertEqual(contexts(sent[0]), [JEVServerProbe.decisionFragment])
        assertChatBody(sent[1].body, question: JEVServerProbe.formulaQuestion)
        assertNothingLeaks(sent, privateWords)
    }
}
