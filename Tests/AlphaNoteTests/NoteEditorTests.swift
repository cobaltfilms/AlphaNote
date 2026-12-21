import XCTest
import AppKit
import SwiftUI
@testable import AlphaNote

/// L'éditeur macOS lui-même (NoteEditorView et son NSTextView) : décoration,
/// marge à cases, annulation. Pile TextKit 1 montée comme dans `makeNSView`,
/// sans app ni fenêtre visible.
@MainActor
final class NoteEditorTests: XCTestCase {
    private var window: NSWindow?

    override func tearDown() async throws {
        window = nil
    }

    /// Le coordinateur et son text view (gardé par le test : le coordinateur ne le retient pas).
    private func makeEditor(_ text: String, mode: NoteMode, inWindow: Bool = false) -> (NoteEditorView.Coordinator, NoteTextView) {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        layoutManager.addTextContainer(container)
        let textView = NoteTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 600), textContainer: container)
        textView.isEditable = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        if inWindow {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 600), styleMask: [.titled],
                                  backing: .buffered, defer: true)
            window.contentView = textView
            window.makeFirstResponder(textView)
            self.window = window
        }
        let editor = NoteEditorView(text: .constant(text), mode: mode, fontSize: 14, checkTrigger: "/x")
        let coordinator = NoteEditorView.Coordinator(parent: editor)
        textView.delegate = coordinator
        textView.string = text
        coordinator.textView = textView
        textView.listGutterEnabled = mode == .list
        textView.textContainerInset = NSSize(width: mode == .list ? 40 : 18, height: 14)
        coordinator.decorate()
        textView.layoutManager?.ensureLayout(for: container)
        return (coordinator, textView)
    }

    private func range(of part: String, in text: String) -> NSRange {
        (text as NSString).range(of: part)
    }

    /// Couleur résolue en apparence claire (les couleurs du thème sont dynamiques).
    private func rgb(_ color: Any?) -> [CGFloat] {
        guard let color = color as? NSColor else { return [] }
        var components: [CGFloat] = []
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            if let srgb = color.usingColorSpace(.sRGB) {
                components = [srgb.redComponent, srgb.greenComponent, srgb.blueComponent].map { ($0 * 255).rounded() }
            }
        }
        return components
    }

    private func foreground(at index: Int, in textView: NSTextView) -> Any? {
        textView.textStorage?.attribute(.foregroundColor, at: index, effectiveRange: nil)
    }

    // MARK: Cases du mode liste

    /// Ni rappel, ni thème, ni image n'a de case : cocher la ligne d'un rappel y
    /// ajoutait « /x », elle ne se lisait plus et le rappel était annulé sans un mot
    /// (editor-A1) ; cocher une image la sortait des pièces jointes (editor-11).
    func testOnlyListItemsGetABox() {
        let text = "list: Courses\n- pain\n![image](att:a.jpg)\nrappel 2026-12-21 09:00 : notification\nthème : Maison\n# Frais\n// promo\nlait /x"
        let (_, textView) = makeEditor(text, mode: .list)
        XCTAssertEqual(textView.itemLines.map(\.range), [range(of: "- pain", in: text), range(of: "lait /x", in: text)])
        XCTAssertEqual(textView.itemLines.map(\.checked), [false, true])
        // Une ligne d'image (cachée d'ordinaire, comme sur iPhone) reste discrète si elle paraît.
        XCTAssertEqual(rgb(foreground(at: range(of: "![image]", in: text).location, in: textView)), rgb(Palette.secondary))
    }

    /// Un clic dans la marge sous la dernière ligne, ou sur la ligne vide qui suit
    /// un dernier retour à la ligne, ne coche rien (editor-5) ; sur la ligne, si.
    func testClickInTheMarginBelowTheTextTicksNothing() throws {
        let text = "list\n- pain\n- lait\n"
        let (_, textView) = makeEditor(text, mode: .list)
        let layoutManager = try XCTUnwrap(textView.layoutManager)
        let lait = range(of: "- lait", in: text)
        let laitLine = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: lait.location), effectiveRange: nil)
        let inset = textView.textContainerInset
        let x: CGFloat = 12 // dans la marge, à gauche du texte

        XCTAssertEqual(textView.itemLine(at: NSPoint(x: x, y: inset.height + laitLine.midY))?.range, lait)
        let extraLine = layoutManager.extraLineFragmentRect
        XCTAssertFalse(extraLine.isEmpty, "ligne vide après le dernier retour à la ligne")
        XCTAssertNil(textView.itemLine(at: NSPoint(x: x, y: inset.height + extraLine.midY)), "ligne vide sous la liste")
        XCTAssertNil(textView.itemLine(at: NSPoint(x: x, y: inset.height + extraLine.maxY + 30)), "sous le texte")

        let (_, plain) = makeEditor("list\n- pain\n- lait", mode: .list)
        let last = try XCTUnwrap(plain.layoutManager).usedRect(for: try XCTUnwrap(plain.textContainer))
        XCTAssertNil(plain.itemLine(at: NSPoint(x: x, y: inset.height + last.maxY + 8)), "marge du bas, sous la dernière ligne")
    }

    // MARK: Couleurs du mode math

    /// Le « = » et le résultat sont colorés à leur place même après un emoji
    /// (deux unités UTF-16 pour un caractère, editor-10).
    func testMathColoursStayInPlaceAfterAnEmoji() {
        let text = "math\n🍕🍕 x 3 = 42"
        let (_, textView) = makeEditor(text, mode: .math)
        let equal = range(of: "=", in: text).location
        XCTAssertEqual(rgb(foreground(at: equal, in: textView)), rgb(Palette.secondary), "le « = »")
        XCTAssertNotEqual(rgb(foreground(at: equal - 1, in: textView)), rgb(Palette.accent2), "l'espace avant le « = » n'est pas du résultat")
        XCTAssertEqual(rgb(foreground(at: equal + 1, in: textView)), rgb(Palette.accent2), "le résultat commence après le « = »")
    }

    /// Variables, nombres et unités gardent leurs couleurs ; une ligne « // » reste
    /// toute discrète, même si elle cite une variable (w5-p1 : coloration en une passe).
    func testMathVariablesNumbersAndUnitsKeepTheirColours() {
        let text = "math\nprix ht : 12 eur\ntva : 21\n// prix ht oublié\ntotal : prix ht * tva / 100 = 2,52 eur\nprix htx 3"
        let (_, textView) = makeEditor(text, mode: .math)
        let ns = text as NSString
        let total = ns.range(of: "total")
        let use = ns.range(of: "prix ht", options: [], range: NSRange(location: total.location, length: ns.length - total.location))
        XCTAssertEqual(rgb(foreground(at: use.location, in: textView)), rgb(Palette.math), "variable citée")
        XCTAssertEqual(rgb(foreground(at: use.location + 5, in: textView)), rgb(Palette.math), "nom avec une espace")
        let tva = ns.range(of: "tva", options: [], range: NSRange(location: total.location, length: ns.length - total.location))
        XCTAssertEqual(rgb(foreground(at: tva.location, in: textView)), rgb(Palette.math))
        let hundred = ns.range(of: "100")
        XCTAssertEqual(rgb(foreground(at: hundred.location, in: textView)), rgb(Palette.code), "nombre")
        let twelve = ns.range(of: "12")
        XCTAssertEqual(rgb(foreground(at: twelve.location, in: textView)), rgb(Palette.code))
        let eur = ns.range(of: "eur")
        XCTAssertEqual(rgb(foreground(at: eur.location, in: textView)), rgb(Palette.list), "unité")
        let comment = ns.range(of: "// prix ht oublié")
        XCTAssertEqual(rgb(foreground(at: comment.location + 3, in: textView)), rgb(Palette.secondary), "commentaire")
        let longer = ns.range(of: "prix htx")
        XCTAssertEqual(rgb(foreground(at: longer.location, in: textView)), rgb(Palette.text), "« prix htx » n'est pas « prix ht »")
        XCTAssertEqual(rgb(foreground(at: longer.location + 9, in: textView)), rgb(Palette.code))
    }

    /// Décorer une note de calcul de 400 lignes et 50 variables reste rapide : les
    /// motifs des variables étaient compilés pour chaque ligne et chaque variable à
    /// chaque frappe (w5-p1, editor-14 : 25,6 s à 400 lignes en debug).
    func testMathDecorationOfALongNoteIsFast() {
        var lines = ["math"]
        for index in 0..<50 { lines.append("poste \(index) : \(index + 1) eur * 2") }
        for index in 0..<350 { lines.append("poste \(index % 50) + poste \((index + 7) % 50) * 3 = \(index) eur") }
        let text = lines.joined(separator: "\n")
        let (coordinator, _) = makeEditor(text, mode: .math)
        let start = Date()
        coordinator.decorate()
        let elapsed = Date().timeIntervalSince(start)
        print("[w5-p1] décoration math, 400 lignes, 50 variables : \(String(format: "%.3f", elapsed)) s")
        XCTAssertLessThan(elapsed, 0.5, "une frappe ne doit pas attendre la coloration")
    }

    // MARK: Annulation

    /// Texte remplacé d'un bloc (version reçue, mode changé, demande ⌘K) :
    /// annuler ne rejoue plus la frappe d'avant sur le nouveau texte, ce qui
    /// effaçait d'autres caractères ou levait une exception (editor-7).
    func testUndoAfterAnOutsideReplacementLeavesTheTextAlone() throws {
        let (_, textView) = makeEditor("list\nabc", mode: .list, inWindow: true)
        textView.insertText("def", replacementRange: NSRange(location: 8, length: 0))
        RunLoop.current.run(until: Date().addingTimeInterval(0.05)) // fin du groupe d'annulation de la frappe
        XCTAssertEqual(textView.string, "list\nabcdef")
        let undoManager = try XCTUnwrap(textView.undoManager)
        XCTAssertTrue(undoManager.canUndo)

        textView.string = "list\n* abcdef\n* x" // ce que fait updateNSView
        undoManager.undo()
        XCTAssertEqual(textView.string, "list\n* abcdef\n* x")

        // La frappe qui suit reste annulable.
        textView.insertText("ghi", replacementRange: NSRange(location: (textView.string as NSString).length, length: 0))
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(textView.string, "list\n* abcdef\n* xghi")
        undoManager.undo()
        XCTAssertEqual(textView.string, "list\n* abcdef\n* x")

        // Texte plus court que la frappe à annuler : plus d'exception.
        textView.insertText("ghi", replacementRange: NSRange(location: (textView.string as NSString).length, length: 0))
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        textView.string = "a"
        undoManager.undo()
        XCTAssertEqual(textView.string, "a")
    }

    // MARK: Composition (touches mortes, saisie japonaise ou chinoise)

    /// La décoration pendant une composition ne la valide pas : « ^ » puis « e »
    /// donne « ê » (editor-13, non reproduit sur macOS ; gardé comme garde-fou).
    func testDeadKeyCompositionSurvivesDecoration() {
        let (coordinator, textView) = makeEditor("list\n- pain", mode: .list, inWindow: true)
        textView.setSelectedRange(NSRange(location: 11, length: 0))
        textView.setMarkedText("^", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        coordinator.decorate()
        XCTAssertTrue(textView.hasMarkedText())
        XCTAssertEqual(textView.markedRange(), NSRange(location: 11, length: 1))
        textView.insertText("ê", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(textView.hasMarkedText())
        XCTAssertEqual(textView.string, "list\n- painê")
    }
}
