import XCTest
@testable import AlphaNote

/// Lot D, décision 11 : traduire, résumer, réécrire, corriger la note de la
/// demande ⌘K. La règle est du code ; le moteur (Apple Intelligence d'abord,
/// JEV ensuite) est remplacé par des faux ; rien n'est écrit sans un choix
/// dans l'aperçu, et l'écriture s'annule. Mêmes cas qu'Android (WritingFeatureTest.kt).
@MainActor
final class WritingFeatureTests: XCTestCase {
    private var store: NoteStore!

    /// Répond comme un serveur JEV de chat et garde chaque requête.
    private final class ChatTransport: JEVTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var bodies: [[String: Any]] = []
        let reply: String
        let finishReason: String

        init(reply: String, finishReason: String = "stop") { self.reply = reply; self.finishReason = finishReason }

        var requests: [[String: Any]] { lock.withLock { bodies } }

        func post(url: URL, body: Data, delaiMs: Int, headers: [String: String]) async throws -> Data {
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            lock.withLock { bodies.append(json) }
            return try JSONSerialization.data(withJSONObject: [
                "model": "/models/qwen.gguf",
                "choices": [["message": ["role": "assistant", "content": reply], "finish_reason": finishReason]]
            ])
        }
    }

    private struct FailingTransport: JEVTransport {
        let error: Error
        func post(url: URL, body: Data, delaiMs: Int, headers: [String: String]) async throws -> Data { throw error }
    }

    private static func device(_ reply: String, calls: Calls? = nil) -> WritingFeature.OnDeviceWriter {
        WritingFeature.OnDeviceWriter(name: "Apple Intelligence", isAvailable: { true }, write: { instructions, text in
            calls?.add(instructions, text)
            return .ok(reply)
        })
    }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [(String, String)] = []
        func add(_ instructions: String, _ text: String) { lock.withLock { items.append((instructions, text)) } }
        var all: [(String, String)] { lock.withLock { items } }
    }

    override func setUp() async throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        let defaults = UserDefaults.standard
        defaults.set(false, forKey: AISettingsKeys.enabled)
        defaults.removeObject(forKey: AISettingsKeys.writingEnabled)
        defaults.removeObject(forKey: AISettingsKeys.formulaEngine)
        defaults.removeObject(forKey: JEVAccessToken.clientIDKey)
        JEVReachability.forget()
        store = NoteStore()
        store.loadNotes()
    }

    override func tearDown() async throws {
        let defaults = UserDefaults.standard
        for key in [AISettingsKeys.enabled, AISettingsKeys.jevURL, AISettingsKeys.writingEnabled, AISettingsKeys.formulaEngine] {
            defaults.removeObject(forKey: key)
        }
        JEVReachability.forget()
    }

    private func use(_ writer: WritingFeature.OnDeviceWriter, transport: JEVTransport = ChatTransport(reply: "")) {
        store.aiStore = AIStore(noteStore: store, formulas: FormulaDraftFeature(onDevice: .unavailable),
                                writer: WritingFeature(onDevice: writer), transport: transport,
                                localClassifier: { _ in XCTFail("aucun modèle ne classe une demande de rédaction"); return nil })
    }

    private func content(of note: Note) -> String? {
        note.id.flatMap { Note.fetchByID($0)?.content }
    }

    private func ready() async throws -> AIStore.WritingPreview {
        await store.aiStore.writingTask?.value
        let preview = try XCTUnwrap(store.writingPreview)
        guard case .ready = preview.state else {
            XCTFail("aperçu pas prêt : \(preview.state)")
            return preview
        }
        return preview
    }

    // MARK: - Règle

    func testParse() {
        for sentence in ["je dois traduire le contrat", "traduis le contrat pour Marc", "traduis en klingon",
                         "résumé de la réunion de lundi", "corrige le devis de Marc", "réécrire le chapitre 3"] {
            XCTAssertNil(WritingRequest.parse(sentence), sentence)
            XCTAssertNotEqual(CommandRule.match(sentence), .writing, sentence)
        }
        XCTAssertEqual(CommandRule.match("résumé en 3 points"), .writing, "pas un calcul")
    }

    /// La pastille dit « RÉDIGER ? » pour une demande de rédaction (pas « TEXTE ? »).
    func testPill() {
        XCTAssertEqual(CommandRule.pillText(for: CommandRule.match("traduis en anglais")), "RÉDIGER ?")
        XCTAssertEqual(CommandRule.pillText(for: nil), "BOÎTE ?")
        XCTAssertEqual(CommandRule.pillText(for: .math), "\(NoteMode.math.label) ?")
    }

    /// Ce que Réglages › IA montre, variables remplacées, est mot pour mot la consigne envoyée.
    func testShownPromptsAreTheSentPrompts() {
        let shown = Dictionary(uniqueKeysWithValues: WritingRequest.promptsForSettings.map { ($0.title, $0.prompt) })
        XCTAssertEqual(Set(shown.keys), ["Corriger", "Réécrire", "Résumer", "Traduire"])
        XCTAssertEqual(shown["Traduire"]!.replacingOccurrences(of: "{langue}", with: "anglais"),
                       WritingRequest(action: .translate(language: "anglais")).instructions)
        XCTAssertEqual(shown["Résumer"]!.replacingOccurrences(of: "{forme}", with: WritingRequest.summaryFreeForm),
                       WritingRequest(action: .summarize(points: nil)).instructions)
        XCTAssertEqual(shown["Résumer"]!.replacingOccurrences(of: "{forme}", with: WritingRequest.summaryPointsForm.replacingOccurrences(of: "{n}", with: "3")),
                       WritingRequest(action: .summarize(points: 3)).instructions)
        for style in WritingRequest.Style.allCases {
            XCTAssertEqual(shown["Réécrire"]!.replacingOccurrences(of: "{style}", with: style.instruction),
                           WritingRequest(action: .rewrite(style)).instructions)
        }
        XCTAssertEqual(shown["Corriger"], WritingRequest(action: .correct).instructions)
        XCTAssertTrue(WritingRequest.promptsForSettings.allSatisfy { $0.variables == nil || $0.variables!.contains("{") })
    }

    // MARK: - Cas partagés avec Android (docs/vectors/writing-v1.json)

    private func vectors() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/writing-v1.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private static func actionKey(_ action: WritingRequest.Action?) -> String? {
        switch action {
        case nil: return nil
        case let .translate(language)?: return "translate:\(language)"
        case let .summarize(points)?: return points.map { "summarize:\($0)" } ?? "summarize"
        case let .rewrite(style)?: return "rewrite:\(style.rawValue)"
        case .correct?: return "correct"
        }
    }

    private static func request(_ key: String) -> WritingRequest {
        let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
        switch parts[0] {
        case "translate": return WritingRequest(action: .translate(language: parts[1]))
        case "summarize": return WritingRequest(action: .summarize(points: parts.count > 1 ? Int(parts[1]) : nil))
        case "rewrite": return WritingRequest(action: .rewrite(WritingRequest.Style(rawValue: parts[1])!))
        default: return WritingRequest(action: .correct)
        }
    }

    func testSharedVectors() throws {
        let root = try vectors()
        var failures: [String] = []

        let templates = try XCTUnwrap(root["templates"] as? [String: Any])
        XCTAssertEqual(templates["translate"] as? String, WritingRequest.translatePrompt)
        XCTAssertEqual(templates["summarize"] as? String, WritingRequest.summarizePrompt)
        XCTAssertEqual(templates["rewrite"] as? String, WritingRequest.rewritePrompt)
        XCTAssertEqual(templates["correct"] as? String, WritingRequest.correctPrompt)
        XCTAssertEqual(templates["summaryPointsForm"] as? String, WritingRequest.summaryPointsForm)
        XCTAssertEqual(templates["summaryFreeForm"] as? String, WritingRequest.summaryFreeForm)
        for (key, prompt) in try XCTUnwrap(root["prompts"] as? [String: String]) where Self.request(key).instructions != prompt {
            failures.append("consigne \(key)")
        }

        for item in try XCTUnwrap(root["parse"] as? [[String: Any]]) {
            let question = try XCTUnwrap(item["question"] as? String)
            let got = Self.actionKey(WritingRequest.parse(question)?.action)
            if got != item["action"] as? String { failures.append("parse « \(question) » → \(got ?? "null")") }
        }
        for item in try XCTUnwrap(root["sent"] as? [[String: String]]) {
            let content = item["content"]!
            let got = WritingFeature.parts(of: content, keyword: Note(content: content).keyword).text
            if got != item["sent"] { failures.append("sent \(content.debugDescription) → \(got.debugDescription)") }
        }
        for item in try XCTUnwrap(root["results"] as? [[String: Any]]) {
            let raw = try XCTUnwrap(item["raw"] as? String)
            let input = try XCTUnwrap(item["input"] as? String)
            var got: String?
            if case let .ok(shown) = WritingFeature.shown(raw, input: input) { got = shown }
            if got != item["shown"] as? String { failures.append("result \(raw.debugDescription) → \(got.debugDescription)") }
        }
        for item in try XCTUnwrap(root["replace"] as? [[String: String]]) {
            let content = item["content"]!
            let got = WritingFeature.replaced(content: content, keyword: Note(content: content).keyword, with: item["shown"]!)
            if got != item["written"] { failures.append("replace \(content.debugDescription) → \(got.debugDescription)") }
        }
        for item in try XCTUnwrap(root["insert"] as? [[String: String]]) {
            let got = WritingFeature.inserted(content: item["content"]!, adding: item["shown"]!)
            if got != item["written"] { failures.append("insert \(item["content"]!.debugDescription) → \(got.debugDescription)") }
        }
        for item in try XCTUnwrap(root["limit"] as? [[String: Any]]) {
            let text = String(repeating: try XCTUnwrap(item["repeat"] as? String), count: try XCTUnwrap(item["count"] as? Int))
            let refused = WritingFeature.inputRefusal(text) != nil
            if refused != item["refused"] as? Bool { failures.append("limit \(item)") }
        }
        XCTAssertEqual(failures, [])
    }

    func testNumbersInMessagesAreGrouped() {
        let message = WritingFeature.inputRefusal(String(repeating: "a", count: 8_005))
        XCTAssertEqual(message, "La note fait 8\u{00A0}005 caractères : la rédaction en accepte 8\u{00A0}000 au plus. Rien n'est envoyé.")
    }

    func testModeChangeIsRefusedAtWriteTime() {
        // Garde-fou final : même un texte non désamorcé ne change pas le mode.
        XCTAssertNil(WritingFeature.replaced(content: "Bonjour", keyword: "", with: "vault\nx"))
        XCTAssertNil(WritingFeature.inserted(content: "", adding: "timer\ncountdown 5:00"))
        XCTAssertEqual(WritingFeature.replaced(content: "Bonjour", keyword: "", with: "— vault\nx"), "— vault\nx")
    }

    func testInputLimitRefusesWithoutSending() async {
        let transport = ChatTransport(reply: "x")
        let calls = Calls()
        let long = String(repeating: "a", count: WritingFeature.maxInputCharacters + 1)
        let outcome = await WritingFeature(onDevice: Self.device("x", calls: calls))
            .write(WritingRequest(action: .correct), text: long,
                   server: JEVConfig(url: "http://jev.local:8096", delaiMs: 1000, access: nil), engine: .device, transport: transport)
        guard case let .failed(message) = outcome else { return XCTFail("refus attendu") }
        XCTAssertTrue(message.contains("au plus"), message)
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertTrue(calls.all.isEmpty)
    }

    // MARK: - Moteurs

    func testEngineOrderFollowsTheFormulaSetting() async {
        let server = JEVConfig(url: "http://jev.local:8096", delaiMs: 1000, access: nil)
        let request = WritingRequest(action: .translate(language: "anglais"))
        let transport = ChatTransport(reply: "<think>…</think>Hello")
        let feature = WritingFeature(onDevice: Self.device("Hello (Apple)"))

        guard case let .ok(device) = await feature.write(request, text: "Bonjour", server: server, engine: .device, transport: transport)
        else { return XCTFail() }
        XCTAssertEqual(device.engine, .device)
        XCTAssertTrue(transport.requests.isEmpty, "l'appareil d'abord : rien ne part")

        // Serveur d'abord (choisi dans les réglages) : il reçoit la note directement.
        guard case let .ok(remote) = await feature.write(request, text: "Bonjour", server: server, engine: .server, transport: transport)
        else { return XCTFail() }
        XCTAssertEqual(remote, WritingFeature.Result(text: "Hello", engine: .server, model: "qwen.gguf"))
        XCTAssertEqual(remote.engineLabel, "Serveur JEV — qwen.gguf")
        XCTAssertEqual(transport.requests.count, 1)

        // L'appareil échoue : PAS de secours silencieux vers le serveur.
        let failing = WritingFeature(onDevice: .init(name: "Apple Intelligence", isAvailable: { true }, write: { _, _ in .erreur("trop long") }))
        let outcome = await failing.write(request, text: "Bonjour", server: server, engine: .device, transport: transport)
        XCTAssertEqual(outcome, .deviceFailed("trop long"))
        XCTAssertEqual(transport.requests.count, 1, "rien n'est parti au serveur sans « Envoyer au serveur JEV »")

        // Serveur d'abord en panne : l'appareil sert de secours (rien ne sort de plus).
        let broken = ChatTransport(reply: "")
        guard case let .ok(local) = await feature.write(request, text: "Bonjour", server: server, engine: .server, transport: broken)
        else { return XCTFail() }
        XCTAssertEqual(local.engine, .device)

        // Aucun moteur.
        let none = await WritingFeature(onDevice: .unavailable).write(request, text: "Bonjour", server: nil, engine: .device)
        XCTAssertEqual(none, .failed(WritingFeature.noEngineMessage))
    }

    /// Une réponse coupée (finish_reason length) ou faite de raisonnement seul n'est jamais écrite.
    func testTruncatedOrReasoningOnlyRepliesAreRefused() async {
        let server = JEVConfig(url: "http://jev.local:8096", delaiMs: 1000, access: nil)
        let request = WritingRequest(action: .correct)
        let truncated = ChatTransport(reply: "Hello wor", finishReason: "length")
        let outcome = await WritingFeature(onDevice: .unavailable).write(request, text: "Bonjour", config: server, transport: truncated)
        guard case let .erreur(message) = outcome else { return XCTFail() }
        XCTAssertEqual(message, WritingFeature.truncatedMessage)

        let thinking = ChatTransport(reply: "<think>je réfléchis encore")
        guard case let .erreur(second) = await WritingFeature(onDevice: .unavailable).write(request, text: "Bonjour", config: server, transport: thinking)
        else { return XCTFail() }
        XCTAssertEqual(second, WritingFeature.reasoningOnlyMessage)
    }

    /// Un délai dépassé ne met pas le serveur de côté (une longue note peut le prendre) ; une connexion refusée, si.
    func testTimeoutDoesNotMarkTheServerUnreachable() async {
        let server = JEVConfig(url: "http://jev.local:8096", delaiMs: 1000, access: nil)
        let request = WritingRequest(action: .correct)
        _ = await WritingFeature(onDevice: .unavailable).write(request, text: "Bonjour", config: server,
                                                                transport: FailingTransport(error: URLError(.timedOut)))
        XCTAssertNil(JEVReachability.recentFailure(url: server.url, serveur: "le serveur IA"))
        _ = await WritingFeature(onDevice: .unavailable).write(request, text: "Bonjour", config: server,
                                                                transport: FailingTransport(error: URLError(.cannotConnectToHost)))
        XCTAssertNotNil(JEVReachability.recentFailure(url: server.url, serveur: "le serveur IA"))
    }

    // MARK: - Barre, aperçu, annulation

    func testPreviewThenReplaceThenUndo() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Bonjour à tous\nrappel 2030-01-01 09:00 : notification"))
        let calls = Calls()
        use(Self.device("Hello everyone", calls: calls))

        let result = await store.aiStore.routeQuestion("traduis en anglais")
        XCTAssertEqual(result, .previewing)
        XCTAssertEqual(content(of: note), "Bonjour à tous\nrappel 2030-01-01 09:00 : notification", "rien n'est écrit avant le choix")
        let preview = try await ready()
        XCTAssertEqual(calls.all.map(\.1), ["Bonjour à tous"], "seul le texte utile part")
        XCTAssertEqual(calls.all.first?.0, WritingRequest(action: .translate(language: "anglais")).instructions)
        guard case let .ready(written) = preview.state else { return }
        XCTAssertEqual(written.engine.label, "Apple Intelligence (sur l'appareil)")

        store.applyWriting(.replace, expected: preview.id)
        XCTAssertNil(store.writingPreview)
        XCTAssertEqual(content(of: note), "Hello everyone\nrappel 2030-01-01 09:00 : notification")
        XCTAssertEqual(store.toast?.actions.last, .undoBarAction(try XCTUnwrap(store.aiStore.lastAction?.id)))

        store.undoBarAction()
        XCTAssertEqual(content(of: note), "Bonjour à tous\nrappel 2030-01-01 09:00 : notification")
    }

    func testInsertBelow() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Compte rendu\nlong texte"))
        use(Self.device("- point un"))
        await store.aiStore.routeQuestion("résumé en 3 points")
        let preview = try await ready()
        store.applyWriting(.insertBelow, expected: preview.id)
        XCTAssertEqual(content(of: note), "Compte rendu\nlong texte\n\n- point un")
    }

    func testReplaceRefusedWhenTheNoteChanged() async throws {
        var note = try XCTUnwrap(store.addNote(content: "Bonjour"))
        use(Self.device("Hello"))
        await store.aiStore.routeQuestion("traduis en anglais")
        let preview = try await ready()
        note.content = "Bonjour, et la suite tapée pendant l'attente"
        store.edit(note)

        store.applyWriting(.replace, expected: preview.id)
        XCTAssertEqual(content(of: note), "Bonjour, et la suite tapée pendant l'attente")
        XCTAssertNotNil(store.writingPreview?.notice, "l'aperçu reste ouvert et dit pourquoi")
        XCTAssertNil(store.aiStore.lastAction)
    }

    /// Le faux moteur respecte l'annulation comme le vrai : la demande est
    /// vraiment arrêtée (pas seulement ignorée), et rien n'est écrit.
    func testCancelDuringGenerationWritesNothing() async throws {
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func set() { lock.withLock { value = true } }
            var isSet: Bool { lock.withLock { value } }
        }
        let cancelled = Flag()
        let note = try XCTUnwrap(store.addNote(content: "Bonjour"))
        use(.init(name: "Apple Intelligence", isAvailable: { true }, write: { _, _ in
            do {
                try await Task.sleep(nanoseconds: 5_000_000_000)
            } catch {
                cancelled.set()
                return .erreur("Demande annulée.")
            }
            return .ok("Hello")
        }))
        await store.aiStore.routeQuestion("traduis en anglais")
        XCTAssertEqual(store.writingPreview?.state, .generating)
        let task = store.aiStore.writingTask
        try await Task.sleep(nanoseconds: 50_000_000)
        store.cancelWriting()
        await task?.value
        XCTAssertTrue(cancelled.isSet, "la rédaction a reçu l'annulation")
        XCTAssertNil(store.writingPreview, "la réponse tardive n'est pas montrée")
        XCTAssertEqual(content(of: note), "Bonjour")
    }

    /// Appareil d'abord, et il échoue : l'aperçu le dit et propose « Envoyer
    /// au serveur JEV ». Rien ne part avant ce choix ; après, la note seule part.
    func testServerFallbackNeedsConsent() async throws {
        let defaults = UserDefaults.standard
        defaults.set(true, forKey: AISettingsKeys.enabled)
        defaults.set("http://jev.local:8096", forKey: AISettingsKeys.jevURL)
        let note = try XCTUnwrap(store.addNote(content: "Bonjour"))
        let transport = ChatTransport(reply: "Hello")
        use(.init(name: "Apple Intelligence", isAvailable: { true }, write: { _, _ in .erreur("Texte trop long pour Apple Intelligence sur l'appareil.") }),
            transport: transport)

        await store.aiStore.routeQuestion("traduis en anglais")
        await store.aiStore.writingTask?.value
        let preview = try XCTUnwrap(store.writingPreview)
        XCTAssertEqual(preview.state, .deviceFailed("Texte trop long pour Apple Intelligence sur l'appareil."))
        XCTAssertTrue(transport.requests.isEmpty, "rien ne part au serveur sans le bouton")

        store.sendWritingToServer(expected: preview.id)
        XCTAssertEqual(store.writingPreview?.state, .generating)
        await store.aiStore.writingTask?.value
        XCTAssertEqual(transport.requests.count, 1)
        let messages = transport.requests[0]["messages"] as? [[String: String]]
        XCTAssertEqual(messages?.last, ["role": "user", "content": "Bonjour"])
        guard case let .ready(result)? = store.writingPreview?.state else { return XCTFail("aperçu pas prêt") }
        XCTAssertEqual(result.engine, .server)
        XCTAssertEqual(content(of: note), "Bonjour", "toujours rien d'écrit avant le choix")
    }

    /// La garde de la rédaction elle-même (sans passer par celle de la barre) : une note du coffre n'est jamais lue.
    func testStartWritingRefusesAVaultNote() async throws {
        let calls = Calls()
        let vault = try XCTUnwrap(store.addNote(content: "vault: Banque\ncode 9876"))
        use(Self.device("x", calls: calls))
        let result = store.aiStore.startWriting("résume", noteID: try XCTUnwrap(vault.id))
        XCTAssertEqual(result, .unchanged)
        XCTAssertNil(store.writingPreview)
        XCTAssertTrue(calls.all.isEmpty)
    }

    /// Rédaction coupée : la phrase reconnue va dans la Boîte de réception, avec un message.
    func testDisabledWritingGoesToTheInbox() async throws {
        let calls = Calls()
        _ = try XCTUnwrap(store.addNote(content: "Bonjour"))
        use(Self.device("x", calls: calls))
        UserDefaults.standard.set(false, forKey: AISettingsKeys.writingEnabled)
        let result = await store.aiStore.routeQuestion("résume")
        XCTAssertEqual(result, .applied)
        XCTAssertEqual(store.aiStatusMessage, WritingFeature.disabledInboxMessage)
        let inbox = try XCTUnwrap(Note.fetchAll().first { $0.effectiveTitle == AIStore.inboxTitle })
        XCTAssertTrue(inbox.content.hasSuffix("\n\nrésume"))
        XCTAssertTrue(calls.all.isEmpty)
        XCTAssertNil(store.writingPreview)
    }

    /// Insérer revérifie la note : devenue minuteur pendant la rédaction, rien n'est écrit.
    func testInsertRechecksTheNoteMode() async throws {
        var note = try XCTUnwrap(store.addNote(content: "Bonjour"))
        use(Self.device("Hello"))
        await store.aiStore.routeQuestion("traduis en anglais")
        let preview = try await ready()
        note.content = "timer\ncountdown 5:00"
        store.edit(note)
        store.applyWriting(.insertBelow, expected: preview.id)
        XCTAssertEqual(content(of: note), "timer\ncountdown 5:00")
        XCTAssertNotNil(store.writingPreview?.notice)
    }

    func testFailureLeavesTheNoteUntouched() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Bonjour"))
        use(.init(name: "Apple Intelligence", isAvailable: { true }, write: { _, _ in .erreur("Apple Intelligence a refusé de traiter ce texte.") }))
        await store.aiStore.routeQuestion("corrige les fautes")
        await store.aiStore.writingTask?.value
        XCTAssertEqual(store.writingPreview?.state, .failed("Apple Intelligence a refusé de traiter ce texte."))
        XCTAssertEqual(content(of: note), "Bonjour")
    }

    func testRefusalsSendNothing() async throws {
        let calls = Calls()
        use(Self.device("x", calls: calls))

        _ = try XCTUnwrap(store.addNote(content: "timer\ncountdown 5:00"))
        let r1 = await store.aiStore.routeQuestion("traduis en anglais")
        XCTAssertEqual(r1, .unchanged)
        XCTAssertTrue(store.aiStatusMessage?.contains("minuteur") == true)

        _ = try XCTUnwrap(store.addNote(content: "math\n1+1 = 2"))
        let r2 = await store.aiStore.routeQuestion("résume")
        XCTAssertEqual(r2, .unchanged)

        _ = try XCTUnwrap(store.addNote(content: "Bonjour"))
        use(.unavailable)
        let r4 = await store.aiStore.routeQuestion("résume")
        XCTAssertEqual(r4, .unchanged)
        XCTAssertEqual(store.aiStatusMessage, WritingFeature.noEngineMessage)

        _ = try XCTUnwrap(store.addNote(content: "vault: Banque\ncode 9876"))
        use(Self.device("x", calls: calls))
        let r5 = await store.aiStore.routeQuestion("résume")
        XCTAssertEqual(r5, .unchanged)
        XCTAssertNil(store.writingPreview)
        XCTAssertTrue(calls.all.isEmpty)
    }

    func testEngineDescriptionInSettings() {
        XCTAssertEqual(AISettingsView.writingEngine(enabled: true, device: true, server: false, serverFirst: false).name, "Apple Intelligence")
        XCTAssertEqual(AISettingsView.writingEngine(enabled: true, device: true, server: true, serverFirst: true).name, "Serveur JEV")
        XCTAssertEqual(AISettingsView.writingEngine(enabled: true, device: false, server: false, serverFirst: false).detail,
                       WritingFeature.noEngineMessage)
        XCTAssertEqual(AISettingsView.writingEngine(enabled: false, device: true, server: true, serverFirst: false).name, "Désactivée")
    }
}
