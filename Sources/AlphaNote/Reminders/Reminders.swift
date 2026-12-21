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
/// `repeating` : la répétition (rappels répétés, 21 décembre 2026) ; `at` est
/// alors l'ancre, la première occurrence. `stamp` : la date telle qu'écrite.
struct Reminder: Equatable {
    let at: Date
    let kinds: Set<ReminderKind>
    var repeating: ReminderRepeat? = nil
    var stamp: String = ""

    /// La date écrite ne compte pas : deux rappels au même instant sont le même.
    static func == (lhs: Reminder, rhs: Reminder) -> Bool {
        lhs.at == rhs.at && lhs.kinds == rhs.kinds && lhs.repeating == rhs.repeating
    }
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
            let pieces = raw[kindsRange].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            let kinds = Set(pieces.compactMap { ReminderKind.parse($0) })
            guard !kinds.isEmpty else { return nil }
            // La première répétition lisible compte ; une date de fin n'a de
            // sens qu'avec elle. Un morceau inconnu est jeté, comme en 0.7.0.
            var repeating = pieces.lazy.compactMap { ReminderRepeat.parseRule($0) }.first.map { ReminderRepeat(rule: $0) }
            if repeating != nil { repeating?.until = pieces.lazy.compactMap { ReminderRepeat.parseUntil($0) }.first }
            return Reminder(at: at, kinds: kinds, repeating: repeating, stamp: String(raw[stampRange]))
        }
    }

    /// La ligne de rappel. Les natures sont écrites dans l'ordre de `ReminderKind`.
    /// La répétition suit les natures (format A) : « …, sonnerie, chaque jour ».
    /// `stamp` : la date déjà écrite (heure sautée dite telle quelle), sinon celle de `at`.
    static func line(at: Date, kinds: Set<ReminderKind>, repeating: ReminderRepeat? = nil, stamp: String? = nil) -> String {
        let names = ReminderKind.allCases.filter { kinds.contains($0) }.map(\.rawValue) + (repeating?.pieces ?? [])
        return "rappel \(stamp ?? formatter().string(from: at)) : \(names.joined(separator: ", "))"
    }

    /// Ajoute un rappel en fin de texte, sur sa propre ligne.
    static func withReminder(_ content: String, at: Date, kinds: Set<ReminderKind>, repeating: ReminderRepeat? = nil) -> String {
        let separator = content.isEmpty || content.hasSuffix("\n") ? "" : "\n"
        return content + separator + line(at: at, kinds: kinds, repeating: repeating)
    }

    /// Bouton « Arrêter » d'un rappel répété : la ligne de cette ancre perd sa
    /// répétition et sa date de fin, le reste est gardé tel qu'écrit. Écrit
    /// dans la note, l'arrêt se synchronise sur tous les appareils. Nil : pas
    /// de ligne répétée de cette ancre (déjà arrêtée, ailleurs peut-être).
    static func withoutRepeat(_ content: String, stamp: String) -> String? {
        var lines = content.components(separatedBy: "\n")
        for (index, raw) in lines.enumerated() {
            let range = NSRange(raw.startIndex..., in: raw)
            guard let match = line.firstMatch(in: raw, range: range),
                  let stampRange = Range(match.range(at: 1), in: raw), raw[stampRange] == stamp,
                  let kindsRange = Range(match.range(at: 2), in: raw) else { continue }
            let pieces = raw[kindsRange].split(separator: ",").map(String.init)
            let kept = pieces.filter { ReminderRepeat.parseRule($0) == nil && ReminderRepeat.parseUntil($0) == nil }
            guard kept.count != pieces.count else { continue }
            // Seule la première ligne répétée de cette ancre ; la fin de ligne
            // (espaces, « \r » d'un texte Windows) est gardée telle quelle.
            lines[index] = raw[..<kindsRange.lowerBound] + kept.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")
                + raw[kindsRange.upperBound...]
            return lines.joined(separator: "\n")
        }
        return nil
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

    /// Le calendrier des rappels : grégorien, dans le fuseau de `base` (le
    /// calendrier du système peut être bouddhiste ou japonais ; les dates des
    /// lignes et leurs répétitions sont grégoriennes).
    static func gregorian(like base: Calendar = .current) -> Calendar {
        guard base.identifier != .gregorian else { return base }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = base.timeZone
        return calendar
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
