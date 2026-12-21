import XCTest
@testable import AlphaNote

/// Lecture des demandes de rappel daté (« rappelle-moi … demain à 9h »).
/// Les cas sont partagés avec Android : docs/vectors/reminder-requests.json.
final class ReminderRequestTests: XCTestCase {
    private struct Vectors: Decodable {
        let now: String
        let cases: [Case]
    }

    private struct Case: Decodable {
        let question: String
        let at: String?
        let text: String?
        let unreadable: Bool?
        /// Ce que le message de refus doit contenir.
        let says: String?
        let none: Bool?
    }

    private func vectors() throws -> Vectors {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/reminder-requests.json")
        return try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
    }

    func testSharedVectors() throws {
        let vectors = try vectors()
        let formatter = Reminders.formatter()
        let now = try XCTUnwrap(formatter.date(from: vectors.now))
        XCTAssertGreaterThan(vectors.cases.count, 20)
        for item in vectors.cases {
            let result = ReminderRequest.parse(item.question, now: now, calendar: formatter.calendar)
            if item.none == true {
                XCTAssertNil(result, item.question)
            } else if item.unreadable == true {
                guard case let .unreadable(message) = result else {
                    XCTFail("\(item.question) : attendu illisible, obtenu \(String(describing: result))")
                    continue
                }
                if let says = item.says {
                    XCTAssertTrue(message.contains(says), "\(item.question) : « \(message) » ne contient pas \(says)")
                }
            } else {
                guard case let .reminder(at, text) = result else {
                    XCTFail("\(item.question) : attendu un rappel, obtenu \(String(describing: result))")
                    continue
                }
                XCTAssertEqual(formatter.string(from: at), item.at, item.question)
                XCTAssertEqual(text, item.text, item.question)
            }
        }
    }

    /// Sans « rappel » explicite, une phrase classée texte n'est pas lue comme un rappel.
    func testMarkerCanBeRequired() throws {
        let now = try XCTUnwrap(Reminders.formatter().date(from: "2026-12-20 08:00"))
        XCTAssertNil(ReminderRequest.parse("demain à 9h réunion", now: now, requireMarker: true))
        XCTAssertNotNil(ReminderRequest.parse("rappel demain à 9h : réunion", now: now, requireMarker: true))
    }

    func testDescribeNamesTheDayInFrench() throws {
        let formatter = Reminders.formatter()
        let date = try XCTUnwrap(formatter.date(from: "2026-12-21 09:00"))
        XCTAssertEqual(ReminderRequest.describe(date, calendar: formatter.calendar), "lundi 21 décembre à 09:00")
    }
}
