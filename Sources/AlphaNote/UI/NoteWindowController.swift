import AppKit
import SwiftUI

extension Notification.Name {
    static let alphaNoteWindowWillHide = Notification.Name("alphaNoteWindowWillHide")
    static let alphaNoteWindowDidShow = Notification.Name("alphaNoteWindowDidShow")
    static let alphaNoteHideWindow = Notification.Name("alphaNoteHideWindow")
    /// Échap dans la fenêtre de notes, hors de l'éditeur (minuteur, coffre
    /// fermé, titre, liste) : la vue des notes décide (⌘K d'abord, puis cacher).
    static let alphaNoteEscape = Notification.Name("alphaNoteEscape")
}

final class NoteWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Échap que rien n'a pris avant la fenêtre (minuteur, coffre fermé,
    /// titre…) : l'éditeur, le champ ⌘K et la recherche le prennent eux-mêmes.
    override func cancelOperation(_ sender: Any?) {
        NotificationCenter.default.post(name: .alphaNoteEscape, object: self)
    }
}

/// La fenêtre-bloc-notes : flottante (réglage « toujours au premier plan »),
/// cadre mémorisé, suit l'espace actif, se cache avec Échap ou le raccourci.
final class NoteWindowController: NSWindowController, NSWindowDelegate {
    static let alwaysOnTopKey = "alwaysOnTop"
    static let sidebarVisibleKey = "sidebarVisible"

    /// Volet des notes (260) + zone de note assez large pour le minuteur.
    private static let sidebarWidth: CGFloat = 260
    private static let minimumNoteWidth: CGFloat = 400
    private static let defaultWidth: CGFloat = 680
    /// Délai après lequel un fondu (0,16 s au plus) est tenu pour terminé.
    private static let fadeDeadline: TimeInterval = 0.4
    private var hostingView: NSHostingView<NoteListView>!
    private var isHiding = false
    private var isDemoted = false
    /// Numéro de la dernière demande d'affichage ou de masquage : une fin de
    /// fondu ou un délai de garde d'une demande plus ancienne ne fait rien.
    private var transition = 0

    init() {
        let window = NoteWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.defaultWidth, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.backgroundColor = Palette.window
        window.isOpaque = true // rien ne doit transparaître des fenêtres du dessous
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.setFrameAutosaveName("AlphaNoteMainWindow")
        if !window.setFrameUsingName("AlphaNoteMainWindow") {
            window.center()
        }

        hostingView = NSHostingView(rootView: NoteListView())
        // La vue SwiftUI ne pilote jamais la taille de la fenêtre : ouvrir le
        // volet des notes ne doit pas élargir la fenêtre, il partage la place.
        hostingView.sizingOptions = []
        window.contentView = hostingView

        super.init(window: window)
        window.delegate = self
        applyLevel()
        applyMinimumWidth()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var isVisible: Bool { window?.isVisible == true }

    /// La fenêtre de notes est celle sur laquelle on travaille : à l'écran,
    /// fenêtre principale de l'app, sans feuille ouverte. Les commandes du
    /// menu « Notes » n'agissent que dans ce cas.
    var isInFront: Bool {
        guard let window else { return false }
        return window.isVisible && !isHiding && window.isMainWindow && window.attachedSheet == nil
    }

    /// Niveau de la fenêtre : flottante si « toujours au premier plan », sauf
    /// tant qu'une autre fenêtre d'AlphaNote (Réglages, Aide, Mises à jour)
    /// est active. Rappelée à chaque changement de réglage : elle ne doit pas
    /// repasser devant la fenêtre des Réglages pendant qu'on y coche une case.
    func applyLevel() {
        guard let window else { return }
        let onTop = UserDefaults.standard.object(forKey: Self.alwaysOnTopKey) as? Bool ?? true
        let wanted: NSWindow.Level = onTop && !isDemoted ? .floating : .normal
        if window.level != wanted { window.level = wanted }
    }

    /// Largeur minimale selon le volet des notes : ouvert, la fenêtre s'élargit
    /// juste assez pour que la note garde sa place (sinon tout est rogné).
    func applyMinimumWidth() {
        guard let window else { return }
        let sidebarVisible = UserDefaults.standard.bool(forKey: Self.sidebarVisibleKey)
        let minimum = Self.minimumNoteWidth + (sidebarVisible ? Self.sidebarWidth + 1 : 0)
        window.contentMinSize = NSSize(width: minimum, height: 320)
        let content = window.contentRect(forFrameRect: window.frame)
        guard content.width < minimum else { return }
        var frame = window.frame
        frame.size.width += minimum - content.width
        if let screen = window.screen?.visibleFrame, frame.maxX > screen.maxX {
            frame.origin.x = max(screen.minX, screen.maxX - frame.width)
        }
        window.setFrame(frame, display: true, animate: window.isVisible)
    }

    /// Passe au niveau normal tant que Réglages, l'Aide ou la fenêtre des
    /// mises à jour est active, pour ne pas les recouvrir.
    func demote() {
        isDemoted = true
        applyLevel()
    }

    /// La fenêtre de notes redevient active : elle reprend son niveau.
    func promote() {
        isDemoted = false
        applyLevel()
    }

    func showWindow() {
        guard let window else { return }
        // Toute demande d'affichage annule un masquage en cours : sa fin de
        // fondu (ou son délai de garde) ne doit plus retirer la fenêtre.
        transition += 1
        let current = transition
        isHiding = false
        applyLevel()
        window.backgroundColor = Palette.window

        // Cachée par Échap ou le raccourci, l'app a rendu la main (NSApp.hide).
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        NSApp.activate(ignoringOtherApps: true)
        // Réduite dans le Dock (⌘M, bouton jaune) : elle en ressort.
        if window.isMiniaturized { window.deminiaturize(nil) }
        if !window.isVisible { window.alphaValue = 0 }
        window.makeKeyAndOrderFront(nil)
        window.makeMain()

        // Déjà affichée et opaque : pas de fondu à rejouer.
        if window.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                window.animator().alphaValue = 1
            }
            // Le fondu ne doit jamais laisser la fenêtre invisible : s'il ne se
            // joue pas (écran en veille, app pas encore au premier plan), on le termine.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.fadeDeadline) { [weak self, weak window] in
                guard let self, let window, self.transition == current, window.isVisible else { return }
                window.alphaValue = 1
            }
        }

        DispatchQueue.main.async { [weak self] in
            self?.focusEditor()
            NotificationCenter.default.post(name: .alphaNoteWindowDidShow, object: nil)
        }
    }

    func hideWindow() {
        guard let window, window.isVisible, !isHiding else { return }
        transition += 1
        let current = transition
        isHiding = true
        NotificationCenter.default.post(name: .alphaNoteWindowWillHide, object: nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            window.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            self?.finishHiding(current)
        }
        // Même garde-fou qu'à l'affichage : sans fin de fondu, la fenêtre
        // resterait à l'écran et ne pourrait plus jamais être cachée.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fadeDeadline) { [weak self] in
            self?.finishHiding(current)
        }
    }

    /// Fin d'un masquage — sans effet si la fenêtre a été redemandée entre-temps.
    private func finishHiding(_ generation: Int) {
        guard generation == transition, isHiding, let window else { return }
        window.orderOut(nil)
        window.alphaValue = 1
        isHiding = false
        // Rendre la main à l'app d'avant : sans fenêtre, AlphaNote restait au
        // premier plan et la frappe suivante n'allait nulle part. Pas si une
        // autre fenêtre d'AlphaNote reste à l'écran (Réglages, Aide, Mises à jour).
        if NSApp.isActive, !Self.keepsAppActive(NSApp.windows, besides: window) {
            NSApp.hide(nil)
        }
    }

    /// Une autre fenêtre d'AlphaNote reste-t-elle à l'écran, de celles qu'on
    /// utilise (pas l'icône de la barre des menus ni une bulle d'aide) ?
    static func keepsAppActive(_ windows: [NSWindow], besides noteWindow: NSWindow) -> Bool {
        windows.contains { $0 !== noteWindow && $0.isVisible && $0.canBecomeKey }
    }

    func toggle() {
        switch Self.toggleAction(isVisible: isVisible, isHiding: isHiding, isKey: window?.isKeyWindow == true) {
        case .hide:
            hideWindow()
        case .show:
            showWindow()
        case .bringToFront:
            if NSApp.isHidden { NSApp.unhideWithoutActivation() }
            NSApp.activate(ignoringOtherApps: true)
            if window?.isMiniaturized == true { window?.deminiaturize(nil) }
            window?.makeKeyAndOrderFront(nil)
            focusEditor()
        }
    }

    enum ToggleAction: Equatable { case show, hide, bringToFront }

    /// Ce que fait le raccourci global. Pendant le fondu de masquage la
    /// fenêtre compte comme cachée : un second appui la ramène (il était ignoré).
    static func toggleAction(isVisible: Bool, isHiding: Bool, isKey: Bool) -> ToggleAction {
        if isHiding || !isVisible { return .show }
        return isKey ? .hide : .bringToFront
    }

    func focusEditor() {
        guard let window, let contentView = window.contentView,
              let textView = firstTextView(in: contentView) else { return }
        window.makeFirstResponder(textView)
    }

    private func firstTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NoteTextView { return textView }
        for subview in view.subviews {
            if let found = firstTextView(in: subview) { return found }
        }
        return nil
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hideWindow()
        return false
    }
}
