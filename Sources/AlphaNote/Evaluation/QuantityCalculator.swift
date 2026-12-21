import Foundation

/// Calculs du métier et du quotidien, lus sans IA par une note math (ligne
/// `expr =`) et par la barre ⌘K : TVA, jours jusqu'à une date, tailles de
/// fichiers, débits, durées, images et timecode non-drop.
///
/// Modèle de dimensions : une grandeur est une valeur dans l'unité de base
/// (octet, seconde, image) et trois exposants (octets, secondes, images) :
/// taille (1,0,0), durée (0,1,0), débit (1,-1,0), images (0,0,1),
/// fps (0,-1,1), nombre (0,0,0). Multiplier additionne les exposants, diviser
/// les soustrait, additionner exige les mêmes. Un résultat hors de cette liste
/// est « unités incompatibles ». « à », « pour », « en » entre deux grandeurs
/// choisissent le produit ou le quotient qui a un sens (90 min à 220 Mb/s :
/// une taille ; 2 To à 400 Mo/s : une durée ; 148,5 Go en 90 min : un débit).
///
/// Un mot inconnu, une forme mal construite : nil, la ligne suit le chemin
/// habituel des calculs. Une forme reconnue mais fausse (timecode à 25 images
/// en 25 fps, débit nul) : un message « ⚠︎ ». Même code, mêmes textes sur
/// Android (domain/QuantityCalculator.kt) ; cas communs : docs/vectors/math-units.json.
struct QuantityCalculator {
    typealias Result = MathDocumentEvaluator.Result

    /// Une date civile, sans fuseau : « aujourd'hui » est lu une fois par calcul.
    struct Day: Equatable {
        let year: Int
        let month: Int
        let day: Int

        /// Le jour civil de `date` dans le fuseau de l'appareil, toujours en
        /// calendrier grégorien (pas celui des réglages : bouddhiste, japonais…).
        static func current(_ date: Date = Date()) -> Day {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return Day(year: parts.year ?? 2000, month: parts.month ?? 1, day: parts.day ?? 1)
        }
    }

    let today: Day
    /// Écriture des nombres des résultats (la langue du système dans l'app).
    let style: NumberStyle

    /// Une TVA sans taux écrit se calcule toujours à 21 % : la même ligne donne
    /// le même résultat sur tous les appareils, quel que soit leur réglage.
    /// Le réglage ne sert qu'à ⌘K, qui écrit son taux dans la ligne (`commandLine`).
    static let lineVATRate = MathSettings.defaultVATRate

    init(today: Day = .current(), style: NumberStyle = .dot) {
        self.today = today
        self.style = style
    }

    /// Résultat de la ligne, ou nil si ce n'est pas un calcul de ce moteur.
    func evaluate(_ expression: String) -> Result? {
        run(expression)?.result
    }

    /// La barre ⌘K : la phrase entière est un calcul de ce moteur, avec une
    /// opération ou une conversion (« 2 To » seul ou « 1h30 » seul n'en sont pas).
    /// Un résultat « ⚠︎ » ne compte pas : « de 14h30 à 16h » est une plage
    /// horaire, pas un calcul (Boîte de réception, ou rappel avec un mot de rappel).
    func recognises(_ question: String) -> Bool {
        guard let outcome = run(Self.cleanedQuestion(question)) else { return false }
        return !outcome.lone && !outcome.result.isError
    }

    /// Les mots d'appel de ⌘K, retirés avant de reconnaître la phrase :
    /// « calcule 100 HT en TTC », « convertis 1 Go en Mo ». « combien » reste :
    /// il fait partie de la question (« combien d'images dans 1h30 à 25 fps »).
    static let callWords = #"^(?:calcule[sz]?|calculer|calcul|convertis(?:sez)?|convertir|converti|conversion(?:\s+de)?)(?:[- ]moi)?\s*:?\s+"#

    /// La demande telle qu'elle est écrite dans la note : sans mot d'appel, sans « = » ni « ? » final.
    static func cleanedQuestion(_ question: String) -> String {
        var text = trimmedLine(question)
        if let range = text.range(of: callWords, options: [.regularExpression, .caseInsensitive]) {
            text.removeSubrange(range)
        }
        return text
    }

    /// Sans « = » ni « ? » final.
    static func trimmedLine(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = text.last, last == "=" || last == "?" || last.isWhitespace { text.removeLast() }
        return text
    }

    /// La ligne que ⌘K écrit : une TVA sans taux reçoit le taux du réglage
    /// quand il n'est pas 21 % (« 100 HT en TTC (6 %) »). La ligne garde ainsi
    /// son résultat sur un appareil réglé autrement.
    static func commandLine(_ phrase: String, vatRate: Double, style: NumberStyle) -> String {
        let rate = MathSettings.sanitized(vatRate)
        guard rate != lineVATRate else { return phrase }
        let folded = fold(trimmedLine(NumberText.normalizeGrouping(phrase.replacingOccurrences(of: "’", with: "'"))))
        for pattern in [addVATPattern, removeVATPattern, vatOnPattern] {
            guard let groups = groups(pattern, folded) else { continue }
            guard groups[4].isEmpty, groups[5].isEmpty else { return phrase }
            return "\(phrase) (\(NumberText.format(rate, style: style)) %)"
        }
        return phrase
    }

    enum VATPhrase { case convert, on }

    /// Une phrase de TVA : `.convert` (« 100 HT en TTC », « ht », « ttc », « tva »
    /// y sont des mots, pas des variables) ou `.on` (« TVA sur 250 »).
    static func vatPhrase(_ text: String) -> VATPhrase? {
        let folded = fold(trimmedLine(NumberText.normalizeGrouping(text.replacingOccurrences(of: "’", with: "'"))))
        if groups(addVATPattern, folded) != nil || groups(removeVATPattern, folded) != nil { return .convert }
        return groups(vatOnPattern, folded) != nil ? .on : nil
    }

    // MARK: - Messages

    static let incompatible = "⚠︎ unités incompatibles"
    static let missingFPS = "⚠︎ fps manquants (« à 25 fps »)"
    static let invalidFPS = "⚠︎ fps invalide"
    static let timecodeFPS = "⚠︎ fps non pris en charge en timecode"
    static let invalidTimecode = "⚠︎ timecode invalide"
    static let dropFrame = "⚠︎ drop-frame non pris en charge"
    static let zeroRate = "⚠︎ débit nul"
    static let zeroDivision = "⚠︎ division par zéro"
    static let notWholeFrames = "⚠︎ nombre d'images non entier"
    static let tooLarge = "⚠︎ nombre trop grand"
    static let invalidDate = "⚠︎ date invalide"
    static let invalidVAT = "⚠︎ taux de TVA invalide"

    private struct Failure: Error { let message: String }
    /// Forme non reconnue : la ligne n'est pas pour ce moteur.
    private struct NotOurs: Error {}

    private func run(_ expression: String) -> (result: Result, lone: Bool)? {
        let text = Self.trimmedLine(NumberText.normalizeGrouping(expression.replacingOccurrences(of: "’", with: "'")))
        guard !text.isEmpty, text.contains(where: { $0.isLetter || $0 == ":" }) else { return nil }
        let folded = Self.fold(text)
        if let result = dates(folded) { return (result, false) }
        if let result = vat(folded) { return (result, false) }
        do {
            return try quantities(text)
        } catch let failure as Failure {
            return (Result(display: failure.message, numericValue: nil, unitHint: nil, isError: true), false)
        } catch {
            return nil
        }
    }

    /// Minuscules sans accents, blancs réduits à une espace.
    static func fold(_ text: String) -> String {
        let lowered = text.folding(options: .diacriticInsensitive, locale: nil).lowercased()
        return lowered.replacingOccurrences(of: "[\\s\\u00A0\\u2009\\u202F]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Dates

    private static let months = ["janvier", "fevrier", "mars", "avril", "mai", "juin", "juillet", "aout",
                                 "septembre", "octobre", "novembre", "decembre"]
    private static let englishMonths = ["january", "february", "march", "april", "may", "june", "july", "august",
                                        "september", "october", "november", "december"]
    private static let monthNames = ["janvier", "février", "mars", "avril", "mai", "juin", "juillet", "août",
                                     "septembre", "octobre", "novembre", "décembre"]
    private static let weekdayNames = ["dimanche", "lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi"]

    private static let untilPattern = #"^(?:combien de |nombre de )?(?:jours|days) (?:jusqu'(?:au|a la|a) |avant (?:le )?|until (?:the )?|till |to )(?:le )?(.+)$"#
    private static let inPattern = #"^(?:quelle date |date |le jour )?(?:dans|in) ([0-9]{1,5}) (jours?|j|semaines?|sem|mois|days?|weeks?|months?)$"#
    private static let agoPattern = #"^(?:quelle date |date |le jour )?il y a ([0-9]{1,5}) (jours?|j|semaines?|sem|mois)$"#
    private static let textDatePattern = #"^([0-9]{1,2})(?:er)? ([a-z]+)\.?(?: ([0-9]{4}))?$"#
    private static let numericDatePattern = #"^([0-9]{1,2})[/.-]([0-9]{1,2})(?:[/.-]([0-9]{4}|[0-9]{2}))?$"#

    private func dates(_ folded: String) -> Result? {
        if let groups = Self.groups(Self.untilPattern, folded) {
            guard let target = parseDate(groups[1]) else {
                return looksLikeDate(groups[1]) ? Result(display: Self.invalidDate, numericValue: nil, unitHint: nil, isError: true) : nil
            }
            let count = Self.epochDay(target) - Self.epochDay(today)
            return Result(display: "\(NumberText.format(Double(count), style: style)) \(abs(count) > 1 ? "jours" : "jour")",
                          numericValue: Double(count), unitHint: "j")
        }
        let forward = Self.groups(Self.inPattern, folded)
        let backward = forward == nil ? Self.groups(Self.agoPattern, folded) : nil
        if let groups = forward ?? backward, let amount = Int(groups[1]) {
            let sign = forward != nil ? 1 : -1
            let unit = groups[2]
            let day: Day
            if unit.hasPrefix("mois") || unit.hasPrefix("month") {
                day = Self.addMonths(today, sign * amount)
            } else {
                let days = unit.hasPrefix("j") || unit.hasPrefix("day") ? amount : amount * 7
                day = Self.civil(Self.epochDay(today) + sign * days)
            }
            return Result(display: Self.dateText(day), numericValue: nil, unitHint: nil)
        }
        return nil
    }

    private func looksLikeDate(_ text: String) -> Bool {
        Self.groups(Self.numericDatePattern, text) != nil || Self.groups(Self.textDatePattern, text) != nil
    }

    /// « 15 mars », « 1er janvier 2027 », « 15/03 », « 15/03/2027 », « 15.3.27 ».
    /// Sans année : cette année, ou l'an prochain si la date est passée.
    private func parseDate(_ raw: String) -> Day? {
        var text = raw
        if text.hasPrefix("le ") { text.removeFirst(3) }
        var day = 0, month = 0, year: Int?
        if let groups = Self.groups(Self.textDatePattern, text) {
            guard let index = Self.months.firstIndex(where: { $0 == groups[2] || (groups[2].count >= 3 && $0.hasPrefix(groups[2])) })
                    ?? Self.englishMonths.firstIndex(of: groups[2]) else { return nil }
            day = Int(groups[1]) ?? 0
            month = index + 1
            year = groups[3].isEmpty ? nil : Int(groups[3])
        } else if let groups = Self.groups(Self.numericDatePattern, text) {
            day = Int(groups[1]) ?? 0
            month = Int(groups[2]) ?? 0
            if !groups[3].isEmpty, let typed = Int(groups[3]) { year = groups[3].count == 2 ? 2000 + typed : typed }
        } else {
            return nil
        }
        guard month >= 1, month <= 12, day >= 1 else { return nil }
        if let year {
            guard day <= Self.daysIn(month, year) else { return nil }
            return Day(year: year, month: month, day: day)
        }
        // 29 février sans année : la prochaine année qui l'a.
        var candidate = today.year
        for _ in 0..<8 {
            if day <= Self.daysIn(month, candidate) {
                let date = Day(year: candidate, month: month, day: day)
                if Self.epochDay(date) >= Self.epochDay(today) { return date }
            }
            candidate += 1
        }
        return nil
    }

    static func dateText(_ day: Day) -> String {
        let weekday = weekdayNames[((epochDay(day) % 7) + 11) % 7]
        let number = day.day == 1 ? "1er" : "\(day.day)"
        return "\(weekday) \(number) \(monthNames[day.month - 1]) \(day.year)"
    }

    private static func isLeap(_ year: Int) -> Bool { (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 }

    private static func daysIn(_ month: Int, _ year: Int) -> Int {
        switch month {
        case 2: return isLeap(year) ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    private static func addMonths(_ day: Day, _ count: Int) -> Day {
        let index = day.year * 12 + (day.month - 1) + count
        let year = Int((Double(index) / 12).rounded(.down))
        let month = index - year * 12 + 1
        return Day(year: year, month: month, day: min(day.day, daysIn(month, year)))
    }

    /// Jours depuis le 1er janvier 1970 (calendrier grégorien proleptique).
    static func epochDay(_ day: Day) -> Int {
        let y = day.month <= 2 ? day.year - 1 : day.year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (day.month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day.day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    static func civil(_ days: Int) -> Day {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return Day(year: yoe + era * 400 + (m <= 2 ? 1 : 0), month: m, day: d)
    }

    // MARK: - TVA

    private static let numberText = "[-+]?[0-9]+(?:[.,][0-9]+)?"
    private static let currencyText = "(?:€|\\$|£|¥|eur|euros?|usd|gbp|chf|cad|jpy)"
    private static let amountText = "(\(currencyText))?\\s*(\(numberText))\\s*(\(currencyText))?"
    private static let exclusiveText = "(?:htva|ht|hors tva|hors taxes?|excl\\.? tva|excl\\.? vat|ex vat)"
    private static let inclusiveText = "(?:ttc|tvac|tvai|tva comprise|tva incluse|toutes taxes comprises|incl\\.? tva|incl\\.? vat)"
    private static let towardsText = "(?:\\s+(?:en|to|in|vers)\\s+|\\s*(?:->|→)\\s*)"
    /// Taux écrit : « à 6 % » (groupe 4) ou « (6 %) » (groupe 5, l'écriture de ⌘K).
    private static let rateText = "(?:\\s*(?:a|@|avec|at|with|de)\\s*(\(numberText))\\s*%(?:\\s*(?:de )?tva)?|\\s*\\(\\s*(\(numberText))\\s*%\\s*\\))?"
    private static let addVATPattern = "^\(amountText)\\s*\(exclusiveText)\(towardsText)\(inclusiveText)\(rateText)$"
    private static let removeVATPattern = "^\(amountText)\\s*\(inclusiveText)\(towardsText)\(exclusiveText)\(rateText)$"
    private static let vatOnPattern = "^(?:la )?(?:tva|vat)\\s+(?:sur|de|on|of|pour)\\s+\(amountText)(?:\\s*\(exclusiveText))?\(rateText)$"

    private static let posix = Locale(identifier: "en_US_POSIX")

    /// Calcul en décimal (jamais en binaire), arrondi au cent, demi vers le haut
    /// (en valeur absolue) : 19,99 HT = 24,19 TTC, 1 250,50 HT = 1 513,11 TTC.
    /// Même arrondi sur Android (BigDecimal, HALF_UP).
    private func vat(_ folded: String) -> Result? {
        let hundred = Decimal(100)
        let kinds: [(String, (Decimal, Decimal) -> Decimal)] = [
            (Self.addVATPattern, { amount, rate in amount * (hundred + rate) / hundred }),
            (Self.removeVATPattern, { amount, rate in amount * hundred / (hundred + rate) }),
            (Self.vatOnPattern, { amount, rate in amount * rate / hundred })
        ]
        for (pattern, compute) in kinds {
            guard let groups = Self.groups(pattern, folded),
                  let amount = Decimal(string: groups[2].replacingOccurrences(of: ",", with: "."), locale: Self.posix)
            else { continue }
            var rate = Decimal(Self.lineVATRate)
            let typedRate = groups[4].isEmpty ? groups[5] : groups[4]
            if !typedRate.isEmpty {
                guard let typed = Decimal(string: typedRate.replacingOccurrences(of: ",", with: "."), locale: Self.posix) else { return nil }
                rate = typed
            }
            guard rate >= 0, rate <= hundred else {
                return Result(display: Self.invalidVAT, numericValue: nil, unitHint: nil, isError: true)
            }
            var exact = compute(amount, rate)
            var cents = Decimal()
            NSDecimalRound(&cents, &exact, 2, .plain)
            let value = NSDecimalNumber(decimal: cents).doubleValue
            guard value.isFinite else { return nil }
            let currency = groups[1].isEmpty ? groups[3] : groups[1]
            let number = NumberText.format(value, style: style)
            switch currency {
            case "": return Result(display: number, numericValue: value, unitHint: nil)
            case "€", "euro", "euros": return Result(display: "\(number)€", numericValue: value, unitHint: "€")
            case "$", "£", "¥": return Result(display: "\(number)\(currency)", numericValue: value, unitHint: currency)
            default:
                // Les codes comme le convertisseur : « 121 EUR ».
                return Result(display: "\(number) \(currency.uppercased())", numericValue: value, unitHint: UnitCatalog.canonical(currency))
            }
        }
        return nil
    }

    // MARK: - Dimensions

    struct Dim: Equatable {
        var bytes = 0
        var seconds = 0
        var frames = 0

        static let none = Dim()
        static let size = Dim(bytes: 1)
        static let duration = Dim(seconds: 1)
        static let rate = Dim(bytes: 1, seconds: -1)
        static let frameCount = Dim(frames: 1)
        static let fps = Dim(seconds: -1, frames: 1)

        static func * (a: Dim, b: Dim) -> Dim { Dim(bytes: a.bytes + b.bytes, seconds: a.seconds + b.seconds, frames: a.frames + b.frames) }
        static func / (a: Dim, b: Dim) -> Dim { Dim(bytes: a.bytes - b.bytes, seconds: a.seconds - b.seconds, frames: a.frames - b.frames) }

        var isKnown: Bool { [Dim.none, .size, .duration, .rate, .frameCount, .fps].contains(self) }
    }

    enum Style { case none, octet, byte, bit }

    /// Une unité écrite : son écriture dans un résultat, sa dimension et son
    /// facteur vers la base (octet, seconde, image).
    struct UnitDef: Equatable {
        let display: String
        let dim: Dim
        let factor: Double
        var style: Style = .none
        var binary = false
    }

    private static let dataUnits: [String: UnitDef] = {
        var table: [String: UnitDef] = [:]
        func add(_ names: [String], _ display: String, _ factor: Double, _ style: Style, binary: Bool = false) {
            for name in names { table[name] = UnitDef(display: display, dim: .size, factor: factor, style: style, binary: binary) }
        }
        add(["b", "bit", "bits"], "bit", 0.125, .bit)
        add(["kb", "Kb", "kbit", "Kbit", "kbits", "Kbits"], "kb", 125, .bit)
        add(["Mb", "mb", "Mbit", "mbit", "Mbits"], "Mb", 125_000, .bit)
        add(["Gb", "gb", "Gbit", "gbit", "Gbits"], "Gb", 125_000_000, .bit)
        add(["Tb", "tb", "Tbit", "tbit", "Tbits"], "Tb", 125_000_000_000, .bit)
        add(["o", "octet", "octets"], "o", 1, .octet)
        add(["Ko", "ko", "KO"], "Ko", 1e3, .octet)
        add(["Mo", "mo", "MO"], "Mo", 1e6, .octet)
        add(["Go", "go", "GO"], "Go", 1e9, .octet)
        add(["To", "TO"], "To", 1e12, .octet)
        add(["Po", "po", "PO"], "Po", 1e15, .octet)
        add(["Kio", "kio"], "Kio", 1024, .octet, binary: true)
        add(["Mio", "mio"], "Mio", 1_048_576, .octet, binary: true)
        add(["Gio", "gio"], "Gio", 1_073_741_824, .octet, binary: true)
        add(["Tio", "tio"], "Tio", 1_099_511_627_776, .octet, binary: true)
        add(["B", "byte", "bytes"], "B", 1, .byte)
        add(["kB", "KB"], "kB", 1e3, .byte)
        add(["MB"], "MB", 1e6, .byte)
        add(["GB"], "GB", 1e9, .byte)
        add(["TB"], "TB", 1e12, .byte)
        add(["PB"], "PB", 1e15, .byte)
        add(["KiB", "kiB"], "KiB", 1024, .byte, binary: true)
        add(["MiB"], "MiB", 1_048_576, .byte, binary: true)
        add(["GiB"], "GiB", 1_073_741_824, .byte, binary: true)
        add(["TiB"], "TiB", 1_099_511_627_776, .byte, binary: true)
        return table
    }()

    private static let fpsNames: Set<String> = ["fps", "ips", "i/s", "img/s", "im/s", "image/s", "images/s", "frame/s", "frames/s"]
    private static let frameNames: Set<String> = ["image", "images", "img", "frame", "frames"]
    static let fpsUnit = UnitDef(display: "fps", dim: .fps, factor: 1)

    private static let durationUnits: [String: (def: UnitDef, rank: Int)] = {
        var table: [String: (UnitDef, Int)] = [:]
        func add(_ names: [String], _ display: String, _ factor: Double, _ rank: Int) {
            for name in names { table[name] = (UnitDef(display: display, dim: .duration, factor: factor), rank) }
        }
        add(["s", "sec", "secs", "seconde", "secondes", "second", "seconds"], "s", 1, 1)
        add(["min", "mins", "mn", "minute", "minutes"], "min", 60, 2)
        add(["h", "hr", "hrs", "heure", "heures", "hour", "hours"], "h", 3600, 3)
        add(["j", "jour", "jours", "day", "days"], "j", 86400, 4)
        add(["sem", "semaine", "semaines", "week", "weeks"], "sem", 604_800, 5)
        return table
    }()

    /// Taille ou débit écrit (« Go », « Mb/s », « Mbps »), casse comprise : « Mb » est un mégabit, « MB » un mégaoctet.
    static func dataUnit(_ word: String) -> UnitDef? {
        if let size = dataUnits[word] { return size }
        var base: String?
        if word.hasSuffix("/s"), word.count > 2 { base = String(word.dropLast(2)) }
        else if word.hasSuffix("ps"), word.count > 2 { base = String(word.dropLast(2)) }
        guard let base, let size = dataUnits[base] else { return nil }
        return UnitDef(display: size.display + "/s", dim: .rate, factor: size.factor, style: size.style, binary: size.binary)
    }

    // MARK: - Grandeurs

    private struct Quantity {
        var value: Double
        var dim: Dim
        var unit: UnitDef?
        var compound = false
        /// Valeur écrite devant « fps » (23,976 reste lisible ici ; `value` vaut 24).
        var typedFPS: Double?
        var timecode: (hours: Int, minutes: Int, seconds: Int, frames: Int, drop: Bool)?
        var isTimecode: Bool { timecode != nil }
        /// Des jours ou des semaines écrits : le résultat peut compter en jours.
        var days = false
    }

    private enum Target {
        case unit(UnitDef)
        case duration
        case timecode
        case frames(String)
        case size
        case rate

        var dim: Dim {
            switch self {
            case let .unit(def): return def.dim
            case .duration: return .duration
            case .timecode, .frames: return .frameCount
            case .size: return .size
            case .rate: return .rate
            }
        }
    }

    private enum Token {
        case quantity(Quantity)
        case op(Character)
        case open, close
        case connector
        case between, and
    }

    private struct Value {
        var value: Double
        var dim: Dim
        var timecode = false
    }

    private static let connectors: Set<String> = ["a", "at", "pour", "for", "sur"]
    private static let fillers: Set<String> = [
        "de", "d", "du", "des", "il", "y", "faut", "fait", "font", "est", "quel", "quelle", "quels", "quelles",
        "le", "la", "les", "l", "un", "une", "of", "how", "much", "many", "is", "what", "the", "ca", "cela",
        "copier", "copie", "transferer", "transfert", "envoyer", "telecharger", "enregistrer", "filmer", "tourner",
        "stocker", "faudra", "aura", "prend", "prendra", "mettre", "met", "duree", "temps", "taille", "poids", "debit"
    ]
    private static let leadingTargets: [String: Target] = [
        "duree": .duration, "duration": .duration, "temps": .duration,
        "taille": .size, "poids": .size, "size": .size, "debit": .rate, "bitrate": .rate
    ]

    private static func isDigit(_ ch: Character) -> Bool { ch >= "0" && ch <= "9" }

    private func quantities(_ text: String) throws -> (result: Result, lone: Bool)? {
        let chars = Array(text)
        var tokens: [Token] = []
        var target: Target?
        /// « poids », « durée », « débit » en tête : une cible seulement si la ligne
        /// a une taille, un débit, des images, des fps ou un timecode (« poids 70 + 5 » = 75).
        var softTarget: Target?
        var typed: [UnitDef] = []

        func setTarget(_ value: Target) throws {
            guard target == nil else { throw NotOurs() }
            if case let .unit(def) = value, def.dim == .size || def.dim == .rate { typed.append(def) }
            target = value
        }

        func readWord(_ start: Int) -> (word: String, end: Int) {
            var end = start
            while end < chars.count, chars[end].isLetter { end += 1 }
            // « Mb/s », « i/s », « images/s »
            if end > start, end + 1 < chars.count, chars[end] == "/", chars[end + 1].isLetter {
                var next = end + 1
                while next < chars.count, chars[next].isLetter { next += 1 }
                end = next
            }
            return (String(chars[start..<end]), end)
        }

        func skipSpaces(_ start: Int) -> Int {
            var index = start
            while index < chars.count, chars[index].isWhitespace { index += 1 }
            return index
        }

        func classifyTarget(_ word: String) -> Target? {
            let folded = Self.fold(word)
            if Self.fpsNames.contains(folded) { return .unit(Self.fpsUnit) }
            if Self.frameNames.contains(folded) { return .frames(folded.hasPrefix("frame") ? "frames" : "images") }
            if folded == "timecode" || folded == "tc" { return .timecode }
            if ["duree", "duration", "temps", "hms"].contains(folded) { return .duration }
            if ["taille", "size", "poids"].contains(folded) { return .size }
            if ["debit", "bitrate"].contains(folded) { return .rate }
            if let duration = Self.durationUnits[folded] { return .unit(duration.def) }
            if let data = Self.dataUnit(word) { return .unit(data) }
            return nil
        }

        var index = 0
        while index < chars.count {
            let ch = chars[index]
            if ch.isWhitespace || ch == "?" || ch == "'" { index += 1; continue }
            if Self.isDigit(ch) {
                guard let scanned = try scanQuantity(chars, index) else { throw NotOurs() }
                let (quantity, end) = scanned
                if let unit = quantity.unit, unit.dim == .size || unit.dim == .rate { typed.append(unit) }
                tokens.append(.quantity(quantity))
                index = end
                continue
            }
            switch ch {
            case "+": tokens.append(.op("+")); index += 1; continue
            case "-":
                if index + 1 < chars.count, chars[index + 1] == ">" {
                    let (word, end) = readWord(skipSpaces(index + 2))
                    guard let found = classifyTarget(word) else { throw NotOurs() }
                    try setTarget(found)
                    index = end
                } else {
                    tokens.append(.op("-")); index += 1
                }
                continue
            case "→":
                let (word, end) = readWord(skipSpaces(index + 1))
                guard let found = classifyTarget(word) else { throw NotOurs() }
                try setTarget(found)
                index = end
                continue
            case "*", "×": tokens.append(.op("*")); index += 1; continue
            case "/", "÷": tokens.append(.op("/")); index += 1; continue
            case "(": tokens.append(.open); index += 1; continue
            case ")": tokens.append(.close); index += 1; continue
            case "@": tokens.append(.connector); index += 1; continue
            default: break
            }
            guard ch.isLetter else { throw NotOurs() }
            let (word, end) = readWord(index)
            let folded = Self.fold(word)
            index = end
            if folded == "en" || folded == "in" || folded == "to" {
                let next = skipSpaces(index)
                if next < chars.count, Self.isDigit(chars[next]) || chars[next] == "(" {
                    guard folded != "to" else { throw NotOurs() }
                    tokens.append(.connector)
                } else {
                    let (targetWord, targetEnd) = readWord(next)
                    guard let found = classifyTarget(targetWord) else { throw NotOurs() }
                    try setTarget(found)
                    index = targetEnd
                }
                continue
            }
            if folded == "combien" {
                var next = skipSpaces(index)
                let (de, deEnd) = readWord(next)
                if Self.fold(de) == "de" || Self.fold(de) == "d" {
                    next = skipSpaces(deEnd)
                    if next < chars.count, chars[next] == "'" { next = skipSpaces(next + 1) }
                    let (targetWord, targetEnd) = readWord(next)
                    if let found = classifyTarget(targetWord) {
                        try setTarget(found)
                        index = targetEnd
                    } else {
                        index = deEnd
                    }
                }
                continue
            }
            if tokens.isEmpty, target == nil, softTarget == nil, let leading = Self.leadingTargets[folded] {
                softTarget = leading
                continue
            }
            if Self.connectors.contains(folded) { tokens.append(.connector); continue }
            if folded == "entre" || folded == "between" { tokens.append(.between); continue }
            if folded == "et" || folded == "and" { tokens.append(.and); continue }
            if folded == "x" || folded == "fois" || folded == "times" { tokens.append(.op("*")); continue }
            if Self.fillers.contains(folded) { continue }
            throw NotOurs()
        }

        let quantities = tokens.compactMap { token -> Quantity? in
            if case let .quantity(quantity) = token { return quantity }
            return nil
        }
        guard !quantities.isEmpty else { return nil }
        let workDims: [Dim] = [.size, .rate, .frameCount, .fps]
        if target == nil, let softTarget, quantities.contains(where: { $0.isTimecode || workDims.contains($0.dim) }) {
            target = softTarget
        }
        var isWork = quantities.contains { $0.isTimecode || $0.compound || workDims.contains($0.dim) }
        if let target {
            switch target {
            case let .unit(def): if workDims.contains(def.dim) { isWork = true }
            default: isWork = true
            }
        }
        guard isWork else { return nil }

        // Timecode : les fps sont le contexte, pas un facteur. Tout devient des images.
        var nominal: Double?
        var targetIsTimecode = false
        if case .timecode = target { targetIsTimecode = true }
        if quantities.contains(where: \.isTimecode) || targetIsTimecode {
            let fpsIndices = tokens.indices.filter { position in
                if case let .quantity(quantity) = tokens[position] { return quantity.dim == .fps }
                return false
            }
            guard fpsIndices.count <= 1 else { throw NotOurs() }
            guard let fpsIndex = fpsIndices.first, case let .quantity(fps) = tokens[fpsIndex] else {
                throw Failure(message: Self.missingFPS)
            }
            guard let rate = Self.timecodeRate(fps.typedFPS ?? fps.value) else { throw Failure(message: Self.timecodeFPS) }
            nominal = rate
            tokens.remove(at: fpsIndex)
            if fpsIndex > 0, case .connector = tokens[fpsIndex - 1] { tokens.remove(at: fpsIndex - 1) }
        }

        var context = false
        if let rate = nominal {
            context = true
            for position in tokens.indices {
                guard case var .quantity(quantity) = tokens[position] else { continue }
                if let tc = quantity.timecode {
                    if tc.drop { throw Failure(message: Self.dropFrame) }
                    guard tc.minutes < 60, tc.seconds < 60, Double(tc.frames) < rate else {
                        throw Failure(message: Self.invalidTimecode)
                    }
                    quantity.value = Double((tc.hours * 60 + tc.minutes) * 60 + tc.seconds) * rate + Double(tc.frames)
                    quantity.dim = .frameCount
                } else if quantity.dim == .duration {
                    quantity.value *= rate
                    quantity.dim = .frameCount
                }
                tokens[position] = .quantity(quantity)
            }
        }

        // « entre A et B » : B − A.
        if case .between? = tokens.first {
            guard let andIndex = tokens.firstIndex(where: { if case .and = $0 { return true }; return false }),
                  andIndex > 1, andIndex < tokens.count - 1 else { throw NotOurs() }
            let first = Array(tokens[1..<andIndex])
            let second = Array(tokens[(andIndex + 1)...])
            tokens = [.open] + second + [.close, .op("-"), .open] + first + [.close]
        }
        while case .connector? = tokens.first { tokens.removeFirst() }
        for token in tokens {
            switch token {
            case .between, .and: throw NotOurs()
            default: break
            }
        }
        guard !tokens.isEmpty else { throw NotOurs() }

        let lone = tokens.count == 1 && target == nil && !context
        var parser = Parser(tokens: tokens, targetDim: target?.dim)
        let value = try parser.parse()

        var loneUnit: UnitDef?
        if lone, case let .quantity(quantity) = tokens[0] { loneUnit = quantity.unit }
        let days = quantities.contains(where: \.days)
        let result = try render(value, target: target, nominal: nominal, typed: typed, loneUnit: loneUnit,
                                single: tokens.count == 1, days: days)
        return (result, lone)
    }

    /// Fps acceptés pour un timecode ; 23,976, 29,97 et 59,94 comptent comme 24, 30 et 60 (non-drop).
    static func timecodeRate(_ typed: Double) -> Double? {
        for (written, rate) in [(23.976, 24.0), (23.98, 24.0), (24, 24), (25, 25), (29.97, 30), (30, 30),
                                (48, 48), (50, 50), (59.94, 60), (60, 60)] where abs(typed - written) < 1e-9 {
            return rate
        }
        return nil
    }

    /// Fps comme facteur : 23,976, 29,97 et 59,94 comptent comme 24, 30 et 60 images par seconde de timecode.
    static func nominalFPS(_ typed: Double) -> Double {
        if abs(typed - 23.976) < 1e-9 || abs(typed - 23.98) < 1e-9 { return 24 }
        if abs(typed - 29.97) < 1e-9 { return 30 }
        if abs(typed - 59.94) < 1e-9 { return 60 }
        return typed
    }

    private static func number(_ chars: [Character], _ start: Int) -> (value: Double, end: Int)? {
        var end = start
        while end < chars.count, isDigit(chars[end]) { end += 1 }
        if end + 1 < chars.count, chars[end] == "." || chars[end] == ",", isDigit(chars[end + 1]) {
            end += 1
            while end < chars.count, isDigit(chars[end]) { end += 1 }
        }
        guard end > start, let value = Double(String(chars[start..<end]).replacingOccurrences(of: ",", with: ".")) else { return nil }
        return (value, end)
    }

    /// Deux chiffres exactement à `start`.
    private static func twoDigits(_ chars: [Character], _ start: Int) -> Int? {
        guard start + 1 < chars.count, isDigit(chars[start]), isDigit(chars[start + 1]) else { return nil }
        if start + 2 < chars.count, isDigit(chars[start + 2]) { return nil }
        return Int(String(chars[start...start + 1]))
    }

    /// Une grandeur à `start` : timecode « 01:02:03:04 », durée « 01:02:03 »,
    /// durée composée « 1h32m15s », « 1 h 23 min 20 s », « 1h30 », ou un
    /// nombre suivi d'une unité. nil : unité inconnue (la ligne n'est pas pour ce moteur).
    private func scanQuantity(_ chars: [Character], _ start: Int) throws -> (Quantity, Int)? {
        var end = start
        while end < chars.count, Self.isDigit(chars[end]) { end += 1 }
        if end < chars.count, chars[end] == ":", end - start <= 3, let hours = Int(String(chars[start..<end])),
           let minutes = Self.twoDigits(chars, end + 1), end + 3 < chars.count, chars[end + 3] == ":",
           let seconds = Self.twoDigits(chars, end + 4) {
            let afterSeconds = end + 6
            if afterSeconds < chars.count, [":", ";", "."].contains(chars[afterSeconds]),
               let frames = Self.twoDigits(chars, afterSeconds + 1) {
                var quantity = Quantity(value: 0, dim: .frameCount)
                quantity.timecode = (hours, minutes, seconds, frames, chars[afterSeconds] != ":")
                return (quantity, afterSeconds + 3)
            }
            if afterSeconds < chars.count, chars[afterSeconds] == ":" || chars[afterSeconds] == ";" { return nil }
            guard minutes < 60, seconds < 60 else { throw Failure(message: Self.invalidTimecode) }
            var quantity = Quantity(value: Double((hours * 60 + minutes) * 60 + seconds), dim: .duration)
            quantity.compound = true
            return (quantity, afterSeconds)
        }

        guard let parsed = Self.number(chars, start) else { return nil }
        let (value, numberEnd) = parsed
        var cursor = numberEnd
        while cursor < chars.count, chars[cursor].isWhitespace { cursor += 1 }
        var wordEnd = cursor
        while wordEnd < chars.count, chars[wordEnd].isLetter { wordEnd += 1 }
        if wordEnd > cursor, wordEnd + 1 < chars.count, chars[wordEnd] == "/", chars[wordEnd + 1].isLetter {
            wordEnd += 1
            while wordEnd < chars.count, chars[wordEnd].isLetter { wordEnd += 1 }
        }
        let word = String(chars[cursor..<wordEnd])
        if word.isEmpty { return (Quantity(value: value, dim: .none), numberEnd) }
        let folded = Self.fold(word)
        // Une variable qui tient une durée composée (« d: 1h30 ») revient en
        // secondes marquées « hms » (« jhms » si elle compte des jours).
        if word == "hms" || word == "jhms" {
            var quantity = Quantity(value: value, dim: .duration)
            quantity.compound = true
            quantity.days = word == "jhms"
            return (quantity, wordEnd)
        }

        if let duration = Self.durationUnits[folded] ?? (word == "m" ? Self.durationUnits["min"] : nil) {
            var total = value * duration.def.factor
            var rank = duration.rank
            var days = duration.rank >= 4
            var parts = 1
            var position = wordEnd
            // « 1h30 » : les minutes collées aux heures.
            if duration.def.display == "h", word == "h" || word == "H", position < chars.count, Self.isDigit(chars[position]) {
                var digitsEnd = position
                while digitsEnd < chars.count, Self.isDigit(chars[digitsEnd]) { digitsEnd += 1 }
                let isMinutes = digitsEnd - position <= 2 && (digitsEnd == chars.count || !(chars[digitsEnd].isLetter || chars[digitsEnd] == ":"))
                if isMinutes, let minutes = Double(String(chars[position..<digitsEnd])) {
                    total += minutes * 60
                    parts += 1
                    position = digitsEnd
                    rank = 2
                }
            }
            while true {
                var next = position
                while next < chars.count, chars[next].isWhitespace { next += 1 }
                guard next < chars.count, Self.isDigit(chars[next]), let parsedPart = Self.number(chars, next) else { break }
                let (partValue, partEnd) = parsedPart
                var unitStart = partEnd
                while unitStart < chars.count, chars[unitStart].isWhitespace { unitStart += 1 }
                var unitEnd = unitStart
                while unitEnd < chars.count, chars[unitEnd].isLetter { unitEnd += 1 }
                let partWord = String(chars[unitStart..<unitEnd])
                guard let part = Self.durationUnits[Self.fold(partWord)] ?? (partWord == "m" ? Self.durationUnits["min"] : nil),
                      part.rank < rank, unitEnd == chars.count || chars[unitEnd] != "/" else { break }
                total += partValue * part.def.factor
                rank = part.rank
                if part.rank >= 4 { days = true }
                parts += 1
                position = unitEnd
            }
            // « m » seul est un mètre : une minute seulement dans une durée composée.
            if word == "m", parts == 1 { return nil }
            var quantity = Quantity(value: total, dim: .duration, unit: parts == 1 ? duration.def : nil)
            quantity.compound = parts > 1
            quantity.days = days
            return (quantity, position)
        }
        if Self.fpsNames.contains(folded) {
            guard value > 0 else { throw Failure(message: Self.invalidFPS) }
            var quantity = Quantity(value: Self.nominalFPS(value), dim: .fps, unit: Self.fpsUnit)
            quantity.typedFPS = value
            return (quantity, wordEnd)
        }
        if Self.frameNames.contains(folded) {
            let label = folded.hasPrefix("frame") ? "frames" : "images"
            return (Quantity(value: value, dim: .frameCount, unit: UnitDef(display: label, dim: .frameCount, factor: 1)), wordEnd)
        }
        if let data = Self.dataUnit(word) {
            return (Quantity(value: value * data.factor, dim: data.dim, unit: data), wordEnd)
        }
        // Un mot de liaison (« à », « en », « x ») : le nombre est seul, le mot sera lu ensuite.
        if Self.connectors.contains(folded) || ["en", "in", "to", "et", "and", "x", "fois", "times"].contains(folded)
            || Self.fillers.contains(folded) {
            return (Quantity(value: value, dim: .none), numberEnd)
        }
        return nil
    }

    // MARK: - Analyse

    private struct Parser {
        let tokens: [Token]
        let targetDim: Dim?
        var position = 0

        init(tokens: [Token], targetDim: Dim?) {
            self.tokens = tokens
            self.targetDim = targetDim
        }

        mutating func parse() throws -> Value {
            let value = try connected(depth: 0)
            guard position == tokens.count else { throw NotOurs() }
            return value
        }

        /// « A à B », « A pour B », « A en B » : le plus bas des niveaux.
        private mutating func connected(depth: Int) throws -> Value {
            guard depth < 32 else { throw NotOurs() }
            var left = try sum(depth: depth)
            while position < tokens.count, case .connector = tokens[position] {
                position += 1
                let right = try sum(depth: depth)
                left = try QuantityCalculator.connect(left, right, targetDim: targetDim)
            }
            return left
        }

        private mutating func sum(depth: Int) throws -> Value {
            var left = try product(depth: depth)
            while position < tokens.count, case let .op(op) = tokens[position], op == "+" || op == "-" {
                position += 1
                let right = try product(depth: depth)
                guard left.dim == right.dim else { throw Failure(message: QuantityCalculator.incompatible) }
                left = Value(value: op == "+" ? left.value + right.value : left.value - right.value,
                             dim: left.dim, timecode: left.timecode || right.timecode)
            }
            return left
        }

        private mutating func product(depth: Int) throws -> Value {
            var left = try unary(depth: depth)
            while position < tokens.count, case let .op(op) = tokens[position], op == "*" || op == "/" {
                position += 1
                let right = try unary(depth: depth)
                if op == "*" {
                    left = Value(value: left.value * right.value, dim: left.dim * right.dim,
                                 timecode: (left.timecode && right.dim == .none) || (right.timecode && left.dim == .none))
                } else {
                    try QuantityCalculator.checkDivisor(right)
                    left = Value(value: left.value / right.value, dim: left.dim / right.dim,
                                 timecode: left.timecode && right.dim == .none)
                }
            }
            return left
        }

        private mutating func unary(depth: Int) throws -> Value {
            guard depth < 32 else { throw NotOurs() }
            guard position < tokens.count else { throw NotOurs() }
            if case let .op(op) = tokens[position], op == "-" || op == "+" {
                position += 1
                var value = try unary(depth: depth + 1)
                if op == "-" { value.value = -value.value }
                return value
            }
            return try primary(depth: depth)
        }

        private mutating func primary(depth: Int) throws -> Value {
            guard position < tokens.count else { throw NotOurs() }
            switch tokens[position] {
            case let .quantity(quantity):
                position += 1
                return Value(value: quantity.value, dim: quantity.dim, timecode: quantity.isTimecode)
            case .open:
                position += 1
                let value = try connected(depth: depth + 1)
                guard position < tokens.count, case .close = tokens[position] else { throw NotOurs() }
                position += 1
                return value
            default:
                throw NotOurs()
            }
        }
    }

    private static func checkDivisor(_ divisor: Value) throws {
        guard divisor.value == 0 else { return }
        throw Failure(message: divisor.dim == .rate ? zeroRate : (divisor.dim == .fps ? invalidFPS : zeroDivision))
    }

    /// Le produit ou le quotient qui donne une grandeur connue (la cible d'abord).
    /// Un nombre seul de part ou d'autre (« 2 To à 5 », « 90 min en 3 ») : unités
    /// incompatibles, quel que soit le genre. Le nombre seul se multiplie avec « x » ou « * ».
    private static func connect(_ a: Value, _ b: Value, targetDim: Dim?) throws -> Value {
        if a.dim == .none || b.dim == .none { throw Failure(message: incompatible) }
        let productDims: [Dim] = [.size, .frameCount]
        let quotientDims: [Dim] = [.duration, .rate, .fps]
        var candidates: [(dim: Dim, kind: Int)] = []
        if productDims.contains(a.dim * b.dim) { candidates.append((a.dim * b.dim, 0)) }
        if quotientDims.contains(a.dim / b.dim) { candidates.append((a.dim / b.dim, 1)) }
        if quotientDims.contains(b.dim / a.dim) { candidates.append((b.dim / a.dim, 2)) }
        let chosen = candidates.first(where: { $0.dim == targetDim }) ?? candidates.first
        guard let chosen else { throw Failure(message: incompatible) }
        switch chosen.kind {
        case 0:
            return Value(value: a.value * b.value, dim: chosen.dim)
        case 1:
            try checkDivisor(b)
            return Value(value: a.value / b.value, dim: chosen.dim)
        default:
            try checkDivisor(a)
            return Value(value: b.value / a.value, dim: chosen.dim)
        }
    }

    // MARK: - Écriture

    private static let octetScale: [(String, Double)] = [("o", 1), ("Ko", 1e3), ("Mo", 1e6), ("Go", 1e9), ("To", 1e12), ("Po", 1e15)]
    private static let octetBinaryScale: [(String, Double)] = [("o", 1), ("Kio", 1024), ("Mio", 1_048_576), ("Gio", 1_073_741_824), ("Tio", 1_099_511_627_776)]
    private static let byteScale: [(String, Double)] = [("B", 1), ("kB", 1e3), ("MB", 1e6), ("GB", 1e9), ("TB", 1e12), ("PB", 1e15)]
    private static let byteBinaryScale: [(String, Double)] = [("B", 1), ("KiB", 1024), ("MiB", 1_048_576), ("GiB", 1_073_741_824), ("TiB", 1_099_511_627_776)]
    private static let bitScale: [(String, Double)] = [("bit", 0.125), ("kb", 125), ("Mb", 125_000), ("Gb", 125_000_000), ("Tb", 125_000_000_000)]

    private static func scale(style: Style, binary: Bool) -> [(String, Double)] {
        switch style {
        case .bit: return bitScale
        case .byte: return binary ? byteBinaryScale : byteScale
        default: return binary ? octetBinaryScale : octetScale
        }
    }

    /// La plus grande unité où la valeur vaut au moins 1.
    private static func scaled(_ value: Double, in scale: [(String, Double)]) -> (Double, String) {
        var chosen = scale[0]
        for entry in scale where abs(value) >= entry.1 { chosen = entry }
        return (value / chosen.1, chosen.0)
    }

    /// `single` : un seul terme (« 01:00:00:00 à 25 fps » s'écrit en images, une somme de timecodes en timecode).
    /// `days` : des jours écrits dans la ligne ; sinon une durée reste en heures (« 42 h 30 min »).
    private func render(_ value: Value, target: Target?, nominal: Double?, typed: [UnitDef], loneUnit: UnitDef?,
                        single: Bool, days: Bool) throws -> Result {
        func durationResult(_ seconds: Double) throws -> Result {
            Result(display: try Self.durationText(seconds, days: days, style: style), numericValue: seconds,
                   unitHint: days ? "jhms" : "hms")
        }
        guard value.value.isFinite else { throw Failure(message: Self.tooLarge) }
        var amount = value.value
        var dim = value.dim
        // Avec des fps de timecode, images et durées se convertissent pour la cible.
        if let rate = nominal, let target {
            if target.dim == .duration, dim == .frameCount { amount /= rate; dim = .duration }
        }
        guard dim.isKnown else { throw Failure(message: Self.incompatible) }

        let sizeStyle: Style = typed.contains { $0.style == .octet } ? .octet : (typed.contains { $0.style == .byte } ? .byte : .octet)
        let binary = typed.contains { $0.binary }

        func unitResult(_ number: Double, _ display: String) -> Result {
            Result(display: "\(NumberText.format(number, style: style)) \(display)", numericValue: number, unitHint: display)
        }

        if let target {
            guard target.dim == dim else { throw Failure(message: Self.incompatible) }
            switch target {
            case let .unit(def):
                return unitResult(amount / def.factor, def.display)
            case .duration:
                return try durationResult(amount)
            case .timecode:
                guard let rate = nominal else { throw Failure(message: Self.missingFPS) }
                return Result(display: try Self.timecodeText(amount, rate: rate), numericValue: amount, unitHint: "images")
            case let .frames(label):
                return unitResult(amount, label)
            case .size:
                let (number, unit) = Self.scaled(amount, in: Self.scale(style: sizeStyle, binary: binary))
                return unitResult(number, unit)
            case .rate:
                let (number, unit) = Self.scaled(amount, in: Self.scale(style: rateStyle(typed, sizeStyle), binary: binary))
                return unitResult(number, unit + "/s")
            }
        }

        if let loneUnit, loneUnit.dim == dim {
            return unitResult(amount / loneUnit.factor, loneUnit.display)
        }
        switch dim {
        case .frameCount:
            if value.timecode, !single, let rate = nominal {
                return Result(display: try Self.timecodeText(amount, rate: rate), numericValue: amount, unitHint: "images")
            }
            return unitResult(amount, "images")
        case .duration:
            return try durationResult(amount)
        case .size:
            let (number, unit) = Self.scaled(amount, in: Self.scale(style: sizeStyle, binary: binary))
            return unitResult(number, unit)
        case .rate:
            let (number, unit) = Self.scaled(amount, in: Self.scale(style: rateStyle(typed, sizeStyle), binary: binary))
            return unitResult(number, unit + "/s")
        case .fps:
            return unitResult(amount, "fps")
        default:
            return Result(display: NumberText.format(amount, style: style), numericValue: amount, unitHint: nil)
        }
    }

    /// Débit écrit comme le premier débit tapé ; sans débit tapé, en octets comme la taille.
    private func rateStyle(_ typed: [UnitDef], _ sizeStyle: Style) -> Style {
        typed.first(where: { $0.dim == .rate })?.style ?? sizeStyle
    }

    /// « 1 h 23 min 20 s », « 42 h 30 min », « 41.6667 s » ; « 2 j 3 h » seulement
    /// avec `days` (des jours ou des semaines écrits dans la ligne).
    static func durationText(_ seconds: Double, days allowDays: Bool = false, style: NumberStyle = .dot) throws -> String {
        guard seconds.isFinite else { throw Failure(message: tooLarge) }
        if abs(seconds) >= 1e15 { return "\(NumberText.format(seconds, style: style)) s" }
        let rounded = (abs(seconds) * 10000 + 0.5).rounded(.down) / 10000
        if rounded == 0 { return "0 s" }
        var whole = Int64(rounded.rounded(.down))
        let fraction = rounded - Double(whole)
        let days = allowDays ? whole / 86400 : 0
        if allowDays { whole %= 86400 }
        let hours = whole / 3600; whole %= 3600
        let minutes = whole / 60
        let secs = Double(whole % 60) + fraction
        var parts: [String] = []
        if days > 0 { parts.append("\(NumberText.format(Double(days), style: style)) j") }
        if hours > 0 { parts.append("\(NumberText.format(Double(hours), style: style)) h") }
        if minutes > 0 { parts.append("\(minutes) min") }
        if secs > 0 { parts.append("\(NumberText.format(secs, style: style)) s") }
        return (seconds < 0 ? "-" : "") + parts.joined(separator: " ")
    }

    /// « 01:32:15:00 » : images entières à `rate` images par seconde de timecode.
    static func timecodeText(_ frames: Double, rate: Double) throws -> String {
        guard frames.isFinite, abs(frames) < 1e15 else { throw Failure(message: tooLarge) }
        let whole = (abs(frames) + 0.5).rounded(.down)
        guard abs(abs(frames) - whole) < 1e-6 else { throw Failure(message: notWholeFrames) }
        let perSecond = Int64(rate)
        var total = Int64(whole)
        let ff = total % perSecond; total /= perSecond
        let ss = total % 60; total /= 60
        let mm = total % 60
        let hh = total / 60
        func two(_ value: Int64) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return (frames < 0 && whole > 0 ? "-" : "") + "\(two(hh)):\(two(mm)):\(two(ss)):\(two(ff))"
    }

    // MARK: - Motifs

    /// Motifs compilés une fois (une note longue relit chaque ligne à chaque frappe).
    private static let compiled: [String: NSRegularExpression] = Dictionary(uniqueKeysWithValues: [
        untilPattern, inPattern, agoPattern, textDatePattern, numericDatePattern, addVATPattern, removeVATPattern, vatOnPattern
    ].map { ($0, try! NSRegularExpression(pattern: $0)) })

    /// Groupes du motif sur tout le texte ("" pour un groupe absent), nil sans correspondance.
    private static func groups(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = compiled[pattern] else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.range.location == 0, match.range.length == ns.length else { return nil }
        return (0..<match.numberOfRanges).map { index in
            let range = match.range(at: index)
            return range.location == NSNotFound ? "" : ns.substring(with: range)
        }
    }
}

/// Réglages des calculs : le taux de TVA (21 % par défaut, décision 12 du
/// 21 décembre 2026). Même clé sur Mac et iOS ; Android : AppSettings.vatRate.
enum MathSettings {
    static let vatRateKey = "mathVATRate"
    static let defaultVATRate = 21.0

    /// Taux enregistré, ou 21 % s'il manque ou sort de 0–100 %.
    static var vatRate: Double {
        guard let stored = UserDefaults.standard.object(forKey: vatRateKey) as? NSNumber else { return defaultVATRate }
        return sanitized(stored.doubleValue)
    }

    static func sanitized(_ rate: Double) -> Double {
        rate.isFinite && rate >= 0 && rate <= 100 ? rate : defaultVATRate
    }

    /// Un taux tapé dans les réglages (« 21 », « 5,5 », « 6 % ») ; nil hors de 0–100 %.
    static func parse(_ text: String) -> Double? {
        var cleaned = text.trimmingCharacters(in: .whitespaces)
        if cleaned.hasSuffix("%") { cleaned.removeLast() }
        guard let rate = Double(cleaned.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")),
              rate.isFinite, rate >= 0, rate <= 100 else { return nil }
        return rate
    }

    /// Le taux dans l'écriture du système (« 5,5 » en français).
    static func text(_ rate: Double) -> String {
        NumberText.format(sanitized(rate), style: .system)
    }

    /// La validation du champ (Entrée ou sortie) : un taux valable est gardé
    /// et réécrit proprement ; sinon le taux enregistré reste et le champ y revient.
    static func commit(_ text: String, current: Double) -> (rate: Double, text: String, rejected: Bool) {
        guard let parsed = parse(text) else {
            let kept = sanitized(current)
            return (kept, NumberText.format(kept, style: .system), true)
        }
        return (parsed, NumberText.format(parsed, style: .system), false)
    }

    /// Texte d'aide des réglages, le même sur Mac, iOS et Android.
    static let help = "Le taux que la barre ⌘K écrit dans une nouvelle ligne de TVA : « 100 HT en TTC (6 %) ». Une ligne sans taux écrit se calcule toujours à 21 %, sur tous les appareils ; changer ce réglage ne modifie pas les lignes déjà écrites. De 0 à 100 %. Les nombres des résultats suivent la langue du système : « 148,5 Go » en français, « 148.5 Go » en anglais."
}
