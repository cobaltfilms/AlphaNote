import XCTest
@testable import AlphaNote

/// Minuteurs, alarmes et lignes de rappel : cas partagés avec Android
/// (docs/vectors/timer-requests.json, timer-notes.json, reminder-lines.json).
/// Tous les écarts sont listés d'un coup, comme côté Kotlin.
@MainActor
final class TimerVectorTests: XCTestCase {

    private func vectors(_ name: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/\(name)")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func calendar(_ zone: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        return calendar
    }

    func testTimerRequests() throws {
        let cases = try XCTUnwrap(vectors("timer-requests.json")["cases"] as? [[String: Any]])
        XCTAssertGreaterThan(cases.count, 80)
        var failures: [String] = []
        for item in cases {
            let question = try XCTUnwrap(item["question"] as? String)
            let result = KeywordIntentRouter.parseTimerRequest(question)
            if item["none"] as? Bool == true {
                if let result { failures.append("\(question) : attendu rien, obtenu \(result.type.rawValue) \(result.totalSeconds)") }
                continue
            }
            let type = try XCTUnwrap(item["type"] as? String)
            let seconds = try XCTUnwrap(item["seconds"] as? Int)
            guard let result else {
                failures.append("\(question) : attendu \(type) \(seconds), obtenu rien")
                continue
            }
            if result.type.rawValue != type || result.totalSeconds != seconds {
                failures.append("\(question) : attendu \(type) \(seconds), obtenu \(result.type.rawValue) \(result.totalSeconds)")
            }
            if type == "alarm" {
                let armed = item["armed"] as? Bool ?? true
                if KeywordIntentRouter.armsAlarm(question) != armed {
                    failures.append("\(question) : armée attendu \(armed)")
                }
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testTimerNoteSettings() throws {
        let cases = try XCTUnwrap(vectors("timer-notes.json")["settings"] as? [[String: Any]])
        var failures: [String] = []
        for item in cases {
            let content = try XCTUnwrap(item["content"] as? String)
            let mode = try XCTUnwrap(item["mode"] as? String)
            let seconds = try XCTUnwrap(item["seconds"] as? Int)
            let result = NoteStore.timerParameters(content: content)
            if result.mode.rawValue != mode || result.seconds != seconds {
                failures.append("\(content.debugDescription) : attendu \(mode) \(seconds), obtenu \(result.mode.rawValue) \(result.seconds)")
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testAlarmDelayAcrossDaylightSavingChanges() throws {
        let vectors = try vectors("timer-notes.json")
        let calendar = try calendar(try XCTUnwrap(vectors["zone"] as? String))
        let cases = try XCTUnwrap(vectors["until"] as? [[String: Any]])
        let iso = ISO8601DateFormatter()
        var failures: [String] = []
        for item in cases {
            let stamp = try XCTUnwrap(item["now"] as? String)
            let now = try XCTUnwrap(iso.date(from: stamp))
            let alarm = try XCTUnwrap(item["alarm"] as? Int)
            let expected = try XCTUnwrap(item["seconds"] as? Int)
            let delay = TimerSession.secondsUntil(alarm, from: now, calendar: calendar)
            if delay != TimeInterval(expected) {
                failures.append("\(stamp) → \(TimerSession.clock(alarm)) : attendu \(expected) s, obtenu \(delay) s")
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testReminderLines() throws {
        let vectors = try vectors("reminder-lines.json")
        let calendar = try calendar(try XCTUnwrap(vectors["zone"] as? String))
        let cases = try XCTUnwrap(vectors["cases"] as? [[String: Any]])
        let instant = DateFormatter()
        instant.locale = Locale(identifier: "en_US_POSIX")
        instant.calendar = calendar
        instant.timeZone = calendar.timeZone
        instant.dateFormat = "yyyy-MM-dd'T'HH:mmxxx"
        var failures: [String] = []
        for item in cases {
            let line = try XCTUnwrap(item["line"] as? String)
            let parsed = Reminders.parse(line, timeZone: calendar.timeZone)
            if item["none"] as? Bool == true {
                if !parsed.isEmpty { failures.append("\(line) : attendu rien, obtenu \(parsed)") }
                continue
            }
            let fires = try XCTUnwrap(item["fires"] as? String)
            let kinds = try XCTUnwrap(item["kinds"] as? [String])
            guard parsed.count == 1, let reminder = parsed.first else {
                failures.append("\(line) : attendu un rappel à \(fires), obtenu \(parsed)")
                continue
            }
            let readKinds = ReminderKind.allCases.filter(reminder.kinds.contains).map(\.rawValue)
            if instant.string(from: reminder.at) != fires || readKinds != kinds {
                failures.append("\(line) : attendu \(fires) \(kinds), obtenu \(instant.string(from: reminder.at)) \(readKinds)")
            }
            // Rappels répétés : la répétition et la date de fin lues, sous leur forme écrite.
            let repeatText = item["repeat"] as? String
            let untilText = (item["until"] as? String).map { "jusqu'au " + $0 }
            if reminder.repeating?.text != repeatText || reminder.repeating?.untilText != untilText {
                failures.append("\(line) : attendu \(repeatText ?? "sans répétition") \(untilText ?? ""), obtenu \(String(describing: reminder.repeating?.pieces))")
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }
}
