import GRDB
import XCTest
@testable import AlphaNote

/// Le serveur MCP des réunions : le protocole, et ce qu'il ne montre jamais.
/// Base et pièces jointes dans un dossier temporaire.
final class MeetingMCPServerTests: XCTestCase {
    private var folder: URL!
    private var database: URL { folder.appendingPathComponent("alphanote.sqlite") }
    private var queue: DatabaseQueue!
    private var enabled = true
    private let secret = "motdepassesecret"

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Comme l'app : journal WAL, base ouverte pendant que le serveur lit.
        var configuration = Configuration()
        configuration.prepareDatabase { try $0.execute(sql: "PRAGMA journal_mode = WAL") }
        queue = try DatabaseQueue(path: database.path, configuration: configuration)
        try DatabaseManager.makeMigrator().migrate(queue)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private var server: MeetingMCPServer {
        MeetingMCPServer(database: database, attachments: folder.appendingPathComponent("attachments"), isEnabled: { self.enabled })
    }

    @discardableResult
    private func meeting(_ title: String, notes: String, said: [String], daysAgo: Double, keyword: String = "", deleted: Bool = false) throws -> Note {
        let name = NoteAttachments.newTranscriptName()
        var note = Note(content: notes + "\n\n" + NoteAttachments.markdown(name))
        note.title = title
        note.keyword = keyword
        note.isDeleted = deleted
        let transcript = MeetingTranscript(audio: "a.m4a", startedAt: Date(timeIntervalSince1970: 1_798_290_300 - daysAgo * 86_400), duration: 3_600, locale: "fr-BE",
                                           segments: said.enumerated().map { .init(start: Double($0) * 90, end: Double($0) * 90 + 5, who: .others, text: $1) })
        let url = try XCTUnwrap(NoteAttachments.fileURL(noteUUID: note.uuid, name: name, root: folder.appendingPathComponent("attachments")))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try transcript.encoded().write(to: url)
        try queue.write { try note.insert($0) }
        return note
    }

    private func ask(_ method: String, _ parameters: [String: Any] = [:]) throws -> [String: Any] {
        let line = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 7, "method": method, "params": parameters])
        let answer = try XCTUnwrap(server.answer(to: String(decoding: line, as: UTF8.self)))
        XCTAssertFalse(answer.contains("\n"), "un message par ligne")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any])
        XCTAssertEqual(object["id"] as? Int, 7)
        return object
    }

    private func call(_ tool: String, _ arguments: [String: Any] = [:]) throws -> (text: String, isError: Bool) {
        let result = try XCTUnwrap(ask("tools/call", ["name": tool, "arguments": arguments])["result"] as? [String: Any])
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        return (try XCTUnwrap(content.first?["text"] as? String), try XCTUnwrap(result["isError"] as? Bool))
    }

    func testProtocol() throws {
        let started = try XCTUnwrap(ask("initialize", ["protocolVersion": "2025-06-18"])["result"] as? [String: Any])
        XCTAssertEqual(started["protocolVersion"] as? String, "2025-06-18")
        let unknown = try XCTUnwrap(ask("initialize", ["protocolVersion": "2099-01-01"])["result"] as? [String: Any])
        XCTAssertEqual(unknown["protocolVersion"] as? String, MeetingMCPServer.protocolVersions[0])
        let tools = try XCTUnwrap((ask("tools/list")["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, ["list_meetings", "search_meetings", "get_meeting", "get_meeting_transcript"])
        XCTAssertNotNil(try ask("ping")["result"])
        XCTAssertNotNil(try ask("resources/list")["error"])
        XCTAssertNotNil(try ask("tools/call", ["name": "delete_meeting"])["error"])
        XCTAssertNil(server.answer(to: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        XCTAssertNil(server.answer(to: ""))
        XCTAssertTrue(try XCTUnwrap(server.answer(to: "{oups")).contains("-32700"))
    }

    func testOnlyMeetingsNeverTheVaultNorDeletedNotes() throws {
        let kept = try meeting("Montage", notes: "Vérifier le générique", said: ["Le montage est verrouillé vendredi."], daysAgo: 0)
        try meeting("Ancienne", notes: "", said: ["Repérages à Gand."], daysAgo: 10)
        let hidden = [
            try meeting("Coffre", notes: secret, said: [secret], daysAgo: 0, keyword: VaultEnvelope.keyword),
            try meeting("Supprimée", notes: secret, said: [secret], daysAgo: 0, deleted: true)
        ]
        var plain = Note(content: "note ordinaire \(secret)")
        try queue.write { try plain.insert($0) }

        let list = try call("list_meetings").text
        XCTAssertEqual(list.components(separatedBy: "\n").count, 2, list)
        XCTAssertTrue(list.hasPrefix("- Montage ("), list)
        XCTAssertTrue(list.contains(kept.uuid) && list.contains("1:00:00") && list.contains("fr-BE"), list)
        XCTAssertFalse(try call("list_meetings", ["since": "2026-12-20"]).text.contains("Ancienne"))
        XCTAssertTrue(try call("list_meetings", ["since": "hier"]).isError)
        XCTAssertFalse(try call("search_meetings", ["query": secret]).text.contains("- "))
        for note in hidden + [plain] {
            XCTAssertTrue(try call("get_meeting", ["id": note.uuid]).isError)
            XCTAssertTrue(try call("get_meeting_transcript", ["id": note.uuid]).isError)
        }
    }

    func testReadingAndSearching() throws {
        let note = try meeting("Montage", notes: "Vérifier le générique", said: ["Le montage est verrouillé vendredi.", "Étalonnage lundi."], daysAgo: 0)
        let read = try call("get_meeting", ["id": note.uuid]).text
        XCTAssertTrue(read.contains("Vérifier le générique"))
        XCTAssertFalse(read.contains("att:"), "les pièces jointes sont de la plomberie")
        let found = try call("search_meetings", ["query": "etalonnage GÉNÉRIQUE"]).text
        XCTAssertTrue(found.contains("Étalonnage lundi.") && found.contains("Vérifier le générique"), found)
        XCTAssertTrue(try call("search_meetings", ["query": "étalonnage budget"]).text.hasPrefix("Aucune"))
        XCTAssertTrue(try call("search_meetings", ["query": " "]).isError)
    }

    func testLongTranscriptComesInPagesWithoutLosingALine() throws {
        let said = (1...400).map { "Phrase numéro \($0) " + String(repeating: "bla ", count: 25) }
        let note = try meeting("Longue", notes: "", said: said, daysAgo: 0)
        var from = 1, seen: [String] = [], pages = 0
        while true {
            let page = try call("get_meeting_transcript", ["id": note.uuid, "from_line": from]).text
            let parts = page.components(separatedBy: "\n\n")
            seen += parts[1].components(separatedBy: "\n")
            pages += 1
            XCTAssertLessThan(page.count, MeetingMCPServer.pageCharacters + 500)
            guard let range = parts[0].range(of: "from_line = ") else { break }
            from = try XCTUnwrap(Int(parts[0][range.upperBound...]))
        }
        XCTAssertGreaterThan(pages, 1)
        XCTAssertEqual(seen.count, 400)
        XCTAssertTrue(seen[399].contains("Phrase numéro 400 "))
        XCTAssertTrue(try call("get_meeting_transcript", ["id": note.uuid, "from_line": 401]).isError)
    }

    func testOffMeansNothingIsReadAndReadingNeverWrites() throws {
        let note = try meeting("Montage", notes: secret, said: ["bonjour"], daysAgo: 0)
        enabled = false
        for (tool, arguments) in [("list_meetings", [:]), ("get_meeting", ["id": note.uuid]), ("search_meetings", ["query": "bonjour"])] {
            let answer = try call(tool, arguments)
            XCTAssertTrue(answer.isError)
            XCTAssertEqual(answer.text, MeetingMCPServer.disabledMessage)
        }
        enabled = true
        let before = try queue.read { try Row.fetchAll($0, sql: "SELECT * FROM note") }
        _ = try call("get_meeting", ["id": "'; DROP TABLE note; --"])
        _ = try call("list_meetings")
        XCTAssertEqual(try queue.read { try Row.fetchAll($0, sql: "SELECT * FROM note") }, before)
    }
}
