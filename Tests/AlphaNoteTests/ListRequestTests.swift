import XCTest
@testable import AlphaNote

/// Demandes de liste appliquées sans IA : mêmes règles qu'Android
/// (NoteViewModel.listItems / listTitle / ensureListHeader).
final class ListRequestTests: XCTestCase {
    func testDestinationIsNotAnItem() {
        XCTAssertEqual(AIStore.listItems(from: "ajoute du café, du beurre et des pommes à mes courses"),
                       ["du café", "du beurre", "des pommes"])
        XCTAssertEqual(AIStore.listItems(from: "ajoute de l'huile d'olive dans la liste"), ["de l'huile d'olive"])
    }

    func testPlainEnumerationIsUntouched() {
        XCTAssertEqual(AIStore.listItems(from: "courses : tomates, pâtes, huile"), ["tomates", "pâtes", "huile"])
    }

    func testTitleIsGeneric() {
        XCTAssertEqual(AIStore.listTitle(from: "ajoute du café à mes courses"), "Courses")
        XCTAssertEqual(AIStore.listTitle(from: "liste des tâches de demain"), "Tâches")
        XCTAssertEqual(AIStore.listTitle(from: "valise : maillot, crème"), "Liste")
    }

    func testNewItemsAreAppendedToExistingList() {
        var note = Note()
        note.content = "list: Courses\n* pain\n* lait /x\n"
        XCTAssertEqual(AIStore.ensureListHeader(note), "list: Courses\n* pain\n* lait /x")
        note.content = "pain"
        XCTAssertEqual(AIStore.ensureListHeader(note), "list\npain")
    }

    /// La phrase d'appel n'entre pas dans le premier élément (ai-13).
    func testItemsFromNaturalSentences() {
        XCTAssertEqual(AIStore.listItems(from: "liste de courses : pain, lait"), ["pain", "lait"])
        XCTAssertEqual(AIStore.listItems(from: "fais une liste de courses avec pain, beurre, confiture"),
                       ["pain", "beurre", "confiture"])
        XCTAssertEqual(AIStore.listItems(from: "courses pain, lait, beurre"), ["pain", "lait", "beurre"])
        XCTAssertEqual(AIStore.listItems(from: "liste de pain, lait"), ["pain", "lait"])
        XCTAssertEqual(AIStore.listItems(from: "ajoute à la liste du pain et du beurre"), ["du pain", "du beurre"])
    }

    /// Rien d'énumérable : aucun élément, plutôt qu'un élément fait de la phrase.
    func testNothingEnumerableGivesNoItem() {
        XCTAssertEqual(AIStore.listItems(from: "fais-moi une checklist pour le tournage"), [])
        XCTAssertEqual(AIStore.listItems(from: "liste des tâches de demain"), [])
    }

    func testConversionRequestsAreRecognised() {
        for question in ["transforme cette note en liste", "mets ça en liste", "passe la note en checklist",
                         "en liste", "liste", "fais une liste de ce texte"] {
            XCTAssertTrue(AIStore.isListConversionRequest(question), question)
        }
        for question in ["courses : pain, lait", "ajoute du pain à la liste", "fais-moi une checklist pour le tournage",
                         "liste de courses : cette note, ce texte"] {
            XCTAssertFalse(AIStore.isListConversionRequest(question), question)
        }
    }

    /// Une note de texte n'est jamais écrasée : la liste va dans une nouvelle
    /// note ; une liste est complétée, une note vide devient la liste (ai-1).
    func testListEditNeverOverwritesText() {
        XCTAssertEqual(AIStore.listEdit(question: "courses : pain, lait", content: "Réunion lundi", keyword: ""),
                       .newNote("list: Courses\n* pain\n* lait"))
        XCTAssertEqual(AIStore.listEdit(question: "courses : pain, lait", content: "  \n", keyword: ""),
                       .update("list: Courses\n* pain\n* lait"))
        XCTAssertEqual(AIStore.listEdit(question: "ajoute du beurre", content: "list: Noël\n* sapin", keyword: "list"),
                       .update("list: Noël\n* sapin\n* du beurre"))
        XCTAssertEqual(AIStore.listEdit(question: "ajoute du beurre", content: "list: Noël", keyword: "list"),
                       .update("list: Noël\n* du beurre"))
        XCTAssertEqual(AIStore.listEdit(question: "transforme cette note en liste", content: "Réunion", keyword: ""), .convert)
        XCTAssertEqual(AIStore.listEdit(question: "en liste", content: "list\n* a", keyword: "list"),
                       .nothing("La note est déjà une liste."))
        guard case .nothing = AIStore.listEdit(question: "fais-moi une checklist pour le tournage", content: "Réunion", keyword: "") else {
            return XCTFail("rien à écrire")
        }
    }

    /// Une recette ne remplace ni une liste ni un texte (ai-1).
    func testRecipeNeverReplacesTheNote() throws {
        let url = try XCTUnwrap(URL(string: "https://example.org/crepes"))
        XCTAssertEqual(AIStore.recipeEdit(title: "Crêpes", ingredients: ["farine", "œufs"], url: url,
                                          content: "Réunion lundi", keyword: ""),
                       .newNote("list: Crêpes\n* farine\n* œufs\n// https://example.org/crepes"))
        XCTAssertEqual(AIStore.recipeEdit(title: "Crêpes", ingredients: ["farine"], url: url,
                                          content: "list: Courses\n* pain", keyword: "list"),
                       .update("list: Courses\n* pain\n# Crêpes\n* farine\n// https://example.org/crepes"))
        XCTAssertEqual(AIStore.recipeEdit(title: "Crêpes", ingredients: ["farine"], url: url, content: "", keyword: ""),
                       .update("list: Crêpes\n* farine\n// https://example.org/crepes"))
    }
}
