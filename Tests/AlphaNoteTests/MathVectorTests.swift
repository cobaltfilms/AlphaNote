import XCTest
@testable import AlphaNote

/// Calculs des notes math, mêmes cas qu'Android (MathVectorTest.kt) :
/// docs/vectors/math-notes.json. Les résultats sont écrits dans la note
/// synchronisée : si les deux plateformes écrivaient autrement, chaque appareil
/// réécrirait la ligne de l'autre sans fin.
final class MathVectorTests: XCTestCase {
    private func vectors() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/math-notes.json")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        return try XCTUnwrap(object as? [String: Any])
    }

    private func cases(_ name: String) throws -> [[String: Any]] {
        try XCTUnwrap(vectors()[name] as? [[String: Any]], name)
    }

    /// Taux injectés, jamais de réseau.
    private func converter() throws -> Converter {
        let service = CurrencyRateService(session: .shared, persists: false)
        service.fetcher = { _ in throw URLError(.notConnectedToInternet) }
        for entry in try cases("rates") {
            service.seed(base: entry["base"] as! String, rates: entry["rates"] as! [String: Double])
        }
        return Converter(rateService: service)
    }

    func testEvaluate() throws {
        let evaluator = MathEvaluator()
        let items = try cases("evaluate")
        XCTAssertGreaterThan(items.count, 100)
        for item in items {
            let input = item["in"] as! String
            let result = evaluator.evaluate(input)
            if let expected = (item["out"] as? NSNumber)?.doubleValue {
                guard let result else { XCTFail("« \(input) » : attendu \(expected), obtenu rien"); continue }
                XCTAssertEqual(result, expected, accuracy: max(1e-9, abs(expected) * 1e-12), input)
            } else {
                XCTAssertNil(result, "« \(input) » : attendu rien")
            }
        }
    }

    func testFormat() throws {
        let items = try cases("format")
        XCTAssertGreaterThan(items.count, 30)
        for item in items {
            let value = (item["in"] as! NSNumber).doubleValue
            XCTAssertEqual(MathDocumentEvaluator.format(value), item["out"] as? String, "\(value)")
        }
    }

    func testConvert() throws {
        let converter = try converter()
        let items = try cases("convert")
        XCTAssertGreaterThan(items.count, 70)
        for item in items {
            let input = item["in"] as! String
            XCTAssertEqual(converter.convert(input), item["out"] as? String, input)
        }
    }

    /// Texte et curseur après le calcul, comme l'éditeur les applique.
    private func apply(_ text: String, caret: Int? = nil, typed: Bool = false, received: Bool = false,
                       with converter: Converter) -> (text: String, caret: Int) {
        // Le fichier est écrit en « en » (point décimal) : la langue de la machine n'y change rien.
        let document = MathDocumentEvaluator(converter: converter, numberStyle: .dot)
        let edits = MathInlineApplier.edits(for: text, caret: caret, evaluator: document, received: received)
        return (
            MathInlineApplier.apply(edits, to: text),
            caret.map { MathInlineApplier.adjustedCaret($0, after: edits, typed: typed) } ?? 0
        )
    }

    func testDocuments() throws {
        let converter = try converter()
        let items = try cases("documents")
        XCTAssertGreaterThan(items.count, 90)
        for item in items {
            let input = item["in"] as! String
            XCTAssertEqual(apply(input, with: converter).text, item["out"] as? String, input)
        }
    }

    /// Une note calculée est un point fixe : la recalculer (sur place, ou reçue d'un autre
    /// appareil) ne change plus rien. Sans cela, une valeur arrondie reprise comme définition
    /// (« tiers = 0.3333 » après « tiers = 1/3 ») dériverait à chaque passage.
    func testCalculatedNotesAreStable() throws {
        let converter = try converter()
        for item in try cases("documents") {
            let output = item["out"] as! String
            XCTAssertEqual(apply(output, with: converter).text, output, "sur place : \(output)")
            XCTAssertEqual(apply(output, received: true, with: converter).text, output, "reçue : \(output)")
        }
        for item in try cases("received") {
            let output = item["out"] as! String
            XCTAssertEqual(apply(output, received: true, with: converter).text, output, "reçue : \(output)")
        }
    }

    /// Une version reçue (autre appareil, ouverture de la note) est montrée telle qu'elle
    /// est arrivée, même avec un résultat faux ou calculé avec d'autres taux : seule la
    /// prochaine modification faite ici (`local`) écrit les résultats.
    func testReceivedVersionsAreShownAsTheyArrived() throws {
        let converter = try converter()
        let items = try cases("received")
        XCTAssertGreaterThan(items.count, 10)
        for item in items {
            let input = item["in"] as! String
            XCTAssertEqual(item["out"] as? String, input, "une version reçue n'est jamais réécrite : \(input)")
            XCTAssertEqual(apply(input, received: true, with: converter).text, input, input)
            XCTAssertEqual(apply(input, with: converter).text, item["local"] as? String, "modification locale : \(input)")
        }
    }

    /// Deux appareils aux taux différents : chacun écrit les siens quand on modifie la note
    /// chez lui, et montre la version de l'autre telle quelle. Avant, chaque réception
    /// réécrivait le résultat de l'autre, qui le réécrivait à son tour, sans fin.
    func testTwoDevicesWithOtherRatesDoNotRewriteEachOther() throws {
        let deviceA = try converter() // 1 USD = 0,5 EUR
        let otherRates = CurrencyRateService(session: .shared, persists: false)
        otherRates.fetcher = { _ in throw URLError(.notConnectedToInternet) }
        otherRates.seed(base: "USD", rates: ["EUR": 0.6])
        let deviceB = Converter(rateService: otherRates)

        let writtenOnA = apply("math\n100 USD to EUR =", with: deviceA).text
        XCTAssertEqual(writtenOnA, "math\n100 USD to EUR = 50 EUR")
        XCTAssertEqual(apply(writtenOnA, received: true, with: deviceB).text, writtenOnA, "B montre la version de A")
        let editedOnB = apply(writtenOnA + "\n2 + 2 =", with: deviceB).text
        XCTAssertEqual(editedOnB, "math\n100 USD to EUR = 60 EUR\n2 + 2 = 4", "une frappe chez B écrit les taux de B")
        XCTAssertEqual(apply(editedOnB, received: true, with: deviceA).text, editedOnB, "A montre la version de B")
    }

    /// Une version reçue qui ne diffère que par l'écriture n'est pas réécrite : sinon
    /// deux appareils qui écrivent autrement se réécriraient l'un l'autre sans fin.
    func testFormattingDifferencesDoNotMakeTwoDevicesRewriteEachOther() throws {
        let converter = try converter()
        // Ce qu'écrivait un appareil plus ancien (arrondi à la moitié paire, unités en minuscules).
        let older = "math\n1/32 = 0.0313\n30 c to f = 86 f\n5 m² + 3 m² = 8 m2\nround(2.5) = 3"
        XCTAssertEqual(apply(older, received: true, with: converter).text, older)
        // Même version, calculée sur place (pas reçue) : elle est mise au format courant.
        let local = apply(older, with: converter).text
        XCTAssertEqual(local, "math\n1/32 = 0.0312\n30 c to f = 86 °F\n5 m² + 3 m² = 8 m²\nround(2.5) = 3")
        // Et la version courante est stable, reçue ou non.
        XCTAssertEqual(apply(local, received: true, with: converter).text, local)
        XCTAssertEqual(apply(local, with: converter).text, local)
        // Écriture locale d'un coup (⌘K, passage en math) : tous les résultats.
        XCTAssertEqual(MathInlineApplier.withResults(older, evaluator: MathDocumentEvaluator(converter: converter, numberStyle: .dot)), local)
    }

    func testCaret() throws {
        let converter = try converter()
        let items = try cases("caret")
        XCTAssertGreaterThan(items.count, 8)
        for item in items {
            let input = item["in"] as! String
            let result = apply(input, caret: item["caret"] as? Int, typed: item["typed"] as! Bool, with: converter)
            XCTAssertEqual(result.text, item["out"] as? String, input)
            XCTAssertEqual(result.caret, item["outCaret"] as? Int, input)
        }
    }

    /// ⌘K : une conversion de devises est notée même sans taux en cache.
    func testCurrencyQuestionsAreRecognisedWithoutCachedRates() throws {
        let items = try cases("currencyLike")
        XCTAssertGreaterThan(items.count, 10)
        for item in items {
            let input = item["in"] as! String
            XCTAssertEqual(AIStore.looksLikeCurrencyConversion(input), item["out"] as? Bool, input)
        }
    }

    /// ⌘K : la ligne écrite pour une conversion finit par « = », même avec un symbole monétaire.
    func testCommandBarWritesAConversionLineThatEndsWithEquals() {
        XCTAssertEqual(AIStore.conversionExpressionCandidate(from: "100 € en usd"), "100 € en usd =")
        XCTAssertEqual(AIStore.conversionExpressionCandidate(from: "$10 to JPY ?"), "$10 to JPY =")
        XCTAssertEqual(AIStore.conversionExpressionCandidate(from: "  100 usd to eur = "), "100 usd to eur =")
        XCTAssertEqual(AIStore.conversionExpressionCandidate(from: "combien font 12 km en mi ?"), "12 km en mi =")
    }
}
