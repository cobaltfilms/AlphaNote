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
/// « dans 20 minutes sortir le linge », « rappelle-moi dans 1h30 d'appeler
/// Marc » : un rappel à l'heure dite, avec les mots (lot B).
///
/// Quand l'heure manque ou n'est pas sûre (décision 8 du 21 décembre 2026),
/// l'app demande au lieu de deviner : « rappel demain : … », « … ce soir »,
/// « rappelle-moi d'appeler Marc » proposent quelques heures et « Autre
/// heure… » ; « lundi » dit un lundi propose aujourd'hui ou dans une semaine.
///
/// Mêmes règles qu'Android (domain/ReminderRequest.kt), mêmes cas :
/// docs/vectors/reminder-requests.json.
enum ReminderRequest: Equatable {
    /// Date et heure locales du rappel ; `text` : la tâche (vide si la demande n'en dit pas).
    /// `stamp` : la date telle qu'elle s'écrit quand l'heure dite est sautée
    /// au passage à l'heure d'été (« 02:30 » qui sonne à 03:30) ; nil sinon.
    case reminder(at: Date, text: String, stamp: String? = nil)
    /// Rappel répété (21 décembre 2026) : `at` est la première occurrence, l'ancre de la ligne.
    case repeating(at: Date, text: String, rule: ReminderRepeat, stamp: String? = nil)
    /// « réveille-moi tous les jours à 7h », « mets une alarme chaque lundi à 7h » :
    /// une vraie alarme répétée, dans une note minuteur. `clock` : secondes depuis
    /// minuit ; `days` : jours ISO (les sept pour « chaque jour »).
    case alarm(clock: Int, days: Set<Int>)
    /// L'heure manque ou n'est pas sûre : rien n'est écrit avant le choix.
    case ask(ReminderQuestion)
    /// Demande de rappel daté qu'on ne sait pas lire : rien n'est écrit, la raison est dite.
    case unreadable(String)

    /// Décision 8 : sonnerie, vibration et notification (la vibration est ignorée sur Mac).
    static let defaultKinds: Set<ReminderKind> = [.notification, .sonnerie, .vibration]

    /// Heures proposées quand la demande n'en dit pas, selon le moment du jour dit.
    static func defaultHours(_ part: PartOfDay?) -> [Int] {
        switch part {
        case .morning?: return [8, 9, 10]
        case .afternoon?: return [14, 15, 16]
        case .evening?: return [18, 19, 20]
        case .night?: return [21, 22, 23]
        case nil: return [9, 12, 18]
        }
    }

    enum PartOfDay: Equatable {
        case morning, afternoon, evening, night
    }

    /// Nil quand la demande n'est pas un rappel daté (minuteur, alarme sans
    /// jour, « dans 10 minutes »…). `requireMarker` : sans « rappel »
    /// ou « rappelle-moi » explicite, rien n'est reconnu (demande classée texte).
    static func parse(_ question: String, now: Date = Date(), calendar: Calendar = .current,
                      requireMarker: Bool = false) -> ReminderRequest? {
        // Calendrier grégorien, dans le fuseau de celui donné (bouddhiste, japonais…).
        let calendar = Reminders.gregorian(like: calendar)
        return withWallStamp(parseResolved(question, now: now, calendar: calendar, requireMarker: requireMarker),
                             question: question, calendar: calendar)
    }

    /// Une heure dite qui n'existe pas ce jour-là (02:30 la nuit du passage à
    /// l'heure d'été) sonne décalée, mais s'écrit telle que dite, comme sur
    /// Android (LocalDateTime) : un rappel répété garde son 02:30 les autres jours.
    private static func withWallStamp(_ result: ReminderRequest?, question: String, calendar: Calendar) -> ReminderRequest? {
        func stamp(for at: Date) -> String? {
            let day = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: at)
            let text = question.replacingOccurrences(of: "\u{00A0}", with: " ")
            for match in all(Pattern.clock, in: text) {
                guard let hour = Int(group(text, match, 1)), hour < 24 else { continue }
                let minute = Int(group(text, match, 2)) ?? 0
                for candidate in Set([hour, hour < 12 ? hour + 12 : hour]) where (candidate, minute) != (day.hour!, day.minute!) {
                    if calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day,
                                                          hour: candidate, minute: minute)) == at {
                        return String(format: "%04d-%02d-%02d %02d:%02d", day.year!, day.month!, day.day!, candidate, minute)
                    }
                }
            }
            return nil
        }
        switch result {
        case let .reminder(at, text, nil)?: return .reminder(at: at, text: text, stamp: stamp(for: at))
        case let .repeating(at, text, rule, nil)?: return .repeating(at: at, text: text, rule: rule, stamp: stamp(for: at))
        default: return result
        }
    }

    private static func parseResolved(_ question: String, now: Date, calendar: Calendar,
                                      requireMarker: Bool) -> ReminderRequest? {
        var text = question.replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
        // « jusqu'au 31 décembre » : la fin d'une répétition, lue à part et
        // effacée (sinon « 31 décembre » serait pris pour le jour du rappel).
        var until: (match: NSTextCheckingResult, kind: DayKind)?
        if first(Pattern.repeating, in: text) != nil, let match = first(Pattern.until, in: text) {
            let named = monthNumber(group(text, match, 2))
            let day = Int(group(text, match, 1)) ?? Int(group(text, match, 4)) ?? 0
            let month = named ?? Int(group(text, match, 5)) ?? 0
            var year = Int(group(text, match, 3)) ?? Int(group(text, match, 6))
            if let short = year, short < 100 { year = 2000 + short }
            until = (match, .date(day: day, month: month, year: year))
            text = (text as NSString).replacingCharacters(in: match.range, with: String(repeating: " ", count: match.range.length))
        }
        let reminderMarkers = all(Pattern.reminderMarker, in: text)
        // Le premier mot d'appel dit ce qu'est la demande ; un autre plus loin
        // fait partie de la tâche (« rappel samedi à 10h : acheter un réveil »).
        let marker = (reminderMarkers + all(Pattern.alarmMarker, in: text)).min { $0.range.location < $1.range.location }
        let asksReminder = marker.map { marker in reminderMarkers.contains { $0.range == marker.range } } ?? false
        // « dans 20 minutes sortir le linge », « rappelle-moi dans 1h30 d'appeler Marc ».
        if let inDuration = durationReminder(text, marker: marker, asksReminder: asksReminder, until: until?.kind,
                                             now: now, calendar: calendar) {
            return inDuration
        }
        // « dans 10 minutes », « pendant 2 h » : une durée, donc un minuteur.
        if first(Pattern.countdown, in: text) != nil { return nil }
        if requireMarker, marker == nil { return nil }
        let clock = clockTime(in: text)
        let day = dayExpression(in: text, near: clock?.range)
        // « soir » ne compte que dit avec l'heure (« 8h du soir ») ou le jour
        // (« demain soir », « ce soir ») : pas quand il est dans la tâche.
        let time = clock?.resolved(dayIsEvening: day?.evening == true)

        // Un rappel qui revient (« tous les jours », « chaque lundi », « every
        // day at 7 ») : un rappel répété (21 décembre 2026), ou une alarme
        // répétée. Seuls les mots de l'échéance comptent : une répétition qui
        // appartient à la tâche reste du texte.
        let bareHour = first(Pattern.bareHour, in: text)
        if marker != nil || time != nil || day != nil || bareHour != nil,
           let repeating = scheduleRepetition(in: text, schedule: [marker?.range, day?.range, time?.range, bareHour?.range].compactMap { $0 }) {
            return repeatingRequest(text, repetition: repeating, marker: marker, asksReminder: asksReminder, clock: clock,
                                    day: day, bareHour: bareHour, until: until?.kind, now: now, calendar: calendar)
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
            // (« rappel », « rappelle-moi ») avec une tâche (« rappelle-moi
            // d'arroser à 18h »). Sans heure non plus, l'app demande
            // (« rappelle-moi d'appeler Marc »). Une alarme sans jour reste
            // une alarme ordinaire, armée comme avant (« mets une alarme à
            // 7h », « réveille-moi à 7h pour le train »).
            guard asksReminder, !task.isEmpty else { return nil }
            guard let time else {
                let options = defaultHours(nil).compactMap {
                    nextOccurrence(of: ClockTime(hour: $0, minute: 0, range: NSRange(location: 0, length: 0)), now: now, calendar: calendar)
                }.sorted()
                return options.isEmpty ? .unreadable("Heure du rappel non reconnue.")
                    : .ask(ReminderQuestion(text: task, kind: .time, options: options, other: options[0]))
            }
            return nextOccurrence(of: time, now: now, calendar: calendar).map { .reminder(at: $0, text: task) }
                ?? .unreadable("Heure du rappel non reconnue.")
        }
        guard let time else {
            // Décision 8 : un jour sans heure, « demain matin », « ce soir » : l'app demande.
            return askTime(day: day, text: text, task: task, now: now, calendar: calendar)
        }
        // « ce soir à minuit », « demain soir à minuit » : le minuit qui
        // termine cette soirée, donc au début du jour suivant.
        let endOfEvening = day.evening && time.fixed && time.hour == 0
        // « lundi » dit un lundi, l'heure pas encore passée : aujourd'hui ou
        // dans une semaine ? L'app demande (décision 8).
        if case let .weekday(iso, next, this) = day.kind, !next, !this, iso == isoWeekday(now, calendar),
           case let .success(today) = resolve(.relative(days: 0, explicitToday: false), time: time, endOfEvening: endOfEvening,
                                               now: now, calendar: calendar),
           case let .success(nextWeek) = resolve(.relative(days: 7, explicitToday: false), time: time, endOfEvening: endOfEvening,
                                                  now: now, calendar: calendar) {
            // Le jour dit, pas l'heure qui sonne : « lundi soir à minuit » sonne mardi à 00:00.
            let said = calendar.startOfDay(for: now)
            let saidNextWeek = calendar.date(byAdding: .day, value: 7, to: said) ?? said
            return .ask(ReminderQuestion(text: task, kind: .day, options: [today, nextWeek], other: nil, days: [said, saidNextWeek]))
        }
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

    // MARK: - Demander l'heure (décision 8)

    /// Le jour est dit, pas l'heure : les heures du moment dit (« matin »,
    /// « soir ») ou 9 h, 12 h, 18 h, encore à venir ; « lundi » dit un lundi :
    /// celles d'aujourd'hui puis celles de lundi prochain.
    private static func askTime(day: DayMatch, text: String, task: String, now: Date, calendar: Calendar) -> ReminderRequest {
        let hours = defaultHours(partOfDay(substring(text, day.range)))
        let endOfDay = ClockTime(hour: 23, minute: 59, range: NSRange(location: 0, length: 0))
        let start: Date
        switch resolve(day.kind, time: endOfDay, now: now, calendar: calendar) {
        case let .success(date): start = calendar.startOfDay(for: date)
        case let .failure(reason): return .unreadable(reason.message)
        }
        var days = [start]
        if case let .weekday(_, next, this) = day.kind, !next, !this, calendar.isDate(start, inSameDayAs: now),
           let nextWeek = calendar.date(byAdding: .day, value: 7, to: start) {
            days.append(nextWeek)
        }
        var options: [Date] = []
        for day in days {
            for hour in hours {
                if let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day), date > now { options.append(date) }
            }
        }
        // Toutes passées : les prochaines heures pleines du moment dit (avant
        // midi pour « matin », 18 h pour « après-midi », minuit sinon). « ce
        // matin » à 11 h, « ce soir » à 23 h 30 : rien à proposer, c'est dit.
        if options.isEmpty {
            let part = partOfDay(substring(text, day.range))
            let end = part == .morning ? 12 : part == .afternoon ? 18 : 24
            var hour = calendar.component(.hour, from: now) + 1
            while options.count < 3, hour < end {
                if let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: start), date > now { options.append(date) }
                hour += 1
            }
        }
        guard let first = options.first else {
            return .unreadable("Ce moment est déjà passé aujourd'hui : indique une heure, rien n'est programmé.")
        }
        return .ask(ReminderQuestion(text: task, kind: .time, options: options, other: first))
    }

    private static func partOfDay(_ words: String) -> PartOfDay? {
        if first(#"matin"#, in: words) != nil { return .morning }
        if first(#"apr[eè]s[- ]midi"#, in: words) != nil { return .afternoon }
        if first(#"soir"#, in: words) != nil { return .evening }
        if first(#"nuit"#, in: words) != nil { return .night }
        return nil
    }

    private static func isoWeekday(_ date: Date, _ calendar: Calendar) -> Int {
        (calendar.component(.weekday, from: date) + 5) % 7 + 1
    }

    // MARK: - « dans 20 minutes … »

    /// Un rappel à maintenant + la durée, avec les mots : la durée en tête de
    /// phrase (« dans 20 minutes sortir le linge ») ou après « rappelle-moi ».
    /// Nil sinon (« dans 10 minutes » seul, « minuteur dans 10 minutes »,
    /// « réveille-moi dans 20 minutes » restent des minuteurs). Arrondi à la
    /// minute suivante : la ligne de rappel n'a pas de secondes, et un rappel
    /// ne sonne jamais avant l'heure dite.
    private static func durationReminder(_ text: String, marker: NSTextCheckingResult?, asksReminder: Bool,
                                         until: DayKind? = nil, now: Date, calendar: Calendar) -> ReminderRequest? {
        guard let match = first(Pattern.inDuration, in: text), let seconds = durationSeconds(text, match) else { return nil }
        let leading = (text as NSString).substring(to: match.range.location).trimmingCharacters(in: .whitespaces).isEmpty
        guard asksReminder || (leading && marker == nil) else { return nil }
        // Une heure ou un jour en plus (« dans 2 heures demain ») : pas cette forme.
        let rest = NSMutableString(string: text)
        rest.replaceCharacters(in: match.range, with: String(repeating: " ", count: match.range.length))
        if clockTime(in: rest as String) != nil || dayExpression(in: rest as String, near: nil) != nil { return nil }
        var removed = [marker?.range, match.range].compactMap { $0 }
        let repetition = scheduleRepetition(in: text, schedule: removed)
        var rule: RepeatMatch?
        if let repetition {
            switch interpretRepetition(text, repetition) {
            case let .success(found): rule = found; removed.append(found.range)
            case let .failure(reason): return .unreadable(reason.message)
            }
        }
        let task = taskText(text, removing: removed)
        guard !task.isEmpty, !KeywordIntentRouter.hasTimerMarker(task) else { return nil }
        guard seconds <= maxDurationSeconds else {
            return .unreadable("Un rappel à plus de 366 jours n'est pas pris en charge : rien n'est programmé.")
        }
        // Temps écoulé vrai (la nuit du changement d'heure compte ses vraies
        // heures), arrondi à la minute suivante.
        let target = now.addingTimeInterval(TimeInterval(seconds))
        let at = Date(timeIntervalSince1970: (target.timeIntervalSince1970 / 60).rounded(.up) * 60)
        guard let rule else { return .reminder(at: at, text: task) }
        return finishRepeat(rule.rule, at: at, text: task, until: until, now: now, calendar: calendar)
    }

    /// « dans 9000 heures » : au-delà de 366 jours, refusé.
    static let maxDurationSeconds = 366 * 24 * 3600

    private static func durationSeconds(_ text: String, _ match: NSTextCheckingResult) -> Int? {
        if !group(text, match, 5).isEmpty { return 30 * 60 }
        if !group(text, match, 6).isEmpty { return 15 * 60 }
        if let hours = number(group(text, match, 1)) {
            let extra = Int(group(text, match, 2)) ?? (group(text, match, 3).isEmpty ? 0 : 30)
            guard hours > 0 || extra > 0, extra < 60 else { return nil }
            return hours * 3600 + extra * 60
        }
        guard let minutes = number(group(text, match, 4)), minutes > 0 else { return nil }
        return minutes * 60
    }

    // MARK: - Motifs (les mêmes côté Android)

    private enum Pattern {
        static let before = #"(?<![\p{L}\d])"#
        static let after = #"(?![\p{L}])"#

        static let durationNumber = #"(\d+|une?|deux|trois|quatre|cinq|six|sept|huit|neuf|dix|onze|douze|quinze|vingt|trente|quarante-cinq|quarante|cinquante)"#
        /// « dans 20 minutes », « dans 1h30 », « dans 2 heures et demie »,
        /// « dans une demi-heure », « dans un quart d'heure », « in 20 minutes ».
        static let inDuration = before + #"(?:dans|in)\s+(?:"# + durationNumber
            + #"\s*(?:heures?|h)(?:\s*(?:et\s+)?(\d{1,2})(?:\s*(?:minutes?|min|mn))?|\s+et\s+(demie))?|"#
            + durationNumber + #"\s*(?:minutes?|min|mn)|(une\s+demi[- ]heure)|(un\s+quart\s+d'heure))"# + after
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
        /// « jusqu'au 31 décembre », « jusqu'au 31/12/2027 » : la fin d'une répétition.
        static let until = before + #"jusqu'(?:au|à|a)\s+(?:le\s+)?(?:(\d{1,2})(?:er)?\s+("# + monthNames + #")\.?(?:\s+(\d{4}))?|(\d{1,2})/(\d{1,2})(?:/(\d{4}|\d{2}))?)(?![\p{L}\d])"#
        static let bareHour = before + #"(?:à|a|at|vers)\s+\d{1,2}(?![\d:/])(?!\s*(?:heures?|hours?|hrs?|h|minutes?|mins?|mn|m|secondes?|seconds?|secs?|s|jours?|days?)(?![\p{L}]))"#
        /// Le nom que complète une répétition : « le planning de » (chaque semaine).
        static let nounComplement = #"([\p{L}]+(?:-[\p{L}]+)*)\s+(?:(?:de|du|des)\s+|d')$"#
        /// Les mots du temps : « la fin de chaque mois », « le matin de chaque
        /// lundi » disent quand, pas quoi.
        static let timeWord = #"^(?:matin(?:[ée]e)?s?|soir(?:[ée]e)?s?|midi|minuit|nuits?|jours?|journ[ée]es?|semaines?|mois|ans?|ann[ée]es?|heures?|minutes?|d[ée]but|fin|milieu|lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche|week[- ]?ends?|apr[eè]s[- ]midi)$"#
        static let unknownDay = before + #"(?:(?:la\s+)?semaine\s+prochaine|(?:le\s+)?mois\s+prochain|(?:ce\s+)?week[- ]?end|l'ann[ée]e\s+prochaine|(?:en\s+)?fin\s+de\s+(?:semaine|mois))"# + after

        /// « soir », « matin », « après-midi » dits avec un jour (« demain soir »,
        /// « le 24 au soir ») ou une heure (« 8h du soir », « 3h de l'après-midi »).
        static let partOfDay = #"(?:(?:du|le|au|en)\s+|de\s+l'|dans\s+la\s+|dans\s+l')?(?:matin(?:[ée]e)?|soir(?:[ée]e)?|apr[eè]s[- ]midi|nuit)(?![\p{L}])"#
        static let daySuffix = #"(?:\s+"# + partOfDay + ")?"

        static let monthNames = #"janvier|janv|f[ée]vrier|f[ée]vr|f[ée]v|mars|avril|avr|mai|juin|juillet|juil|ao[uû]t|septembre|sept|octobre|oct|novembre|nov|d[ée]cembre|d[ée]c"#
        static let namedDate = before + #"(?:le\s+)?(\d{1,2})(?:er)?\s+("# + monthNames + #")\.?(?:\s+(\d{4}))?"# + #"(?![\p{L}\d])"# + daySuffix
        static let numericDate = before + #"(?:le\s+)?(\d{1,2})/(\d{1,2})(?:/(\d{4}|\d{2}))?(?!\d)"# + daySuffix
        static let afterTomorrow = before + #"apr[eè]s[- ]demain"# + after + daySuffix
        static let tomorrow = before + "demain" + after + daySuffix
        static let today = before + #"(?:aujourd'hui|aujourd hui|ce\s+soir|ce\s+matin|cet\s+apr[eè]s[- ]midi|cette\s+nuit)"# + after
        static let inDays = before + #"dans\s+(\d+|une?|deux|trois|quatre|cinq|six|sept|huit|neuf|dix)\s+jours?"# + after + daySuffix
        static let weekday = before + #"(?:(ce|le)\s+)?(lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche)(\s+prochain)?"# + after + daySuffix
        static let dayOfMonth = before + #"le\s+(\d{1,2})(?:er)?(?!\d)(?!\s*(?:h(?![\p{L}])|heures?(?![\p{L}])|:|/))"# + daySuffix

        /// Les minutes (et l'espace qui les précède) sont prises ensemble :
        /// sinon « 7h du soir » perdait son « du soir ».
        static let clock = #"(?<![\p{L}\d/])(?:(?:à|a|vers|pour|de|at)\s+)?(\d{1,2})\s*(?:heures?(?![\p{L}])|h(?![\p{L}])|:(?=\d))(?:\s*(\d{1,2}))?(?!\d)(?:\s+"# + partOfDay + #"|\s*pm(?![\p{L}]))?"#
        /// Pas le « midi » d'« après-midi » ni d'« après midi ».
        static let noonMidnight = #"(?<![\p{L}\d-])(?<!apr[eè]s\s)(?:(?:à|a|vers|pour)\s+)?(midi|minuit)"# + after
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
        /// `this` : « ce lundi » (aujourd'hui si c'est lundi).
        case weekday(iso: Int, next: Bool, this: Bool)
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
            if let iso = weekdayNumber(group(text, match, 2)) {
                add(.weekday(iso: iso, next: !group(text, match, 3).isEmpty, this: group(text, match, 1).lowercased() == "ce"), match)
            }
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
        case let .weekday(iso, next, _):
            let todayISO = isoWeekday(now, calendar)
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
        let words = ["un": 1, "une": 1, "deux": 2, "trois": 3, "quatre": 4, "cinq": 5, "six": 6, "sept": 7, "huit": 8, "neuf": 9, "dix": 10,
                     "onze": 11, "douze": 12, "quinze": 15, "vingt": 20, "trente": 30, "quarante": 40, "quarante-cinq": 45, "cinquante": 50]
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

// MARK: - Rappels répétés (21 décembre 2026)

extension ReminderRequest {
    /// La répétition lue dans la demande, et ce qui l'entoure.
    private struct RepeatMatch {
        var rule: ReminderRepeat.Rule
        /// La répétition, étendue (« et jeudi », « le 1er de », « à la fin de ») : retirée de la tâche.
        var range: NSRange
        /// « tous les 15 du mois », « le 1er de chaque mois » (quand le jour n'est pas lu à part).
        var monthDay: Int?
        /// « à la fin de chaque mois ».
        var endOfMonth = false
        /// « chaque matin », « chaque soir ».
        var part: PartOfDay?
    }

    private static let weekdayWords = ["lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi", "dimanche"]
    private static let englishWeekdays = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]

    /// « chaque lundi et jeudi », « toutes les 2 heures », « le 1er de chaque mois »…
    private static func interpretRepetition(_ text: String, _ range: NSRange) -> Result<RepeatMatch, Unresolved> {
        let words = substring(text, range).lowercased()
        func has(_ pattern: String) -> NSTextCheckingResult? { first(pattern, in: words) }
        let count = has(#"(?:tous\s+les|toutes\s+les|chaque|every)\s+(\d+|deux|trois|quatre|cinq|six|sept|huit|neuf|dix|quinze)\s+"#)
            .flatMap { number(group(words, $0, 1)) } ?? (has(#"every\s+other"#) != nil ? 2 : nil)
        var match = RepeatMatch(rule: .days(1), range: range)
        let before = (text as NSString).substring(to: range.location)
        func extend(_ prefix: NSTextCheckingResult) {
            match.range = NSUnionRange(match.range, NSRange(location: prefix.range.location, length: range.location - prefix.range.location))
        }
        if has(#"(?:quotidien|journali)"#) != nil || has(#"(?:jours?|nuits?|days?|nights?)$"#) != nil {
            match.rule = .days(count ?? 1)
        } else if has(#"(?:matins?|matin[ée]es?|mornings?)$"#) != nil {
            match.part = .morning
        } else if has(#"(?:soirs?|soir[ée]es?|evenings?)$"#) != nil {
            match.part = .evening
        } else if has(#"hebdo"#) != nil || has(#"(?:semaines?|weeks?)$"#) != nil {
            match.rule = count.map { .days($0 * 7) } ?? .weekly([])
        } else if has(#"(?:mensuel|du\s+mois$|mois$|months?$)"#) != nil {
            if let count, count > 1, has(#"du\s+mois$"#) == nil {
                return .failure(Unresolved(message: "Un rappel tous les \(count) mois n'est pas pris en charge : chaque mois seulement."))
            }
            match.rule = .monthly
            if let day = has(#"(\d{1,2})(?:er)?\s+du\s+mois$"#) { match.monthDay = Int(group(words, day, 1)) }
            if let end = first(#"(?:(?:à|a)\s+la\s+)?fin\s+de\s+$"#, in: before) {
                match.endOfMonth = true
                extend(end)
            } else if let start = first(#"(?:au\s+)?d[ée]but\s+de\s+$"#, in: before) {
                match.monthDay = 1
                extend(start)
            } else if let day = first(#"(?:le\s+)?(\d{1,2})(?:er)?\s+de\s+$"#, in: before) {
                match.monthDay = Int(group(before, day, 1))
                extend(day)
            }
        } else if has(#"(?:\d{1,2}(?:er)?\s+(?:"# + Pattern.monthNames + #")|/\d{1,2})$"#) != nil {
            // « chaque 24 décembre », « tous les 15/01 » : le jour est lu à part.
            match.rule = .yearly
        } else if has(#"(?:annuel|(?<![\p{L}])ans?$|ann[ée]es?$|years?$)"#) != nil {
            if let count, count > 1 {
                return .failure(Unresolved(message: "Un rappel tous les \(count) ans n'est pas pris en charge : chaque année seulement."))
            }
            match.rule = .yearly
        } else if has(#"(?:heures?|hours?)$"#) != nil {
            match.rule = .hours(count ?? 1)
        } else if has(#"minutes?$"#) != nil {
            let minutes = count ?? 1
            guard minutes >= ReminderRepeat.minimumMinutes else {
                return .failure(Unresolved(message: "Un rappel répété toutes les \(minutes) minutes n'est pas pris en charge : "
                                           + "\(ReminderRepeat.minimumMinutes) minutes au moins."))
            }
            match.rule = .minutes(minutes)
        } else if has(#"week[- ]?ends?$"#) != nil {
            match.rule = .weekly([6, 7])
        } else {
            // Des jours de la semaine, et ceux qui suivent : « chaque lundi et jeudi ».
            let names = weekdayWords.joined(separator: "|")
            let ns = text as NSString
            let tail = NSRange(location: NSMaxRange(range), length: ns.length - NSMaxRange(range))
            if let more = regex(#"(?:\s*(?:,|et|and)\s*(?:le\s+|les\s+)?(?:"# + names + #")s?(?![\p{L}]))+"#)
                .firstMatch(in: text, options: .anchored, range: tail) {
                match.range = NSUnionRange(match.range, more.range)
            }
            let said = substring(text, match.range).lowercased()
            var days = Set<Int>()
            for (index, name) in weekdayWords.enumerated() where first(name, in: said) != nil { days.insert(index + 1) }
            for (index, name) in englishWeekdays.enumerated() where first(name, in: said) != nil { days.insert(index + 1) }
            guard !days.isEmpty else { return .failure(Unresolved(message: "Répétition non reconnue : rien n'est programmé.")) }
            match.rule = .weekly(days)
        }
        return .success(match)
    }

    /// Rappel ou alarme répétée : la première occurrence, la tâche, la question si l'heure manque.
    private static func repeatingRequest(_ text: String, repetition: NSRange, marker: NSTextCheckingResult?,
                                             asksReminder: Bool, clock: ClockTime?, day: DayMatch?,
                                             bareHour: NSTextCheckingResult?, until: DayKind?,
                                             now: Date, calendar: Calendar) -> ReminderRequest {
        var match: RepeatMatch
        switch interpretRepetition(text, repetition) {
        case let .success(found): match = found
        case let .failure(reason): return .unreadable(reason.message)
        }
        // « toutes les semaines le lundi » : chaque lundi.
        if case let .weekly(days) = match.rule, days.isEmpty, case let .weekday(iso, _, _)? = day?.kind { match.rule = .weekly([iso]) }
        // « toutes les 2 heures » n'est pas « 2h » : l'heure est cherchée hors de la répétition.
        var clock = clock
        if let found = clock, NSIntersectionRange(found.range, match.range).length > 0 {
            clock = clockTime(in: (text as NSString).replacingCharacters(in: match.range, with: String(repeating: " ", count: match.range.length)))
        }
        let time = clock?.resolved(dayIsEvening: day?.evening == true || match.part == .evening)
        let task = taskText(text, removing: [marker?.range, day?.range, time?.range, match.range].compactMap { $0 })
        guard let time else {
            var seconds: Int?
            if case let .hours(n) = match.rule { seconds = n * 3600 }
            if case let .minutes(n) = match.rule { seconds = n * 60 }
            if let seconds {
                let target = now.addingTimeInterval(TimeInterval(seconds))
                let at = Date(timeIntervalSince1970: (target.timeIntervalSince1970 / 60).rounded(.up) * 60)
                return finishRepeat(match.rule, at: at, text: task, until: until, now: now, calendar: calendar)
            }
            if bareHour != nil {
                return .unreadable("Heure non reconnue : écris-la avec « h » (« à 7h »), rien n'est programmé.")
            }
            return askRepeat(match, text: text, day: day, task: task, until: until, now: now, calendar: calendar)
        }
        let first: Date
        switch firstOccurrence(match, day: day, time: time, now: now, calendar: calendar) {
        case let .success(date): first = date
        case let .failure(reason): return .unreadable(reason.message)
        }
        // « réveille-moi tous les jours à 7h » : une alarme qui revient chaque
        // jour ou certains jours devient une vraie alarme répétée (décision de
        // Paul) ; une autre répétition (« le 1er de chaque mois ») reste un rappel.
        if marker != nil, !asksReminder, until == nil {
            switch match.rule {
            case .days(1): return .alarm(clock: time.hour * 3600 + time.minute * 60, days: Set(1...7))
            case let .weekly(days):
                return .alarm(clock: time.hour * 3600 + time.minute * 60, days: days.isEmpty ? [isoWeekday(first, calendar)] : days)
            default: break
            }
        }
        return finishRepeat(match.rule, at: first, text: task, until: until, now: now, calendar: calendar)
    }

    /// La date de fin lue et vérifiée : pas avant la première occurrence.
    private static func finishRepeat(_ rule: ReminderRepeat.Rule, at: Date, text: String, until: DayKind?,
                                         now: Date, calendar: Calendar) -> ReminderRequest {
        var repeating = ReminderRepeat(rule: rule)
        if let until {
            switch resolveUntil(until, from: at, now: now, calendar: calendar) {
            case let .success(parts): repeating.until = parts
            case let .failure(reason): return .unreadable(reason.message)
            }
        }
        return .repeating(at: at, text: text, rule: repeating)
    }

    /// « jusqu'au 31 décembre » : sans année, la prochaine fois que la date
    /// revient (aujourd'hui compris). Avant le premier rappel : refusé.
    private static func resolveUntil(_ kind: DayKind, from first: Date, now: Date, calendar: Calendar) -> Result<DateComponents, Unresolved> {
        guard case let .date(day, month, year) = kind else { return .failure(Unresolved(message: "Date de fin non reconnue.")) }
        let today = calendar.dateComponents([.year, .month, .day], from: now)
        func exists(_ y: Int) -> Bool {
            guard (1...12).contains(month), let start = calendar.date(from: DateComponents(year: y, month: month, day: 1)),
                  let days = calendar.range(of: .day, in: .month, for: start) else { return false }
            return days.contains(day)
        }
        var resolved: DateComponents?
        if let year {
            if exists(year) { resolved = DateComponents(year: year, month: month, day: day) }
        } else {
            for offset in 0...4 {
                let y = today.year! + offset
                if exists(y), (y, month, day) >= (today.year!, today.month!, today.day!) {
                    resolved = DateComponents(year: y, month: month, day: day)
                    break
                }
            }
        }
        guard let resolved else { return .failure(Unresolved(message: "Cette date de fin n'existe pas : rien n'est programmé.")) }
        let start = calendar.dateComponents([.year, .month, .day], from: first)
        guard (resolved.year!, resolved.month!, resolved.day!) >= (start.year!, start.month!, start.day!) else {
            return .failure(Unresolved(message: "La date de fin est avant le premier rappel : rien n'est programmé."))
        }
        return .success(resolved)
    }

    /// Le jour où la répétition peut tomber.
    private static func allows(_ match: RepeatMatch, _ date: Date, calendar: Calendar) -> Bool {
        switch match.rule {
        case let .weekly(days) where !days.isEmpty:
            return days.contains(isoWeekday(date, calendar))
        case .monthly:
            let dayOfMonth = calendar.component(.day, from: date)
            let length = calendar.range(of: .day, in: .month, for: date)?.count ?? 31
            if match.endOfMonth { return dayOfMonth == length }
            if let wanted = match.monthDay { return dayOfMonth == min(wanted, length) }
            return true
        default:
            return true
        }
    }

    /// La première occurrence à l'heure dite.
    private static func firstOccurrence(_ match: RepeatMatch, day: DayMatch?, time: ClockTime,
                                        now: Date, calendar: Calendar) -> Result<Date, Unresolved> {
        // Un jour dit (« demain », « le 1er », « le 24 décembre ») donne le premier
        // jour ; un jour de la semaine est lu par la répétition elle-même.
        var weekdaySaid = false
        if case .weekday? = day?.kind { weekdaySaid = true }
        if let day, !weekdaySaid {
            return resolve(day.kind, time: time, now: now, calendar: calendar)
        }
        let today = calendar.startOfDay(for: now)
        let horizon: Int
        switch match.rule {
        case .monthly: horizon = 62
        case .yearly: horizon = 366
        default: horizon = 8
        }
        var weekday: Int?
        if case let .weekday(iso, _, _)? = day?.kind { weekday = iso }
        // « chaque lundi et jeudi » : les jours de la répétition, pas le seul jour lu.
        if case let .weekly(days) = match.rule, !days.isEmpty { weekday = nil }
        for offset in 0...horizon {
            guard let date = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            if let weekday, isoWeekday(date, calendar) != weekday { continue }
            // Sans jour dit : chaque mois / chaque année tombent le jour même, sinon dans un mois / un an.
            if match.monthDay == nil, !match.endOfMonth, offset > 0 {
                if case .monthly = match.rule, calendar.component(.day, from: date) != calendar.component(.day, from: now) { continue }
                if case .yearly = match.rule, !calendar.isDate(date, equalTo: now, toGranularity: .day),
                   calendar.dateComponents([.month, .day], from: date) != calendar.dateComponents([.month, .day], from: now) { continue }
            }
            guard allows(match, date, calendar: calendar) else { continue }
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            if let at = calendar.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day,
                                                           hour: time.hour, minute: time.minute)), at > now {
                return .success(at)
            }
        }
        return .failure(Unresolved(message: "Date du rappel non reconnue."))
    }

    /// L'heure manque : les heures proposées le premier jour qui convient, la répétition gardée.
    private static func askRepeat(_ match: RepeatMatch, text: String, day: DayMatch?, task: String, until: DayKind?,
                                  now: Date, calendar: Calendar) -> ReminderRequest {
        let part = match.part ?? day.flatMap { partOfDay(substring(text, $0.range)) }
        let hours = defaultHours(part)
        var candidates: [Date] = []
        var weekdaySaid = false
        if case .weekday? = day?.kind { weekdaySaid = true }
        if let day, !weekdaySaid {
            let endOfDay = ClockTime(hour: 23, minute: 59, range: NSRange(location: 0, length: 0))
            switch resolve(day.kind, time: endOfDay, now: now, calendar: calendar) {
            case let .success(date): candidates = [calendar.startOfDay(for: date)]
            case let .failure(reason): return .unreadable(reason.message)
            }
        } else {
            let today = calendar.startOfDay(for: now)
            var weekday: Int?
            if case let .weekday(iso, _, _)? = day?.kind { weekday = iso }
            if case let .weekly(days) = match.rule, !days.isEmpty { weekday = nil }
            candidates = (0...62).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }.filter { date in
                (weekday.map { isoWeekday(date, calendar) == $0 } ?? true) && allows(match, date, calendar: calendar)
            }
        }
        for candidate in candidates {
            let options = hours.compactMap { calendar.date(bySettingHour: $0, minute: 0, second: 0, of: candidate) }.filter { $0 > now }
            guard let first = options.first else { continue }
            guard case let .repeating(_, _, rule, _) = finishRepeat(match.rule, at: first, text: task, until: until, now: now, calendar: calendar) else {
                return finishRepeat(match.rule, at: first, text: task, until: until, now: now, calendar: calendar)
            }
            return .ask(ReminderQuestion(text: task, kind: .time, options: options, other: first, repeating: rule))
        }
        return .unreadable("Heure du rappel non reconnue.")
    }
}
