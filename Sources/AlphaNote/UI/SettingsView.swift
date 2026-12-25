import SwiftUI
import AppKit

/// Les onglets des Réglages, dans l'ordre de la barre d'outils. La fenêtre
/// elle-même est gérée par `SettingsWindowController`.
enum SettingsPane: String, CaseIterable {
    case general, appearance, sync, ai, vault, updates, advanced

    var title: String {
        switch self {
        case .general: return "Général"
        case .appearance: return "Apparence"
        case .sync: return "Synchronisation"
        case .ai: return "IA"
        case .vault: return "Coffre"
        case .updates: return "Mises à jour"
        case .advanced: return "Avancé"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gear"
        case .appearance: return "paintbrush"
        case .sync: return "arrow.triangle.2.circlepath.icloud"
        case .ai: return "sparkles"
        case .vault: return "lock"
        case .updates: return "arrow.down.circle"
        case .advanced: return "wrench.and.screwdriver"
        }
    }

    @MainActor @ViewBuilder var content: some View {
        switch self {
        case .general: GeneralSettingsView()
        case .appearance: AppearanceSettingsView()
        case .sync: SyncSettingsView()
        case .ai: AISettingsView()
        case .vault: Form { VaultSettingsSection() }.formStyle(.grouped)
        case .updates: UpdatesSettingsView()
        case .advanced: AdvancedSettingsView()
        }
    }
}

// MARK: - Général

struct GeneralSettingsView: View {
    @AppStorage(HotkeySettings.enabledKey) private var hotkeyEnabled = true
    @AppStorage(HotkeySettings.keyCodeKey) private var hotkeyKeyCode = Int(HotkeySettings.keyCode(forCharacter: "a") ?? 0)
    @AppStorage(HotkeySettings.modifiersKey) private var hotkeyModifiers = Int(HotkeySettings.defaultModifiers.rawValue)
    @AppStorage(NoteWindowController.alwaysOnTopKey) private var alwaysOnTop = true
    @AppStorage(AppDelegate.showInDockKey) private var showInDock = true
    @AppStorage(AppDelegate.showInMenuBarKey) private var showInMenuBar = true
    @AppStorage(AppDelegate.autoCleanupKey) private var autoCleanup = true
    @AppStorage(AlarmSound.storageKey) private var alarmSound = AlarmSound.minuterie.rawValue
    @AppStorage(ReminderNotificationText.showWordsKey) private var reminderWords = false
    @AppStorage(ImageText.settingKey) private var recognizeImageText = true
    @State private var preview = AlarmPlayer()
    @ObservedObject private var hotkeyStatus = HotkeyStatus.shared

    var body: some View {
        Form {
            Section {
                HelpToggle("Raccourci global", isOn: $hotkeyEnabled,
                           help: "Ouvre et ferme la fenêtre de notes depuis n'importe quelle app.")
                LabeledContent {
                    HStack(spacing: 10) {
                        HotkeyRecorderView(
                            keyCode: $hotkeyKeyCode,
                            modifiers: Binding(
                                get: { UInt(hotkeyModifiers) },
                                set: { hotkeyModifiers = Int($0) }
                            )
                        )
                        .frame(width: 150, height: 26)
                        .disabled(!hotkeyEnabled)
                        Button("Par défaut (⌥A)") {
                            hotkeyKeyCode = Int(HotkeySettings.defaultKeyCode)
                            hotkeyModifiers = Int(HotkeySettings.defaultModifiers.rawValue)
                        }
                        .controlSize(.small)
                        .disabled(!hotkeyEnabled)
                    }
                } label: {
                    FieldLabel("Combinaison", help: "Cliquez puis appuyez sur la combinaison voulue (au moins un modificateur).")
                }
                if hotkeyEnabled, let refusal = hotkeyStatus.refusal {
                    Label(refusal, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("Raccourci")
            } footer: {
                HelpNote("Échap ferme d'abord la demande ⌘K, puis cache la fenêtre.")
            }

            Section {
                HelpToggle("Toujours au premier plan", isOn: $alwaysOnTop,
                           help: "La fenêtre flotte au-dessus des autres apps.")
                HelpToggle("Afficher dans le Dock", isOn: $showInDock,
                           help: "Sinon, AlphaNote vit uniquement dans la barre des menus.")
                // Sans Dock, l'icône est forcée : l'interrupteur la montre allumée.
                HelpToggle("Afficher dans la barre des menus", isOn: Binding(
                    get: { AppDelegate.showsMenuBarIcon(showInDock: showInDock, showInMenuBar: showInMenuBar) },
                    set: { showInMenuBar = $0 }
                ),
                           help: "Icône dans la barre des menus. Reste visible si le Dock est masqué.")
                    .disabled(!showInDock)
                HelpToggle("Supprimer les notes vides à la fermeture", isOn: $autoCleanup,
                           help: "Quand la fenêtre se cache, les notes restées vides disparaissent.")
            } header: {
                Text("Fenêtre")
            }

            Section {
                LabeledContent {
                    HStack {
                        Picker("Sonnerie", selection: $alarmSound) {
                            ForEach(AlarmSound.allCases) { sound in
                                Text(sound.label).tag(sound.rawValue)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .onChange(of: alarmSound) { _, raw in
                            preview.play(AlarmSound(rawValue: raw) ?? .minuterie, loop: false)
                        }

                        Button {
                            preview.play(AlarmSound(rawValue: alarmSound) ?? .minuterie, loop: false)
                        } label: {
                            Image(systemName: "play.fill")
                        }
                        .help("Écouter")
                    }
                } label: {
                    FieldLabel("Sonnerie", help: "Jouée en boucle à la fin d'un minuteur ou à l'heure d'une alarme, jusqu'à ce qu'on l'arrête.")
                }
            } header: {
                Text("Minuteur")
            }

            Section {
                HelpToggle("Afficher le texte des rappels sur l'écran verrouillé", isOn: $reminderWords,
                           help: "Désactivé : la notification dit seulement « Rappel AlphaNote » et l'heure, partout (écran verrouillé, centre de notifications, appareil déverrouillé), sans tes mots ni le titre de la note.")
                    // Les rappels déjà programmés reprennent le réglage.
                    .onChange(of: reminderWords) { _, _ in ReminderScheduler.shared.rescheduleAll() }
            } header: {
                Text("Rappels")
            }

            Section {
                HelpToggle("Reconnaître le texte des images", isOn: $recognizeImageText, help: ImageText.settingHelp)
            } header: {
                Text("Images")
            }

            Section {
                VATRateField()
            } header: {
                Text("Calculs")
            }
        }
        .formStyle(.grouped)
        .onDisappear { preview.stop() }
    }
}

/// Taux de TVA que ⌘K écrit dans une nouvelle ligne (décision 12, revue du
/// 21 décembre 2026) : appliqué à la validation (Entrée ou sortie du champ),
/// jamais à chaque frappe ; un texte invalide revient au taux enregistré.
private struct VATRateField: View {
    @AppStorage(MathSettings.vatRateKey) private var rate = MathSettings.defaultVATRate
    @State private var text = ""
    @State private var rejected = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            LabeledContent {
                TextField("TVA de ⌘K (%)", text: $text, prompt: Text("21"))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .focused($focused)
                    .onSubmit(commit)
            } label: {
                FieldLabel("TVA de ⌘K (%)", help: MathSettings.help)
            }
            .onAppear { text = MathSettings.text(rate) }
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
            // Fenêtre fermée pendant la frappe : le texte est validé comme une sortie du champ.
            .onDisappear(perform: commit)
            if rejected {
                Text("Entre 0 et 100 % — le taux reste \(MathSettings.text(rate)) %.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private func commit() {
        let outcome = MathSettings.commit(text, current: rate)
        rejected = outcome.rejected
        rate = outcome.rate
        text = outcome.text
    }
}

// MARK: - Apparence

/// Pastille d'un thème de couleur : fond de nuit, accent et complémentaire, anneau si choisi.
private struct ColorThemeSwatch: View {
    let theme: ColorTheme
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Self.color(theme.night.window))
                // Deux moitiés : l'accent et sa complémentaire.
                Circle().fill(LinearGradient(stops: [
                    .init(color: Self.color(theme.night.accent), location: 0.5), .init(color: Self.color(theme.night.complement), location: 0.5),
                ], startPoint: .leading, endPoint: .trailing)).padding(4)
            }
            .frame(width: 22, height: 22)
            .overlay(Circle().stroke(isSelected ? Color.primary : Color.secondary.opacity(0.3), lineWidth: isSelected ? 2 : 1).padding(-2))
        }
        .buttonStyle(.plain)
        .help(theme.label)
        .accessibilityLabel(theme.label)
    }

    private static func color(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

struct AppearanceSettingsView: View {
    @AppStorage(AppDelegate.themeKey) private var theme = "system"
    @AppStorage(ColorTheme.storageKey) private var colorTheme = ColorTheme.or.rawValue
    @AppStorage("fontSize") private var fontSize: Double = 14
    @AppStorage("listCheckTrigger") private var listCheckTrigger = "/x"
    @AppStorage("listModeShortcutKey") private var listModeShortcutKey = "l"
    @AppStorage("listModeShortcutModifiers") private var listModeShortcutModifiers = "commandShift"

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Picker("Thème", selection: $theme) {
                        Text("Système").tag("system")
                        Text("Clair").tag("light")
                        Text("Sombre").tag("dark")
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                } label: {
                    FieldLabel("Thème", help: "Jour, nuit, ou selon le réglage du Mac.")
                }

                LabeledContent {
                    HStack(spacing: 8) {
                        ForEach(ColorTheme.allCases) { option in
                            ColorThemeSwatch(theme: option, isSelected: option.rawValue == colorTheme) {
                                colorTheme = option.rawValue
                            }
                        }
                        Text(ColorTheme(rawValue: colorTheme)?.label ?? ColorTheme.or.label)
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(width: 80, alignment: .leading)
                    }
                } label: {
                    FieldLabel("Couleurs", help: "Accent (contours, cases, curseur), couleur complémentaire (nouvelle note, épingles, liens, résultats) et teinte des fonds assortie. L'icône du Dock suit.")
                }

                LabeledContent {
                    HStack {
                        Slider(value: $fontSize, in: 10...24, step: 1).frame(width: 180)
                        Text("\(Int(fontSize)) pt")
                            .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    }
                } label: {
                    FieldLabel("Taille du texte", help: "Taille de base de l'éditeur.")
                }
            } header: {
                Text("Éditeur")
            }

            ShelfTintSettings()

            Section {
                HelpTextField("Déclencheur « coché »", text: $listCheckTrigger,
                              help: "Suffixe ajouté à une ligne cochée (par défaut /x). Cliquer la case le gère pour vous.")

                LabeledContent {
                    HStack {
                        Picker("Modificateurs", selection: $listModeShortcutModifiers) {
                            Text("⌘⇧").tag("commandShift")
                            Text("⌘⌥").tag("commandOption")
                            Text("⌘⌃").tag("commandControl")
                            Text("⌘").tag("command")
                        }
                        .labelsHidden()
                        .frame(width: 90)

                        // Vide pendant la saisie : le menu garde « l » (placeholder).
                        TextField("l", text: $listModeShortcutKey)
                            .labelsHidden()
                            .frame(width: 40)
                            .multilineTextAlignment(.center)
                            .onChange(of: listModeShortcutKey) { previous, typed in
                                let key = MainMenu.listShortcutKey(typed: typed, previous: previous)
                                if key != typed { listModeShortcutKey = key }
                            }
                    }
                } label: {
                    FieldLabel("Raccourci « Convertir en liste »", help: "Transforme la note active en liste cochable.")
                }
                if let taken = MainMenu.listShortcutConflict(key: listModeShortcutKey.isEmpty ? "l" : listModeShortcutKey,
                                                             modifiers: MainMenu.listShortcutModifiers(listModeShortcutModifiers)) {
                    Label("Ce raccourci est déjà celui de « \(taken) » : « Convertir en liste » n'y répondrait pas. Choisissez une autre touche ou d'autres modificateurs.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("Listes")
            } footer: {
                HelpNote("Les modes se changent aussi avec ⌥⌘1 à ⌥⌘6, ou en tapant math, list, code, timer ou vault en première ligne.")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Synchronisation

/// Synchro directe avec un téléphone sur le même réseau (chiffrée : protocole 2,
/// voir docs/SYNC-LAN.md).
struct LANSyncSettingsSection: View {
    @AppStorage(LANSyncServer.enabledKey) private var lanEnabled = false
    @State private var codeStatus = LANPairing.CodeStatus()
    @State private var devices: [LANPairedDevice] = []
    @State private var needsRepairing = false
    @State private var keychainRefused = false
    @State private var keychainUnavailable = false
    @State private var serverStatus = LANSyncServer.Status.stopped

    var body: some View {
        Section {
            HelpToggle("Synchroniser sur le réseau local", isOn: $lanEnabled,
                       help: "Annonce ce Mac sur le Wi-Fi. Un téléphone appairé synchronise directement, sans Nextcloud. Les échanges sont chiffrés.")
                .onChange(of: lanEnabled) {
                    if lanEnabled { LANSyncServer.shared.start() } else { LANSyncServer.shared.stop() }
                    refresh()
                }

            if lanEnabled {
                if let line = Self.serverStatusLine(serverStatus) {
                    Label(line.text, systemImage: line.isProblem ? "exclamationmark.triangle.fill" : "dot.radiowaves.left.and.right")
                        .font(.callout)
                        .foregroundStyle(line.isProblem ? Color.orange : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if needsRepairing {
                    Label("La synchro Wi-Fi est maintenant chiffrée. Les téléphones appairés avec une version précédente doivent être appairés de nouveau, avec AlphaNote à jour sur le téléphone.",
                          systemImage: "lock.shield")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }

                if keychainUnavailable {
                    HStack(alignment: .firstTextBaseline) {
                        Label("Le trousseau refuse l'accès aux clés d'appairage : les téléphones appairés ne peuvent pas se connecter. Autorisez AlphaNote à utiliser le trousseau.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Réessayer") { retryKeychain() }
                    }
                }

                // Le code disparaît à son expiration, sans attendre un autre événement.
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let shown = codeStatus.code != nil && (codeStatus.expiresAt.map { context.date < $0 } ?? false)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Button(shown ? "Nouveau code" : "Appairer un téléphone") {
                                LANSyncServer.shared.pairing.beginPairing()
                                keychainRefused = false
                                refresh()
                            }
                            Spacer()
                            if shown, let code = codeStatus.code {
                                Text(LANPairingCode.display(code))
                                    .font(.system(.title3, design: .monospaced).weight(.semibold))
                            }
                        }
                        if shown, let expiresAt = codeStatus.expiresAt {
                            Text(Self.codeHint(expiresAt: expiresAt, now: context.date, failedAttempts: codeStatus.failedAttempts))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if codeStatus.cancelledAfterTooManyAttempts {
                            Text("Code annulé après \(LANPairing.maxAttempts) essais faux sur un téléphone. Générez un nouveau code.")
                                .font(.callout)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if codeStatus.expiresAt != nil {
                            Text("Le code a expiré. Générez-en un nouveau.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if keychainRefused {
                    Label("Le trousseau a refusé d'enregistrer la clé du téléphone : rien n'est appairé, et le code ne vaut plus. Autorisez AlphaNote à utiliser le trousseau, puis appairez de nouveau.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ForEach(devices, id: \.deviceId) { device in
                    HStack {
                        Text(device.name)
                        Spacer()
                        Button("Retirer", role: .destructive) {
                            LANSyncServer.shared.unpair(deviceId: device.deviceId)
                            refresh()
                        }
                    }
                }
            }
        } header: {
            Text("Réseau local")
        } footer: {
            HelpNote("Les notes voyagent chiffrées et authentifiées entre le téléphone et ce Mac (AES-256-GCM ; la clé est créée à l'appairage et gardée dans le trousseau). Quelqu'un sur le même Wi-Fi voit qu'une synchro a lieu et son volume, pas son contenu. Les pièces jointes ne passent pas par le Wi-Fi.")
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: .alphaNoteLANPairingDidChange)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .alphaNoteLANServerStatusDidChange)) { _ in refresh() }
    }

    /// Relit l'état de l'appairage : un téléphone vient peut-être de s'appairer,
    /// de se tromper de code, ou le trousseau de refuser sa clé (le code, à
    /// usage unique, disparaît alors).
    private func refresh() {
        let server = LANSyncServer.shared
        let pairing = server.pairing
        devices = pairing.pairedDevices
        let status = pairing.codeStatus()
        if status.code == nil, !status.cancelledAfterTooManyAttempts, let previous = codeStatus.expiresAt, previous <= Date() {
            // Le code affiché a expiré : l'écran le dit (un code consommé par un appairage réussi, lui, disparaît).
            codeStatus = LANPairing.CodeStatus(expiresAt: previous)
        } else {
            codeStatus = status
        }
        needsRepairing = pairing.needsRepairingNotice
        keychainRefused = pairing.pairingRefusedByKeychain
        keychainUnavailable = pairing.keychainUnavailable
        serverStatus = server.status
    }

    /// Le trousseau est redemandé (action de l'utilisateur), hors du fil principal.
    private func retryKeychain() {
        let pairing = LANSyncServer.shared.pairing
        DispatchQueue.global(qos: .userInitiated).async {
            pairing.preloadKeys()
            LANSyncRouter.postPairingChange()
        }
    }

    static func codeHint(expiresAt: Date, now: Date, failedAttempts: Int) -> String {
        let seconds = max(0, Int(expiresAt.timeIntervalSince(now).rounded(.up)))
        var text = "Saisissez ce code dans AlphaNote sur le téléphone (Réglages › Mac sur le Wi-Fi). Il sert une seule fois et reste valable \(seconds / 60) min \(String(format: "%02d", seconds % 60)) s. Ne le communiquez à personne : il ouvre l'accès à vos notes."
        if failedAttempts > 0 {
            let remaining = max(0, LANPairing.maxAttempts - failedAttempts)
            text += " Code erroné saisi sur un téléphone : \(remaining) essai(s) restant(s)."
        }
        return text
    }

    /// Ce que dit la ligne d'état de l'écoute ; nil quand il n'y a rien à dire.
    static func serverStatusLine(_ status: LANSyncServer.Status) -> (text: String, isProblem: Bool)? {
        let privacy = "Si macOS a refusé l'accès, autorisez AlphaNote dans Réglages Système › Confidentialité et sécurité › Réseau local."
        switch status {
        case .stopped, .starting:
            return nil
        case .ready:
            return ("Ce Mac est annoncé sur le réseau local.", false)
        case let .waiting(reason):
            return ("Ce Mac n'est pas encore annoncé sur le réseau local (\(reason)) : nouvel essai dès que le réseau le permet. \(privacy)", true)
        case let .failed(reason):
            return ("Ce Mac n'a pas pu s'annoncer sur le réseau local (\(reason)) : nouvel essai dans 30 s. \(privacy)", true)
        }
    }
}

struct SyncSettingsView: View {
    @ObservedObject private var syncEngine = SyncEngine.shared

    @AppStorage(SyncEngine.syncEnabledKey) private var syncEnabled = false
    @AppStorage(SyncEngine.syncIntervalMinutesKey) private var syncIntervalMinutes = 5
    @AppStorage(SyncEngine.nextcloudServerURLKey) private var nextcloudServerURL = ""
    @AppStorage(SyncEngine.nextcloudUsernameKey) private var nextcloudUsername = ""

    @State private var appPassword = ""
    /// Compte affiché quand le mot de passe a été tapé ; nil : montré depuis le
    /// trousseau (pour `passwordLoadedFor`) ou déjà enregistré.
    @State private var passwordTypedFor: NextcloudPasswordField.Account?
    @State private var passwordLoadedFor: NextcloudPasswordField.Account?
    @State private var feedbackMessage: String?
    @State private var feedbackIsError = false
    @State private var isTestingConnection = false
    @State private var nextcloudNotesFolder = "Notes"
    @State private var isImportingNextcloudNotes = false
    @State private var isImportingAppleNotes = false

    var body: some View {
        Form {
            LANSyncSettingsSection()

            Section {
                HelpToggle("Synchroniser via Nextcloud", isOn: $syncEnabled,
                           help: "WebDAV : un fichier JSON par note dans AlphaNote/notes.")
                    .onChange(of: syncEnabled) {
                        SyncEngine.shared.configureTimer()
                        if syncEnabled {
                            // Le mot de passe tapé d'abord : la synchro le lit dans le trousseau.
                            saveTypedPassword()
                            SyncEngine.shared.runManualSync()
                        }
                    }

                HelpTextField("Serveur", text: $nextcloudServerURL, prompt: "https://cloud.exemple.be",
                              help: "Adresse de votre instance Nextcloud.")
                    .onSubmit(reloadPasswordForAccount)
                if NextcloudWebDAVClient.refusesCleartext(nextcloudServerURL) {
                    Label(NextcloudClientError.insecureServerURL.errorDescription ?? "", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HelpTextField("Utilisateur", text: $nextcloudUsername, help: "Identifiant Nextcloud.")
                    .onSubmit(reloadPasswordForAccount)

                LabeledContent {
                    SecureField("Mot de passe d'application", text: Binding(
                        get: { appPassword },
                        set: { appPassword = $0; passwordTypedFor = currentAccount }
                    ))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .onSubmit { savePassword(announce: true) }
                } label: {
                    FieldLabel("Mot de passe d'application", help: "Créé dans Nextcloud › Sécurité. Stocké dans le trousseau macOS.")
                }

                LabeledContent {
                    Stepper("\(syncIntervalMinutes) min", value: $syncIntervalMinutes, in: 1...60)
                        .onChange(of: syncIntervalMinutes) { SyncEngine.shared.configureTimer() }
                } label: {
                    FieldLabel("Intervalle", help: "Fréquence de la synchronisation automatique. Une modification locale déclenche aussi une sync après 30 s.")
                }

                HStack {
                    Button(isTestingConnection ? "Test…" : "Tester la connexion") {
                        Task { await testConnection() }
                    }
                    .disabled(isTestingConnection)

                    Button("Synchroniser maintenant") {
                        Task { await triggerManualSync() }
                    }
                    .disabled(!syncEnabled)

                    Spacer()
                }

                Text(statusLine)
                    .font(.callout)
                    .foregroundStyle(statusColor)
            } header: {
                Text("Nextcloud")
            }

            Section {
                HelpTextField("Dossier Nextcloud Notes", text: $nextcloudNotesFolder,
                              help: "Dossier distant contenant des .md ou .txt (app Notes de Nextcloud).")

                HStack {
                    Button(isImportingNextcloudNotes ? "Import…" : "Importer depuis Nextcloud Notes") {
                        Task { await importNextcloudNotes() }
                    }
                    .disabled(isImportingNextcloudNotes || isImportingAppleNotes)

                    Button(isImportingAppleNotes ? "Import…" : "Importer depuis Apple Notes") {
                        Task { await importAppleNotes() }
                    }
                    .disabled(isImportingAppleNotes || isImportingNextcloudNotes)
                }
            } header: {
                Text("Import")
            } footer: {
                HelpNote("Apple Notes : le dossier devient le rayon de la note, les dates d'origine sont gardées, les « Suppressions récentes » sont ignorées. Relancer l'import complète les notes déjà importées ; les doublons (même titre et même contenu) sont ignorés.")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            loadStoredPassword()
            syncIntervalMinutes = max(syncIntervalMinutes, 1)
        }
        // Quitter la page (autre onglet, fenêtre fermée) garde le mot de passe
        // tapé : sans cela, il n'arrivait au trousseau que par « Tester » ou
        // « Synchroniser maintenant ».
        // Seulement pour le compte pour lequel il a été tapé (w5-a6).
        .onReceive(NotificationCenter.default.publisher(for: .alphaNoteSettingsWillLeavePane)) { _ in saveTypedPassword() }
        .onDisappear { saveTypedPassword() }
        // Serveur ou identifiant changé : le mot de passe montré depuis le
        // trousseau était celui de l'ancien compte, il n'est plus montré
        // (« Tester » l'aurait rangé sous le nouveau et envoyé à son serveur).
        .onChange(of: nextcloudServerURL) { forgetLoadedPasswordIfAccountChanged() }
        .onChange(of: nextcloudUsername) { forgetLoadedPasswordIfAccountChanged() }
        // Une nouvelle synchro commence : son résultat remplace le message du
        // dernier bouton (un « Connexion réussie. » ne cache plus une erreur).
        .onChange(of: syncEngine.status) { _, status in
            if status == .syncing { feedbackMessage = nil }
        }
    }

    private var statusLine: String {
        if let feedbackMessage { return feedbackMessage }
        switch syncEngine.status {
        case .idle: return "État : inactif"
        case .syncing: return "État : synchronisation…"
        case let .success(date): return "Dernière sync : \(date.formatted(date: .abbreviated, time: .shortened))"
        case let .error(message): return "Erreur : \(message)"
        }
    }

    private var statusColor: Color {
        if feedbackMessage != nil { return feedbackIsError ? .red : .green }
        if case .error = syncEngine.status { return .red }
        return .secondary
    }

    private var currentAccount: NextcloudPasswordField.Account {
        NextcloudPasswordField.Account(serverURL: nextcloudServerURL, username: nextcloudUsername)
    }

    @MainActor
    private func loadStoredPassword() {
        do {
            appPassword = try KeychainService.shared.readPassword(serverURL: nextcloudServerURL, username: nextcloudUsername) ?? ""
            passwordTypedFor = nil
            passwordLoadedFor = currentAccount
        } catch {
            feedbackMessage = error.localizedDescription
            feedbackIsError = true
        }
    }

    @MainActor
    private func persistPasswordIfPossible() throws {
        try NextcloudPasswordField.persist(appPassword, serverURL: nextcloudServerURL, username: nextcloudUsername)
    }

    /// Garde le mot de passe tapé (activation, validation du champ, page
    /// quittée). `announce` : le dire quand il vient d'être enregistré.
    @MainActor
    private func savePassword(announce: Bool) {
        do {
            let saved = try NextcloudPasswordField.persist(appPassword, serverURL: nextcloudServerURL, username: nextcloudUsername)
            if saved || (!appPassword.isEmpty && currentAccount.isComplete) { markPasswordStored(for: currentAccount) }
            if saved && announce {
                feedbackMessage = "Mot de passe enregistré dans le trousseau."
                feedbackIsError = false
            }
        } catch {
            feedbackMessage = error.localizedDescription
            feedbackIsError = true
        }
    }

    /// Enregistrement automatique (page quittée, synchro activée) : le mot de
    /// passe tapé, pour le compte affiché quand il l'a été (w5-a6).
    @MainActor
    private func saveTypedPassword() {
        guard !appPassword.isEmpty,
              let account = NextcloudPasswordField.accountForAutomaticSave(typedFor: passwordTypedFor, current: currentAccount)
        else { return }
        do {
            try NextcloudPasswordField.persist(appPassword, serverURL: account.serverURL, username: account.username)
            markPasswordStored(for: account)
        } catch {
            feedbackMessage = error.localizedDescription
            feedbackIsError = true
        }
    }

    /// Le champ montre désormais le mot de passe gardé pour `account` ; si ce
    /// n'est plus le compte affiché, il n'est plus montré.
    @MainActor
    private func markPasswordStored(for account: NextcloudPasswordField.Account) {
        passwordLoadedFor = account
        passwordTypedFor = nil
        forgetLoadedPasswordIfAccountChanged()
    }

    @MainActor
    private func forgetLoadedPasswordIfAccountChanged() {
        guard passwordTypedFor == nil, let loaded = passwordLoadedFor, loaded != currentAccount else { return }
        appPassword = ""
        passwordLoadedFor = nil
    }

    /// Serveur ou identifiant validé : le champ montre le mot de passe gardé
    /// pour ce compte s'il y en a un. Un mot de passe que l'on vient de taper
    /// reste : il n'est jamais remplacé par celui du trousseau.
    @MainActor
    private func reloadPasswordForAccount() {
        guard passwordTypedFor == nil else { return }
        if let stored = try? NextcloudPasswordField.stored(serverURL: nextcloudServerURL, username: nextcloudUsername),
           !stored.isEmpty {
            appPassword = stored
            passwordLoadedFor = currentAccount
        }
    }

    @MainActor
    private func testConnection() async {
        feedbackMessage = nil
        feedbackIsError = false
        isTestingConnection = true
        defer { isTestingConnection = false }
        do {
            try persistPasswordIfPossible()
            try await SyncEngine.shared.testConnection()
            feedbackMessage = "Connexion réussie."
        } catch {
            feedbackMessage = error.localizedDescription
            feedbackIsError = true
        }
    }

    @MainActor
    private func triggerManualSync() async {
        do {
            feedbackMessage = nil
            feedbackIsError = false
            try persistPasswordIfPossible()
            SyncEngine.shared.runManualSync()
        } catch {
            feedbackMessage = error.localizedDescription
            feedbackIsError = true
        }
    }

    @MainActor
    private func importNextcloudNotes() async {
        feedbackMessage = nil
        feedbackIsError = false
        isImportingNextcloudNotes = true
        defer { isImportingNextcloudNotes = false }
        do {
            try persistPasswordIfPossible()
            let password = try resolvePassword()
            // Coffre ouvert : les notes sécurisées importées sont chiffrées.
            let report = try await NoteImportService.shared.importNextcloudNotes(
                serverURL: nextcloudServerURL, username: nextcloudUsername,
                password: password, folderPath: nextcloudNotesFolder,
                vault: VaultKeyring.shared.importAccess()
            )
            feedbackMessage = report.summary
        } catch {
            feedbackMessage = error.localizedDescription
            feedbackIsError = true
        }
    }

    @MainActor
    private func importAppleNotes() async {
        feedbackMessage = nil
        feedbackIsError = false
        isImportingAppleNotes = true
        defer { isImportingAppleNotes = false }
        do {
            // Coffre ouvert : les notes sécurisées importées sont chiffrées.
            let vault = VaultKeyring.shared.importAccess()
            let report = try await Task.detached(priority: .userInitiated) {
                try NoteImportService.shared.importAppleNotes(vault: vault)
            }.value
            feedbackMessage = report.scanned == 0
                ? "\(report.summary) Ouvrez Apple Notes une fois, laissez-le se synchroniser, puis réessayez."
                : report.summary
        } catch {
            feedbackMessage = error.localizedDescription
            feedbackIsError = true
        }
    }

    @MainActor
    private func resolvePassword() throws -> String {
        let inline = appPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !inline.isEmpty { return inline }
        let stored = try KeychainService.shared.readPassword(
            serverURL: nextcloudServerURL.trimmingCharacters(in: .whitespacesAndNewlines),
            username: nextcloudUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard let stored, !stored.isEmpty else { throw SyncConfigurationError.missingPassword }
        return stored
    }
}

// MARK: - Avancé

struct AdvancedSettingsView: View {
    @AppStorage(DatabaseManager.databaseLocationUserDefaultsKey)
    private var databaseLocation = DatabaseManager.defaultDatabaseDirectoryPath()
    @State private var feedbackMessage: String?
    @State private var feedbackIsError = false
    @State private var showRelaunchAlert = false

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Text(DatabaseManager.resolveDatabaseDirectoryPath(databaseLocation))
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.trailing)
                } label: {
                    FieldLabel("Dossier", help: "Dossier contenant alphanote.sqlite.")
                }

                HStack {
                    Button("Déplacer la base…") { chooseDatabaseFolder() }
                    Button("Afficher dans le Finder") {
                        // Le fichier en service : celui du dossier par défaut
                        // quand le dossier choisi est inaccessible.
                        let file = DatabaseManager.shared.databaseFileURL
                        NSWorkspace.shared.selectFile(file.path, inFileViewerRootedAtPath: file.deletingLastPathComponent().path)
                    }
                    Spacer()
                }

                if let setupError = DatabaseManager.shared.setupErrorMessage {
                    Label(setupError, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
                // Notes arrivées par une synchro avec un identifiant qui n'en est
                // pas un (possible tentative d'attaque) : voir DatabaseManager.
                let quarantined = DatabaseManager.shared.quarantinedNotes.count
                if quarantined > 0 {
                    Label("\(quarantined) note(s) reçue(s) par la synchronisation avaient un identifiant invalide. Elles ont été renumérotées à l'ouverture ; aucune note ni aucun fichier n'a été supprimé.",
                          systemImage: "exclamationmark.shield.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            } header: {
                Text("Base de données")
            } footer: {
                HelpNote("Le déplacement copie la base au nouvel emplacement puis relance AlphaNote. L'ancien fichier n'est pas supprimé.")
            }

            Section {
                HStack {
                    Button("Exporter en JSON…") { exportJSON() }
                    Button("Exporter en Markdown…") { exportMarkdown() }
                    Spacer()
                }
                if let feedbackMessage {
                    Text(feedbackMessage)
                        .font(.callout)
                        .foregroundStyle(feedbackIsError ? .red : .green)
                }
            } header: {
                Text("Export")
            } footer: {
                HelpNote("JSON : toutes les notes actives, au format de la synchronisation (le même qu'iOS et Android). Markdown : un fichier .md par note, dans un nouveau dossier « AlphaNote export <date> » créé dans celui que tu choisis : rien n'est remplacé.")
            }
        }
        .formStyle(.grouped)
        .alert("Base déplacée", isPresented: $showRelaunchAlert) {
            Button("Relancer AlphaNote") { relaunch() }
        } message: {
            Text("AlphaNote doit redémarrer pour utiliser le nouvel emplacement.")
        }
    }

    private func chooseDatabaseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choisir"
        panel.message = "Choisissez le dossier qui contiendra alphanote.sqlite."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try DatabaseManager.shared.relocateDatabase(to: url)
                feedbackMessage = nil
                showRelaunchAlert = true
            } catch {
                feedbackMessage = error.localizedDescription
                feedbackIsError = true
            }
        }
    }

    private func relaunch() {
        let url = Bundle.main.bundleURL
        if url.pathExtension == "app" {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            task.arguments = ["-n", url.path]
            try? task.run()
        }
        NSApp.terminate(nil)
    }

    private func exportJSON() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "AlphaNote-export.json"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                // Le panneau a déjà demandé confirmation si le fichier existe.
                try NoteExport.jsonData(for: Note.fetchAll()).write(to: url)
                feedbackMessage = "Export JSON terminé."
                feedbackIsError = false
            } catch {
                feedbackMessage = error.localizedDescription
                feedbackIsError = true
            }
        }
    }

    private func exportMarkdown() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Exporter ici"
        panel.message = "Les notes seront écrites dans un nouveau dossier, créé dans celui que tu choisis. Aucun fichier existant n'est remplacé."
        panel.begin { response in
            guard response == .OK, let parent = panel.url else { return }
            let notes = Note.fetchAll()
            let result = NoteExport.exportMarkdown(notes, into: parent)
            let place = "dans « \(result.folder.lastPathComponent) »"
            if result.failed > 0 {
                feedbackMessage = "\(result.written) note\(result.written > 1 ? "s" : "") exportée\(result.written > 1 ? "s" : "") \(place), \(result.failed) en échec (écriture impossible)."
                feedbackIsError = true
            } else {
                feedbackMessage = "\(result.written) note\(result.written > 1 ? "s" : "") exportée\(result.written > 1 ? "s" : "") en Markdown \(place)."
                feedbackIsError = false
            }
        }
    }
}

// MARK: - Mises à jour

struct UpdatesSettingsView: View {
    @ObservedObject private var updater = UpdateManager.shared
    @AppStorage(AISettingsKeys.updateAppcastURL) private var appcastURL = ""

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Text(AppVersion.current)
                        .font(.body.monospaced())
                        .foregroundStyle(.secondary)
                } label: {
                    FieldLabel("Version", help: "Version d'AlphaNote installée.")
                }

                HelpTextField("Appcast", text: $appcastURL, prompt: "https://…/appcast.json",
                              help: "Adresse JSON décrivant la dernière version. Vide = pas de canal configuré.")

                HStack {
                    Button(updater.phase == .checking ? "Vérification…" : "Rechercher des mises à jour") {
                        // Même chemin que le menu : la fenêtre « Mises à jour »
                        // passe devant, même si elle était déjà ouverte derrière.
                        NotificationCenter.default.post(name: .alphaNoteCheckForUpdates, object: nil)
                    }
                    // Pas pendant un téléchargement ou une installation : la
                    // fenêtre « Mises à jour » (menu) montre où elles en sont.
                    .disabled(updater.isBusy || appcastURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Spacer()
                }

                HelpNote("AlphaNote vérifie, télécharge, contrôle l'identité du paquet, se remplace puis se relance. Rien n'est installé sans correspondance d'identité.")
            } header: {
                Text("Canal de mise à jour")
            }

            if let feedError = updater.feedConfigurationError {
                Section {
                    Label(feedError, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                }
            }
        }
        // Le résultat s'affiche dans la fenêtre « Mises à jour » de l'app
        // (AppDelegate), la même qu'au lancement et depuis le menu.
        .formStyle(.grouped)
    }
}
