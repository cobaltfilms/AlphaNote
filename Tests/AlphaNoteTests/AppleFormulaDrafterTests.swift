import XCTest
@testable import AlphaNote

/// Rédaction de formules par Apple Intelligence (sur l'appareil) : évaluation
/// du vrai modèle, lancée seulement sur demande
/// (`ALPHANOTE_LIVE_APPLE_INTELLIGENCE=1 swift test --filter AppleFormulaDrafterTests`)
/// et ignorée là où le modèle n'existe pas. Ses réponses varient d'une version
/// du système à l'autre : la suite ordinaire n'en dépend pas, l'ordre des
/// moteurs et les garde-fous sont testés sans modèle (FormulaDraftFeatureTests).
/// Résultat connu : « combien de secondes dans une semaine » → 60 * 60 * 7
/// (25200 au lieu de 604800), formule fausse que les garde-fous ne peuvent
/// pas voir — d'où le choix du moteur dans Réglages › IA.
final class AppleFormulaDrafterTests: XCTestCase {
    static let liveVariable = "ALPHANOTE_LIVE_APPLE_INTELLIGENCE"

    override func setUpWithError() throws {
        guard ProcessInfo.processInfo.environment[Self.liveVariable] == "1" else {
            throw XCTSkip("Évaluation du vrai modèle : \(Self.liveVariable)=1 pour la lancer")
        }
    }

    private func result(of lines: [String]) -> String {
        let content = (["math"] + lines).joined(separator: "\n")
        let evaluator = MathDocumentEvaluator()
        let applied = MathInlineApplier.apply(MathInlineApplier.edits(for: content, caret: nil, evaluator: evaluator), to: content)
        return applied.components(separatedBy: "\n").last ?? ""
    }

    func testDraftsComputableFormulas() async throws {
        guard AppleFormulaDrafter.isAvailable else { throw XCTSkip("Apple Intelligence indisponible") }
        #if targetEnvironment(simulator)
        // Le simulateur se dit « disponible » mais n'a pas le modèle installé.
        throw XCTSkip("Foundation Models : pas de modèle dans le simulateur")
        #endif
        let cases: [(String, Double)] = [
            ("aire d'un cercle de rayon 3", 28.27),
            ("combien de secondes dans une semaine", 604_800),
            ("prix de 3 pizzas à 12,50 € avec 15 % de pourboire", 43.125),
        ]
        for (question, expected) in cases {
            guard case let .ok(lines) = await AppleFormulaDrafter.draft(question: question) else {
                return XCTFail("pas de formule pour « \(question) »")
            }
            XCTAssertNil(FormulaDraftFeature.validate(lines, question: question), "\(question) : \(lines)")
            let last = result(of: lines)
            print("«\(question)» → \(lines) → \(last)")
            let value = Double(last.components(separatedBy: "=").last?.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ",", with: ".") ?? "")
            XCTAssertEqual(value ?? .nan, expected, accuracy: expected * 0.001, "\(question) : \(lines)")
        }
    }

    /// La demande ne dit pas combien est remboursé par mois : le modèle doit
    /// le dire, et s'il invente quand même une mensualité, le contrôle des
    /// nombres la refuse. Dans les deux cas rien de faux n'est écrit.
    func testMissingDataIsNeverInvented() async throws {
        guard AppleFormulaDrafter.isAvailable else { throw XCTSkip("Apple Intelligence indisponible") }
        #if targetEnvironment(simulator)
        throw XCTSkip("Foundation Models : pas de modèle dans le simulateur")
        #endif
        let question = "combien de temps pour rembourser lea et Matthieu à qui je dois 5000€ chacun"
        switch await AppleFormulaDrafter.draft(question: question) {
        case let .erreur(message):
            print("«\(question)» → \(message)")
            XCTAssertTrue(message.hasPrefix("Il manque une donnée"), message)
        case let .ok(lines):
            print("«\(question)» → \(lines)")
            XCTAssertNotNil(FormulaDraftFeature.validate(lines, question: question), "donnée inventée acceptée : \(lines)")
        }
    }
}
