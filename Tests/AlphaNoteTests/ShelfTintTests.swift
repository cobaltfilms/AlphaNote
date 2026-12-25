import XCTest
@testable import AlphaNote

/// Couleurs des rayons : vecteurs communs avec Android (ShelfTintTest.kt).
final class ShelfTintTests: XCTestCase {
    private struct Vectors: Decodable {
        struct Tint: Decodable { let id, fill, ink, night: String }
        struct Case: Decodable { let shelf, tint: String }
        struct Chosen: Decodable { let raw: String; let cases: [Case] }
        struct Setting: Decodable { let shelf: String; let tint: String?; let before, after: String }
        let tints: [Tint]
        let original: [Case]
        let chosen: Chosen
        let settings: [Setting]
    }

    private func vectors() throws -> Vectors {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: root.appendingPathComponent("docs/vectors/shelf-tints-v1.json")))
    }

    func testValuesMatchTheSharedVectors() throws {
        let hex = { (value: UInt32) in String(format: "%06X", value) }
        let tints = try vectors().tints
        XCTAssertEqual(tints.map(\.id), ShelfTint.allCases.map(\.rawValue))
        for (expected, tint) in zip(tints, ShelfTint.allCases) {
            XCTAssertEqual([hex(tint.shades.fill), hex(tint.shades.ink), hex(tint.shades.night)], [expected.fill, expected.ink, expected.night], tint.label)
        }
    }

    func testEveryShelfHasTheSameColourOnEveryDevice() throws {
        for item in try vectors().original {
            XCTAssertEqual(ShelfTint.original(for: item.shelf).rawValue, item.tint, item.shelf)
        }
    }

    func testChoicesWinAndAreForgottenWithTheOriginalColour() throws {
        let vectors = try vectors()
        for item in vectors.chosen.cases {
            XCTAssertEqual(ShelfTint.tint(for: item.shelf, in: vectors.chosen.raw).rawValue, item.tint, item.shelf)
        }
        for item in vectors.settings {
            XCTAssertEqual(ShelfTint.setting(item.tint.flatMap(ShelfTint.init), for: item.shelf, in: item.before), item.after, item.shelf)
        }
    }

    /// Étiquette (teinte sur son aplat léger) et puce pleine lisibles dans tous
    /// les thèmes, jour et nuit (WCAG ≥ 4,5).
    func testLabelsAreReadableInEveryTheme() {
        for theme in ColorTheme.allCases {
            for tint in ShelfTint.allCases {
                for ground in [theme.day.sidebar, theme.day.content, theme.day.window] {
                    let wash = mix(tint.shades.fill, ground, Double(Palette.washDay))
                    XCTAssertGreaterThanOrEqual(contrast(tint.shades.ink, wash), 4.5, "\(theme.label) jour \(tint.label)")
                }
                for ground in [theme.night.sidebar, theme.night.content, theme.night.window] {
                    let wash = mix(tint.shades.night, ground, Double(Palette.washNight))
                    XCTAssertGreaterThanOrEqual(contrast(tint.shades.night, wash), 4.5, "\(theme.label) nuit \(tint.label)")
                }
                XCTAssertGreaterThanOrEqual(contrast(Palette.onPastelHex, tint.shades.fill), 7, tint.label)
                XCTAssertGreaterThanOrEqual(contrast(Palette.onPastelHex, tint.shades.night), 7, tint.label)
            }
        }
    }

    func testSettingsListUsedAndProposedShelvesOnce() {
        let names = ShelfTintSettings.names(["cuisine", "Tournage Lyon"])
        XCTAssertEqual(names.filter { NoteThemes.key($0) == "cuisine" }.count, 1)
        XCTAssertTrue(names.contains("Tournage Lyon"))
        XCTAssertTrue(names.contains(SensitiveText.shelf))
    }

    private func mix(_ top: UInt32, _ bottom: UInt32, _ alpha: Double) -> UInt32 {
        [16, 8, 0].reduce(UInt32(0)) { sum, shift in
            let value = Double((top >> UInt32(shift)) & 0xFF) * alpha + Double((bottom >> UInt32(shift)) & 0xFF) * (1 - alpha)
            return sum | UInt32(value.rounded()) << UInt32(shift)
        }
    }

    private func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func luminance(_ hex: UInt32) -> Double {
            func lin(_ shift: UInt32) -> Double {
                let v = Double((hex >> shift) & 0xFF) / 255
                return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * lin(16) + 0.7152 * lin(8) + 0.0722 * lin(0)
        }
        let (l1, l2) = (luminance(a), luminance(b))
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}
