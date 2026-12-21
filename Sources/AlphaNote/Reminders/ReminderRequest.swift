import Foundation

/// Demande de rappel daté tapée ou dictée dans la barre ⌘K : « rappelle-moi
/// d'appeler le dentiste demain à 9h », « rappel le 24 décembre à 18h :
/// acheter du pain ». Lecture déterministe, sans IA : un jour (demain,
/// après-demain, un jour de la semaine, « le 24 décembre », « le 24/12 »,
/// « dans 3 jours »), une heure, et le texte de la tâche. Le résultat devient
/// une ligne de rappel ordinaire (`Reminders`), programmée comme les autres.
///
/// Seuls le jour le plus proche de l'heure et les mots « soir », « matin »
/// liés à ce jour ou à cette heure comptent : « rappel lundi à 9h : préparer
/// le dîner de ce soir » se lit lundi à 9h. Une alarme sans jour (« mets une
/// alarme à 7h ») n'est pas un rappel : elle reste une alarme ordinaire.
///
/// Mêmes règles qu'Android (domain/ReminderRequest.kt), mêmes cas :
/// docs/vectors/reminder-requests.json.
enum ReminderRequest: Equatable {
    /// Date et heure locales du rappel ; `text` : la tâche (vide si la demande n'en dit pas).
    case reminder(at: Date, text: String)
    /// Demande de rappel daté qu'on ne sait pas lire : rien n'est écrit, la raison est dite.
    case unreadable(String)

    /// Comme la fiche « Rappel… » : une notification qui sonne.
    static let defaultKinds: Set<ReminderKind> = [.notification, .sonnerie]

    /// Nil quand la demande n'est pas un rappel daté (minuteur, alarme sans
    /// jour, « dans 10 minutes »…). `requireMarker` : sans « rappel »
    /// ou « rappelle-moi » explicite, rien n'est reconnu (demande classée texte).
    static func parse(_ question: String, now: Date = Date(), calendar: Calendar = .current,
                      requireMarker: Bool = false) -> ReminderRequest? {
        let text = question.replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
        // « dans 10 minutes », « pendant 2 h » : une durée, donc un minuteur.
        if first(Pattern.countdown, in: text) != nil { return nil }
        let reminderMarkers = all(Pattern.reminderMarker, in: text)
        // Le premier mot d'appel dit ce qu'est la demande ; un autre plus loin
        // fait partie de la tâche (« rappel samedi à 10h : acheter un réveil »).
        let marker = (reminderMarkers + all(Pattern.alarmMarker, in: text)).min { $0.range.location < $1.range.location }
        if requireMarker, marker == nil { return nil }
        let asksReminder = marker.map { marker in reminderMarkers.contains { $0.range == marker.range } } ?? false
        let clock = clockTime(in: text)
        let day = dayExpression(in: text, near: clock?.range)
        // « soir » ne compte que dit avec l'heure (« 8h du soir ») ou le jour
        // (« demain soir », « ce soir ») : pas quand il est dans la tâche.
        let time = clock?.resolved(dayIsEvening: day?.evening == true)

        // Un rappel qui revient (« tous les jours », « chaque lundi », « every
        // day at 7 ») est refusé : programmé une seule fois sans le dire, il
        // ferait manquer les suivants. Seuls les mots de l'échéance comptent :
        // une répétition qui appartient à la tâche ne refuse rien.
        let bareHour = first(Pattern.bareHour, in: text)
        if marker != nil || time != nil || day != nil || bareHour != nil,
           let repeating = scheduleRepetition(in: text, schedule: [marker?.range, day?.range, time?.range, bareHour?.range].compactMap { $0 }) {
            return .unreadable("Un rappel qui se répète (« \(substring(text, repeating)) ») n'est pas pris en charge : "
                               + "indique une seule date (demain, lundi, le 24 décembre).")
        }
        if day == nil, marker != nil || time != nil, let unknown = first(Pattern.unknownDay, in: text) {
            return .unreadable("Je ne sais pas lire « \(substring(text, unknown.range)) » : indique un jour (demain, lundi, le 24 décembre).")
        }

        var removed: [NSRange] = []
        if let marker { removed.append(marker.range) }
        if let day { removed.append(day.range) }
        if let time { removed.append(time.range) }
        let task = taskText(text, removing: removed)

        guard let day else {
            // Pas de jour : un rappel seulement s'il est demandé comme tel
            // (« rappel », « rappelle-moi »), avec une heure et une tâche
            // (« rappelle-moi d'arroser à 18h »). Une alarme sans jour reste
            // une alarme ordinaire, armée comme avant (« mets une alarme à
            // 7h », « réveille-moi à 7h pour le train »).
            guard asksReminder, let time, !task.isEmpty else { return nil }
            return nextOccurrence(of: time, now: now, calendar: calendar).map { .reminder(at: $0, text: task) }
                ?? .unreadable("Heure du rappel non reconnue.")
        }
        guard let time else {
            return .unreadable("Indique l'heure du rappel, par exemple « demain à 9h ».")
        }
        // « ce soir à minuit », « demain soir à minuit » : le minuit qui
        // termine cette soirée, donc au début du jour suivant.
        let endOfEvening = day.evening && time.fixed && time.hour == 0
        switch resolve(day.kind, time: time, endOfEvening: endOfEvening, now: now, calendar: calendar) {
        case let .success(date): return .reminder(at: date, text: task)
        case let .failure(reason): return .unreadable(reason.message)
        }
    }

    /// « lundi 21 décembre à 09:00 », pour dire ce qui a été programmé.
    static func describe(_ date: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEEE d MMMM 'à' HH:mm"
        return formatter.string(from: date)
    }

    // MARK: - Motifs (les mêmes côté Android)

    private enum Pattern {
        static let before = #"(?<![\p{L}\d])"#
        static let after = #"(?![\p{L}])"#

        static let countdown = before + #"(?:dans|pendant)\s+(?:\d+|une?|deux|trois|quatre|cinq|dix|quinze|vingt|trente)\s*(?:minutes?|min|mn|heures?|h|secondes?|sec|s)"# + after
        /// Verbe et déterminant qui vont avec le mot (« mets une alarme »,
        /// « règle le réveil », « programme-moi un rappel ») : retirés avec
        /// lui, ce n'est pas la tâche.
        static let lead = #"(?:(?:mets|met|mettre|ajoute|ajouter|cr[ée]e|cr[ée]er|programme|programmer|r[èe]gle|r[ée]gler|lance|lancer|active|activer)(?:[- ]?moi)?\s+)?(?:(?:un|une|le|la|mon|ma)\s+|l')?"#
        /// Ce qui annonce un rappel (retiré du texte de la tâche). Les liaisons
        /// qui suivent (« de », « d' », « que ») partent au nettoyage du texte.
        static let reminderMarker = before + "(?:" + lead + "rappels?"
            + #"|rappelle[- ]?(?:moi|nous)|fais[- ]moi\s+penser\s+(?:à|a)|n'oublie\s+pas|remind\s+me"#
            + ")" + after
        /// Ce qui annonce une alarme : avec un jour, un rappel daté ; sans
        /// jour, une alarme ordinaire (pas un rappel).
        static let alarmMarker = before + "(?:" + lead + #"(?:alarmes?|alarm|r[ée]veils?)|r[ée]veille[- ]?moi"# + ")" + after
        /// Ce qui revient : « tous les lundis », « chaque lundi », « toutes
        /// les 2 heures », « tous les deux jours », « chaque 24 décembre »,
        /// « les lundis », « rappel quotidien », « every day ».
        static let repeating = before + "(?:"
            + #"(?:tous\s+les|toutes\s+les|chaque)\s+(?:(?:\d+|deux|trois|quatre|cinq|six|sept|huit|neuf|dix|quinze)\s+)?(?:jours?|nuits?|semaines?|mois|matins?|matin[ée]es?|soirs?|soir[ée]es?|lundis?|mardis?|mercredis?|jeudis?|vendredis?|samedis?|dimanches?|week[- ]?ends?|ans?|ann[ée]es?|heures?|minutes?)"#
            + #"|(?:tous\s+les|chaque)\s+\d{1,2}(?:er)?(?:\s+(?:du\s+mois|"# + monthNames + #")|/\d{1,2})"#
            + #"|les\s+(?:lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche)s"#
            + #"|(?:rappels?|alarmes?|r[ée]veils?)\s+(?:quotidien(?:ne)?s?|journali(?:er|[eè]re)s?|hebdomadaires?|hebdo|mensuel(?:le)?s?|annuel(?:le)?s?)"#
            + #"|every\s+(?:(?:\d+|other)\s+)?(?:days?|nights?|weeks?|months?|years?|mornings?|evenings?|hours?|minutes?|mondays?|tuesdays?|wednesdays?|thursdays?|fridays?|saturdays?|sundays?)"#
            + ")" + after
        /// « every day at 7 » : une heure sans « h » après « à », « at », « vers »
        /// (pas « à 5 minutes »). Elle dit seulement qu'il y a une échéance.
        static let bareHour = before + #"(?:à|a|at|vers)\s+\d{1,2}(?![\d:/])(?!\s*(?:heures?|hours?|hrs?|h|minutes?|mins?|mn|m|secondes?|seconds?|secs?|s|jours?|days?)(?![\p{L}]))"#
        /// Le nom que complète une répétition : « le planning de » (chaque semaine).
        static let nounComplement = #"([\p{L}]+(?:-[\p{L}]+)*)\s+(?:(?:de|du|des)\s+|d')$"#
        /// Les mots du temps : « la fin de chaque mois », « le matin de chaque
        /// lundi » disent quand, pas quoi.
        static let timeWord = #"^(?:matin(?:[ée]e)?s?|soir(?:[ée]e)?s?|midi|minuit|nuits?|jours?|journ[ée]es?|semaines?|mois|ans?|ann[ée]es?|heures?|minutes?|d[ée]but|fin|milieu|lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche|week[- ]?ends?|apr[eè]s[- ]midi)$"#
        static let unknownDay = before + #"(?:(?:la\s+)?semaine\s+prochaine|(?:le\s+)?mois\s+prochain|(?:ce\s+)?week[- ]?end|l'ann[ée]e\s+prochaine|(?:en\s+)?fin\s+de\s+(?:semaine|mois))"# + after

        /// « soir », « matin », « après-midi » dits avec un jour (« demain soir »,
        /// « le 24 au soir ») ou une heure (« 8h du soir », « 3h de l'après-midi »).
        static let partOfDay = #"(?:(?:du|le|au|en)\s+|de\s+l'|dans\s+la\s+|dans\s+l')?(?:matin(?:[ée]e)?|soir(?:[ée]e)?|apr[eè]s[- ]midi)(?![\p{L}])"#
        static let daySuffix = #"(?:\s+"# + partOfDay + ")?"

        static let monthNames = #"janvier|janv|f[ée]vrier|f[ée]vr|f[ée]v|mars|avril|avr|mai|juin|juillet|juil|ao[uû]t|septembre|sept|octobre|oct|novembre|nov|d[ée]cembre|d[ée]c"#
        static let namedDate = before + #"(?:le\s+)?(\d{1,2})(?:er)?\s+("# + monthNames + #")\.?(?:\s+(\d{4}))?"# + #"(?![\p{L}\d])"# + daySuffix
        static let numericDate = before + #"(?:le\s+)?(\d{1,2})/(\d{1,2})(?:/(\d{4}|\d{2}))?(?!\d)"# + daySuffix
        static let afterTomorrow = before + #"apr[eè]s[- ]demain"# + after + daySuffix
        static let tomorrow = before + "demain" + after + daySuffix
        static let today = before + #"(?:aujourd'hui|aujourd hui|ce\s+soir|ce\s+matin|cet\s+apr[eè]s[- ]midi|cette\s+nuit)"# + after
        static let inDays = before + #"dans\s+(\d+|une?|deux|trois|quatre|cinq|six|sept|huit|neuf|dix)\s+jours?"# + after + daySuffix
        static let weekday = before + #"(?:(?:ce|le)\s+)?(lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche)(\s+prochain)?"# + after + daySuffix
        static let dayOfMonth = before + #"le\s+(\d{1,2})(?:er)?(?!\d)(?!\s*(?:h(?![\p{L}])|heures?(?![\p{L}])|:|/))"# + daySuffix

        /// Les minutes (et l'espace qui les précède) sont prises ensemble :
        /// sinon « 7h du soir » perdait son « du soir ».
        static let clock = #"(?<![\p{L}\d/])(?:(?:à|a|vers|pour|de)\s+)?(\d{1,2})\s*(?:heures?(?![\p{L}])|h(?![\p{L}])|:(?=\d))(?:\s*(\d{1,2}))?(?!\d)(?:\s+"# + partOfDay + #"|\s*pm(?![\p{L}]))?"#
        static let noonMidnight = before + #"(?:(?:à|a|vers|pour)\s+)?(midi|minuit)"# + after
        /// Cherché seulement dans le jour et l'heure reconnus, jamais dans toute la phrase.
        static let evening = before + #"(?:soir(?:[ée]e)?|apr[eè]s[- ]midi|pm)"# + after

        /// Formules de demande autour de la tâche : « peux-tu (me) … », « … stp ».
        static let opener = #"(?i)^(?:peux[- ]tu|pourrais[- ]tu|pouvez[- ]vous|pourriez[- ]vous|tu\s+peux|vous\s+pouvez|je\s+veux|je\s+voudrais|j'aimerais|stp|svp|s'il\s+(?:te|vous)\s+pla[iî]t)(?:\s+(?:me|m'|nous))?(?![\p{L}])\s*"#
        static let politeness = #"(?i)\s+(?:stp|svp|s'il\s+(?:te|vous)\s+pla[iî]t)$"#
    }

    // MARK: - Répétition

    /// La première répétition qui porte sur l'échéance. Une répétition qui
    /// appartient à la tâche est laissée : après les deux-points qui suivent
    /// toute l'échéance (« rappel demain à 9h : planning de chaque semaine »),
    /// si la tâche n'est pas faite que d'elle ; ou complément d'un nom qui
    /// n'est pas un mot du temps (« le planning de chaque semaine »).
    private static func scheduleRepetition(in text: String, schedule: [NSRange]) -> NSRange? {
        all(Pattern.repeating, in: text).map(\.range).first { !belongsToTask($0, in: text, schedule: schedule) }
    }

    private static func belongsToTask(_ repetition: NSRange, in text: String, schedule: [NSRange]) -> Bool {
        // Une répétition qui contient un mot de l'échéance (« la réunion de
        // chaque lundi à 9h » : « lundi » est le jour lu) porte sur l'échéance.
        if schedule.contains(where: { NSIntersectionRange($0, repetition).length > 0 }) { return false }
        let ns = text as NSString
        let scheduleEnd = schedule.map(NSMaxRange).max() ?? 0
        if repetition.location > scheduleEnd {
            let colon = ns.range(of: ":", range: NSRange(location: scheduleEnd, length: repetition.location - scheduleEnd))
            if colon.location != NSNotFound {
                let rest = ns.substring(with: NSRange(location: NSMaxRange(colon), length: repetition.location - NSMaxRange(colon)))
                    + " " + ns.substring(from: NSMaxRange(repetition))
                if rest.contains(where: \.isLetter) { return true }
            }
        }
        let before = ns.substring(to: repetition.location)
        guard let complement = first(Pattern.nounComplement, in: before) else { return false }
        let noun = complement.range(at: 1)
        if schedule.contains(where: { NSIntersectionRange($0, noun).length > 0 }) { return false }
        return first(Pattern.timeWord, in: (before as NSString).substring(with: noun)) == nil
    }

    // MARK: - Jour

    private enum DayKind {
        case relative(days: Int, explicitToday: Bool)
        case weekday(iso: Int, next: Bool)
        case date(day: Int, month: Int, year: Int?)
        case dayOfMonth(Int)
    }

    private struct DayMatch {
        let kind: DayKind
        let range: NSRange
        /// « ce soir », « demain soir », « lundi après-midi ».
        let evening: Bool
    }

    /// Le jour de la demande. Quand la phrase en nomme plusieurs, celui qui
    /// est le plus près de l'heure : dans « rappel lundi à 9h : acheter le
    /// cadeau pour demain », « demain » fait partie de la tâche.
    private static func dayExpression(in text: String, near clock: NSRange?) -> DayMatch? {
        var candidates: [DayMatch] = [] // dans l'ordre de priorité des motifs
        func add(_ kind: DayKind, _ match: NSTextCheckingResult) {
            let evening = first(Pattern.evening, in: substring(text, match.range)) != nil
            candidates.append(DayMatch(kind: kind, range: match.range, evening: evening))
        }
        for match in all(Pattern.namedDate, in: text) {
            if let day = Int(group(text, match, 1)), let month = monthNumber(group(text, match, 2)) {
                add(.date(day: day, month: month, year: Int(group(text, match, 3))), match)
            }
        }
        for match in all(Pattern.numericDate, in: text) {
            if let day = Int(group(text, match, 1)), let month = Int(group(text, match, 2)) {
                var year = Int(group(text, match, 3))
                if let short = year, short < 100 { year = 2000 + short }
                add(.date(day: day, month: month, year: year), match)
            }
        }
        for match in all(Pattern.afterTomorrow, in: text) { add(.relative(days: 2, explicitToday: false), match) }
        for match in all(Pattern.tomorrow, in: text) { add(.relative(days: 1, explicitToday: false), match) }
        for match in all(Pattern.today, in: text) { add(.relative(days: 0, explicitToday: true), match) }
        for match in all(Pattern.inDays, in: text) {
            if let days = number(group(text, match, 1)) { add(.relative(days: days, explicitToday: days == 0), match) }
        }
        for match in all(Pattern.weekday, in: text) {
            if let iso = weekdayNumber(group(text, match, 1)) { add(.weekday(iso: iso, next: !group(text, match, 2).isEmpty), match) }
        }
        for match in all(Pattern.dayOfMonth, in: text) {
            if let day = Int(group(text, match, 1)) { add(.dayOfMonth(day), match) }
        }
        // « demain » dans « après-demain », « le 24 » dans « le 24 décembre » :
        // une partie d'une autre expression n'en est pas une.
        let distinct = candidates.enumerated().filter { index, candidate in
            !candidates.enumerated().contains { other, wider in
                other != index && wider.range.location <= candidate.range.location
                    && NSMaxRange(candidate.range) <= NSMaxRange(wider.range)
                    && (wider.range.length > candidate.range.length || other < index)
            }
        }.map(\.element)
        guard let clock else { return distinct.first }
        return distinct.enumerated().min { lhs, rhs in
            let (left, right) = (distance(lhs.element.range, clock), distance(rhs.element.range, clock))
            return left != right ? left < right : lhs.offset < rhs.offset
        }?.element
    }

    /// Caractères entre deux plages (0 si elles se touchent ou se chevauchent).
    private static func distance(_ a: NSRange, _ b: NSRange) -> Int {
        if NSMaxRange(a) <= b.location { return b.location - NSMaxRange(a) }
        if NSMaxRange(b) <= a.location { return a.location - NSMaxRange(b) }
        return 0
    }

    private struct Unresolved: Error {
        let message: String
    }

    private static func resolve(_ kind: DayKind, time: ClockTime, endOfEvening: Bool = false,
                                now: Date, calendar: Calendar) -> Result<Date, Unresolved> {
        let today = calendar.dateComponents([.year, .month, .day], from: now)
        func at(_ year: Int, _ month: Int, _ day: Int) -> Date? {
            guard (1...12).contains(month), day >= 1, let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
                  let days = calendar.range(of: .day, in: .month, for: first), days.contains(day) else { return nil }
            guard endOfEvening else {
                return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: time.hour, minute: time.minute))
            }
            // Le soir de ce jour-là finit au minuit du lendemain.
            guard let start = calendar.date(from: DateComponents(year: year, month: month, day: day)),
                  let next = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }
            return calendar.date(from: calendar.dateComponents([.year, .month, .day], from: next))
        }
        func shifted(_ days: Int) -> Date? {
            guard let start = calendar.date(from: today), let target = calendar.date(byAdding: .day, value: days, to: start) else { return nil }
            let parts = calendar.dateComponents([.year, .month, .day], from: target)
            return at(parts.year!, parts.month!, parts.day!)
        }

        switch kind {
        case let .relative(days, explicitToday):
            guard let date = shifted(days) else { return .failure(Unresolved(message: "Date du rappel non reconnue.")) }
            guard date > now else {
                return .failure(Unresolved(message: explicitToday
                    ? "Cette heure est déjà passée aujourd'hui : rien n'est programmé."
                    : "Cette date est déjà passée : rien n'est programmé."))
            }
            return .success(date)
        case let .weekday(iso, next):
            let todayISO = (calendar.component(.weekday, from: now) + 5) % 7 + 1
            var delta = (iso - todayISO + 7) % 7
            if delta == 0, next || (shifted(0).map { $0 <= now } ?? true) { delta = 7 }
            guard let date = shifted(delta) else { return .failure(Unresolved(message: "Date du rappel non reconnue.")) }
            return .success(date)
        case let .date(day, month, year):
            if let year {
                guard let date = at(year, month, day) else { return .failure(Unresolved(message: "Cette date n'existe pas : rien n'est programmé.")) }
                guard date > now else { return .failure(Unresolved(message: "Cette date est déjà passée : rien n'est programmé.")) }
                return .success(date)
            }
            // Sans année : la prochaine fois que cette date revient.
            for offset in 0...4 {
                if let date = at(today.year! + offset, month, day), date > now { return .success(date) }
            }
            return .failure(Unresolved(message: "Cette date n'existe pas : rien n'est programmé."))
        case let .dayOfMonth(day):
            guard (1...31).contains(day) else { return .failure(Unresolved(message: "Cette date n'existe pas : rien n'est programmé.")) }
            for offset in 0...12 {
                let month = (today.month! - 1 + offset) % 12 + 1
                let year = today.year! + (today.month! - 1 + offset) / 12
                if let date = at(year, month, day), date > now { return .success(date) }
            }
            return .failure(Unresolved(message: "Cette date n'existe pas : rien n'est programmé."))
        }
    }

    private static func nextOccurrence(of time: ClockTime, now: Date, calendar: Calendar) -> Date? {
        guard let start = calendar.date(from: calendar.dateComponents([.year, .month, .day], from: now)) else { return nil }
        for days in 0...1 {
            guard let day = calendar.date(byAdding: .day, value: days, to: start) else { continue }
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            if let date = calendar.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day,
                                                             hour: time.hour, minute: time.minute)),
               date > now {
                return date
            }
        }
        return nil
    }

    // MARK: - Heure

    private struct ClockTime {
        let hour: Int
        let minute: Int
        let range: NSRange
        /// « 8h du soir », « 3h de l'après-midi », « 8:30 pm ».
        var evening = false
        /// Midi, minuit : jamais décalés.
        var fixed = false

        /// L'heure du soir (8h → 20h) quand le soir est dit avec l'heure ou avec le jour.
        func resolved(dayIsEvening: Bool) -> ClockTime {
            guard !fixed, evening || dayIsEvening, hour < 12 else { return self }
            return ClockTime(hour: hour + 12, minute: minute, range: range, evening: evening, fixed: fixed)
        }
    }

    private static func clockTime(in text: String) -> ClockTime? {
        if let match = first(Pattern.clock, in: text), let hour = Int(group(text, match, 1)) {
            let minute = Int(group(text, match, 2)) ?? 0
            guard hour < 24, minute < 60 else { return nil }
            return ClockTime(hour: hour, minute: minute, range: match.range,
                             evening: first(Pattern.evening, in: substring(text, match.range)) != nil)
        }
        if let match = first(Pattern.noonMidnight, in: text) {
            let isNoon = group(text, match, 1).lowercased() == "midi"
            return ClockTime(hour: isNoon ? 12 : 0, minute: 0, range: match.range, fixed: true)
        }
        return nil
    }

    // MARK: - Texte de la tâche

    private static func taskText(_ text: String, removing ranges: [NSRange]) -> String {
        // Plages fusionnées quand elles se chevauchent, retirées de la fin vers le début.
        var merged: [NSRange] = []
        for range in ranges.filter({ $0.location != NSNotFound }).sorted(by: { $0.location < $1.location }) {
            if let last = merged.last, range.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else {
                merged.append(range)
            }
        }
        let mutable = NSMutableString(string: text)
        for range in merged.reversed() {
            mutable.replaceCharacters(in: range, with: " ")
        }
        var task = (mutable as String).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let edges = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":;,.!?-–—"))
        var previous = ""
        while previous != task {
            previous = task
            task = task.trimmingCharacters(in: edges)
            task = task.replacingOccurrences(of: #"(?i)^(?:(?:de|que|pour|à|a)(?![\p{L}])|d'|qu')\s*"#, with: "", options: .regularExpression)
            task = task.replacingOccurrences(of: #"(?i)\s+(?:à|a|de|pour|le|la|vers)$"#, with: "", options: .regularExpression)
            task = task.replacingOccurrences(of: Pattern.opener, with: "", options: .regularExpression)
            task = task.replacingOccurrences(of: Pattern.politeness, with: "", options: .regularExpression)
        }
        guard let first = task.first else { return "" }
        return first.uppercased() + task.dropFirst()
    }

    // MARK: - Outils

    private static func monthNumber(_ raw: String) -> Int? {
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR")).lowercased()
        let prefixes = ["jan", "fev", "mar", "avr", "mai", "juin", "juil", "aou", "sep", "oct", "nov", "dec"]
        return prefixes.firstIndex { folded.hasPrefix($0) }.map { $0 + 1 }
    }

    private static func weekdayNumber(_ raw: String) -> Int? {
        let names = ["lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche"]
        return names.firstIndex(of: raw.lowercased()).map { $0 + 1 }
    }

    private static func number(_ raw: String) -> Int? {
        if let value = Int(raw) { return value }
        let words = ["un": 1, "une": 1, "deux": 2, "trois": 3, "quatre": 4, "cinq": 5, "six": 6, "sept": 7, "huit": 8, "neuf": 9, "dix": 10]
        return words[raw.lowercased()]
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // Motifs fixes, vérifiés par les tests : une erreur ici est un bug de code.
        try! NSRegularExpression(pattern: "(?i)" + pattern)
    }

    private static func first(_ pattern: String, in text: String) -> NSTextCheckingResult? {
        regex(pattern).firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    private static func all(_ pattern: String, in text: String) -> [NSTextCheckingResult] {
        regex(pattern).matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    private static func group(_ text: String, _ match: NSTextCheckingResult, _ index: Int) -> String {
        guard index < match.numberOfRanges else { return "" }
        let range = match.range(at: index)
        guard range.location != NSNotFound else { return "" }
        return (text as NSString).substring(with: range)
    }

    private static func substring(_ text: String, _ range: NSRange) -> String {
        (text as NSString).substring(with: range)
    }
}
