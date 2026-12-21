import XCTest
@testable import AlphaNote

/// Logique métier pure : hachage des embeddings, détection de mode, routage
/// par mots-clés, formatage des listes, minuteur, raccourci global.
final class CoreLogicTests: XCTestCase {

    // MARK: - Embeddings

    func testHashEmbeddingIsStableAndNormalised() {
        let a = HashEmbedding.embed(text: "Courses : tomates, pâtes, huile")
        let b = HashEmbedding.embed(text: "Courses : tomates, pâtes, huile")
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.count, HashEmbedding.dimensions)
        XCTAssertEqual(sqrt(a.reduce(0) { $0 + $1 * $1 }), 1, accuracy: 1e-9)
        // Valeur FNV-1a 64 bits de référence pour une chaîne vide.
        XCTAssertEqual(HashEmbedding.fnv1a64(""), 0xcbf29ce484222325)
        XCTAssertEqual(HashEmbedding.fnv1a64("a"), 0xaf63dc4c8601ec8c)
    }

    // MARK: - Recherche

    /// Notes générées (aucun vrai texte) indexées dans une base en mémoire.
    private func indexedNotes(_ count: Int) async throws -> [Note] {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        let words = ["budget", "réunion", "vélo", "tomates", "jardin", "voyage", "musique", "projet", "livre",
                     "cuisine", "sport", "école", "facture", "garage", "piscine", "concert", "banque", "plage"]
        var notes: [Note] = []
        for index in 0..<count {
            let text = "Note \(index)\n\(words[index % words.count]) et \(words[(index * 7 + 3) % words.count]) de la semaine"
            let note = Note.create(Note(content: text, position: index))
            await EmbeddingStore.shared.upsertEmbedding(for: note, force: true)
            notes.append(note)
        }
        return notes
    }

    /// Un mot absent de toutes les notes ne remonte aucune note (ai-5).
    func testSearchForAnAbsentWordFindsNothing() async throws {
        let notes = try await indexedNotes(300)
        let hits = await SemanticSearchFeature().search(query: "parapluie", notes: notes, topK: 6)
        XCTAssertEqual(hits.map(\.note.content), [])
        let phrase = await SemanticSearchFeature().search(query: "mot de passe wifi", notes: notes, topK: 6)
        XCTAssertEqual(phrase.map(\.note.content), [])
    }

    /// Pluriel et accents ignorés : « factures » et « reunion » trouvent leurs notes, et elles seules.
    func testSearchHitsShareAWordWithTheQuery() async throws {
        let notes = try await indexedNotes(300)
        let factures = await SemanticSearchFeature().search(query: "factures", notes: notes, topK: 6)
        XCTAssertFalse(factures.isEmpty)
        XCTAssertTrue(factures.allSatisfy { $0.note.content.contains("facture") }, "\(factures.map(\.note.content))")
        let reunion = await SemanticSearchFeature().search(query: "reunion", notes: notes, topK: 6)
        XCTAssertFalse(reunion.isEmpty)
        XCTAssertTrue(reunion.allSatisfy { $0.note.content.contains("réunion") }, "\(reunion.map(\.note.content))")
    }

    func testSearchWordGate() {
        XCTAssertTrue(VectorIndex.sharesWord(query: "factures", text: "Facture du garage"))
        XCTAssertTrue(VectorIndex.sharesWord(query: "velo", text: "Réparer le vélo"))
        XCTAssertTrue(VectorIndex.sharesWord(query: "jard", text: "jardinage"))
        XCTAssertFalse(VectorIndex.sharesWord(query: "de la", text: "de la musique"), "mots vides seuls")
        XCTAssertFalse(VectorIndex.sharesWord(query: "parapluie", text: "budget de la semaine"))
    }

    func testCosineSimilarityOrdersRelatedTexts() {
        let query = HashEmbedding.embed(text: "liste de courses tomates")
        let near = HashEmbedding.embed(text: "courses : tomates, pain")
        let far = HashEmbedding.embed(text: "réunion budget trimestriel")
        XCTAssertGreaterThan(HashEmbedding.cosineSimilarity(query, near), HashEmbedding.cosineSimilarity(query, far))
        XCTAssertEqual(HashEmbedding.cosineSimilarity([], []), 0)
    }

    // MARK: - Détection de mode

    func testKeywordDetection() {
        XCTAssertEqual(Note(content: "math\n2+2=").keyword, "math")
        XCTAssertEqual(Note(content: "List: Courses\npain").keyword, "list")
        XCTAssertEqual(Note(content: "  timer  \ncountdown 5:00").keyword, "timer")
        XCTAssertEqual(Note(content: "mathematics are fun").keyword, "")
        XCTAssertEqual(Note(content: "").keyword, "")
    }

    /// Première ligne d'une note : mêmes cas qu'Android (docs/vectors/note-headers.json).
    /// « vault » suivi d'un U+2028 est une note sécurisée ici : elle doit l'être
    /// aussi sur Android, qui sinon l'écrivait en clair.
    func testHeaderVectorsSharedWithAndroid() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/note-headers.json")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
        XCTAssertGreaterThan(cases.count, 20)
        var failures: [String] = []
        for item in cases {
            let content = try XCTUnwrap(item["content"] as? String)
            let expected = try XCTUnwrap(item["keyword"] as? String)
            let keyword = Note(content: content).keyword
            if keyword != expected {
                failures.append("\(content.debugDescription) : attendu « \(expected) », obtenu « \(keyword) »")
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// Titre affiché : mêmes cas qu'Android (docs/vectors/note-headers.json, « titles ») ;
    /// une première ligne coupée par U+2028 ou NEL donne le même titre partout.
    func testTitleVectorsSharedWithAndroid() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/note-headers.json")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let cases = try XCTUnwrap(root["titles"] as? [[String: Any]])
        XCTAssertGreaterThan(cases.count, 10)
        var failures: [String] = []
        for item in cases {
            let content = try XCTUnwrap(item["content"] as? String)
            let expected = try XCTUnwrap(item["expected"] as? String)
            let title = try XCTUnwrap(item["title"] as? String)
            let shown = Note(content: content, title: title).effectiveTitle
            if shown != expected {
                failures.append("\(content.debugDescription) : attendu \(expected.debugDescription), obtenu \(shown.debugDescription)")
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// Note vide : mêmes cas qu'Android (docs/vectors/empty-notes.json) ; le
    /// nettoyage des notes vides supprime les mêmes notes partout.
    func testEmptyNoteVectorsSharedWithAndroid() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/empty-notes.json")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
        XCTAssertGreaterThan(cases.count, 10)
        var failures: [String] = []
        for item in cases {
            let content = try XCTUnwrap(item["content"] as? String)
            let title = try XCTUnwrap(item["title"] as? String)
            let expected = try XCTUnwrap(item["empty"] as? Bool)
            if Note(content: content, title: title).isDisposable != expected {
                failures.append("\(content.debugDescription) / \(title.debugDescription) : attendu \(expected)")
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testEffectiveTitle() {
        XCTAssertEqual(Note(content: "list: Courses\npain").effectiveTitle, "Courses")
        XCTAssertEqual(Note(content: "\n\nPremière ligne utile").effectiveTitle, "Première ligne utile")
        var named = Note(content: "math\n1+1=")
        named.title = "Budget"
        XCTAssertEqual(named.effectiveTitle, "Budget")
    }

    // MARK: - Routage mots-clés

    func testKeywordIntentRouter() {
        XCTAssertEqual(KeywordIntentRouter.classify("minuteur 25 minutes", noteKeyword: nil), .timer)
        XCTAssertEqual(KeywordIntentRouter.classify("12 * 8", noteKeyword: nil), .math)
        XCTAssertEqual(KeywordIntentRouter.classify("10 km to mi", noteKeyword: nil), .math)
        XCTAssertEqual(KeywordIntentRouter.classify("courses : pain, lait, œufs", noteKeyword: nil), .list)
        XCTAssertEqual(KeywordIntentRouter.classify("une pensée", noteKeyword: nil), .plain)
        XCTAssertEqual(KeywordIntentRouter.classify("n'importe quoi", noteKeyword: "list"), .list)
    }

    func testTimerRequestParsing() {
        let twentyFive = KeywordIntentRouter.parseTimerRequest("minuteur 25 min")
        XCTAssertEqual(twentyFive?.type, .countdown)
        XCTAssertEqual(twentyFive?.totalSeconds, 25 * 60)

        let mixed = KeywordIntentRouter.parseTimerRequest("1 h 30 min")
        XCTAssertEqual(mixed?.totalSeconds, 5400)

        let byDefault = KeywordIntentRouter.parseTimerRequest("lance le minuteur")
        XCTAssertEqual(byDefault?.type, .countdown)
        XCTAssertEqual(byDefault?.totalSeconds, 600, "durée par défaut")

        let wakeUp = KeywordIntentRouter.parseTimerRequest("réveille-moi à 7h30")
        XCTAssertEqual(wakeUp?.type, .alarm)
        XCTAssertEqual(wakeUp?.totalSeconds, 7 * 3600 + 30 * 60)
        XCTAssertEqual(KeywordIntentRouter.parseTimerRequest("alarme à 14h")?.totalSeconds, 14 * 3600)
        XCTAssertEqual(KeywordIntentRouter.parseTimerRequest("sonne à 18:15")?.type, .alarm)
        XCTAssertEqual(KeywordIntentRouter.parseTimerRequest("alarme à 7 h du soir")?.totalSeconds, 19 * 3600)
        XCTAssertEqual(KeywordIntentRouter.parseTimerRequest("rappelle-moi à midi")?.totalSeconds, 12 * 3600)
        XCTAssertEqual(KeywordIntentRouter.parseTimerRequest("alarme dans 10 minutes")?.type, .countdown, "« dans » = une durée")
        XCTAssertEqual(KeywordIntentRouter.parseTimerRequest("mets un minuteur pour 2h")?.type, .countdown)
        XCTAssertEqual(KeywordIntentRouter.classify("réveille-moi à 6h45", noteKeyword: nil), .timer)
        XCTAssertEqual(KeywordIntentRouter.classify("sonne à 18h15", noteKeyword: nil), .timer)

        XCTAssertEqual(KeywordIntentRouter.parseTimerRequest("lance un chrono")?.type, .stopwatch)
    }

    // MARK: - Listes

    func testListFormatterSplitsCommasAndKeepsHeadings() {
        let normalized = ListModeFormatter.normalizeForListMode(content: "pain, lait\n# Frais\nbeurre", forceListHeader: true)
        XCTAssertEqual(normalized, "list\npain\nlait\n# Frais\nbeurre")
        XCTAssertTrue(ListModeFormatter.isListHeader("List: Courses"))
        XCTAssertTrue(ListModeFormatter.isComment("  // note"))
        XCTAssertTrue(ListModeFormatter.isHeading("## Titre"))
    }

    // MARK: - Minuteur

    @MainActor
    func testTimerSessionCountsDownAndRestoresFromSnapshot() {
        let session = TimerSession(id: "test", mode: .countdown, targetDuration: 90)
        XCTAssertEqual(session.displayTime, "01:30")
        XCTAssertEqual(session.state, .stopped)

        session.start()
        XCTAssertEqual(session.state, .running)
        session.pause()
        XCTAssertEqual(session.state, .paused)

        var snapshot = session.snapshot()
        XCTAssertEqual(snapshot.mode, .countdown)

        // Une session « en cours » depuis plus longtemps que sa durée est terminée à la restauration.
        snapshot = TimerSession.Snapshot(mode: .countdown, state: .running, targetDuration: 10, elapsed: 0,
                                         runStartDate: Date().addingTimeInterval(-60))
        let restored = TimerSession(id: "restored", mode: .countdown, targetDuration: 10)
        restored.restore(from: snapshot)
        XCTAssertEqual(restored.state, .finished)
        XCTAssertEqual(restored.remaining, 0)
        restored.reset()

        XCTAssertEqual(TimerSession.format(3725), "1:02:05")
        XCTAssertEqual(TimerSession.Mode(keyword: "chronomètre"), .stopwatch)
        XCTAssertNil(TimerSession.Mode(keyword: "rien"))
    }

    // MARK: - Raccourci global

    #if os(macOS)
    func testHotkeyDescription() {
        let aKey = HotkeySettings.keyCode(forCharacter: "a") ?? 0
        XCTAssertEqual(HotkeySettings.describe(keyCode: aKey, modifiers: [.option]), "⌥A")
        XCTAssertEqual(HotkeySettings.describe(keyCode: 49, modifiers: [.command, .shift]), "⇧⌘␣")
        XCTAssertEqual(HotkeySettings.describe(keyCode: 122, modifiers: []), "F1")
    }
    #endif

    // MARK: - Sync : baseline ETag

    func testUnchangedRemoteDoesNotTriggerUploadUnlessLocalEdited() {
        let synced = Date(timeIntervalSince1970: 1000)
        var note = Note(uuid: "u1", content: "a", updatedAt: synced)
        note.lastSyncedAt = synced
        let dto = CloudNoteDTO(note: note)
        XCTAssertFalse(SyncEngine.shouldUploadLocal(local: dto, remote: dto))

        var edited = note
        edited.updatedAt = synced.addingTimeInterval(10)
        let editedDTO = CloudNoteDTO(note: edited)
        XCTAssertTrue(SyncEngine.shouldUploadLocal(local: editedDTO, remote: dto))
    }

    func testShortDateBuckets() {
        var components = DateComponents(year: 2026, month: 10, day: 23, hour: 15, minute: 4)
        components.calendar = Calendar.current
        let now = components.date!
        XCTAssertEqual(NoteFormatting.shortDate(now.addingTimeInterval(-3600), now: now), "14:04")
        XCTAssertEqual(NoteFormatting.shortDate(now.addingTimeInterval(-86400), now: now), "hier")
        XCTAssertEqual(NoteFormatting.shortDate(now.addingTimeInterval(-3 * 86400), now: now), "mar.")
        XCTAssertEqual(NoteFormatting.shortDate(now.addingTimeInterval(-40 * 86400), now: now), "13 sept.")
        XCTAssertEqual(NoteFormatting.shortDate(now.addingTimeInterval(-400 * 86400), now: now), "sept. 2025")
    }
}
