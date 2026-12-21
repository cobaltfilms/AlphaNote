import XCTest
@testable import AlphaNote

/// Mise en liste : mêmes cas que ListModeFormatterTest.kt (Android).
/// Convertir une note coupe ses énumérations (« pain, lait ») en lignes ;
/// le reste du texte est gardé tel quel.
final class ListModeFormatterTests: XCTestCase {
    private func listed(_ content: String) -> String {
        ListModeFormatter.normalizeForListMode(content: content, forceListHeader: true)
    }

    /// « 1,5 kg » est un nombre, pas deux éléments.
    func testDecimalCommaIsNotASeparator() {
        XCTAssertEqual(listed("Farine 1,5 kg, sucre"), "list\nFarine 1,5 kg\nsucre")
    }

    /// Un en-tête précédé d'espaces reste l'en-tête (pas de second « list »).
    func testIndentedHeaderIsTheHeader() {
        XCTAssertEqual(listed("  list\nmilk"), "list\nmilk")
        XCTAssertEqual(listed("\n  list: Courses\nmilk"), "list: Courses\nmilk")
    }

    /// Une liste garde ses lignes : rien n'est coupé aux virgules.
    func testAListKeepsItsLines() {
        let list = "list: Voyage\nRome, Italie\n* 1 oignon, émincé"
        XCTAssertEqual(listed(list), list)
    }

    /// Ce que la demande « recette » écrit (ingrédients à puce, source, puis
    /// l'ancienne note) passe tel quel : ni « 1,5 kg », ni « 1 oignon, émincé »,
    /// ni le texte de la note d'avant ne sont coupés.
    func testRecipeBlockAndThePreviousNoteAreKept() {
        let recipe = "list: Crêpes\n* 1,5 kg de farine\n* 1 oignon, émincé\n// https://example.org/recette\n\nRéunion lundi, salle B"
        XCTAssertEqual(listed(recipe), recipe)
    }

    /// Puces, rappels, thèmes et pièces jointes ne sont jamais coupés.
    func testConversionNeverSplitsBulletsOrStructuralLines() {
        let text = "pain, lait\n- œufs, beurre\nrappel 2026-12-21 09:00 : notification, sonnerie\nthème : Maison, jardin\n![photo, cuisine](att:photo-1.jpg)"
        XCTAssertEqual(listed(text), "list\npain\nlait\n- œufs, beurre\nrappel 2026-12-21 09:00 : notification, sonnerie\nthème : Maison, jardin\n![photo, cuisine](att:photo-1.jpg)")
    }

    /// Lignes vides entre les groupes et retraits des sous-éléments gardés ;
    /// seules les lignes vides du début et de la fin partent.
    func testBlankLinesAndIndentationAreKept() {
        XCTAssertEqual(listed("list\n\npain\n\nFrais\n  beurre\n\n"), "list\npain\n\nFrais\n  beurre")
    }

    /// L'appelant peut le dire : une note convertie dont l'en-tête vient d'être
    /// posé est coupée ; une liste ne l'est pas, même sans en-tête.
    func testCallerDecidesWhetherCommasSplit() {
        XCTAssertEqual(ListModeFormatter.normalizeForListMode(content: "list: Courses\npain, lait", forceListHeader: true, splitCommas: true),
                       "list: Courses\npain\nlait")
        XCTAssertEqual(ListModeFormatter.normalizeForListMode(content: "pain, lait", forceListHeader: true, splitCommas: false),
                       "list\npain, lait")
    }

    /// Une fin de ligne Windows est un seul saut de ligne.
    func testWindowsLineEndingsAreOneBreak() {
        XCTAssertEqual(listed("pain\r\nlait"), "list\npain\nlait")
    }
}
