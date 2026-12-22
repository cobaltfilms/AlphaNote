import Foundation

/// Journal local des demandes ⌘K (décision 13 du 21 décembre 2026, lot F).
///
/// Coupé par défaut. Activé dans Réglages › IA, il note chaque demande ⌘K
/// faite depuis une note hors coffre : le texte, ce que la règle en a fait, et
/// ce que l'utilisateur a choisi ensuite (Appliquer, Annuler). Pour mesurer les
/// règles sur de vraies phrases, que Paul exporte et donne.
///
/// Le fichier vit dans le dossier privé de l'app (`Application Support/
/// AlphaNote/command-journal.json`, jamais le dossier de base choisi, qui peut
/// être synchronisé), exclu des sauvegardes : jamais dans la base des notes,
/// jamais synchronisé, jamais envoyé. 5 000 entrées au plus (les plus
/// anciennes partent) ; coupé tout seul 21 jours après son activation. Même
/// forme qu'Android (ai/CommandJournal.kt), docs/vectors/command-journal-v1.json.
@MainActor
final class CommandJournal {
    static let shared = CommandJournal()

    nonisolated static let enabledKey = "commandJournalEnabled"
    nonisolated static let enabledAtKey = "commandJournalEnabledAt"
    nonisolated static let autoOffKey = "commandJournalAutoOff"
    nonisolated static let fileName = "command-journal.json"
    nonisolated static let maxEntries = 5_000
    nonisolated static let autoOffDays = 21
    nonisolated static let format = "alphanote-command-journal"

    nonisolated static let settingHelp = "Tes demandes ⌘K restent sur cet appareil : jamais synchronisées ni envoyées. Coupé tout seul après 21 jours."
    nonisolated static let autoOffNotice = "Journal coupé tout seul après 21 jours : exporte-le ou efface-le."

    enum Outcome: String, Codable, Sendable {
        case rule, inbox, asks, writing, cancelled
    }

    enum FollowUp: String, Codable, Sendable {
        case appliquer, annuler
    }

    struct Suggestion: Codable, Equatable, Sendable {
        var mode: String
        var source: String
    }

    struct Entry: Codable, Equatable, Sendable {
        var id: String
        var at: String
        var text: String
        var outcome: Outcome
        var rule: String?
        var wrote: Bool
        var suggestion: Suggestion?
        var then: [FollowUp]

        init(id: String, at: String, text: String, outcome: Outcome, rule: String?, wrote: Bool,
             suggestion: Suggestion?, then: [FollowUp] = []) {
            self.id = id; self.at = at; self.text = text; self.outcome = outcome
            self.rule = rule; self.wrote = wrote; self.suggestion = suggestion; self.then = then
        }

        enum CodingKeys: String, CodingKey { case id, at, text, outcome, rule, wrote, suggestion, then }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            at = try c.decode(String.self, forKey: .at)
            text = try c.decode(String.self, forKey: .text)
            outcome = try c.decode(Outcome.self, forKey: .outcome)
            rule = try c.decodeIfPresent(String.self, forKey: .rule)
            wrote = try c.decodeIfPresent(Bool.self, forKey: .wrote) ?? false
            suggestion = try c.decodeIfPresent(Suggestion.self, forKey: .suggestion)
            then = try c.decodeIfPresent([FollowUp].self, forKey: .then) ?? []
        }

        /// Les clés vides sont écrites (null) : le fichier se lit sans deviner.
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(at, forKey: .at)
            try c.encode(text, forKey: .text)
            try c.encode(outcome, forKey: .outcome)
            if let rule { try c.encode(rule, forKey: .rule) } else { try c.encodeNil(forKey: .rule) }
            try c.encode(wrote, forKey: .wrote)
            if let suggestion { try c.encode(suggestion, forKey: .suggestion) } else { try c.encodeNil(forKey: .suggestion) }
            try c.encode(then, forKey: .then)
        }
    }

    struct Document: Codable, Equatable, Sendable {
        var format: String = CommandJournal.format
        var version: Int = 1
        var platform: String
        var exportedAt: String?
        var entries: [Entry]
    }

    nonisolated static var platform: String {
        #if os(iOS)
        "iOS"
        #else
        "macOS"
        #endif
    }

    private let directory: URL
    private let defaults: UserDefaults
    private let now: () -> Date
    private var cache: [Entry]?

    init(directory: URL = URL(fileURLWithPath: DatabaseManager.defaultDatabaseDirectoryPath(), isDirectory: true),
         defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.defaults = defaults
        self.now = now
    }

    var fileURL: URL { directory.appendingPathComponent(Self.fileName) }

    // MARK: Réglage

    /// Actif, et pas encore arrivé au bout de ses 21 jours (sinon il se coupe ici).
    var isEnabled: Bool {
        guard defaults.bool(forKey: Self.enabledKey) else { return false }
        // Date d'activation absente ou illisible : coupé (même règle qu'Android).
        let since = (defaults.object(forKey: Self.enabledAtKey) as? Double).map(Date.init(timeIntervalSince1970:))
        if since.map({ Self.isExpired(enabledAt: $0, now: now()) }) ?? true {
            defaults.set(false, forKey: Self.enabledKey)
            defaults.set(true, forKey: Self.autoOffKey)
            return false
        }
        return true
    }

    func setEnabled(_ on: Bool) {
        defaults.set(on, forKey: Self.enabledKey)
        if on {
            defaults.set(now().timeIntervalSince1970, forKey: Self.enabledAtKey)
            defaults.set(false, forKey: Self.autoOffKey)
        }
    }

    /// La ligne à montrer après l'arrêt automatique ; nil sinon.
    var notice: String? {
        _ = isEnabled // l'arrêt se constate aussi à l'ouverture des réglages
        return defaults.bool(forKey: Self.autoOffKey) ? Self.autoOffNotice : nil
    }

    nonisolated static func isExpired(enabledAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(enabledAt) >= TimeInterval(autoOffDays * 86_400)
    }

    // MARK: Entrées

    var entries: [Entry] {
        if let cache { return cache }
        var read: [Entry] = []
        if let data = try? Data(contentsOf: fileURL) {
            if let document = try? JSONDecoder().decode(Document.self, from: data) {
                read = document.entries
            } else {
                // Illisible (abîmé, autre version) : jamais écrasé, mis de côté.
                setAside()
            }
        }
        cache = read
        return read
    }

    var backupURL: URL { directory.appendingPathComponent(Self.fileName + ".bak") }

    private func setAside() {
        try? FileManager.default.removeItem(at: backupURL)
        do {
            try FileManager.default.moveItem(at: fileURL, to: backupURL)
            NSLog("AlphaNote — journal ⌘K illisible : mis de côté (\(backupURL.lastPathComponent)).")
        } catch {
            NSLog("AlphaNote — journal ⌘K illisible et impossible à mettre de côté : il n'est plus écrit.")
            unwritable = true
        }
    }

    /// Le fichier illisible n'a pas pu être mis de côté : rien ne l'écrase.
    private var unwritable = false

    var count: Int { entries.count }

    /// Note une demande ; rend son identifiant (nil : journal coupé, demande
    /// vide, ou note du coffre — jamais notée).
    @discardableResult
    func record(_ text: String, outcome: Outcome, rule: String?, wrote: Bool,
                suggestion: Suggestion? = nil, fromVault: Bool) -> String? {
        guard !fromVault, isEnabled else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let id = UUID().uuidString.lowercased()
        var all = entries
        all.append(Entry(id: id, at: Self.timestamp(now()), text: trimmed, outcome: outcome, rule: rule,
                         wrote: wrote, suggestion: suggestion))
        if all.count > Self.maxEntries { all.removeFirst(all.count - Self.maxEntries) }
        save(all)
        return id
    }

    /// Ce que l'utilisateur a choisi ensuite pour la demande `id`.
    func mark(_ id: String?, _ followUp: FollowUp) {
        guard let id, isEnabled else { return }
        var all = entries
        guard let index = all.lastIndex(where: { $0.id == id }) else { return }
        all[index].then.append(followUp)
        save(all)
    }

    func clear() {
        cache = []
        unwritable = false
        try? FileManager.default.removeItem(at: fileURL)
        try? FileManager.default.removeItem(at: backupURL)
        defaults.set(false, forKey: Self.autoOffKey)
    }

    /// Le fichier à exporter (le même, avec l'heure de l'export).
    func exportData() -> Data {
        let document = Document(platform: Self.platform, exportedAt: Self.timestamp(now()), entries: entries)
        return (try? Self.encoder.encode(document)) ?? Data()
    }

    var exportFileName: String {
        let day = String(Self.timestamp(now()).prefix(10))
        return "alphanote-demandes-\(Self.platform)-\(day).json"
    }

    private func save(_ all: [Entry]) {
        cache = all
        guard !unwritable else { return }
        let document = Document(platform: Self.platform, entries: all)
        guard let data = try? Self.encoder.encode(document) else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            #if os(iOS)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtection])
            #else
            try data.write(to: fileURL, options: .atomic)
            #endif
            var url = fileURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        } catch {
            NSLog("AlphaNote — journal ⌘K : écriture impossible (\(error.localizedDescription)).")
        }
    }

    nonisolated static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    nonisolated static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }
}
