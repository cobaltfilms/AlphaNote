import XCTest
@testable import AlphaNote

/// Calculs du métier (TVA, dates, tailles, débits, images, timecode), mêmes
/// cas qu'Android (MathUnitVectorTest.kt) : docs/vectors/math-units.json.
final class MathUnitVectorTests: XCTestCase {
    private func vectors() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/math-units.json")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        return try XCTUnwrap(object as? [String: Any])
    }

    private func today(_ vectors: [String: Any]) throws -> QuantityCalculator.Day {
        let parts = try XCTUnwrap(vectors["today"] as? String).split(separator: "-").compactMap { Int($0) }
        return QuantityCalculator.Day(year: parts[0], month: parts[1], day: parts[2])
    }

    /// Sans réseau : aucun cas n'a besoin d'un taux de change.
    private func converter() -> Converter {
        let service = CurrencyRateService(session: .shared, persists: false)
        service.fetcher = { _ in throw URLError(.notConnectedToInternet) }
        return Converter(rateService: service)
    }

    /// « fr » : virgule et espace fine ; « en » : point, sans séparateur (le défaut du fichier).
    private func style(_ item: [String: Any], _ vectors: [String: Any]) -> NumberStyle {
        ((item["locale"] as? String) ?? (vectors["locale"] as? String) ?? "en") == "fr" ? .comma : .dot
    }

    func testExpressions() throws {
        let vectors = try vectors()
        let day = try today(vectors)
        let items = try XCTUnwrap(vectors["expressions"] as? [[String: Any]])
        XCTAssertGreaterThan(items.count, 130)
        XCTAssertEqual(Set(items.map { "\($0["in"]!)|\($0["locale"] ?? "")" }).count, items.count, "cas en double")
        let converter = converter()
        for item in items {
            let input = item["in"] as! String
            let evaluator = MathDocumentEvaluator(converter: converter, today: day, numberStyle: style(item, vectors))
            XCTAssertEqual(evaluator.evaluateExpression(input)?.display, item["out"] as? String, input)
        }
    }

    func testDocuments() throws {
        let vectors = try vectors()
        for item in try XCTUnwrap(vectors["documents"] as? [[String: Any]]) {
            let evaluator = MathDocumentEvaluator(converter: converter(), today: try today(vectors), numberStyle: style(item, vectors))
            let input = item["in"] as! String
            let output = item["out"] as! String
            XCTAssertEqual(MathInlineApplier.withResults(input, evaluator: evaluator), output, input)
            // Une note calculée est un point fixe, recalculée ou reçue.
            XCTAssertEqual(MathInlineApplier.withResults(output, evaluator: evaluator), output, "stable : \(output)")
        }
    }

    /// Une note reçue d'un appareil de l'autre langue : un résultat de même valeur
    /// et de même unité garde son écriture, dans les deux sens ; un résultat faux
    /// est réécrit dans l'écriture d'ici.
    func testOtherLanguageResultsAreKept() throws {
        let vectors = try vectors()
        let cases = try XCTUnwrap(vectors["pingPong"] as? [[String: Any]])
        XCTAssertEqual(Set(cases.compactMap { $0["locale"] as? String }), ["fr", "en"])
        for item in cases {
            let evaluator = MathDocumentEvaluator(converter: converter(), today: try today(vectors), numberStyle: style(item, vectors))
            let input = item["in"] as! String
            let output = item["out"] as! String
            XCTAssertEqual(MathInlineApplier.withResults(input, evaluator: evaluator), output, input)
            XCTAssertEqual(MathInlineApplier.withResults(output, evaluator: evaluator), output, "stable : \(output)")
            // L'autre appareil relit la note : rien ne change non plus.
            let other = MathDocumentEvaluator(converter: converter(), today: try today(vectors),
                                              numberStyle: style(item, vectors) == .comma ? .dot : .comma)
            XCTAssertEqual(MathInlineApplier.withResults(output, evaluator: other), output, "autre langue : \(output)")
        }
    }

    func testNumberStyles() {
        XCTAssertEqual(NumberText.format(148.5, style: .comma), "148,5")
        XCTAssertEqual(NumberText.format(132_840, style: .comma), "132\u{202F}840")
        XCTAssertEqual(NumberText.format(-1_234_567.25, style: .comma), "-1\u{202F}234\u{202F}567,25")
        XCTAssertEqual(NumberText.format(999, style: .comma), "999")
        XCTAssertEqual(NumberText.format(132_840, style: .dot), "132840")
        XCTAssertEqual(NumberText.format(1e20, style: .comma), "100\u{202F}000\u{202F}000\u{202F}000\u{202F}000\u{202F}000\u{202F}000")
        XCTAssertTrue(MathDocumentEvaluator.sameResult(" 148,5 Go", "148.5 Go"))
        XCTAssertTrue(MathDocumentEvaluator.sameResult("132840 images", "132\u{202F}840 images"))
        XCTAssertFalse(MathDocumentEvaluator.sameResult("148,4 Go", "148.5 Go"))
        XCTAssertFalse(MathDocumentEvaluator.sameResult("148,5 Mo", "148.5 Go"))
    }

    /// Le réglage : 21 % par défaut, une valeur hors de 0–100 % revient à 21 %.
    /// Il ne change plus le calcul d'une ligne : seulement la ligne que ⌘K écrit.
    func testVATSetting() {
        let key = MathSettings.vatRateKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertEqual(MathSettings.vatRate, 21)
        UserDefaults.standard.set(6.0, forKey: key)
        XCTAssertEqual(MathSettings.vatRate, 6)
        // Une ligne sans taux reste à 21 %, quel que soit le réglage de l'appareil.
        XCTAssertEqual(MathDocumentEvaluator(converter: converter(), numberStyle: .dot).evaluateExpression("100 HT en TTC")?.display, "121")
        UserDefaults.standard.set(150.0, forKey: key)
        XCTAssertEqual(MathSettings.vatRate, 21)
        // Ce que tape le champ des réglages.
        XCTAssertEqual(MathSettings.parse("5,5"), 5.5)
        XCTAssertEqual(MathSettings.parse("6,5"), 6.5)
        XCTAssertEqual(MathSettings.parse(" 6 % "), 6)
        XCTAssertEqual(MathSettings.parse("0"), 0)
        XCTAssertNil(MathSettings.parse(""))
        XCTAssertNil(MathSettings.parse("101"))
        XCTAssertNil(MathSettings.parse("150"))
        XCTAssertNil(MathSettings.parse("-1"))
        XCTAssertNil(MathSettings.parse("abc"))
        // Validation du champ (Entrée ou sortie) : un texte refusé garde le taux enregistré.
        XCTAssertEqual(MathSettings.commit("6 %", current: 21).rate, 6)
        XCTAssertFalse(MathSettings.commit("6 %", current: 21).rejected)
        for refused in ["", "101", "abc"] {
            let outcome = MathSettings.commit(refused, current: 6)
            XCTAssertEqual(outcome.rate, 6, refused)
            XCTAssertTrue(outcome.rejected, refused)
        }
    }

    /// ⌘K écrit le taux du réglage dans la ligne quand il n'est pas 21 %.
    func testCommandLineWritesTheRate() {
        XCTAssertEqual(QuantityCalculator.commandLine("100 HT en TTC", vatRate: 21, style: .dot), "100 HT en TTC")
        XCTAssertEqual(QuantityCalculator.commandLine("100 HT en TTC", vatRate: 6, style: .dot), "100 HT en TTC (6 %)")
        XCTAssertEqual(QuantityCalculator.commandLine("100 HT en TTC", vatRate: 5.5, style: .comma), "100 HT en TTC (5,5 %)")
        XCTAssertEqual(QuantityCalculator.commandLine("TVA sur 250", vatRate: 6, style: .dot), "TVA sur 250 (6 %)")
        XCTAssertEqual(QuantityCalculator.commandLine("100 HT en TTC à 12 %", vatRate: 6, style: .dot), "100 HT en TTC à 12 %")
        XCTAssertEqual(QuantityCalculator.commandLine("2 To à 400 Mo/s", vatRate: 6, style: .dot), "2 To à 400 Mo/s")
        // Mots d'appel retirés avant de reconnaître la phrase.
        XCTAssertEqual(QuantityCalculator.cleanedQuestion("calcule 100 HT en TTC"), "100 HT en TTC")
        XCTAssertEqual(QuantityCalculator.cleanedQuestion("Convertis 1 Go en Mo ?"), "1 Go en Mo")
        XCTAssertEqual(QuantityCalculator.cleanedQuestion("calcule-moi : 2 To à 400 Mo/s ="), "2 To à 400 Mo/s")
        XCTAssertEqual(QuantityCalculator.cleanedQuestion("combien de Go pour 90 min à 220 Mb/s"), "combien de Go pour 90 min à 220 Mb/s")
    }

    /// Une longue note de calculs du métier reste rapide à recalculer à chaque frappe.
    func testLongNoteWithUnitLinesIsFast() {
        var lines = ["math"]
        for index in 0..<50 {
            lines.append("\(index + 1) Go à 400 Mo/s =")
            lines.append("01:00:\(String(format: "%02d", index % 60)):00 + 00:00:10:12 à 25 fps =")
            lines.append("\(index) HT en TTC =")
            lines.append("poste \(index) + \(index) * 3 =")
            lines.append("d\(index): 1h\(String(format: "%02d", index % 60)) * 2 =")
            lines.append("d\(index) * 5 en min =")
            lines.append("\(index + 10) km en m =")
            lines.append("dans \(index) jours =")
        }
        XCTAssertEqual(lines.count, 401)
        let text = lines.joined(separator: "\n")
        let evaluator = MathDocumentEvaluator(converter: converter(), today: .init(year: 2026, month: 12, day: 21), numberStyle: .comma)
        let start = Date()
        _ = evaluator.evaluate(content: text)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 0.5, "400 lignes : \(elapsed) s")
    }
}
