import XCTest
@testable import AlphaNote

/// Ce que fait Entrée dans la barre ⌘K : les règles du code, mêmes cas
/// qu'Android (docs/vectors/command-bar-v1.json, CommandRulesVectorTest.kt).
/// Tous les écarts sont listés d'un coup.
final class CommandRuleVectorTests: XCTestCase {
    func testCommandBarRules() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/command-bar-v1.json")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
        XCTAssertGreaterThan(cases.count, 40)
        var failures: [String] = []
        for item in cases {
            let question = try XCTUnwrap(item["question"] as? String)
            let expected = try XCTUnwrap(item["rule"] as? String)
            let got = CommandRule.match(question)?.rawValue ?? "inbox"
            if got != expected { failures.append("« \(question) » : attendu \(expected), obtenu \(got)") }
        }
        XCTAssertEqual(failures, [])
    }

    /// Les mots d'appel sont des mots entiers : avant, « journaliste »
    /// appelait une liste et « réveillon » un minuteur.
    func testMarkersAreWholeWords() {
        XCTAssertFalse(KeywordIntentRouter.isListRequest("le journaliste a rappelé", noteKeyword: nil))
        XCTAssertFalse(KeywordIntentRouter.isTimerRequest("réveillon chez Anne", noteKeyword: nil))
        XCTAssertFalse(KeywordIntentRouter.isMathRequest("Mathilde arrive vendredi", noteKeyword: nil))
        XCTAssertTrue(KeywordIntentRouter.isListRequest("ma liste de courses", noteKeyword: nil))
        XCTAssertTrue(KeywordIntentRouter.isTimerRequest("réveille-moi tôt", noteKeyword: nil))
        XCTAssertTrue(KeywordIntentRouter.isMathRequest("calcule 2 fois 3", noteKeyword: nil))
    }
}
