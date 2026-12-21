import AppKit
import SwiftUI

/// Fenêtre secondaire (Réglages, Aide, Mises à jour) : ⌘W la ferme, comme
/// partout sur Mac, sans menu « Fichier ».
final class AuxiliaryWindow: NSWindow {
    /// Échap ferme aussi la fenêtre (petits panneaux comme « Mises à jour »).
    var closesOnEscape = false

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard event.type == .keyDown, Self.isCloseShortcut(
            modifiers: event.modifierFlags,
            characters: event.charactersIgnoringModifiers,
            commandCharacters: event.characters(byApplyingModifiers: .command)
        ) else { return false }
        performClose(nil)
        return true
    }

    /// ⌘W, quelle que soit la disposition du clavier : la lettre de la touche,
    /// ou celle que la disposition donne avec ⌘ (claviers non latins, Dvorak ⌘).
    static func isCloseShortcut(modifiers: NSEvent.ModifierFlags, characters: String?, commandCharacters: String?) -> Bool {
        guard modifiers.intersection([.command, .option, .control, .shift]) == .command else { return false }
        return characters?.lowercased() == "w" || commandCharacters?.lowercased() == "w"
    }

    override func cancelOperation(_ sender: Any?) {
        if closesOnEscape { performClose(sender) } else { super.cancelOperation(sender) }
    }
}

extension Notification.Name {
    /// Les Réglages quittent l'onglet affiché (autre onglet, fenêtre fermée) :
    /// les champs pas encore validés sont gardés (mot de passe Nextcloud).
    static let alphaNoteSettingsWillLeavePane = Notification.Name("alphaNoteSettingsWillLeavePane")
}

/// La fenêtre des Réglages, créée par l'app et seulement quand on la demande
/// (⌘, · engrenage · menu de la barre des menus).
///
/// Ce n'est pas une scène SwiftUI `Settings` : seule scène de l'app, elle était
/// ouverte d'office par SwiftUI à chaque lancement, et `showSettingsWindow:`
/// ne l'ouvre plus à la demande depuis macOS 14. Les onglets qui lisent le
/// trousseau (Synchronisation, IA, Coffre) ne sont construits qu'à leur
/// premier affichage : ouvrir les Réglages ne le sollicite pas pour des
/// onglets qu'on ne regarde pas.
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    static let selectedPaneKey = "settingsSelectedPane"
    /// Onglet mémorisé par l'ancienne scène SwiftUI (un rang, pas un nom).
    static let legacySelectedIndexKey = "com_apple_SwiftUI_Settings_selectedTabIndex"
    static let frameAutosaveName = "AlphaNoteSettingsWindow"
    static let paneSize = NSSize(width: 620, height: 560)

    let tabs: SettingsTabViewController

    init(defaults: UserDefaults = .standard) {
        tabs = SettingsTabViewController(defaults: defaults)
        let window = AuxiliaryWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        // Jamais rouverte par le système au lancement suivant.
        window.isRestorable = false
        window.setContentSize(Self.paneSize)
        window.title = tabs.selectedPane.title
        super.init(window: window)
        if !window.setFrameUsingName(Self.frameAutosaveName) {
            window.center()
        }
        window.setFrameAutosaveName(Self.frameAutosaveName)
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            NotificationCenter.default.post(name: .alphaNoteSettingsWillLeavePane, object: nil)
        }
    }

    private var closeObserver: NSObjectProtocol?

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Ouvre les Réglages (sur l'onglet demandé, sinon le dernier consulté).
    func show(_ pane: SettingsPane? = nil) {
        if let pane { tabs.select(pane) }
        // L'app a pu être cachée avec les notes (Échap, raccourci) : la montrer
        // d'abord, sinon les Réglages passeraient devant dans une app cachée.
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        NSApp.activate(ignoringOtherApps: true)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    static func storedPane(_ defaults: UserDefaults) -> SettingsPane {
        if let raw = defaults.string(forKey: selectedPaneKey), let pane = SettingsPane(rawValue: raw) {
            return pane
        }
        if let index = defaults.object(forKey: legacySelectedIndexKey) as? Int,
           SettingsPane.allCases.indices.contains(index) {
            return SettingsPane.allCases[index]
        }
        return .general
    }
}

/// Onglets en barre d'outils, comme toute fenêtre de réglages Mac.
final class SettingsTabViewController: NSTabViewController {
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        transitionOptions = []
        for pane in SettingsPane.allCases {
            let item = NSTabViewItem(viewController: SettingsPaneViewController(pane: pane))
            item.identifier = pane.rawValue
            item.label = pane.title
            item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
            addTabViewItem(item)
        }
        let stored = SettingsWindowController.storedPane(defaults)
        selectedTabViewItemIndex = SettingsPane.allCases.firstIndex(of: stored) ?? 0
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var selectedPane: SettingsPane {
        let index = selectedTabViewItemIndex
        return SettingsPane.allCases.indices.contains(index) ? SettingsPane.allCases[index] : .general
    }

    /// Les onglets dont la vue existe déjà (les autres n'ont rien construit).
    var loadedPanes: [SettingsPane] {
        tabViewItems.compactMap { item in
            guard let controller = item.viewController as? SettingsPaneViewController,
                  controller.isViewLoaded else { return nil }
            return controller.pane
        }
    }

    func select(_ pane: SettingsPane) {
        guard let index = SettingsPane.allCases.firstIndex(of: pane) else { return }
        selectedTabViewItemIndex = index
    }

    override func tabView(_ tabView: NSTabView, willSelect tabViewItem: NSTabViewItem?) {
        // Avant que l'onglet affiché ne s'en aille : ce qu'il n'a pas encore gardé l'est.
        NotificationCenter.default.post(name: .alphaNoteSettingsWillLeavePane, object: nil)
        super.tabView(tabView, willSelect: tabViewItem)
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        let pane = selectedPane
        view.window?.title = pane.title
        if defaults.string(forKey: SettingsWindowController.selectedPaneKey) != pane.rawValue {
            defaults.set(pane.rawValue, forKey: SettingsWindowController.selectedPaneKey)
        }
    }
}

/// Un onglet : sa vue SwiftUI n'est créée qu'au premier affichage.
final class SettingsPaneViewController: NSViewController {
    let pane: SettingsPane

    init(pane: SettingsPane) {
        self.pane = pane
        super.init(nibName: nil, bundle: nil)
        title = pane.title
        preferredContentSize = SettingsWindowController.paneSize
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let size = SettingsWindowController.paneSize
        view = NSHostingView(rootView: pane.content.frame(width: size.width, height: size.height))
    }
}
