import GRDB
import XCTest
@testable import AlphaNote

/// Un UUID de note ou un nom de pièce jointe reçu d'une synchro ne doit jamais
/// servir de chemin hors du dossier `attachments` (faille N1 : supprimer une
/// note d'UUID `../../../../Movies` supprimait ~/Movies).
/// Tout se passe dans un dossier temporaire ou une base en mémoire.
final class NoteIdentifierTests: XCTestCase {
    private var sandbox: URL!
    private var root: URL!
    private let fm = FileManager.default

    private let hostileUUIDs = [
        "../../../../Movies", "..", ".", "", "a/b", "a\\b", "/etc", "~", "a.b", "a b", "é",
        "%2e%2e", "ok\n", "\nok", "ok\0", "a\u{301}", String(repeating: "a", count: 101),
        // Même identifiant qu'une autre note, à la casse près (voir testCaseVariant…).
        "NOTE-A", "Note-a", "0B6E1D3C-1111-4222-8333-444455556666"
    ]

    override func setUpWithError() throws {
        try super.setUpWithError()
        // Même disposition que la réalité : <maison>/Library/Application Support/AlphaNote/attachments.
        sandbox = fm.temporaryDirectory.appendingPathComponent("AlphaNoteTests-\(UUID().uuidString)", isDirectory: true)
        root = sandbox.appendingPathComponent("Library/Application Support/AlphaNote/attachments", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: sandbox)
        try super.tearDownWithError()
    }

    private func write(_ text: String, to url: URL) throws {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    // MARK: Règles

    func testValidUUIDs() {
        for good in ["0b6e1d3c-1111-4222-8333-444455556666", "note-1", "a_b-9", "ios-0b6e1d3c", "q-caf34eb9f9a129be131d2a72d044bee6",
                     String(repeating: "a", count: 100)] {
            XCTAssertTrue(NoteIdentifier.isValidUUID(good), good)
        }
        for bad in hostileUUIDs {
            XCTAssertFalse(NoteIdentifier.isValidUUID(bad), bad.debugDescription)
        }
    }

    func testValidAttachmentNames() {
        for good in ["3f2a-9c.m4a", "photo_1.JPG", "a", "a..b", "-a.jpg"] {
            XCTAssertTrue(NoteIdentifier.isValidAttachmentName(good), good)
        }
        for bad in ["", ".", "..", ".part", ".a.jpg", "a/b.m4a", "a\\b", "a b.m4a", "é.m4a", "a.m4a\n", "a\0.jpg",
                    String(repeating: "a", count: 201)] {
            XCTAssertFalse(NoteIdentifier.isValidAttachmentName(bad), bad.debugDescription)
        }
    }

    /// Même valeur attendue que le test Android (NoteIdentifierTest.kt).
    func testQuarantineUUIDIsStableAndValid() {
        let replacement = NoteIdentifier.quarantineUUID(for: "../../../../Movies")
        XCTAssertEqual(replacement, "q-caf34eb9f9a129be131d2a72d044bee6")
        XCTAssertTrue(NoteIdentifier.isValidUUID(replacement))
        XCTAssertEqual(NoteIdentifier.quarantineUUID(for: ""), "q-e3b0c44298fc1c149afbf4c8996fb924")
    }

    func testReferencesNeverNameDotFiles() {
        let content = "![image](att:..)\n![image](att:.)\n![audio](att:.cache.m4a)\n![image](att:ok.jpg)\n![audio](att:-b.m4a)"
        XCTAssertEqual(NoteAttachments.names(in: content), ["ok.jpg", "-b.m4a"])
        XCTAssertFalse(NoteAttachments.isImageLine("![image](att:..)"))
        XCTAssertTrue(NoteAttachments.isImageLine("![image](att:ok.jpg)"))
    }

    // MARK: Disque

    /// Le scénario de la faille : la note reçue porte l'UUID `../../../../Movies`.
    func testRemoveAllNeverLeavesTheAttachmentsFolder() throws {
        let rush = sandbox.appendingPathComponent("Movies/Projet/rush001.mov")
        try write("rushes", to: rush)
        // Le chemin que l'ancien code supprimait désigne bien le faux ~/Movies.
        XCTAssertEqual(root.appendingPathComponent("../../../../Movies").standardizedFileURL.path,
                       sandbox.appendingPathComponent("Movies").standardizedFileURL.path)

        for uuid in hostileUUIDs {
            XCTAssertNil(NoteAttachments.directory(noteUUID: uuid, root: root), uuid.debugDescription)
            XCTAssertFalse(NoteAttachments.removeAll(noteUUID: uuid, root: root), uuid.debugDescription)
        }
        XCTAssertTrue(fm.fileExists(atPath: rush.path))
        XCTAssertTrue(fm.fileExists(atPath: root.path))
    }

    func testRemoveAllDeletesOnlyTheNoteFolder() throws {
        try write("a", to: root.appendingPathComponent("note-a/a.jpg"))
        try write("b", to: root.appendingPathComponent("note-b/b.jpg"))

        XCTAssertTrue(NoteAttachments.removeAll(noteUUID: "note-b", root: root))
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("note-b").path))
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("note-a/a.jpg").path))
    }

    /// Une pièce jointe nommée « .. » visait le dossier `attachments` entier.
    func testRemoveNeverLeavesTheNoteFolder() throws {
        let other = root.appendingPathComponent("note-a/a.jpg")
        let mine = root.appendingPathComponent("note-b/b.jpg")
        try write("a", to: other)
        try write("b", to: mine)

        for name in ["..", ".", "../note-a/a.jpg", "../note-a", "/etc/hosts", "", ".b.jpg", "b.jpg\n"] {
            XCTAssertNil(NoteAttachments.fileURL(noteUUID: "note-b", name: name, root: root), name.debugDescription)
            XCTAssertFalse(NoteAttachments.remove(noteUUID: "note-b", name: name, root: root), name.debugDescription)
        }
        XCTAssertFalse(NoteAttachments.remove(noteUUID: "../note-a", name: "a.jpg", root: root))
        XCTAssertTrue(fm.fileExists(atPath: other.path))
        XCTAssertTrue(fm.fileExists(atPath: mine.path))

        XCTAssertTrue(NoteAttachments.remove(noteUUID: "note-b", name: "b.jpg", root: root))
        XCTAssertFalse(fm.fileExists(atPath: mine.path))
        XCTAssertTrue(fm.fileExists(atPath: other.path))
    }

    /// Sur le disque d'un Mac (insensible à la casse), `attachments/NOTE-A` et
    /// `attachments/note-a` sont le même dossier : une note piégée d'UUID
    /// `NOTE-A` ne doit ni lire ni vider les pièces jointes de la note `note-a`.
    func testCaseVariantOfAnotherNoteCannotTouchItsAttachments() throws {
        let victim = root.appendingPathComponent("note-a/photo.jpg")
        try write("photo", to: victim)

        for variant in ["NOTE-A", "Note-A", "note-A"] {
            XCTAssertFalse(NoteIdentifier.isValidUUID(variant), variant)
            XCTAssertNil(NoteAttachments.directory(noteUUID: variant, root: root), variant)
            XCTAssertNil(NoteAttachments.fileURL(noteUUID: variant, name: "photo.jpg", root: root), variant)
            XCTAssertFalse(NoteAttachments.removeAll(noteUUID: variant, root: root), variant)
            XCTAssertFalse(NoteAttachments.remove(noteUUID: variant, name: "photo.jpg", root: root), variant)
        }
        XCTAssertTrue(fm.fileExists(atPath: victim.path))

        // Elle n'entre pas non plus en base, ni par Nextcloud ni par le Wi-Fi.
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        XCTAssertNotNil(Note.mergeFromSync(CloudNoteDTO(note: Note(uuid: "note-a", content: "la vraie")), lastSyncedAt: nil))
        XCTAssertNil(Note.mergeFromSync(CloudNoteDTO(note: Note(uuid: "NOTE-A", content: "")), lastSyncedAt: nil))
        XCTAssertEqual(Note.fetchAllIncludingDeleted().map(\.uuid), ["note-a"])
        XCTAssertNil(SyncEngine.uuidFromRemoteHref("/remote.php/dav/files/paul/AlphaNote/notes/NOTE-A.json"))
        XCTAssertNil(try NextcloudWebDAVClient.decodeNote(noteJSON(uuid: "NOTE-A"), expectedUUID: "NOTE-A"))
    }

    func testFileURLOfASafeAttachment() throws {
        let url = try XCTUnwrap(NoteAttachments.fileURL(noteUUID: "note-a", name: "a.jpg", root: root))
        XCTAssertEqual(url.standardizedFileURL.path, root.standardizedFileURL.path + "/note-a/a.jpg")
    }

    // MARK: Entrées de la synchro

    private func noteJSON(uuid: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1, "uuid": uuid, "content": "", "keyword": "", "title": "", "position": 0,
            "isPinned": false, "archived": false, "isDeleted": false,
            "createdAt": "2026-12-01T10:00:00.000Z", "updatedAt": "2026-12-01T10:00:00.000Z",
            "lastModifiedByDeviceId": "x"
        ])
    }

    /// Fichier `notes/evil.json` dont le champ uuid est un chemin : ignoré.
    func testNextcloudNoteMustCarryTheUUIDOfItsFileName() throws {
        XCTAssertNil(try NextcloudWebDAVClient.decodeNote(noteJSON(uuid: "../../../../Movies"), expectedUUID: "evil"))
        XCTAssertNil(try NextcloudWebDAVClient.decodeNote(noteJSON(uuid: "autre"), expectedUUID: "evil"))
        XCTAssertNil(try NextcloudWebDAVClient.decodeNote(noteJSON(uuid: "a.b"), expectedUUID: "a.b"))
        XCTAssertEqual(try NextcloudWebDAVClient.decodeNote(noteJSON(uuid: "note-1"), expectedUUID: "note-1")?.uuid, "note-1")
    }

    func testRemoteHrefWithUnsafeNameIsSkipped() {
        let base = "/remote.php/dav/files/paul/AlphaNote/notes/"
        XCTAssertEqual(SyncEngine.uuidFromRemoteHref(base + "0b6e1d3c-1111-4222-8333-444455556666.json"),
                       "0b6e1d3c-1111-4222-8333-444455556666")
        for name in ["..%2F..%2F..%2F..%2FMovies.json", "%2E%2E.json", "a%20b.json", "a.b.json", ".json", "..json"] {
            XCTAssertNil(SyncEngine.uuidFromRemoteHref(base + name), name)
        }
    }

    func testMergeFromSyncRefusesUnsafeUUID() throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        XCTAssertNil(Note.mergeFromSync(CloudNoteDTO(note: Note(uuid: "../../../../Movies", content: "piège")), lastSyncedAt: nil))
        XCTAssertTrue(Note.fetchAllIncludingDeleted().isEmpty)
        XCTAssertNotNil(Note.mergeFromSync(CloudNoteDTO(note: Note(uuid: "note-1", content: "ok")), lastSyncedAt: nil))
        XCTAssertEqual(Note.fetchAllIncludingDeleted().map(\.uuid), ["note-1"])
    }

    // MARK: Quarantaine au lancement

    /// Une note piégée déjà en base (reçue avant le correctif) reçoit un UUID
    /// sûr ; rien n'est supprimé, ni note ni fichier.
    func testQuarantineRenumbersUnsafeNotesWithoutDeletingAnything() throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        let queue = DatabaseManager.shared.getDBQueue()
        let kept = Note.create(Note(content: "note normale"))
        try queue.write { db in
            try db.execute(sql: "INSERT INTO note (uuid, content, title, lastSyncedAt) VALUES (?, ?, ?, ?)",
                           arguments: ["../../../../Movies", "piège", "", Date()])
        }
        XCTAssertEqual(Note.fetchAllIncludingDeleted().count, 2)

        let moved = DatabaseManager.shared.quarantineInvalidNoteUUIDsForTesting()
        XCTAssertEqual(moved.map(\.originalUUID), ["../../../../Movies"])
        XCTAssertEqual(moved.map(\.newUUID), ["q-caf34eb9f9a129be131d2a72d044bee6"])
        XCTAssertEqual(DatabaseManager.shared.quarantinedNotes, moved)

        let notes = Note.fetchAllIncludingDeleted()
        XCTAssertEqual(notes.count, 2)
        XCTAssertTrue(notes.allSatisfy { NoteIdentifier.isValidUUID($0.uuid) })
        XCTAssertEqual(Note.fetchByUUID(kept.uuid)?.content, "note normale")
        let quarantined = try XCTUnwrap(Note.fetchByUUID("q-caf34eb9f9a129be131d2a72d044bee6"))
        XCTAssertEqual(quarantined.content, "piège")
        XCTAssertFalse(quarantined.isDeleted)
        XCTAssertNil(quarantined.lastSyncedAt)

        // Supprimer la note mise en quarantaine ne touche plus que son propre dossier.
        let rush = sandbox.appendingPathComponent("Movies/Projet/rush001.mov")
        try write("rushes", to: rush)
        XCTAssertTrue(NoteAttachments.removeAll(noteUUID: quarantined.uuid, root: root))
        XCTAssertTrue(fm.fileExists(atPath: rush.path))

        // Rejouée, la quarantaine ne trouve plus rien ; l'historique reste.
        XCTAssertTrue(DatabaseManager.shared.quarantineInvalidNoteUUIDsForTesting().isEmpty)
        let stored = try queue.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM app_state WHERE key = ?", arguments: [DatabaseManager.quarantineStateKey])
        }
        XCTAssertTrue(try XCTUnwrap(stored).contains("q-caf34eb9f9a129be131d2a72d044bee6"))
    }

    func testQuarantineAvoidsCollisions() throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        let queue = DatabaseManager.shared.getDBQueue()
        try queue.write { db in
            for uuid in ["q-caf34eb9f9a129be131d2a72d044bee6", "../../../../Movies"] {
                try db.execute(sql: "INSERT INTO note (uuid, content) VALUES (?, ?)", arguments: [uuid, uuid])
            }
        }
        let moved = DatabaseManager.shared.quarantineInvalidNoteUUIDsForTesting()
        XCTAssertEqual(moved.count, 1)
        let uuids = Note.fetchAllIncludingDeleted().map(\.uuid)
        XCTAssertEqual(Set(uuids).count, 2)
        XCTAssertTrue(uuids.allSatisfy(NoteIdentifier.isValidUUID))
    }
}
