import XCTest
@testable import AlphaNote

/// Markdown d'une note : vecteurs communs avec Android (NoteMarkdownTest.kt).
final class NoteMarkdownTests: XCTestCase {
    private func vectors(_ name: String) throws -> [[String: Any]] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("docs/vectors/markdown-v1.json"))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(json[name] as? [[String: Any]])
    }

    func testBlocks() throws {
        for item in try vectors("blocks") {
            let name = item["name"] as? String ?? ""
            let expected = try XCTUnwrap(item["expected"] as? [[String: Any]]).map { block in
                NoteMarkdown.Block(kind: try XCTUnwrap(NoteMarkdown.Kind(rawValue: block["kind"] as? String ?? "")),
                                   line: try XCTUnwrap(block["line"] as? Int), level: block["level"] as? Int ?? 0,
                                   text: block["text"] as? String ?? "", marker: block["marker"] as? String ?? "",
                                   checked: block["checked"] as? Bool ?? false, rows: block["rows"] as? [[String]] ?? [],
                                   alignments: (block["alignments"] as? [String] ?? []).compactMap(NoteMarkdown.Alignment.init))
            }
            XCTAssertEqual(NoteMarkdown.blocks(try XCTUnwrap(item["text"] as? String)), expected, name)
        }
    }

    func testInline() throws {
        for item in try vectors("inline") {
            let text = try XCTUnwrap(item["text"] as? String)
            let expected = try XCTUnwrap(item["expected"] as? [[String: Any]]).map { span in
                let style = span["style"] as? String ?? ""
                return NoteMarkdown.Span(text: span["text"] as? String ?? "", style: NoteMarkdown.Style(
                    bold: style.contains("b"), italic: style.contains("i"), strike: style.contains("s"),
                    code: style.contains("c"), link: span["link"] as? String))
            }
            XCTAssertEqual(NoteMarkdown.spans(text), expected, text)
        }
    }

    func testToggleChangesOnlyTheBox() throws {
        for item in try vectors("toggle") {
            XCTAssertEqual(NoteMarkdown.toggledTask(try XCTUnwrap(item["text"] as? String), line: try XCTUnwrap(item["line"] as? Int)),
                           item["expected"] as? String)
        }
    }

    func testSettingIsKeptPerNote() throws {
        for item in try vectors("setting") {
            let uuid = try XCTUnwrap(item["uuid"] as? String), on = try XCTUnwrap(item["on"] as? Bool)
            let after = NoteMarkdown.setting(on, for: uuid, in: try XCTUnwrap(item["raw"] as? String))
            XCTAssertEqual(after, item["after"] as? String)
            XCTAssertEqual(NoteMarkdown.isInterpreted(uuid, in: after), on)
        }
        let many = (0..<600).reduce("") { NoteMarkdown.setting(true, for: "n\($1)", in: $0) }
        XCTAssertEqual(many.components(separatedBy: ",").count, 500)
        XCTAssertTrue(NoteMarkdown.isInterpreted("n599", in: many))
    }

    func testAutomaticTitleLosesItsHeadingMark() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("docs/vectors/markdown-v1.json"))) as? [String: Any]
        for pair in try XCTUnwrap(json?["titles"] as? [[String]]) {
            XCTAssertEqual(NoteFormatting.displayTitle(Note(content: pair[0] + "\ntexte")), pair[1])
        }
        var named = Note(content: "texte")
        named.title = "# Choisi"
        XCTAssertEqual(NoteFormatting.displayTitle(named), "# Choisi", "un titre choisi reste tel quel")
    }

    /// Un texte hostile (marqueurs jamais fermés) ne bloque pas l'affichage.
    func testUnclosedMarkersStayFast() {
        let start = Date()
        for piece in ["*a ", "**a _b ", "[", "[a](", "`a ``b ", "~~a ", "https://a) ", "((((", "> ", "***a* "] {
            let text = String(repeating: piece, count: 20_000 / piece.utf16.count)
            XCTAssertFalse(NoteMarkdown.spans(text).isEmpty)
            XCTAssertFalse(NoteMarkdown.blocks(text).isEmpty)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
    }
}
