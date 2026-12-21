import XCTest
@testable import AlphaNote

/// Rappels répétés (format A) : occurrences, rappels manqués, bouton
/// « Arrêter » et alarmes répétées. Cas partagés avec Android
/// (docs/vectors/reminder-repeats.json, reminder-missed.json) ; tous les
/// écarts sont listés d'un coup, comme côté Kotlin (ReminderRepeatTest.kt).
@MainActor
final class ReminderRepeatTests: XCTestCase {

    private func vectors(_ name: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/\(name)")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func calendar(_ vectors: [String: Any]) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: try XCTUnwrap(vectors["zone"] as? String)))
        return calendar
    }

    private func formatter(_ calendar: Calendar, _ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter
    }

    func testOccurrences() throws {
        let vectors = try vectors("reminder-repeats.json")
        let calendar = try calendar(vectors)
        let local = formatter(calendar, "yyyy-MM-dd HH:mm")
        let shown = formatter(calendar, "yyyy-MM-dd HH:mm xxx")
        let cases = try XCTUnwrap(vectors["cases"] as? [[String: Any]])
        XCTAssertGreaterThan(cases.count, 10)
        var failures: [String] = []
        for item in cases {
            let line = try XCTUnwrap(item["line"] as? String)
            let now = try XCTUnwrap(local.date(from: try XCTUnwrap(item["now"] as? String)))
            let expected = try XCTUnwrap(item["next"] as? [String])
            guard let reminder = Reminders.parse(line, timeZone: calendar.timeZone).first, reminder.repeating != nil else {
                failures.append("\(line) : pas lu comme un rappel répété")
                continue
            }
            let got = reminder.occurrences(after: now, limit: 5, calendar: calendar).map(shown.string(from:))
            if got != expected { failures.append("\(item["name"] ?? line) : attendu \(expected), obtenu \(got)") }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testMissed() throws {
        let vectors = try vectors("reminder-missed.json")
        let calendar = try calendar(vectors)
        let local = formatter(calendar, "yyyy-MM-dd HH:mm")
        var failures: [String] = []
        for item in try XCTUnwrap(vectors["cases"] as? [[String: Any]]) {
            let line = try XCTUnwrap(item["line"] as? String)
            let armed = try XCTUnwrap(local.date(from: try XCTUnwrap(item["armed"] as? String)))
            let now = try XCTUnwrap(local.date(from: try XCTUnwrap(item["now"] as? String)))
            let reminder = try XCTUnwrap(Reminders.parse(line, timeZone: calendar.timeZone).first, line)
            let missed = reminder.lastMissed(armed: armed, now: now, calendar: calendar).map(local.string(from:))
            let next = reminder.occurrences(after: now, limit: 1, calendar: calendar).first.map(local.string(from:))
            if missed != item["missed"] as? String || next != item["next"] as? String {
                failures.append("\(item["name"] ?? line) : attendu \(item["missed"] ?? "nil") / \(item["next"] ?? "nil"), obtenu \(missed ?? "nil") / \(next ?? "nil")")
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testStops() throws {
        let vectors = try vectors("reminder-repeats.json")
        var failures: [String] = []
        for item in try XCTUnwrap(vectors["stops"] as? [[String: Any]]) {
            let content = try XCTUnwrap(item["content"] as? String)
            let stamp = try XCTUnwrap(item["stamp"] as? String)
            let after = stamp == "alarm" ? NoteStore.withoutAlarmRepeat(content) : Reminders.withoutRepeat(content, stamp: stamp)
            if after != item["after"] as? String {
                failures.append("\(item["name"] ?? content) : attendu \(item["after"] ?? "nil"), obtenu \(after ?? "nil")")
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testRepeatingAlarms() throws {
        let vectors = try vectors("reminder-repeats.json")
        let calendar = try calendar(vectors)
        let local = formatter(calendar, "yyyy-MM-dd HH:mm")
        let shown = formatter(calendar, "yyyy-MM-dd HH:mm xxx")
        var failures: [String] = []
        for item in try XCTUnwrap(vectors["alarms"] as? [[String: Any]]) {
            let line = try XCTUnwrap(item["line"] as? String)
            let now = try XCTUnwrap(local.date(from: try XCTUnwrap(item["now"] as? String)))
            let expected = try XCTUnwrap(item["next"] as? [String])
            let content = "timer\n" + line
            let setting = NoteStore.timerParameters(content: content)
            var got: [String] = []
            if let days = NoteStore.alarmRepeatDays(content: content) {
                var from = now
                for _ in expected {
                    let next = from.addingTimeInterval(TimerSession.secondsUntil(setting.seconds, days: days, from: from, calendar: calendar))
                    got.append(shown.string(from: next))
                    from = next
                }
            }
            if got != expected { failures.append("\(item["name"] ?? line) : attendu \(expected), obtenu \(got)") }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// Une ligne répétée garde son ancre ; la forme écrite revient telle quelle.
    func testLineRoundTrip() throws {
        let line = "rappel 2026-12-21 07:00 : notification, sonnerie, vibration, chaque lundi et jeudi, jusqu'au 2027-03-31"
        let reminder = try XCTUnwrap(Reminders.parse(line).first)
        XCTAssertEqual(Reminders.line(at: reminder.at, kinds: reminder.kinds, repeating: reminder.repeating), line)
    }
}
