import XCTest
import AppKit
@testable import AlphaNote

/// Le socle macOS : barre des menus AppKit, fenêtre des Réglages créée à la
/// demande, enregistreur de raccourci. (Il n'y a plus de scène SwiftUI : seule
/// scène de l'app, `Settings` était ouverte d'office à chaque lancement.)
@MainActor
final class AppShellTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() async throws {
        suiteName = "AlphaNoteTests.AppShell.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: Barre des menus

    private func shortcut(_ item: NSMenuItem) -> String {
        var text = ""
        let mask = item.keyEquivalentModifierMask
        if mask.contains(.control) { text += "ctrl+" }
        if mask.contains(.option) { text += "opt+" }
        if mask.contains(.shift) { text += "shift+" }
        if mask.contains(.command) { text += "cmd+" }
        return item.keyEquivalent.isEmpty ? "" : text + item.keyEquivalent
    }

    private func submenu(_ title: String, in menu: NSMenu) throws -> NSMenu {
        try XCTUnwrap(menu.items.first { $0.title == title }?.submenu, "menu « \(title) » absent")
    }

    func testMenuBarKeepsTheStandardMenus() throws {
        let menu = MainMenu.make(target: nil, defaults: defaults)
        // « Edit », « View », « Window », « Help » : AppKit les reconnaît à leur
        // titre pour y ranger dictée, émojis, plein écran et liste des fenêtres.
        XCTAssertEqual(menu.items.map(\.title), ["AlphaNote", "Edit", "View", "Notes", "Window", "Help"])

        let app = try submenu("AlphaNote", in: menu)
        XCTAssertEqual(app.items.filter { !$0.isSeparatorItem }.map(\.title), [
            "About AlphaNote", "Rechercher des mises à jour…", "Settings…", "Services",
            "Hide AlphaNote", "Hide Others", "Show All", "Quit AlphaNote"
        ])
        let settings = try XCTUnwrap(MainMenu.find(MainMenu.settingsIdentifier, in: menu))
        XCTAssertEqual(shortcut(settings), "cmd+,")
        XCTAssertEqual(settings.action, #selector(AppDelegate.openSettings))

        let edit = try submenu("Edit", in: menu)
        XCTAssertEqual(edit.items.filter { !$0.isSeparatorItem }.map { "\($0.title) \(shortcut($0))" }, [
            "Undo cmd+z", "Redo shift+cmd+z", "Cut cmd+x", "Copy cmd+c", "Paste cmd+v", "Delete ", "Select All cmd+a", "Find "
        ])
        // Actions standard : sans cible, elles suivent la chaîne des répondeurs.
        XCTAssertTrue(edit.items.filter { $0.submenu == nil }.allSatisfy { $0.target == nil })

        let help = try submenu("Help", in: menu)
        XCTAssertEqual(help.items.map { "\($0.title) \(shortcut($0))" }, ["Aide AlphaNote shift+cmd+h"])
    }

    /// ⌘F ouvre la barre de recherche de la note (documenté dans l'aide) :
    /// actions standard de NSTextFinder, envoyées à l'éditeur qui a le focus.
    /// Sans icône dans le Dock, le menu de l'app est inaccessible : le menu de
    /// la barre des menus propose lui aussi de rechercher une mise à jour.
    func testStatusMenuCanCheckForUpdates() throws {
        let target = NSObject()
        let menu = AppDelegate.makeStatusMenu(target: target)
        let item = try XCTUnwrap(menu.items.first { $0.title == "Rechercher des mises à jour…" }, menu.items.map(\.title).description)
        XCTAssertEqual(item.action, #selector(AppDelegate.checkForUpdates))
        XCTAssertTrue(item.target === target)
        // Le reste du menu est resté en place.
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title).filter { $0 != "Rechercher des mises à jour…" },
                       ["Afficher / masquer AlphaNote", "Nouvelle note", "Réglages…", "Aide AlphaNote", "Quitter AlphaNote"])
    }

    func testEditMenuHasTheFindCommands() throws {
        let edit = try submenu("Edit", in: MainMenu.make(target: nil, defaults: defaults))
        let find = try submenu("Find", in: edit)
        let expected: [(String, String, NSTextFinder.Action)] = [
            ("Find…", "cmd+f", .showFindInterface),
            ("Find and Replace…", "opt+cmd+f", .showReplaceInterface),
            ("Find Next", "cmd+g", .nextMatch),
            ("Find Previous", "shift+cmd+g", .previousMatch),
            ("Use Selection for Find", "cmd+e", .setSearchString)
        ]
        let items = find.items.filter { !$0.isSeparatorItem }
        XCTAssertEqual(items.map(\.title), expected.map(\.0))
        for (item, want) in zip(items, expected) {
            XCTAssertEqual(shortcut(item), want.1, item.title)
            XCTAssertEqual(item.action, #selector(NSResponder.performTextFinderAction(_:)), item.title)
            XCTAssertEqual(item.tag, want.2.rawValue, item.title)
            XCTAssertNil(item.target, item.title)
        }
    }

    func testNotesMenuCommandsAndShortcuts() throws {
        let menu = MainMenu.make(target: nil, defaults: defaults)
        let notes = try submenu("Notes", in: menu)
        let left = String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!))
        let right = String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))
        let expected: [(String, String, Notification.Name)] = [
            ("Nouvelle note", "opt+cmd+n", .alphaNoteCreateNote),
            ("Note précédente", "opt+cmd+" + left, .alphaNoteNavigatePrevious),
            ("Note suivante", "opt+cmd+" + right, .alphaNoteNavigateNext),
            // Les rayons, de haut en bas du volet.
            ("Rayon précédent", "opt+cmd+" + String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)), .alphaNotePreviousShelf),
            ("Rayon suivant", "opt+cmd+" + String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)), .alphaNoteNextShelf),
            ("Afficher / masquer la liste", "opt+cmd+l", .alphaNoteToggleSidebar),
            ("Markdown : brut / interprété", "opt+cmd+i", .alphaNoteToggleMarkdown),
            ("Demande en langage naturel…", "cmd+k", .alphaNoteToggleCommandField),
            // Ni ⌘Z (l'éditeur) ni ⌘⇧Z (Rétablir) : pas de raccourci.
            ("Annuler la dernière action de la barre", "", .alphaNoteUndoBarAction),
            ("Note vocale : enregistrer / terminer", "opt+cmd+r", .alphaNoteToggleVoiceNote),
            ("Réunion : enregistrer / terminer…", "opt+cmd+u", .alphaNoteToggleMeeting),
            // Lot F : le Mac ajoute des images (aussi ⌘V et glisser-déposer dans l'éditeur).
            ("Ajouter une image…", "", .alphaNoteAddImage),
            ("Rechercher dans les notes…", "shift+cmd+f", .alphaNoteFocusSearch),
            ("Convertir en liste", "shift+cmd+l", .alphaNoteConvertToList),
            ("Épingler / désépingler", "opt+cmd+p", .alphaNoteTogglePin),
            ("Archiver la note", "opt+cmd+e", .alphaNoteArchiveCurrent),
            ("Supprimer la note", "opt+cmd+\u{8}", .alphaNoteDeleteCurrent)
        ]
        let commands = notes.items.filter { !$0.isSeparatorItem && $0.submenu == nil }
        XCTAssertEqual(commands.map(\.title), expected.map(\.0))
        for (item, want) in zip(commands, expected) {
            XCTAssertEqual(shortcut(item), want.1, item.title)
            XCTAssertEqual((item.representedObject as? MainMenu.NoteCommand)?.name, want.2, item.title)
            XCTAssertEqual(item.action, #selector(AppDelegate.performNoteCommand(_:)), item.title)
        }

        let modes = try submenu("Mode", in: notes)
        XCTAssertEqual(modes.items.count, NoteMode.allCases.count)
        for (item, mode) in zip(modes.items, NoteMode.allCases) {
            XCTAssertEqual(item.title, mode.title)
            XCTAssertEqual(shortcut(item), "opt+cmd+" + mode.shortcutCharacter)
            let command = try XCTUnwrap(item.representedObject as? MainMenu.NoteCommand)
            XCTAssertEqual(command.name, .alphaNoteSetMode)
            XCTAssertEqual(command.object as? NoteMode, mode)
        }
        XCTAssertEqual(Set(NoteMode.allCases.map(\.shortcutCharacter)).count, NoteMode.allCases.count)
    }

    /// Deux commandes ne partagent jamais un raccourci (la seconde serait morte).
    func testNoShortcutIsUsedTwice() {
        let menu = MainMenu.make(target: nil, defaults: defaults)
        var seen: [String: String] = [:]
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu { walk(submenu) }
                let key = shortcut(item)
                guard !key.isEmpty else { continue }
                XCTAssertNil(seen[key], "« \(item.title) » et « \(seen[key] ?? "") » ont le même raccourci \(key)")
                seen[key] = item.title
            }
        }
        walk(menu)
        XCTAssertGreaterThan(seen.count, 20)
    }

    func testConvertToListShortcutFollowsTheSetting() throws {
        let menu = MainMenu.make(target: nil, defaults: defaults)
        let item = try XCTUnwrap(MainMenu.find(MainMenu.convertToListIdentifier, in: menu))
        XCTAssertEqual(shortcut(item), "shift+cmd+l")

        defaults.set("T", forKey: MainMenu.listShortcutKeyKey)
        defaults.set("commandControl", forKey: MainMenu.listShortcutModifiersKey)
        MainMenu.refreshListShortcut(in: menu, defaults: defaults)
        XCTAssertEqual(shortcut(item), "ctrl+cmd+t")

        defaults.set("", forKey: MainMenu.listShortcutKeyKey)
        defaults.set("n'importe quoi", forKey: MainMenu.listShortcutModifiersKey)
        MainMenu.refreshListShortcut(in: menu, defaults: defaults)
        XCTAssertEqual(shortcut(item), "shift+cmd+l")
    }

    /// Le champ « Touche » : le dernier caractère tapé gagne, effacer laisse
    /// le champ vide (le menu garde « l ») ; plus de retour forcé à « l ».
    func testListShortcutKeyFieldKeepsTheNewestCharacter() {
        XCTAssertEqual(MainMenu.listShortcutKey(typed: "", previous: "l"), "")
        XCTAssertEqual(MainMenu.listShortcutKey(typed: "lk", previous: "l"), "k")
        XCTAssertEqual(MainMenu.listShortcutKey(typed: "kl", previous: "l"), "k")
        XCTAssertEqual(MainMenu.listShortcutKey(typed: "K", previous: ""), "k")
        XCTAssertEqual(MainMenu.listShortcutKey(typed: "ll", previous: "l"), "l")
        XCTAssertEqual(MainMenu.listShortcutKey(typed: "l-", previous: "l"), "l")
        XCTAssertEqual(MainMenu.listShortcutKey(typed: "abc", previous: "l"), "c")
    }

    /// Un raccourci « Convertir en liste » déjà pris par une commande du menu
    /// est signalé (NSMenu prendrait la première, la conversion serait morte).
    func testListShortcutConflictsAreDetected() {
        XCTAssertEqual(MainMenu.listShortcutConflict(key: "l", modifiers: [.command, .option]), "Afficher / masquer la liste")
        XCTAssertEqual(MainMenu.listShortcutConflict(key: "f", modifiers: [.command, .shift]), "Rechercher dans les notes…")
        XCTAssertEqual(MainMenu.listShortcutConflict(key: "k", modifiers: [.command]), "Demande en langage naturel…")
        XCTAssertEqual(MainMenu.listShortcutConflict(key: "h", modifiers: [.command, .shift]), "Aide AlphaNote")
        XCTAssertEqual(MainMenu.listShortcutConflict(key: "q", modifiers: [.command]), "Quit AlphaNote")
        XCTAssertEqual(MainMenu.listShortcutConflict(key: "f", modifiers: [.command]), "Find…")
        XCTAssertNil(MainMenu.listShortcutConflict(key: "l", modifiers: [.command, .shift]), "le réglage par défaut ne doit rien masquer")
        XCTAssertNil(MainMenu.listShortcutConflict(key: "t", modifiers: [.command, .control]))
    }

    /// Dock masqué : l'icône de la barre des menus est forcée, et le réglage
    /// la montre allumée (il disait « éteinte » alors qu'elle était là).
    func testMenuBarIconRule() {
        XCTAssertTrue(AppDelegate.showsMenuBarIcon(showInDock: false, showInMenuBar: false))
        XCTAssertTrue(AppDelegate.showsMenuBarIcon(showInDock: false, showInMenuBar: true))
        XCTAssertTrue(AppDelegate.showsMenuBarIcon(showInDock: true, showInMenuBar: true))
        XCTAssertFalse(AppDelegate.showsMenuBarIcon(showInDock: true, showInMenuBar: false))
    }

    // MARK: Aide (mac-shell-13, mac-shell-14)

    private func rows(_ markdown: String) -> [String] {
        HelpMarkdownView.rows(from: markdown).map { row in
            switch row.kind {
            case .h1: return "h1 " + row.text
            case .h2: return "h2 " + row.text
            case .h3: return "h3 " + row.text
            case .bullet: return "• " + row.text
            case let .numbered(number): return number + " " + row.text
            case .body: return "p " + row.text
            case .code: return "code " + row.text
            case .empty: return ""
            }
        }
    }

    /// Le guide est coupé à 80 colonnes : une ligne qui continue la
    /// précédente rejoint son paragraphe ; « ### » est un titre.
    func testHelpGuideJoinsWrappedLinesAndKnowsLevelThreeHeadings() {
        XCTAssertEqual(rows("- a\n  b\n### T"), ["• a b", "h3 T"])
        XCTAssertEqual(rows("Principes :\n- **Éphémère** : écrire et jeter. Les notes vides\n  disparaissent seules.\n\nSuite du texte\nqui continue."),
                       ["p Principes :", "• **Éphémère** : écrire et jeter. Les notes vides disparaissent seules.", "", "p Suite du texte qui continue."])
        XCTAssertEqual(rows("3. Écrivez. Tapez\n   le mode.\n## Titre\nTexte"), ["3. Écrivez. Tapez le mode.", "h2 Titre", "p Texte"])
        XCTAssertEqual(rows("Une ligne :\n\n```\nrappel 2026-12-24 18:00 : notification\n```\n- puce"),
                       ["p Une ligne :", "", "code rappel 2026-12-24 18:00 : notification", "• puce"])
        // Deux espaces en fin de ligne : retour à la ligne voulu (Markdown).
        XCTAssertEqual(rows("Version : 20 décembre  \nPlateforme : macOS"), ["p Version : 20 décembre", "p Plateforme : macOS"])
    }

    /// Comme le menu l'affiche : ⌃⌥⇧⌘ puis la touche.
    private func symbols(_ item: NSMenuItem) -> String {
        let mask = item.keyEquivalentModifierMask
        var text = ""
        if mask.contains(.control) { text += "⌃" }
        if mask.contains(.option) { text += "⌥" }
        if mask.contains(.shift) { text += "⇧" }
        if mask.contains(.command) { text += "⌘" }
        let names: [String: String] = ["\u{8}": "⌫", String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!)): "←",
                                       String(Character(UnicodeScalar(NSRightArrowFunctionKey)!)): "→",
                                       String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)): "↑",
                                       String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)): "↓"]
        return text + (names[item.keyEquivalent] ?? item.keyEquivalent.uppercased())
    }

    /// L'aide « Raccourcis » suit le menu Notes : chaque raccourci, et les
    /// modes jusqu'au dernier (⌥⌘6 Coffre manquait, ⌥⌘R aussi).
    func testHelpShortcutsListEveryNotesMenuShortcut() throws {
        let help = HelpSection.shortcuts.markdown
        let notes = try submenu("Notes", in: MainMenu.make(target: nil, defaults: defaults))
        for item in notes.items where !item.isSeparatorItem && item.submenu == nil {
            XCTAssertTrue(help.contains(symbols(item)), "« \(item.title) » (\(symbols(item))) absent de l'aide")
        }
        let modes = try submenu("Mode", in: notes)
        let byDigit = modes.items.sorted { $0.keyEquivalent < $1.keyEquivalent }
        let first = symbols(try XCTUnwrap(byDigit.first)), last = symbols(try XCTUnwrap(byDigit.last))
        XCTAssertTrue(help.contains(first), "premier mode \(first) absent de l'aide")
        XCTAssertTrue(help.contains(last), "dernier mode \(last) absent de l'aide")
        for mode in NoteMode.allCases { XCTAssertTrue(help.contains(mode.title), "mode \(mode.title) absent de l'aide") }
        XCTAssertTrue(help.contains("⌘F"))
        XCTAssertTrue(HelpSection.settings.markdown.contains("## Coffre"), "volet Coffre absent de l'aide Réglages")
    }

    // MARK: Base introuvable au lancement (notes-core-7, notes-core-9)

    /// La base qui ne s'ouvre pas est dite au lancement, avec de quoi réagir ;
    /// sans problème, pas d'alerte.
    func testDatabaseLaunchAlertOffersWhatEachProblemNeeds() throws {
        XCTAssertNil(DatabaseLaunchAlert(nil))

        let file = URL(fileURLWithPath: "/tmp/AlphaNote/alphanote.sqlite")
        let temporary = try XCTUnwrap(DatabaseLaunchAlert(.temporary(file: file)))
        XCTAssertEqual(temporary.buttons.map(\.choice), [.quit, .retry, .reveal, .continueAnyway], "Retour doit quitter, pas continuer sans enregistrer")
        XCTAssertTrue(temporary.message.contains(file.path))
        XCTAssertTrue(temporary.message.contains("ne sera conservé"))

        let folder = URL(fileURLWithPath: "/Volumes/NAS/AlphaNote", isDirectory: true)
        let fallback = try XCTUnwrap(DatabaseLaunchAlert(.usingDefaultFolder(configured: folder)))
        XCTAssertEqual(fallback.buttons.map(\.choice), [.retry, .continueAnyway, .forgetChosenFolder, .quit],
                       "un dossier qui ne reviendra pas doit pouvoir être oublié")
        XCTAssertTrue(fallback.message.contains(folder.path))
    }

    // MARK: Cacher la fenêtre (mac-shell-4)

    private final class ShownWindow: NSWindow {
        override var isVisible: Bool { true }
    }

    private final class ShownPassiveWindow: NSWindow {
        override var isVisible: Bool { true }
        override var canBecomeKey: Bool { false }
    }

    /// Notes cachées : AlphaNote rend la main à l'app d'avant, sauf si une
    /// autre de ses fenêtres reste à l'écran (Réglages, Aide, Mises à jour).
    /// L'icône de la barre des menus (fenêtre qui ne prend pas le clavier) ne compte pas.
    func testHidingTheNotesGivesTheKeyboardBackUnlessAnotherWindowIsShown() {
        let rect = NSRect(x: 0, y: 0, width: 100, height: 100)
        let notes = ShownWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: true)
        let settings = ShownWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: true)
        let closedHelp = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: true)
        let statusIcon = ShownPassiveWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: true)
        [notes, settings, closedHelp, statusIcon].forEach { $0.isReleasedWhenClosed = false }

        XCTAssertFalse(NoteWindowController.keepsAppActive([notes, closedHelp, statusIcon], besides: notes))
        XCTAssertTrue(NoteWindowController.keepsAppActive([notes, settings, statusIcon], besides: notes))
    }

    // MARK: Réglages

    func testSettingsPanes() {
        XCTAssertEqual(SettingsPane.allCases.map(\.title),
                       ["Général", "Apparence", "Synchronisation", "IA", "Coffre", "Mises à jour", "Avancé"])
        for pane in SettingsPane.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: pane.symbol, accessibilityDescription: nil), "symbole de \(pane.title)")
        }
    }

    func testSettingsWindowOpensOnTheLastPane() {
        XCTAssertEqual(SettingsWindowController.storedPane(defaults), .general)
        // Onglet mémorisé par l'ancienne fenêtre SwiftUI : un rang.
        defaults.set(3, forKey: SettingsWindowController.legacySelectedIndexKey)
        XCTAssertEqual(SettingsWindowController.storedPane(defaults), .ai)
        defaults.set(99, forKey: SettingsWindowController.legacySelectedIndexKey)
        XCTAssertEqual(SettingsWindowController.storedPane(defaults), .general)
        defaults.set("advanced", forKey: SettingsWindowController.selectedPaneKey)
        XCTAssertEqual(SettingsWindowController.storedPane(defaults), .advanced)
        defaults.set("inconnu", forKey: SettingsWindowController.selectedPaneKey)
        XCTAssertEqual(SettingsWindowController.storedPane(defaults), .general)
    }

    /// La fenêtre n'est jamais rouverte par le système, et les onglets qui
    /// lisent le trousseau (Synchronisation, IA, Coffre) ne sont construits
    /// qu'à leur premier affichage.
    func testSettingsWindowBuildsKeychainPanesOnlyWhenShown() throws {
        let keychainPanes: Set<SettingsPane> = [.sync, .ai, .vault]
        let controller = SettingsWindowController(defaults: defaults)
        let window = try XCTUnwrap(controller.window)
        XCTAssertFalse(window.isRestorable)
        XCTAssertFalse(window.styleMask.contains(.resizable))
        XCTAssertEqual(window.title, "Général")
        XCTAssertEqual(controller.tabs.tabViewItems.map(\.label), SettingsPane.allCases.map(\.title))

        _ = controller.tabs.view
        XCTAssertEqual(controller.tabs.selectedPane, .general)
        XCTAssertEqual(controller.tabs.loadedPanes, [.general])

        controller.tabs.select(.appearance)
        XCTAssertEqual(controller.tabs.selectedPane, .appearance)
        XCTAssertEqual(window.title, "Apparence")
        XCTAssertEqual(defaults.string(forKey: SettingsWindowController.selectedPaneKey), "appearance")
        XCTAssertEqual(Set(controller.tabs.loadedPanes), [.general, .appearance])
        XCTAssertTrue(keychainPanes.isDisjoint(with: controller.tabs.loadedPanes))
    }

    /// Rouverte sur le dernier onglet consulté, sans construire les autres
    /// onglets à trousseau au passage.
    func testSettingsWindowReopensOnTheStoredPane() throws {
        defaults.set("advanced", forKey: SettingsWindowController.selectedPaneKey)
        let controller = SettingsWindowController(defaults: defaults)
        _ = controller.tabs.view
        XCTAssertEqual(controller.tabs.selectedPane, .advanced)
        XCTAssertEqual(controller.window?.title, "Avancé")
        XCTAssertTrue(controller.tabs.loadedPanes.contains(.advanced))
        XCTAssertTrue(Set<SettingsPane>([.sync, .ai, .vault]).isDisjoint(with: controller.tabs.loadedPanes))
        XCTAssertEqual(defaults.string(forKey: SettingsWindowController.selectedPaneKey), "advanced")
    }

    /// ⌘W ferme les fenêtres secondaires sur toute disposition de clavier.
    func testCloseShortcutOnAnyKeyboardLayout() {
        XCTAssertTrue(AuxiliaryWindow.isCloseShortcut(modifiers: .command, characters: "w", commandCharacters: "w"))
        XCTAssertTrue(AuxiliaryWindow.isCloseShortcut(modifiers: [.command, .capsLock], characters: "W", commandCharacters: "w"))
        // Clavier russe : la touche donne « ц », ⌘ rend la lettre latine.
        XCTAssertTrue(AuxiliaryWindow.isCloseShortcut(modifiers: .command, characters: "ц", commandCharacters: "w"))
        XCTAssertFalse(AuxiliaryWindow.isCloseShortcut(modifiers: [.command, .shift], characters: "w", commandCharacters: "w"))
        XCTAssertFalse(AuxiliaryWindow.isCloseShortcut(modifiers: [.command, .option], characters: "w", commandCharacters: "w"))
        XCTAssertFalse(AuxiliaryWindow.isCloseShortcut(modifiers: [], characters: "w", commandCharacters: "w"))
        XCTAssertFalse(AuxiliaryWindow.isCloseShortcut(modifiers: .command, characters: "q", commandCharacters: "q"))
        XCTAssertFalse(AuxiliaryWindow.isCloseShortcut(modifiers: .command, characters: nil, commandCharacters: nil))
    }

    // MARK: Fenêtre de notes

    /// Les commandes du menu « Notes » n'agissent que sur la note à l'écran :
    /// fenêtre cachée ou Réglages devant, ⌥⌘⌫ ne supprime plus rien. Seule
    /// « Nouvelle note » reste disponible (elle affiche la fenêtre).
    func testNoteCommandsNeedTheNoteWindowInFront() throws {
        let menu = MainMenu.make(target: nil, defaults: defaults)
        let notes = try submenu("Notes", in: menu)
        var commands: [(String, MainMenu.NoteCommand)] = []
        func collect(_ menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu { collect(submenu) }
                if let command = item.representedObject as? MainMenu.NoteCommand { commands.append((item.title, command)) }
            }
        }
        collect(notes)
        XCTAssertEqual(commands.count, 17 + NoteMode.allCases.count)
        XCTAssertEqual(commands.filter { $0.1.showsNoteWindow }.map(\.0), ["Nouvelle note"])
        for (title, command) in commands {
            XCTAssertTrue(MainMenu.isAvailable(command, noteWindowInFront: true), title)
            XCTAssertEqual(MainMenu.isAvailable(command, noteWindowInFront: false), title == "Nouvelle note", title)
        }
    }

    /// Raccourci global : pendant le fondu de masquage, un second appui
    /// ramène la fenêtre (il était ignoré, et la fenêtre finissait cachée).
    func testHotkeyDuringTheHideFadeBringsTheWindowBack() {
        XCTAssertEqual(NoteWindowController.toggleAction(isVisible: true, isHiding: false, isKey: true), .hide)
        XCTAssertEqual(NoteWindowController.toggleAction(isVisible: true, isHiding: false, isKey: false), .bringToFront)
        XCTAssertEqual(NoteWindowController.toggleAction(isVisible: false, isHiding: false, isKey: false), .show)
        XCTAssertEqual(NoteWindowController.toggleAction(isVisible: true, isHiding: true, isKey: true), .show)
        XCTAssertEqual(NoteWindowController.toggleAction(isVisible: true, isHiding: true, isKey: false), .show)
    }

    // MARK: Raccourci global refusé (mac-shell-8)

    /// Une combinaison déjà prise (ici par un autre gestionnaire du même
    /// processus, comme une autre app) est refusée, et le raccourci en place
    /// reste actif. Combinaisons improbables (⌃⌥⇧⌘F18 / F19), libérées à la fin.
    func testRefusedHotkeyKeepsThePreviousOne() throws {
        let all: NSEvent.ModifierFlags = [.control, .option, .shift, .command]
        let holder = HotkeyManager()
        let mine = HotkeyManager()
        defer { holder.unregister(); mine.unregister() }
        guard holder.register(keyCode: 80, modifiers: all) else { throw XCTSkip("raccourcis globaux indisponibles ici") }
        XCTAssertTrue(mine.register(keyCode: 79, modifiers: all))

        XCTAssertFalse(mine.register(keyCode: 80, modifiers: all), "combinaison déjà prise acceptée")
        XCTAssertEqual(mine.currentKeyCode, 79, "le raccourci précédent a été perdu")
        XCTAssertEqual(mine.currentModifiers, all)

        // Ré-enregistrer la combinaison en place n'est pas un refus.
        XCTAssertTrue(mine.register(keyCode: 79, modifiers: all))
        XCTAssertEqual(mine.currentKeyCode, 79)
    }

    // MARK: Touches acceptées seules (mac-shell-9)

    /// Seules les touches de fonction F1–F20 valent un raccourci sans
    /// modificateur : ⌦, Début, Fin, Page ↑/↓ ou Aide seules seraient prises
    /// à toutes les apps.
    func testOnlyFunctionKeysAreRecordedWithoutModifier() {
        let functionKeys: [UInt32] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
        for code in functionKeys {
            XCTAssertTrue(HotkeySettings.isRecordable(keyCode: code, modifiers: []), "F-key \(code)")
            XCTAssertTrue(HotkeySettings.keyName(for: code).hasPrefix("F"), "nom de \(code) : \(HotkeySettings.keyName(for: code))")
        }
        // ⌦ 117, Début 115, Fin 119, Page ↑ 116, Page ↓ 121, Aide 114, Menu 110, Eisu/Kana 102/104.
        for code: UInt32 in [117, 115, 119, 116, 121, 114, 110, 102, 104, 51, 49, 0, 12] {
            XCTAssertFalse(HotkeySettings.isRecordable(keyCode: code, modifiers: []), "touche \(code) acceptée seule")
            XCTAssertTrue(HotkeySettings.isRecordable(keyCode: code, modifiers: .option), "touche \(code) avec ⌥")
        }
        XCTAssertFalse(HotkeySettings.isRecordable(keyCode: 117, modifiers: .capsLock))
    }

    // MARK: Swipe entre les notes (mac-list-ui-6, mac-list-ui-A3)

    private func swipe(_ events: [(NSEvent.Phase, NSEvent.Phase, CGFloat)], precise: Bool = true) -> [SwipeGestureTracker.Direction] {
        var tracker = SwipeGestureTracker()
        return events.compactMap { tracker.handle(phase: $0.0, momentumPhase: $0.1, precise: precise, dx: $0.2, dy: 0) }
    }

    /// Un coup rapide : le geste, puis l'inertie qui suit (doigts levés). Une
    /// seule note change ; l'inertie relançait un second changement (au bout
    /// de la liste : note créée puis aussitôt supprimée).
    func testFastFlickChangesOneNote() {
        let flick: [(NSEvent.Phase, NSEvent.Phase, CGFloat)] = [
            (.began, [], -5), (.changed, [], -60), (.changed, [], -60), (.ended, [], 0),
            ([], .began, -50), ([], .changed, -45), ([], .changed, -40), ([], .changed, -30), ([], .ended, 0)
        ]
        XCTAssertEqual(swipe(flick), [.left])
        // Deux gestes : deux notes.
        XCTAssertEqual(swipe(flick + flick.map { ($0.0, $0.1, -$0.2) }), [.left, .right])
    }

    /// Molette de souris (Maj + molette, molette inclinable) : pas de phase,
    /// jamais de fin. Les crans ne s'additionnent pas en un changement de note.
    func testMouseWheelNeverChangesNote() {
        let ticks = Array(repeating: (NSEvent.Phase(), NSEvent.Phase(), CGFloat(-20)), count: 30)
        XCTAssertEqual(swipe(ticks, precise: false), [])
    }

    // MARK: Zone d'édition (w1-v2)

    /// Une note sécurisée dont la première ligne est « timer » : coffre fermé,
    /// c'est l'écran du coffre, jamais le minuteur (comme sur iOS et Android).
    func testSealedTimerNoteShowsTheVaultLockWhileLocked() {
        let sealed = Note(content: "timer\nANVAULT1.AAAAAAAAAAAAAAAAAAAAAA.600000.AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
        XCTAssertEqual(sealed.keyword, "timer")
        XCTAssertTrue(sealed.isVault, "l'enveloppe de test doit être reconnue")
        XCTAssertEqual(NoteListView.editorKind(for: sealed, vaultUnlocked: false, unopenable: false), .vaultLock)
        XCTAssertEqual(NoteListView.editorKind(for: sealed, vaultUnlocked: true, unopenable: true), .vaultLock)
        XCTAssertEqual(NoteListView.editorKind(for: sealed, vaultUnlocked: true, unopenable: false), .timer)
        XCTAssertEqual(NoteListView.editorKind(for: Note(content: "timer\ncountdown 5:00"), vaultUnlocked: false, unopenable: false), .timer)
        XCTAssertEqual(NoteListView.editorKind(for: Note(content: "vault: Banque"), vaultUnlocked: false, unopenable: false), .vaultLock)
        XCTAssertEqual(NoteListView.editorKind(for: Note(content: "courses"), vaultUnlocked: false, unopenable: false), .editor)
    }

    // MARK: Échap (mac-shell-5)

    /// Échap qui n'est pris par rien d'autre (minuteur, coffre fermé, titre)
    /// arrive à la fenêtre de notes : elle le transmet à la vue des notes.
    func testEscapeOutsideTheEditorReachesTheNoteView() {
        let window = NoteWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                                styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        expectation(forNotification: .alphaNoteEscape, object: nil)
        window.cancelOperation(nil)
        waitForExpectations(timeout: 1)
    }

    // MARK: Enregistreur de raccourci

    private func keyEvent(_ keyCode: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
    }

    /// Recevoir le focus (ce que fait la fenêtre des Réglages en s'ouvrant) ne
    /// lance pas l'enregistrement : ⌘W tapé ensuite ne devient pas le raccourci global.
    func testHotkeyRecorderRecordsOnlyAfterAnExplicitGesture() throws {
        let control = HotkeyRecorderView.RecorderControl()
        var recorded: [(UInt32, NSEvent.ModifierFlags)] = []
        control.onRecord = { recorded.append(($0, $1)) }

        XCTAssertTrue(control.becomeFirstResponder())
        XCTAssertFalse(control.isRecording)
        XCTAssertFalse(control.performKeyEquivalent(with: try keyEvent(13, "w", .command)))
        XCTAssertTrue(recorded.isEmpty)

        // Espace (ou Retour) au clavier, comme un clic : l'enregistrement commence.
        control.keyDown(with: try keyEvent(49, " ", []))
        XCTAssertTrue(control.isRecording)
        XCTAssertTrue(control.performKeyEquivalent(with: try keyEvent(12, "a", .option)))
        XCTAssertFalse(control.isRecording)
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.0, 12)
        XCTAssertEqual(recorded.first?.1, .option)

        // Échap annule sans rien enregistrer.
        control.keyDown(with: try keyEvent(36, "\r", []))
        XCTAssertTrue(control.isRecording)
        control.keyDown(with: try keyEvent(53, "\u{1b}", []))
        XCTAssertFalse(control.isRecording)
        XCTAssertEqual(recorded.count, 1)

        // Entrée du pavé numérique lance aussi l'enregistrement ; retiré de sa
        // fenêtre (changement d'onglet), le champ n'enregistre plus.
        control.keyDown(with: try keyEvent(76, "\u{3}", []))
        XCTAssertTrue(control.isRecording)
        control.viewDidMoveToWindow()
        XCTAssertFalse(control.isRecording)

        // VoiceOver : un bouton dont « appuyer » lance l'enregistrement.
        XCTAssertEqual(control.accessibilityRole(), .button)
        XCTAssertTrue(control.accessibilityPerformPress())
        XCTAssertTrue(control.isRecording)
    }

    func testDisabledHotkeyRecorderTakesNoFocusAndNoShortcut() throws {
        let control = HotkeyRecorderView.RecorderControl()
        var recorded = 0
        control.onRecord = { _, _ in recorded += 1 }
        control.keyDown(with: try keyEvent(49, " ", []))
        XCTAssertTrue(control.isRecording)

        control.isEnabled = false
        XCTAssertFalse(control.isRecording)
        XCTAssertFalse(control.acceptsFirstResponder)
        XCTAssertFalse(control.becomeFirstResponder())
        XCTAssertFalse(control.performKeyEquivalent(with: try keyEvent(13, "w", .command)))
        XCTAssertEqual(recorded, 0)
    }
}
