import Foundation
import GRDB

final class DatabaseManager {
    static let shared = DatabaseManager()
    static let databaseLocationUserDefaultsKey = "databaseLocation"
    static let defaultDatabaseFilename = "alphanote.sqlite"
    static let legacyDatabaseFilenames = [
        "alph note.sqlite",
        "AlphaNote.sqlite",
        "note.sqlite"
    ]

    private var dbQueue: DatabaseQueue?
    private let defaults: UserDefaults
    /// Dossier par défaut de la base (un dossier temporaire dans les tests).
    private let defaultDirectory: URL

    /// Ce qui n'a pas pu s'ouvrir au lancement. Nil : la base choisie est ouverte.
    enum SetupProblem: Equatable {
        /// Le dossier choisi ne s'ouvre pas (disque ou partage pas encore
        /// monté…) : la base du dossier par défaut sert pour cette session
        /// seulement. Le réglage est gardé pour le lancement suivant.
        case usingDefaultFolder(configured: URL)
        /// Aucune base ne s'ouvre (fichier abîmé, droits…) : base vide en
        /// mémoire, rien de la session n'est gardé. Le fichier n'est pas touché.
        case temporary(file: URL)
    }

    /// Dit au lancement (alerte) et dans Réglages › Avancé.
    private(set) var setupProblem: SetupProblem?

    /// Fichier réellement ouvert. Nil : base en mémoire (ou pas encore ouverte).
    private(set) var openedFileURL: URL?

    /// La base est une base de secours en mémoire : ni synchro, ni Wi-Fi, ni
    /// rappels ou minuteurs recalculés d'après elle (elle est vide, ce qui
    /// effacerait ceux des vraies notes).
    var isTemporary: Bool {
        if case .temporary = setupProblem { return true }
        return false
    }

    /// La base ouverte est celle que l'utilisateur a choisie. Faux pendant un
    /// repli (dossier par défaut ou base en mémoire) : ses notes ne sont pas
    /// toutes les vraies notes, alors rien n'est retiré d'après elle (rappels
    /// en attente, minuteurs en marche des notes absentes).
    var isChosenDatabaseOpen: Bool {
        setupProblem == nil
    }

    /// Message affiché dans Réglages › Avancé.
    var setupErrorMessage: String? {
        switch setupProblem {
        case nil:
            return nil
        case let .usingDefaultFolder(configured):
            return "Impossible d'ouvrir la base dans « \(configured.path) ». Pour cette session, AlphaNote utilise le dossier par défaut ; le dossier choisi resservira au prochain lancement."
        case let .temporary(file):
            return "Impossible d'ouvrir la base de données « \(file.path) » (le fichier n'a pas été modifié) : les notes de cette session ne seront pas conservées, et la synchronisation est arrêtée."
        }
    }

    /// Notes renumérotées à l'ouverture parce que leur UUID n'était pas valide
    /// (voir `quarantineInvalidNoteUUIDs`). Vide en temps normal.
    private(set) var quarantinedNotes: [QuarantinedNote] = []

    struct QuarantinedNote: Codable, Equatable {
        /// L'UUID d'origine, tronqué : il peut être arbitrairement long.
        let originalUUID: String
        let newUUID: String
        let date: Date
    }

    static let quarantineStateKey = "quarantinedNoteUUIDs"

    /// Le fichier de la base : celui qui est ouvert, sinon celui du dossier
    /// choisi (base en mémoire : le fichier qui n'a pas pu s'ouvrir).
    var databaseFileURL: URL {
        openedFileURL ?? databaseDirectoryURL.appendingPathComponent(Self.defaultDatabaseFilename)
    }

    /// Dossier choisi dans Réglages › Avancé, sinon le dossier par défaut. Il
    /// n'est jamais créé ici : un dossier choisi absent (disque pas monté,
    /// dossier cloud pas encore là) ne doit pas être remplacé par un dossier vide.
    var databaseDirectoryURL: URL {
        let storedPath = defaults.string(forKey: Self.databaseLocationUserDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedPath = storedPath.isEmpty ? defaultDirectory.path : (storedPath as NSString).expandingTildeInPath
        return URL(fileURLWithPath: resolvedPath, isDirectory: true)
    }

    static func defaultDatabaseDirectoryPath() -> String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("AlphaNote", isDirectory: true).path
    }

    static func resolveDatabaseDirectoryPath(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let candidate = trimmed.isEmpty ? defaultDatabaseDirectoryPath() : trimmed
        return (candidate as NSString).expandingTildeInPath
    }

    private init() {
        defaults = .standard
        defaultDirectory = URL(fileURLWithPath: Self.defaultDatabaseDirectoryPath(), isDirectory: true)
    }

    /// Tests : un gestionnaire à part, avec ses propres réglages et son propre
    /// dossier par défaut (temporaire). Jamais la base de l'utilisateur.
    init(defaults: UserDefaults, defaultDirectory: URL) {
        self.defaults = defaults
        self.defaultDirectory = defaultDirectory
    }

    // MARK: - Ouverture

    func setup() {
        if dbQueue != nil { return }

        let configuredDirectory = databaseDirectoryURL
        let isDefault = configuredDirectory.standardizedFileURL == defaultDirectory.standardizedFileURL
        if isDefault {
            try? FileManager.default.createDirectory(at: defaultDirectory, withIntermediateDirectories: true)
        }
        let preferredURL = configuredDirectory.appendingPathComponent(Self.defaultDatabaseFilename)
        Self.migrateLegacyDatabaseFileIfNeeded(to: preferredURL, isDefaultDirectory: isDefault)
        if let queue = openQueue(at: preferredURL) {
            use(queue, file: preferredURL)
            return
        }

        // Repli : dossier par défaut, pour cette session seulement. Le réglage
        // est gardé : au lancement suivant (disque monté), le dossier choisi
        // resservira. Rien n'est touché dans le dossier choisi.
        try? FileManager.default.createDirectory(at: defaultDirectory, withIntermediateDirectories: true)
        let fallbackURL = defaultDirectory.appendingPathComponent(Self.defaultDatabaseFilename)
        if fallbackURL.standardizedFileURL != preferredURL.standardizedFileURL, let queue = openQueue(at: fallbackURL) {
            setupProblem = .usingDefaultFolder(configured: configuredDirectory)
            use(queue, file: fallbackURL)
            return
        }

        // Dernier recours : base vide en mémoire, pour que l'app démarre quand
        // même. Le fichier qui ne s'ouvre pas n'est ni renommé ni réécrit.
        setupProblem = .temporary(file: preferredURL)
        openedFileURL = nil
        if let queue = try? DatabaseQueue() {
            dbQueue = queue
            try? migrate(queue)
        }
    }

    private func use(_ queue: DatabaseQueue, file: URL) {
        dbQueue = queue
        openedFileURL = file
    }

    /// « Réessayer » de l'alerte du lancement (disque monté, fichier mis de
    /// côté) : à n'appeler qu'avant toute lecture de notes.
    func retrySetup() {
        dbQueue = nil
        openedFileURL = nil
        setupProblem = nil
        quarantinedNotes = []
        setup()
    }

    // MARK: - Quarantaine des identifiants invalides

    /// Une note dont l'UUID n'est pas valide (`NoteIdentifier`) n'a pas été
    /// créée par AlphaNote : elle est arrivée par une synchro qui ne vérifiait
    /// pas encore les identifiants, et son UUID peut être un chemin
    /// (`../../../../Movies`). À chaque ouverture de la base, ces notes
    /// reçoivent un UUID sûr, dérivé de l'ancien ; elles redeviennent des notes
    /// locales jamais synchronisées. Rien n'est supprimé : ni la note, ni
    /// aucun fichier. L'ancien UUID est gardé dans `app_state` et journalisé.
    @discardableResult
    func quarantineInvalidNoteUUIDs(in queue: DatabaseQueue, now: Date = Date()) -> [QuarantinedNote] {
        do {
            let moved: [QuarantinedNote] = try queue.write { db in
                let rows = try Row.fetchAll(db, sql: "SELECT id, uuid FROM note")
                var moved: [QuarantinedNote] = []
                for row in rows {
                    let id: Int64 = row["id"]
                    let uuid: String = row["uuid"] ?? ""
                    guard !NoteIdentifier.isValidUUID(uuid) else { continue }
                    var replacement = NoteIdentifier.quarantineUUID(for: uuid)
                    let taken = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM note WHERE uuid = ?", arguments: [replacement]) ?? 0
                    if taken > 0 { replacement = UUID().uuidString.lowercased() }
                    try db.execute(sql: "UPDATE note SET uuid = ?, lastSyncedAt = NULL WHERE id = ?", arguments: [replacement, id])
                    moved.append(QuarantinedNote(originalUUID: String(uuid.prefix(200)), newUUID: replacement, date: now))
                }
                guard !moved.isEmpty else { return [] }

                let stored = try String.fetchOne(db, sql: "SELECT value FROM app_state WHERE key = ?", arguments: [Self.quarantineStateKey])
                var history = stored.flatMap { try? JSONDecoder().decode([QuarantinedNote].self, from: Data($0.utf8)) } ?? []
                history.append(contentsOf: moved)
                let encoded = String(decoding: try JSONEncoder().encode(Array(history.suffix(200))), as: UTF8.self)
                try db.execute(
                    sql: "INSERT INTO app_state (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                    arguments: [Self.quarantineStateKey, encoded]
                )
                return moved
            }
            if !moved.isEmpty {
                quarantinedNotes.append(contentsOf: moved)
                NSLog("AlphaNote — %d note(s) avaient un identifiant invalide (reçu d'une synchro) : renumérotées, rien n'est supprimé.", moved.count)
            }
            return moved
        } catch {
            print("[DatabaseManager] Quarantaine des identifiants impossible : \(error)")
            return []
        }
    }

    private func openQueue(at url: URL) -> DatabaseQueue? {
        do {
            var config = Configuration()
            config.prepareDatabase { db in
                try db.execute(sql: "PRAGMA journal_mode=WAL")
                // Contenu effacé ou remplacé mis à zéro : une note passée au
                // coffre ne laisse pas son ancien texte en clair dans le fichier.
                try db.execute(sql: "PRAGMA secure_delete=ON")
                try db.execute(sql: "PRAGMA foreign_keys=ON")
            }
            let queue = try DatabaseQueue(path: url.path, configuration: config)
            try migrate(queue)
            quarantineInvalidNoteUUIDs(in: queue)
            return queue
        } catch {
            print("[DatabaseManager] Ouverture impossible (\(url.path)) : \(error)")
            return nil
        }
    }

    /// Vide le journal WAL dans la base : les anciennes versions des pages (le
    /// texte en clair d'une note qui vient d'être chiffrée) ne traînent plus.
    func purgeJournal() {
        _ = try? dbQueue?.writeWithoutTransaction { db in
            try db.checkpoint(.truncate)
        }
    }

    /// Tests : base vierge en mémoire, jamais le fichier de l'utilisateur.
    /// `unopenedFile` : comme au lancement quand ce fichier ne s'ouvre pas
    /// (base de secours, `isTemporary`).
    func useInMemoryDatabaseForTesting(unopenedFile: URL? = nil) throws {
        try useInMemoryDatabaseForTesting(setupProblem: unopenedFile.map { .temporary(file: $0) })
    }

    /// Tests : base vierge en mémoire, comme au lancement avec ce problème
    /// (`.usingDefaultFolder` : repli sur le dossier par défaut).
    func useInMemoryDatabaseForTesting(setupProblem problem: SetupProblem?) throws {
        let queue = try DatabaseQueue()
        try migrate(queue)
        quarantinedNotes = []
        dbQueue = queue
        openedFileURL = nil
        setupProblem = problem
    }

    /// Tests : rejoue la quarantaine sur la base ouverte.
    @discardableResult
    func quarantineInvalidNoteUUIDsForTesting(now: Date = Date()) -> [QuarantinedNote] {
        quarantineInvalidNoteUUIDs(in: getDBQueue(), now: now)
    }

    func getDBQueue() -> DatabaseQueue {
        if dbQueue == nil { setup() }
        guard let db = dbQueue else {
            fatalError("Database initialization failed.")
        }
        return db
    }

    /// Copie la base (après checkpoint WAL) dans `directory` et mémorise ce
    /// dossier. L'app doit être relancée ensuite ; l'ancien fichier est conservé.
    func relocateDatabase(to directory: URL) throws {
        // Base de secours en mémoire : rien à copier (le fichier ne s'ouvre pas).
        guard !isTemporary else { throw DatabaseRelocationError.noOpenDatabase }
        let fm = FileManager.default
        let destination = directory.appendingPathComponent(Self.defaultDatabaseFilename)
        // Repli sur le dossier par défaut et le dossier choisi est revenu (disque
        // monté) avec sa base : la remplacer par celle du repli la mettrait de
        // côté. Il suffit de relancer AlphaNote pour la rouvrir.
        if case let .usingDefaultFolder(configured) = setupProblem,
           directory.standardizedFileURL == configured.standardizedFileURL,
           fm.fileExists(atPath: destination.path) {
            throw DatabaseRelocationError.chosenFolderIsBack
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = databaseFileURL
        guard destination.standardizedFileURL != source.standardizedFileURL else {
            // La base ouverte est déjà là : ce dossier devient le dossier
            // choisi. Pendant un repli, choisir le dossier par défaut oublie
            // ainsi un dossier qui ne reviendra pas (NAS retiré…).
            rememberDatabaseFolder(directory)
            return
        }

        if let dbQueue {
            _ = try dbQueue.writeWithoutTransaction { db in
                try db.checkpoint(.truncate)
            }
        }
        if fm.fileExists(atPath: destination.path) {
            let backup = directory.appendingPathComponent("alphanote-\(Int(Date().timeIntervalSince1970)).sqlite.bak")
            try fm.moveItem(at: destination, to: backup)
        }
        try fm.copyItem(at: source, to: destination)
        rememberDatabaseFolder(directory)
    }

    /// « Toujours utiliser le dossier par défaut » (alerte du lancement) :
    /// oublie le dossier choisi. La base ouverte pendant le repli devient la
    /// base choisie.
    func forgetChosenFolder() {
        rememberDatabaseFolder(defaultDirectory)
    }

    /// Mémorise le dossier de la base (le dossier par défaut : plus de réglage).
    private func rememberDatabaseFolder(_ directory: URL) {
        let isDefault = directory.standardizedFileURL == defaultDirectory.standardizedFileURL
        if isDefault {
            defaults.removeObject(forKey: Self.databaseLocationUserDefaultsKey)
        } else {
            defaults.set(directory.path, forKey: Self.databaseLocationUserDefaultsKey)
        }
        // Le repli se servait déjà de la base du dossier par défaut : c'est
        // désormais la base choisie.
        if isDefault, case .usingDefaultFolder = setupProblem {
            setupProblem = nil
        }
    }

    // MARK: - Migrations

    private func migrate(_ dbQueue: DatabaseQueue) throws {
        try Self.makeMigrator().migrate(dbQueue)
        // À chaque ouverture, après `v4_shelf` : une ligne « thème : X » écrite
        // dans une note jamais rangée (par une 0.7.0 rouverte sur cette base,
        // ou tapée ici avant que l'app ne soit tuée) devient son étagère, aux
        // mêmes règles que la migration. Le même résultat sur chaque appareil ;
        // rejouée, elle ne change rien.
        try dbQueue.write { try Self.migrateShelves($0) }
    }

    /// Toutes les migrations, dans l'ordre. On n'en ajoute qu'à la fin.
    static func makeMigrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        // Jamais vrai : une base rouverte par une version plus ancienne (qui ne
        // connaît pas les dernières migrations) serait effacée.
        migrator.eraseDatabaseOnSchemaChange = false
        registerMigrationsOf070(in: &migrator)
        registerShelfMigration(in: &migrator)
        return migrator
    }

    /// Les migrations de la 0.7.0 (v1, v2_sync, v3_ai), telles qu'elle les
    /// connaît. Les tests s'en servent pour rouvrir une base comme elle.
    static func registerMigrationsOf070(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v1") { db in
            try db.create(table: "note") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("content", .text).notNull().defaults(to: "")
                t.column("keyword", .text).notNull().defaults(to: "")
                t.column("title", .text).notNull().defaults(to: "")
                t.column("position", .integer).notNull().defaults(to: 0)
                t.column("isPinned", .boolean).notNull().defaults(to: false)
                t.column("createdAt", .datetime).notNull().defaults(to: Date())
                t.column("updatedAt", .datetime).notNull().defaults(to: Date())
            }

            try db.create(table: "app_state") { t in
                t.primaryKey("key", .text)
                t.column("value", .text).notNull().defaults(to: "")
            }
        }

        migrator.registerMigration("v2_sync") { db in
            try db.alter(table: "note") { t in
                t.add(column: "uuid", .text)
                t.add(column: "archived", .boolean).notNull().defaults(to: false)
                t.add(column: "isDeleted", .boolean).notNull().defaults(to: false)
                t.add(column: "deletedAt", .datetime)
                t.add(column: "lastSyncedAt", .datetime)
                t.add(column: "lastModifiedByDeviceId", .text).notNull().defaults(to: "")
            }

            let rows = try Row.fetchAll(db, sql: "SELECT id FROM note WHERE uuid IS NULL OR trim(uuid) = ''")
            for row in rows {
                let id: Int64 = row["id"]
                try db.execute(sql: "UPDATE note SET uuid = ? WHERE id = ?", arguments: [UUID().uuidString.lowercased(), id])
            }

            try db.execute(sql: "CREATE UNIQUE INDEX IF NOT EXISTS idx_note_uuid ON note(uuid)")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_note_isDeleted ON note(isDeleted)")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_note_updatedAt ON note(updatedAt)")
        }

        migrator.registerMigration("v3_ai") { db in
            try db.alter(table: "note") { t in
                t.add(column: "aiSummary", .text).notNull().defaults(to: "")
                t.add(column: "aiLastProcessedAt", .datetime)
            }

            try db.create(table: "note_embedding", ifNotExists: true) { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("noteUUID", .text).notNull()
                t.column("modelID", .text).notNull()
                t.column("vectorJSON", .text).notNull().defaults(to: "[]")
                t.column("updatedAt", .datetime).notNull().defaults(to: Date())
            }

            try db.execute(sql: "CREATE UNIQUE INDEX IF NOT EXISTS idx_note_embedding_uuid ON note_embedding(noteUUID)")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_note_embedding_updatedAt ON note_embedding(updatedAt)")
        }

    }

    /// Lot E (docs/ETAGERES-HORS-CONTENU.md) : deux colonnes nulles, puis la
    /// ligne « thème : … » de chaque note devient son étagère, une fois, dans
    /// la même transaction, avant toute synchro. Une 0.7.0 qui rouvre la base
    /// ignore cette migration inconnue (GRDB 7 : `eraseDatabaseOnSchemaChange`
    /// est faux, une migration inconnue n'arrête rien) et ne lit ni n'écrit
    /// ces colonnes (DatabaseSetupTests vérifie les deux).
    static func registerShelfMigration(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration(shelfMigrationIdentifier) { db in
            try db.alter(table: "note") { t in
                t.add(column: "shelf", .text)
                t.add(column: "shelfUpdatedAt", .datetime)
            }
            try migrateShelves(db)
        }
    }

    static let shelfMigrationIdentifier = "v4_shelf"

    /// La migration des notes (`NoteShelves.migration`) : notes actives et
    /// archivées de texte ordinaire, hors coffre, jamais rangées. Rejouée, elle
    /// ne change rien. Seules les colonnes utiles sont lues, ligne brute par
    /// ligne brute : une ligne illisible est laissée telle quelle, elle
    /// n'arrête ni la migration ni l'ouverture. Rend le nombre de notes rangées.
    @discardableResult
    static func migrateShelves(_ db: Database) throws -> Int {
        var count = 0
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, content, updatedAt FROM note
            WHERE isDeleted = 0 AND shelfUpdatedAt IS NULL AND content LIKE '%me%:%'
            """)
        for row in rows {
            guard let id = Int64.fromDatabaseValue(row["id"] as DatabaseValue),
                  let content = String.fromDatabaseValue(row["content"] as DatabaseValue),
                  let updatedAt = Date.fromDatabaseValue(row["updatedAt"] as DatabaseValue),
                  let change = NoteShelves.migration(content: content, updatedAt: updatedAt,
                                                     isDeleted: false, shelfUpdatedAt: nil) else { continue }
            try db.execute(
                sql: """
                UPDATE note SET content = ?, keyword = ?, updatedAt = ?, shelf = ?, shelfUpdatedAt = ?
                WHERE id = ? AND shelfUpdatedAt IS NULL
                """,
                arguments: [change.content, change.keyword, change.updatedAt, change.shelf, change.shelfUpdatedAt, id]
            )
            count += db.changesCount
        }
        return count
    }

    // MARK: - Anciens noms de fichier

    /// Une base d'un ancien nom (versions précédentes) reprend le nom actuel.
    /// Rien n'est supprimé : une petite base actuelle remplacée par une
    /// ancienne bien plus grosse est mise de côté en `.sqlite.bak`, et chaque
    /// base garde son journal (-wal, -shm) : un journal laissé à côté d'une
    /// autre base la corromprait. « note.sqlite », nom trop courant, n'est
    /// repris que dans le dossier par défaut d'AlphaNote (dans un dossier
    /// choisi, ce peut être la base d'une autre app).
    static func migrateLegacyDatabaseFileIfNeeded(to canonicalURL: URL, isDefaultDirectory: Bool, now: Date = Date()) {
        let fm = FileManager.default
        let directory = canonicalURL.deletingLastPathComponent()
        let legacyCandidates = legacyDatabaseFilenames
            .filter { isDefaultDirectory || $0 != "note.sqlite" }
            .map { directory.appendingPathComponent($0) }
            .filter { fm.fileExists(atPath: $0.path) && !isSameFile($0, canonicalURL) }

        guard let sourceURL = latestModifiedFileURL(from: legacyCandidates) else { return }

        if fm.fileExists(atPath: canonicalURL.path) {
            let canonicalSize = fileSize(at: canonicalURL)
            let legacySize = fileSize(at: sourceURL)
            let shouldReplaceCanonical = canonicalSize < 131_072 && legacySize > 262_144 && legacySize > canonicalSize * 4
            guard shouldReplaceCanonical else { return }
            let backup = directory.appendingPathComponent("alphanote-\(Int(now.timeIntervalSince1970)).sqlite.bak")
            do {
                try moveDatabaseFiles(from: canonicalURL, to: backup)
            } catch {
                print("[DatabaseManager] Cannot set aside small canonical DB: \(error.localizedDescription)")
                return
            }
        }

        do {
            try moveDatabaseFiles(from: sourceURL, to: canonicalURL)
        } catch {
            print("[DatabaseManager] Legacy DB migration failed: \(error.localizedDescription)")
        }
    }

    /// Sur un volume insensible à la casse, « AlphaNote.sqlite » est le
    /// fichier actuel lui-même.
    private static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        let key: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let first = try? a.resourceValues(forKeys: key).fileResourceIdentifier,
              let second = try? b.resourceValues(forKeys: key).fileResourceIdentifier else { return false }
        return first.isEqual(second)
    }

    private static let journalSuffixes = ["-wal", "-shm"]

    /// Déplace une base et ses fichiers de journal. Refuse si un journal
    /// attend déjà à la destination (il appartiendrait à une autre base).
    private static func moveDatabaseFiles(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        for suffix in journalSuffixes where fm.fileExists(atPath: destination.path + suffix) {
            throw CocoaError(.fileWriteFileExists)
        }
        try fm.moveItem(at: source, to: destination)
        for suffix in journalSuffixes where fm.fileExists(atPath: source.path + suffix) {
            try fm.moveItem(at: URL(fileURLWithPath: source.path + suffix), to: URL(fileURLWithPath: destination.path + suffix))
        }
    }

    private static func latestModifiedFileURL(from urls: [URL]) -> URL? {
        var latest: (url: URL, date: Date)?
        for url in urls {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if latest == nil || date > latest!.date {
                latest = (url, date)
            }
        }
        return latest?.url
    }

    private static func fileSize(at url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }
}

enum DatabaseRelocationError: LocalizedError {
    case noOpenDatabase
    case chosenFolderIsBack

    var errorDescription: String? {
        switch self {
        case .noOpenDatabase:
            return "La base de données n'a pas pu être ouverte : il n'y a rien à déplacer. Corrigez d'abord le problème, puis relancez AlphaNote."
        case .chosenFolderIsBack:
            return "Ce dossier est de nouveau accessible et contient déjà une base : relancez AlphaNote pour la rouvrir. Rien n'a été copié."
        }
    }
}
