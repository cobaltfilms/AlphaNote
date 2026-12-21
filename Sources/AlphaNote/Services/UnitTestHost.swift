import Foundation

/// Sur iOS, les tests unitaires tournent dans l'app elle-même (hôte de test) :
/// Xcode la lance, puis charge le paquet de tests dans son processus. Le travail
/// de lancement de l'app (ouvrir la vraie base, synchro, boîte de partage,
/// rappels, notifications de minuteur) n'a alors rien à y faire, et il écrivait
/// dans la base en mémoire qu'un test venait d'installer quand la scène devenait
/// active en retard.
///
/// Xcode dit à l'hôte quel paquet charger : `XCTestBundlePath` (Xcode récents,
/// où `XCTestConfigurationFilePath` est présent mais vide) ou
/// `XCTestConfigurationFilePath` (versions plus anciennes). Les tests
/// d'interface lancent l'app normalement (XCUIApplication), dans un processus
/// qui n'a ni l'une ni l'autre : ils ne sont pas concernés.
enum UnitTestHost {
    /// `environment` : celui du processus ; les tests y mettent le leur.
    static func isHostingUnitTests(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        ["XCTestBundlePath", "XCTestConfigurationFilePath"].contains { !(environment[$0] ?? "").isEmpty }
    }
}
