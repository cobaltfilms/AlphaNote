import SwiftUI
import AppKit

/// Champ « enregistreur de raccourci » : clic, puis appui sur une combinaison
/// avec au moins un modificateur (ou une touche de fonction).
struct HotkeyRecorderView: NSViewRepresentable {
    @Binding var keyCode: Int
    @Binding var modifiers: UInt

    func makeNSView(context: Context) -> RecorderControl {
        let control = RecorderControl()
        control.onRecord = { code, flags in
            keyCode = Int(code)
            modifiers = flags.rawValue
        }
        control.display = HotkeySettings.describe(keyCode: UInt32(keyCode), modifiers: NSEvent.ModifierFlags(rawValue: modifiers))
        return control
    }

    func updateNSView(_ control: RecorderControl, context: Context) {
        control.isEnabled = context.environment.isEnabled
        if !control.isRecording {
            control.display = HotkeySettings.describe(keyCode: UInt32(keyCode), modifiers: NSEvent.ModifierFlags(rawValue: modifiers))
        }
    }

    final class RecorderControl: NSView {
        var onRecord: (UInt32, NSEvent.ModifierFlags) -> Void = { _, _ in }
        var display = "" { didSet { needsDisplay = true } }
        /// Suit `.disabled(…)` : un champ désactivé ne prend ni le focus ni de raccourci.
        var isEnabled = true {
            didSet {
                guard isEnabled != oldValue else { return }
                if !isEnabled { isRecording = false }
                needsDisplay = true
            }
        }
        private(set) var isRecording = false { didSet { needsDisplay = true } }

        override var acceptsFirstResponder: Bool { isEnabled }
        override var intrinsicContentSize: NSSize { NSSize(width: 150, height: 26) }

        private var keyObservers: [NSObjectProtocol] = []

        /// Hors fenêtre (changement d'onglet) : l'enregistrement s'arrête.
        /// Dans une fenêtre : l'anneau de focus suit son état actif.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            keyObservers.forEach(NotificationCenter.default.removeObserver)
            keyObservers = []
            guard let window else {
                isRecording = false
                return
            }
            let center = NotificationCenter.default
            keyObservers = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in self?.needsDisplay = true }
            }
        }

        deinit {
            keyObservers.forEach(NotificationCenter.default.removeObserver)
        }

        // MARK: Accessibilité : un bouton, « appuyer » lance l'enregistrement.

        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .button }
        override func accessibilityLabel() -> String? { "Raccourci global" }
        override func accessibilityValue() -> Any? { isRecording ? "Enregistrement en cours" : display }
        override func isAccessibilityEnabled() -> Bool { isEnabled }
        override func accessibilityPerformPress() -> Bool {
            guard isEnabled else { return false }
            window?.makeFirstResponder(self)
            isRecording = true
            return true
        }

        /// L'enregistrement ne commence que sur un geste explicite : un clic,
        /// ou Espace / Retour quand le champ a le focus clavier. Recevoir le
        /// focus ne suffit pas : à l'ouverture des Réglages la fenêtre le donne
        /// d'office au premier champ, et la combinaison tapée ensuite (⌘W pour
        /// fermer, ⌘Q…) devenait le raccourci global.
        override func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            window?.makeFirstResponder(self)
            isRecording = true
        }

        override func becomeFirstResponder() -> Bool {
            needsDisplay = true
            return isEnabled
        }

        override func resignFirstResponder() -> Bool {
            isRecording = false
            return true
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard isRecording else { return super.performKeyEquivalent(with: event) }
            return handle(event)
        }

        override func keyDown(with event: NSEvent) {
            if isRecording {
                if !handle(event) { NSSound.beep() }
            } else if isEnabled, [49, 36, 76].contains(event.keyCode) { // Espace, Retour, Entrée
                isRecording = true
            } else {
                super.keyDown(with: event)
            }
        }

        private func handle(_ event: NSEvent) -> Bool {
            if event.keyCode == 53 { // Échap : annule
                isRecording = false
                window?.makeFirstResponder(nil)
                return true
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard HotkeySettings.isRecordable(keyCode: UInt32(event.keyCode), modifiers: flags) else { return false }
            onRecord(UInt32(event.keyCode), flags)
            isRecording = false
            window?.makeFirstResponder(nil)
            return true
        }

        override func draw(_ dirtyRect: NSRect) {
            let hasFocus = isEnabled && window?.firstResponder === self && window?.isKeyWindow == true
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
            (isRecording ? NSColor.controlAccentColor.withAlphaComponent(0.12) : NSColor.controlBackgroundColor).setFill()
            path.fill()
            (isRecording ? NSColor.controlAccentColor : hasFocus ? NSColor.keyboardFocusIndicatorColor : NSColor.separatorColor).setStroke()
            path.lineWidth = isRecording ? 1.5 : 1
            path.stroke()

            let text = isRecording ? "Tapez le raccourci…" : display
            let color: NSColor = !isEnabled ? .disabledControlTextColor : isRecording ? .secondaryLabelColor : .labelColor
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: isRecording ? 11 : 13, weight: .medium),
                .foregroundColor: color
            ]
            let size = (text as NSString).size(withAttributes: attributes)
            let origin = NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2)
            (text as NSString).draw(at: origin, withAttributes: attributes)
        }
    }
}
