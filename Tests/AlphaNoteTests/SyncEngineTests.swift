import Combine
import GRDB
import XCTest
@testable import AlphaNote

/// Serveur Nextcloud en mémoire : un fichier JSON et un ETag par note, et la
/// liste des requêtes reçues. Les lectures parallèles de la synchro passent
/// par un verrou.
final class FakeNextcloud: NextcloudNoteRemote, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: (data: Data, etag: String)] = [:]
    private var log: [String] = []
    private var etagCounter = 0
    /// Appelé à chaque lecture d'une note, avant la réponse.
    var onFetch: ((String) -> Void)?
    /// Appelé au prochain envoi de cette note, avant la réponse (un autre appareil l'écrit entre-temps).
    var beforePut: [String: () -> Void] = [:]
    var manifestFails = false

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    var requests: [String] { locked { log } }
    func clearRequests() { locked { log.removeAll() } }

    /// Écrit le fichier d'une note (comme un autre appareil) ; rend son nouvel ETag.
    @discardableResult
    func put(_ dto: CloudNoteDTO) -> String {
        locked { write(dto.uuid, try! CloudJSONCoder.makeEncoder().encode(dto)) }
    }

    func putRaw(_ uuid: String, _ text: String) { locked { _ = write(uuid, Data(text.utf8)) } }
    func raw(_ uuid: String) -> String? { locked { files[uuid].map { String(decoding: $0.data, as: UTF8.self) } } }
    func etag(_ uuid: String) -> String? { locked { files[uuid]?.etag } }
    func note(_ uuid: String) -> CloudNoteDTO? {
        locked { files[uuid].flatMap { try? CloudJSONCoder.makeDecoder().decode(CloudNoteDTO.self, from: $0.data) } }
    }

    private func write(_ uuid: String, _ data: Data) -> String {
        etagCounter += 1
        let etag = "\"e\(etagCounter)\""
        files[uuid] = (data, etag)
        return etag
    }

    func listNotes() async throws -> [RemoteFileEntry] {
        locked {
            log.append("PROPFIND")
            return files.keys.sorted().map { RemoteFileEntry(href: "/remote.php/dav/files/test/AlphaNote/notes/\($0).json", etag: files[$0]?.etag) }
        }
    }

    func fetchNote(uuid: String) async throws -> RemoteNotePayload? {
        let hook = locked { () -> ((String) -> Void)? in
            log.append("GET \(uuid)")
            return onFetch
        }
        hook?(uuid)
        guard let file = locked({ files[uuid] }) else { return nil }
        guard let dto = try NextcloudWebDAVClient.decodeNote(file.data, expectedUUID: uuid) else { return nil }
        return RemoteNotePayload(dto: dto, etag: file.etag)
    }

    func uploadNote(_ dto: CloudNoteDTO, etag: String?) async throws -> String? {
        let hook = locked { () -> (() -> Void)? in
            log.append(etag.map { "PUT \(dto.uuid) If-Match \($0)" } ?? "PUT \(dto.uuid)")
            return beforePut.removeValue(forKey: dto.uuid)
        }
        hook?()
        return try locked {
            if let etag, files[dto.uuid]?.etag != etag { throw NextcloudClientError.httpStatus(412) }
            return write(dto.uuid, try CloudJSONCoder.makeEncoder().encode(dto))
        }
    }

    func deleteNote(uuid: String) async throws {
        locked {
            log.append("DELETE \(uuid)")
            files[uuid] = nil
        }
    }

    func deleteAttachments(noteUUID: String) async throws { locked { log.append("DELETE attachments/\(noteUUID)") } }

    func uploadManifest(_ manifest: ManifestDTO) async throws {
        try locked {
            log.append("PUT manifest")
            if manifestFails { throw NextcloudClientError.httpStatus(500) }
        }
    }
}

/// Synchro Nextcloud et règle de fusion partagée avec le Wi-Fi : décisions
/// d'envoi, enregistrement des notes reçues. Base en mémoire, faux serveur,
/// dossier de pièces jointes temporaire : jamais le réseau ni les vraies notes.
final class SyncEngineTests: XCTestCase {
    private var state = NextcloudSyncState()
    private var attachmentsRoot: URL!
    /// Une heure avant le test : `Note.update` (maintenant) est toujours plus récent.
    private let t0 = CloudNoteDTO.wholeMilliseconds(Date().addingTimeInterval(-3600))

    override func setUpWithError() throws {
        try super.setUpWithError()
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        attachmentsRoot = FileManager.default.temporaryDirectory.appendingPathComponent("SyncEngineTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: attachmentsRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: attachmentsRoot)
        try super.tearDownWithError()
    }

    @discardableResult
    private func sync(_ server: FakeNextcloud, now: Date = Date()) async throws -> NextcloudNotesReport {
        try await SyncEngine.syncNotes(remote: server, state: &state, now: now, deviceID: "mac-test", attachmentsRoot: attachmentsRoot)
    }

    /// Version d'une note écrite par un autre appareil.
    private func dto(_ uuid: String, _ content: String, updatedAt: Date, device: String = "android-phone", deleted: Bool = false) -> CloudNoteDTO {
        CloudNoteDTO(note: Note(uuid: uuid, content: content, isDeleted: deleted, deletedAt: deleted ? updatedAt : nil,
                                lastModifiedByDeviceId: device, createdAt: t0, updatedAt: updatedAt))
    }

    @discardableResult
    private func createLocal(_ uuid: String, _ content: String, updatedAt: Date? = nil) -> Note {
        Note.create(Note(uuid: uuid, content: content, createdAt: t0, updatedAt: updatedAt ?? t0), preservingDates: true)
    }

    private func edit(_ uuid: String, _ change: (inout Note) -> Void) throws {
        var note = try XCTUnwrap(Note.fetchByUUID(uuid))
        change(&note)
        Note.update(note)
    }

    // MARK: Dates à la milliseconde

    /// Une note lue en base et la même note lue dans son fichier JSON sont
    /// égales : sinon le Mac renvoie au serveur des notes qu'il vient d'en recevoir.
    func testDatabaseAndJSONDatesCompareEqual() throws {
        let base = 1_797_770_096.0 // 2026-12-20, en secondes depuis 1970
        var mismatches = 0
        for millisecond in 0..<1000 {
            let date = Date(timeIntervalSince1970: base + Double(millisecond) / 1000)
            let note = Note.create(Note(uuid: "ms-\(millisecond)", content: "x", createdAt: date, updatedAt: date), preservingDates: true)
            let stored = try XCTUnwrap(Note.fetchByUUID(note.uuid))
            let local = CloudNoteDTO(note: stored)
            let decoded = try CloudJSONCoder.makeDecoder().decode(CloudNoteDTO.self, from: CloudJSONCoder.makeEncoder().encode(local))
            if local != decoded || SyncEngine.shouldUploadLocal(local: local, remote: decoded) {
                mismatches += 1
            }
        }
        XCTAssertEqual(mismatches, 0)
    }

    /// Un fichier dont les dates n'ont pas de millisecondes (anciennes versions
    /// Android, autre outil) se lit au lieu d'arrêter la synchro.
    func testDatesWithoutMillisecondsAreRead() throws {
        let json = """
        {"schemaVersion":1,"uuid":"note-1","content":"x","keyword":"","title":"","position":0,"isPinned":false,
         "archived":false,"isDeleted":false,"deletedAt":null,"createdAt":"2027-01-15T08:00:00Z",
         "updatedAt":"2027-01-15T08:00:00.5+01:00","lastModifiedByDeviceId":"android-1"}
        """
        let dto = try XCTUnwrap(NextcloudWebDAVClient.decodeNote(Data(json.utf8), expectedUUID: "note-1"))
        XCTAssertEqual(dto.createdAt, ISO8601DateFormatter().date(from: "2027-01-15T08:00:00Z"))
        XCTAssertEqual(dto.updatedAt.timeIntervalSince(dto.createdAt), -3599.5, accuracy: 0.0001)
    }

    // MARK: Empreinte et décision d'envoi

    /// Même empreinte qu'Android (`CloudNoteDtoSignatureTest`) pour la même note.
    func testSyncSignatureMatchesAndroid() {
        var note = Note(uuid: "0b6e1d3c-aaaa-4bbb-8ccc-444455556666", content: "list: courses\nlait", position: 3, isPinned: true,
                        lastModifiedByDeviceId: "mac-test", createdAt: Date(timeIntervalSince1970: 1_800_000_000),
                        updatedAt: Date(timeIntervalSince1970: 1_800_000_060.123))
        XCTAssertEqual(note.keyword, "list")
        XCTAssertEqual(CloudNoteDTO(note: note).syncSignature, "b3185b120555ef210207275e67be7d4ed8bf0c0f99a95eb8f325b54d2667bd22")

        note = Note(uuid: "0b6e1d3c-aaaa-4bbb-8ccc-444455556666", content: "é", archived: true, isDeleted: true,
                    deletedAt: Date(timeIntervalSince1970: 1_800_000_120), lastModifiedByDeviceId: "android-1",
                    createdAt: Date(timeIntervalSince1970: 1_800_000_000), updatedAt: Date(timeIntervalSince1970: 1_800_000_120))
        XCTAssertEqual(CloudNoteDTO(note: note).syncSignature, "34bb7aa9f8c12af74da54e862a5b29a1dac2ff9009bd52fc22bc5c95b13f448c")
    }

    /// La décision compare la note d'ici à une vraie copie de l'autre côté.
    /// Égalité parfaite des dates et de l'appareil : rien ne part (sinon les
    /// deux côtés se renverraient la note sans fin).
    func testUploadDecisionComparesRealCopies() {
        let local = dto("note-1", "ici", updatedAt: t0.addingTimeInterval(60), device: "mac")
        XCTAssertTrue(SyncEngine.shouldUploadLocal(local: local, remote: nil))
        XCTAssertFalse(SyncEngine.shouldUploadLocal(local: local, remote: local))
        XCTAssertTrue(SyncEngine.shouldUploadLocal(local: local, remote: dto("note-1", "là-bas", updatedAt: t0, device: "mac")))
        XCTAssertFalse(SyncEngine.shouldUploadLocal(local: local, remote: dto("note-1", "là-bas", updatedAt: t0.addingTimeInterval(120))))
        XCTAssertFalse(SyncEngine.shouldUploadLocal(local: local, remote: dto("note-1", "là-bas", updatedAt: t0.addingTimeInterval(60), device: "mac")))
    }

    // MARK: Passe Nextcloud

    /// Une note déjà synchronisée, modifiée puis supprimée ici, part au serveur
    /// alors que son fichier n'a pas changé (le défaut d'Android, finding 1).
    func testChangesToASyncedNoteAreSentWhileItsFileIsUnchanged() async throws {
        let server = FakeNextcloud()
        createLocal("note-1", "première version")
        try await sync(server)
        let firstETag = try XCTUnwrap(server.etag("note-1"))

        try edit("note-1") { $0.content = "deuxième version" }
        server.clearRequests()
        var report = try await sync(server)
        XCTAssertEqual(report.sent, 1)
        XCTAssertEqual(server.note("note-1")?.content, "deuxième version")
        XCTAssertTrue(server.requests.contains("PUT note-1 If-Match \(firstETag)"), "envoi conditionnel, sans relire la note")
        XCTAssertFalse(server.requests.contains("GET note-1"))

        try edit("note-1") { $0.isPinned = true }
        report = try await sync(server)
        XCTAssertEqual(server.note("note-1")?.isPinned, true)

        Note.softDelete(try XCTUnwrap(Note.fetchByUUID("note-1")))
        report = try await sync(server)
        XCTAssertEqual(report.sent, 1)
        XCTAssertEqual(server.note("note-1")?.isDeleted, true)
    }

    #if os(macOS) // la synchro Wi-Fi (LANDatabaseNoteStore) n'est pas dans l'app iOS
    /// Une modification arrivée par le Wi-Fi (estampillée synchronisée) part
    /// aussi vers Nextcloud (findings nextcloud-sync-3, lan-sync-5).
    func testNoteReceivedOverWiFiIsSentToNextcloud() async throws {
        let server = FakeNextcloud()
        createLocal("note-1", "version du Mac")
        try await sync(server)

        let phoneEdit = dto("note-1", "modifiée sur le téléphone", updatedAt: t0.addingTimeInterval(600))
        let stored = LANDatabaseNoteStore(attachmentsRoot: attachmentsRoot).merge(incoming: phoneEdit, now: Date())
        XCTAssertEqual(stored, phoneEdit)
        XCTAssertGreaterThan(try XCTUnwrap(Note.fetchByUUID("note-1")?.lastSyncedAt), phoneEdit.updatedAt)

        let report = try await sync(server)
        XCTAssertEqual(report.sent, 1)
        XCTAssertEqual(server.note("note-1"), phoneEdit)
    }
    #endif

    /// Rien n'a changé : une passe ne coûte qu'une liste (ni lecture, ni
    /// envoi, ni manifeste, ni MKCOL).
    func testIdlePassOnlyListsTheFolder() async throws {
        let server = FakeNextcloud()
        createLocal("note-1", "a")
        server.put(dto("note-2", "b", updatedAt: t0))
        let first = try await sync(server)
        XCTAssertEqual(first.sent, 1)
        XCTAssertEqual(first.received, 1)
        XCTAssertTrue(server.requests.contains("PUT manifest"))

        server.clearRequests()
        let idle = try await sync(server)
        XCTAssertEqual(server.requests, ["PROPFIND"])
        XCTAssertFalse(idle.changedAnything)
    }

    /// Un fichier illisible n'arrête rien : les autres notes passent, il est
    /// compté, et la version d'ici ne l'écrase jamais sans l'avoir lu.
    func testUnreadableFileIsSkippedAndNeverOverwritten() async throws {
        let server = FakeNextcloud()
        server.put(dto("note-1", "un", updatedAt: t0))
        server.putRaw("note-2", "{\"uuid\":\"note-2\",\"content\":")
        server.put(dto("note-3", "trois", updatedAt: t0))
        createLocal("note-2", "copie d'ici", updatedAt: t0.addingTimeInterval(60))

        let report = try await sync(server)
        XCTAssertEqual(report.skipped, 1)
        XCTAssertEqual(Note.fetchByUUID("note-1")?.content, "un")
        XCTAssertEqual(Note.fetchByUUID("note-3")?.content, "trois")
        XCTAssertEqual(server.raw("note-2"), "{\"uuid\":\"note-2\",\"content\":")
        XCTAssertFalse(server.requests.contains { $0.hasPrefix("PUT note-2") })

        // Les notes lues ne sont pas relues ; l'illisible l'est, et reste signalée.
        server.clearRequests()
        let again = try await sync(server)
        XCTAssertEqual(again.skipped, 1)
        XCTAssertEqual(server.requests, ["PROPFIND", "GET note-2"])
    }

    /// Une ligne tapée pendant que la synchro télécharge la note n'est pas
    /// remplacée par la version, plus ancienne, du serveur.
    func testEditMadeDuringDownloadIsKept() async throws {
        let server = FakeNextcloud()
        createLocal("note-1", "début")
        try await sync(server)
        server.put(dto("note-1", "version du téléphone", updatedAt: t0.addingTimeInterval(60)))
        server.onFetch = { uuid in
            guard uuid == "note-1", var current = Note.fetchByUUID(uuid) else { return }
            current.content = "début\nligne tapée pendant la synchro"
            Note.update(current)
        }

        try await sync(server)
        XCTAssertEqual(Note.fetchByUUID("note-1")?.content, "début\nligne tapée pendant la synchro")
        XCTAssertEqual(server.note("note-1")?.content, "début\nligne tapée pendant la synchro")
    }

    /// Le fichier change entre la lecture et l'envoi (412) : il est relu et
    /// fusionné ; plus récent, il est gardé ; plus ancien, la note d'ici le
    /// remplace avec son nouvel ETag. Jamais d'envoi sans condition.
    func testConflictOnUploadIsMergedNeverOverwritten() async throws {
        let server = FakeNextcloud()
        createLocal("note-1", "v1")
        try await sync(server)

        try edit("note-1") { $0.content = "v2 du Mac" }
        server.beforePut["note-1"] = { [unowned server] in
            server.put(self.dto("note-1", "v3 du téléphone", updatedAt: Date().addingTimeInterval(60)))
        }
        server.clearRequests()
        let report = try await sync(server)
        XCTAssertEqual(report.received, 1)
        XCTAssertEqual(server.note("note-1")?.content, "v3 du téléphone")
        XCTAssertEqual(Note.fetchByUUID("note-1")?.content, "v3 du téléphone")
        XCTAssertFalse(server.requests.contains("PUT note-1"))

        try edit("note-1") { $0.content = "v4 du Mac" }
        var concurrentETag: String?
        server.beforePut["note-1"] = { [unowned server] in
            concurrentETag = server.put(self.dto("note-1", "v5 plus ancienne", updatedAt: self.t0.addingTimeInterval(30)))
        }
        server.clearRequests()
        try await sync(server)
        XCTAssertEqual(server.note("note-1")?.content, "v4 du Mac")
        XCTAssertEqual(Note.fetchByUUID("note-1")?.content, "v4 du Mac")
        XCTAssertTrue(server.requests.contains("PUT note-1 If-Match \(try XCTUnwrap(concurrentETag))"), "\(server.requests)")
        XCTAssertFalse(server.requests.contains("PUT note-1"))
    }

    /// Une suppression reçue efface les pièces jointes de la note sur ce disque,
    /// et la purge des 30 jours aussi.
    func testDeletionReceivedRemovesAttachmentFiles() async throws {
        let server = FakeNextcloud()
        createLocal("note-1", "mémo vocal")
        createLocal("note-2", "photo")
        for uuid in ["note-1", "note-2"] {
            let folder = attachmentsRoot.appendingPathComponent(uuid, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("audio".utf8).write(to: folder.appendingPathComponent("a.m4a"))
        }
        try await sync(server)

        server.put(dto("note-1", "mémo vocal", updatedAt: t0.addingTimeInterval(60), deleted: true))
        try await sync(server)
        XCTAssertEqual(Note.fetchByUUID("note-1")?.isDeleted, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: attachmentsRoot.appendingPathComponent("note-1").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: attachmentsRoot.appendingPathComponent("note-2").path))

        // 40 jours plus tard : le fichier distant, les pièces jointes et la ligne partent.
        Note.softDelete(try XCTUnwrap(Note.fetchByUUID("note-2")))
        try await sync(server)
        let report = try await sync(server, now: Date().addingTimeInterval(40 * 86_400))
        XCTAssertEqual(report.purged, 2)
        XCTAssertNil(Note.fetchByUUID("note-2"))
        XCTAssertNil(server.note("note-2"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: attachmentsRoot.appendingPathComponent("note-2").path))
        XCTAssertTrue(state.etags.isEmpty)
    }

    /// Première synchro après la mise à jour : l'état des versions précédentes
    /// n'a pas d'empreintes, chaque note est relue une fois, et ce que le
    /// serveur avait manqué y retourne.
    func testFirstRunAfterUpdateReadsEachNoteOnceAndRepairsTheServer() async throws {
        let server = FakeNextcloud()
        let etag = server.put(dto("note-1", "ancienne version", updatedAt: t0))
        Note.create(Note(uuid: "note-1", content: "version récente", lastSyncedAt: Date(), createdAt: t0,
                         updatedAt: t0.addingTimeInterval(60)), preservingDates: true)
        state = NextcloudSyncState(etags: ["note-1": etag], signatures: [:])

        try await sync(server)
        XCTAssertTrue(server.requests.contains("GET note-1"))
        XCTAssertEqual(server.note("note-1")?.content, "version récente")
        XCTAssertNotNil(state.signatures["note-1"])
    }

    /// Le manifeste n'est écrit que si quelque chose a changé, et son échec
    /// n'empêche pas la synchro d'aboutir.
    func testManifestFailureDoesNotFailThePass() async throws {
        let server = FakeNextcloud()
        server.manifestFails = true
        createLocal("note-1", "a")
        let report = try await sync(server)
        XCTAssertEqual(report.sent, 1)
        XCTAssertTrue(server.requests.contains("PUT manifest"))
    }

    /// L'état garde le format de `syncRemoteETagsV1` (versions précédentes) ;
    /// les empreintes sont à part.
    func testStateKeepsTheETagFormatOfPreviousVersions() throws {
        let suite = "SyncEngineTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["moi@https://cloud.example": ["note-1": "\"e1\""]], forKey: "syncRemoteETagsV1")

        var stored = SyncEngine.storedState(scope: "moi@https://cloud.example", defaults: defaults)
        XCTAssertEqual(stored, NextcloudSyncState(etags: ["note-1": "\"e1\""], signatures: [:]))
        stored.record("note-2", etag: "\"e2\"", signature: "abc")
        SyncEngine.storeState(stored, scope: "moi@https://cloud.example", defaults: defaults)

        let etags = defaults.dictionary(forKey: "syncRemoteETagsV1") as? [String: [String: String]]
        XCTAssertEqual(etags?["moi@https://cloud.example"], ["note-1": "\"e1\"", "note-2": "\"e2\""])
        XCTAssertEqual(SyncEngine.storedState(scope: "moi@https://cloud.example", defaults: defaults), stored)
        XCTAssertEqual(SyncEngine.storedState(scope: "autre@https://cloud.example", defaults: defaults), NextcloudSyncState())
    }

    // MARK: Enregistrement d'une note reçue

    /// Une version reçue plus ancienne que la ligne ne la remplace jamais ;
    /// une plus récente, si.
    func testMergeFromSyncNeverReplacesANewerRow() throws {
        createLocal("note-1", "version d'ici", updatedAt: t0.addingTimeInterval(120))
        let older = try XCTUnwrap(Note.mergeFromSync(dto("note-1", "plus ancienne", updatedAt: t0), lastSyncedAt: Date()))
        XCTAssertFalse(older.written)
        XCTAssertEqual(older.stored.content, "version d'ici")
        XCTAssertEqual(Note.fetchByUUID("note-1")?.content, "version d'ici")

        let newer = try XCTUnwrap(Note.mergeFromSync(dto("note-1", "plus récente", updatedAt: t0.addingTimeInterval(240)), lastSyncedAt: Date()))
        XCTAssertTrue(newer.written)
        XCTAssertEqual(Note.fetchByUUID("note-1")?.content, "plus récente")
        XCTAssertNil(Note.mergeFromSync(dto("../x", "piège", updatedAt: t0), lastSyncedAt: nil))
    }

    #if os(macOS) // la synchro Wi-Fi (LANDatabaseNoteStore) n'est pas dans l'app iOS
    // MARK: Wi-Fi (côté Mac)

    /// Suppressions de plus de 30 jours : plus échangées par le Wi-Fi (sinon
    /// l'autre côté, qui les a purgées, les renvoie à chaque passe).
    func testExpiredTombstonesAreNotExchangedOverWiFi() throws {
        let store = LANDatabaseNoteStore(attachmentsRoot: attachmentsRoot)
        let now = Date()
        let old = dto("vieille", "x", updatedAt: now.addingTimeInterval(-40 * 86_400), deleted: true)
        let recent = dto("recente", "y", updatedAt: now.addingTimeInterval(-5 * 86_400), deleted: true)

        XCTAssertEqual(store.merge(incoming: old, now: now), old)
        XCTAssertNil(Note.fetchByUUID("vieille"), "suppression expirée d'une note inconnue : rien à garder")
        XCTAssertEqual(store.merge(incoming: recent, now: now), recent)
        XCTAssertNotNil(Note.fetchByUUID("recente"))

        _ = Note.mergeFromSync(old, lastSyncedAt: nil)
        XCTAssertEqual(store.allNotes().map(\.uuid), ["recente"])
    }

    /// Le Mac ne dit « enregistrée » que si la base l'a enregistrée.
    func testWiFiMergeReportsWhatIsStored() {
        let store = LANDatabaseNoteStore(attachmentsRoot: attachmentsRoot)
        createLocal("note-1", "version du Mac", updatedAt: t0.addingTimeInterval(60))
        XCTAssertEqual(store.merge(incoming: dto("note-1", "plus ancienne", updatedAt: t0), now: Date())?.content, "version du Mac")
        XCTAssertNil(store.merge(incoming: dto("a b", "identifiant invalide", updatedAt: t0), now: Date()))
    }

    /// Une suppression reçue du téléphone efface les pièces jointes de la note
    /// sur ce Mac (finding nextcloud-sync-16) ; une version plus ancienne n'y touche pas.
    func testDeletionReceivedOverWiFiRemovesAttachmentFiles() throws {
        let store = LANDatabaseNoteStore(attachmentsRoot: attachmentsRoot)
        let folder = attachmentsRoot.appendingPathComponent("memo", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: folder.appendingPathComponent("a.m4a"))
        createLocal("memo", "mémo vocal", updatedAt: t0.addingTimeInterval(60))

        _ = store.merge(incoming: dto("memo", "mémo vocal", updatedAt: t0, deleted: true), now: Date())
        XCTAssertEqual(Note.fetchByUUID("memo")?.isDeleted, false, "suppression plus ancienne que la note : ignorée")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))

        _ = store.merge(incoming: dto("memo", "mémo vocal", updatedAt: t0.addingTimeInterval(120), deleted: true), now: Date())
        XCTAssertEqual(Note.fetchByUUID("memo")?.isDeleted, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    #endif

    // MARK: Durcissement (vague 1)

    /// w1-s2 : une suppression de plus de 30 jours dont le fichier distant n'a
    /// pas pu être lu ne l'efface pas (un fichier illisible n'est jamais
    /// modifié), et sa ligne reste jusqu'à ce qu'il le soit.
    func testExpiredTombstoneOfAnUnreadableFileIsNotPurged() async throws {
        let server = FakeNextcloud()
        let now = Date()
        server.putRaw("note-1", "{\"uuid\":\"note-1\",\"content\":")
        let deletedAt = now.addingTimeInterval(-40 * 86_400)
        Note.create(Note(uuid: "note-1", content: "x", isDeleted: true, deletedAt: deletedAt, createdAt: t0, updatedAt: deletedAt),
                    preservingDates: true)
        Note.create(Note(uuid: "note-2", content: "y", isDeleted: true, deletedAt: deletedAt, createdAt: t0, updatedAt: deletedAt),
                    preservingDates: true)
        XCTAssertEqual(Note.fetchByUUID("note-1")?.isDeleted, true)

        let report = try await sync(server, now: now)
        XCTAssertEqual(report.skipped, 1)
        XCTAssertEqual(server.raw("note-1"), "{\"uuid\":\"note-1\",\"content\":", "fichier illisible jamais effacé")
        XCTAssertFalse(server.requests.contains("DELETE note-1"))
        XCTAssertNotNil(Note.fetchByUUID("note-1"), "la ligne attend que le fichier se lise")
        XCTAssertNil(Note.fetchByUUID("note-2"), "les autres suppressions expirées sont purgées")
    }

    /// w1-s1 : filet de sécurité. Une note sécurisée dont le texte n'est pas
    /// chiffré ne part jamais au serveur, quel que soit le chemin qui l'a
    /// écrite ; scellée, ou réduite à son titre, elle part.
    func testUnsealedVaultTextNeverLeavesForNextcloud() async throws {
        let server = FakeNextcloud()
        createLocal("coffre-clair", "vault: Banque\ncode 1234")
        createLocal("coffre-titre", "vault: Idées")
        let salt = VaultEnvelope.randomSalt()
        let key = VaultEnvelope.deriveKey(password: "mot de passe de test", salt: salt, iterations: 100_000)
        createLocal("coffre-scelle", try VaultEnvelope.seal("vault: Banque\ncode 1234", key: key, salt: salt, iterations: 100_000))

        let report = try await sync(server)
        XCTAssertEqual(report.withheld, 1)
        XCTAssertNil(server.raw("coffre-clair"))
        XCTAssertFalse(server.requests.contains { $0.contains("coffre-clair") })
        XCTAssertNotNil(server.note("coffre-titre"))
        XCTAssertNotNil(server.note("coffre-scelle"))
        XCTAssertTrue(SyncEngine.withheldMessage(1).contains("coffre"))

        // Le texte scellé plus tard part à la passe suivante.
        try edit("coffre-clair") { $0.content = try! VaultEnvelope.seal("vault: Banque\ncode 1234", key: key, salt: salt, iterations: 100_000) }
        let next = try await sync(server)
        XCTAssertEqual(next.withheld, 0)
        XCTAssertNotNil(server.note("coffre-clair"))
    }

    /// w1-s1 (w5-s7) : même filet pour la version qui l'emporte après un 412.
    /// Pendant l'envoi, le fichier change (412) et la ligne d'ici aussi, en
    /// clair (écrite par un autre chemin) : relue, c'est elle qui serait
    /// renvoyée. Elle reste ici. Même cas qu'Android
    /// (NextcloudNotesPassTest.unsealedVaultTextIsWithheldAfterAConflictToo).
    func testUnsealedVaultTextIsWithheldAfterAConflictToo() async throws {
        let server = FakeNextcloud()
        createLocal("coffre", "vault: Banque")
        try await sync(server)
        try edit("coffre") { $0.content = "vault: Comptes" }
        server.beforePut["coffre"] = { [unowned server] in
            server.put(self.dto("coffre", "vault: Banque", updatedAt: self.t0.addingTimeInterval(90)))
            try? self.edit("coffre") { $0.content = "vault: Comptes\ncode 1234" }
        }
        server.clearRequests()
        let report = try await sync(server)
        XCTAssertEqual(report.withheld, 1)
        XCTAssertEqual(server.requests.filter { $0.hasPrefix("PUT coffre") }.count, 1, "un seul envoi, celui refusé par le 412 : \(server.requests)")
        XCTAssertEqual(server.note("coffre")?.content, "vault: Banque")
        XCTAssertEqual(Note.fetchByUUID("coffre")?.content, "vault: Comptes\ncode 1234", "gardée ici")
    }

    #if os(macOS) // la synchro Wi-Fi (LANDatabaseNoteStore) n'est pas dans l'app iOS
    /// w1-s1 : même filet sur le Wi-Fi, côté Mac : la liste envoyée au
    /// téléphone ne contient pas une note sécurisée en clair.
    func testUnsealedVaultTextNeverLeavesForThePhone() throws {
        createLocal("coffre-clair", "vault: Banque\ncode 1234")
        createLocal("normale", "courses")
        let pairing = LANPairing(defaults: UserDefaults(suiteName: "SyncEngineTests-\(UUID().uuidString)")!, keyStore: LANMemoryKeyStore())
        let router = LANSyncRouter(pairing: pairing, sessions: LANSessionStore(), store: LANDatabaseNoteStore(attachmentsRoot: attachmentsRoot),
                                   serverName: "Mac de test")
        let answer = router.handleInner(method: "GET", path: "/notes", body: Data())
        XCTAssertEqual(answer.status, 200)
        let uuids = try LANSyncRouter.decoder.decode([CloudNoteDTO].self, from: answer.body).map(\.uuid)
        XCTAssertEqual(uuids, ["normale"])
    }

    #endif

    /// w1-s8 : la base est revenue à une version plus ancienne que celle
    /// échangée (sauvegarde restaurée). Le fichier n'a pas changé, l'empreinte
    /// d'ici si : avant, la vieille copie remplaçait la plus récente sur le
    /// serveur. Maintenant le fichier est relu, et la version plus récente
    /// revient ici.
    func testAnOlderLocalCopyNeverOverwritesTheServer() async throws {
        let server = FakeNextcloud()
        createLocal("note-1", "v1")
        try await sync(server, now: t0.addingTimeInterval(60))
        let backup = try XCTUnwrap(Note.fetchByUUID("note-1")) // la sauvegarde de ce moment-là
        try edit("note-1") { $0.content = "v2" }
        try await sync(server)
        XCTAssertEqual(server.note("note-1")?.content, "v2")

        // Restauration : la ligne redevient celle de la sauvegarde (texte, dates, dernière synchro).
        try await DatabaseManager.shared.getDBQueue().write { db in
            try db.execute(sql: "UPDATE note SET content = ?, updatedAt = ?, lastSyncedAt = ? WHERE uuid = ?",
                           arguments: [backup.content, backup.updatedAt, backup.lastSyncedAt, "note-1"])
        }
        server.clearRequests()
        try await sync(server)
        XCTAssertEqual(server.note("note-1")?.content, "v2", "le serveur garde la version la plus récente")
        XCTAssertFalse(server.requests.contains { $0.hasPrefix("PUT note-1") }, "\(server.requests)")
        XCTAssertEqual(Note.fetchByUUID("note-1")?.content, "v2")

        // Une modification ordinaire, elle, part toujours sans relire le fichier.
        try edit("note-1") { $0.content = "v3" }
        server.clearRequests()
        try await sync(server)
        XCTAssertEqual(server.note("note-1")?.content, "v3")
        XCTAssertFalse(server.requests.contains("GET note-1"))
    }

    /// La date de la version échangée est gardée avec les ETags (par compte).
    func testExchangedVersionDatesAreStored() throws {
        let suite = "SyncEngineTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var state = NextcloudSyncState()
        let exchangedAt = t0.addingTimeInterval(30)
        state.record("note-1", etag: "\"e1\"", version: dto("note-1", "x", updatedAt: t0), at: exchangedAt)
        SyncEngine.storeState(state, scope: "moi@https://cloud.example", defaults: defaults)
        let stored = SyncEngine.storedState(scope: "moi@https://cloud.example", defaults: defaults)
        XCTAssertEqual(stored, state)
        // Plus ancienne, et pas touchée par la synchro depuis l'échange : copie restaurée.
        XCTAssertTrue(stored.isStaleCopy("note-1", updatedAt: t0.addingTimeInterval(-1), lastSyncedAt: t0.addingTimeInterval(-60)))
        XCTAssertTrue(stored.isStaleCopy("note-1", updatedAt: t0.addingTimeInterval(-1), lastSyncedAt: nil))
        // Modifiée ici après l'échange (même datée plus tôt : horloges décalées) : envoyée.
        XCTAssertFalse(stored.isStaleCopy("note-1", updatedAt: t0.addingTimeInterval(-1), lastSyncedAt: exchangedAt))
        XCTAssertFalse(stored.isStaleCopy("note-1", updatedAt: t0, lastSyncedAt: nil))
    }

    #if os(macOS) // la synchro Wi-Fi (LANDatabaseNoteStore) n'est pas dans l'app iOS
    /// w1-s5 : le Mac recharge sa fenêtre seulement quand il a écrit : une
    /// note qu'il avait déjà, identique, ne change rien.
    func testWiFiMergeSaysWhetherTheMacWrote() throws {
        let store = LANDatabaseNoteStore(attachmentsRoot: attachmentsRoot)
        let phone = dto("note-1", "du téléphone", updatedAt: t0)
        XCTAssertEqual(store.mergeReportingWrite(incoming: phone, now: Date())?.written, true)
        XCTAssertEqual(store.mergeReportingWrite(incoming: phone, now: Date())?.written, false, "identique : rien d'écrit")
        let older = dto("note-1", "plus ancienne", updatedAt: t0.addingTimeInterval(-60))
        XCTAssertEqual(store.mergeReportingWrite(incoming: older, now: Date()), LANMergeOutcome(stored: phone, written: false))
    }

    #endif

    // MARK: Note vocale en cours et suppression reçue (w2-s9)

    /// Une 0.11.0 a lu le fichier d'une note du coffre rangée ailleurs et n'a
    /// gardé que la date : après la mise à jour, le fichier est relu et le rayon arrive.
    func testVaultShelvesIgnoredByAnOlderVersionAreReadAgain() async throws {
        let server = FakeNextcloud()
        let shelvedAt = CloudNoteDTO.wholeMilliseconds(t0.addingTimeInterval(60))
        let sealed = Note(uuid: "coffre", content: "vault: Visa\nANVAULT1.AAAAAAAAAAAAAAAAAAAAAA.600000.AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", createdAt: t0, updatedAt: t0, shelf: "Banque", shelfUpdatedAt: shelvedAt)
        server.put(CloudNoteDTO(note: sealed))
        _ = try await sync(server)
        // L'état et la base tels qu'une 0.11.0 les laissait.
        XCTAssertTrue(Note.setShelf(nil, forUUID: "coffre", at: t0))
        var old = CloudNoteDTO(note: sealed)
        old.shelf = ShelfState(name: nil, updatedAt: shelvedAt)
        try await DatabaseManager.shared.getDBQueue().write { db in
            try db.execute(sql: "UPDATE note SET shelfUpdatedAt = ? WHERE uuid = 'coffre'", arguments: [shelvedAt])
        }
        state.record("coffre", etag: server.etag("coffre"), version: old, at: Date())
        _ = try await sync(server)
        XCTAssertNil(Note.fetchByUUID("coffre")?.shelf, "fichier inchangé : pas relu")

        state.forgetVaultNotes(in: Note.fetchAllIncludingDeleted())
        let report = try await sync(server)
        XCTAssertEqual(report.received, 1)
        XCTAssertEqual(report.sent, 0)
        XCTAssertEqual(Note.fetchByUUID("coffre")?.shelf, "Banque")
    }

    private func audioFile(_ uuid: String) throws -> URL {
        let folder = attachmentsRoot.appendingPathComponent(uuid, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("memo.m4a")
        try Data("audio".utf8).write(to: file)
        return file
    }

    #if os(macOS) // la synchro Wi-Fi (LANDatabaseNoteStore) n'est pas dans l'app iOS
    /// Une suppression reçue du téléphone pendant qu'une note vocale
    /// s'enregistre dans la note n'efface pas le fichier en cours : la note
    /// revit avec l'audio ; abandonné, l'enregistrement laisse la suppression
    /// effacer le dossier à sa fin.
    @MainActor
    func testDeletionReceivedOverWiFiWaitsForTheRecording() throws {
        let store = NoteStore()
        store.attachmentsRoot = attachmentsRoot
        store.loadNotes()
        let target = try XCTUnwrap(store.addNote(content: "réunion"))
        let session = store.beginVoiceNote(noteUUID: target.uuid)
        let file = try audioFile(target.uuid)

        let deletion = dto(target.uuid, "réunion", updatedAt: Date().addingTimeInterval(60), deleted: true)
        _ = LANDatabaseNoteStore(attachmentsRoot: attachmentsRoot).merge(incoming: deletion, now: Date())
        XCTAssertEqual(Note.fetchByUUID(target.uuid)?.isDeleted, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "l'enregistrement en cours est gardé")

        store.loadNotes()
        let outcome = store.addVoiceNote(VoiceNoteResult(noteUUID: target.uuid, audioName: "memo.m4a", transcript: "Appeler", duration: 3))
        XCTAssertEqual(outcome, .revived)
        store.endVoiceNote(session)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "la note a revécu : l'audio reste")

        // Abandonné pendant que la note est supprimée ailleurs : le dossier part à la fin.
        let other = try XCTUnwrap(store.addNote(content: "autre"))
        let second = store.beginVoiceNote(noteUUID: other.uuid)
        let otherFile = try audioFile(other.uuid)
        _ = LANDatabaseNoteStore(attachmentsRoot: attachmentsRoot)
            .merge(incoming: dto(other.uuid, "autre", updatedAt: Date().addingTimeInterval(60), deleted: true), now: Date())
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherFile.path))
        store.endVoiceNote(second)
        XCTAssertFalse(FileManager.default.fileExists(atPath: otherFile.deletingLastPathComponent().path))
    }

    #endif

    /// Même règle pour une suppression reçue par Nextcloud.
    @MainActor
    func testDeletionReceivedFromNextcloudWaitsForTheRecording() async throws {
        let server = FakeNextcloud()
        createLocal("memo", "mémo")
        try await sync(server)
        let store = NoteStore()
        store.attachmentsRoot = attachmentsRoot
        let session = store.beginVoiceNote(noteUUID: "memo")
        let file = try audioFile("memo")

        server.put(dto("memo", "mémo", updatedAt: Date().addingTimeInterval(60), deleted: true))
        try await sync(server)
        XCTAssertEqual(Note.fetchByUUID("memo")?.isDeleted, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        store.endVoiceNote(session)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "enregistrement fini, note toujours supprimée")
    }

    /// nextcloud-sync-19 : l'aide ne dit plus « HTTPS recommandé » (http://
    /// est refusé depuis la version qui suit la 0.6.2), dit que le manifeste
    /// n'est pas lu, et décrit la synchro Wi-Fi et le nouvel appairage.
    func testHelpMatchesWhatTheSyncDoes() throws {
        let guide = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AlphaNote/Resources/Docs/ALPHANOTE_HELP_FR.md")
        let text = try String(contentsOf: guide, encoding: .utf8)
        XCTAssertFalse(text.contains("HTTPS recommandé"))
        XCTAssertTrue(text.contains("`http://` est refusée"))
        XCTAssertTrue(text.contains("n'est lu par aucune app"))
        XCTAssertTrue(text.contains("### 7.3 Synchronisation Wi-Fi"))
        XCTAssertTrue(text.contains("Appairez de\n  nouveau"))
    }
    // MARK: Nettoyage des notes vides

    /// Le nettoyage ne supprime qu'une note encore vide en base et venue de
    /// cet appareil, datée juste après sa version vide : un texte tapé
    /// ailleurs après elle l'emporte toujours (finding lan-sync-3).
    func testEmptyNoteCleanupNeverBeatsTextTypedElsewhere() throws {
        let blank = createLocal("note-vide", "")
        _ = Note.mergeFromSync(dto("note-vide", "texte tapé sur le téléphone", updatedAt: t0.addingTimeInterval(60)), lastSyncedAt: Date())
        XCTAssertFalse(Note.deleteIfStillBlank(blank), "vide en mémoire, plus en base")
        XCTAssertEqual(Note.fetchByUUID("note-vide")?.isDeleted, false)

        _ = Note.mergeFromSync(dto("vide-ailleurs", "", updatedAt: t0), lastSyncedAt: Date())
        XCTAssertFalse(Note.deleteIfStillBlank(try XCTUnwrap(Note.fetchByUUID("vide-ailleurs"))), "laissée au nettoyage de son appareil")

        let mine = createLocal("vide-ici", "  \n")
        XCTAssertTrue(Note.deleteIfStillBlank(mine))
        let tombstone = CloudNoteDTO(note: try XCTUnwrap(Note.fetchByUUID("vide-ici")))
        XCTAssertTrue(tombstone.isDeleted)
        XCTAssertEqual(tombstone.updatedAt, CloudNoteDTO.wholeMilliseconds(t0.addingTimeInterval(0.001)))
        let typedLater = dto("vide-ici", "texte", updatedAt: t0.addingTimeInterval(1))
        XCTAssertEqual(SyncEngine.resolveConflict(tombstone, typedLater), typedLater)
        XCTAssertEqual(SyncEngine.resolveConflict(tombstone, dto("vide-ici", "", updatedAt: t0, device: tombstone.lastModifiedByDeviceId)), tombstone)
    }
}

/// iOS suspend l'app quelques secondes après son passage en arrière-plan : la
/// synchro différée de 30 s qui suit une modification ne partirait qu'au retour
/// au premier plan. `flushPendingLocalChange` la fait partir tout de suite et
/// attend sa fin (ios-app-4). Synchro activée, mais sans serveur configuré : la
/// passe démarre puis s'arrête sur « adresse manquante », sans réseau ni trousseau.
@MainActor
final class SyncBeforeSuspensionTests: XCTestCase {
    private let keys = [SyncEngine.syncEnabledKey, SyncEngine.nextcloudServerURLKey, SyncEngine.nextcloudUsernameKey]
    private var saved: [String: Any] = [:]
    private var statuses: [SyncStatus] = []
    private var subscription: AnyCancellable?

    override func setUp() async throws {
        try await super.setUp()
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        let defaults = UserDefaults.standard
        for key in keys { saved[key] = defaults.object(forKey: key) }
        defaults.set(true, forKey: SyncEngine.syncEnabledKey)
        defaults.removeObject(forKey: SyncEngine.nextcloudServerURLKey)
        defaults.removeObject(forKey: SyncEngine.nextcloudUsernameKey)
        // Reste d'un autre test : rien n'est en attente au départ.
        await SyncEngine.shared.flushPendingLocalChange()
        statuses = []
        subscription = SyncEngine.shared.$status.sink { [unowned self] in statuses.append($0) }
    }

    override func tearDown() async throws {
        subscription = nil
        let defaults = UserDefaults.standard
        for key in keys {
            if let value = saved[key] { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        try await super.tearDown()
    }

    /// Une passe a démarré (le statut est passé par « en cours »).
    private var startedAPass: Bool { statuses.contains(.syncing) }

    func testFlushSendsAPendingChangeAtOnce() async {
        let engine = SyncEngine.shared
        engine.notifyLocalChange()
        XCTAssertTrue(engine.hasWorkBeforeSuspension, "modification annoncée : la synchro de 30 s l'attend")
        XCTAssertFalse(startedAPass, "rien ne part avant le délai")

        await engine.flushPendingLocalChange()

        XCTAssertTrue(startedAPass, "la synchro part tout de suite, sans attendre les 30 s")
        XCTAssertFalse(engine.hasWorkBeforeSuspension, "et le retour n'a lieu qu'une fois la passe finie")
    }

    func testFlushWithNothingPendingStartsNoPass() async {
        await SyncEngine.shared.flushPendingLocalChange()
        XCTAssertFalse(startedAPass)
    }

    func testFlushWaitsForASyncAlreadyRunning() async {
        let engine = SyncEngine.shared
        engine.runManualSync()
        XCTAssertTrue(engine.hasWorkBeforeSuspension, "une passe en cours doit finir avant la suspension")

        await engine.flushPendingLocalChange()

        XCTAssertFalse(engine.hasWorkBeforeSuspension)
    }

    func testNothingWaitsWhenSyncIsOff() async {
        UserDefaults.standard.set(false, forKey: SyncEngine.syncEnabledKey)
        SyncEngine.shared.notifyLocalChange()
        XCTAssertFalse(SyncEngine.shared.hasWorkBeforeSuspension)
        await SyncEngine.shared.flushPendingLocalChange()
        XCTAssertFalse(startedAPass)
    }

    /// Le temps accordé par iOS est écoulé : la passe est coupée, et ce n'est
    /// pas une erreur de réseau à afficher ni à retenter dans une minute.
    func testCancellationIsNotAnError() {
        XCTAssertTrue(SyncEngine.isCancellation(CancellationError()))
        XCTAssertTrue(SyncEngine.isCancellation(URLError(.cancelled)))
        XCTAssertTrue(SyncEngine.isCancellation(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)))
        XCTAssertFalse(SyncEngine.isCancellation(URLError(.timedOut)))
        XCTAssertFalse(SyncEngine.isCancellation(NSError(domain: "AlphaNote", code: NSURLErrorCancelled)))
    }
}
