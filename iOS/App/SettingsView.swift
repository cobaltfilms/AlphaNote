import SwiftUI
import UIKit

/// Réglages iOS : même contenu que SettingsScreen.kt sur Android (apparence,
/// notes, minuteur, Nextcloud, IA, export), sans les mises à jour (pas d'appcast
/// sur iOS). Les clés sont celles de macOS, donc le comportement est identique.
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var sync = SyncEngine.shared

    @AppStorage(AppSettings.themeKey) private var theme = "system"
    @AppStorage(ColorTheme.storageKey) private var colorTheme = ColorTheme.or.rawValue
    @AppStorage(AppSettings.fontSizeKey) private var fontSize = 17.0
    @AppStorage(AppSettings.listCheckTriggerKey) private var checkTrigger = "/x"
    @AppStorage(AppSettings.autoCleanupKey) private var autoCleanup = true
    @AppStorage(AppSettings.confirmDeleteKey) private var confirmDelete = true
    @AppStorage(AlarmSound.storageKey) private var alarmSound = AlarmSound.minuterie.rawValue
    @AppStorage(ReminderNotificationText.showWordsKey) private var reminderWords = false
    @AppStorage(MathSettings.vatRateKey) private var vatRate = MathSettings.defaultVATRate
    @AppStorage(ImageText.settingKey) private var recognizeImageText = true
    @State private var vatText = ""
    @State private var vatRejected = false
    @FocusState private var vatFocused: Bool

    @AppStorage(SyncEngine.syncEnabledKey) private var syncEnabled = false
    @AppStorage(SyncEngine.syncIntervalMinutesKey) private var syncIntervalMinutes = 5
    @AppStorage(SyncEngine.nextcloudServerURLKey) private var serverURL = ""
    @AppStorage(SyncEngine.nextcloudUsernameKey) private var username = ""
    @State private var appPassword = ""
    /// Compte affiché quand le mot de passe a été tapé ; nil : montré depuis le
    /// trousseau (pour `passwordLoadedFor`) ou déjà enregistré.
    @State private var passwordTypedFor: NextcloudPasswordField.Account?
    @State private var passwordLoadedFor: NextcloudPasswordField.Account?
    @State private var feedback: (message: String, isError: Bool)?
    @State private var isTesting = false
    @State private var alarmPreview = AlarmPlayer()
    @State private var exportFile: ExportFile?

    var body: some View {
        NavigationStack {
            // Une rubrique par écran, comme les Réglages d'iOS : la page
            // d'accueil reste courte et lisible.
            Form {
                Section {
                    page("Apparence", systemImage: "paintbrush", color: .indigo) {
                        appearanceSection
                        ShelfTintSettings()
                    }
                    page("Notes", systemImage: "note.text", color: .orange) { notesSection; imageTextSection; calculationSection }
                    page("Minuteur et rappels", systemImage: "timer", color: .red) { timerSection; reminderSection }
                }
                Section {
                    page("Synchronisation", systemImage: "arrow.triangle.2.circlepath", color: .blue) { syncSection }
                    page("Coffre", systemImage: "lock.fill", color: .purple) { VaultSettingsSection() }
                    NavigationLink {
                        AISettingsView().navigationTitle("Intelligence artificielle")
                    } label: {
                        SettingsIcon(title: "Intelligence artificielle", systemImage: "sparkles", color: .teal)
                    }
                }
                Section {
                    page("Exporter les notes", systemImage: "square.and.arrow.up", color: .gray) { exportSection }
                }
                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                }
            }
            .navigationTitle("Réglages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
            .onAppear(perform: loadStoredPassword)
            .onDisappear {
                alarmPreview.stop()
                // OK ou glissement vers le bas : le mot de passe tapé est gardé,
                // pour le compte pour lequel il a été tapé (w5-a6).
                saveTypedPassword()
            }
            .sheet(item: $exportFile) { file in
                ActivityView(items: [file.url])
            }
        }
    }

    private func page<Content: View>(_ title: String, systemImage: String, color: Color,
                                     @ViewBuilder content: @escaping () -> Content) -> some View {
        NavigationLink {
            Form { content() }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        } label: {
            SettingsIcon(title: title, systemImage: systemImage, color: color)
        }
    }

    // MARK: - Sections

    private var appearanceSection: some View {
        Section("Apparence") {
            Picker("Thème", selection: $theme) {
                Text("Système").tag("system")
                Text("Clair").tag("light")
                Text("Sombre").tag("dark")
            }
            Picker("Couleurs", selection: $colorTheme) {
                ForEach(ColorTheme.allCases) { item in
                    HStack {
                        Circle().fill(Color(hex: item.night.accent)).frame(width: 12, height: 12)
                        Circle().fill(Color(hex: item.night.complement)).frame(width: 12, height: 12)
                        Text(item.label)
                    }
                    .tag(item.rawValue)
                }
            }
            .onChange(of: colorTheme) { _, newValue in
                AppIconSwitcher.apply(theme: newValue)
            }
            VStack(alignment: .leading) {
                LabeledContent("Taille du texte", value: "\(Int(fontSize)) pt")
                Slider(value: $fontSize, in: 12...26, step: 1)
            }
        }
    }

    private var notesSection: some View {
        Section {
            LabeledContent("Case cochée") {
                TextField("/x", text: $checkTrigger)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
            Toggle("Supprimer les notes vides", isOn: $autoCleanup)
            Toggle("Confirmer avant de supprimer", isOn: $confirmDelete)
        } header: {
            Text("Notes")
        } footer: {
            Text("En mode liste, une ligne qui finit par « \(checkTrigger.isEmpty ? "/x" : checkTrigger) » est cochée. Les notes vides disparaissent au retour à la liste.")
        }
    }

    /// Décision 10 : le texte d'une image ajoutée, reconnu sur l'iPhone.
    private var imageTextSection: some View {
        Section {
            Toggle("Reconnaître le texte des images", isOn: $recognizeImageText)
                .accessibilityIdentifier("recognizeImageText")
        } footer: {
            Text(ImageText.settingHelp)
        }
    }

    /// Taux de TVA que ⌘K écrit dans une nouvelle ligne (décision 12) : appliqué
    /// à la validation (Entrée ou sortie du champ), pas à chaque frappe ; un
    /// texte invalide revient au taux enregistré.
    private var calculationSection: some View {
        Section {
            LabeledContent("TVA de ⌘K (%)") {
                TextField("21", text: $vatText)
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.decimalPad)
                    .focused($vatFocused)
                    .onSubmit(commitVAT)
                    .onAppear { vatText = MathSettings.text(vatRate) }
                    .onChange(of: vatFocused) { _, isFocused in if !isFocused { commitVAT() } }
                    .onDisappear(perform: commitVAT)
            }
        } header: {
            Text("Calculs")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if vatRejected {
                    Text("Entre 0 et 100 % — le taux reste \(MathSettings.text(vatRate)) %.")
                        .foregroundStyle(.red)
                }
                Text(MathSettings.help)
            }
        }
    }

    private func commitVAT() {
        let outcome = MathSettings.commit(vatText, current: vatRate)
        vatRejected = outcome.rejected
        vatRate = outcome.rate
        vatText = outcome.text
    }

    private var timerSection: some View {
        Section {
            Picker("Sonnerie", selection: $alarmSound) {
                // Pas de son système en boucle sur iOS.
                ForEach(AlarmSound.allCases.filter { $0 != .systeme }) { sound in
                    Text(sound.label).tag(sound.rawValue)
                }
            }
            .onChange(of: alarmSound) { _, newValue in
                if let sound = AlarmSound(rawValue: newValue) { alarmPreview.play(sound, loop: false) }
            }
        } header: {
            Text("Minuteur")
        } footer: {
            Text("La sonnerie joue en boucle à la fin d'un compte à rebours. App en arrière-plan : une notification sonne à sa place.")
        }
    }

    private var reminderSection: some View {
        Section {
            Toggle("Afficher le texte des rappels sur l'écran verrouillé", isOn: $reminderWords)
                .accessibilityIdentifier("reminderWordsToggle")
                // Les rappels déjà programmés reprennent le réglage.
                .onChange(of: reminderWords) { _, _ in ReminderScheduler.shared.rescheduleAll() }
        } header: {
            Text("Rappels")
        } footer: {
            Text("Désactivé : la notification dit seulement « Rappel AlphaNote » et l'heure, partout (écran verrouillé, centre de notifications, appareil déverrouillé), sans tes mots ni le titre de la note.")
        }
    }

    private var syncSection: some View {
        Section {
            Toggle("Synchronisation automatique", isOn: $syncEnabled)
                .onChange(of: syncEnabled) { _, enabled in
                    SyncEngine.shared.configureTimer()
                    if enabled {
                        // Le mot de passe tapé d'abord, comme sur le Mac : la synchro le lit dans le trousseau.
                        saveTypedPassword()
                        Task { await triggerSync() }
                    }
                }
            TextField("https://cloud.exemple.be", text: $serverURL)
                .keyboardType(.URL)
                .textContentType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit(reloadPasswordForAccount)
                .onChange(of: serverURL) { forgetLoadedPasswordIfAccountChanged() }
            // Même avertissement que sur le Mac : http:// est refusé avant même un essai.
            if NextcloudWebDAVClient.refusesCleartext(serverURL) {
                Label(NextcloudClientError.insecureServerURL.errorDescription ?? "", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            TextField("Utilisateur", text: $username)
                .textContentType(.username)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit(reloadPasswordForAccount)
                .onChange(of: username) { forgetLoadedPasswordIfAccountChanged() }
            SecureField("Mot de passe d'application", text: Binding(
                get: { appPassword },
                set: { appPassword = $0; passwordTypedFor = currentAccount }
            ))
                .textContentType(.password)
                .onSubmit { savePassword(announce: true) }
            Stepper("Toutes les \(syncIntervalMinutes) min", value: $syncIntervalMinutes, in: 1...120)
                .onChange(of: syncIntervalMinutes) { SyncEngine.shared.configureTimer() }
            HStack {
                Button("Tester") { Task { await testConnection() } }
                    .disabled(isTesting)
                Spacer()
                Button("Synchroniser") { Task { await triggerSync() } }
                    .disabled(!syncEnabled || sync.status == .syncing)
            }
            .buttonStyle(.borderless)
            if let feedback {
                Text(feedback.message)
                    .font(.footnote)
                    .foregroundStyle(feedback.isError ? .red : .green)
            }
            LabeledContent("État", value: statusLabel)
        } header: {
            Text("Nextcloud")
        } footer: {
            Text("Mêmes réglages que sur le Mac et Android : les notes vont dans « AlphaNote/notes » sur ton Nextcloud. Le mot de passe reste dans le trousseau de l'iPhone.")
        }
        // Retour à la page d'accueil des réglages : le mot de passe tapé est gardé.
        .onDisappear { saveTypedPassword() }
    }

    private var exportSection: some View {
        Section {
            Button("Exporter en JSON") { export(json: true) }
            Button("Exporter en Markdown") { export(json: false) }
        } header: {
            Text("Export")
        } footer: {
            Text("JSON : même format que la synchro. Markdown : un seul fichier, une note par section.")
        }
    }

    private var statusLabel: String {
        switch sync.status {
        case .idle: return syncEnabled ? "En attente" : "Désactivée"
        case .syncing: return "Synchronisation…"
        case .success(let date): return "OK à \(date.formatted(date: .omitted, time: .shortened))"
        case .error(let message): return message
        }
    }

    // MARK: - Nextcloud

    private var currentAccount: NextcloudPasswordField.Account {
        NextcloudPasswordField.Account(serverURL: serverURL, username: username)
    }

    private func loadStoredPassword() {
        appPassword = (try? KeychainService.shared.readPassword(serverURL: serverURL, username: username)) ?? ""
        passwordTypedFor = nil
        passwordLoadedFor = currentAccount
    }

    private func persistPassword() throws {
        try NextcloudPasswordField.persist(appPassword, serverURL: serverURL, username: username)
    }

    /// Garde le mot de passe tapé (champ validé, page ou réglages quittés) :
    /// sans cela, il n'arrivait au trousseau que par « Tester » ou « Synchroniser ».
    private func savePassword(announce: Bool) {
        do {
            let saved = try NextcloudPasswordField.persist(appPassword, serverURL: serverURL, username: username)
            if saved || (!appPassword.isEmpty && currentAccount.isComplete) { markPasswordStored(for: currentAccount) }
            if saved && announce {
                feedback = ("Mot de passe enregistré dans le trousseau.", false)
            }
        } catch {
            feedback = (error.localizedDescription, true)
        }
    }

    /// Enregistrement automatique (page ou réglages quittés, synchro activée) :
    /// le mot de passe tapé, pour le compte affiché quand il l'a été (w5-a6).
    private func saveTypedPassword() {
        guard !appPassword.isEmpty,
              let account = NextcloudPasswordField.accountForAutomaticSave(typedFor: passwordTypedFor, current: currentAccount)
        else { return }
        do {
            try NextcloudPasswordField.persist(appPassword, serverURL: account.serverURL, username: account.username)
            markPasswordStored(for: account)
        } catch {
            feedback = (error.localizedDescription, true)
        }
    }

    /// Le champ montre désormais le mot de passe gardé pour `account` ; si ce
    /// n'est plus le compte affiché, il n'est plus montré.
    private func markPasswordStored(for account: NextcloudPasswordField.Account) {
        passwordLoadedFor = account
        passwordTypedFor = nil
        forgetLoadedPasswordIfAccountChanged()
    }

    /// Serveur ou identifiant changé : le mot de passe montré depuis le
    /// trousseau était celui de l'ancien compte, il n'est plus montré
    /// (« Tester » l'aurait rangé sous le nouveau et envoyé à son serveur).
    private func forgetLoadedPasswordIfAccountChanged() {
        guard passwordTypedFor == nil, let loaded = passwordLoadedFor, loaded != currentAccount else { return }
        appPassword = ""
        passwordLoadedFor = nil
    }

    /// Serveur ou identifiant validé : le champ montre le mot de passe gardé
    /// pour ce compte s'il y en a un. Un mot de passe que l'on vient de taper
    /// reste : il n'est jamais remplacé par celui du trousseau.
    private func reloadPasswordForAccount() {
        guard passwordTypedFor == nil else { return }
        if let stored = try? NextcloudPasswordField.stored(serverURL: serverURL, username: username), !stored.isEmpty {
            appPassword = stored
            passwordLoadedFor = currentAccount
        }
    }

    private func testConnection() async {
        feedback = nil
        isTesting = true
        defer { isTesting = false }
        do {
            try persistPassword()
            try await SyncEngine.shared.testConnection()
            feedback = ("Connexion réussie.", false)
        } catch {
            feedback = (error.localizedDescription, true)
        }
    }

    private func triggerSync() async {
        do {
            feedback = nil
            try persistPassword()
            SyncEngine.shared.runManualSync()
        } catch {
            feedback = (error.localizedDescription, true)
        }
    }

    // MARK: - Export

    private func export(json: Bool) {
        let notes = Note.fetchAll()
        let directory = FileManager.default.temporaryDirectory
        do {
            let url: URL
            if json {
                url = directory.appendingPathComponent("AlphaNote-export.json")
                let encoder = CloudJSONCoder.makeEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(notes.map(CloudNoteDTO.init(note:))).write(to: url, options: .atomic)
            } else {
                url = directory.appendingPathComponent("AlphaNote-export.md")
                let markdown = notes.map { "# \(NoteFormatting.displayTitle($0))\n\n\(NoteShelves.markdownText(of: $0))" }
                    .joined(separator: "\n\n---\n\n")
                try markdown.write(to: url, atomically: true, encoding: .utf8)
            }
            exportFile = ExportFile(url: url)
        } catch {
            feedback = (error.localizedDescription, true)
        }
    }
}

private struct ExportFile: Identifiable {
    let url: URL
    var id: String { url.path }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// Ligne de rubrique avec pastille colorée, comme dans les Réglages d'iOS.
private struct SettingsIcon: View {
    let title: String
    let systemImage: String
    let color: Color

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }
}
