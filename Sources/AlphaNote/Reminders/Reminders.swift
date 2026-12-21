import Foundation

/// Nature d'une alerte. Une alerte peut en combiner plusieurs.
enum ReminderKind: String, CaseIterable {
    case notification
    case sonnerie
    case vibration

    static func parse(_ raw: String) -> ReminderKind? {
        ReminderKind(rawValue: raw.trimmingCharacters(in: .whitespaces).lowercased())
    }
}

/// Un rappel : une date et heure locales, et les natures d'alerte à cette heure.
struct Reminder: Equatable {
    let at: Date
    let kinds: Set<ReminderKind>
}

/// Rappels stockés dans le texte de la note, une ligne chacun :
///
///     rappel 2026-11-10 18:00 : notification, sonnerie, vibration
///
/// Même format que la version Android (`domain/Reminders.kt`) : le texte se
/// synchronise tel quel, chaque appareil reprogramme ses propres alertes.
enum Reminders {
    static let stampFormat = "yyyy-MM-dd HH:mm"

    private static let line = try! NSRegularExpression(
        pattern: #"^\s*rappel\s+(\d{4}-\d{2}-\d{2} \d{2}:\d{2})\s*:\s*(.+?)\s*$"#,
        options: [.caseInsensitive]
    )

    /// Ligne de la forme d'un rappel (« rappel 2026-11-10 18:00 : … »).
    static func isReminderLine(_ raw: String) -> Bool {
        line.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) != nil
    }

    /// Rappels de la note, dans l'ordre du texte. Une ligne mal formée est ignorée.
    /// Une date ou une heure qui n'existe pas (30 février, 24:00) rend la
    /// ligne illisible, comme sur Android. Une heure sautée au passage à
    /// l'heure d'été sonne décalée d'autant (02:30 → 03:30), une heure vécue
    /// deux fois sonne la première fois : mêmes instants qu'Android, cas
    /// partagés dans docs/vectors/reminder-lines.json.
    static func parse(_ content: String, timeZone: TimeZone = .current) -> [Reminder] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return content.components(separatedBy: "\n").compactMap { raw in
            let range = NSRange(raw.startIndex..., in: raw)
            guard let match = line.firstMatch(in: raw, range: range),
                  let stampRange = Range(match.range(at: 1), in: raw),
                  let kindsRange = Range(match.range(at: 2), in: raw),
                  let at = date(String(raw[stampRange]), calendar: calendar)
            else { return nil }
            let kinds = Set(raw[kindsRange].split(separator: ",").compactMap { ReminderKind.parse(String($0)) })
            return kinds.isEmpty ? nil : Reminder(at: at, kinds: kinds)
        }
    }

    /// La ligne de rappel. Les natures sont écrites dans l'ordre de `ReminderKind`.
    static func line(at: Date, kinds: Set<ReminderKind>) -> String {
        let names = ReminderKind.allCases.filter { kinds.contains($0) }.map(\.rawValue).joined(separator: ", ")
        return "rappel \(formatter().string(from: at)) : \(names)"
    }

    /// Ajoute un rappel en fin de texte, sur sa propre ligne.
    static func withReminder(_ content: String, at: Date, kinds: Set<ReminderKind>) -> String {
        let separator = content.isEmpty || content.hasSuffix("\n") ? "" : "\n"
        return content + separator + line(at: at, kinds: kinds)
    }

    /// « 2026-11-10 18:00 » → instant local. Nil pour une date ou une heure
    /// qui n'existe pas ; l'heure sautée ou doublée est résolue par
    /// `Calendar.date(from:)` (décalée d'autant, ou la première des deux).
    static func date(_ stamp: String, calendar: Calendar) -> Date? {
        let parts = stamp.split(whereSeparator: { $0 == "-" || $0 == " " || $0 == ":" }).compactMap { Int($0) }
        guard parts.count == 5 else { return nil }
        let (year, month, day, hour, minute) = (parts[0], parts[1], parts[2], parts[3], parts[4])
        guard year >= 1, (1...12).contains(month), (0..<24).contains(hour), (0..<60).contains(minute),
              let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let days = calendar.range(of: .day, in: .month, for: first), days.contains(day) else { return nil }
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))
    }

    /// Formatteur strict, heure locale : « 2026-11-10 18:00 » ↔ Date.
    static func formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = stampFormat
        formatter.isLenient = false
        return formatter
    }
}
