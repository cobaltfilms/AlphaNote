import XCTest
@testable import AlphaNote

/// Étagères hors du texte : les vecteurs communs (docs/vectors/shelves-v1.json),
/// lus aussi par NoteShelvesVectorTest.kt côté Android.
final class ShelfVectorTests: XCTestCase {
    private var root: [String: Any] = [:]

    override func setUpWithError() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/shelves-v1.json")
        root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func cases(_ section: String) throws -> [[String: Any]] {
        let part = try XCTUnwrap(root[section] as? [String: Any])
        return try XCTUnwrap(part["cases"] as? [[String: Any]])
    }

    private func date(_ value: Any?) -> Date? {
        (value as? String).flatMap(CloudJSONCoder.parseDate).map(CloudNoteDTO.wholeMilliseconds)
    }

    /// nil : pas d'objet (pas d'avis).
    private func shelf(_ value: Any?) -> ShelfState? {
        guard let object = value as? [String: Any] else { return nil }
        return ShelfState(name: object["shelf"] as? String, updatedAt: date(object["shelfUpdatedAt"]))
    }

    private func dto(_ object: Any?) throws -> CloudNoteDTO? {
        guard let object = object as? [String: Any] else { return nil }
        let data = try JSONSerialization.data(withJSONObject: object)
        return try CloudJSONCoder.makeDecoder().decode(CloudNoteDTO.self, from: data)
    }

    func testMergeVectors() throws {
        var failures: [String] = []
        let all = try cases("merge")
        for item in all {
            let a = shelf(item["a"]), b = shelf(item["b"]), expected = shelf(item["expected"])
            let ab = NoteShelves.merge(a, b), ba = NoteShelves.merge(b, a)
            if ab != expected || ba != expected {
                failures.append("\(item["name"] ?? "") : \(String(describing: ab)) / \(String(describing: ba))")
            }
        }
        XCTAssertGreaterThanOrEqual(all.count, 9)
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testAbsorbVectors() throws {
        var failures: [String] = []
        for item in try cases("absorb") {
            let got = NoteShelves.absorb(item["content"] as? String ?? "", previous: item["previous"] as? String)
            let expected = (item["expected"] as? [String: Any]).map {
                NoteShelves.Absorbed(content: $0["content"] as? String ?? "", shelf: $0["shelf"] as? String ?? "")
            }
            if got != expected { failures.append("\(item["name"] ?? "") : \(String(describing: got))") }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testImportFinalLineVectors() throws {
        var failures: [String] = []
        for item in try cases("importFinalLine") {
            let got = NoteShelves.finalLine(item["content"] as? String ?? "")
            let expected = (item["expected"] as? [String: Any]).map {
                NoteShelves.Absorbed(content: $0["content"] as? String ?? "", shelf: $0["shelf"] as? String ?? "")
            }
            if got != expected { failures.append("\(item["name"] ?? "") : \(String(describing: got))") }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    private func note(_ object: [String: Any]) -> Note {
        Note(
            uuid: "6f1c2d3e-4a5b-4c6d-8e9f-0a1b2c3d4e5f",
            content: object["content"] as? String ?? "",
            archived: object["archived"] as? Bool ?? false,
            isDeleted: object["isDeleted"] as? Bool ?? false,
            lastModifiedByDeviceId: object["lastModifiedByDeviceId"] as? String ?? "",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: date(object["updatedAt"]) ?? Date(),
            shelf: object["shelf"] as? String,
            shelfUpdatedAt: date(object["shelfUpdatedAt"])
        )
    }

    func testMigrationVectors() throws {
        var failures: [String] = []
        for item in try cases("migrate") {
            let name = item["name"] as? String ?? ""
            let source = note(try XCTUnwrap(item["note"] as? [String: Any]))
            let got = NoteShelves.migrated(source)
            guard let expected = item["expected"] as? [String: Any] else {
                if got != nil { failures.append("\(name) : ne devait pas changer") }
                continue
            }
            guard let got else { failures.append("\(name) : rien migré"); continue }
            if got.content != expected["content"] as? String { failures.append("\(name) : texte \(got.content.debugDescription)") }
            if CloudNoteDTO.wholeMilliseconds(got.updatedAt) != date(expected["updatedAt"]) { failures.append("\(name) : updatedAt") }
            if got.lastModifiedByDeviceId != expected["lastModifiedByDeviceId"] as? String { failures.append("\(name) : appareil") }
            if got.shelf != expected["shelf"] as? String { failures.append("\(name) : étagère \(got.shelf ?? "nil")") }
            if got.shelfUpdatedAt != date(expected["shelfUpdatedAt"]) { failures.append("\(name) : shelfUpdatedAt") }
            // Rejouée sur son résultat : plus rien.
            if NoteShelves.migrated(got) != nil { failures.append("\(name) : pas idempotente") }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testStampVectors() throws {
        var failures: [String] = []
        for item in try cases("stamp") {
            let got = NoteShelves.stamp(now: try XCTUnwrap(date(item["now"])), after: date(item["previous"]))
            if got != date(item["expected"]) { failures.append("\(item["name"] ?? "") : \(got)") }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testMarkdownVectors() throws {
        var failures: [String] = []
        for item in try cases("markdown") {
            let got = NoteShelves.markdownText(of: note(try XCTUnwrap(item["note"] as? [String: Any])))
            if got != item["expected"] as? String { failures.append("\(item["name"] ?? "") : \(got.debugDescription)") }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testSyncMergeVectors() throws {
        var failures: [String] = []
        for item in try cases("sync") {
            let name = item["name"] as? String ?? ""
            let local = try dto(item["local"])
            let incoming = try XCTUnwrap(try dto(item["incoming"]))
            let expected = try XCTUnwrap(try dto(item["expected"]))
            let got = NoteShelves.mergedVersion(local: local, incoming: incoming)
            if got != expected { failures.append("\(name) :\n  obtenu  \(got)\n  attendu \(expected)") }
            let written = local.map { got != $0 } ?? true
            if written != item["written"] as? Bool { failures.append("\(name) : écrite \(written)") }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testUploadVectors() throws {
        var failures: [String] = []
        for item in try cases("upload") {
            let name = item["name"] as? String ?? ""
            let local = try XCTUnwrap(try dto(item["local"]))
            let remote = try dto(item["remote"])
            for policy in [SyncEngine.ShelfUploadPolicy.nextcloud, .lan] {
                let got = SyncEngine.shouldUploadLocal(local: local, remote: remote, policy: policy)
                if got != item[policy.rawValue] as? Bool { failures.append("\(name) (\(policy.rawValue)) : \(got)") }
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testWireVectors() throws {
        let wire = try XCTUnwrap(root["wire"] as? [String: Any])
        var failures: [String] = []
        for item in try XCTUnwrap(wire["decode"] as? [[String: Any]]) {
            let name = item["name"] as? String ?? ""
            let got = try XCTUnwrap(try dto(item["json"]))
            let expected = try XCTUnwrap(item["expected"] as? [String: Any])
            if expected["known"] as? Bool == false {
                if got.shelf != nil { failures.append("\(name) : devait être inconnue") }
            } else if got.shelf != ShelfState(name: expected["shelf"] as? String, updatedAt: date(expected["shelfUpdatedAt"])) {
                failures.append("\(name) : \(String(describing: got.shelf))")
            }
        }
        for item in try XCTUnwrap(wire["encode"] as? [[String: Any]]) {
            let name = item["name"] as? String ?? ""
            let source = try XCTUnwrap(item["note"] as? [String: Any])
            var n = note(source)
            n.updatedAt = Date(timeIntervalSince1970: 1_700_000_000)
            // Le modèle en mémoire peut porter un nom pour une note du coffre : jamais écrit.
            n.shelf = source["shelf"] as? String
            let data = try CloudJSONCoder.makeEncoder().encode(CloudNoteDTO(note: n))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let expected = try XCTUnwrap(item["expected"] as? [String: Any])
            guard object.keys.contains("shelf"), object.keys.contains("shelfUpdatedAt") else {
                failures.append("\(name) : clés absentes"); continue
            }
            if (object["shelf"] as? String) != (expected["shelf"] as? String) { failures.append("\(name) : shelf \(object["shelf"] ?? "")") }
            if date(object["shelfUpdatedAt"]) != date(expected["shelfUpdatedAt"]) { failures.append("\(name) : shelfUpdatedAt") }
            if expected["shelf"] is NSNull, !(object["shelf"] is NSNull) { failures.append("\(name) : null attendu") }
        }
        for item in try XCTUnwrap(wire["signature"] as? [[String: Any]]) {
            let got = try XCTUnwrap(try dto(item["note"])).syncSignature
            if got != item["expected"] as? String { failures.append("\(item["name"] ?? "") : \(got)") }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }
}
