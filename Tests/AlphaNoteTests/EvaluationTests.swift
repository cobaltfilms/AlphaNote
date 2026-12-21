import XCTest
@testable import AlphaNote

/// Évaluateur arithmétique, document math, conversions et devises (sans réseau).
final class EvaluationTests: XCTestCase {
    private let evaluator = MathEvaluator()

    // MARK: - MathEvaluator : fonctions et tolérance

    func testFunctionsAndConstants() {
        XCTAssertEqual(evaluator.evaluate("sqrt(16)"), 4)
        XCTAssertEqual(evaluator.evaluate("abs(-3)"), 3)
        XCTAssertEqual(evaluator.evaluate("round(2.6)"), 3)
        XCTAssertEqual(evaluator.evaluate("floor(2.6) + ceil(2.1)"), 5)
        XCTAssertEqual(evaluator.evaluate("log(1000)")!, 3, accuracy: 1e-9)
        XCTAssertEqual(evaluator.evaluate("ln(1)"), 0)
        XCTAssertEqual(evaluator.evaluate("max(1, 7, 3)"), 7)
        XCTAssertEqual(evaluator.evaluate("min(4; 2)"), 2)
        XCTAssertEqual(evaluator.evaluate("2 pi")!, 2 * Double.pi, accuracy: 1e-9)
        XCTAssertEqual(evaluator.evaluate("π")!, Double.pi, accuracy: 1e-9)
    }

    func testFactorialAndImplicitMultiplication() {
        XCTAssertEqual(evaluator.evaluate("5!"), 120)
        XCTAssertEqual(evaluator.evaluate("3! + 1"), 7)
        XCTAssertEqual(evaluator.evaluate("2(3 + 4)"), 14)
        XCTAssertNil(evaluator.evaluate("(-1)!"))
        XCTAssertNil(evaluator.evaluate("2.5!"))
    }

    func testUnknownWordsAreIgnoredButUnknownFunctionsFail() {
        XCTAssertEqual(evaluator.evaluate("5 pommes + 3 pommes"), 8)
        XCTAssertEqual(evaluator.evaluate("10 kg + 5"), 15)
        XCTAssertNil(evaluator.evaluate("foo(3)"))
        XCTAssertNil(evaluator.evaluate("sqrt(-1)"))
        XCTAssertNil(evaluator.evaluate(""))
        XCTAssertNil(evaluator.evaluate("+"))
    }

    func testDecimalCommaAndUnicodeOperators() {
        XCTAssertEqual(evaluator.evaluate("1,5 + 1,5"), 3)
        XCTAssertEqual(evaluator.evaluate("10 − 4"), 6)
        XCTAssertEqual(evaluator.evaluate("3 × 3"), 9)
        XCTAssertEqual(evaluator.evaluate("2 ^ 3 ^ 2"), 512) // associatif à droite
        XCTAssertEqual(evaluator.evaluate("-(2 + 3)"), -5)
        XCTAssertEqual(evaluator.evaluate("--2"), 2)
    }

    func testDivisionByZeroIsRejected() {
        XCTAssertNil(evaluator.evaluate("1 / 0"))
    }

    /// Analyse récursive bornée à 64 niveaux : 20 000 « ( » (note synchronisée
    /// ou collée) faisaient déborder la pile et planter l'app.
    func testNestingDepthIsBoundedInsteadOfCrashing() {
        func nested(_ n: Int, _ open: String = "(") -> String {
            String(repeating: open, count: n) + "1" + String(repeating: ")", count: n)
        }
        XCTAssertEqual(evaluator.evaluate(nested(MathEvaluator.maxDepth)), 1)
        XCTAssertNil(evaluator.evaluate(nested(MathEvaluator.maxDepth + 1)))
        XCTAssertNil(evaluator.evaluate(nested(20_000)))
        XCTAssertNil(evaluator.evaluate(nested(20_000, "sqrt(")))
        XCTAssertEqual(evaluator.evaluate(String(repeating: "-", count: MathEvaluator.maxDepth) + "1"), 1)
        XCTAssertNil(evaluator.evaluate(String(repeating: "-", count: 20_000) + "1"))
        XCTAssertNil(evaluator.evaluate(String(repeating: "1^", count: 20_000) + "1"))
        XCTAssertEqual(evaluator.evaluate(String(repeating: "1^", count: MathEvaluator.maxDepth) + "1"), 1)
        // Long mais plat : pas concerné par la borne.
        XCTAssertEqual(evaluator.evaluate(Array(repeating: "(1)", count: 500).joined(separator: "+")), 500)
    }

    /// Le tri des virgules de « max(3,5) » lit le texte une seule fois : 16 000 « max( »
    /// de suite (64 000 caractères) prenaient plus d'une seconde, 64 000 près de vingt.
    func testMinMaxArgumentPrePassIsLinear() {
        let start = Date()
        XCTAssertNil(evaluator.evaluate(String(repeating: "max(", count: 64_000) + "1"))
        XCTAssertNil(evaluator.evaluate(String(repeating: "max(1,2", count: 8_000)))
        XCTAssertNil(evaluator.evaluate("max(1" + String(repeating: ",1", count: 20_000)))
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        // Même résultat qu'avant sur les appels imbriqués.
        XCTAssertEqual(evaluator.evaluate("max(1,2, max(3,4))"), 4)
        XCTAssertEqual(evaluator.evaluate("min(max(1,2),max(3,4),5,6)"), 2)
        XCTAssertEqual(evaluator.evaluate("max(max(1,2),3)"), 3)
        XCTAssertEqual(evaluator.evaluate("max(3,5)"), 5)
        XCTAssertEqual(evaluator.evaluate("max(1,5; 2)"), 2)
    }

    /// La note entière, pas seulement l'évaluateur : une longue ligne de « min( »
    /// imbriqués, jamais fermés ou aux arguments sans fin se calcule vite (w2-m4).
    func testLongLineOfMinCallsIsQuickInANote() {
        let document = MathDocumentEvaluator(converter: Converter(rateService: CurrencyRateService(session: .shared, persists: false)))
        let lines = [
            String(repeating: "min(", count: 16_000) + "1 =",
            String(repeating: "min(", count: 4_000) + "1" + String(repeating: ")", count: 4_000) + " =",
            String(repeating: "min(1,", count: 8_000) + "2 =",
            "min(1" + String(repeating: ",1", count: 20_000) + ") ="
        ]
        let start = Date()
        for line in lines {
            _ = document.evaluate(content: "math\n" + line)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertEqual(document.evaluate(content: "math\nmin(max(1,2),max(3,4),5,6) =").last?.transformed, "min(max(1,2),max(3,4),5,6) = 2")
    }

    // MARK: - MathDocumentEvaluator

    func testDocumentVariablesAndInlineResults() {
        let rates = CurrencyRateService(session: .shared, persists: false)
        rates.fetcher = { _ in throw URLError(.notConnectedToInternet) }
        let document = MathDocumentEvaluator(converter: Converter(rateService: rates))
        let content = """
        math: Budget
        loyer: 900
        courses: 350
        loyer + courses =
        total: loyer + courses =
        // commentaire
        total * 12 =
        """
        let output = document.transformed(content: content)
        let lines = output.components(separatedBy: "\n")
        XCTAssertEqual(lines[0], "math: Budget")
        XCTAssertEqual(lines[3], "loyer + courses = 1250")
        XCTAssertEqual(lines[4], "total: loyer + courses = 1250")
        XCTAssertEqual(lines[5], "// commentaire")
        XCTAssertEqual(lines[6], "total * 12 = 15000")
    }

    func testDocumentClearsStaleResultAndKeepsPercentVariables() {
        let document = MathDocumentEvaluator()
        let content = """
        math
        prix: 200
        remise: 15%
        prix - remise =
        2 + =
        """
        let lines = document.transformed(content: content).components(separatedBy: "\n")
        XCTAssertEqual(lines[3], "prix - remise = 170")
        XCTAssertEqual(lines[4], "2 + =", "une expression inévaluable vide sa partie droite")
    }

    func testDocumentUnitsAndMixedUnits() {
        let document = MathDocumentEvaluator()
        let content = """
        math
        10 kg + 500 g =
        3 km + 2 l =
        12 km to mi =
        """
        let lines = document.transformed(content: content).components(separatedBy: "\n")
        XCTAssertEqual(lines[1], "10 kg + 500 g = 10.5 kg")
        XCTAssertTrue(lines[2].contains("⚠︎"), "unités incompatibles : \(lines[2])")
        XCTAssertTrue(lines[3].hasPrefix("12 km to mi = 7.45"), lines[3])
    }

    func testVariableAssignmentParsing() {
        XCTAssertNotNil(MathDocumentEvaluator.parseVariableAssignment(from: "prix ht: 100"))
        XCTAssertNil(MathDocumentEvaluator.parseVariableAssignment(from: "math: titre"))
        XCTAssertNil(MathDocumentEvaluator.parseVariableAssignment(from: "10:30 + 2"))
        let withResult = MathDocumentEvaluator.parseVariableAssignment(from: "total: 2 + 2 =")
        XCTAssertEqual(withResult?.expression, "2 + 2")
        XCTAssertEqual(withResult?.showsResult, true)
    }

    // MARK: - Devises (cache, sans réseau)

    func testCurrencyConversionUsesCachedRateAndNeverBlocks() {
        let service = CurrencyRateService(session: .shared, persists: false)
        service.fetcher = { _ in throw URLError(.notConnectedToInternet) }
        service.seed(base: "USD", rates: ["EUR": 0.5, "JPY": 150])
        let converter = Converter(rateService: service)

        XCTAssertEqual(converter.convert("100 USD to EUR"), "50 EUR")
        XCTAssertEqual(converter.convert("$10 to JPY"), "1500 JPY")

        let start = Date()
        XCTAssertNil(converter.convert("10 CHF to EUR"), "taux absent → nil, pas d'attente réseau")
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
    }

    func testCurrencyParsingOfProviders() async {
        let service = CurrencyRateService(session: .shared, persists: false)
        service.fetcher = { url in
            if url.host?.contains("frankfurter") == true {
                return Data(#"{"amount":1,"base":"USD","rates":{"EUR":0.9}}"#.utf8)
            }
            throw URLError(.badServerResponse)
        }
        let snapshot = await service.refresh(base: "USD")
        XCTAssertEqual(snapshot?.rates["EUR"], 0.9)
        XCTAssertEqual(service.rate(from: "usd", to: "eur"), 0.9)
    }

    func testDocumentShowsPendingMarkerWhileRatesLoad() {
        let service = CurrencyRateService(session: .shared, persists: false)
        service.fetcher = { _ in throw URLError(.notConnectedToInternet) }
        let document = MathDocumentEvaluator(converter: Converter(rateService: service))
        let lines = document.transformed(content: "math\n10 CHF to NOK =").components(separatedBy: "\n")
        XCTAssertEqual(lines[1], "10 CHF to NOK = …")
    }

    func testRelativePercentAfterPlusOrMinus() {
        let evaluator = MathEvaluator()
        XCTAssertEqual(evaluator.evaluate("100 - 20%"), 80)
        XCTAssertEqual(evaluator.evaluate("200 + 10%"), 220)
        XCTAssertEqual(evaluator.evaluate("50% of 200"), 100)
        XCTAssertEqual(evaluator.evaluate("20% + 5"), 5.2)
    }

    // MARK: - Devises : fournisseurs réunis, taux indisponible, essais espacés

    private func frankfurterAndERAPI(
        frankfurter: String?, erapi: String?, counter: Counter? = nil
    ) -> CurrencyRateService {
        let service = CurrencyRateService(session: .shared, persists: false)
        service.fetcher = { url in
            counter?.increment()
            let body = url.host?.contains("frankfurter") == true ? frankfurter : erapi
            guard let body else { throw URLError(.cannotConnectToHost) }
            return Data(body.utf8)
        }
        return service
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    /// MAD, XOF, TND, AED… ne sont pas chez Frankfurter : sans le second fournisseur,
    /// « 100 EUR to MAD » restait sur « … » pour toujours.
    func testCurrencyProvidersAreMergedSoCurrenciesMissingFromFrankfurterConvert() async {
        let service = frankfurterAndERAPI(
            frankfurter: #"{"base":"EUR","rates":{"USD":1.1}}"#,
            erapi: #"{"result":"success","rates":{"USD":1.2,"MAD":10.8}}"#
        )
        let snapshot = await service.refresh(base: "EUR")
        XCTAssertEqual(snapshot?.rates["USD"], 1.1, "Frankfurter d'abord")
        XCTAssertEqual(snapshot?.rates["MAD"], 10.8)
        XCTAssertNotEqual(snapshot?.partial, true)
        let converter = Converter(rateService: service)
        XCTAssertEqual(converter.convert("100 EUR to MAD"), "1080 MAD")
        // Les deux ont répondu : une devise qu'aucun ne cote n'attend plus un taux.
        XCTAssertTrue(service.isUnavailable(from: "EUR", to: "NOK"))
        XCTAssertFalse(service.isUnavailable(from: "EUR", to: "MAD"))
        let lines = MathDocumentEvaluator(converter: converter)
            .transformed(content: "math\n10 EUR to NOK =").components(separatedBy: "\n")
        XCTAssertEqual(lines[1], "10 EUR to NOK = ⚠︎ taux indisponible")
    }

    /// Un fournisseur en panne ne rend pas une devise « indisponible » : elle peut venir au prochain essai.
    func testAMissingQuoteIsNotUnavailableWhileAProviderIsDown() async {
        let service = frankfurterAndERAPI(frankfurter: #"{"base":"EUR","rates":{"USD":1.1}}"#, erapi: nil)
        let snapshot = await service.refresh(base: "EUR")
        XCTAssertEqual(snapshot?.partial, true)
        XCTAssertNil(service.rate(from: "EUR", to: "MAD"))
        XCTAssertFalse(service.isUnavailable(from: "EUR", to: "MAD"))
        XCTAssertEqual(service.rate(from: "EUR", to: "USD"), 1.1)
    }

    func testRefreshAttemptsAreSpacedAndLimitedToKnownCurrencies() async throws {
        let counter = Counter()
        let service = frankfurterAndERAPI(frankfurter: nil, erapi: nil, counter: counter)
        // « abc » n'est pas une devise : jamais de requête.
        service.requestRefresh(base: "ABC")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(counter.count, 0)
        // Un essai échoué (2 fournisseurs) puis une demande immédiate : pas de nouvelle requête.
        _ = await service.refresh(base: "CHF")
        XCTAssertEqual(counter.count, 2)
        service.requestRefresh(base: "CHF")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(counter.count, 2, "une minute entre deux essais pour une même devise")
    }

    /// Un cache sans le champ « partial » (écrit avant lui, ou par une version qui ne
    /// l'écrivait que vrai) ne dit pas si les deux fournisseurs ont répondu : il est lu
    /// comme partiel. Une devise absente est redemandée, au lieu d'être « indisponible »
    /// pendant une heure (w2-m6). Le champ est désormais toujours écrit.
    func testCacheWithoutPartialFieldIsReadAsPartial() async throws {
        let counter = Counter()
        let service = frankfurterAndERAPI(frankfurter: nil, erapi: nil, counter: counter)
        let fresh = Date().timeIntervalSinceReferenceDate
        service.load(cache: Data(#"{"USD":{"base":"USD","fetchedAt":\#(fresh),"rates":{"EUR":0.9}}}"#.utf8))
        XCTAssertEqual(service.rate(from: "USD", to: "EUR"), 0.9)
        XCTAssertEqual(counter.count, 0, "taux présent et frais : pas de requête")
        XCTAssertFalse(service.isUnavailable(from: "USD", to: "MAD"), "elle peut venir au prochain essai")
        XCTAssertNil(service.rate(from: "USD", to: "MAD"))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(counter.count, 2, "la devise absente est redemandée aux deux fournisseurs")

        let complete = CurrencyRateService(session: .shared, persists: false)
        complete.seed(base: "USD", rates: ["EUR": 0.9])
        XCTAssertTrue(complete.isUnavailable(from: "USD", to: "MAD"), "instantané complet : pas cotée")
        let written = try JSONEncoder().encode(CurrencyRateService.Snapshot(base: "USD", fetchedAt: Date(), rates: ["EUR": 0.9], partial: false))
        XCTAssertTrue(String(decoding: written, as: UTF8.self).contains(#""partial":false"#))
    }

    // MARK: - Conversions : plus de plantage, unités communes

    /// « 1e20 km en mm » donnait un résultat entier au-delà d'Int64 : `Int64(value)` plantait l'app.
    func testHugeConversionsDoNotCrashAndInfinityIsRejected() {
        let converter = Converter(rateService: CurrencyRateService(session: .shared, persists: false))
        // 15 chiffres significatifs, puis des zéros : pas les chiffres du binaire (w2-m2).
        XCTAssertEqual(converter.convert("100000000000000000000 km to mm"), "100000000000000000000000000 mm")
        XCTAssertNil(converter.convert("1e308 km to mm"), "infini : pas de résultat")
        XCTAssertEqual(MathDocumentEvaluator.format(1e300).isEmpty, false)
        XCTAssertEqual(MathDocumentEvaluator.format(-1e20), "-100000000000000000000")
    }

    func testBothPlatformsShareOneUnitTable() {
        let converter = Converter(rateService: CurrencyRateService(session: .shared, persists: false))
        XCTAssertEqual(converter.convert("2 h to min"), "120 min")
        XCTAssertEqual(converter.convert("1 t to kg"), "1000 kg")
        XCTAssertEqual(converter.convert("1 cl to ml"), "10 ml")
        XCTAssertEqual(converter.convert("1 tbsp to tsp"), "3 tsp")
        XCTAssertEqual(converter.convert("1 st to kg"), "6.3503 kg")
        XCTAssertEqual(converter.convert("1 m³ to l"), "1000 l")
        XCTAssertEqual(converter.convert("1 cup to ml"), "236.5882 ml", "tasse américaine, comme Android")
        XCTAssertEqual(converter.convert("1 lb to kg"), "0.4536 kg")
        XCTAssertEqual(converter.convert("30 c to f"), "86 °F")
    }

    func testAmbiguousInIsReadAsInchesBeforeTo() {
        let converter = Converter(rateService: CurrencyRateService(session: .shared, persists: false))
        XCTAssertEqual(converter.convert("10 in to cm"), "25.4 cm")
        XCTAssertEqual(converter.convert("10 cm in in"), "3.937 in")
        XCTAssertEqual(converter.convert("10 km + 5 km to mi"), nil, "le calcul se fait au niveau du document")
        let lines = MathDocumentEvaluator(converter: converter)
            .transformed(content: "math\n10 km + 5 km to mi =").components(separatedBy: "\n")
        XCTAssertEqual(lines[1], "10 km + 5 km to mi = 9.3206 mi")
    }
}
