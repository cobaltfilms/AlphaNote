import XCTest

/// Apple Intelligence sur l'appareil seulement : `SystemLanguageModel`. Le
/// modèle de Private Cloud Compute enverrait le texte aux serveurs d'Apple ;
/// aucune source de l'app (Mac, iOS) ne doit y faire référence.
final class OnDeviceModelOnlyTests: XCTestCase {

    func testNoSourceUsesPrivateCloudCompute() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        // Nom découpé : ce test ne se trouve pas lui-même s'il est un jour parcouru.
        let forbidden = ["PrivateCloudCompute", "LanguageModel"].joined()
        var scanned = 0
        var offenders: [String] = []
        for folder in ["Sources", "iOS/App"] {
            let base = root.appendingPathComponent(folder)
            XCTAssertTrue(FileManager.default.fileExists(atPath: base.path), folder)
            let files = try XCTUnwrap(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                scanned += 1
                if try String(contentsOf: file, encoding: .utf8).contains(forbidden) {
                    offenders.append(file.path.replacingOccurrences(of: root.path + "/", with: ""))
                }
            }
        }
        XCTAssertGreaterThan(scanned, 50, "les sources n'ont pas été trouvées")
        XCTAssertTrue(offenders.isEmpty, "Private Cloud Compute est interdit (texte envoyé à Apple) : \(offenders)")
    }
}
