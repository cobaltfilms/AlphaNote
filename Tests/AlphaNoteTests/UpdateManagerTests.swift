#if os(macOS)
import XCTest
import AppKit
@testable import AlphaNote

/// Le gestionnaire de mises à jour de l'app, sans réseau, sans navigateur, sans
/// script d'installation et sans quitter l'app : tout ce qu'il fait au dehors
/// passe par `UpdateManager.Actions`, remplacé ici par des enregistreurs.
@MainActor
final class UpdateManagerTests: XCTestCase {
    private let release = "https://github.com/cobaltfilms/AlphaNote/releases/download/v999.0.0/AlphaNote-999.0.0.zip"
    private var suiteNames: [String] = []

    override func tearDown() async throws {
        for name in suiteNames { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        suiteNames = []
    }

    /// Ce que le gestionnaire a demandé au dehors.
    private final class Spy {
        var fetched = 0
        var opened: [URL] = []
        var events: [String] = []
        var appcast = "{}"
    }

    private func makeDefaults(appcast: String?) -> UserDefaults {
        let name = "alphanote-update-tests-\(UUID().uuidString)"
        suiteNames.append(name)
        let defaults = UserDefaults(suiteName: name)!
        if let appcast { defaults.set(appcast, forKey: AISettingsKeys.updateAppcastURL) }
        return defaults
    }

    private func makeManager(appcast: String? = "https://appcast.example/appcast.json", spy: Spy = Spy(),
                             defaults: UserDefaults? = nil) -> UpdateManager {
        UpdateManager(
            defaults: defaults ?? makeDefaults(appcast: appcast),
            actions: .init(
                fetch: { _ in
                    spy.fetched += 1
                    let response = HTTPURLResponse(url: URL(string: "https://appcast.example/appcast.json")!,
                                                   statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (Data(spy.appcast.utf8), response)
                },
                openPage: { spy.opened.append($0) },
                startHelper: { _, _ in spy.events.append("helper") },
                terminate: { spy.events.append("terminate") }
            ))
    }

    private func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    private var info: UpdateInfo {
        UpdateInfo(version: "999.0.0", build: nil, notes: nil, url: release, minimumSystemVersion: nil)
    }

    // MARK: - update-A2 : une vérification n'écrase pas un téléchargement ou une installation

    private let busyPhases: [(String, UpdateManager.Phase)] = [
        ("checking", .checking), ("downloading", .downloading(0.4)), ("installing", .installing)
    ]

    /// Menu « Rechercher des mises à jour… » pendant un téléchargement : la
    /// fenêtre se montre, la phase et le téléchargement ne bougent pas (avant :
    /// « Recherche… », puis « Télécharger » revenait et lançait un second
    /// téléchargement).
    func testACheckDuringADownloadOrInstallLeavesThePhaseAlone() {
        for (name, busy) in busyPhases {
            let spy = Spy()
            let manager = makeManager(spy: spy)
            manager.phase = busy
            manager.check(userInitiated: true)
            XCTAssertEqual(manager.phase, busy, name)
            XCTAssertTrue(manager.showingSheet, "\(name) : la fenêtre se montre")
            XCTAssertEqual(spy.fetched, 0, "\(name) : aucune seconde vérification")

            manager.showingSheet = false
            manager.check(userInitiated: false)
            XCTAssertEqual(manager.phase, busy, name)
            XCTAssertFalse(manager.showingSheet, "\(name) : la vérification du lancement ne montre rien")
        }
    }

    func testASecondDownloadCannotStartWhileOneIsRunning() {
        for (name, busy) in busyPhases {
            let spy = Spy()
            let manager = makeManager(spy: spy)
            manager.phase = busy
            manager.downloadAndInstall(info)
            XCTAssertEqual(manager.phase, busy, name)
            XCTAssertEqual(spy.opened, [], name)
        }
    }

    func testACheckStillRunsWhenIdleOrAfterAFailure() async throws {
        for start in [UpdateManager.Phase.idle, .upToDate, .failed("Vérification impossible")] {
            let spy = Spy()
            spy.appcast = #"{"version":"999.0.0","url":"\#(release)"}"#
            let manager = makeManager(spy: spy)
            manager.phase = start
            manager.check(userInitiated: false)
            XCTAssertEqual(manager.phase, .checking)
            try await waitUntil { manager.phase != .checking }
            XCTAssertEqual(manager.phase, .available(info))
            XCTAssertEqual(spy.fetched, 1)
        }
    }

    // MARK: - update-9 : l'avertissement du canal suit le champ Appcast

    func testTheMissingChannelWarningFollowsTheAppcastField() async throws {
        let defaults = makeDefaults(appcast: nil)
        let manager = makeManager(defaults: defaults)
        XCTAssertNotNil(manager.feedConfigurationError, "aucun canal au départ")

        defaults.set("https://appcast.example/appcast.json", forKey: AISettingsKeys.updateAppcastURL)
        try await waitUntil { manager.feedConfigurationError == nil }
        XCTAssertNil(manager.feedConfigurationError, "une adresse saisie retire l'avertissement")

        defaults.set("   ", forKey: AISettingsKeys.updateAppcastURL)
        try await waitUntil { manager.feedConfigurationError != nil }
        XCTAssertNotNil(manager.feedConfigurationError, "le champ vidé le fait apparaître")
    }

    // MARK: - update-A1 : l'updater quitte par NSApp.terminate, jamais par exit()

    /// Le script d'installation est lancé, puis l'app est priée de quitter ; la
    /// main ne reste pas bloquée (sinon la fin d'une note vocale, attendue par
    /// applicationShouldTerminate, ne pourrait pas s'exécuter).
    func testRelaunchStartsTheHelperThenAsksTheAppToQuitWithoutBlocking() throws {
        let spy = Spy()
        let manager = makeManager(spy: spy)
        let started = Date()
        try manager.relaunch(replacingWith: URL(fileURLWithPath: "/nonexistent/AlphaNote.app"), requirement: "identifier \"x\"")
        XCTAssertEqual(spy.events, ["helper", "terminate"])
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.3, "pas de pause qui bloque l'acteur principal")
    }

    /// La fermeture est annulée ou ignorée (w5-s6) : l'app ne reste pas en
    /// « Installation… » pour toujours. Après le délai, la phase dit que rien
    /// n'a été installé (on peut revérifier), et le script d'installation est
    /// prié d'abandonner au lieu de tuer l'app (kill -9 perdrait les frappes).
    func testAQuitThatDoesNotHappenEndsTheInstallation() async throws {
        let spy = Spy()
        let manager = makeManager(spy: spy)
        manager.terminationTimeout = 0.05
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("alphanote-update-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let newApp = folder.appendingPathComponent("AlphaNote.app")
        manager.phase = .installing
        try manager.relaunch(replacingWith: newApp, requirement: "identifier \"x\"")
        XCTAssertEqual(spy.events, ["helper", "terminate"])
        try await waitUntil { manager.phase != .installing }
        XCTAssertEqual(manager.phase, .failed(UpdateManager.quitDidNotHappenMessage))
        XCTAssertFalse(manager.isBusy, "« Rechercher des mises à jour » revient")
        XCTAssertTrue(FileManager.default.fileExists(atPath: UpdateManager.cancelMarker(for: newApp).path))
    }

    /// Un script qui ne peut pas être préparé ne fait pas quitter l'app.
    func testTheAppDoesNotQuitWhenTheHelperCannotStart() {
        struct Refused: Error {}
        var quit = false
        let manager = UpdateManager(
            defaults: makeDefaults(appcast: nil),
            actions: .init(fetch: { _ in throw Refused() }, openPage: { _ in },
                           startHelper: { _, _ in throw Refused() }, terminate: { quit = true }))
        XCTAssertThrowsError(try manager.relaunch(replacingWith: URL(fileURLWithPath: "/nonexistent/AlphaNote.app"), requirement: ""))
        XCTAssertFalse(quit)
    }

    /// La sortie réelle de l'updater passe par `applicationShouldTerminate` du
    /// délégué (c'est là que la note vocale en cours est terminée). Le délégué
    /// d'essai refuse de quitter : avec `exit(0)`, le processus de test mourait.
    func testTheRealQuitGoesThroughApplicationShouldTerminate() {
        final class Gate: NSObject, NSApplicationDelegate {
            var asked = 0
            func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
                asked += 1
                return .terminateCancel
            }
        }
        let gate = Gate()
        let previous = NSApplication.shared.delegate
        NSApplication.shared.delegate = gate
        defer { NSApplication.shared.delegate = previous }

        UpdateManager.Actions.live.terminate()

        XCTAssertEqual(gate.asked, 1)
    }
}
#endif
