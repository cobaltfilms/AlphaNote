import SwiftUI
import AppKit
import Combine

/// Point d'entrée : une app AppKit dont les vues sont en SwiftUI.
///
/// Il n'y a pas de scène SwiftUI (`App`) : l'app crée elle-même chacune de ses
/// fenêtres, quand il le faut. Avec une scène `Settings` pour seule scène,
/// SwiftUI ouvrait la fenêtre des Réglages à chaque lancement.
@main
@MainActor
enum AlphaNoteMain {
    /// `NSApplication.delegate` est une référence faible : on garde le délégué.
    private static var delegate: AppDelegate?

    static func main() {
        // Lancé par un agent : le serveur des réunions, sans l'app.
        if CommandLine.arguments.dropFirst().contains(MeetingMCPServer.argument) {
            MeetingMCPServer.run()
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        Self.delegate = delegate
        app.delegate = delegate
        app.run()
    }
}

extension NoteMode {
    var title: String {
        switch self {
        case .plain: return "Texte"
        case .math: return "Math"
        case .list: return "Liste"
        case .code: return "Code"
        case .timer: return "Minuteur"
        case .vault: return "Coffre"
        }
    }

    var symbol: String {
        switch self {
        case .plain: return "text.alignleft"
        case .math: return "function"
        case .list: return "checklist"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .timer: return "timer"
        case .vault: return "lock.fill"
        }
    }

    /// Chiffre du raccourci ⌘⌥ du menu Notes › Mode.
    var shortcutCharacter: String {
        switch self {
        case .plain: return "1"
        case .math: return "2"
        case .list: return "3"
        case .code: return "4"
        case .timer: return "5"
        case .vault: return "6"
        }
    }
}

// MARK: - Quitter pendant une note vocale

/// Quitter l'app (⌘Q, menu, mise à jour qui la relance) pendant une note
/// vocale : l'enregistrement est terminé, transcrit et ajouté à sa note avant
/// que l'app ne quitte. Elle quitte quand même au bout de `timeout`, pour ne
/// jamais rester bloquée.
@MainActor
enum QuitDuringVoiceNote {
    /// Termine la note vocale en cours (ou attend la fin déjà lancée) ; posé
    /// par la fenêtre tant qu'une note vocale s'enregistre ou se termine.
    static var finish: (() async -> Void)?
    /// L'enregistrement (sa session) qui a posé `finish`.
    private static var owner: UUID?

    /// Pose la garde pour cet enregistrement, une fois qu'il a démarré.
    static func arm(for session: UUID, _ finish: @escaping () async -> Void) {
        owner = session
        self.finish = finish
    }

    /// Retire la garde, si c'est celle de cet enregistrement : la fin d'un
    /// enregistrement précédent ou l'échec d'un départ ne retire pas celle
    /// d'un autre qui s'enregistre ou se termine encore.
    static func disarm(_ session: UUID?) {
        guard let session, session == owner else { return }
        owner = nil
        finish = nil
    }

    /// Réponse à `applicationShouldTerminate`. Avec une note vocale :
    /// `.terminateLater`, puis `reply(true)` une seule fois, quand elle est
    /// ajoutée ou au plus tard après `timeout`.
    static func terminateReply(timeout: TimeInterval = 5, reply: @escaping @MainActor (Bool) -> Void) -> NSApplication.TerminateReply {
        guard let finish else { return .terminateNow }
        let answer = Answer(reply)
        Task { @MainActor in
            await finish()
            answer.send()
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            answer.send()
        }
        return .terminateLater
    }

    /// Une seule réponse, au premier des deux : note vocale ajoutée, ou délai.
    @MainActor
    private final class Answer {
        private var reply: (@MainActor (Bool) -> Void)?
        init(_ reply: @escaping @MainActor (Bool) -> Void) { self.reply = reply }
        func send() {
            reply?(true)
            reply = nil
        }
    }
}

// MARK: - Base introuvable au lancement

/// Ce que dit l'alerte du lancement quand la base ne s'ouvre pas, et ce
/// qu'elle propose. La base de secours et le dossier par défaut ne sont
/// jamais utilisés en silence.
struct DatabaseLaunchAlert: Equatable {
    enum Choice: Equatable { case retry, reveal, continueAnyway, forgetChosenFolder, quit }

    let title: String
    let message: String
    /// Dans l'ordre des boutons : le premier est celui de Retour.
    let buttons: [Button]

    struct Button: Equatable {
        let title: String
        let choice: Choice
    }

    init?(_ problem: DatabaseManager.SetupProblem?) {
        switch problem {
        case nil:
            return nil
        case let .usingDefaultFolder(configured):
            title = "Le dossier de la base est inaccessible"
            message = "« \(configured.path) » ne s'ouvre pas : disque ou partage pas encore monté ?\n\nPour cette session, AlphaNote peut utiliser la base du dossier par défaut : les notes écrites maintenant y iront. Le réglage est gardé : le dossier choisi resservira au prochain lancement.\n\nCe dossier ne reviendra pas ? « Toujours utiliser le dossier par défaut » l'oublie."
            buttons = [Button(title: "Réessayer", choice: .retry),
                       Button(title: "Utiliser le dossier par défaut", choice: .continueAnyway),
                       Button(title: "Toujours utiliser le dossier par défaut", choice: .forgetChosenFolder),
                       Button(title: "Quitter", choice: .quit)]
        case let .temporary(file):
            title = "La base de notes ne s'ouvre pas"
            message = "AlphaNote n'arrive pas à ouvrir « \(file.path) ». Le fichier n'a pas été modifié.\n\nSi tu continues, AlphaNote démarre avec une base vide, en mémoire : rien de ce qui sera écrit pendant cette session ne sera conservé, et la synchronisation reste arrêtée."
            buttons = [Button(title: "Quitter", choice: .quit),
                       Button(title: "Réessayer", choice: .retry),
                       Button(title: "Afficher dans le Finder", choice: .reveal),
                       Button(title: "Continuer sans enregistrer", choice: .continueAnyway)]
        }
    }
}

// MARK: - AppDelegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    static let showInDockKey = "showInDock"
    static let showInMenuBarKey = "showInMenuBar"
    static let autoCleanupKey = "autoCleanup"
    static let themeKey = "theme"

    private var hotkeyManager = HotkeyManager()
    private var windowController: NoteWindowController?
    private var helpWindowController: NSWindowController?
    private var updateWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var appliedHotkey: (UInt32, UInt)?
    private var observers: [NSObjectProtocol] = []
    private var updateSheetObserver: AnyCancellable?
    private var meetingObserver: AnyCancellable?
    private var updateWindowCloseObserver: NSObjectProtocol?

    static let defaultAppcastURL = "https://raw.githubusercontent.com/cobaltfilms/AlphaNote/main/appcast.json"
    private static let legacyAppcastURL = "https://git.cobaltfilms.be/paul/AlphaNote/raw/branch/main/appcast.json"

    func applicationWillFinishLaunching(_ notification: Notification) {
        MainMenu.install(target: self)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [
            HotkeySettings.enabledKey: true,
            Self.showInDockKey: true,
            Self.showInMenuBarKey: true,
            Self.autoCleanupKey: true,
            NoteWindowController.alwaysOnTopKey: true,
            Self.themeKey: "system",
            "fontSize": 14.0,
            "listCheckTrigger": "/x",
            // Canal de mise à jour par défaut : l'appcast du dépôt public de releases
            // (Gitea exige une connexion, même pour un dépôt public).
            AISettingsKeys.updateAppcastURL: Self.defaultAppcastURL
        ])
        if UserDefaults.standard.string(forKey: AISettingsKeys.updateAppcastURL) == Self.legacyAppcastURL {
            UserDefaults.standard.removeObject(forKey: AISettingsKeys.updateAppcastURL)
        }

        PreferencesMigration.migrateLegacyDefaultsIfNeeded()
        DatabaseManager.shared.setup()
        // Avant toute lecture de notes, synchro ou fenêtre : la base qui ne
        // s'ouvre pas est dite tout de suite (Réessayer, Quitter…).
        reportDatabaseProblemAtLaunch()
        // Sur la base de secours en mémoire, la synchro et le Wi-Fi ne font
        // rien (DatabaseManager.isTemporary) ; pendant tout repli, rien n'est
        // retiré des rappels ni des minuteurs (isChosenDatabaseOpen).
        SyncEngine.shared.start()
        ReminderScheduler.shared.start()
        if UserDefaults.standard.bool(forKey: LANSyncServer.enabledKey) { LANSyncServer.shared.start() }
        applyTheme()
        applyActivationPolicy()
        applyColorTheme()

        windowController = NoteWindowController()
        windowController?.showWindow()

        hotkeyManager.onHotkey = { [weak self] in self?.windowController?.toggle() }
        applyHotkey()
        applyStatusItem()
        // La valeur reçue : `@Published` prévient avant de changer.
        meetingObserver = MeetingController.shared.$recordingNoteUUID.removeDuplicates()
            .sink { [weak self] uuid in MainActor.assumeIsolated { self?.showMeetingInMenuBar(uuid != nil) } }

        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .alphaNoteOpenHelpCenter, object: nil, queue: .main) { [weak self] _ in self?.openHelpCenter() },
            center.addObserver(forName: .alphaNoteCheckForUpdates, object: nil, queue: .main) { [weak self] _ in self?.checkForUpdates() },
            center.addObserver(forName: .alphaNoteHideWindow, object: nil, queue: .main) { [weak self] _ in self?.windowController?.hideWindow() },
            center.addObserver(forName: .alphaNoteOpenSettings, object: nil, queue: .main) { [weak self] _ in self?.openSettings() },
            center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.applySettings() },
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
                self?.windowDidBecomeKey(note.object as? NSWindow)
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
                guard note.object is AuxiliaryWindow else { return }
                // Après la fermeture : la fenêtre active a changé (ou il n'y en a plus).
                DispatchQueue.main.async { self?.refreshNoteWindowLevel() }
            },
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                // AlphaNote passe à l'arrière-plan : les notes flottent de
                // nouveau au-dessus des autres apps.
                self?.windowController?.promote()
            }
        ]

        Task { @MainActor in
            // La fenêtre « Mises à jour » suit l'état du gestionnaire : même
            // présentation au lancement (mise à jour trouvée), depuis le menu
            // et depuis les Réglages.
            self.updateSheetObserver = UpdateManager.shared.$showingSheet
                .removeDuplicates()
                .sink { [weak self] showing in
                    // Sans prendre le clavier : une mise à jour trouvée au
                    // lancement ne doit pas interrompre ce qu'on tape ailleurs.
                    if showing { self?.showUpdateWindow(activating: false) } else { self?.closeUpdateWindow() }
                }
            UpdateManager.shared.checkOnLaunch()
        }
    }

    /// Alerte modale tant que la base ne s'ouvre pas et qu'on n'a pas choisi
    /// de continuer. « Quitter » quitte ; le fichier n'est jamais touché.
    private func reportDatabaseProblemAtLaunch() {
        let database = DatabaseManager.shared
        while let content = DatabaseLaunchAlert(database.setupProblem) {
            let alert = NSAlert()
            alert.alertStyle = database.isTemporary ? .critical : .warning
            alert.messageText = content.title
            alert.informativeText = content.message
            content.buttons.forEach { alert.addButton(withTitle: $0.title) }
            NSApp.activate(ignoringOtherApps: true)
            let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            guard content.buttons.indices.contains(index) else { return }
            switch content.buttons[index].choice {
            case .retry:
                database.retrySetup()
            case .reveal:
                let file = database.databaseFileURL
                if FileManager.default.fileExists(atPath: file.path) {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                } else {
                    NSWorkspace.shared.open(file.deletingLastPathComponent())
                }
            case .continueAnyway:
                return
            case .forgetChosenFolder:
                database.forgetChosenFolder()
            case .quit:
                NSApp.terminate(nil)
                return
            }
        }
    }

    /// ⌘Q (ou une mise à jour qui relance l'app) pendant une note vocale : elle
    /// est terminée et ajoutée à sa note avant de quitter.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        QuitDuringVoiceNote.terminateReply { sender.reply(toApplicationShouldTerminate: $0) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NotificationCenter.default.post(name: .alphaNoteWindowWillHide, object: nil)
        // Une réunion en cours est déjà sur le disque : finie au prochain lancement.
        MainActor.assumeIsolated { MeetingController.shared.suspendForQuit() }
        hotkeyManager.unregister()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        windowController?.showWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    // MARK: Réglages appliqués à chaud

    private func applySettings() {
        // Toujours sur le fil principal (observateur de réglages en file `.main`).
        MainActor.assumeIsolated { MainMenu.refreshListShortcut(in: NSApp.mainMenu) }
        applyHotkey()
        applyStatusItem()
        applyActivationPolicy()
        applyTheme()
        applyColorTheme()
        windowController?.applyLevel()
        windowController?.applyMinimumWidth()
    }

    private var appliedColorTheme: ColorTheme?

    /// Thème de couleur : fond de la fenêtre (AppKit) et icône du Dock. Les
    /// vues SwiftUI se reconstruisent d'elles-mêmes (NoteListView).
    private func applyColorTheme() {
        let theme = ColorTheme.current
        guard theme != appliedColorTheme else { return }
        appliedColorTheme = theme
        windowController?.window?.backgroundColor = Palette.window
        NSApp.applicationIconImage = AppIconRenderer.image(accent: theme.night.accent)
    }

    private func applyHotkey() {
        guard HotkeySettings.isEnabled else {
            hotkeyManager.unregister()
            appliedHotkey = nil
            setHotkeyRefusal(nil)
            return
        }
        let keyCode = HotkeySettings.keyCode
        let modifiers = HotkeySettings.modifiers
        if let applied = appliedHotkey, applied.0 == keyCode, applied.1 == modifiers.rawValue { return }
        if hotkeyManager.register(keyCode: keyCode, modifiers: modifiers) {
            appliedHotkey = (keyCode, modifiers.rawValue)
            setHotkeyRefusal(nil)
            return
        }
        // Refusée (déjà prise ailleurs) : le raccourci en place reste actif,
        // et c'est lui que le réglage montre de nouveau ; la ligne rouge des
        // Réglages dit pourquoi.
        let refused = HotkeySettings.describe(keyCode: keyCode, modifiers: modifiers)
        if let applied = appliedHotkey {
            let kept = NSEvent.ModifierFlags(rawValue: applied.1)
            setHotkeyRefusal(HotkeyStatus.refusalMessage(refused: refused, kept: HotkeySettings.describe(keyCode: applied.0, modifiers: kept)))
            HotkeySettings.save(keyCode: applied.0, modifiers: kept)
        } else {
            setHotkeyRefusal(HotkeyStatus.refusalMessage(refused: refused, kept: nil))
        }
    }

    private func setHotkeyRefusal(_ message: String?) {
        if HotkeyStatus.shared.refusal != message { HotkeyStatus.shared.refusal = message }
    }

    /// Infobulle de l'icône : le raccourci seulement s'il fonctionne.
    private var statusToolTip: String {
        appliedHotkey == nil ? "AlphaNote" : "AlphaNote (\(HotkeySettings.displayString))"
    }

    private func applyActivationPolicy() {
        let showInDock = UserDefaults.standard.bool(forKey: Self.showInDockKey)
        let policy: NSApplication.ActivationPolicy = showInDock ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
        }
    }

    /// L'icône de la barre des menus est là si on la veut, et toujours sans
    /// Dock (jamais les deux absents). Le réglage affiche la même chose.
    static func showsMenuBarIcon(showInDock: Bool, showInMenuBar: Bool) -> Bool {
        showInMenuBar || !showInDock
    }

    /// Une réunion s'enregistre : l'icône le montre, même fenêtre cachée.
    private func showMeetingInMenuBar(_ isRecording: Bool) {
        guard let button = statusItem?.button else { return }
        let image = NSImage(systemSymbolName: isRecording ? "record.circle" : "note.text",
                            accessibilityDescription: isRecording ? "AlphaNote : réunion en cours d'enregistrement" : "AlphaNote")
        image?.isTemplate = true
        button.image = image
        button.contentTintColor = isRecording ? .systemRed : nil
    }

    private func applyStatusItem() {
        let showInMenuBar = Self.showsMenuBarIcon(showInDock: UserDefaults.standard.bool(forKey: Self.showInDockKey),
                                                  showInMenuBar: UserDefaults.standard.bool(forKey: Self.showInMenuBarKey))
        if showInMenuBar, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            if let button = item.button {
                let image = NSImage(systemSymbolName: "note.text", accessibilityDescription: "AlphaNote")
                image?.isTemplate = true
                button.image = image
                button.toolTip = statusToolTip
            }
            item.menu = makeStatusMenu()
            statusItem = item
        } else if !showInMenuBar, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        } else if let button = statusItem?.button {
            button.toolTip = statusToolTip
        }
        MainActor.assumeIsolated { showMeetingInMenuBar(MeetingController.shared.isRecording) }
    }

    private func applyTheme() {
        let wanted: NSAppearance.Name?
        switch UserDefaults.standard.string(forKey: Self.themeKey) ?? "system" {
        case "light": wanted = .aqua
        case "dark": wanted = .darkAqua
        default: wanted = nil
        }
        guard NSApp.appearance?.name != wanted else { return }
        NSApp.appearance = wanted.map { NSAppearance(named: $0) } ?? nil
    }

    /// La fenêtre de notes flotte au-dessus de tout — sauf quand une autre
    /// fenêtre d'AlphaNote (Réglages, Aide) passe devant.
    private func windowDidBecomeKey(_ window: NSWindow?) {
        guard let window, let noteWindow = windowController?.window else { return }
        if window === noteWindow {
            windowController?.promote()
        } else {
            windowController?.demote()
        }
    }

    /// Même règle quand aucune fenêtre ne vient de devenir active (une fenêtre
    /// secondaire s'est fermée) : les notes cèdent la place seulement si une
    /// autre fenêtre d'AlphaNote est active.
    private func refreshNoteWindowLevel() {
        guard let noteWindow = windowController?.window else { return }
        if NSApp.isActive, let key = NSApp.keyWindow, key !== noteWindow, key.isVisible {
            windowController?.demote()
        } else {
            windowController?.promote()
        }
    }

    // MARK: Menu de la barre des menus

    private func makeStatusMenu() -> NSMenu {
        Self.makeStatusMenu(target: self)
    }

    /// Les entrées du menu de la barre des menus ; `target` reçoit leurs actions.
    static func makeStatusMenu(target: AnyObject) -> NSMenu {
        let menu = NSMenu()

        let toggleItem = NSMenuItem(title: "Afficher / masquer AlphaNote", action: #selector(toggleFromMenu), keyEquivalent: "")
        toggleItem.target = target
        menu.addItem(toggleItem)

        let newNoteItem = NSMenuItem(title: "Nouvelle note", action: #selector(createNoteFromMenu), keyEquivalent: "n")
        newNoteItem.keyEquivalentModifierMask = [.command, .option]
        newNoteItem.target = target
        menu.addItem(newNoteItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Réglages…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = target
        menu.addItem(settingsItem)

        // Sans icône dans le Dock, le menu de l'app (où cette commande se trouve
        // aussi) n'est pas accessible : on cherche une mise à jour d'ici.
        let updateItem = NSMenuItem(title: "Rechercher des mises à jour…", action: #selector(checkForUpdates), keyEquivalent: "")
        updateItem.target = target
        menu.addItem(updateItem)

        let helpItem = NSMenuItem(title: "Aide AlphaNote", action: #selector(openHelpCenter), keyEquivalent: "h")
        helpItem.keyEquivalentModifierMask = [.command, .shift]
        helpItem.target = target
        menu.addItem(helpItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quitter AlphaNote", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = target
        menu.addItem(quitItem)

        return menu
    }

    @objc private func toggleFromMenu() {
        windowController?.toggle()
    }

    @objc private func createNoteFromMenu() {
        windowController?.showWindow()
        NotificationCenter.default.post(name: .alphaNoteCreateNote, object: nil)
    }

    /// Une commande du menu « Notes » : la vue des notes l'écoute.
    @objc func performNoteCommand(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? MainMenu.NoteCommand,
              MainMenu.isAvailable(command, noteWindowInFront: windowController?.isInFront == true) else { return }
        if command.showsNoteWindow { windowController?.showWindow() }
        NotificationCenter.default.post(name: command.name, object: command.object)
    }

    /// ⌘, · engrenage · menu de la barre des menus : un seul chemin.
    @objc func openSettings() {
        SettingsWindowController.shared.show()
    }

    /// Menu « Rechercher des mises à jour… » : le résultat s'affiche dans la
    /// fenêtre « Mises à jour ».
    @objc func checkForUpdates() {
        Task { @MainActor in
            UpdateManager.shared.check(userInitiated: true)
            showUpdateWindow(activating: true)
        }
    }

    /// La fenêtre « Mises à jour », seule présentation de l'état du
    /// gestionnaire (elle n'existait que comme feuille de l'onglet Mises à
    /// jour des Réglages : au lancement, une mise à jour trouvée ne s'affichait
    /// nulle part).
    @MainActor private func showUpdateWindow(activating: Bool) {
        let window = updateWindow ?? makeUpdateWindow()
        if activating {
            // Demandée (menu, bouton des Réglages) : elle passe devant et prend le clavier.
            // L'app a pu être cachée avec les notes (Échap) : la montrer d'abord.
            if NSApp.isHidden { NSApp.unhideWithoutActivation() }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else if !window.isVisible {
            // Annoncée par l'app : visible, sans prendre le clavier ni le premier
            // plan (même si les notes viennent d'être cachées avec l'app).
            if NSApp.isHidden { NSApp.unhideWithoutActivation() }
            window.orderFrontRegardless()
        }
    }

    @MainActor private func makeUpdateWindow() -> NSWindow {
        let window = AuxiliaryWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Mises à jour"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.closesOnEscape = true
        // Au niveau de la fenêtre de notes : affichée sans devenir active,
        // elle resterait sinon cachée derrière les notes flottantes.
        window.level = .floating
        window.contentView = NSHostingView(rootView: UpdateSheet(updater: .shared))
        window.center()
        updateWindow = window
        updateWindowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            // Fermée par son bouton rouge, ⌘W ou Échap : l'état suit.
            Task { @MainActor in UpdateManager.shared.showingSheet = false }
        }
        return window
    }

    @MainActor private func closeUpdateWindow() {
        guard let window = updateWindow else { return }
        updateWindow = nil
        if let observer = updateWindowCloseObserver {
            NotificationCenter.default.removeObserver(observer)
            updateWindowCloseObserver = nil
        }
        window.close()
    }

    @objc func openHelpCenter() {
        // L'app a pu être cachée avec les notes (Échap, raccourci) : la montrer
        // d'abord, sinon la fenêtre passerait devant dans une app cachée.
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        NSApp.activate(ignoringOtherApps: true)
        if let existing = helpWindowController?.window {
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let window = AuxiliaryWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Aide AlphaNote"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.center()
        window.contentView = NSHostingView(rootView: HelpCenterView())

        let controller = NSWindowController(window: window)
        helpWindowController = controller
        controller.showWindow(nil)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

extension AppDelegate: NSMenuItemValidation {
    /// Les commandes du menu « Notes » sont grisées (et leurs raccourcis sans
    /// effet) quand la fenêtre de notes n'est pas celle sur laquelle on travaille.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let command = menuItem.representedObject as? MainMenu.NoteCommand else { return true }
        return MainMenu.isAvailable(command, noteWindowInFront: windowController?.isInFront == true)
    }
}
