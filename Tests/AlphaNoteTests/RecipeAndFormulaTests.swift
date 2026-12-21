import XCTest
@testable import AlphaNote

private struct CannedTransport: JEVTransport {
    let data: Data
    func post(url: URL, body: Data, delaiMs: Int, headers: [String: String]) async throws -> Data { data }
}

private func chatCompletion(_ content: String, model: String = "/models/Qwen3-8B-Q4_K_M.gguf") -> Data {
    let object: [String: Any] = [
        "model": model,
        "choices": [["message": ["role": "assistant", "content": content]]]
    ]
    return try! JSONSerialization.data(withJSONObject: object)
}

final class RecipeIngredientExtractorTests: XCTestCase {

    func testJSONLDRecipeIsRead() {
        let html = """
        <html><head><script type="application/ld+json">
        {"@context":"https://schema.org","@type":"Recipe","name":"Crêpes",
         "recipeIngredient":["250 g de farine","4 œufs","50 cl de lait"]}
        </script></head></html>
        """
        let recipe = RecipeIngredientExtractor.extract(fromHTML: html)
        XCTAssertEqual(recipe?.title, "Crêpes")
        XCTAssertEqual(recipe?.ingredients, ["250 g de farine", "4 œufs", "50 cl de lait"])
    }

    func testRecipeInsideGraphWithTypeArrayAndEntities() {
        let html = """
        <script type='application/ld+json'>
        {"@graph":[{"@type":"WebPage","name":"Site"},
                   {"@type":["Recipe","NewsArticle"],"name":"Tarte &amp; pommes",
                    "recipeIngredient":["1 p&acirc;te bris&eacute;e","4 pommes","4 pommes"," "]}]}
        </script>
        """
        let recipe = RecipeIngredientExtractor.extract(fromHTML: html)
        XCTAssertEqual(recipe?.title, "Tarte & pommes")
        XCTAssertEqual(recipe?.ingredients, ["1 pâte brisée", "4 pommes"], "doublons et vides retirés")
    }

    func testInvalidJSONLDFallsBackToMicrodata() {
        let html = """
        <script type="application/ld+json">{ cassé </script>
        <ul><li itemprop="recipeIngredient"><span>200 g</span> de sucre</li>
        <li itemprop="recipeIngredient">1 pincée de sel</li></ul>
        """
        XCTAssertEqual(RecipeIngredientExtractor.extract(fromHTML: html)?.ingredients, ["200 g de sucre", "1 pincée de sel"])
    }

    func testNamesOnlyRecipeTakesQuantitiesFromVisibleList() {
        // Cas papillesetpupilles.fr : JSON-LD sans quantités, liste visible complète.
        let html = """
        <script type="application/ld+json">{"@type":"Recipe","name":"Poulet mafé",
         "recipeIngredient":["Ail","Carottes","Huile d'olive","Oignons","Patates douces","Poulet entier"]}</script>
        <nav><ul><li>Accueil</li><li>Recettes</li></ul></nav>
        <h2>Ingrédients</h2>
        <p>Il vous faut pour 8/10 personnes :</p>
        <ul><li>1 <a href="#"><strong>poulet</strong></a> fermier</li>
        <li>12 gousses d&rsquo;<a href="#">ail</a></li>
        <li>3 cuillères à soupe d&rsquo;huile d&rsquo;olive</li>
        <li>1 oignon</li><li>4 carottes (225 g)</li><li>1 patate douce</li>
        <li>Pour terminer :</li><li>1 pincée de sel</li></ul>
        <h2>Préparation</h2><ul><li>Coupez le poulet en morceaux.</li></ul>
        """
        let recipe = RecipeIngredientExtractor.extract(fromHTML: html)
        XCTAssertEqual(recipe?.title, "Poulet mafé")
        XCTAssertEqual(recipe?.ingredients, [
            "1 poulet fermier", "12 gousses d’ail", "3 cuillères à soupe d’huile d’olive",
            "1 oignon", "4 carottes (225 g)", "1 patate douce", "1 pincée de sel"
        ])
    }

    func testNamesOnlyRecipeWithoutMatchingListKeepsNames() {
        let html = """
        <script type="application/ld+json">{"@type":"Recipe","recipeIngredient":["Ail","Carottes","Poulet"]}</script>
        <h2>Ingrédients</h2><ul><li>Accueil</li><li>Contact</li></ul>
        """
        XCTAssertEqual(RecipeIngredientExtractor.extract(fromHTML: html)?.ingredients, ["Ail", "Carottes", "Poulet"])
    }

    func testPageWithoutRecipeIsNil() {
        let html = #"<script type="application/ld+json">{"@type":"Article","name":"x"}</script>"#
        XCTAssertNil(RecipeIngredientExtractor.extract(fromHTML: html))
    }

    private static func sharedRecipeVectors(file: StaticString = #filePath) throws -> Data {
        let url = URL(fileURLWithPath: "\(file)")
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/recipe-pages.json")
        return try Data(contentsOf: url)
    }

    /// Pages inventées partagées avec Android (docs/vectors/recipe-pages.json,
    /// lues aussi par RecipeIngredientExtractorTest.kt) : JSON-LD à retours à
    /// la ligne bruts ou sous enveloppe CDATA, ingrédients en une chaîne,
    /// microdonnées imbriquées, apostrophes, `itemprop="ingredients"`, scripts
    /// et commentaires en ligne avant la liste.
    func testSharedRecipePages() throws {
        struct Page: Decodable {
            let name: String
            let html: String
            let title: String?
            let ingredients: [String]?
        }
        struct Pages: Decodable { let cases: [Page] }
        let pages = try JSONDecoder().decode(Pages.self, from: Self.sharedRecipeVectors()).cases
        XCTAssertGreaterThan(pages.count, 10)
        for page in pages {
            let recipe = RecipeIngredientExtractor.extract(fromHTML: page.html)
            XCTAssertEqual(recipe?.ingredients, page.ingredients, page.name)
            if page.ingredients != nil { XCTAssertEqual(recipe?.title, page.title, page.name) }
        }
    }

    /// Octets de pages partagés avec Android (même fichier, section `decoding`) :
    /// charset de l'en-tête, balise meta, UTF-8 sans déclaration, Latin-1 et
    /// windows-1252 anciens, octet isolé, BOM. Les deux plateformes rendent le même texte.
    func testSharedPageDecoding() throws {
        struct Sample: Decodable {
            let name: String
            let hex: String
            let declared: String?
            let text: String
        }
        struct Samples: Decodable { let decoding: [Sample] }
        let samples = try JSONDecoder().decode(Samples.self, from: Self.sharedRecipeVectors()).decoding
        XCTAssertGreaterThan(samples.count, 10)
        for sample in samples {
            let bytes = sample.hex.split(separator: " ").compactMap { UInt8($0, radix: 16) }
            XCTAssertEqual(RecipeIngredientExtractor.decodeHTML(Data(bytes), declaredCharset: sample.declared), sample.text, sample.name)
        }
    }

    /// Un lien de recette qui ne se lit pas dit pourquoi, en français : pas
    /// de connexion, délai dépassé, site injoignable, page refusée,
    /// introuvable ou site en panne (avant : « page illisible » pour tout).
    func testRecipeFetchFailuresSayWhy() {
        typealias F = RecipeIngredientExtractor.Failure
        XCTAssertEqual(F(URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(F(URLError(.networkConnectionLost)), .offline)
        XCTAssertEqual(F(URLError(.timedOut)), .timedOut)
        XCTAssertEqual(F(URLError(.cannotFindHost)), .unreachable)
        XCTAssertEqual(F(URLError(.cannotConnectToHost)), .unreachable)
        XCTAssertEqual(F(URLError(.badServerResponse)), .unreadable)
        XCTAssertEqual(F(CocoaError(.fileReadUnknown)), .unreadable)

        XCTAssertEqual(F.offline.message, "pas de connexion à Internet")
        XCTAssertEqual(F.timedOut.message, "le site n'a pas répondu à temps, réessaie plus tard")
        XCTAssertEqual(F.unreachable.message, "site injoignable, vérifie le lien et la connexion")
        XCTAssertEqual(F.http(403).message, "le site refuse de donner la page à l'app (HTTP 403)")
        XCTAssertEqual(F.http(401).message, "le site refuse de donner la page à l'app (HTTP 401)")
        XCTAssertEqual(F.http(404).message, "page introuvable, vérifie le lien (HTTP 404)")
        XCTAssertEqual(F.http(410).message, "page introuvable, vérifie le lien (HTTP 410)")
        XCTAssertEqual(F.http(503).message, "le site est en panne, réessaie plus tard (HTTP 503)")
        XCTAssertEqual(F.http(418).message, "la page répond HTTP 418")
    }

    /// Une page ancienne sans charset garde ses accents ; une page UTF-8 reste lue en UTF-8.
    func testHTMLDecodingFallsBackToLatin1() throws {
        let latin1 = try XCTUnwrap("<p>pâte brisée</p>".data(using: .isoLatin1))
        XCTAssertEqual(RecipeIngredientExtractor.decodeHTML(latin1), "<p>pâte brisée</p>")
        XCTAssertEqual(RecipeIngredientExtractor.decodeHTML(Data("<p>pâte brisée</p>".utf8)), "<p>pâte brisée</p>")
    }

    /// Le modèle local envoie un lien aux chemins pleins de chiffres vers « math »
    /// (mesuré : 0,61 pour un lien à dates) : un simple lien reste une recette,
    /// une phrase qui contient un lien est toujours classée par le modèle.
    func testBareLinkSkipsTheLocalModel() async {
        let model: (String) -> LocalModeClassifier.Decision? = { _ in .init(mode: .math, confidence: 0.9) }
        let link = "https://exemple.test/2026/12/01/tarte-aux-pommes-12345"
        let bare = await ModeRoutingFeature().route(question: " \(link) ", noteKeyword: nil, config: nil, local: model)
        XCTAssertEqual(bare.mode, .list)
        XCTAssertEqual(bare.source, .motsCles)
        let sentence = await ModeRoutingFeature().route(question: "calcule 12 * 8 sur \(link)", noteKeyword: nil, config: nil, local: model)
        XCTAssertEqual(sentence.mode, .math)
        XCTAssertEqual(sentence.source, .local)
        XCTAssertTrue(KeywordIntentRouter.isBareLink("www.exemple.test/recette"))
        XCTAssertFalse(KeywordIntentRouter.isBareLink("ingrédients \(link)"))
        XCTAssertFalse(KeywordIntentRouter.isBareLink("courses : pain, lait"))
    }

    func testURLRoutesToListBeforeMath() {
        XCTAssertEqual(
            KeywordIntentRouter.classify("https://www.marmiton.org/recettes/recette_crepes-1234.aspx", noteKeyword: nil),
            .list
        )
    }
}

final class FormulaDraftFeatureTests: XCTestCase {

    func testParseLinesStripsThinkAndFences() {
        let content = "<think>\n</think>\n```json\n{\"lignes\": [\"pi * 3^2 =\"]}\n```"
        guard case let .ok(lines) = FormulaDraftFeature.parseLines(content) else {
            return XCTFail("formule attendue")
        }
        XCTAssertEqual(lines, ["pi * 3^2 ="])
    }

    func testValidFormulaWithVariablesIsAccepted() {
        XCTAssertNil(FormulaDraftFeature.validate([
            "taux: 0.03 / 12",
            "mois: 20 * 12",
            "200000 * taux / (1 - (1 + taux)^(-mois)) ="
        ]))
    }

    func testNamedResultLineIsAccepted() {
        XCTAssertNil(FormulaDraftFeature.validate(["rayon: 3", "aire: pi * rayon^2 ="]))
    }

    func testUnknownWordIsRejected() {
        // L'évaluateur ignorerait « rayon » et rendrait 9 : on refuse.
        XCTAssertNotNil(FormulaDraftFeature.validate(["pi * rayon^2 ="]))
    }

    func testMissingResultLineIsRejected() {
        XCTAssertNotNil(FormulaDraftFeature.validate(["r: 3"]))
    }

    func testReservedVariableNameIsRejected() {
        XCTAssertNotNil(FormulaDraftFeature.validate(["sqrt: 3", "sqrt * 2 ="]))
    }

    func testDraftHappyPathKeepsModelName() async {
        let outcome = await FormulaDraftFeature().draft(
            question: "aire d'un cercle de rayon 3",
            config: JEVConfig(url: "http://test", delaiMs: 1_000),
            transport: CannedTransport(data: chatCompletion(#"{"lignes": ["pi * 3^2 ="]}"#))
        )
        guard case let .ok(draft) = outcome else { return XCTFail("formule attendue") }
        XCTAssertEqual(draft.lines, ["pi * 3^2 ="])
        XCTAssertEqual(draft.model, "Qwen3-8B-Q4_K_M.gguf")
    }

    func testDraftWithUnknownWordIsAFrankError() async {
        let outcome = await FormulaDraftFeature().draft(
            question: "aire d'un cercle de rayon 3",
            config: JEVConfig(url: "http://test", delaiMs: 1_000),
            transport: CannedTransport(data: chatCompletion(#"{"lignes": ["pi * rayon^2 ="]}"#))
        )
        guard case let .erreur(message) = outcome else { return XCTFail("rejet attendu") }
        XCTAssertTrue(message.contains("rayon"), message)
    }

    // MARK: Rien d'inventé

    private let debtQuestion = "combien de temps pour rembourser lea et Matthieu à qui je dois 5000€ chacun"

    /// Le cas signalé par Paul : la mensualité (150 + 150) n'était nulle part
    /// dans la demande, la formule se calculait quand même (33.3333).
    func testInventedMonthlyPaymentIsRejected() {
        let lines = ["total_debt: 5000 * 2", "monthly_payment: 150 + 150", "time: total_debt / monthly_payment ="]
        XCTAssertNil(FormulaDraftFeature.validate(lines), "sans la demande, seule la forme est contrôlée")
        XCTAssertEqual(FormulaDraftFeature.validate(lines, question: debtQuestion), "valeur absente de la demande « 150 »")
    }

    func testInventedRateIsRejected() {
        let lines = ["taux: 0.03 / 12", "mois: 5000 * 2 * taux ="]
        XCTAssertEqual(FormulaDraftFeature.validate(lines, question: debtQuestion), "valeur absente de la demande « 0.03 »")
    }

    func testNumbersFromTheQuestionAreAccepted() {
        let cases: [(String, [String])] = [
            (debtQuestion + " si je donne 200 € par mois à chacun", ["total: 5000 + 5000", "mensuel: 200 + 200", "mois: total / mensuel ="]),
            ("mensualité d'un prêt de 200 000 € à 3 % sur 20 ans", ["taux: 0.03 / 12", "mois: 20 * 12", "200000 * taux / (1 - (1 + taux)^(-mois)) ="]),
            ("prix de 3 pizzas à 12,50 € avec 15 % de pourboire", ["prix: 3 * 12.50", "total: prix * 1.15 ="]),
            ("prix TTC de 250 € hors taxe avec 21 % de TVA", ["ttc: 250 * (1 + 0.21) ="]),
            ("prix après 20 % de remise sur 80 €", ["80 * 0.8 ="]),
            ("distance parcourue en 1 h 30 à 90 km/h", ["1.5 * 90 ="]),
            ("volume en litres d'une cuve de 2 m sur 3 m sur 1,5 m", ["volume_m3: 2 * 3 * 1.5", "litres: volume_m3 * 1000 ="]),
        ]
        for (question, lines) in cases {
            XCTAssertNil(FormulaDraftFeature.validate(lines, question: question), question)
        }
    }

    func testUniversalConstantsAreAccepted() {
        XCTAssertNil(FormulaDraftFeature.validate(["7 * 24 * 60 * 60 ="], question: "combien de secondes dans une semaine"))
        XCTAssertNil(FormulaDraftFeature.validate(["sqrt(2 * 10 / 9.81) ="], question: "temps de chute d'un objet lâché de 10 m"))
        XCTAssertNil(FormulaDraftFeature.validate(["rayon: 3", "aire: pi * rayon^2 ="], question: "aire d'un cercle de rayon 3"))
    }

    /// Un nombre écrit en lettres ne se relit pas : la demande n'est pas contrôlée.
    func testSpelledOutNumbersAreNotChecked() {
        XCTAssertNil(FormulaDraftFeature.validate(["250 * 4 ="], question: "prix de quatre billets à deux cent cinquante euros"))
    }

    func testMissingDataAnswerIsAFrankError() {
        guard case let .erreur(message) = FormulaDraftFeature.parseLines(#"{"manque": "le montant remboursé chaque mois"}"#) else {
            return XCTFail("donnée manquante attendue")
        }
        XCTAssertEqual(message, "Il manque une donnée pour calculer : le montant remboursé chaque mois.")
        // Une formule accompagnée d'un « manque » vide reste une formule.
        guard case .ok = FormulaDraftFeature.parseLines(#"{"manque": "", "lignes": ["pi * 3^2 ="]}"#) else {
            return XCTFail("formule attendue")
        }
    }

    func testDraftWithInventedValueIsAFrankError() async {
        let outcome = await FormulaDraftFeature().draft(
            question: debtQuestion,
            config: JEVConfig(url: "http://test", delaiMs: 1_000),
            transport: CannedTransport(data: chatCompletion(
                #"{"lignes": ["total_debt: 5000 * 2", "monthly_payment: 150 + 150", "time: total_debt / monthly_payment ="]}"#
            ))
        )
        guard case let .erreur(message) = outcome else { return XCTFail("rejet attendu") }
        XCTAssertTrue(message.contains("150"), message)
    }

    // MARK: Moteur choisi (ai-2)

    /// Rédacteur sur l'appareil factice : compte les appels, jamais le vrai modèle.
    private final class FakeDevice: @unchecked Sendable {
        let answer: JEVOutcome<[String]>
        private(set) var calls = 0
        init(_ answer: JEVOutcome<[String]>) { self.answer = answer }
        var drafter: FormulaDraftFeature.OnDeviceDrafter {
            FormulaDraftFeature.OnDeviceDrafter(name: "Appareil", isAvailable: { true }, draft: { _ in
                self.calls += 1
                return self.answer
            })
        }
    }

    private final class CountingTransport: JEVTransport, @unchecked Sendable {
        let result: Result<Data, Error>
        private(set) var calls = 0
        init(_ result: Result<Data, Error>) { self.result = result }
        func post(url: URL, body: Data, delaiMs: Int, headers: [String: String]) async throws -> Data {
            calls += 1
            return try result.get()
        }
    }

    private func draftOf(_ outcome: JEVOutcome<FormulaDraftFeature.Draft>) -> FormulaDraftFeature.Draft? {
        if case let .ok(draft) = outcome { return draft }
        return nil
    }

    private let circle = "aire d'un cercle de rayon 3"
    private let server = JEVConfig(url: "http://test", delaiMs: 1_000)

    override func tearDown() {
        JEVReachability.forget()
        super.tearDown()
    }

    func testDeviceIsTheDefaultEngine() {
        UserDefaults.standard.removeObject(forKey: AISettingsKeys.formulaEngine)
        XCTAssertEqual(FormulaDraftFeature.preferredEngine, .device)
    }

    /// Serveur choisi d'abord : l'appareil n'est pas consulté quand le serveur réussit.
    func testServerFirstWhenChosen() async {
        let device = FakeDevice(.ok(["pi * 3^2 ="]))
        let transport = CountingTransport(.success(chatCompletion(#"{"lignes": ["pi * 3^2 ="]}"#)))
        let outcome = await FormulaDraftFeature(onDevice: device.drafter)
            .draft(question: circle, server: server, engine: .server, transport: transport)
        XCTAssertEqual(draftOf(outcome), .init(lines: ["pi * 3^2 ="], model: "Qwen3-8B-Q4_K_M.gguf"))
        XCTAssertEqual(transport.calls, 1)
        XCTAssertEqual(device.calls, 0)
    }

    /// Appareil d'abord (défaut) : rien n'est envoyé au serveur quand l'appareil réussit.
    func testDeviceFirstSendsNothingWhenItSucceeds() async {
        let device = FakeDevice(.ok(["pi * 3^2 ="]))
        let transport = CountingTransport(.success(chatCompletion(#"{"lignes": ["pi * 3^2 ="]}"#)))
        let outcome = await FormulaDraftFeature(onDevice: device.drafter)
            .draft(question: circle, server: server, engine: .device, transport: transport)
        XCTAssertEqual(draftOf(outcome), .init(lines: ["pi * 3^2 ="], model: "Appareil"))
        XCTAssertEqual(transport.calls, 0)
    }

    /// Une formule rejetée par les garde-fous passe la main à l'autre moteur.
    func testRejectedFormulaFallsBackToTheOtherEngine() async {
        let device = FakeDevice(.ok(["pi * rayon^2 ="]))
        let transport = CountingTransport(.success(chatCompletion(#"{"lignes": ["pi * 3^2 ="]}"#)))
        let outcome = await FormulaDraftFeature(onDevice: device.drafter)
            .draft(question: circle, server: server, engine: .device, transport: transport)
        XCTAssertEqual(draftOf(outcome), .init(lines: ["pi * 3^2 ="], model: "Qwen3-8B-Q4_K_M.gguf"))
        XCTAssertEqual(device.calls, 1)
    }

    func testUnreachableServerFallsBackToTheDevice() async {
        let device = FakeDevice(.ok(["pi * 3^2 ="]))
        let transport = CountingTransport(.failure(URLError(.cannotConnectToHost)))
        let outcome = await FormulaDraftFeature(onDevice: device.drafter)
            .draft(question: circle, server: server, engine: .server, transport: transport)
        XCTAssertEqual(draftOf(outcome), .init(lines: ["pi * 3^2 ="], model: "Appareil"))
    }

    /// Les deux échouent : la donnée manquante est la raison la plus utile.
    func testMissingDataIsPreferredWhenBothFail() async {
        let device = FakeDevice(.erreur("Il manque une donnée pour calculer : le taux."))
        let transport = CountingTransport(.success(chatCompletion(#"{"lignes": ["pi * rayon^2 ="]}"#)))
        let outcome = await FormulaDraftFeature(onDevice: device.drafter)
            .draft(question: circle, server: server, engine: .server, transport: transport)
        XCTAssertNil(draftOf(outcome))
        guard case let .erreur(message) = outcome else { return }
        XCTAssertEqual(message, "Il manque une donnée pour calculer : le taux.")
    }

    func testNoEngineIsAFrankError() async {
        let outcome = await FormulaDraftFeature(onDevice: .unavailable)
            .draft(question: circle, server: nil, engine: .server, transport: CountingTransport(.failure(URLError(.badURL))))
        guard case let .erreur(message) = outcome else { return XCTFail("échec attendu") }
        XCTAssertTrue(message.hasPrefix("Aucun moteur"), message)
    }

    func testPromptForbidsInventingData() {
        XCTAssertTrue(FormulaDraftFeature.systemPrompt.contains("N'invente jamais une donnée"))
        XCTAssertTrue(FormulaDraftFeature.systemPrompt.contains(#"{"manque":"#))
    }
}
