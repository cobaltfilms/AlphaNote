import AppKit

/// La barre des menus, construite avec AppKit.
///
/// AlphaNote n'a pas de scène SwiftUI : ses fenêtres (notes, Réglages, Aide,
/// mises à jour) sont toutes créées par l'app, à la demande. Avec une scène
/// `Settings` pour seule scène, SwiftUI ouvrait lui-même la fenêtre des
/// Réglages à chaque lancement : SwiftPM déclare le SDK 14 dans le binaire, et
/// dans ce mode de compatibilité SwiftUI présente la première scène de l'app.
///
/// Les menus standard gardent les intitulés et les actions que le système leur
/// donnait : c'est à leur titre qu'AppKit reconnaît « Edit », « View » et
/// « Window » pour y ranger ses propres commandes (dictée, émojis, plein écran,
/// liste des fenêtres).
@MainActor
enum MainMenu {
    /// Ce qu'une commande du menu « Notes » envoie à la vue des notes.
    struct NoteCommand {
        let name: Notification.Name
        var object: Any?
        /// La commande affiche d'abord la fenêtre de notes (« Nouvelle note »).
        /// Les autres agissent sur la note à l'écran : sans fenêtre de notes
        /// au premier plan, elles sont inactives.
        var showsNoteWindow = false

        init(_ name: Notification.Name, object: Any? = nil, showsNoteWindow: Bool = false) {
            self.name = name
            self.object = object
            self.showsNoteWindow = showsNoteWindow
        }
    }

    /// Une commande du menu « Notes » est-elle utilisable ? « Supprimer la
    /// note » (⌥⌘⌫) tapé pendant que les Réglages sont devant, ou fenêtre
    /// cachée, supprimait la note courante sans qu'on la voie.
    nonisolated static func isAvailable(_ command: NoteCommand, noteWindowInFront: Bool) -> Bool {
        command.showsNoteWindow || noteWindowInFront
    }

    static let convertToListIdentifier = NSUserInterfaceItemIdentifier("alphanote.menu.convertToList")
    static let settingsIdentifier = NSUserInterfaceItemIdentifier("alphanote.menu.settings")
    static let listShortcutKeyKey = "listModeShortcutKey"
    static let listShortcutModifiersKey = "listModeShortcutModifiers"

    /// Construit la barre des menus et la branche sur `NSApp` (menus Services,
    /// Window et Help gérés par le système).
    static func install(target: AppDelegate) {
        let menu = make(target: target)
        NSApp.mainMenu = menu
        NSApp.servicesMenu = menu.items.first?.submenu?.items.first { $0.title == "Services" }?.submenu
        NSApp.windowsMenu = menu.items.first { $0.title == "Window" }?.submenu
        NSApp.helpMenu = menu.items.first { $0.title == "Help" }?.submenu
    }

    static func make(target: AnyObject?, defaults: UserDefaults = .standard) -> NSMenu {
        let main = NSMenu()
        main.addItem(submenuItem("AlphaNote", appMenu(target: target)))
        main.addItem(submenuItem("Edit", editMenu()))
        main.addItem(submenuItem("View", NSMenu(title: "View")))
        main.addItem(submenuItem("Notes", notesMenu(target: target, defaults: defaults)))
        main.addItem(submenuItem("Window", windowMenu()))
        main.addItem(submenuItem("Help", helpMenu(target: target)))
        return main
    }

    // MARK: Menus

    private static func appMenu(target: AnyObject?) -> NSMenu {
        let menu = NSMenu(title: "AlphaNote")
        menu.addItem(responderItem("About AlphaNote", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        menu.addItem(targetedItem("Rechercher des mises à jour…", #selector(AppDelegate.checkForUpdates), target: target))
        menu.addItem(.separator())
        let settings = targetedItem("Settings…", #selector(AppDelegate.openSettings), key: ",", target: target)
        settings.identifier = settingsIdentifier
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(submenuItem("Services", NSMenu(title: "Services")))
        menu.addItem(.separator())
        menu.addItem(responderItem("Hide AlphaNote", #selector(NSApplication.hide(_:)), key: "h"))
        menu.addItem(responderItem("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h", modifiers: [.command, .option]))
        menu.addItem(responderItem("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(responderItem("Quit AlphaNote", #selector(NSApplication.terminate(_:)), key: "q"))
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(responderItem("Undo", Selector(("undo:")), key: "z"))
        menu.addItem(responderItem("Redo", Selector(("redo:")), key: "z", modifiers: [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(responderItem("Cut", #selector(NSText.cut(_:)), key: "x"))
        menu.addItem(responderItem("Copy", #selector(NSText.copy(_:)), key: "c"))
        menu.addItem(responderItem("Paste", #selector(NSText.paste(_:)), key: "v"))
        menu.addItem(responderItem("Delete", #selector(NSText.delete(_:))))
        menu.addItem(responderItem("Select All", #selector(NSText.selectAll(_:)), key: "a"))
        menu.addItem(.separator())
        menu.addItem(submenuItem("Find", findMenu()))
        return menu
    }

    /// La barre de recherche de l'éditeur (⌘F) : actions standard de
    /// NSTextFinder, sans cible, reçues par l'éditeur qui a le focus.
    private static func findMenu() -> NSMenu {
        let menu = NSMenu(title: "Find")
        func add(_ title: String, _ action: NSTextFinder.Action, key: String, modifiers: NSEvent.ModifierFlags = [.command]) {
            let item = responderItem(title, #selector(NSResponder.performTextFinderAction(_:)), key: key, modifiers: modifiers)
            item.tag = action.rawValue
            menu.addItem(item)
        }
        add("Find…", .showFindInterface, key: "f")
        add("Find and Replace…", .showReplaceInterface, key: "f", modifiers: [.command, .option])
        add("Find Next", .nextMatch, key: "g")
        add("Find Previous", .previousMatch, key: "g", modifiers: [.command, .shift])
        add("Use Selection for Find", .setSearchString, key: "e")
        return menu
    }

    private static func notesMenu(target: AnyObject?, defaults: UserDefaults) -> NSMenu {
        let menu = NSMenu(title: "Notes")
        let commandOption: NSEvent.ModifierFlags = [.command, .option]

        func add(_ title: String, _ command: NoteCommand, key: String, modifiers: NSEvent.ModifierFlags = commandOption) {
            menu.addItem(noteItem(title, command, key: key, modifiers: modifiers, target: target))
        }

        add("Nouvelle note", NoteCommand(.alphaNoteCreateNote, showsNoteWindow: true), key: "n")
        add("Note précédente", NoteCommand(.alphaNoteNavigatePrevious), key: functionKey(NSLeftArrowFunctionKey))
        add("Note suivante", NoteCommand(.alphaNoteNavigateNext), key: functionKey(NSRightArrowFunctionKey))
        add("Rayon précédent", NoteCommand(.alphaNotePreviousShelf), key: functionKey(NSUpArrowFunctionKey))
        add("Rayon suivant", NoteCommand(.alphaNoteNextShelf), key: functionKey(NSDownArrowFunctionKey))
        menu.addItem(.separator())
        add("Afficher / masquer la liste", NoteCommand(.alphaNoteToggleSidebar), key: "l")
        add("Markdown : brut / interprété", NoteCommand(.alphaNoteToggleMarkdown), key: "i")
        add("Demande en langage naturel…", NoteCommand(.alphaNoteToggleCommandField), key: "k", modifiers: [.command])
        // Sans raccourci : ⌘Z reste à l'éditeur, ⌘⇧Z à « Rétablir ».
        add("Annuler la dernière action de la barre", NoteCommand(.alphaNoteUndoBarAction), key: "")
        add("Note vocale : enregistrer / terminer", NoteCommand(.alphaNoteToggleVoiceNote), key: "r")
        add("Réunion : enregistrer / terminer…", NoteCommand(.alphaNoteToggleMeeting), key: "u")
        add("Ajouter une image…", NoteCommand(.alphaNoteAddImage), key: "")
        add("Rechercher dans les notes…", NoteCommand(.alphaNoteFocusSearch), key: "f", modifiers: [.command, .shift])
        menu.addItem(.separator())

        let modes = NSMenu(title: "Mode")
        for mode in NoteMode.allCases {
            modes.addItem(noteItem(mode.title, NoteCommand(.alphaNoteSetMode, object: mode),
                                   key: mode.shortcutCharacter, modifiers: commandOption, target: target))
        }
        menu.addItem(submenuItem("Mode", modes))

        let shortcut = listShortcut(defaults: defaults)
        let convert = noteItem("Convertir en liste", NoteCommand(.alphaNoteConvertToList),
                               key: shortcut.key, modifiers: shortcut.modifiers, target: target)
        convert.identifier = convertToListIdentifier
        menu.addItem(convert)
        menu.addItem(.separator())

        add("Épingler / désépingler", NoteCommand(.alphaNoteTogglePin), key: "p")
        add("Archiver la note", NoteCommand(.alphaNoteArchiveCurrent), key: "e")
        add("Supprimer la note", NoteCommand(.alphaNoteDeleteCurrent), key: "\u{8}")
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(responderItem("Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m"))
        menu.addItem(responderItem("Zoom", #selector(NSWindow.performZoom(_:))))
        menu.addItem(.separator())
        menu.addItem(responderItem("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))))
        return menu
    }

    private static func helpMenu(target: AnyObject?) -> NSMenu {
        let menu = NSMenu(title: "Help")
        menu.addItem(targetedItem("Aide AlphaNote", #selector(AppDelegate.openHelpCenter), key: "h",
                                  modifiers: [.command, .shift], target: target))
        return menu
    }

    // MARK: Raccourci « Convertir en liste » (réglable)

    /// Le raccourci choisi dans Réglages › Apparence (⇧⌘L par défaut).
    static func listShortcut(defaults: UserDefaults = .standard) -> (key: String, modifiers: NSEvent.ModifierFlags) {
        let stored = (defaults.string(forKey: listShortcutKeyKey) ?? "l").lowercased()
        let key = stored.first.map(String.init) ?? "l"
        return (key, listShortcutModifiers(defaults.string(forKey: listShortcutModifiersKey) ?? "commandShift"))
    }

    /// Modificateurs du choix des Réglages (« commandShift »…).
    nonisolated static func listShortcutModifiers(_ raw: String) -> NSEvent.ModifierFlags {
        switch raw {
        case "command": return [.command]
        case "commandOption": return [.command, .option]
        case "commandControl": return [.command, .control]
        default: return [.command, .shift]
        }
    }

    /// Le champ « Touche » des Réglages : une lettre ou un chiffre, le dernier
    /// tapé gagne (où qu'il soit tapé à côté de l'ancien). Vide pendant la
    /// saisie : le menu garde alors « l ».
    nonisolated static func listShortcutKey(typed: String, previous: String) -> String {
        let filtered = typed.lowercased().filter { $0.isLetter || $0.isNumber }
        guard filtered.count > 1 else { return String(filtered) }
        var rest = filtered
        if let old = previous.lowercased().first, let index = rest.firstIndex(of: old) { rest.remove(at: index) }
        return rest.last.map(String.init) ?? String(filtered.last!)
    }

    /// La commande du menu qui a déjà ce raccourci (elle passe avant
    /// « Convertir en liste », dont le raccourci serait alors sans effet).
    static func listShortcutConflict(key: String, modifiers: NSEvent.ModifierFlags) -> String? {
        let key = key.lowercased()
        func find(in menu: NSMenu) -> String? {
            for item in menu.items {
                if let submenu = item.submenu, let found = find(in: submenu) { return found }
                guard item.identifier != convertToListIdentifier, !item.keyEquivalent.isEmpty else { continue }
                if item.keyEquivalent.lowercased() == key,
                   item.keyEquivalentModifierMask.intersection([.command, .option, .control, .shift]) == modifiers { return item.title }
            }
            return nil
        }
        return find(in: make(target: nil))
    }

    /// Applique le raccourci réglé à l'élément « Convertir en liste » (appelé
    /// à chaque changement de réglages : ne touche au menu que s'il a changé).
    static func refreshListShortcut(in menu: NSMenu?, defaults: UserDefaults = .standard) {
        guard let item = menu.flatMap({ find(convertToListIdentifier, in: $0) }) else { return }
        let shortcut = listShortcut(defaults: defaults)
        if item.keyEquivalent != shortcut.key { item.keyEquivalent = shortcut.key }
        if item.keyEquivalentModifierMask != shortcut.modifiers { item.keyEquivalentModifierMask = shortcut.modifiers }
    }

    static func find(_ identifier: NSUserInterfaceItemIdentifier, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            if item.identifier == identifier { return item }
            if let found = item.submenu.flatMap({ find(identifier, in: $0) }) { return found }
        }
        return nil
    }

    // MARK: Éléments

    private static func submenuItem(_ title: String, _ submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        submenu.title = title
        item.submenu = submenu
        return item
    }

    /// Action standard, envoyée au premier répondeur (fenêtre active, app).
    private static func responderItem(_ title: String, _ action: Selector, key: String = "",
                                      modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty { item.keyEquivalentModifierMask = modifiers }
        return item
    }

    private static func targetedItem(_ title: String, _ action: Selector, key: String = "",
                                     modifiers: NSEvent.ModifierFlags = [.command], target: AnyObject?) -> NSMenuItem {
        let item = responderItem(title, action, key: key, modifiers: modifiers)
        item.target = target
        return item
    }

    private static func noteItem(_ title: String, _ command: NoteCommand, key: String,
                                 modifiers: NSEvent.ModifierFlags, target: AnyObject?) -> NSMenuItem {
        let item = targetedItem(title, #selector(AppDelegate.performNoteCommand(_:)), key: key, modifiers: modifiers, target: target)
        item.representedObject = command
        return item
    }

    private static func functionKey(_ code: Int) -> String {
        UnicodeScalar(code).map { String(Character($0)) } ?? ""
    }
}
