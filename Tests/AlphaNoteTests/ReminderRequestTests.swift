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
        /// L'heure de la demande quand ce n'est pas celle du fichier.
        let now: String?
        /// Le fuseau du cas, sinon celui de la machine.
        let zone: String?
        let at: String?
        let text: String?
        let unreadable: Bool?
        /// Ce que le message de refus doit contenir.
        let says: String?
        let none: Bool?
        let asks: Asks?
        /// Rappel répété : la répétition écrite sur la ligne, et sa date de fin.
        let `repeat`: String?
        let until: String?
        /// Alarme répétée (note minuteur) : l'heure « HH:MM » ; `repeat` dit les jours.
        let alarm: String?
    }

    /// L'app demande (décision 8) : les choix, la question et les boutons.
    private struct Asks: Decodable {
        let kind: String
        let options: [String]
        let other: String?
        let prompt: String
        let labels: [String]
        /// La répétition gardée pour le choix de l'heure.
        let `repeat`: String?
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
        let fileNow = try XCTUnwrap(formatter.date(from: vectors.now))
        XCTAssertGreaterThan(vectors.cases.count, 20)
        for item in vectors.cases {
            let formatter = Reminders.formatter()
            if let zone = item.zone {
                formatter.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
                formatter.calendar.timeZone = formatter.timeZone
            }
            let fileNow = try XCTUnwrap(formatter.date(from: vectors.now))
            let now = try item.now.map { try XCTUnwrap(formatter.date(from: $0), $0) } ?? fileNow
            let result = ReminderRequest.parse(item.question, now: now, calendar: formatter.calendar)
            if let asks = item.asks {
                guard case let .ask(question) = result else {
                    XCTFail("\(item.question) : attendu une question, obtenu \(String(describing: result))")
                    continue
                }
                XCTAssertEqual(question.kind == .day ? "day" : "time", asks.kind, item.question)
                XCTAssertEqual(question.options.map(formatter.string(from:)), asks.options, item.question)
                XCTAssertEqual(question.other.map(formatter.string(from:)), asks.other, item.question)
                XCTAssertEqual(question.text, item.text, item.question)
                XCTAssertEqual(question.prompt(now: now, calendar: formatter.calendar), asks.prompt, item.question)
                XCTAssertEqual(question.options.map { question.label($0, now: now, calendar: formatter.calendar) }, asks.labels, item.question)
                XCTAssertEqual(question.repeating?.text, asks.repeat, item.question)
            } else if item.none == true {
                XCTAssertNil(result, item.question)
            } else if item.unreadable == true {
                guard case let .unreadable(message) = result else {
                    XCTFail("\(item.question) : attendu illisible, obtenu \(String(describing: result))")
                    continue
                }
                if let says = item.says {
                    XCTAssertTrue(message.contains(says), "\(item.question) : « \(message) » ne contient pas \(says)")
                }
            } else if let alarm = item.alarm {
                guard case let .alarm(clock, days) = result else {
                    XCTFail("\(item.question) : attendu une alarme répétée, obtenu \(String(describing: result))")
                    continue
                }
                let rule = days.count == 7 ? ReminderRepeat(rule: .days(1)) : ReminderRepeat(rule: .weekly(days))
                XCTAssertEqual(String(format: "%02d:%02d", clock / 3600, clock % 3600 / 60), alarm, item.question)
                XCTAssertEqual(rule.text, item.repeat, item.question)
            } else if let repeatText = item.repeat {
                guard case let .repeating(at, text, rule, stamp) = result else {
                    XCTFail("\(item.question) : attendu un rappel répété, obtenu \(String(describing: result))")
                    continue
                }
                XCTAssertEqual(stamp ?? formatter.string(from: at), item.at, item.question)
                XCTAssertEqual(text, item.text, item.question)
                XCTAssertEqual(rule.text, repeatText, item.question)
                XCTAssertEqual(rule.untilText, item.until.map { "jusqu'au " + $0 }, item.question)
            } else {
                guard case let .reminder(at, text, stamp) = result else {
                    XCTFail("\(item.question) : attendu un rappel, obtenu \(String(describing: result))")
                    continue
                }
                XCTAssertEqual(stamp ?? formatter.string(from: at), item.at, item.question)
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

    /// « dans 20 minutes » à 08:00:30 : 08:21, jamais avant l'heure dite
    /// (la ligne de rappel n'a pas de secondes).
    func testDurationRoundsUpToTheNextMinute() throws {
        let formatter = Reminders.formatter()
        let now = try XCTUnwrap(formatter.date(from: "2026-12-20 08:00")).addingTimeInterval(30)
        guard case let .reminder(at, text, _) = ReminderRequest.parse("dans 20 minutes sortir le linge", now: now, calendar: formatter.calendar) else {
            return XCTFail("attendu un rappel")
        }
        XCTAssertEqual(formatter.string(from: at), "2026-12-20 08:21")
        XCTAssertEqual(text, "Sortir le linge")
    }

    /// Sans mot d'appel, seule la durée en tête de phrase fait un rappel ; les
    /// questions (heure manquante) passent aussi la règle de la barre.
    func testDurationFormAndQuestionsPassTheMarkerRule() throws {
        let now = try XCTUnwrap(Reminders.formatter().date(from: "2026-12-20 08:00"))
        XCTAssertNotNil(ReminderRequest.parse("dans 20 minutes sortir le linge", now: now, requireMarker: true))
        XCTAssertNotNil(ReminderRequest.parse("rappelle-moi d'appeler Marc", now: now, requireMarker: true))
        XCTAssertNil(ReminderRequest.parse("appeler Marc demain", now: now, requireMarker: true))
    }

    /// « dans 1 heure » la nuit du passage à l'heure d'été (Bruxelles) : une
    /// vraie heure plus tard, 01:30 → 03:30 ; même règle qu'Android.
    func testDurationCountsRealElapsedTimeAcrossDST() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Brussels"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 3, day: 28, hour: 1, minute: 30)))
        guard case let .reminder(at, _, _) = ReminderRequest.parse("dans 1 heure sortir le chien", now: now, calendar: calendar) else {
            return XCTFail("attendu un rappel")
        }
        XCTAssertEqual(at.timeIntervalSince(now), 3600)
        XCTAssertEqual(calendar.dateComponents([.hour, .minute], from: at), DateComponents(hour: 3, minute: 30))
    }

    /// Décision 8 : sonnerie, vibration et notification.
    func testDefaultKindsRingVibrateAndNotify() {
        XCTAssertEqual(ReminderRequest.defaultKinds, [.notification, .sonnerie, .vibration])
    }

    func testDescribeNamesTheDayInFrench() throws {
        let formatter = Reminders.formatter()
        let date = try XCTUnwrap(formatter.date(from: "2026-12-21 09:00"))
        XCTAssertEqual(ReminderRequest.describe(date, calendar: formatter.calendar), "lundi 21 décembre à 09:00")
    }
}
