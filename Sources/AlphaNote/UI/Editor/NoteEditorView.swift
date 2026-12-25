import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// L'éditeur unique d'AlphaNote. Un seul `NSTextView` pour tous les modes
/// texte : le mode (`plain`, `math`, `list`, `code`) ne fait que *décorer* le
/// texte — police, couleurs, résultats inline, cases à cocher en marge. Changer
/// de mode en tapant la première ligne ne détruit donc jamais l'éditeur, le
/// focus ni le curseur.
struct NoteEditorView: NSViewRepresentable {
    @Binding var text: String
    let mode: NoteMode
    let fontSize: Double
    let checkTrigger: String
    /// Faux : caché sous le Markdown interprété. Il garde son historique
    /// d'annulation, mais ne prend plus le clavier.
    var isActive = true
    var onEscape: () -> Void = {}
    /// Images collées ou déposées dans l'éditeur ; nil : refusées (texte seulement).
    var onImages: (([NoteStore.ImageSource]) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        // Pile TextKit 1 explicite : la marge à cases (mode liste) lit les
        // rectangles de ligne via NSLayoutManager, absent d'une vue TextKit 2.
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        layoutManager.addTextContainer(container)
        let textView = NoteTextView(frame: .zero, textContainer: container)
        textView.delegate = context.coordinator
        textView.isEditable = isActive
        textView.isSelectable = isActive
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticTextCompletionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        // Fond opaque (couleur adaptative) : un NSTextView sans fond ne nettoie
        // pas sa zone sale et laisse des fragments de glyphes.
        textView.backgroundColor = Palette.content
        textView.drawsBackground = true
        textView.insertionPointColor = Palette.accent
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.selectedTextAttributes = [.backgroundColor: Palette.selection]
        textView.onEscape = { context.coordinator.parent.onEscape() }
        textView.onImages = onImages
        textView.registerImageDrops()
        textView.onToggleItem = { [weak coordinator = context.coordinator] lineRange in
            coordinator?.toggleListItem(in: lineRange)
        }

        textView.string = text
        context.coordinator.textView = textView
        context.coordinator.applyMode(animated: false, received: true) // ouverture de la note

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Palette.content
        scrollView.documentView = textView

        DispatchQueue.main.async {
            textView.window?.makeFirstResponder(textView)
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let textView = coordinator.textView else { return }
        textView.onImages = onImages
        if textView.isSelectable != isActive {
            // Clavier rendu avant de le désactiver : rien ne se tape sans se voir.
            if !isActive, textView.window?.firstResponder === textView { textView.window?.makeFirstResponder(nil) }
            textView.isEditable = isActive
            textView.isSelectable = isActive
            if isActive { DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) } }
        }

        if !coordinator.isProgrammaticChange, textView.string != text {
            coordinator.isProgrammaticChange = true
            let selection = textView.selectedRange()
            textView.string = text
            let clamped = min(selection.location, (text as NSString).length)
            textView.setSelectedRange(NSRange(location: clamped, length: 0))
            coordinator.isProgrammaticChange = false
            coordinator.applyMode(animated: false, received: true) // version reçue (synchro, autre vue)
            return
        }

        if coordinator.appliedMode != mode || coordinator.appliedFontSize != fontSize || coordinator.appliedTrigger != checkTrigger {
            // Police ou raccourci changés, mode identique : ce n'est pas une
            // modification de la note, aucun résultat n'est réécrit.
            coordinator.applyMode(animated: true, received: coordinator.appliedMode == mode)
        }
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteEditorView
        weak var textView: NoteTextView?
        var isProgrammaticChange = false
        /// Le dernier changement de l'utilisateur ajoutait du texte (frappe, collage) ;
        /// lu par `textDidChange` pour placer le curseur après un résultat inséré.
        private var lastChangeInserted = false
        var appliedMode: NoteMode?
        var appliedFontSize: Double?
        var appliedTrigger: String?

        private let documentEvaluator = MathDocumentEvaluator()
        private var mathHighlighter = MathHighlighter()
        private var ratesObserver: NSObjectProtocol?

        init(parent: NoteEditorView) {
            self.parent = parent
            super.init()
            ratesObserver = NotificationCenter.default.addObserver(
                forName: .alphaNoteCurrencyRatesDidUpdate, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self, self.parent.mode == .math else { return }
                self.applyMathResults(respectCaret: false)
                self.decorate()
            }
        }

        deinit {
            if let ratesObserver { NotificationCenter.default.removeObserver(ratesObserver) }
        }

        // MARK: Délégué

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            if !isProgrammaticChange { lastChangeInserted = !(replacementString ?? "").isEmpty }
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard let textView, !isProgrammaticChange else { return }
            let typed = lastChangeInserted
            lastChangeInserted = false
            if parent.mode == .math || Self.detectMode(in: textView.string) == .math {
                applyMathResults(respectCaret: true, typed: typed)
            }
            publish()
            decorate()
        }

        private func publish() {
            guard let textView else { return }
            let newText = textView.string
            guard newText != parent.text else { return }
            parent.text = newText
        }

        // MARK: Mode

        /// `received` : le texte vient d'ailleurs (ouverture, synchro, ⌘K) ; il est montré
        /// tel qu'il est arrivé, aucun résultat n'est réécrit (MathInlineApplier).
        func applyMode(animated: Bool, received: Bool = false) {
            guard let textView else { return }
            appliedMode = parent.mode
            appliedFontSize = parent.fontSize
            appliedTrigger = parent.checkTrigger

            let isMono = parent.mode == .math || parent.mode == .code || parent.mode == .vault
            textView.font = isMono
                ? .monospacedSystemFont(ofSize: parent.fontSize, weight: .regular)
                : .systemFont(ofSize: parent.fontSize)
            textView.listGutterEnabled = parent.mode == .list
            textView.textContainerInset = NSSize(width: parent.mode == .list ? 40 : 18, height: 14)

            if parent.mode == .math {
                applyMathResults(respectCaret: false, received: received) // chargement : on rafraîchit tout
            }
            decorate()
            textView.needsDisplay = true
        }

        static func detectMode(in content: String) -> NoteMode {
            EditorTextRules.detectMode(in: content)
        }

        // MARK: Décoration

        func decorate() {
            guard let textView, let storage = textView.textStorage else { return }
            let text = textView.string
            let nsText = text as NSString
            let fullRange = NSRange(location: 0, length: nsText.length)
            let mode = Self.detectMode(in: text)
            let size = parent.fontSize
            let baseFont: NSFont = (mode == .math || mode == .code || mode == .vault)
                ? .monospacedSystemFont(ofSize: size, weight: .regular)
                : .systemFont(ofSize: size)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = mode == .code ? 1 : 3

            storage.beginEditing()
            storage.setAttributes([
                .font: baseFont,
                .foregroundColor: Palette.text,
                .paragraphStyle: paragraph
            ], range: fullRange)

            var itemLines: [NoteTextView.ItemLine] = []
            var mathLines: [NSRange] = []
            let variableNames = mode == .math ? documentEvaluator.variableNames(in: text) : []
            let trigger = parent.checkTrigger.isEmpty ? "/x" : parent.checkTrigger

            var location = 0
            let lines = text.components(separatedBy: .newlines)
            for (index, line) in lines.enumerated() {
                let nsLine = line as NSString
                let lineRange = NSRange(location: location, length: nsLine.length)
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                defer {
                    location += nsLine.length
                    if index < lines.count - 1 { location += 1 }
                }

                // En-tête de mode : discret.
                if index == 0, Self.isModeHeader(trimmed) {
                    storage.addAttributes([
                        .foregroundColor: Palette.secondary,
                        .font: NSFont.systemFont(ofSize: max(10, size - 2), weight: .semibold)
                    ], range: lineRange)
                    continue
                }
                // Pièce jointe (cachée d'ordinaire, comme sur iPhone) : discrète, jamais une case.
                if NoteAttachments.isImageLine(line) {
                    storage.addAttributes([
                        .foregroundColor: Palette.secondary,
                        .font: NSFont.systemFont(ofSize: max(10, size - 3))
                    ], range: lineRange)
                    continue
                }

                switch mode {
                case .plain:
                    break
                case .code:
                    break
                case .timer, .vault:
                    break
                case .list:
                    if trimmed.isEmpty { continue }
                    if ListModeFormatter.isHeading(trimmed) {
                        storage.addAttributes([
                            .font: NSFont.systemFont(ofSize: size + 2, weight: .bold)
                        ], range: lineRange)
                    } else if ListModeFormatter.isComment(trimmed) {
                        storage.addAttributes([.foregroundColor: Palette.secondary], range: lineRange)
                    } else if EditorTextRules.isListItem(line, isFirstLine: index == 0, trigger: trigger) {
                        // Rappel et thème n'ont pas de case : les cocher les rendait illisibles.
                        let checked = Self.isChecked(trimmed, trigger: trigger)
                        if checked {
                            storage.addAttributes([
                                .foregroundColor: Palette.secondary,
                                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                .strikethroughColor: Palette.secondary
                            ], range: lineRange)
                        }
                        // Marqueur « - » ou « * » discret.
                        if let markerRange = line.range(of: #"^\s*[-*•]\s"#, options: .regularExpression) {
                            let ns = NSRange(markerRange, in: line)
                            storage.addAttributes([.foregroundColor: Palette.line],
                                                  range: NSRange(location: lineRange.location + ns.location, length: ns.length))
                        }
                        // Le déclencheur « /x » en fin de ligne presque invisible.
                        if checked, let triggerRange = line.range(of: trigger, options: [.caseInsensitive, .backwards]) {
                            let ns = NSRange(triggerRange, in: line)
                            storage.addAttributes([.foregroundColor: Palette.line],
                                                  range: NSRange(location: lineRange.location + ns.location, length: ns.length))
                        }
                        itemLines.append(NoteTextView.ItemLine(range: lineRange, checked: checked))
                    }
                case .math:
                    if decorateMathLine(line, lineRange: lineRange, in: storage, size: size) {
                        mathLines.append(lineRange)
                    }
                }
            }

            if mode == .math {
                // Nombres, unités puis variables, en une passe sur tout le texte (w5-p1).
                let found = mathHighlighter.highlights(in: text, lines: mathLines, variableNames: variableNames)
                for range in found.numbers { storage.addAttributes([.foregroundColor: Palette.code], range: range) }
                for range in found.units { storage.addAttributes([.foregroundColor: Palette.list], range: range) }
                for range in found.variables { storage.addAttributes([.foregroundColor: Palette.math], range: range) }
            }

            if mode == .plain {
                for link in URLDetector.linkRanges(in: text) {
                    storage.addAttributes([
                        .link: link.url,
                        .foregroundColor: Palette.accent2,
                        .underlineStyle: NSUnderlineStyle.single.rawValue
                    ], range: link.range)
                }
            }

            storage.endEditing()
            textView.itemLines = itemLines
            textView.setNeedsDisplay(textView.bounds)
        }

        /// Vrai si la ligne reçoit ensuite les couleurs des nombres, unités et variables.
        private func decorateMathLine(_ line: String, lineRange: NSRange, in storage: NSTextStorage, size: CGFloat) -> Bool {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") {
                storage.addAttributes([.foregroundColor: Palette.secondary], range: lineRange)
                return false
            }

            // Positions en unités UTF-16, celles du texte stocké (un emoji en compte deux), comme sur iOS.
            if let assignment = MathDocumentEvaluator.parseVariableAssignment(from: line),
               let colon = line.firstIndex(of: ":") {
                _ = assignment
                let length = NSRange(line.startIndex..<colon, in: line).length
                storage.addAttributes([
                    .foregroundColor: Palette.math,
                    .font: NSFont.monospacedSystemFont(ofSize: size, weight: .semibold)
                ], range: NSRange(location: lineRange.location, length: length))
            }

            if let equal = line.firstIndex(of: "=") {
                let offset = NSRange(line.startIndex..<equal, in: line).length
                storage.addAttributes([.foregroundColor: Palette.secondary],
                                      range: NSRange(location: lineRange.location + offset, length: 1))
                let resultOffset = offset + 1
                let resultLength = lineRange.length - resultOffset
                if resultLength > 0 {
                    storage.addAttributes([
                        .foregroundColor: Palette.accent2,
                        .font: NSFont.monospacedSystemFont(ofSize: size, weight: .semibold)
                    ], range: NSRange(location: lineRange.location + resultOffset, length: resultLength))
                }
            }

            return true
        }

        static func isModeHeader(_ trimmed: String) -> Bool {
            EditorTextRules.isModeHeader(trimmed)
        }

        static func isChecked(_ trimmed: String, trigger: String) -> Bool {
            EditorTextRules.isChecked(trimmed, trigger: trigger)
        }

        // MARK: Résultats math (remplacement ciblé, jamais du texte entier)

        /// `typed` : l'appel suit une frappe (pas une suppression ni un annuler) ; un résultat
        /// inséré pile au curseur le pousse alors après lui (voir `MathInlineApplier.adjustedCaret`).
        func applyMathResults(respectCaret: Bool = true, received: Bool = false, typed: Bool = false) {
            guard let textView, let storage = textView.textStorage, !textView.hasMarkedText() else { return }
            let selection = textView.selectedRange()
            let edits = MathInlineApplier.edits(
                for: textView.string,
                caret: respectCaret ? selection.location : nil,
                evaluator: documentEvaluator,
                received: received
            )
            guard !edits.isEmpty else { return }

            // Enregistrement undo avant toute modification (plages encore valides).
            let allowed = edits.filter { textView.shouldChangeText(in: $0.range, replacementString: $0.replacement) }
            lastChangeInserted = false // ces appels au délégué viennent du calcul, pas de l'utilisateur
            guard !allowed.isEmpty else { return }

            let newLocation = MathInlineApplier.adjustedCaret(selection.location, after: allowed, typed: typed)
            isProgrammaticChange = true
            storage.beginEditing()
            for edit in allowed { // déjà dans l'ordre inverse
                storage.replaceCharacters(in: edit.range, with: edit.replacement)
            }
            storage.endEditing()
            textView.didChangeText()
            textView.setSelectedRange(NSRange(location: max(0, min(newLocation, (textView.string as NSString).length)), length: 0))
            isProgrammaticChange = false
            publish()
        }

        // MARK: Liste

        func toggleListItem(in lineRange: NSRange) {
            guard let textView, let storage = textView.textStorage else { return }
            let nsText = textView.string as NSString
            guard NSMaxRange(lineRange) <= nsText.length else { return }
            let line = nsText.substring(with: lineRange)
            let replacement = EditorTextRules.toggledListLine(line, trigger: parent.checkTrigger)

            isProgrammaticChange = true
            if textView.shouldChangeText(in: lineRange, replacementString: replacement) {
                storage.replaceCharacters(in: lineRange, with: replacement)
                textView.didChangeText()
            }
            isProgrammaticChange = false
            publish()
            decorate()
        }
    }
}

// MARK: - NSTextView

final class NoteTextView: NSTextView {
    struct ItemLine {
        let range: NSRange
        let checked: Bool
    }

    var listGutterEnabled = false {
        didSet { updateGutter() }
    }
    var itemLines: [ItemLine] = [] {
        didSet { gutter?.needsDisplay = true }
    }
    private var gutter: ListGutterView?
    var onEscape: () -> Void = {}
    var onToggleItem: (NSRange) -> Void = { _ in }

    private let gutterWidth: CGFloat = 40
    private let boxSize: CGFloat = 15

    override func cancelOperation(_ sender: Any?) {
        onEscape()
    }

    // MARK: Images collées ou déposées (lot F)

    /// Une image collée ou déposée : elle va à la note (pièce jointe, avec son
    /// texte reconnu), jamais dans le texte. nil : refusée (note du coffre).
    var onImages: (([NoteStore.ImageSource]) -> Void)?

    /// Ce que porte un presse-papiers ou un glisser.
    enum Transfer: Equatable {
        /// Fichiers image (Finder) ou une image seule (Aperçu, capture) : pièces jointes.
        case images([NoteStore.ImageSource])
        /// Seulement des fichiers qui ne sont pas des images (PDF, vidéo…) :
        /// déposés, ils sont refusés — ni leur chemin écrit, ni rien d'importé.
        case otherFiles
        /// Du texte (même accompagné d'une image, comme d'une page web).
        case text
    }

    static func transfer(on board: NSPasteboard) -> Transfer {
        let files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !files.isEmpty {
            let images = files.filter { url in
                (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.conforms(to: .image)
                    ?? UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
            }
            return images.isEmpty ? .otherFiles : .images(images.map { .file($0) })
        }
        guard board.string(forType: .string) == nil else { return .text }
        for type in imageTypes {
            if let data = board.data(forType: type) { return .images([.data(data)]) }
        }
        return .text
    }

    /// Coller : des images deviennent des pièces jointes ; le reste (texte,
    /// nom d'un fichier copié) se colle comme avant.
    override func paste(_ sender: Any?) {
        if let onImages, case let .images(images) = Self.transfer(on: NSPasteboard.general) {
            onImages(images)
            return
        }
        super.paste(sender)
    }

    private static let imageTypes: [NSPasteboard.PasteboardType] = [
        .png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier), NSPasteboard.PasteboardType(UTType.heic.identifier)
    ]

    func registerImageDrops() {
        registerForDraggedTypes(registeredDraggedTypes + [.fileURL] + Self.imageTypes)
    }

    /// Glisser : images acceptées (si la note en prend), tout autre fichier
    /// refusé ; seul le texte suit le comportement d'un éditeur de texte.
    static func dragOperation(for transfer: Transfer, acceptsImages: Bool) -> NSDragOperation? {
        switch transfer {
        case .images: return acceptsImages ? .copy : []
        case .otherFiles: return []
        case .text: return nil // celle de NSTextView
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.dragOperation(for: Self.transfer(on: sender.draggingPasteboard), acceptsImages: onImages != nil)
            ?? super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.dragOperation(for: Self.transfer(on: sender.draggingPasteboard), acceptsImages: onImages != nil)
            ?? super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let transfer = Self.transfer(on: sender.draggingPasteboard)
        switch transfer {
        case let .images(images):
            guard let onImages else { return false }
            onImages(images)
            return true
        case .otherFiles:
            return false
        case .text:
            return super.performDragOperation(sender)
        }
    }

    /// Texte remplacé d'un bloc (version reçue par la synchro, mode changé,
    /// demande ⌘K, rappel ajouté) : l'historique d'annulation décrit l'ancien
    /// texte. Rejoué sur le nouveau, il effaçait d'autres caractères ou levait
    /// une exception ; il repart de zéro. La frappe, les cases et les résultats
    /// math passent par `shouldChangeText` et restent annulables.
    override var string: String {
        get { super.string }
        set {
            super.string = newValue
            guard let undoManager else { return }
            // AppKit inscrit la frappe auprès du stockage du texte.
            if let textStorage { undoManager.removeAllActions(withTarget: textStorage) }
            undoManager.removeAllActions(withTarget: self)
        }
    }

    // MARK: Marge à cases
    //
    // Le dessin se fait dans une sous-vue dédiée : sur macOS 14, ce qu'un
    // NSTextView dessine dans `draw(_:)` en dehors du texte n'atteint pas
    // l'écran (le rendu passe par sa propre couche). Une NSView ordinaire,
    // enfant du text view, défile avec lui et se redessine normalement.

    private func updateGutter() {
        if listGutterEnabled {
            if gutter == nil {
                let view = ListGutterView(frame: NSRect(x: 0, y: 0, width: textContainerInset.width, height: bounds.height))
                view.autoresizingMask = [.height]
                view.textView = self
                addSubview(view)
                gutter = view
            }
            gutter?.frame.size.width = textContainerInset.width
            gutter?.isHidden = false
            gutter?.needsDisplay = true
        } else {
            gutter?.isHidden = true
        }
    }

    override var textContainerInset: NSSize {
        didSet { gutter?.frame.size.width = textContainerInset.width }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        gutter?.frame.size.height = newSize.height
        gutter?.needsDisplay = true
    }

    /// Rectangle de la case pour une ligne d'élément, en coordonnées du text view.
    fileprivate func checkboxRect(for item: ItemLine) -> NSRect? {
        guard let layoutManager, let textContainer,
              let frame = lineFragmentFrame(for: item.range, layoutManager: layoutManager, container: textContainer) else { return nil }
        return NSRect(
            x: textContainerInset.width - boxSize - 10,
            y: frame.minY + (frame.height - boxSize) / 2 + textContainerInset.height,
            width: boxSize, height: boxSize
        )
    }

    /// Élément dont la ligne contient le point (coordonnées du text view). Sous
    /// la dernière ligne, ou sur la ligne vide qui suit un dernier retour à la
    /// ligne, aucun : `glyphIndex(for:)` rend le glyphe le plus proche, et un clic
    /// dans le vide cochait la dernière ligne (souvent un rappel).
    func itemLine(at point: NSPoint) -> ItemLine? {
        guard let layoutManager, let textContainer, layoutManager.numberOfGlyphs > 0 else { return nil }
        let containerPoint = NSPoint(x: max(0, point.x - textContainerInset.width), y: point.y - textContainerInset.height)
        let glyphIndex = layoutManager.glyphIndex(for: containerPoint, in: textContainer)
        let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        guard containerPoint.y >= fragment.minY, containerPoint.y < fragment.maxY else { return nil }
        let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        return itemLines.first { charIndex >= $0.range.location && charIndex < NSMaxRange($0.range) }
    }

    override func mouseDown(with event: NSEvent) {
        guard listGutterEnabled else { return super.mouseDown(with: event) }
        let point = convert(event.locationInWindow, from: nil)
        guard point.x < textContainerInset.width - 4, let item = itemLine(at: point) else {
            return super.mouseDown(with: event)
        }
        onToggleItem(item.range)
    }

    /// Entrée en mode liste : continue la puce « - » si la ligne en a une.
    override func insertNewline(_ sender: Any?) {
        guard listGutterEnabled else { return super.insertNewline(sender) }
        let nsText = string as NSString
        let lineRange = nsText.lineRange(for: NSRange(location: selectedRange().location, length: 0))
        let line = nsText.substring(with: lineRange).trimmingCharacters(in: .newlines)
        if let marker = line.range(of: #"^\s*[-*•]\s"#, options: .regularExpression) {
            let rest = line[marker.upperBound...].trimmingCharacters(in: .whitespaces)
            if rest.isEmpty {
                // Puce vide : on la retire au lieu d'en ajouter une.
                let markerNS = NSRange(location: lineRange.location, length: (String(line[marker]) as NSString).length)
                if shouldChangeText(in: markerNS, replacementString: "") {
                    textStorage?.replaceCharacters(in: markerNS, with: "")
                    didChangeText()
                }
                return
            }
            super.insertNewline(sender)
            insertText(String(line[marker]), replacementRange: selectedRange())
            return
        }
        super.insertNewline(sender)
    }

    private func lineFragmentFrame(for range: NSRange, layoutManager: NSLayoutManager, container: NSTextContainer) -> NSRect? {
        let length = (string as NSString).length
        guard range.location <= length else { return nil }
        let charIndex = min(range.location, max(0, length - 1))
        if length == 0 { return nil }
        let glyphIndex = layoutManager.glyphIndexForCharacter(at: charIndex)
        guard glyphIndex < layoutManager.numberOfGlyphs || range.length == 0 else {
            return layoutManager.extraLineFragmentRect
        }
        return layoutManager.lineFragmentRect(forGlyphAt: min(glyphIndex, max(0, layoutManager.numberOfGlyphs - 1)), effectiveRange: nil)
    }
}

/// Marge gauche du mode liste : une case par élément, cliquable.
final class ListGutterView: NSView {
    weak var textView: NoteTextView?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let textView, textView.listGutterEnabled else { return }
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)

        for item in textView.itemLines {
            guard let box = textView.checkboxRect(for: item) else { continue }
            let path = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
            if item.checked {
                Palette.list.setFill()
                path.fill()
                let check = NSBezierPath()
                check.lineWidth = 2
                check.lineCapStyle = .round
                check.lineJoinStyle = .round
                check.move(to: NSPoint(x: box.minX + 3.5, y: box.midY))
                check.line(to: NSPoint(x: box.minX + 6.5, y: box.maxY - 3.5))
                check.line(to: NSPoint(x: box.maxX - 3.5, y: box.minY + 3.5))
                Palette.content.setStroke()
                check.stroke()
            } else {
                path.lineWidth = 1.5
                Palette.secondary.setStroke()
                path.stroke()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let textView else { return }
        let point = textView.convert(event.locationInWindow, from: nil)
        if let item = textView.itemLine(at: point) {
            textView.onToggleItem(item.range)
        } else {
            textView.window?.makeFirstResponder(textView)
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}
