import Foundation

/// La question posée quand une demande de rappel ne dit pas l'heure, ou pas
/// sûrement (décision 8 du 21 décembre 2026) : « rappel demain : … », « … ce
/// soir », « rappelle-moi d'appeler Marc », « lundi » dit un lundi. Rien n'est
/// écrit avant qu'on choisisse ; Échap ne crée rien et garde le brouillon.
///
/// Mêmes choix, même question et mêmes libellés qu'Android
/// (domain/ReminderRequest.kt, `ReminderQuestion`) : docs/vectors/reminder-requests.json.
struct ReminderQuestion: Equatable {
    enum Kind: Equatable {
        /// L'heure manque : quelques heures, et « Autre heure… ».
        case time
        /// « lundi » dit un lundi : aujourd'hui ou dans une semaine.
        case day
    }

    /// La tâche (vide si la demande n'en dit pas).
    let text: String
    let kind: Kind
    /// Les choix proposés, dans l'ordre, tous à venir.
    let options: [Date]
    /// « Autre heure… » : le sélecteur s'ouvre sur ce moment. Nil : pas d'autre choix.
    let other: Date?
    /// Question `.day` : le jour dit de chaque choix (« lundi soir à minuit »
    /// dit lundi, sonne mardi à 00:00). Vide : le jour de l'heure qui sonne.
    var days: [Date] = []
    /// Rappel répété dont l'heure manque : la répétition gardée pour la ligne écrite.
    var repeating: ReminderRepeat? = nil

    private func saidDay(_ index: Int) -> Date? {
        index < days.count ? days[index] : (index < options.count ? options[index] : nil)
    }

    /// « Rappel demain : à quelle heure ? », « Dimanche : aujourd'hui ou dans une semaine ? ».
    func prompt(now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let first = options.first else { return "Rappel : à quelle heure ?" }
        switch kind {
        case .day:
            return "\(Self.capitalized(Self.format("EEEE", saidDay(0) ?? first, calendar))) : aujourd'hui ou dans une semaine ?"
        case .time:
            guard sameDay(calendar) else { return "Rappel : à quelle heure ?" }
            return "Rappel \(Self.dayName(first, now: now, calendar: calendar)) : à quelle heure ?"
        }
    }

    /// « 09:00 » quand tous les choix tombent le même jour (la question le
    /// nomme) ; sinon « Aujourd'hui 09:00 », « Demain 09:00 », « Dimanche 27 décembre 09:00 ».
    func label(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let clock = Self.format("HH:mm", date, calendar)
        if kind == .time, sameDay(calendar) { return clock }
        let day = kind == .day ? (options.firstIndex(of: date).flatMap(saidDay) ?? date) : date
        return "\(Self.capitalized(Self.dayName(day, now: now, calendar: calendar))) \(clock)"
    }

    private func sameDay(_ calendar: Calendar) -> Bool {
        guard let first = options.first else { return true }
        return options.allSatisfy { calendar.isDate($0, inSameDayAs: first) }
    }

    /// « aujourd'hui », « demain », sinon « dimanche 27 décembre ».
    static func dayName(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "aujourd'hui" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "demain"
        }
        return format("EEEE d MMMM", date, calendar)
    }

    private static func format(_ pattern: String, _ date: Date, _ calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    private static func capitalized(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}
