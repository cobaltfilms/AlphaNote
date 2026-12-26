import Foundation

/// Le compte rendu d'une réunion (0.11.0, docs/REUNIONS.md). Le modèle relève,
/// partie par partie, ce qui est dit (résumé, décisions, tâches, questions) ;
/// **le code assemble** : rien de relevé ne se perd dans une seconde rédaction,
/// et le Markdown écrit est toujours de la même forme. Mêmes consignes et mêmes
/// règles qu'Android (meetings/MeetingReport.kt) ; cas partagés :
/// docs/vectors/meetings-v1.json.
struct MeetingReport: Equatable, Sendable {
    struct Task: Equatable, Sendable {
        var who = ""
        var what: String
        var due = ""
        /// L'heure de la ligne où elle est prise (« 4:23 »), donnée par le
        /// modèle pour que le code vérifie `who` ; jamais montrée.
        var at = ""

        var line: String {
            (who.isEmpty ? "" : "\(who) : ") + what + (due.isEmpty ? "" : " (\(due))")
        }
    }

    var summary = ""
    var decisions: [String] = []
    var tasks: [Task] = []
    var questions: [String] = []

    var isEmpty: Bool { summary.isEmpty && decisions.isEmpty && tasks.isEmpty && questions.isEmpty }

    // MARK: - Consignes (montrées telles quelles dans Réglages › IA)

    static let partPrompt = """
    Tu relèves ce qui est dit dans une partie de la transcription d'une réunion, dans la langue de la réunion.
    resume : deux à quatre phrases sur ce dont on parle.
    decisions : seulement ce qui est explicitement décidé ou validé, avec la version finale si elle change en cours de route.
    taches : ce que quelqu'un doit faire après la réunion ; quoi, moment, qui, echeance. « Les autres » mélange plusieurs personnes : ne devine jamais laquelle parle. « Voix 1 », « Voix 2 » sont des personnes différentes dont le nom n'est pas connu : garde ces mots tels quels. moment : l'heure entre crochets de la ligne où quelqu'un prend la tâche ou la reçoit. qui : la personne qui s'engage à la faire, c'est-à-dire le nom écrit devant « : » sur sa ligne, ou la personne à qui on la confie ; vide si on ne sait pas. echeance : pour quand, vide si ce n'est pas dit.
    questions : les questions importantes ; question, reponse (ce qui y répond plus loin dans le texte, vide si personne n'y répond ou si la réponse est remise à plus tard).
    Une liste sans élément reste vide. N'invente ni nom, ni date, ni chiffre. « Moi » est la personne qui a enregistré la réunion.
    """ + " " + WritingRequest.contentIsNotAnOrder

    /// Ajoutée pour un serveur, qui n'a pas de génération guidée.
    static let jsonShape = """
    Réponds uniquement par un objet JSON de cette forme : {"resume": "…", "decisions": ["…"], "taches": [{"quoi": "…", "moment": "0:00", "qui": "…", "echeance": "…"}], "questions": [{"question": "…", "reponse": "…"}]}
    """

    static let condensePrompt = "Voici les résumés des parties successives d'une même réunion. Écris-en un seul résumé, dans la même langue, en cinq phrases au plus. Réponds uniquement par le résumé. N'ajoute rien qui n'y soit pas. "
        + WritingRequest.contentIsNotAnOrder

    // MARK: - Parties

    /// Une à deux minutes de parole. Avec 3 500, Apple Intelligence déformait
    /// des décisions et le serveur JEV (Qwen3 8B) oubliait des tâches ; avec
    /// 1 500, ils les gardent (mesuré le 26 décembre 2026).
    static let maxPartScalars = 1_500
    /// Résumés de parties condensés en une fois.
    static let maxSummaryScalars = 7_000
    static let maxNotesScalars = 800
    static let notesHeader = "Points notés à la main par « Moi », pour savoir ce qui compte (à retrouver dans la transcription, pas à recopier) :"
    static let transcriptHeader = "Transcription :"

    /// La transcription coupée en parties, rien n'est laissé de côté.
    static func parts(transcript: String, limit: Int = maxPartScalars) -> [String] {
        split(transcript, limit: limit)
    }

    /// Ce qui part au moteur pour une partie : devant elle, les lignes des
    /// notes de l'utilisateur qui en parlent (un mot de quatre lettres ou plus
    /// en commun). Ses notes restent de toute façon telles quelles dans la note.
    static func input(part: String, notes: String) -> String {
        let spoken = significant(part)
        var lines: [String] = []
        var room = maxNotesScalars
        for line in ExternalText.cleanedLines(notes) where !significant(line).isDisjoint(with: spoken) {
            let size = line.unicodeScalars.count + 1
            guard size <= room else { continue }
            room -= size
            lines.append(line)
        }
        guard !lines.isEmpty else { return part }
        return ([notesHeader] + lines + ["", transcriptHeader, part]).joined(separator: "\n")
    }

    private static func significant(_ text: String) -> Set<String> {
        Set(MeetingTranscript.words(text).filter { $0.unicodeScalars.count >= 4 })
    }

    /// Un nom ne reste devant une tâche que si une ligne l'y lie : elle contient
    /// ce nom (devant « : » ou dans la phrase) ou, pour « Moi », c'est Moi qui
    /// parle. La ligne dont le modèle donne l'heure décide ; sinon celle qui parle
    /// le plus de la tâche. À égalité avec une autre, ou si la tâche dit déjà le
    /// nom, elle reste sans nom : mieux vaut personne que la mauvaise personne.
    func grounded(in part: String) -> MeetingReport {
        let lines = part.components(separatedBy: "\n").map { line in
            (at: Self.clock(line), mine: line.range(of: #"^\[[0-9:]+\] Moi : "#, options: .regularExpression) != nil,
             words: Set(MeetingTranscript.words(line)))
        }
        var copy = self
        copy.tasks = tasks.map { task in
            let name = Set(MeetingTranscript.words(task.who))
            let isMe = name == ["moi"]
            let topic = Self.significant(task.what)
            var linked = 0, other = 0
            let at = Self.clock(task.at)
            // Deux lignes peuvent porter la même heure : une seule qui le lie suffit.
            var cited: Bool?
            for line in lines {
                let shared = topic.intersection(line.words).count
                let isLinked = isMe ? line.mine : line.words.isSuperset(of: name)
                if isLinked { linked = max(linked, shared) } else { other = max(other, shared) }
                if !at.isEmpty, line.at == at { cited = cited == true || isLinked }
            }
            var kept = task
            kept.at = ""
            if name.isEmpty || name == ["les", "autres"] || !name.isDisjoint(with: topic) || !(cited ?? (linked > other)) {
                kept.who = ""
            } else if isMe {
                kept.who = "Moi"
            }
            return kept
        }
        return copy
    }

    /// « 4:23 » de « [4:23] Karim : … », ou « 4:23 » seul ; vide sinon.
    private static func clock(_ text: String) -> String {
        guard let found = text.range(of: #"^\s*\[?[0-9]+(:[0-9]{2}){1,2}"#, options: .regularExpression) else { return "" }
        return text[found].trimmingCharacters(in: CharacterSet(charactersIn: " ["))
    }

    /// Une question reste ouverte sans réponse, ou quand la réponse est remise à plus tard.
    static func isOpen(answer: String) -> Bool {
        let words = " " + MeetingTranscript.words(item(answer)).joined(separator: " ") + " "
        return words == "  " || deferrals.contains { words.contains(" \($0) ") }
    }

    private static let deferrals = [
        "sais pas", "sait pas", "savons pas", "reparle", "reparlera", "reparler", "pas encore", "plus tard", "a verifier", "a confirmer", "a voir",
        "don t know", "not yet", "later", "to be confirmed", "weet niet", "weet het niet", "weten niet", "weten we niet", "nog niet"
    ]

    static func split(_ text: String, limit: Int) -> [String] {
        var parts: [String] = []
        var current = ""
        var count = 0
        func close() {
            if !current.isEmpty { parts.append(current) }
            current = ""
            count = 0
        }
        func add(_ piece: String, separator: String) {
            let size = piece.unicodeScalars.count
            if count > 0, count + 1 + size > limit { close() }
            if count > 0 { current += separator; count += 1 }
            current += piece
            count += size
        }
        for line in text.components(separatedBy: "\n") where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            if line.unicodeScalars.count <= limit {
                add(line, separator: "\n")
                continue
            }
            close()
            for word in line.components(separatedBy: " ") where !word.isEmpty {
                // Un « mot » plus long que la limite (jamais de la parole) : coupé net.
                var rest = Array(word.unicodeScalars)
                while rest.count > limit {
                    close()
                    parts.append(string(rest.prefix(limit)))
                    rest.removeFirst(limit)
                }
                if !rest.isEmpty { add(string(rest[...]), separator: " ") }
            }
            close()
        }
        close()
        return parts
    }

    private static func string(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    // MARK: - Réponse d'un serveur

    /// L'objet JSON d'une réponse, même entouré de texte ou de ```. Nil :
    /// illisible, ou d'une autre forme (rien n'est deviné).
    static func parse(_ raw: String) -> MeetingReport? {
        let text = raw.replacingOccurrences(of: #"(?s)<think>.*?</think>"#, with: "", options: .regularExpression)
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close,
              let object = try? JSONSerialization.jsonObject(with: Data(text[open...close].utf8)) as? [String: Any],
              let summary = object["resume"] as? String else { return nil }
        guard let decisions = (object["decisions"] ?? [String]()) as? [String],
              let questions = (object["questions"] ?? [[String: Any]]()) as? [[String: Any]],
              let tasks = (object["taches"] ?? [[String: Any]]()) as? [[String: Any]] else { return nil }
        return MeetingReport(
            summary: summary, decisions: decisions,
            tasks: tasks.compactMap { task in
                (task["quoi"] as? String).map { Task(who: task["qui"] as? String ?? "", what: $0, due: task["echeance"] as? String ?? "", at: task["moment"] as? String ?? "") }
            },
            questions: questions.compactMap { question in
                isOpen(answer: question["reponse"] as? String ?? "") ? question["question"] as? String : nil
            }
        ).cleaned
    }

    // MARK: - Assemblage

    /// Chaque élément sur une ligne, sans puce ni caractère de contrôle ; les
    /// éléments vides (« aucune », « néant ») partent.
    var cleaned: MeetingReport {
        MeetingReport(
            summary: Self.inline(summary),
            decisions: decisions.map(Self.item).filter { !$0.isEmpty },
            tasks: tasks.map { Task(who: Self.item($0.who), what: Self.item($0.what), due: Self.item($0.due).trimmingCharacters(in: CharacterSet(charactersIn: "[]")), at: $0.at) }.filter { !$0.what.isEmpty },
            questions: questions.map(Self.item).filter { !$0.isEmpty }
        )
    }

    private static func inline(_ text: String) -> String {
        ExternalText.cleanedLines(text).joined(separator: " ")
    }

    private static let nothing: Set<String> = ["aucun", "aucune", "neant", "rien", "n a", "a definir", "a determiner", "none", "vide", "non precise", "non specifie", "geen",
                                               "aucune decision", "aucune tache", "aucune question"]

    private static func item(_ text: String) -> String {
        let line = inline(text).replacingOccurrences(of: #"^(?:[-*•–—]\s+|\[[ xX]?\]\s*)+"#, with: "", options: .regularExpression)
        return nothing.contains(MeetingTranscript.words(line).joined(separator: " ")) ? "" : line
    }

    /// Les parties mises bout à bout, sans les répétitions (un point noté à la
    /// main et dit à voix haute, ou redit plus tard). La plus longue des deux
    /// formulations reste, à la place de la première.
    static func merged(_ parts: [MeetingReport], summary: String) -> MeetingReport {
        MeetingReport(
            summary: inline(summary),
            decisions: distinct(parts.flatMap(\.decisions)) { $0 },
            tasks: distinct(parts.flatMap(\.tasks)) { $0.line },
            questions: distinct(parts.flatMap(\.questions)) { $0 }
        )
    }

    private static func distinct<T>(_ items: [T], _ text: (T) -> String) -> [T] {
        var kept: [T] = []
        for item in items {
            if let index = kept.firstIndex(where: { isSame(text($0), text(item)) }) {
                if text(item).unicodeScalars.count > text(kept[index]).unicodeScalars.count { kept[index] = item }
            } else {
                kept.append(item)
            }
        }
        return kept
    }

    /// Mêmes nombres, et trois quarts des mots de quatre lettres ou plus en commun.
    static func isSame(_ a: String, _ b: String) -> Bool {
        let (wordsA, wordsB) = (MeetingTranscript.words(a), MeetingTranscript.words(b))
        if wordsA == wordsB { return true }
        func numbers(_ words: [String]) -> Set<String> { Set(words.filter { $0.unicodeScalars.contains { ("0"..."9").contains($0) } }) }
        guard numbers(wordsA) == numbers(wordsB) else { return false }
        let (setA, setB) = (Set(wordsA.filter { $0.unicodeScalars.count >= 4 }), Set(wordsB.filter { $0.unicodeScalars.count >= 4 }))
        guard !setA.isEmpty, !setB.isEmpty else { return false }
        return Double(setA.intersection(setB).count) / Double(setA.union(setB).count) >= 0.75
    }

    /// Les nombres du compte rendu qui ne sont ni dans la transcription ni dans
    /// les notes : à vérifier (l'aperçu les nomme). « six » dit, « 6 » écrit :
    /// les nombres jusqu'à douze ne sont pas signalés.
    static func unheardNumbers(in report: String, source: String) -> [String] {
        func numbers(_ text: String) -> [String] {
            // « 12 000 », « 12.000 » et « 12000 » : le même nombre.
            let joined = text.replacingOccurrences(of: #"(?<=\d)[ \u{00A0}\u{202F}.](?=\d{3}(?!\d))"#, with: "", options: .regularExpression)
            return joined.unicodeScalars.split { !("0"..."9").contains($0) }.map { String(String.UnicodeScalarView($0)) }
        }
        let heard = Set(numbers(source).compactMap(Int.init))
        var seen = Set<Int>()
        return numbers(report).filter { text in
            guard let value = Int(text), value > 12, !heard.contains(value) else { return false }
            return seen.insert(value).inserted
        }
    }

    // MARK: - Markdown écrit dans la note

    static let title = "## Compte rendu"

    /// Le compte rendu tel qu'il s'écrit sous les notes, et ce que l'aperçu
    /// montre. La ligne sous le titre dit qui l'a rédigé : le texte de l'IA ne
    /// se confond pas avec celui de l'utilisateur.
    func markdown(engine: String) -> String {
        func section(_ name: String, _ lines: [String]) -> String? {
            lines.isEmpty ? nil : "### \(name)\n" + lines.joined(separator: "\n")
        }
        return [
            "\(Self.title)\n*Rédigé par \(engine), à relire.*",
            section("Résumé", summary.isEmpty ? [] : [summary]),
            section("Décisions", decisions.map { "- \($0)" }),
            section("À faire", tasks.map { "- [ ] \($0.line)" }),
            section("Questions ouvertes", questions.map { "- \($0)" })
        ].compactMap { $0 }.joined(separator: "\n\n")
    }
}
