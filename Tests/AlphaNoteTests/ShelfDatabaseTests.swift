import GRDB
import XCTest
@testable import AlphaNote

/// Étagères hors du texte (Lot E) dans la base, la synchro et le NoteStore :
/// migration GRDB et retour à la 0.7.0, rangement sans conflit, coffre,
/// Nextcloud et Wi-Fi face à des copies écrites par une 0.7.0. Bases
/// temporaires ou en mémoire, faux serveur : jamais les vraies notes.
@MainActor
final class ShelfDatabaseTests: XCTestCase {
    private var directory: URL!
    private let t0 = CloudNoteDTO.wholeMilliseconds(Date().addingTimeInterval(-3600))
    private var state = NextcloudSyncState()
    private var attachmentsRoot: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ShelfDatabaseTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        attachmentsRoot = directory.appendingPathComponent("attachments", isDirectory: true)
        try FileManager.default.createDirectory(at: attachmentsRoot, withIntermediateDirectories: true)
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        UserDefaults.standard.set(false, forKey: AISettingsKeys.enabled)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Une date de la base, à la milliseconde (la base ne garde pas mieux).
    private func ms(_ date: Date?) -> Int64 { date.map(CloudNoteDTO.milliseconds) ?? -1 }

    /// Les migrations que connaît la 0.7.0.
    private func migratorOf070(erasing: Bool = false) -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.eraseDatabaseOnSchemaChange = erasing
        DatabaseManager.registerMigrationsOf070(in: &migrator)
        return migrator
    }

    /// La ligne `note` telle que la 0.7.0 l'écrit : ses colonnes, pas une de plus (Note.swift de la 0.7.0).
    private struct NoteOf070: MutablePersistableRecord {
        static let databaseTableName = "note"
        var id: Int64?
        var uuid: String
        var content: String
        var updatedAt: Date

        func encode(to container: inout PersistenceContainer) {
            container["id"] = id
            container["uuid"] = uuid
            container["content"] = content
            container["keyword"] = ""
            container["title"] = ""
            container["position"] = 0
            container["isPinned"] = false
            container["archived"] = false
            container["isDeleted"] = false
            container["deletedAt"] = nil as Date?
            container["lastSyncedAt"] = nil as Date?
            container["lastModifiedByDeviceId"] = "old-mac"
            container["aiSummary"] = ""
            container["aiLastProcessedAt"] = nil as Date?
            container["createdAt"] = updatedAt
            container["updatedAt"] = updatedAt
        }

        mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
    }

    // MARK: - GRDB : retour à la 0.7.0

    /// Point ouvert du document (§1) : une 0.7.0 qui rouvre une base passée par
    /// `v4_shelf`. GRDB 7.10 (DatabaseMigrator.runMigrations) ne lit que les
    /// migrations qu'il connaît : la migration inconnue n'arrête rien et rien
    /// n'est effacé, car `eraseDatabaseOnSchemaChange` est faux. La 0.7.0 lit
    /// et écrit ses colonnes, l'étagère reste intacte ; la nouvelle version
    /// rouverte ne rejoue rien.
    func testOlderAppOpensAMigratedDatabaseAndKeepsTheShelves() throws {
        let path = directory.appendingPathComponent("alphanote.sqlite").path
        var queue: DatabaseQueue? = try DatabaseQueue(path: path)
        try DatabaseManager.makeMigrator().migrate(queue!)
        try queue!.write { db in
            try db.execute(sql: """
                INSERT INTO note (uuid, content, keyword, title, position, isPinned, archived, isDeleted, lastModifiedByDeviceId,
                                  aiSummary, createdAt, updatedAt, shelf, shelfUpdatedAt)
                VALUES ('n-1', 'Tarte', '', '', 0, 0, 0, 0, 'mac', '', ?, ?, 'Cuisine', ?)
                """, arguments: [t0, t0, t0])
        }
        queue = nil

        // La 0.7.0 rouvre la base.
        let old = try DatabaseQueue(path: path)
        let oldMigrator = migratorOf070()
        XCTAssertNoThrow(try oldMigrator.migrate(old))
        try old.read { db in
            XCTAssertTrue(try oldMigrator.hasBeenSuperseded(db))
            XCTAssertTrue(try oldMigrator.hasCompletedMigrations(db))
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT content FROM note WHERE uuid = 'n-1'"), "Tarte")
        }
        // Elle modifie la note et en crée une autre, avec ses seules colonnes.
        try old.write { db in
            let id = try XCTUnwrap(Int64.fetchOne(db, sql: "SELECT id FROM note WHERE uuid = 'n-1'"))
            var edited = NoteOf070(id: id, uuid: "n-1", content: "Tarte aux pommes", updatedAt: t0.addingTimeInterval(60))
            try edited.update(db)
            var created = NoteOf070(id: nil, uuid: "n-2", content: "Nouvelle\nthème : Desserts", updatedAt: t0.addingTimeInterval(90))
            try created.insert(db)
        }
        try old.close()

        // La nouvelle version rouvre la base : aucune migration n'est rejouée, l'étagère est là.
        let reopened = try DatabaseQueue(path: path)
        try DatabaseManager.makeMigrator().migrate(reopened)
        try reopened.read { db in
            let first = try XCTUnwrap(Note.filter(Column("uuid") == "n-1").fetchOne(db))
            XCTAssertEqual(first.content, "Tarte aux pommes")
            XCTAssertEqual(first.shelf, "Cuisine")
            XCTAssertEqual(ms(first.shelfUpdatedAt), ms(t0))
            let second = try XCTUnwrap(Note.filter(Column("uuid") == "n-2").fetchOne(db))
            XCTAssertNil(second.shelf)
            XCTAssertEqual(second.content, "Nouvelle\nthème : Desserts")
        }
        // La passe de chaque lancement (DatabaseManager.migrate) reprend la
        // ligne écrite par la 0.7.0, comme la migration : datée de sa version, + 1 ms, même appareil.
        XCTAssertEqual(try reopened.write { try DatabaseManager.migrateShelves($0) }, 1)
        try reopened.read { db in
            let first = try XCTUnwrap(Note.filter(Column("uuid") == "n-1").fetchOne(db))
            XCTAssertEqual(first.content, "Tarte aux pommes")
            let second = try XCTUnwrap(Note.filter(Column("uuid") == "n-2").fetchOne(db))
            XCTAssertEqual(second.content, "Nouvelle")
            XCTAssertEqual(second.shelf, "Desserts")
            XCTAssertEqual(ms(second.shelfUpdatedAt), ms(t0) + 90_000)
            XCTAssertEqual(ms(second.updatedAt), ms(t0) + 90_001)
            XCTAssertEqual(second.lastModifiedByDeviceId, "old-mac")
        }
        XCTAssertEqual(try reopened.write { try DatabaseManager.migrateShelves($0) }, 0)
    }

    /// La passe lit des lignes brutes : une ligne illisible (date abîmée) est
    /// laissée telle quelle et n'arrête ni la migration ni l'ouverture. Les
    /// notes à mode, les phrases longues et les notes déjà rangées (ou
    /// retirées) gardent leur texte au caractère près.
    func testShelfPassKeepsModeNotesProseAndUnreadableRows() throws {
        let queue = try DatabaseQueue()
        try migratorOf070().migrate(queue)
        let prose = "Notes\nThème : la liberté chez Camus, dissertation à rendre lundi, plan en trois parties"
        try queue.write { db in
            for (uuid, content, keyword) in [
                ("text", "Tarte\nthème : Cuisine", ""), ("dark", "Réglages du terminal\ntheme: dark", ""),
                ("code", "code\ntheme: dark", "code"), ("list", "list\n- pain\nthème : Maison", "list"),
                ("math", "math\n2+2\nthème : Calculs", "math"), ("timer", "timer\ncountdown 10:00\nthème : Cuisine", "timer"),
                ("prose", prose, ""),
            ] {
                try db.execute(sql: """
                    INSERT INTO note (uuid, content, keyword, lastModifiedByDeviceId, createdAt, updatedAt)
                    VALUES (?, ?, ?, 'phone', ?, ?)
                    """, arguments: [uuid, content, keyword, t0, t0])
            }
            try db.execute(sql: """
                INSERT INTO note (uuid, content, keyword, lastModifiedByDeviceId, createdAt, updatedAt)
                VALUES ('broken', 'Abîmée\nthème : Cuisine', '', 'phone', ?, 'pas une date')
                """, arguments: [t0])
        }
        XCTAssertNoThrow(try DatabaseManager.makeMigrator().migrate(queue))
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO note (uuid, content, keyword, lastModifiedByDeviceId, createdAt, updatedAt, shelf, shelfUpdatedAt)
                VALUES ('cleared', 'Tarte\nthème : Desserts', '', 'phone', ?, ?, NULL, ?)
                """, arguments: [t0, t0, t0])
        }
        XCTAssertEqual(try queue.write { try DatabaseManager.migrateShelves($0) }, 0)
        let rows = try queue.read { db in
            Dictionary(uniqueKeysWithValues: try Row.fetchAll(db, sql: "SELECT uuid, content, shelf FROM note").map {
                ($0["uuid"] as String, ($0["content"] as String, $0["shelf"] as String?))
            })
        }
        XCTAssertEqual(rows["text"]?.0, "Tarte")
        XCTAssertEqual(rows["text"]?.1, "Cuisine")
        XCTAssertEqual(rows["dark"]?.0, "Réglages du terminal")
        XCTAssertEqual(rows["dark"]?.1, "dark")
        XCTAssertEqual(rows["code"]?.0, "code\ntheme: dark")
        XCTAssertEqual(rows["list"]?.0, "list\n- pain\nthème : Maison")
        XCTAssertEqual(rows["math"]?.0, "math\n2+2\nthème : Calculs")
        XCTAssertEqual(rows["timer"]?.0, "timer\ncountdown 10:00\nthème : Cuisine")
        XCTAssertEqual(rows["prose"]?.0, prose)
        XCTAssertEqual(rows["broken"]?.0, "Abîmée\nthème : Cuisine")
        XCTAssertEqual(rows["cleared"]?.0, "Tarte\nthème : Desserts")
        for uuid in ["code", "list", "math", "timer", "prose", "broken", "cleared"] { XCTAssertNil(rows[uuid]?.1, uuid) }
    }

    /// Pourquoi `eraseDatabaseOnSchemaChange` doit rester faux dans toutes les
    /// versions : vrai, une version plus ancienne effacerait toute la base
    /// en voyant une migration qu'elle ne connaît pas.
    func testErasingOnSchemaChangeWouldWipeTheDatabaseOfAnOlderApp() throws {
        let queue = try DatabaseQueue()
        try DatabaseManager.makeMigrator().migrate(queue)
        _ = try queue.write { db in
            try db.execute(sql: "INSERT INTO note (uuid, content, createdAt, updatedAt) VALUES ('n-1', 'x', ?, ?)", arguments: [t0, t0])
        }
        XCTAssertFalse(DatabaseManager.makeMigrator().eraseDatabaseOnSchemaChange)
        try migratorOf070(erasing: true).migrate(queue)
        XCTAssertEqual(try queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM note") }, 0)
    }

    // MARK: - Migration des notes

    func testShelfMigrationMovesThemeLinesOnceInTheDatabase() throws {
        let queue = try DatabaseQueue()
        try migratorOf070().migrate(queue)
        let sealed = "vault: Coffre\nANVAULT1.AAAAAAAAAAAAAAAAAAAAAA.600000.AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        try queue.write { db in
            for (uuid, content, archived, deleted, keyword) in [
                ("a", "Tarte\nthème : Cuisine", 0, 0, ""), ("b", "Facture\nthème : Argent & papiers", 1, 0, ""),
                ("c", "Vieille\nthème : Cuisine", 0, 1, ""), ("d", "Rien", 0, 0, ""), ("e", sealed + "\nthème : X", 0, 0, "vault"),
            ] {
                try db.execute(sql: """
                    INSERT INTO note (uuid, content, keyword, archived, isDeleted, lastModifiedByDeviceId, createdAt, updatedAt)
                    VALUES (?, ?, ?, ?, ?, 'phone', ?, ?)
                    """, arguments: [uuid, content, keyword, archived, deleted, t0, t0])
            }
        }
        try DatabaseManager.makeMigrator().migrate(queue)
        let notes = try queue.read { db in
            Dictionary(uniqueKeysWithValues: try Note.fetchAll(db).map { ($0.uuid, $0) })
        }
        XCTAssertEqual(notes["a"]?.content, "Tarte")
        XCTAssertEqual(notes["a"]?.shelf, "Cuisine")
        XCTAssertEqual(ms(notes["a"]?.shelfUpdatedAt), ms(t0))
        XCTAssertEqual(ms(notes["a"]?.updatedAt), ms(t0) + 1)
        XCTAssertEqual(notes["a"]?.lastModifiedByDeviceId, "phone")
        XCTAssertEqual(notes["b"]?.shelf, "Argent & papiers")
        XCTAssertEqual(notes["c"]?.content, "Vieille\nthème : Cuisine")
        XCTAssertNil(notes["c"]?.shelf)
        XCTAssertNil(notes["d"]?.shelfUpdatedAt)
        XCTAssertEqual(ms(notes["d"]?.updatedAt), ms(t0))
        XCTAssertNil(notes["e"]?.shelf)
        XCTAssertTrue(notes["e"]?.content.hasSuffix("thème : X") ?? false)
        // Rejouée : plus rien.
        XCTAssertEqual(try queue.write { try DatabaseManager.migrateShelves($0) }, 0)
    }

    // MARK: - Ranger sans conflit

    func testShelfChangeNeverTouchesTheTextDateOrDevice() throws {
        let created = Note.create(Note(uuid: "n-1", content: "Tarte", lastModifiedByDeviceId: "x", createdAt: t0, updatedAt: t0), preservingDates: true)
        let before = try XCTUnwrap(Note.fetchByUUID("n-1"))
        XCTAssertTrue(Note.setShelf("Cuisine", forUUID: "n-1"))
        let after = try XCTUnwrap(Note.fetchByUUID("n-1"))
        XCTAssertEqual(after.shelf, "Cuisine")
        XCTAssertNotNil(after.shelfUpdatedAt)
        XCTAssertEqual(after.content, before.content)
        XCTAssertEqual(after.updatedAt, before.updatedAt)
        XCTAssertEqual(after.lastModifiedByDeviceId, before.lastModifiedByDeviceId)
        XCTAssertFalse(Note.setShelf("Cuisine", forUUID: "n-1"), "même étagère : rien n'est écrit")

        // Une copie en mémoire restée en retard ne ramène pas l'étagère en arrière.
        var stale = created
        stale.content = "Tarte aux pommes"
        Note.update(stale)
        XCTAssertEqual(Note.fetchByUUID("n-1")?.shelf, "Cuisine")
        Note.updateText(stale)
        XCTAssertEqual(Note.fetchByUUID("n-1")?.shelf, "Cuisine")
    }

    func testNoteMovedIntoTheVaultLosesItsShelf() throws {
        _ = Note.create(Note(uuid: "n-1", content: "Codes", createdAt: t0, updatedAt: t0), preservingDates: true)
        Note.setShelf("Argent & papiers", forUUID: "n-1", at: t0)
        var note = try XCTUnwrap(Note.fetchByUUID("n-1"))
        note.content = "vault: Codes\nANVAULT1.AAAAAAAAAAAAAAAAAAAAAA.600000.AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        let before = Date()
        Note.update(note)
        let stored = try XCTUnwrap(Note.fetchByUUID("n-1"))
        XCTAssertNil(stored.shelf)
        XCTAssertGreaterThanOrEqual(ms(stored.shelfUpdatedAt), ms(before))
        XCTAssertFalse(Note.setShelf("Banque", forUUID: "n-1"), "une note du coffre n'est jamais rangée")
        // Sur le fil : ni nom, mais la date du retrait.
        let wire = CloudNoteDTO(note: stored)
        XCTAssertNil(wire.shelf?.name)
        XCTAssertEqual(wire.shelf?.updatedAt, stored.shelfUpdatedAt.map(CloudNoteDTO.wholeMilliseconds))
    }

    /// Une date de rangement venue d'une horloge en avance : un nouveau choix
    /// (menu, ligne tapée, passage au coffre) est daté juste après elle.
    func testShelfStampsMoveForwardPastAFutureStamp() throws {
        let future = CloudNoteDTO.wholeMilliseconds(Date().addingTimeInterval(86_400))
        let note = Note.create(Note(uuid: "n-1", content: "Tarte", createdAt: t0, updatedAt: t0), preservingDates: true)
        Note.setShelf("Cuisine", forUUID: "n-1", at: future)
        XCTAssertTrue(Note.setShelf("Desserts", forUUID: "n-1", at: t0))
        XCTAssertEqual(ms(Note.fetchByUUID("n-1")?.shelfUpdatedAt), ms(future) + 1)

        var typed = try XCTUnwrap(Note.fetchByUUID("n-1"))
        typed.content = "Tarte\nthème : Goûters"
        Note.updateText(typed)
        let absorbed = try XCTUnwrap(Note.absorbTypedShelfLine(id: try XCTUnwrap(note.id), baseline: "Tarte", now: t0))
        XCTAssertEqual(absorbed.shelf, "Goûters")
        XCTAssertEqual(ms(Note.fetchByUUID("n-1")?.shelfUpdatedAt), ms(future) + 2)

        var sealed = try XCTUnwrap(Note.fetchByUUID("n-1"))
        sealed.content = "vault: Tarte\nANVAULT1.AAAAAAAAAAAAAAAAAAAAAA.600000.AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
        Note.update(sealed)
        XCTAssertNil(Note.fetchByUUID("n-1")?.shelf)
        XCTAssertEqual(ms(Note.fetchByUUID("n-1")?.shelfUpdatedAt), ms(future) + 3)
    }

    /// « thème : Courses » seul, absorbé : texte vide, mais une étagère. Ce
    /// n'est pas une note vide : ni le nettoyage ni la navigation ne la suppriment.
    func testANoteLeftWithOnlyAShelfIsNotEmpty() throws {
        let store = NoteStore()
        store.loadNotes()
        let created = try XCTUnwrap(store.addNote(content: "thème : Courses"))
        let stored = try XCTUnwrap(Note.fetchByUUID(created.uuid))
        XCTAssertEqual(stored.content, "")
        XCTAssertEqual(stored.shelf, "Courses")
        XCTAssertFalse(stored.isDisposable)
        XCTAssertFalse(Note.deleteIfStillBlank(stored))
        store.deleteEmptyNotes()
        XCTAssertFalse(try XCTUnwrap(Note.fetchByUUID(created.uuid)).isDeleted)
    }

    func testModeNotesKeepTheirThemeLinesWhenCreated() throws {
        let store = NoteStore()
        store.loadNotes()
        for content in ["list\n- pain\nthème : Maison", "code\ntheme: dark", "timer\ncountdown 10:00\nthème : Cuisine"] {
            let created = try XCTUnwrap(store.addNote(content: content))
            XCTAssertEqual(Note.fetchByUUID(created.uuid)?.content, content)
            XCTAssertNil(Note.fetchByUUID(created.uuid)?.shelf)
        }
    }

    func testCreatingANoteWithAThemeLineShelvesIt() throws {
        let store = NoteStore()
        store.loadNotes()
        let created = try XCTUnwrap(store.addNote(content: "Tarte\nthème : Cuisine"))
        XCTAssertEqual(Note.fetchByUUID(created.uuid)?.content, "Tarte")
        XCTAssertEqual(Note.fetchByUUID(created.uuid)?.shelf, "Cuisine")
        let inbox = try XCTUnwrap(store.createNoteKeepingSelection(content: "Lait\nthème : Courses"))
        XCTAssertEqual(Note.fetchByUUID(inbox.uuid)?.shelf, "Courses")
    }

    // MARK: - NoteStore : ligne tapée, menu, JEV

    func testTypedThemeLineBecomesTheShelfWhenLeavingTheNote() throws {
        let store = NoteStore()
        store.loadNotes()
        let first = try XCTUnwrap(store.addNote(content: "Tarte"))
        var typed = try XCTUnwrap(store.currentNote)
        typed.content = "Tarte\nthème : Cuisine"
        store.edit(typed)
        // Pendant la frappe : la ligne reste (le curseur ne saute pas).
        store.flushPendingSaves()
        XCTAssertEqual(Note.fetchByUUID(first.uuid)?.content, "Tarte\nthème : Cuisine")
        XCTAssertNil(Note.fetchByUUID(first.uuid)?.shelf)

        _ = store.addNote()  // on quitte la note
        let stored = try XCTUnwrap(Note.fetchByUUID(first.uuid))
        XCTAssertEqual(stored.content, "Tarte")
        XCTAssertEqual(stored.shelf, "Cuisine")

        // Une ligne déjà là à l'ouverture reste du texte.
        let settings = Note.create(Note(content: "code\ntheme: dark", position: 99))
        store.loadNotes()
        store.selectNote(id: try XCTUnwrap(settings.id))
        store.leaveOpenNote()
        XCTAssertEqual(Note.fetchByUUID(settings.uuid)?.content, "code\ntheme: dark")
        XCTAssertNil(Note.fetchByUUID(settings.uuid)?.shelf)
    }

    func testMenuShelfWinsOverAPendingTypedLine() throws {
        let store = NoteStore()
        store.loadNotes()
        _ = try XCTUnwrap(store.addNote(content: "Tarte"))
        var typed = try XCTUnwrap(store.currentNote)
        typed.content = "Tarte\nthème : Desserts"
        store.edit(typed)
        store.setTheme("Cuisine", for: try XCTUnwrap(store.currentNote))
        store.leaveOpenNote()
        let stored = try XCTUnwrap(Note.fetchByUUID(typed.uuid))
        XCTAssertEqual(stored.shelf, "Cuisine")
        XCTAssertEqual(stored.content, "Tarte")
        XCTAssertEqual(store.theme(of: stored) ?? "Cuisine", "Cuisine")
    }

    func testRangerViaTheMenuOnlyChangesTheShelf() throws {
        let store = NoteStore()
        store.loadNotes()
        let note = try XCTUnwrap(store.addNote(content: "Tarte aux pommes"))
        let before = try XCTUnwrap(Note.fetchByUUID(note.uuid))
        store.setTheme("Cuisine", for: before)
        let after = try XCTUnwrap(Note.fetchByUUID(note.uuid))
        XCTAssertEqual(after.shelf, "Cuisine")
        XCTAssertEqual(after.content, before.content)
        XCTAssertEqual(after.updatedAt, before.updatedAt)
        store.setTheme(nil, for: after)
        XCTAssertNil(Note.fetchByUUID(note.uuid)?.shelf)
        XCTAssertNotNil(Note.fetchByUUID(note.uuid)?.shelfUpdatedAt, "le retrait est daté : il se propage")
    }

    // MARK: - Nextcloud face à la 0.7.0

    @discardableResult
    private func sync(_ server: FakeNextcloud) async throws -> NextcloudNotesReport {
        var current = state
        let report = try await SyncEngine.syncNotes(remote: server, state: &current, now: Date(), deviceID: "mac-test", attachmentsRoot: attachmentsRoot)
        state = current
        return report
    }

    /// La migration des notes sur la base ouverte (hors contexte async : l'écriture GRDB synchrone).
    @discardableResult
    private func migrateNow() throws -> Int {
        try DatabaseManager.shared.getDBQueue().write { try DatabaseManager.migrateShelves($0) }
    }

    /// Ce qu'écrit une 0.7.0 : le même JSON, sans les clés de l'étagère.
    private func putAs070(_ server: FakeNextcloud, _ dto: CloudNoteDTO) {
        var object = try! JSONSerialization.jsonObject(with: CloudJSONCoder.makeEncoder().encode(dto)) as! [String: Any]
        object["shelf"] = nil
        object["shelfUpdatedAt"] = nil
        server.putRaw(dto.uuid, String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self))
    }

    private func makeOriginalNotes() {
        for (uuid, content) in [("note-a", "Tarte\nthème : Cuisine"), ("note-b", "Rappeler Jeanne")] {
            // Écrites directement : `Note.create` rangerait la note tout de suite.
            _ = try? DatabaseManager.shared.getDBQueue().write { db in
                try db.execute(sql: """
                    INSERT INTO note (uuid, content, keyword, title, position, isPinned, archived, isDeleted, lastModifiedByDeviceId,
                                      aiSummary, createdAt, updatedAt)
                    VALUES (?, ?, '', '', 0, 0, 0, 0, 'phone-070', '', ?, ?)
                    """, arguments: [uuid, content, t0, t0])
            }
        }
    }

    func testAfterMigrationOnlyShelvedNotesAreSentOnceAndASecondDeviceSendsNothing() async throws {
        let server = FakeNextcloud()
        makeOriginalNotes()
        for note in Note.fetchAll() { putAs070(server, CloudNoteDTO(note: note)) }
        // Avant la mise à jour : tout est déjà sur le serveur, rien ne part.
        var report = try await sync(server)
        XCTAssertEqual(report.sent, 0)

        // Mise à jour : la migration passe, puis la synchro.
        XCTAssertEqual(try migrateNow(), 1)
        server.clearRequests()
        report = try await sync(server)
        XCTAssertEqual(report.sent, 1)
        XCTAssertTrue(server.requests.contains { $0.hasPrefix("PUT note-a") })
        XCTAssertFalse(server.requests.contains { $0.hasPrefix("PUT note-b") })
        XCTAssertEqual(server.note("note-a")?.shelf, ShelfState(name: "Cuisine", updatedAt: t0))
        XCTAssertEqual(server.note("note-a")?.content, "Tarte")
        report = try await sync(server)
        XCTAssertEqual(report.sent, 0, "envoyée une fois")

        // Deuxième appareil : mêmes notes d'origine, même migration, aucun état de synchro.
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        state = NextcloudSyncState()
        makeOriginalNotes()
        try migrateNow()
        server.clearRequests()
        report = try await sync(server)
        XCTAssertEqual(report.sent, 0)
        XCTAssertEqual(report.received, 0)
        XCTAssertFalse(server.requests.contains { $0.hasPrefix("PUT note-") })
    }

    func testACopyWrittenByA070KeepsTheShelfAndPutsItBackOnce() async throws {
        let server = FakeNextcloud()
        _ = Note.create(Note(uuid: "note-a", content: "Tarte", createdAt: t0, updatedAt: t0), preservingDates: true)
        Note.setShelf("Cuisine", forUUID: "note-a", at: t0)
        try await sync(server)
        XCTAssertEqual(server.note("note-a")?.shelf?.name, "Cuisine")

        // Une 0.7.0 modifie le texte et réécrit le fichier sans les clés.
        let edited = try XCTUnwrap(server.note("note-a"))
        let phone = Note(uuid: "note-a", content: "Tarte\nfour 180", lastModifiedByDeviceId: "phone-070",
                         createdAt: edited.createdAt, updatedAt: Date())
        putAs070(server, CloudNoteDTO(note: phone))
        var report = try await sync(server)
        XCTAssertEqual(Note.fetchByUUID("note-a")?.content, "Tarte\nfour 180")
        XCTAssertEqual(Note.fetchByUUID("note-a")?.shelf, "Cuisine")
        XCTAssertEqual(report.sent, 1, "l'étagère retourne dans le fichier")
        XCTAssertEqual(server.note("note-a")?.shelf?.name, "Cuisine")
        report = try await sync(server)
        XCTAssertEqual(report.sent, 0)

        // Puis elle y ajoute une ligne de thème : absorbée, plus récente que le rangement.
        let lined = Note(uuid: "note-a", content: "Tarte\nfour 180\nthème : Desserts", lastModifiedByDeviceId: "phone-070",
                         createdAt: edited.createdAt, updatedAt: Date().addingTimeInterval(1))
        putAs070(server, CloudNoteDTO(note: lined))
        try await sync(server)
        let stored = try XCTUnwrap(Note.fetchByUUID("note-a"))
        XCTAssertEqual(stored.content, "Tarte\nfour 180")
        XCTAssertEqual(stored.shelf, "Desserts")
        XCTAssertEqual(stored.lastModifiedByDeviceId, "phone-070")
        XCTAssertEqual(server.note("note-a")?.content, "Tarte\nfour 180")
    }

    // MARK: - Wi-Fi : un téléphone en 0.7.0

    #if os(macOS)
    func testA070PhoneOverWiFiNeverClearsTheShelf() throws {
        _ = Note.create(Note(uuid: "note-a", content: "Tarte", createdAt: t0, updatedAt: t0), preservingDates: true)
        Note.setShelf("Cuisine", forUUID: "note-a", at: t0)
        let store = LANDatabaseNoteStore(attachmentsRoot: attachmentsRoot)
        let mine = try XCTUnwrap(Note.fetchByUUID("note-a"))
        var oldPhone = CloudNoteDTO(note: mine)
        oldPhone.shelf = nil  // décodée sans les clés
        // La même note renvoyée par le téléphone : rien n'est écrit, l'étagère reste.
        XCTAssertEqual(store.mergeReportingWrite(incoming: oldPhone, now: Date())?.written, false)
        XCTAssertEqual(Note.fetchByUUID("note-a")?.shelf, "Cuisine")
        // Le téléphone garde sa copie sans les clés : à chaque passe, rien ne repart.
        for _ in 0..<3 {
            XCTAssertFalse(SyncEngine.shouldUploadLocal(local: oldPhone, remote: CloudNoteDTO(note: try XCTUnwrap(Note.fetchByUUID("note-a"))),
                                                        policy: .lan))
        }
        // Le téléphone à jour face à un Mac en 0.7.0 (copie sans les clés) ne renvoie rien en boucle.
        XCTAssertFalse(SyncEngine.shouldUploadLocal(local: CloudNoteDTO(note: mine), remote: oldPhone, policy: .lan))
    }
    #endif

    // MARK: - Export Markdown

    func testMarkdownExportEndsWithTheShelfAndImportReadsItBack() throws {
        var note = Note(uuid: "n-1", content: "Repérage\n![image](att:p.jpg)")
        note.shelf = "Tournage"
        let markdown = NoteShelves.markdownText(of: note)
        XCTAssertEqual(markdown, "Repérage\nthème : Tournage\n![image](att:p.jpg)")
        XCTAssertEqual(NoteShelves.finalLine(markdown), NoteShelves.Absorbed(content: note.content, shelf: "Tournage"))
        note.shelf = nil
        XCTAssertEqual(NoteShelves.markdownText(of: note), note.content)
    }
}
