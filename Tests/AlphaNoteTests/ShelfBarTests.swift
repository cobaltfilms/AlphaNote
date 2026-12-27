import XCTest
@testable import AlphaNote

/// Les rayons comme lieux : vecteurs communs avec Android (ShelfBarTest.kt),
/// puis le NoteStore (note créée dans un rayon, « Annuler », JEV relancé).
/// Base en mémoire, faux serveur : jamais les vraies notes.
@MainActor
final class ShelfBarTests: XCTestCase {
    private let serverURL = "http://jev.test"

    override func setUp() async throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        UserDefaults.standard.set(false, forKey: AISettingsKeys.enabled)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: AISettingsKeys.enabled)
        UserDefaults.standard.removeObject(forKey: AISettingsKeys.jevURL)
    }

    private func vectors(_ name: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/\(name).json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    // MARK: - Vecteurs

    func testSensitiveVectors() throws {
        let cases = try XCTUnwrap(try vectors("sensitive-notes")["cases"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(cases.count, 40)
        for item in cases {
            let got = SensitiveText.isSensitive(title: item["title"] as? String ?? "", content: item["content"] as? String ?? "")
            XCTAssertEqual(got, item["sensitive"] as? Bool, item["name"] as? String ?? "")
        }
    }

    func testShelfBarVectors() throws {
        let root = try vectors("shelf-bar-v1")
        for item in try XCTUnwrap(root["cases"] as? [[String: Any]]) {
            let name = item["name"] as? String ?? ""
            let raw = try XCTUnwrap(item["notes"] as? [[String: Any]])
            var themes: [String: String] = [:]
            var active: [Note] = []
            for entry in raw {
                let uuid = try XCTUnwrap(entry["uuid"] as? String)
                themes[uuid] = entry["theme"] as? String
                if entry["archived"] == nil { active.append(Note(uuid: uuid, content: entry["vault"] == nil ? "texte" : "vault\ntexte")) }
            }
            let choice = ShelfChoice(raw: try XCTUnwrap(item["choice"] as? String))
            let entries = ShelfBar.entries(active, themes: themes, previous: try XCTUnwrap(item["previous"] as? [String]), choice: choice)
            let expected = try XCTUnwrap(item["entries"] as? [[Any]])
            XCTAssertEqual(entries.map(\.name), expected.map { $0[0] as? String }, name)
            XCTAssertEqual(entries.map(\.count), expected.map { $0[1] as? Int }, name)
            XCTAssertEqual(ShelfBar.unsortedCount(active, themes: themes), item["unsorted"] as? Int, name)
            XCTAssertEqual(ShelfBar.visible(entries, choice: choice).map(\.name), item["visible"] as? [String], name)
        }
        for step in try XCTUnwrap(root["steps"] as? [[String: Any]]) {
            let got = ShelfBar.step(from: ShelfChoice(raw: step["from"] as? String ?? ""), by: step["delta"] as? Int ?? 0, names: step["names"] as? [String] ?? [])
            XCTAssertEqual(got.raw, step["to"] as? String, "\(step)")
        }
    }

    func testChoiceSurvivesStorageAndOldGroupingBecomesByDate() {
        for choice in [ShelfChoice.all, .unsorted, .shelf("Argent & papiers"), .shelf("none")] {
            XCTAssertEqual(ShelfChoice(raw: choice.raw), choice)
        }
        XCTAssertEqual(ShelfChoice(raw: ""), .all)
        // « Par rayon » enregistré par une version d'avant.
        XCTAssertNil(NoteGrouping(rawValue: "theme"))
    }

    func testSearchCrossesShelvesAndReadsTheirNames() {
        let tart = Note(uuid: "a", content: "Tarte aux poireaux")
        let vault = Note(uuid: "b", content: "vault: Banque\ncuisine")
        XCTAssertTrue(ShelfBar.matches(tart, query: " cuisine ", themes: ["a": "Cuisine"]))
        XCTAssertFalse(ShelfBar.matches(tart, query: "voyage", themes: ["a": "Cuisine"]))
        XCTAssertFalse(ShelfBar.matches(vault, query: "cuisine", themes: ["b": "Banque"]), "le texte d'une note du coffre ne se cherche pas")
        XCTAssertTrue(ShelfBar.matches(vault, query: "papiers", themes: ["b": "Argent & papiers"]))
    }

    // MARK: - Rayon proposé

    func testSensitiveNoteIsProposedFirstAndTeachesNothing() {
        let themes = ThemeSorter.assign([
            .init(uuid: "a", title: "", content: "Repérage décor usine, comédiens à confirmer", keyword: "", shelf: "À sécuriser"),
            .init(uuid: "b", title: "", content: "Repérage du second décor usine, comédiens prévenus", keyword: ""),
            .init(uuid: "c", title: "", content: "Recette gâteau chocolat\nmot de passe : Soleil-42x", keyword: ""),
            .init(uuid: "d", title: "", content: "mot de passe : Soleil-42x", keyword: "", shelf: "Vie perso"),
        ])
        XCTAssertNil(themes["b"], "les notes à sécuriser n'ont pas de sujet commun")
        XCTAssertEqual(themes["c"], "À sécuriser")
        XCTAssertEqual(themes["d"], "Vie perso", "le choix fait à la main l'emporte")
    }

    // MARK: - Note créée dans un rayon

    func testNoteCreatedInAShelfJoinsItAtTheFirstKeystroke() throws {
        let store = NoteStore()
        _ = store.addNote(content: "Une autre note")
        let created = try XCTUnwrap(store.addNote(onShelf: "Voyage"))
        XCTAssertEqual(store.awaitedShelf(of: created), "Voyage")
        XCTAssertNil(try XCTUnwrap(Note.fetchByUUID(created.uuid)).shelf, "vide : pas encore rangée")

        var typed = try XCTUnwrap(store.currentNote)
        typed.content = "V"
        store.edit(typed)
        XCTAssertEqual(store.currentNote?.shelf, "Voyage")
        XCTAssertEqual(try XCTUnwrap(Note.fetchByUUID(created.uuid)).shelf, "Voyage")
        XCTAssertNil(store.awaitedShelf(of: try XCTUnwrap(store.currentNote)))
        store.flushPendingSaves()
        let stored = try XCTUnwrap(Note.fetchByUUID(created.uuid))
        XCTAssertEqual(stored.content, "V")
        XCTAssertEqual(stored.shelf, "Voyage")
    }

    func testNoteLeftEmptyInAShelfIsStillCleanedUp() throws {
        let store = NoteStore()
        _ = store.addNote(content: "Une autre note")
        let created = try XCTUnwrap(store.addNote(onShelf: "Voyage"))
        store.deleteEmptyNotes()
        XCTAssertFalse(store.notes.contains { $0.uuid == created.uuid })
    }

    func testTitleAloneAlsoFilesTheNote() throws {
        let store = NoteStore()
        let titled = try XCTUnwrap(store.addNote(onShelf: "Voyage"))
        store.renameNote(titled, to: "Lisbonne")
        XCTAssertEqual(Note.fetchByUUID(titled.uuid)?.shelf, "Voyage")
    }

    // MARK: - Coffre

    private func vaultKeyring(password: String? = nil) throws -> VaultKeyring {
        let suite = "ShelfBarTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let keyring = VaultKeyring(defaults: defaults, storesSecrets: false)
        if let password { try keyring.setUp(password: password, existingSealed: []) }
        return keyring
    }

    /// Coffre jamais ouvert : le texte attend en mémoire, le rayon s'écrit
    /// tout de suite, et ranger ne perd ni n'écrit ce texte.
    func testANoteWaitingForTheVaultIsFiledWithoutItsText() throws {
        let store = NoteStore()
        store.vaultKeyring = try vaultKeyring()
        let created = try XCTUnwrap(store.addNote(onShelf: "Voyage"))
        var typed = created
        typed.content = "vault: Visa\nsecret"
        store.edit(typed)
        XCTAssertNil(store.pendingShelf)
        XCTAssertEqual(Note.fetchByUUID(created.uuid)?.shelf, "Voyage")

        store.fileNote(try XCTUnwrap(store.currentNote), on: "Banque")
        XCTAssertEqual(store.currentNote?.shelf, "Banque")
        XCTAssertEqual(store.currentNote?.content, "vault: Visa\nsecret")
        guard case let .undoFiling(id)? = store.toast?.actions.first else { return XCTFail("pas d'« Annuler »") }
        store.undoFiling(expected: id)
        XCTAssertEqual(store.currentNote?.shelf, "Voyage")
        XCTAssertEqual(store.currentNote?.content, "vault: Visa\nsecret")
        XCTAssertFalse(try XCTUnwrap(Note.fetchByUUID(created.uuid)).content.contains("secret"))
        XCTAssertNil(store.markdownBody(of: try XCTUnwrap(store.currentNote)), "coffre fermé : rien à montrer")
    }

    /// Le texte scellé n'aide pas à classer : le titre, en clair, suffit.
    func testAVaultNoteIsProposedAShelfFromItsTitleOnly() {
        let item = ThemeSorter.item(for: Note(uuid: "a", content: "vault: Banque et assurance\nrecette farine beurre"), inVault: true)
        XCTAssertEqual(item.title, "Banque et assurance")
        XCTAssertEqual(item.content, "")
        XCTAssertEqual(ThemeSorter.assign([item])["a"], "Argent & papiers")
        XCTAssertEqual(ThemeSorter.item(for: Note(uuid: "b", content: "vault\nx"), inVault: true).title, "")
    }

    func testVaultNotesWithoutAShelfNeverGoToJEV() {
        let sealed = Note(uuid: "a", content: "vault: Visa\nANVAULT1.AAAAAAAAAAAAAAAAAAAAAA.600000.AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
        let open = Note(uuid: "b", content: "Alfama en mars")
        XCTAssertTrue(ShelfBar.contains(sealed, in: .unsorted, themes: [:]))
        XCTAssertEqual(ThemeClassificationFeature.candidates([sealed, open], themes: [:]).map(\.uuid), ["b"])
    }

    /// Le Markdown d'une note du coffre ouverte : sans la ligne « vault: … »,
    /// et la case cochée est la bonne dans le texte entier, rechiffré.
    func testMarkdownOfAnOpenVaultNote() throws {
        let store = NoteStore()
        let keyring = try vaultKeyring(password: "correct horse")
        store.vaultKeyring = keyring
        let text = "vault: Visa\n# Codes\n- [ ] appeler"
        let note = try XCTUnwrap(store.addNote(content: text))
        XCTAssertTrue(VaultEnvelope.isSealed(try XCTUnwrap(Note.fetchByUUID(note.uuid)).content))
        let body = try XCTUnwrap(store.markdownBody(of: try XCTUnwrap(store.currentNote)))
        let blocks = NoteMarkdown.blocks(body)
        XCTAssertEqual(blocks.map(\.kind), [.heading, .task])
        XCTAssertEqual(NoteMarkdown.toggledTask(text, line: blocks[1].line), "vault: Visa\n# Codes\n- [x] appeler")
        XCTAssertTrue(NoteMarkdown.isBlank(NoteMarkdown.body(of: "vault: Visa", inVault: true)))
        keyring.lockNow()
        XCTAssertNil(store.markdownBody(of: try XCTUnwrap(store.currentNote)))
    }

    // MARK: - Ranger, annuler

    func testFilingReusesTheKnownSpellingAndCanBeUndone() throws {
        let store = NoteStore()
        let first = try XCTUnwrap(store.addNote(content: "Tarte"))
        let second = try XCTUnwrap(store.addNote(content: "Soupe"))
        store.fileNote(first, on: "Cuisine")
        store.fileNote(second, on: "  cuisine ")
        XCTAssertEqual(Note.fetchByUUID(second.uuid)?.shelf, "Cuisine")
        XCTAssertEqual(store.toast?.text, "Rangée dans Cuisine")
        guard case let .undoFiling(id)? = store.toast?.actions.first else { return XCTFail("pas d'« Annuler »") }
        store.undoFiling(expected: UUID())
        XCTAssertEqual(Note.fetchByUUID(second.uuid)?.shelf, "Cuisine", "un vieux toast ne défait rien")
        store.undoFiling(expected: id)
        XCTAssertNil(Note.fetchByUUID(second.uuid)?.shelf)
        XCTAssertEqual(Note.fetchByUUID(first.uuid)?.shelf, "Cuisine")
    }

    func testUndoLeavesANoteFiledElsewhereSince() throws {
        let store = NoteStore()
        let note = try XCTUnwrap(store.addNote(content: "Tarte"))
        store.fileNote(note, on: "Cuisine")
        guard case let .undoFiling(id)? = store.toast?.actions.first else { return XCTFail("pas d'« Annuler »") }
        Note.setShelf("Loisirs", forUUID: note.uuid)
        store.undoFiling(expected: id)
        XCTAssertEqual(Note.fetchByUUID(note.uuid)?.shelf, "Loisirs")
    }

    // MARK: - JEV relancé

    /// Répond un rayon choisi d'après le texte reçu, et garde ce qu'il reçoit.
    private final class FakeServer: JEVTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [String: String]
        private var received: [String] = []
        init(_ answers: [String: String]) { self.answers = answers }
        func answer(_ text: String, _ choice: String) { lock.withLock { answers[text] = choice } }
        func takeReceived() -> [String] { lock.withLock { defer { received = [] }; return received.sorted() } }

        func post(url: URL, body: Data, delaiMs: Int, headers: [String: String]) async throws -> Data {
            let contexts = (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["contexts"] as? [String] ?? []
            let results: [[String: Any]] = lock.withLock {
                received += contexts
                return contexts.map { ["decision": ["rayon": answers[$0] ?? "fourre_tout"]] }
            }
            return try JSONSerialization.data(withJSONObject: ["results": results])
        }
    }

    func testJEVCanBeRunAgainOnWhatIsStillUnsortedAndCreatesShelves() async throws {
        UserDefaults.standard.set(true, forKey: AISettingsKeys.enabled)
        UserDefaults.standard.set(serverURL, forKey: AISettingsKeys.jevURL)
        let store = NoteStore()
        let trip = try XCTUnwrap(store.addNote(content: "Alfama en mars"))
        let vague = try XCTUnwrap(store.addNote(content: "Relire demain"))
        let secret = try XCTUnwrap(store.addNote(content: "mdp : Soleil-42x"))
        _ = store.addNote(content: "Recette gâteau\nau chocolat")
        let server = FakeServer(["Alfama en mars": "voyage"])

        await store.classifyWithJEV(transport: server)
        XCTAssertEqual(server.takeReceived(), ["Alfama en mars", "Relire demain"], "ni note proposée, ni donnée sensible")
        XCTAssertEqual(Note.fetchByUUID(trip.uuid)?.shelf, "Voyage")
        XCTAssertNil(Note.fetchByUUID(vague.uuid)?.shelf)
        XCTAssertNil(Note.fetchByUUID(secret.uuid)?.shelf, "proposée, jamais écrite d'office")
        XCTAssertEqual(store.toast?.text, "1 note rangée (Voyage 1), 1 laissée sans rayon.")
        XCTAssertTrue(store.shelfEntries(choice: .all).contains { $0.name == "Voyage" && $0.count == 1 })

        // Relancé : seule la note restée sans rayon repart.
        server.answer("Relire demain", "loisirs")
        await store.classifyWithJEV(transport: server)
        XCTAssertEqual(server.takeReceived(), ["Relire demain"])
        XCTAssertEqual(Note.fetchByUUID(vague.uuid)?.shelf, "Loisirs")
        guard case let .undoFiling(id)? = store.toast?.actions.first else { return XCTFail("pas d'« Annuler »") }
        store.undoFiling(expected: id)
        XCTAssertNil(Note.fetchByUUID(vague.uuid)?.shelf)
        XCTAssertEqual(Note.fetchByUUID(trip.uuid)?.shelf, "Voyage", "seul le dernier rangement est défait")

        // Plus rien à envoyer : rien ne part, et c'est dit.
        store.fileNote(vague, on: "Loisirs")
        await store.classifyWithJEV(transport: server)
        XCTAssertEqual(server.takeReceived(), [])
        XCTAssertEqual(store.toast?.text, ThemeClassificationFeature.nothingToSend)
        XCTAssertNil(store.classification)
    }

    /// Le rayon « Timers » créé à la main reçoit les minuteurs, même sans texte.
    func testJEVFilesTimersOnAShelfTheUserCreated() async throws {
        UserDefaults.standard.set(true, forKey: AISettingsKeys.enabled)
        UserDefaults.standard.set(serverURL, forKey: AISettingsKeys.jevURL)
        let store = NoteStore()
        let first = try XCTUnwrap(store.addNote(content: "Minuterie du four"))
        store.fileNote(first, on: "Timers")
        let alarm = try XCTUnwrap(store.addNote(content: "timer\nalarm 07:30"))
        let bare = try XCTUnwrap(store.addNote(content: "timer"))
        XCTAssertEqual(store.jevCustomShelves, ["Timers"])
        let type = ThemeClassificationFeature.timerType
        let server = FakeServer([type + "\nalarm 07:30": "timers", type: "timers"])
        await store.classifyWithJEV(transport: server)
        XCTAssertEqual(server.takeReceived(), [type, type + "\nalarm 07:30"])
        XCTAssertEqual(Note.fetchByUUID(alarm.uuid)?.shelf, "Timers")
        XCTAssertEqual(Note.fetchByUUID(bare.uuid)?.shelf, "Timers")
        XCTAssertEqual(store.toast?.text, "2 notes rangées (Timers 2).")
    }

    func testJEVShelfVectors() throws {
        let root = try vectors("jev-shelves-v1")
        let notes = try XCTUnwrap(root["notes"] as? [[String: Any]]).map { item -> Note in
            var note = Note(content: item["content"] as? String ?? "", archived: item["archived"] as? Bool ?? false)
            note.detectKeyword()
            note.shelf = item["shelf"] as? String
            return note
        }
        XCTAssertEqual(ThemeClassificationFeature.customNames(notes), root["names"] as? [String])
        let builtIn = ThemeClassificationFeature.shelves.map(\.choice)
        for item in try XCTUnwrap(root["choices"] as? [[String: [String]]]) {
            let names = try XCTUnwrap(item["names"])
            let all = ThemeClassificationFeature.shelves(custom: names)
            XCTAssertEqual(all.map(\.choice), builtIn.dropLast() + (item["choices"] ?? []) + ["fourre_tout"])
            let text = ThemeClassificationFeature.confirmation(count: 1, server: serverURL, custom: names)
            for name in names { XCTAssertTrue(text.contains(name), name) }
        }
        for item in try XCTUnwrap(root["fragments"] as? [[String: String]]) {
            var note = Note(content: item["content"] ?? "", title: item["title"] ?? "")
            note.detectKeyword()
            XCTAssertEqual(ThemeClassificationFeature.candidates([note], themes: [:]).count, 1)
            XCTAssertEqual(ThemeClassificationFeature.fragment(for: note), item["fragment"])
        }
    }

    func testEveryJEVShelfHasItsNameInTheConfirmation() {
        let text = ThemeClassificationFeature.confirmation(count: 2, server: serverURL)
        for name in ThemeClassificationFeature.shelves.compactMap(\.theme) { XCTAssertTrue(text.contains(name), name) }
        XCTAssertTrue(text.contains("2 notes") && text.contains(serverURL))
        // Peu de rayons, et le catalogue local n'en invente pas d'autres.
        let names = Set(ThemeClassificationFeature.shelves.compactMap(\.theme))
        XCTAssertLessThanOrEqual(names.count, 8)
        XCTAssertTrue(names.isSuperset(of: ThemeSorter.catalog.map(\.name)))
    }
}
