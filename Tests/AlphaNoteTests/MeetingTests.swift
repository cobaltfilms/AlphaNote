import XCTest
@testable import AlphaNote

/// Réunions : format, coupe, assemblage (docs/vectors/meetings-v1.json, cas
/// partagés avec Android). Aucun micro, aucun modèle.
final class MeetingTests: XCTestCase {
    private func vectors(_ key: String) throws -> [[String: Any]] {
        try XCTUnwrap(all()[key] as? [[String: Any]])
    }

    private func all() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/meetings-v1.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func report(_ raw: Any?) -> MeetingReport? {
        guard let raw = raw as? [String: Any] else { return nil }
        return MeetingReport(
            summary: raw["summary"] as! String, decisions: raw["decisions"] as! [String],
            tasks: (raw["tasks"] as! [[String: String]]).map { .init(who: $0["who"]!, what: $0["what"]!, due: $0["due"]!) },
            questions: raw["questions"] as! [String])
    }

    func testTranscriptFileAndText() throws {
        for item in try vectors("transcripts") {
            let name = item["name"] as! String
            let json = item["json"] as! String
            let transcript = try XCTUnwrap(MeetingTranscript.decode(Data(json.utf8)), name)
            XCTAssertEqual(transcript.plainText, item["text"] as? String, name)
            XCTAssertEqual(MeetingTranscript.decode(try transcript.encoded()), transcript, name)
            XCTAssertEqual(String(decoding: try transcript.encoded(), as: UTF8.self), json, name)
        }
        for json in try XCTUnwrap(all()["invalid"] as? [String]) {
            XCTAssertNil(MeetingTranscript.decode(Data(json.utf8)), json)
        }
    }

    func testVoiceNames() throws {
        for item in try vectors("voiceNames") {
            XCTAssertEqual(MeetingTranscript.cleanName(item["raw"] as! String), item["name"] as? String)
        }
    }

    func testEcho() throws {
        for item in try vectors("echo") {
            let segments = (item["segments"] as! [[String: Any]]).map {
                MeetingTranscript.Segment(start: ($0["start"] as! NSNumber).doubleValue, end: ($0["end"] as! NSNumber).doubleValue,
                                          who: .init(rawValue: $0["who"] as! String), text: $0["text"] as! String)
            }
            XCTAssertEqual(MeetingTranscript.withoutEcho(segments), (item["kept"] as! [Int]).map { segments[$0] }, item["name"] as! String)
        }
    }

    func testSplitAndParts() throws {
        for item in try vectors("split") {
            let limit = item["limit"] as! Int
            let parts = MeetingReport.split(item["text"] as! String, limit: limit)
            XCTAssertEqual(parts, item["parts"] as? [String], item["name"] as! String)
            XCTAssertTrue(parts.allSatisfy { $0.unicodeScalars.count <= limit })
        }
        for item in try vectors("inputs") {
            XCTAssertEqual(MeetingReport.input(part: item["part"] as! String, notes: item["notes"] as! String),
                           item["input"] as? String, item["name"] as! String)
        }
    }

    func testGuards() throws {
        for item in try vectors("open") {
            XCTAssertEqual(MeetingReport.isOpen(answer: item["answer"] as! String), item["open"] as? Bool, "\(item)")
        }
        for item in try vectors("grounded") {
            let report = MeetingReport(tasks: [.init(who: item["who"] as! String, what: item["what"] as! String, at: item["at"] as? String ?? "")])
            XCTAssertEqual(report.grounded(in: item["part"] as! String).tasks.first?.who, item["kept"] as? String, item["name"] as! String)
        }
    }

    func testServerReplies() throws {
        for item in try vectors("replies") {
            XCTAssertEqual(MeetingReport.parse(item["raw"] as! String), report(item["report"]), item["name"] as! String)
        }
    }

    func testMerge() throws {
        for item in try vectors("same") {
            XCTAssertEqual(MeetingReport.isSame(item["a"] as! String, item["b"] as! String), item["same"] as? Bool, "\(item)")
        }
        for item in try vectors("merges") {
            let parts = (item["parts"] as! [Any]).compactMap(report)
            XCTAssertEqual(MeetingReport.merged(parts, summary: item["summary"] as! String), report(item["report"]), item["name"] as! String)
        }
    }

    func testNumbersAndMarkdown() throws {
        for item in try vectors("numbers") {
            XCTAssertEqual(MeetingReport.unheardNumbers(in: item["report"] as! String, source: item["source"] as! String),
                           item["unheard"] as? [String], "\(item)")
        }
        for item in try vectors("markdown") {
            XCTAssertEqual(report(item["report"])?.markdown(engine: item["engine"] as! String), item["text"] as? String, item["name"] as! String)
        }
    }

    func testAttachmentNames() throws {
        for item in try vectors("names") {
            let content = item["content"] as! String
            XCTAssertEqual(NoteAttachments.imageNames(in: content), item["images"] as? [String])
            XCTAssertEqual(NoteAttachments.audioNames(in: content), item["audio"] as? [String])
            XCTAssertEqual(NoteAttachments.transcriptNames(in: content), item["transcripts"] as? [String])
            XCTAssertEqual(NoteAttachments.withImages(NoteAttachments.visibleText(content), content: content), content)
        }
    }
}
