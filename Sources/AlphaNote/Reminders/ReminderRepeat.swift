import Foundation

/// Répétition d'un rappel (format A, docs/RAPPELS-REPETES.md, validé par Paul
/// le 21 décembre 2026) : un morceau de plus après les natures de la ligne,
/// et une date de fin facultative.
///
///     rappel 2026-12-21 07:00 : notification, sonnerie, chaque jour, jusqu'au 2027-03-31
///
/// La date de la ligne est l'ancre, jamais réécrite : la première occurrence.
/// Une version qui ne connaît pas la répétition (0.7.0) jette le morceau
/// comme une nature inconnue et sonne une fois, à l'ancre.
///
/// Mêmes règles qu'Android (`domain/ReminderRepeat.kt`) ; cas partagés :
/// docs/vectors/reminder-lines.json, reminder-repeats.json, reminder-missed.json.
struct ReminderRepeat: Equatable {
    enum Rule: Equatable {
        /// Tous les N jours (1 : chaque jour).
        case days(Int)
        /// Jours ISO (1 = lundi … 7 = dimanche) ; vide : le jour de l'ancre, chaque semaine.
        case weekly(Set<Int>)
        /// Le jour de l'ancre chaque mois ; le dernier jour des mois plus courts.
        case monthly
        /// Le jour de l'ancre chaque année ; 29 février → 28 les années ordinaires.
        case yearly
        /// Temps écoulé vrai depuis l'ancre.
        case hours(Int)
        /// Temps écoulé vrai depuis l'ancre, 15 minutes au moins.
        case minutes(Int)
    }

    var rule: Rule
    /// Dernier jour (local) où une occurrence peut sonner.
    var until: DateComponents?

    static let minimumMinutes = 15
    static let weekdayNames = ["lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche"]

    // MARK: - Texte

    /// La forme écrite, toujours la même : « chaque jour », « tous les 2 jours »,
    /// « chaque lundi et jeudi », « toutes les 2 heures »…
    var text: String {
        switch rule {
        case let .days(n): return n == 1 ? "chaque jour" : "tous les \(n) jours"
        case let .weekly(days):
            guard !days.isEmpty else { return "chaque semaine" }
            return "chaque " + days.sorted().map { Self.weekdayNames[$0 - 1] }.joined(separator: " et ")
        case .monthly: return "chaque mois"
        case .yearly: return "chaque année"
        case let .hours(n): return n == 1 ? "toutes les heures" : "toutes les \(n) heures"
        case let .minutes(n): return "toutes les \(n) minutes"
        }
    }

    /// « jusqu'au 2027-03-31 », ou nil sans date de fin.
    var untilText: String? {
        guard let until, let y = until.year, let m = until.month, let d = until.day else { return nil }
        return String(format: "jusqu'au %04d-%02d-%02d", y, m, d)
    }

    /// Les morceaux écrits sur la ligne, après les natures.
    var pieces: [String] { [text] + (untilText.map { [$0] } ?? []) }

    /// Un morceau de ligne (« Chaque  Jour ») : la règle, ou nil.
    static func parseRule(_ raw: String) -> Rule? {
        let piece = normalized(raw)
        switch piece {
        case "chaque jour", "tous les jours": return .days(1)
        case "chaque semaine", "toutes les semaines": return .weekly([])
        case "chaque mois", "tous les mois": return .monthly
        case "chaque année", "chaque annee", "tous les ans": return .yearly
        case "toutes les heures": return .hours(1)
        default: break
        }
        if let n = number(piece, #"^tous les (\d{1,4}) jours$"#), n >= 1 { return .days(n) }
        if let n = number(piece, #"^toutes les (\d{1,4}) heures$"#), n >= 1 { return .hours(n) }
        if let n = number(piece, #"^toutes les (\d{1,5}) minutes$"#), n >= minimumMinutes { return .minutes(n) }
        let names = weekdayNames.joined(separator: "|")
        if piece.range(of: "^chaque (?:\(names))(?: et (?:\(names)))*$", options: .regularExpression) != nil {
            let days = piece.dropFirst("chaque ".count).components(separatedBy: " et ")
                .compactMap { weekdayNames.firstIndex(of: $0).map { $0 + 1 } }
            return .weekly(Set(days))
        }
        return nil
    }

    /// « jusqu'au 2027-03-31 » (apostrophe droite ou courbe) : la date, ou nil
    /// (forme inconnue, date qui n'existe pas).
    static func parseUntil(_ raw: String) -> DateComponents? {
        let piece = normalized(raw).replacingOccurrences(of: "’", with: "'")
        guard let regex = try? NSRegularExpression(pattern: #"^jusqu'au (\d{4})-(\d{2})-(\d{2})$"#),
              let match = regex.firstMatch(in: piece, range: NSRange(piece.startIndex..., in: piece)) else { return nil }
        let values = (1...3).compactMap { Range(match.range(at: $0), in: piece).flatMap { Int(piece[$0]) } }
        guard values.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        guard (1...12).contains(values[1]), let first = calendar.date(from: DateComponents(year: values[0], month: values[1], day: 1)),
              let days = calendar.range(of: .day, in: .month, for: first), days.contains(values[2]) else { return nil }
        return DateComponents(year: values[0], month: values[1], day: values[2])
    }

    private static func normalized(_ raw: String) -> String {
        raw.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func number(_ text: String, _ pattern: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return Int(text[range])
    }

    // MARK: - Occurrences

    /// L'occurrence d'indice `index` (0 : l'ancre), ou nil si elle n'existe
    /// pas (jour de semaine hors des jours dits). `wall` : année, mois, jour,
    /// heure, minute de l'ancre telle qu'écrite ; `anchor` : son instant.
    private func occurrence(_ index: Int, wall: DateComponents, anchor: Date, calendar: Calendar) -> Date? {
        guard let year = wall.year, let month = wall.month, let day = wall.day else { return nil }
        let anchorDay = DateComponents(year: year, month: month, day: day)
        func at(_ parts: DateComponents) -> Date? {
            var parts = parts
            parts.hour = wall.hour
            parts.minute = wall.minute
            return calendar.date(from: parts)
        }
        func shiftedDay(_ days: Int) -> DateComponents? {
            // Midi, pour ne jamais tomber dans une heure sautée en comptant les jours.
            var noon = anchorDay
            noon.hour = 12
            guard let base = calendar.date(from: noon), let shifted = calendar.date(byAdding: .day, value: days, to: base) else { return nil }
            return calendar.dateComponents([.year, .month, .day], from: shifted)
        }
        if index == 0 { return anchor }
        switch rule {
        case let .days(n):
            return shiftedDay(index * n).flatMap(at)
        case let .weekly(days):
            if days.isEmpty { return shiftedDay(index * 7).flatMap(at) }
            guard let parts = shiftedDay(index), let date = at(parts) else { return nil }
            var noon = parts
            noon.hour = 12
            guard let noonDate = calendar.date(from: noon) else { return nil }
            let iso = (calendar.component(.weekday, from: noonDate) + 5) % 7 + 1
            return days.contains(iso) ? date : nil
        case .monthly:
            let total = (month - 1) + index
            return clamped(year: year + total / 12, month: total % 12 + 1, day: day, calendar: calendar).flatMap(at)
        case .yearly:
            return clamped(year: year + index, month: month, day: day, calendar: calendar).flatMap(at)
        case let .hours(n):
            return anchor.addingTimeInterval(TimeInterval(index * n * 3600))
        case let .minutes(n):
            return anchor.addingTimeInterval(TimeInterval(index * n * 60))
        }
    }

    private func clamped(year: Int, month: Int, day: Int, calendar: Calendar) -> DateComponents? {
        guard let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let days = calendar.range(of: .day, in: .month, for: first) else { return nil }
        return DateComponents(year: year, month: month, day: min(day, days.count))
    }

    /// Un indice d'où partir pour chercher autour de `time` : jamais après la
    /// première occurrence qui suit `time` (sous-estimé exprès).
    private func startIndex(before time: Date, anchor: Date) -> Int {
        let elapsed = time.timeIntervalSince(anchor)
        guard elapsed > 0 else { return 0 }
        let period: Double
        switch rule {
        case let .days(n): period = Double(n) * 86_400 + 3_600
        case let .weekly(days): period = days.isEmpty ? 7 * 86_400 + 3_600 : 86_400 + 3_600
        case .monthly: period = 31 * 86_400 + 3_600
        case .yearly: period = 366 * 86_400 + 3_600
        case let .hours(n): period = Double(n) * 3_600
        case let .minutes(n): period = Double(n) * 60
        }
        return max(0, Int(elapsed / period) - 2)
    }

    /// L'occurrence passe la date de fin (jour local de l'occurrence).
    private func isAfterEnd(_ date: Date, calendar: Calendar) -> Bool {
        guard let until, let y = until.year, let m = until.month, let d = until.day else { return false }
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0, parts.month ?? 0, parts.day ?? 0) > (y, m, d)
    }

    /// Les occurrences strictement après `after`, dans l'ordre, au plus
    /// `limit`, jusqu'à `through` compris (nil : sans borne).
    func occurrences(wall: DateComponents, anchor: Date, after: Date, through: Date? = nil,
                     limit: Int, calendar: Calendar) -> [Date] {
        var result: [Date] = []
        var index = startIndex(before: after, anchor: anchor)
        var misses = 0
        while result.count < limit, misses < 4_000 {
            defer { index += 1 }
            guard let date = occurrence(index, wall: wall, anchor: anchor, calendar: calendar) else { misses += 1; continue }
            if isAfterEnd(date, calendar: calendar) { break }
            if let through, date > through { break }
            if date > after { result.append(date); misses = 0 } else { misses += 1 }
        }
        return result
    }

    /// La dernière occurrence à `time` ou avant, pas avant `notBefore` (nil : aucune).
    func last(wall: DateComponents, anchor: Date, atOrBefore time: Date, notBefore: Date,
              calendar: Calendar) -> Date? {
        var limit = time
        // Date de fin passée : on cherche avant la fin de ce jour-là.
        if let until, let day = calendar.date(from: DateComponents(year: until.year, month: until.month, day: until.day)),
           let next = calendar.date(byAdding: .day, value: 1, to: day) {
            limit = min(limit, next.addingTimeInterval(-1))
        }
        var index = startIndex(before: limit, anchor: anchor)
        var found: Date?
        var misses = 0
        while misses < 4_000 {
            defer { index += 1 }
            guard let date = occurrence(index, wall: wall, anchor: anchor, calendar: calendar) else { misses += 1; continue }
            if date > limit { break }
            found = date
            misses = 0
        }
        guard let found, found >= notBefore else { return nil }
        return found
    }
}

extension Reminder {
    /// Le jour et l'heure de l'ancre tels qu'écrits (une heure sautée garde son 02:30).
    var wall: DateComponents {
        let parts = stamp.split(whereSeparator: { $0 == "-" || $0 == " " || $0 == ":" }).compactMap { Int($0) }
        guard parts.count == 5 else { return DateComponents() }
        return DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4])
    }

    /// Les prochaines sonneries strictement après `after` : l'ancre seule pour
    /// un rappel simple, au plus `limit` jusqu'à `through` sinon.
    func occurrences(after: Date, through: Date? = nil, limit: Int, calendar: Calendar = .current) -> [Date] {
        guard let repeating else { return at > after && (through.map { at <= $0 } ?? true) ? [at] : [] }
        return repeating.occurrences(wall: wall, anchor: at, after: after, through: through, limit: limit,
                                     calendar: Reminders.gregorian(like: calendar))
    }

    /// Rappel manqué (téléphone éteint) : la dernière occurrence passée à
    /// `now` depuis celle qui était armée, dite une seule fois.
    func lastMissed(armed: Date, now: Date, calendar: Calendar = .current) -> Date? {
        guard let repeating else { return at >= armed && at <= now ? at : nil }
        return repeating.last(wall: wall, anchor: at, atOrBefore: now, notBefore: armed, calendar: Reminders.gregorian(like: calendar))
    }
}
