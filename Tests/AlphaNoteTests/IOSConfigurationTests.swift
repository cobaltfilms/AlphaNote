import XCTest
@testable import AlphaNote

/// Réglages de l'app iOS lus dans les fichiers du dépôt (iOS/project.yml, le
/// Info.plist et les entitlements qu'il génère) : ils ne sont compilés nulle
/// part ailleurs, une clé oubliée ne se voit qu'à l'usage.
final class IOSConfigurationTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func text(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    private func plist(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: root.appendingPathComponent(path))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any], path)
    }

    // MARK: Photos (ios-app-2)

    /// « Enregistrer l'image » du menu de partage écrit dans Photos : sans
    /// NSPhotoLibraryAddUsageDescription, iOS arrête l'app. project.yml et
    /// App/Info.plist (que scripts/ios.sh régénère) disent la même chose.
    func testSharingAnImageCanBeSavedToPhotosWithoutCrashing() throws {
        XCTAssertTrue(try text("iOS/project.yml").contains("NSPhotoLibraryAddUsageDescription:"), "project.yml")
        let info = try plist("iOS/App/Info.plist")
        let reason = try XCTUnwrap(info["NSPhotoLibraryAddUsageDescription"] as? String, "Info.plist")
        XCTAssertFalse(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertNotNil(info["NSPhotoLibraryUsageDescription"], "la lecture (sélecteur de photos) reste déclarée")
    }

    // MARK: Notifications urgentes (ios-app-6)

    /// `interruptionLevel = .timeSensitive` (fin de minuteur, alarme, rappel)
    /// n'est pas honoré sans cet entitlement : iOS le ramène à « active » et
    /// un mode Concentration réduit l'alarme au silence. iOS seulement : le Mac
    /// est signé Developer ID sans profil, un entitlement restreint y gênerait
    /// le lancement (scripts/AlphaNote.entitlements reste tel quel).
    func testTimeSensitiveNotificationsAreEntitledOnIOS() throws {
        let key = "com.apple.developer.usernotifications.time-sensitive"
        XCTAssertEqual(try plist("iOS/App/AlphaNote.entitlements")[key] as? Bool, true, "App/AlphaNote.entitlements")
        XCTAssertTrue(try text("iOS/project.yml").contains("\(key): true"), "project.yml")
        XCTAssertNil(try plist("scripts/AlphaNote.entitlements")[key], "pas côté Mac (voir le commentaire du test)")
    }

    // MARK: Tests d'iOS (w2-ios1)

    /// Fichiers de Tests/AlphaNoteTests qui ne passent pas dans le simulateur,
    /// et pourquoi. Tout autre fichier doit figurer dans la liste `includes:` de
    /// la cible AlphaNoteTests de project.yml : un fichier ajouté sans y penser
    /// n'est jamais exécuté sur iOS.
    private static let notOnIOS: [String: String] = [
        "AppShellTests.swift": "macOS : barre des menus et fenêtre des Réglages (AppKit)",
        "ColorThemeTests.swift": "macOS : NSColor et NSImage",
        "NoteEditorTests.swift": "macOS : NoteEditorView et son NSTextView (AppKit)",
        "LANSyncTests.swift": "macOS : la synchro Wi-Fi n'est pas compilée sur iOS",
        "LANSyncServerTests.swift": "macOS : la synchro Wi-Fi n'est pas compilée sur iOS",
        "LANSyncVectorTests.swift": "macOS : la synchro Wi-Fi n'est pas compilée sur iOS",
        "UpdateTests.swift": "macOS : mise à jour de l'app, absente d'iOS",
        "UpdateManagerTests.swift": "macOS : mise à jour de l'app, absente d'iOS",
        "MeetingMCPServerTests.swift": "macOS : tout le serveur est sous #if os(macOS) (lancé par un agent)",
        "VoiceNoteQuitTests.swift": "macOS : tout le fichier est sous #if os(macOS) (quitter l'app)"
    ]

    func testEveryTestFileRunsOnIOSOrSaysWhyNot() throws {
        let manifest = try text("iOS/project.yml")
        let target = try XCTUnwrap(manifest.range(of: "\n  AlphaNoteTests:\n"), "cible AlphaNoteTests")
        let block = manifest[target.upperBound...].components(separatedBy: "\n  AlphaNoteUITests:").first ?? ""
        let included = Set(block.split(separator: "\n").compactMap { line -> String? in
            let item = line.trimmingCharacters(in: .whitespaces)
            return item.hasPrefix("- ") && item.hasSuffix(".swift") ? String(item.dropFirst(2)) : nil
        })

        let directory = root.appendingPathComponent("Tests/AlphaNoteTests")
        let files = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".swift") })

        XCTAssertEqual(files.subtracting(included).subtracting(Self.notOnIOS.keys).sorted(), [],
                       "fichiers de test absents de la liste iOS et sans raison de l'être (iOS/project.yml)")
        XCTAssertEqual(included.subtracting(files).sorted(), [], "fichiers listés pour iOS qui n'existent plus")
        XCTAssertEqual(included.intersection(Self.notOnIOS.keys).sorted(), [], "fichiers à la fois listés et déclarés macOS seulement")
        XCTAssertEqual(Set(Self.notOnIOS.keys).subtracting(files).sorted(), [], "exceptions qui n'existent plus")
    }
}
