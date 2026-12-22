import XCTest
@testable import AlphaNote

/// Journal local des demandes ⌘K (décision 13, lot F) : forme du fichier
/// (docs/vectors/command-journal-v1.json, lue aussi par Android), arrêt après
/// 21 jours, plafond, coffre jamais noté, et ce que la barre y écrit.
/// Fichier dans un dossier temporaire, réglages dans un domaine à part.
@MainActor
final class CommandJournalTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var clock = Date(timeIntervalSince1970: 1_798_000_000)

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)", isDirectory: true)
        suite = "CommandJournalTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suite)
    }

    private func journal() -> CommandJournal {
        CommandJournal(directory: directory, defaults: defaults, now: { [unowned self] in self.clock })
    }

    private func vectors() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/command-journal-v1.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    // MARK: - Cas partagés

    func testSharedDocumentReadsAndWritesTheSameShape() throws {
        let vectors = try vectors()
        XCTAssertEqual(vectors["maxEntries"] as? Int, CommandJournal.maxEntries)
        XCTAssertEqual(vectors["autoOffDays"] as? Int, CommandJournal.autoOffDays)
        let raw = try JSONSerialization.data(withJSONObject: try XCTUnwrap(vectors["document"]))
        let document = try JSONDecoder().decode(CommandJournal.Document.self, from: raw)
        XCTAssertEqual(document.format, CommandJournal.format)
        XCTAssertEqual(document.version, 1)
        XCTAssertEqual(document.entries.count, 4)
        XCTAssertEqual(document.entries[0].outcome, .rule)
        XCTAssertEqual(document.entries[0].rule, "timer")
        XCTAssertEqual(document.entries[1].suggestion, .init(mode: "list", source: "local"))
        XCTAssertEqual(document.entries[1].then, [.appliquer, .annuler])
        // Clé absente : lue comme null.
        XCTAssertNil(document.entries[2].suggestion)
        XCTAssertEqual(document.entries[3].outcome, .writing)

        // Réécrit : chaque clé présente, null compris, et relu à l'identique.
        let written = try CommandJournal.encoder.encode(document)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: written) as? [String: Any])
        let entries = try XCTUnwrap(object["entries"] as? [[String: Any]])
        XCTAssertEqual(Set(entries[2].keys), ["id", "at", "text", "outcome", "rule", "wrote", "suggestion", "then"])
        XCTAssertTrue(entries[2]["suggestion"] is NSNull)
        XCTAssertEqual(try JSONDecoder().decode(CommandJournal.Document.self, from: written), document)
    }

    func testSharedExpiry() throws {
        let formatter = ISO8601DateFormatter()
        for item in try XCTUnwrap(vectors()["expiry"] as? [[String: Any]]) {
            let enabledAt = try XCTUnwrap(formatter.date(from: try XCTUnwrap(item["enabledAt"] as? String)))
            let now = try XCTUnwrap(formatter.date(from: try XCTUnwrap(item["now"] as? String)))
            XCTAssertEqual(CommandJournal.isExpired(enabledAt: enabledAt, now: now), item["expired"] as? Bool, "\(item)")
        }
    }

    // MARK: - Journal

    func testOffByDefaultAndRecordsNothing() {
        let journal = journal()
        XCTAssertFalse(journal.isEnabled)
        XCTAssertNil(journal.record("minuteur 5 min", outcome: .rule, rule: "timer", wrote: true, fromVault: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.fileURL.path))
    }

    func testRecordsMarksExportsAndClears() throws {
        let journal = journal()
        journal.setEnabled(true)
        let id = try XCTUnwrap(journal.record("  pain lait  ", outcome: .inbox, rule: nil, wrote: true,
                                              suggestion: .init(mode: "list", source: "local"), fromVault: false))
        journal.mark(id, .appliquer)
        journal.mark(id, .annuler)
        // Relu depuis le disque par une autre instance.
        let reread = self.journal()
        XCTAssertEqual(reread.count, 1)
        let entry = try XCTUnwrap(reread.entries.first)
        XCTAssertEqual(entry.text, "pain lait")
        XCTAssertEqual(entry.at, CommandJournal.timestamp(clock))
        XCTAssertTrue(entry.at.hasSuffix("Z"))
        XCTAssertEqual(entry.then, [.appliquer, .annuler])

        let exported = try JSONDecoder().decode(CommandJournal.Document.self, from: journal.exportData())
        XCTAssertEqual(exported.entries, [entry])
        XCTAssertEqual(exported.platform, CommandJournal.platform)
        XCTAssertNotNil(exported.exportedAt)
        XCTAssertTrue(journal.exportFileName.hasSuffix(".json"))

        let values = try journal.fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)

        journal.clear()
        XCTAssertEqual(journal.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.fileURL.path))
    }

    func testVaultRequestsAreNeverRecorded() {
        let journal = journal()
        journal.setEnabled(true)
        XCTAssertNil(journal.record("code 1234", outcome: .rule, rule: "code", wrote: true, fromVault: true))
        XCTAssertEqual(journal.count, 0)
    }

    func testOldestEntriesLeaveAtTheCap() throws {
        let journal = journal()
        journal.setEnabled(true)
        let seed = (0..<CommandJournal.maxEntries).map {
            CommandJournal.Entry(id: "id-\($0)", at: "2026-12-22T09:00:00Z", text: "demande \($0)", outcome: .inbox,
                                 rule: nil, wrote: true, suggestion: nil)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try CommandJournal.encoder.encode(CommandJournal.Document(platform: "macOS", entries: seed)).write(to: journal.fileURL)
        XCTAssertNotNil(journal.record("la dernière", outcome: .rule, rule: "list", wrote: true, fromVault: false))
        XCTAssertEqual(journal.count, CommandJournal.maxEntries)
        XCTAssertEqual(journal.entries.first?.text, "demande 1")
        XCTAssertEqual(journal.entries.last?.text, "la dernière")
    }

    func testTurnsItselfOffAfter21DaysAndSaysSo() {
        let journal = journal()
        journal.setEnabled(true)
        XCTAssertNil(journal.notice)
        clock += TimeInterval(CommandJournal.autoOffDays * 86_400)
        XCTAssertFalse(journal.isEnabled)
        XCTAssertEqual(journal.notice, CommandJournal.autoOffNotice)
        XCTAssertNil(journal.record("minuteur", outcome: .rule, rule: "timer", wrote: true, fromVault: false))
        journal.setEnabled(true)
        XCTAssertTrue(journal.isEnabled)
        XCTAssertNil(journal.notice)
    }

    /// Date d'activation absente ou illisible : coupé, comme sur Android.
    func testMissingOrUnreadableEnabledDateTurnsItOff() {
        let journal = journal()
        defaults.set(true, forKey: CommandJournal.enabledKey)
        defaults.removeObject(forKey: CommandJournal.enabledAtKey)
        XCTAssertFalse(journal.isEnabled)
        XCTAssertEqual(journal.notice, CommandJournal.autoOffNotice)
        defaults.set(true, forKey: CommandJournal.enabledKey)
        defaults.set("hier", forKey: CommandJournal.enabledAtKey)
        XCTAssertFalse(journal.isEnabled)
    }

    /// Un fichier illisible n'est jamais écrasé : il est mis de côté (.bak).
    func testUnreadableFileIsSetAsideNotOverwritten() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let journal = journal()
        let garbage = Data("{ pas du json".utf8)
        try garbage.write(to: journal.fileURL)
        journal.setEnabled(true)
        XCTAssertNotNil(journal.record("minuteur 5 min", outcome: .rule, rule: "timer", wrote: true, fromVault: false))
        XCTAssertEqual(try Data(contentsOf: journal.backupURL), garbage)
        XCTAssertEqual(self.journal().count, 1)
        journal.clear()
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.backupURL.path))
    }

    // MARK: - Ce que la barre note

    private func barStore() throws -> (NoteStore, CommandJournal) {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        UserDefaults.standard.set(false, forKey: AISettingsKeys.enabled)
        UserDefaults.standard.removeObject(forKey: AISettingsKeys.sendUnrecognisedToJEV)
        let store = NoteStore()
        store.loadNotes()
        let journal = journal()
        journal.setEnabled(true)
        store.aiStore = AIStore(noteStore: store, localClassifier: { _ in
            LocalModeClassifier.Decision(mode: .list, confidence: 0.9)
        }, journal: journal)
        return (store, journal)
    }

    func testBarRecordsRuleInboxSuggestionAndFollowUps() async throws {
        let (store, journal) = try barStore()
        _ = try XCTUnwrap(store.addNote(content: "Réunion"))
        var result = await store.routeQuestion("minuteur 5 min")
        XCTAssertEqual(result, .applied)
        store.undoBarAction()
        result = await store.routeQuestion("pain lait oeufs beurre")
        XCTAssertEqual(result, .applied)
        let apply = try XCTUnwrap(store.toast?.actions.first { !$0.isUndo })
        await store.perform(apply)

        let entries = journal.entries
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].outcome, .rule)
        XCTAssertEqual(entries[0].rule, "timer")
        XCTAssertTrue(entries[0].wrote)
        XCTAssertEqual(entries[0].then, [.annuler])
        XCTAssertEqual(entries[1].outcome, .inbox)
        XCTAssertNil(entries[1].rule)
        XCTAssertEqual(entries[1].suggestion, .init(mode: "list", source: "local"))
        XCTAssertEqual(entries[1].then, [.appliquer])
    }

    func testBarNeverRecordsFromAVaultNote() async throws {
        let (store, journal) = try barStore()
        _ = try XCTUnwrap(store.addNote(content: "vault\ncode 1234"))
        _ = await store.routeQuestion("minuteur 5 min")
        XCTAssertEqual(journal.count, 0)
        // La garde du journal elle-même (si une demande arrivait jusque-là
        // depuis une note du coffre) : rien n'est noté.
        XCTAssertTrue(store.currentNote?.isVault == true)
        XCTAssertNil(store.aiStore.log("minuteur 5 min", .rule, rule: .timer, wrote: true))
        XCTAssertEqual(journal.count, 0)
        // Hors du coffre, la même entrée est notée : la garde est bien celle du coffre.
        _ = try XCTUnwrap(store.addNote(content: "Réunion"))
        XCTAssertNotNil(store.aiStore.log("minuteur 5 min", .rule, rule: .timer, wrote: true))
        XCTAssertEqual(journal.count, 1)
    }
}
