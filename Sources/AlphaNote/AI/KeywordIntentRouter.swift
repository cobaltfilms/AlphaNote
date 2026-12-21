import Foundation

/// Routage de secours par mots-clés, purement déterministe.
/// Utilisé quand le serveur de décision JEV est hors-ligne ou désactivé.
/// Il ne fait que classer — jamais il ne rédige.
enum KeywordIntentRouter {
    enum TimerType: String, Sendable {
        case countdown
        case stopwatch
        /// Sonne à une heure donnée ; `totalSeconds` = secondes depuis minuit.
        case alarm
    }

    /// La demande n'est qu'un lien (sans autre mot) : une recette à lire.
    /// Comme Android : « http(s):// » ou « www. » en tête (« notes.md »,
    /// « marmiton.org/… » sans l'un ni l'autre ne sont pas des liens).
    static func isBareLink(_ question: String) -> Bool {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !trimmed.contains(where: \.isWhitespace)
            && trimmed.range(of: #"^(?i)(?:https?://|www\.)"#, options: .regularExpression) != nil
            && !URLDetector.extractURLs(from: trimmed).isEmpty
    }

    static func classify(_ question: String, noteKeyword: String?) -> NoteMode {
        // Un lien = une recette à lire en liste ; à tester avant les maths,
        // qu'une URL (chiffres, « / », « - ») déclencherait.
        if !URLDetector.extractURLs(from: question).isEmpty {
            return .list
        }
        if isTimerRequest(question, noteKeyword: noteKeyword) {
            return .timer
        }
        if isMathRequest(question, noteKeyword: noteKeyword) {
            return .math
        }
        if isListRequest(question, noteKeyword: noteKeyword) {
            return .list
        }
        return .plain
    }

    static func isMathRequest(_ question: String, noteKeyword: String?) -> Bool {
        if (noteKeyword ?? "").lowercased() == "math" {
            return true
        }

        let query = normalized(question)
        // Mots entiers : « Mathilde » n'est pas un calcul.
        if matches(mathMarkers, query) {
            return true
        }

        // « 3 x 12 », « 3 × 12 » : x entre deux nombres multiplie.
        if query.range(of: #"\d+\s*[\+\-\*\/\^x×÷]\s*\d+"#, options: .regularExpression) != nil {
            return true
        }

        if query.range(of: #"\d+\s*[a-zA-Z°"'\u00B2\u00B3]+\s*(?:to|in|en)\s*[a-zA-Z°"'\u00B2\u00B3]+"#, options: .regularExpression) != nil {
            return true
        }

        return false
    }

    static func isListRequest(_ question: String, noteKeyword: String?) -> Bool {
        if (noteKeyword ?? "").lowercased() == "list" {
            return true
        }

        let query = normalized(question)
        // Mots entiers : « journaliste », « moustaches » ne sont pas des listes.
        if matches(listMarkers, query) {
            return true
        }

        let commaParts = question
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if commaParts.count >= 3 {
            return true
        }

        return false
    }

    /// Mots d'appel, en mots entiers (texte sans accents ni majuscules).
    /// Mêmes listes qu'Android (ModeRouting.kt).
    static let mathMarkers = #"(?<![\p{L}])(?:maths?|calcul|calcule|calculer|calcules|combien|pourcentages?|reductions?|equations?|convertis|convertir|conversions?)(?![\p{L}])"#
    static let listMarkers = #"(?<![\p{L}])(?:todo|to-do|checklists?|check-list|listes?|courses|ingredients|taches)(?![\p{L}])"#
    static let timerMarkers = #"(?<![\p{L}])(?:timers?|minuteurs?|chrono|chronometre|countdown|stopwatch|alarmes?|alarm|reveil|reveille|reveiller|wake)(?![\p{L}])"#

    /// Un mot de minuteur ou d'alarme (`timerMarkers`), accents et casse ignorés :
    /// « dans 10 minutes lance le minuteur » n'est pas un rappel.
    static func hasTimerMarker(_ text: String) -> Bool {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR")).lowercased()
        return folded.range(of: timerMarkers, options: .regularExpression) != nil
    }

    static func isTimerRequest(_ question: String, noteKeyword: String?) -> Bool {
        if (noteKeyword ?? "").lowercased() == "timer" {
            return true
        }

        let query = normalized(question)
        // Mots entiers : « chronologie », « réveillon » ne sont pas des minuteurs.
        if matches(timerMarkers, query) {
            return true
        }
        // « à 7h30 », « vers 14:15 », « at 7 pm » : une heure, donc une alarme.
        if query.range(of: #"\b(a|vers|pour|at)\s+(\d{1,2}\s*(h|:)\s*\d{0,2}\b|\d{1,2}\s*(am|pm)\b)"#,
                       options: .regularExpression) != nil {
            return true
        }

        let timePatterns = [
            // Pluriels compris : « dans 20 minutes » était lu « 20 m in utes ».
            #"\d+\s*(mins?|minutes?|mn)\b"#,
            #"\d+\s*(secs?|secondes?|seconds?)\b"#,
            #"\d+\s*(h|heure|hour)s?\b"#
        ]
        for pattern in timePatterns where query.range(of: pattern, options: .regularExpression) != nil {
            return true
        }

        return false
    }

    /// Minuteur, chrono ou alarme demandés. Nil quand la demande donne une
    /// durée ou une heure qu'on ne sait pas lire ou qui n'existe pas (« 3
    /// jours », « 25h », « 7h60 ») : rien n'est créé au hasard. Sans nombre, un
    /// minuteur dure 10 min ; une alarme sans heure est à 7h, et `armsAlarm`
    /// dit alors de ne pas l'armer. Mêmes règles qu'Android (ModeRouting.kt),
    /// mêmes cas : docs/vectors/timer-requests.json.
    static func parseTimerRequest(_ question: String) -> (type: TimerType, totalSeconds: Int)? {
        let query = normalized(question)
        if query.contains("stopwatch") || query.contains("chrono") {
            return (.stopwatch, 10 * 60)
        }
        if isAlarmRequest(query) {
            switch clockReading(query) {
            case let .time(seconds): return (.alarm, seconds)
            case .invalid: return nil
            case .absent: return (.alarm, 7 * 3600)
            }
        }
        return countdownSeconds(query).map { (.countdown, $0) }
    }

    /// Une alarme demandée est armée tout de suite, sauf quand la demande ne
    /// dit pas d'heure (« mets une alarme ») : elle attend qu'on la règle.
    static func armsAlarm(_ question: String) -> Bool {
        clockReading(normalized(question)) != .absent
    }

    /// Une heure de la journée plutôt qu'une durée : « réveille-moi à 7h »,
    /// « alarme 6:45 », « sonne à 18h ». « alarme dans 10 minutes » reste un
    /// minuteur, comme « minuteur pour 2h ».
    private static func isAlarmRequest(_ query: String) -> Bool {
        if query.contains("dans ") || query.contains("pendant ") { return false }
        // « wake me in 20 minutes », « wake me in an hour » : une durée, comme « dans ».
        if matches(inDuration, query) { return false }
        if ["alarme", "alarm", "reveil", "wake"].contains(where: { query.contains($0) }) { return true }
        let durationWords = ["minuteur", "timer", "countdown", "compte a rebours", "decompte", "minuterie"]
        if durationWords.contains(where: { query.contains($0) }) { return false }
        return matches(#"\b(a|vers|pour|at)\s+(\d{1,2}\s*(h|:)|\d{1,2}\s*(am|pm)\b|midi\b|minuit\b)"#, query)
    }

    /// « in 20 minutes », « in an hour », « in half an hour », « in a quarter of an hour ».
    private static let inDuration = #"\bin\s+(?:\d|(?:an?|one|half\s+an|a\s+quarter\s+(?:of\s+)?an?|three\s+quarters?\s+(?:of\s+)?an?)\s+(?:hours?|minutes?)\b)"#

    /// Ce que dit la barre quand `parseTimerRequest` ne rend rien.
    static func unreadableTimerMessage(_ question: String) -> String {
        isAlarmRequest(normalized(question))
            ? "Heure de l'alarme non reconnue (par exemple « 7h30 ») — rien n'est armé."
            : "Durée non reconnue (par exemple « 1h30 », « 90 s ») — note inchangée."
    }

    /// Heure lue dans la demande, en secondes depuis minuit.
    static func alarmTime(in question: String) -> Int? {
        if case let .time(seconds) = clockReading(normalized(question)) { return seconds }
        return nil
    }

    // MARK: - Durée

    private static let hourUnit = #"(?:heures?|hours?|hrs?|h)"#
    private static let minuteUnit = #"(?:minutes?|mins?|mn|m)"#
    private static let secondUnit = #"(?:secondes?|seconds?|secs?|s)"#
    /// Nombre sans unité après une unité (« 1h30 », « 2 min 30 ») : la sous-unité.
    private static let subUnit = #"(?:\s*(\d{1,2})(?!\d|\s*:|\s*(?:"# + hourUnit + "|" + minuteUnit + "|" + secondUnit + #")(?![a-z])))?"#

    /// Durée lue dans la demande, en secondes. Sans nombre : 10 min ; un
    /// nombre seul : des minutes (« minuteur 25 »). Nil quand des nombres sont
    /// là sans unité connue (« 3 jours », « 1,5 h »), pour une durée nulle ou
    /// démesurée (mêmes bornes qu'Android, en entiers 32 bits).
    private static func countdownSeconds(_ query: String) -> Int? {
        func number(_ text: String?) -> Int64? { text.flatMap { Int32($0) }.map(Int64.init) }
        var total: Int64 = 0
        var hasHours = false
        var hasMinutes = false
        var hasSeconds = false
        if let groups = captures(#"(?<![\d.,])(\d+)\s*"# + hourUnit + #"(?![a-z])"# + subUnit, in: query) {
            guard let hours = number(groups[0]) else { return nil }
            total += hours * 3600
            if let minutes = number(groups[1]), minutes < 60 { total += minutes * 60 }
            hasHours = true
        }
        if let groups = captures(#"(?<![\d.,])(\d+)\s*"# + minuteUnit + #"(?![a-z])"# + subUnit, in: query) {
            guard let minutes = number(groups[0]) else { return nil }
            total += minutes * 60
            if let seconds = number(groups[1]), seconds < 60 { total += seconds }
            hasMinutes = true
        }
        if let groups = captures(#"(?<![\d.,])(\d+)\s*"# + secondUnit + #"(?![a-z])"#, in: query) {
            guard let seconds = number(groups[0]) else { return nil }
            total += seconds
            hasSeconds = true
        }
        // En toutes lettres : « une demi-heure », « un quart d'heure », « une heure et demie ».
        var words: Int64 = 0
        if matches(#"\b(?:une\s+)?demi[- ]?heure\b|\bhalf\s+an\s+hour\b"#, query) {
            words = 1800
        } else if matches(#"\btrois\s+quarts?\s+d['’]?\s*heure\b|\bthree\s+quarters?\s+(?:of\s+)?an?\s+hour\b"#, query) {
            words = 2700
        } else if matches(#"\bquart\s+d['’]?\s*heure\b|\bquarter\s+(?:of\s+)?an?\s+hour\b"#, query) {
            words = 900
        } else if !hasHours, matches(#"\b(?:une|an|one)\s+(?:heure|hour)\b"#, query) {
            words = 3600
        }
        if matches(#"\bet\s+demie?\b|\band\s+a\s+half\b"#, query), hasHours || words == 3600 { words += 1800 }
        if !hasMinutes, matches(#"\b(?:une|one|a)\s+minute\b"#, query) { words += 60 }
        total += words

        if !hasHours, !hasMinutes, !hasSeconds, words == 0 {
            let numbers = all(#"\d+"#, in: query)
            if numbers == 0 { return 10 * 60 }
            // Un nombre seul, sans mot collé derrière : des minutes.
            guard numbers == 1, let groups = captures(#"(?<![\d.,])(\d+)(?![\d.,])(?!\s*\p{L})"#, in: query),
                  let minutes = number(groups[0]) else { return nil }
            total = minutes * 60
        }
        guard total > 0, total <= Int64(Int32.max) else { return nil }
        return Int(total)
    }

    // MARK: - Heure

    private enum ClockReading: Equatable {
        case time(Int)
        /// Une heure est écrite mais n'existe pas (« 25h », « 7h60 », « 13 pm »).
        case invalid
        case absent
    }

    /// Heure de la demande, en secondes depuis minuit : « 7h30 », « 7 heures
    /// 30 », « 18:15 », « 7 pm », « 12:15 am », « midi », « à 7 ».
    private static func clockReading(_ query: String) -> ClockReading {
        // « midi » seul, pas celui de « après-midi » (« à 3h de l'après-midi » = 15:00).
        if matches(#"(?<!apres-)(?<!apres )\bmidi\b"#, query) { return .time(12 * 3600) }
        if matches(#"\bminuit\b"#, query) { return .time(0) }
        let evening = matches(#"\bdu soir\b|apres[- ]?midi|\d\s*pm\b|\bpm\b"#, query)
        let morning = matches(#"\d\s*am\b"#, query)
        func reading(_ hour: Int, _ minute: Int) -> ClockReading {
            var hour = hour
            guard hour < 24, minute < 60 else { return .invalid }
            if morning, hour == 12 { hour = 0 }
            if evening, hour < 12 { hour += 12 }
            return .time(hour * 3600 + minute * 60)
        }
        if let groups = captures(#"(?<!\d)(\d{1,2})\s*(?:heures?|h(?![a-z])|:)\s*(\d{1,2})?(?!\d)"#, in: query),
           let hour = groups[0].flatMap({ Int($0) }) {
            return reading(hour, groups[1].flatMap { Int($0) } ?? 0)
        }
        if let groups = captures(#"(?<![\d:])(\d{1,2})\s*(am|pm)\b"#, in: query), let hour = groups[0].flatMap({ Int($0) }) {
            guard (1...12).contains(hour) else { return .invalid }
            return reading(hour, 0)
        }
        // « réveille-moi à 7 » : une heure sans « h » après « à », « vers », « at ».
        let notAnHour = #"(?!\s*(?:"# + hourUnit + "|" + minuteUnit + "|" + secondUnit + #"|jours?)(?![a-z]))"#
        if let groups = captures(#"\b(?:a|vers|at)\s+(\d{1,2})(?![\d:])"# + notAnHour, in: query),
           let hour = groups[0].flatMap({ Int($0) }) {
            return reading(hour, 0)
        }
        return matches(#"\d\s*(?:heures?|h(?![a-z]))|\d\s*:\s*\d|\d\s*(?:am|pm)\b"#, query) ? .invalid : .absent
    }

    // MARK: - Outils

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    /// Groupes de la première correspondance (nil pour un groupe absent), ou nil sans correspondance.
    private static func captures(_ pattern: String, in text: String) -> [String?]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<max(match.numberOfRanges, 2)).map { index in
            index < match.numberOfRanges ? Range(match.range(at: index), in: text).map { String(text[$0]) } : nil
        }
    }

    private static func all(_ pattern: String, in text: String) -> Int {
        (try? NSRegularExpression(pattern: pattern))?.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) ?? 0
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
    }
}
