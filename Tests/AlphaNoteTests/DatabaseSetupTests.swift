import XCTest
import GRDB
import UserNotifications
@testable import AlphaNote

/// Ouverture de la base au lancement : dossier choisi inaccessible, fichier
/// abîmé, anciens noms de fichier. Chaque test a son propre gestionnaire,
/// ses propres réglages et un dossier temporaire : jamais la vraie base.
final class DatabaseSetupTests: XCTestCase {
    private var root: URL!
    private var defaultDirectory: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DatabaseSetupTests-\(UUID().uuidString)", isDirectory: true)
        defaultDirectory = root.appendingPathComponent("default", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suiteName = "AlphaNoteTests.DatabaseSetup.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func manager() -> DatabaseManager {
        DatabaseManager(defaults: defaults, defaultDirectory: defaultDirectory)
    }

    private func path(_ queue: DatabaseQueue) -> String {
        URL(fileURLWithPath: queue.path).resolvingSymlinksInPath().path
    }

    private func resolved(_ url: URL) -> String {
        url.resolvingSymlinksInPath().path
    }

    // MARK: Dossier choisi inaccessible (notes-core-9)

    /// Disque externe ou partage pas encore monté : la base du dossier par
    /// défaut sert pour cette session, mais le réglage est gardé (au lancement
    /// suivant, le vrai dossier resservira) et rien n'est créé à sa place.
    func testUnreachableFolderFallsBackForThisSessionAndKeepsTheSetting() throws {
        // Un fichier à la place du dossier parent : comme /Volumes/NAS absent,
        // rien ne peut y être créé.
        let blocker = root.appendingPathComponent("NAS")
        try Data("pas un dossier".utf8).write(to: blocker)
        let configured = blocker.appendingPathComponent("AlphaNote").path
        defaults.set(configured, forKey: DatabaseManager.databaseLocationUserDefaultsKey)

        let database = manager()
        database.setup()

        XCTAssertEqual(path(database.getDBQueue()), resolved(defaultDirectory.appendingPathComponent("alphanote.sqlite")))
        XCTAssertNotNil(database.setupErrorMessage)
        XCTAssertEqual(defaults.string(forKey: DatabaseManager.databaseLocationUserDefaultsKey), configured,
                       "le dossier choisi doit rester réglé pour le prochain lancement")
    }

    /// Dossier choisi absent (dossier cloud pas encore synchronisé, point de
    /// montage sous le dossier personnel) : il n'est pas recréé vide, la base
    /// n'y est pas recréée vide non plus. On le dit, et le dossier par défaut sert.
    func testMissingFolderIsNotRecreatedEmpty() throws {
        let configured = root.appendingPathComponent("Cloud/AlphaNote", isDirectory: true)
        defaults.set(configured.path, forKey: DatabaseManager.databaseLocationUserDefaultsKey)

        let database = manager()
        database.setup()

        XCTAssertFalse(FileManager.default.fileExists(atPath: configured.path), "le dossier choisi a été recréé vide")
        XCTAssertEqual(path(database.getDBQueue()), resolved(defaultDirectory.appendingPathComponent("alphanote.sqlite")))
        XCTAssertNotNil(database.setupErrorMessage)
        XCTAssertEqual(defaults.string(forKey: DatabaseManager.databaseLocationUserDefaultsKey), configured.path)
    }

    // MARK: Base abîmée (notes-core-7)

    /// Fichier abîmé : l'app démarre sur une base en mémoire, le dit, et ne
    /// touche jamais au fichier (ni renommé, ni réécrit, ni journal créé).
    func testDamagedDatabaseRunsInMemoryAndIsNeverTouched() throws {
        try FileManager.default.createDirectory(at: defaultDirectory, withIntermediateDirectories: true)
        let file = defaultDirectory.appendingPathComponent("alphanote.sqlite")
        let damaged = Data(String(repeating: "ceci n'est pas une base SQLite. ", count: 200).utf8)
        try damaged.write(to: file)

        let database = manager()
        database.setup()

        XCTAssertEqual(database.getDBQueue().path, ":memory:")
        XCTAssertTrue(database.isTemporary)
        XCTAssertNil(database.openedFileURL)
        XCTAssertNotNil(database.setupErrorMessage)
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: defaultDirectory.path).sorted(), ["alphanote.sqlite"])
    }

    /// Sur la base en mémoire, rien à déplacer : « Déplacer la base… » refuse
    /// au lieu de copier le fichier abîmé et de changer le réglage.
    func testTemporaryDatabaseCannotBeRelocated() throws {
        try FileManager.default.createDirectory(at: defaultDirectory, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 4096).write(to: defaultDirectory.appendingPathComponent("alphanote.sqlite"))
        let database = manager()
        database.setup()
        XCTAssertTrue(database.isTemporary)

        let target = root.appendingPathComponent("ailleurs", isDirectory: true)
        XCTAssertThrowsError(try database.relocateDatabase(to: target))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("alphanote.sqlite").path))
        XCTAssertNil(defaults.string(forKey: DatabaseManager.databaseLocationUserDefaultsKey))
    }

    /// « Réessayer » : la base réparée (ou le disque monté) est ouverte sans relancer.
    func testRetryOpensTheDatabaseOnceItIsReachable() throws {
        try FileManager.default.createDirectory(at: defaultDirectory, withIntermediateDirectories: true)
        let file = defaultDirectory.appendingPathComponent("alphanote.sqlite")
        try Data(repeating: 0x41, count: 4096).write(to: file)
        let database = manager()
        database.setup()
        XCTAssertTrue(database.isTemporary)

        try FileManager.default.removeItem(at: file) // l'utilisateur a mis le fichier de côté
        database.retrySetup()
        XCTAssertFalse(database.isTemporary)
        XCTAssertNil(database.setupProblem)
        XCTAssertEqual(path(database.getDBQueue()), resolved(file))
    }

    /// Le dossier par défaut sert : « Afficher dans le Finder » et « Déplacer
    /// la base… » partent du fichier ouvert, pas du dossier inaccessible.
    func testFallbackReportsTheFileActuallyOpened() throws {
        let blocker = root.appendingPathComponent("NAS")
        try Data("x".utf8).write(to: blocker)
        defaults.set(blocker.appendingPathComponent("AlphaNote").path, forKey: DatabaseManager.databaseLocationUserDefaultsKey)
        let database = manager()
        database.setup()

        let opened = defaultDirectory.appendingPathComponent("alphanote.sqlite")
        XCTAssertEqual(database.openedFileURL.map(resolved), resolved(opened))
        XCTAssertEqual(resolved(database.databaseFileURL), resolved(opened))
        guard case .usingDefaultFolder = database.setupProblem else { return XCTFail("\(String(describing: database.setupProblem))") }
        XCTAssertFalse(database.isTemporary)
    }

    /// Le dossier choisi ne reviendra pas (NAS retiré) : pendant le repli,
    /// « Déplacer la base… » vers le dossier par défaut l'oublie. Sans cela,
    /// le réglage restait et l'alerte revenait à chaque lancement.
    func testFallbackMovedToTheDefaultFolderForgetsTheChosenFolder() throws {
        let blocker = root.appendingPathComponent("NAS")
        try Data("x".utf8).write(to: blocker)
        defaults.set(blocker.appendingPathComponent("AlphaNote").path, forKey: DatabaseManager.databaseLocationUserDefaultsKey)
        let database = manager()
        database.setup()
        XCTAssertFalse(database.isChosenDatabaseOpen)

        try database.relocateDatabase(to: defaultDirectory)

        XCTAssertNil(defaults.string(forKey: DatabaseManager.databaseLocationUserDefaultsKey), "le dossier disparu est toujours réglé")
        XCTAssertNil(database.setupProblem)
        XCTAssertTrue(database.isChosenDatabaseOpen)
        let relaunched = manager()
        relaunched.setup()
        XCTAssertNil(relaunched.setupProblem, "l'alerte reviendrait au lancement suivant")
    }

    /// « Toujours utiliser le dossier par défaut » (alerte du lancement) : même effet.
    func testForgettingTheChosenFolderEndsTheFallback() throws {
        let configured = root.appendingPathComponent("Cloud/AlphaNote", isDirectory: true)
        defaults.set(configured.path, forKey: DatabaseManager.databaseLocationUserDefaultsKey)
        let database = manager()
        database.setup()
        guard case .usingDefaultFolder = database.setupProblem else { return XCTFail("\(String(describing: database.setupProblem))") }

        database.forgetChosenFolder()

        XCTAssertNil(defaults.string(forKey: DatabaseManager.databaseLocationUserDefaultsKey))
        XCTAssertTrue(database.isChosenDatabaseOpen)
        XCTAssertFalse(FileManager.default.fileExists(atPath: configured.path))
    }

    /// Le disque est revenu pendant la session de repli : « Déplacer la base… »
    /// vers le dossier choisi refuse au lieu de mettre la vraie base de côté
    /// et de la remplacer par celle du repli.
    func testFallbackNeverReplacesTheChosenDatabaseOnceItIsBack() throws {
        let configured = root.appendingPathComponent("Cloud/AlphaNote", isDirectory: true)
        defaults.set(configured.path, forKey: DatabaseManager.databaseLocationUserDefaultsKey)
        let database = manager()
        database.setup()
        guard case .usingDefaultFolder = database.setupProblem else { return XCTFail("\(String(describing: database.setupProblem))") }

        try FileManager.default.createDirectory(at: configured, withIntermediateDirectories: true)
        let real = Data(repeating: 0x07, count: 8192)
        try real.write(to: configured.appendingPathComponent("alphanote.sqlite"))

        XCTAssertThrowsError(try database.relocateDatabase(to: configured))
        XCTAssertEqual(try Data(contentsOf: configured.appendingPathComponent("alphanote.sqlite")), real)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: configured.path), ["alphanote.sqlite"])
        XCTAssertEqual(defaults.string(forKey: DatabaseManager.databaseLocationUserDefaultsKey), configured.path)
    }

    // MARK: Anciens noms de fichier (notes-core-A3)

    private func write(_ size: Int, byte: UInt8, to url: URL) throws -> Data {
        let data = Data(repeating: byte, count: size)
        try data.write(to: url)
        return data
    }

    /// Une petite base actuelle remplacée par une ancienne bien plus grosse :
    /// l'actuelle est mise de côté (jamais supprimée), avec son journal, et
    /// l'ancienne arrive avec le sien.
    func testLegacyMigrationKeepsABackupAndMovesTheJournals() throws {
        let directory = root.appendingPathComponent("db", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let canonical = directory.appendingPathComponent("alphanote.sqlite")
        let current = try write(20_000, byte: 0x01, to: canonical)
        let currentJournal = try write(1_000, byte: 0x02, to: URL(fileURLWithPath: canonical.path + "-wal"))
        let legacy = directory.appendingPathComponent("alph note.sqlite")
        let old = try write(400_000, byte: 0x03, to: legacy)
        let oldJournal = try write(3_000, byte: 0x04, to: URL(fileURLWithPath: legacy.path + "-wal"))

        DatabaseManager.migrateLegacyDatabaseFileIfNeeded(to: canonical, isDefaultDirectory: false)

        XCTAssertEqual(try Data(contentsOf: canonical), old)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: canonical.path + "-wal")), oldJournal)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let backup = try XCTUnwrap(names.first { $0.hasPrefix("alphanote-") && $0.hasSuffix(".sqlite.bak") }, "\(names)")
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(backup)), current)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(backup + "-wal")), currentJournal)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
    }

    /// « note.sqlite » est un nom trop courant : dans un dossier choisi par
    /// l'utilisateur, c'est peut-être la base d'une autre app. Elle n'est ni
    /// déplacée ni utilisée, et la base d'AlphaNote reste en place.
    func testGenericLegacyNameIsIgnoredOutsideTheDefaultFolder() throws {
        let directory = root.appendingPathComponent("Documents/Notes", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let canonical = directory.appendingPathComponent("alphanote.sqlite")
        let current = try write(20_000, byte: 0x01, to: canonical)
        let foreign = directory.appendingPathComponent("note.sqlite")
        let other = try write(400_000, byte: 0x05, to: foreign)

        DatabaseManager.migrateLegacyDatabaseFileIfNeeded(to: canonical, isDefaultDirectory: false)

        XCTAssertEqual(try Data(contentsOf: canonical), current)
        XCTAssertEqual(try Data(contentsOf: foreign), other)
    }
}

/// Centre de notifications minimal : les demandes en attente, réponses immédiates.
private final class PendingReminderCenter: ReminderCenter {
    var pending: [String: UNNotificationRequest] = [:]
    func pendingIdentifiers(_ completion: @escaping ([String]) -> Void) { completion(Array(pending.keys)) }
    func schedule(_ request: UNNotificationRequest) { pending[request.identifier] = request }
    func removePending(_ identifiers: [String]) { identifiers.forEach { pending[$0] = nil } }
    func askPermission(_ completion: @escaping (Bool) -> Void) { completion(true) }
}

/// Sur la base de secours (vide, en mémoire), rien n'est recalculé d'après
/// elle : les rappels programmés des vraies notes restent programmés.
@MainActor
final class TemporaryDatabaseTests: XCTestCase {
    override func tearDownWithError() throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        try super.tearDownWithError()
    }

    func testRemindersOfTheRealNotesSurviveATemporaryDatabase() throws {
        let center = PendingReminderCenter()
        let identifier = "0f0f0f0f-0000-4000-8000-000000000001|2030-01-02 09:00"
        center.pending[identifier] = UNNotificationRequest(identifier: identifier, content: UNMutableNotificationContent(), trigger: nil)

        try DatabaseManager.shared.useInMemoryDatabaseForTesting(unopenedFile: URL(fileURLWithPath: "/tmp/absent/alphanote.sqlite"))
        XCTAssertTrue(DatabaseManager.shared.isTemporary)
        ReminderScheduler(center: center).rescheduleAll()
        XCTAssertEqual(Array(center.pending.keys), [identifier], "le lancement sur la base de secours a retiré les rappels des vraies notes")

        // Base normale : la même passe retire bien les rappels sans note.
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        ReminderScheduler(center: center).rescheduleAll()
        XCTAssertTrue(center.pending.isEmpty)
    }

    /// Repli sur le dossier par défaut (NAS pas encore monté) : ses notes ne
    /// sont pas les vraies notes. Leurs rappels restent programmés, et ceux des
    /// notes ouvertes sont programmés.
    func testRemindersOfTheRealNotesSurviveTheDefaultFolderFallback() throws {
        let center = PendingReminderCenter()
        let identifier = "0f0f0f0f-0000-4000-8000-000000000002|2030-01-02 09:00"
        center.pending[identifier] = UNNotificationRequest(identifier: identifier, content: UNMutableNotificationContent(), trigger: nil)

        try DatabaseManager.shared.useInMemoryDatabaseForTesting(
            setupProblem: .usingDefaultFolder(configured: URL(fileURLWithPath: "/Volumes/NAS/AlphaNote", isDirectory: true)))
        let stamp = Reminders.formatter().string(from: Date().addingTimeInterval(3 * 86_400))
        let note = Note.create(Note(uuid: "0f0f0f0f-0000-4000-8000-000000000003", content: "Courses\nrappel \(stamp) : notification"))
        ReminderScheduler(center: center).rescheduleAll()

        XCTAssertNotNil(center.pending[identifier], "le repli a retiré les rappels des vraies notes")
        XCTAssertTrue(center.pending.keys.contains { $0.hasPrefix(note.uuid + "|") }, "les rappels des notes ouvertes doivent être programmés")
    }

    /// Repli : les minuteurs en marche des notes absentes ne sont ni arrêtés
    /// ni oubliés (ni repris : personne ne pourrait les arrêter). Ceux des
    /// notes ouvertes reprennent.
    func testRunningTimersOfAbsentNotesSurviveAFallback() throws {
        let suite = "AlphaNoteTests.FallbackTimers.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let running = TimerSession.Snapshot(mode: .countdown, state: .running, targetDuration: 3600, elapsed: 0,
                                            runStartDate: Date().addingTimeInterval(-60), alarmTime: nil)
        defaults.set(try JSONEncoder().encode(["real": running, "open": running]), forKey: "timerSessionsV1")
        let registry = TimerRegistry(defaults: defaults)

        registry.restoreAll(liveTimerNotes: ["open"], keepingOthers: true)

        XCTAssertNotNil(registry.storedSnapshots()["real"], "le minuteur d'une vraie note a été oublié")
        XCTAssertFalse(registry.hasLiveSession(noteUUID: "real"))
        XCTAssertTrue(registry.hasLiveSession(noteUUID: "open"))
        registry.discard(noteUUID: "open")
        registry.discard(noteUUID: "real")
    }
}

#if os(macOS) // PreferencesMigration n'existe que dans l'app macOS
/// Reprise des réglages d'un ancien domaine (anciennes versions) : les valeurs
/// par défaut enregistrées au lancement ne comptent pas comme des réglages
/// déjà faits. Domaines temporaires, jamais ceux de l'app.
final class PreferencesMigrationTests: XCTestCase {
    private var names: [String] = []

    override func tearDown() {
        names.forEach { UserDefaults.standard.removePersistentDomain(forName: $0) }
        super.tearDown()
    }

    private func suite(_ label: String) -> (String, UserDefaults) {
        let name = "AlphaNoteTests.Prefs.\(label).\(UUID().uuidString)"
        names.append(name)
        return (name, UserDefaults(suiteName: name)!)
    }

    func testLegacyDatabaseFolderIsCarriedOverDespiteRegisteredDefaults() {
        let (currentName, current) = suite("current")
        // Comme AppDelegate : valeurs par défaut enregistrées avant la reprise.
        current.register(defaults: [
            "hotkeyEnabled": true, "alwaysOnTop": true, "showInDock": true, "showInMenuBar": true,
            "autoCleanup": true, "theme": "system", "fontSize": 14.0, "listCheckTrigger": "/x"
        ])
        let (legacyName, legacy) = suite("legacy")
        legacy.set("/tmp/ancien-dossier", forKey: DatabaseManager.databaseLocationUserDefaultsKey)
        legacy.set(false, forKey: "autoCleanup")
        legacy.set("dark", forKey: "theme")

        PreferencesMigration.migrateLegacyDefaultsIfNeeded(defaults: current, currentDomain: currentName, legacyDomains: [legacyName])

        XCTAssertEqual(current.string(forKey: DatabaseManager.databaseLocationUserDefaultsKey), "/tmp/ancien-dossier")
        XCTAssertEqual(current.object(forKey: "autoCleanup") as? Bool, false)
        XCTAssertEqual(current.string(forKey: "theme"), "dark")
    }

    /// Un réglage déjà fait dans l'app n'est jamais écrasé par l'ancien.
    func testCurrentSettingsAreNeverOverwritten() {
        let (currentName, current) = suite("current")
        current.set("light", forKey: "theme")
        let (legacyName, legacy) = suite("legacy")
        legacy.set("/tmp/ancien-dossier", forKey: DatabaseManager.databaseLocationUserDefaultsKey)
        legacy.set("dark", forKey: "theme")
        legacy.set(false, forKey: "autoCleanup")

        PreferencesMigration.migrateLegacyDefaultsIfNeeded(defaults: current, currentDomain: currentName, legacyDomains: [legacyName])

        XCTAssertEqual(current.string(forKey: "theme"), "light")
        XCTAssertEqual(current.string(forKey: DatabaseManager.databaseLocationUserDefaultsKey), "/tmp/ancien-dossier")
    }
}
#endif
