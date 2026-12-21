#if os(iOS)
import SwiftUI
import UIKit
import XCTest
@testable import AlphaNote

/// L'éditeur iOS lui-même (NoteTextView et son UITextView TextKit 1), hors
/// écran : composition de texte (japonais, chinois, accents par appui long) et
/// historique d'annulation. Ces tests ne tournent que dans le simulateur.
@MainActor
final class IOSEditorTests: XCTestCase {
    private final class Box { var text = "" }

    /// Fenêtre qui porte l'éditeur : hors fenêtre, un UITextView ne prend pas
    /// toujours le texte marqué ni ne tient son historique d'annulation, et ces
    /// tests seraient sautés sans rien prouver.
    private var window: UIWindow?
    private let typingTarget = NSObject()

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    private func host(_ textView: UITextView) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: textView.frame)
        window.frame = textView.frame
        let controller = UIViewController()
        controller.view.frame = textView.frame
        controller.view.addSubview(textView)
        window.rootViewController = controller
        window.isHidden = false
        _ = textView.becomeFirstResponder()
        self.window = window
    }

    private func makeEditor(_ text: String = "") -> (ChecklistTextView, NoteTextView.Coordinator, Box) {
        let box = Box()
        box.text = text
        let representable = NoteTextView(
            text: Binding(get: { box.text }, set: { box.text = $0 }),
            fontSize: 17, checkTrigger: "/x", isFocused: .constant(false)
        )
        let coordinator = representable.makeCoordinator()
        let textView = ChecklistTextView.makeTextKit1()
        textView.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        textView.delegate = coordinator
        coordinator.textView = textView
        host(textView)
        textView.replaceText(text)
        return (textView, coordinator, box)
    }

    /// Une action d'annulation inscrite comme le fait la frappe. Le gestionnaire
    /// regroupe par événement (`groupsByEvent`) : il ouvre un groupe qui reste
    /// ouvert jusqu'à la fin du tour de boucle principale. `inEarlierEvent` :
    /// ce tour est fini (la frappe a eu lieu avant), le groupe est fermé.
    @discardableResult
    private func registerTyping(on textView: ChecklistTextView, inEarlierEvent: Bool) throws -> UndoManager {
        guard let undo = textView.undoManager else { throw XCTSkip("pas de gestionnaire d'annulation hors fenêtre") }
        undo.beginUndoGrouping()
        // Pas le UITextView comme cible : UIKit retire de lui-même les actions
        // visant la vue quand son texte change, pas celles de la frappe.
        undo.registerUndo(withTarget: typingTarget) { _ in }
        undo.endUndoGrouping()
        try XCTSkipUnless(undo.canUndo, "le gestionnaire d'annulation n'enregistre pas hors fenêtre")
        if inEarlierEvent {
            finishEvent(undo)
            XCTAssertEqual(undo.groupingLevel, 0, "groupe de l'événement fermé")
        } else {
            XCTAssertGreaterThan(undo.groupingLevel, 0, "groupe de l'événement encore ouvert")
        }
        XCTAssertTrue(undo.canUndo)
        return undo
    }

    /// Laisse finir le tour de boucle principale : le groupe de l'événement se
    /// ferme, et ce qui a été remis au tour suivant (`DispatchQueue.main.async`) a lieu.
    private func finishEvent(_ undo: UndoManager) {
        for _ in 0..<20 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            if undo.groupingLevel == 0 { break }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }

    // MARK: Composition (w3-ios1, editor-13)

    /// `textViewDidChange` arrive à chaque lettre d'une composition ; la
    /// décoration, qui refait les attributs de tout le texte et réaffecte la
    /// sélection, ne doit pas valider ni casser le texte marqué.
    func testDecorationLeavesMarkedTextAlone() throws {
        let (textView, coordinator, box) = makeEditor("bonjour ")
        textView.selectedRange = NSRange(location: 8, length: 0)
        textView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
        try XCTSkipIf(textView.markedTextRange == nil, "le texte marqué n'est pas pris hors fenêtre")
        let selection = textView.selectedRange

        coordinator.textViewDidChange(textView)

        XCTAssertNotNil(textView.markedTextRange, "la composition continue")
        XCTAssertEqual(textView.text, "bonjour ni")
        XCTAssertEqual(textView.selectedRange, selection)
        XCTAssertEqual(box.text, "bonjour ni", "le texte est publié même pendant la composition")
    }

    /// La décoration demandée pendant la composition est faite à sa validation.
    func testDecorationIsDoneOnceTheCompositionIsCommitted() throws {
        let (textView, coordinator, _) = makeEditor()
        textView.setMarkedText("math", selectedRange: NSRange(location: 4, length: 0))
        try XCTSkipIf(textView.markedTextRange == nil, "le texte marqué n'est pas pris hors fenêtre")
        coordinator.textViewDidChange(textView)
        let undecorated = textView.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        XCTAssertNotEqual(undecorated?.pointSize, 15, "rien n'est décoré pendant la composition")

        textView.unmarkText()
        coordinator.textViewDidChange(textView)

        XCTAssertNil(textView.markedTextRange)
        let font = textView.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        XCTAssertEqual(font?.pointSize, 15, "« math » est l'en-tête de mode : décoré en police discrète (corps 17 − 2)")
    }

    // MARK: Annulation (w3-ios2, editor-7)

    /// Une autre version du texte (autre note, synchro, IA, mode, image) : les
    /// frappes de l'ancienne ne peuvent plus être annulées sur la nouvelle.
    func testTextReplacedFromOutsideDropsTheUndoHistory() throws {
        let (textView, _, _) = makeEditor("note A")
        let undo = try registerTyping(on: textView, inEarlierEvent: true)

        textView.replaceText("note B")

        XCTAssertEqual(textView.text, "note B")
        XCTAssertFalse(undo.canUndo, "vidé tout de suite : aucun groupe ouvert")
        // Relevé dans le simulateur : hors d'un groupe ouvert, UIKit vide déjà
        // l'historique quand le texte change par programme. Le cas qui dépend de
        // `discardUndoHistory` est celui du même événement (test suivant).
    }

    /// Remplacement dans le même événement que la frappe (groupe ouvert) :
    /// vider en plein groupe le déséquilibrerait, c'est fait au tour suivant,
    /// avant qu'un « Annuler » puisse arriver.
    func testTextReplacedDuringTheTypingEventDropsTheUndoHistoryRightAfter() throws {
        let (textView, _, _) = makeEditor("note A")
        let undo = try registerTyping(on: textView, inEarlierEvent: false)

        textView.replaceText("note B")
        finishEvent(undo)

        XCTAssertEqual(textView.text, "note B")
        XCTAssertFalse(undo.canUndo)
    }

    /// Les résultats math écrits dans le texte ne passent pas par la frappe :
    /// l'historique ne les connaît pas, il repart de zéro.
    func testMathResultsDropTheUndoHistory() throws {
        let (textView, coordinator, _) = makeEditor("math\n2 + 3 =")
        let undo = try registerTyping(on: textView, inEarlierEvent: true)

        coordinator.applyMathResults(respectCaret: false)

        XCTAssertTrue(textView.text.contains("5"), "le résultat est écrit : \(textView.text ?? "")")
        XCTAssertFalse(undo.canUndo)
    }

    /// Cas réel : le résultat est écrit par `textViewDidChange`, dans
    /// l'événement de la frappe. L'historique est vidé juste après.
    func testMathResultsWrittenDuringTheTypingEventDropTheUndoHistoryRightAfter() throws {
        let (textView, coordinator, _) = makeEditor("math\n2 + 3 =")
        let undo = try registerTyping(on: textView, inEarlierEvent: false)

        coordinator.applyMathResults(respectCaret: false)
        finishEvent(undo)

        XCTAssertTrue(textView.text.contains("5"), "le résultat est écrit : \(textView.text ?? "")")
        XCTAssertFalse(undo.canUndo)
    }
}
#endif
