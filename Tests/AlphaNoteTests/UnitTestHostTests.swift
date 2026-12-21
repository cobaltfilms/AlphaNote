import XCTest
@testable import AlphaNote

/// Sur iOS, les tests unitaires tournent dans l'app elle-même (hôte de test).
/// Son travail de lancement (ouvrir la vraie base, synchro, boîte de partage,
/// rappels) ne doit alors pas avoir lieu : lancé en retard, il écrivait dans
/// la base en mémoire qu'un test venait d'installer (13 notes inattendues dans
/// TimerRequestTests, w2-ios2). Les tests d'interface lancent l'app
/// normalement : leur processus n'a ni `XCTestBundlePath` ni
/// `XCTestConfigurationFilePath` (les tests d'interface le confirment : l'app
/// y montre ses notes).
final class UnitTestHostTests: XCTestCase {
    func testHostIsRecognizedFromXcodeTestConfiguration() {
        XCTAssertTrue(UnitTestHost.isHostingUnitTests(environment: ["XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration"]))
    }

    /// Xcode récent : la configuration est vide, le paquet à charger est nommé
    /// (relevé dans l'hôte du simulateur).
    func testHostIsRecognizedFromTheInjectedTestBundle() {
        XCTAssertTrue(UnitTestHost.isHostingUnitTests(environment: [
            "XCTestConfigurationFilePath": "",
            "XCTestBundlePath": "PlugIns/AlphaNoteTests.xctest",
            "XCTestSessionIdentifier": "A1B2"
        ]))
    }

    func testNormalLaunchIsNotATestHost() {
        XCTAssertFalse(UnitTestHost.isHostingUnitTests(environment: [:]))
        XCTAssertFalse(UnitTestHost.isHostingUnitTests(environment: ["XCTestConfigurationFilePath": ""]))
        XCTAssertFalse(UnitTestHost.isHostingUnitTests(environment: ["XCTestBundlePath": ""]))
        // Tests d'interface : l'app lancée par XCUIApplication, avec ses arguments.
        XCTAssertFalse(UnitTestHost.isHostingUnitTests(environment: ["HOME": "/tmp", "XCTestSessionIdentifier": "A1B2"]))
    }

    #if os(iOS)
    /// Le test tourne dans l'app : son `init` n'a rien installé. TimerNotifier
    /// y brancherait les notifications de tous les minuteurs que les tests démarrent.
    @MainActor
    func testAppLaunchWorkDidNotRunInTheTestHost() {
        XCTAssertTrue(UnitTestHost.isHostingUnitTests())
        XCTAssertNil(TimerSession.onStateChange, "TimerNotifier.install() ne tourne pas dans l'hôte de test")
        XCTAssertNil(TimerSession.onForgotten, "TimerNotifier.install() ne tourne pas dans l'hôte de test")
    }
    #endif
}
