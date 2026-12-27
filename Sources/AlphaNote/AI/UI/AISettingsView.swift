import SwiftUI
import UniformTypeIdentifiers

/// Réglages IA. En tête, les moteurs réellement en service (modèle local ou
/// serveur JEV pour classer, Apple Intelligence ou JEV pour les formules) ;
/// le serveur JEV est facultatif, et ce qu'il reçoit reste consultable dans
/// les détails techniques.
struct AISettingsView: View {
    @AppStorage(AISettingsKeys.enabled) private var aiEnabled = false
    @AppStorage(AISettingsKeys.jevURL) private var jevURL = AISettingsKeys.jevURLDefault
    @AppStorage(AISettingsKeys.jevDelaiMs) private var jevDelaiMs = AISettingsKeys.jevDelaiMsDefault
    @AppStorage(AISettingsKeys.formulaDraftEnabled) private var formulaDraftEnabled = true
    @AppStorage(AISettingsKeys.formulaEngine) private var formulaEngineRaw = FormulaDraftFeature.Engine.device.rawValue
    @AppStorage(AISettingsKeys.sendUnrecognisedToJEV) private var sendUnrecognisedToJEV = false
    @AppStorage(AISettingsKeys.writingEnabled) private var writingEnabled = true
    @State private var showWritingPrompts = false

    /// Jeton saisi, enregistré d'un coup par « Enregistrer le jeton » (pas à
    /// chaque frappe : un élément du trousseau par identifiant intermédiaire).
    @State private var accessClientID = ""
    @State private var accessSecret = ""
    @State private var savedClientID = ""
    @State private var savedSecret = ""
    @State private var tokenMessage: String?
    @State private var tokenIsError = false
    @State private var isTesting = false
    @State private var isTestingFormula = false
    @State private var statusMessage: String?
    @State private var statusIsError = false
    @State private var formulaMessage: String?
    @State private var formulaIsError = false

    @State private var showTechnicalDetails = false

    var body: some View {
        Form {
            Section {
                engineRow("Ce que fait Entrée", systemImage: "checklist",
                          value: "Règles d'AlphaNote", detail: Self.rulesDetail)
                let classifier = Self.classificationEngine(enabled: aiEnabled, url: jevURL, sendsUnrecognised: sendUnrecognisedToJEV)
                engineRow("Suggestions", systemImage: classifier.symbol,
                          value: classifier.name, detail: classifier.detail)
                engineRow("Rédaction des formules", systemImage: formulaEngine.symbol,
                          value: formulaEngine.name, detail: formulaEngine.detail)
                let writer = Self.writingEngine(enabled: writingEnabled, device: AppleFormulaDrafter.isAvailable,
                                                server: serverInUse,
                                                serverFirst: formulaEngineRaw == FormulaDraftFeature.Engine.server.rawValue)
                engineRow("Traduire, résumer, réécrire", systemImage: writer.symbol,
                          value: writer.name, detail: writer.detail)
            } header: {
                Text("Moteurs en service")
            } footer: {
                HelpNote("Une demande reconnue par les règles ne part nulle part. Avec un serveur JEV, seule la phrase d'une demande non reconnue lui est envoyée, et seulement si « Envoyer à JEV les demandes non reconnues » est activé ; une formule en mots peut aussi lui être envoyée (« Rédiger d'abord avec »). Le contenu des notes ne part que si vous lancez « Ranger avec JEV » (titre et début des notes sans rayon, après confirmation) ou si vous demandez de traduire, résumer ou réécrire une note quand le serveur rédige (le texte de cette note seulement) ; jamais celui des notes sécurisées, et le rangement laisse aussi de côté les notes qui semblent contenir un mot de passe ou un numéro sensible. Une demande dictée passe par la reconnaissance vocale d'Apple. La recherche reste locale.")
            }

            Section {
                HelpToggle("Laisser l'IA rédiger les formules", isOn: $formulaDraftEnabled,
                           help: "En mode math, une demande en mots (« aire d'un cercle de rayon 3 ») devient une formule, calculée par la note.")
                    .disabled(!serverInUse && !AppleFormulaDrafter.isAvailable)
                if formulaDraftEnabled, serverInUse, AppleFormulaDrafter.isAvailable {
                    LabeledContent {
                        Picker("Rédiger d'abord avec", selection: $formulaEngineRaw) {
                            Text("Apple Intelligence (sur l'appareil)").tag(FormulaDraftFeature.Engine.device.rawValue)
                            Text("Serveur JEV").tag(FormulaDraftFeature.Engine.server.rawValue)
                        }
                        .labelsHidden()
                    } label: {
                        FieldLabel("Rédiger d'abord avec", help: "L'autre moteur sert de secours si le premier échoue ou si sa formule est refusée. Avec le serveur d'abord, la demande lui est envoyée à chaque fois.")
                    }
                }
            } header: {
                Text("Rédaction des formules")
            } footer: {
                HelpNote("Une formule rédigée n'est gardée que si la note sait la calculer et si ses nombres viennent de la demande — sauf les petits entiers, les puissances de dix et les conversions courantes (60, 24, 1000…), qu'elle peut ajouter ; un nombre écrit en lettres n'est pas contrôlé. Le sens n'est pas vérifié : elle est marquée « formule proposée par l'IA, à vérifier ». S'il manque une donnée, rien n'est écrit et la barre dit laquelle.")
            }

            Section {
                HelpToggle("Traduire, résumer, réécrire sur demande", isOn: $writingEnabled,
                           help: "Dans la barre ⌘K : « traduis en anglais », « résume cette note », « résumé en 3 points », « réécris plus court / plus formel / plus simple », « corrige les fautes ».")
                DisclosureGroup("Consignes envoyées au moteur", isExpanded: $showWritingPrompts) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(WritingRequest.promptsForSettings, id: \.title) { item in
                            Text(item.title).font(.caption.weight(.semibold))
                            Text(item.prompt)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            if let variables = item.variables {
                                Text(variables)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Text("Envoi au serveur JEV : POST /v1/chat/completions, temperature 0, max_tokens \(WritingFeature.maxTokens).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 6)
                }
            } header: {
                Text("Rédaction (traduire, résumer, réécrire)")
            } footer: {
                HelpNote("Même ordre que les formules : Apple Intelligence sur l'appareil d'abord ; si elle échoue, le serveur JEV (activé et configuré) ne reçoit la note que si vous appuyez sur « Envoyer au serveur JEV » dans l'aperçu. Avec « Rédiger d'abord avec : Serveur JEV », la note lui part directement et Apple Intelligence sert de secours. Sans Apple Intelligence, le serveur configuré rédige. Seul le texte de la note de la demande part, avec la consigne fixe ci-dessus — ni son en-tête de mode, ni ses lignes de rappel, de thème ou d'image ; \(WritingFeature.maxInputCharacters) caractères au plus, au-delà rien ne part. Le résultat s'affiche d'abord dans un aperçu : rien n'est écrit sans « Remplacer la note » ou « Insérer en dessous », et « Annuler » le défait. Une note sécurisée n'est jamais lue.")
            }

            MeetingSettingsSection()

            CommandJournalSection()

            Section {
                HelpToggle("Utiliser un serveur JEV", isOn: $aiEnabled,
                           help: "Votre propre serveur : suggestions pour les demandes non reconnues (si activé ci-dessous), rédaction des formules sans Apple Intelligence, « Ranger avec JEV ».")

                if aiEnabled {
                    HelpToggle("Envoyer à JEV les demandes non reconnues", isOn: $sendUnrecognisedToJEV,
                               help: "Une demande qu'aucune règle ne reconnaît part vers votre serveur pour suggérer un mode. Sinon, seul le modèle de cet appareil suggère.")
                    HelpTextField("URL du serveur", text: $jevURL, prompt: "https://jev.exemple.com",
                                  help: "Serveur de décision JEV (POST /v1/decision).")
                    // Dit avant tout essai : rien ne part en clair vers Internet.
                    if let refusal = CleartextPolicy.jevRefusal(jevURL) {
                        Label(refusal, systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.red)
                    }

                    HelpTextField("Jeton d'accès (ID)", text: $accessClientID, prompt: "….access",
                                  help: "Client ID du jeton de service Cloudflare Access. Vide pour un serveur sur le réseau local ou Tailscale.")
                    LabeledContent {
                        SecureField("Secret", text: $accessSecret)
                            .onSubmit(saveAccessToken)
                    } label: {
                        FieldLabel("Jeton d'accès (secret)", help: "Client Secret du jeton, gardé dans le trousseau.")
                    }
                    HStack {
                        Button("Enregistrer le jeton", action: saveAccessToken)
                            .disabled(!tokenEdited)
                        Spacer()
                    }
                    if let tokenMessage {
                        Label(tokenMessage, systemImage: tokenIsError ? "xmark.circle.fill" : "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(tokenIsError ? .red : .green)
                    }

                    LabeledContent {
                        Stepper("\(jevDelaiMs / 1000) s", value: $jevDelaiMs, in: 2_000...60_000, step: 1_000)
                    } label: {
                        FieldLabel("Délai", help: "Temps maximal d'attente de la réponse du serveur.")
                    }

                    HStack {
                        Button(isTesting ? "Test en cours…" : "Tester le serveur") {
                            Task { await testServer() }
                        }
                        .disabled(isTesting)
                        // Un appel au modèle (7 à 20 s) : à part du test rapide.
                        Button(isTestingFormula ? "Rédaction en cours…" : "Tester une formule") {
                            Task { await testFormula() }
                        }
                        .disabled(isTestingFormula)
                        Spacer()
                    }

                    if let statusMessage {
                        Label(statusMessage, systemImage: statusIsError ? "xmark.circle.fill" : "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(statusIsError ? .red : .green)
                    }
                    if let formulaMessage {
                        Label(formulaMessage, systemImage: formulaIsError ? "xmark.circle.fill" : "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(formulaIsError ? .red : .green)
                    }
                }
            } header: {
                Text("Serveur JEV (facultatif)")
            }

            if aiEnabled {
                Section {
                    DisclosureGroup("Ce que reçoit le serveur", isExpanded: $showTechnicalDetails) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Suggestion pour une demande non reconnue (si activé) — POST /v1/decision").font(.caption.weight(.semibold))
                            schemaCard
                            Text("Rangement par rayon, à la demande (« Ranger avec JEV ») — POST /v1/decision").font(.caption.weight(.semibold))
                            Text("Seul cas où le contenu de notes est envoyé : le titre et les \(ThemeClassificationFeature.excerptLength) premiers caractères de chaque note sans rayon. Jamais une note sécurisée, ni une note qui semble contenir un mot de passe ou un numéro sensible (reconnue sur l'appareil).\n\n" + ThemeClassificationFeature.instructions + "\n\n" + ThemeClassificationFeature.field().description + "\n\nVos propres rayons s'ajoutent à cette liste, chacun décrit par son nom seul : " + ThemeClassificationFeature.customDescription("nom du rayon") + ". Une note minuteur part avec la mention « " + ThemeClassificationFeature.timerType + " ».")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Formules — POST /v1/chat/completions").font(.caption.weight(.semibold))
                            Text(FormulaDraftFeature.systemPrompt)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Traduire, résumer, réécrire, à la demande — POST /v1/chat/completions").font(.caption.weight(.semibold))
                            Text("Le texte de la note de la demande (message « user ») et la consigne de l'action (message « system », voir « Rédaction » ci-dessus), temperature 0, max_tokens \(WritingFeature.maxTokens). Jamais une note sécurisée.")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Compte rendu d'une réunion, à la demande (« Envoyer au serveur JEV ») — POST /v1/chat/completions").font(.caption.weight(.semibold))
                            Text("La transcription, par parties de \(MeetingReport.maxPartScalars) caractères au plus, et les lignes de tes notes qui s'y rapportent. Jamais le son. Consignes dans « Réunions » ci-dessus.")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.top, 6)
                    }
                } header: {
                    Text("Détails techniques")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: loadAccessToken)
    }

    /// Un serveur JEV sert vraiment : activé et adresse indiquée (sans
    /// adresse, `JEVClient.config()` est nil et le modèle local classe).
    private var serverInUse: Bool {
        aiEnabled && !jevURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    nonisolated static let rulesDetail = "Le code décide : calcul, conversion, liste, minuteur, alarme, rappel daté, lien de recette, passage en code, traduire / résumer / réécrire la note (avec aperçu). Une demande non reconnue est ajoutée telle quelle à la note « Boîte de réception ». Aucun modèle ne décide."

    /// Qui suggère un mode pour une demande non reconnue, comme AIStore le
    /// fait vraiment : JEV seulement si le réglage le permet (décision 5).
    nonisolated static func classificationEngine(enabled: Bool, url: String, sendsUnrecognised: Bool) -> (name: String, symbol: String, detail: String) {
        let hasURL = !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if enabled, hasURL, sendsUnrecognised {
            return ("Serveur JEV", "server.rack",
                    "Une demande non reconnue part au serveur, qui propose un mode ; s'il ne répond pas, le modèle de cet appareil propose. Rien n'est appliqué sans « Appliquer : … ».")
        }
        return (enabled && !hasURL ? "Modèle local (aucune URL)" : "Modèle local", "cpu",
                "Un petit modèle sur cet appareil propose un mode pour une demande non reconnue, hors ligne. Rien n'est appliqué sans « Appliquer : … »."
                + (enabled && !hasURL ? " Indique l'URL du serveur pour qu'il serve." : ""))
    }

    /// Qui rédige les formules, dans l'ordre réellement suivi par FormulaDraftFeature.
    private var formulaEngine: (name: String, symbol: String, detail: String) {
        if !formulaDraftEnabled {
            return ("Désactivée", "nosign", "Les demandes en mots ne deviennent pas des formules.")
        }
        let serverFirst = formulaEngineRaw == FormulaDraftFeature.Engine.server.rawValue
        if AppleFormulaDrafter.isAvailable, serverInUse, serverFirst {
            return ("Serveur JEV", "server.rack",
                    "La demande part au serveur ; Apple Intelligence, sur cet appareil, sert de secours.")
        }
        if AppleFormulaDrafter.isAvailable {
            return ("Apple Intelligence", "sparkles",
                    "Sur cet appareil, hors ligne." + (serverInUse ? " Le serveur JEV sert de secours." : ""))
        }
        if serverInUse {
            return ("Serveur JEV", "server.rack", "Apple Intelligence n'est pas disponible sur cet appareil.")
        }
        return ("Indisponible", "exclamationmark.circle",
                "Il faut Apple Intelligence (Mac M1 ou plus récent, iPhone 15 Pro ou plus récent) ou un serveur JEV.")
    }

    /// Qui rédige traductions, résumés et réécritures, dans l'ordre réellement
    /// suivi par WritingFeature (celui des formules).
    nonisolated static func writingEngine(enabled: Bool, device: Bool, server: Bool, serverFirst: Bool) -> (name: String, symbol: String, detail: String) {
        if !enabled {
            return ("Désactivée", "nosign", "« traduis », « résume », « réécris » ne font rien.")
        }
        if device, server, serverFirst {
            return ("Serveur JEV", "server.rack",
                    "Le texte de la note part au serveur ; Apple Intelligence, sur cet appareil, sert de secours. Aperçu avant toute écriture.")
        }
        if device {
            return ("Apple Intelligence", "sparkles",
                    "Sur cet appareil, hors ligne." + (server ? " En cas d'échec, le serveur JEV seulement si vous le demandez dans l'aperçu." : "") + " Aperçu avant toute écriture.")
        }
        if server {
            return ("Serveur JEV", "server.rack",
                    "Apple Intelligence n'est pas disponible : le texte de la note part au serveur. Aperçu avant toute écriture.")
        }
        return ("Indisponible", "exclamationmark.circle", WritingFeature.noEngineMessage)
    }

    private func engineRow(_ title: String, systemImage: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                Spacer(minLength: 8)
                Label(value, systemImage: systemImage)
                    .fontWeight(.medium)
                    .multilineTextAlignment(.trailing)
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private var schemaCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(ModeRoutingFeature.schema.keys.sorted()), id: \.self) { nom in
                let champ = ModeRoutingFeature.schema[nom]!
                HStack(spacing: 8) {
                    Text(nom)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    Text(typeLabel(champ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(champ.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func typeLabel(_ champ: JEVField) -> String {
        switch champ {
        case let .string(choices, _):
            return "enum { \(choices.joined(separator: ", ")) }"
        case .boolean:
            return "boolean"
        case let .integer(_, minimum, maximum):
            return "integer [\(minimum)…\(maximum)]"
        case let .number(_, minimum, maximum):
            return "number [\(minimum)…\(maximum)]"
        }
    }

    private var tokenEdited: Bool {
        accessClientID.trimmingCharacters(in: .whitespacesAndNewlines) != savedClientID
            || accessSecret.trimmingCharacters(in: .whitespacesAndNewlines) != savedSecret
    }

    /// Une lecture du trousseau à l'ouverture (gardée en mémoire ensuite).
    private func loadAccessToken() {
        savedClientID = (UserDefaults.standard.string(forKey: JEVAccessToken.clientIDKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let read = JEVAccessToken.readSecret(clientID: savedClientID)
        savedSecret = read.secret
        accessClientID = savedClientID
        accessSecret = savedSecret
        if read.refused {
            tokenMessage = JEVAccessToken.readRefusedSettingsMessage
            tokenIsError = true
        }
    }

    @MainActor
    private func saveAccessToken() {
        guard tokenEdited else { return }
        if JEVAccessToken.save(clientID: accessClientID, secret: accessSecret) {
            savedClientID = accessClientID.trimmingCharacters(in: .whitespacesAndNewlines)
            savedSecret = accessSecret.trimmingCharacters(in: .whitespacesAndNewlines)
            tokenMessage = "Jeton enregistré."
            tokenIsError = false
        } else {
            tokenMessage = "Le trousseau a refusé le secret : les demandes partiront sans jeton et le serveur les refusera. Réessaie, et autorise AlphaNote si le trousseau le demande."
            tokenIsError = true
        }
    }

    /// Ce qui est saisi, même pas encore enregistré : on teste ce qu'on voit.
    private var typedConfig: JEVConfig? {
        let url = jevURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        guard !url.isEmpty else { return nil }
        let id = accessClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = accessSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        return JEVConfig(url: url, delaiMs: jevDelaiMs > 0 ? jevDelaiMs : AISettingsKeys.jevDelaiMsDefault,
                         access: id.isEmpty || secret.isEmpty ? nil : JEVAccessToken(clientID: id, clientSecret: secret))
    }

    private func testServer() async {
        statusMessage = nil
        statusIsError = false
        isTesting = true
        defer { isTesting = false }
        guard let config = typedConfig else {
            statusMessage = "Aucune URL de serveur configurée."
            statusIsError = true
            return
        }
        let probe = await JEVServerProbe.decision(config: config)
        statusMessage = probe.message
        statusIsError = !probe.ok
    }

    private func testFormula() async {
        formulaMessage = nil
        formulaIsError = false
        isTestingFormula = true
        defer { isTestingFormula = false }
        guard let config = typedConfig else {
            formulaMessage = "Aucune URL de serveur configurée."
            formulaIsError = true
            return
        }
        let probe = await JEVServerProbe.formula(config: config)
        formulaMessage = probe.message
        formulaIsError = !probe.ok
    }
}

/// Journal local des demandes ⌘K (décision 13) : coupé par défaut, jamais
/// synchronisé ni envoyé. Exporter (un fichier JSON), effacer, et le nombre
/// d'entrées. Partagé Mac / iPhone ; Android : SettingsScreen.kt.
struct CommandJournalSection: View {
    @State private var enabled = false
    @State private var count = 0
    @State private var notice: String?
    @State private var exporting = false
    @State private var exportDocument = CommandJournalFile(data: Data())
    @State private var confirmClear = false
    @State private var message: String?

    private var journal: CommandJournal { .shared }

    var body: some View {
        Section {
            HelpToggle("Journal des demandes ⌘K (local)", isOn: Binding(
                get: { enabled },
                set: { on in journal.setEnabled(on); refresh() }
            ), help: CommandJournal.settingHelp)
            .accessibilityIdentifier("commandJournalToggle")
            if let notice {
                Label(notice, systemImage: "clock.badge.exclamationmark")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            LabeledContent("Demandes notées") {
                Text("\(count)").monospacedDigit()
            }
            HStack {
                Button("Exporter…") {
                    exportDocument = CommandJournalFile(data: journal.exportData())
                    exporting = true
                }
                .disabled(count == 0)
                Button("Effacer le journal", role: .destructive) { confirmClear = true }
                    .disabled(count == 0 && notice == nil)
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Mesure des règles")
        } footer: {
            HelpNote("Chaque demande ⌘K est notée dans un fichier privé de l'app (\(CommandJournal.fileName)) : la phrase, ce que la règle en a fait (règle, Boîte de réception, suggestion et sa source, question d'heure, rédaction) et votre choix ensuite (Appliquer, Annuler). Jamais dans les notes, jamais synchronisé, jamais envoyé ; jamais une demande faite depuis une note du coffre. \(CommandJournal.maxEntries) demandes au plus, les plus anciennes partent. « Exporter… » crée un fichier JSON à donner pour mesurer les règles sur de vraies phrases.")
        }
        .onAppear(perform: refresh)
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .json,
                      defaultFilename: journal.exportFileName) { result in
            if case let .failure(error) = result { message = "Export impossible : \(error.localizedDescription)" }
        }
        .confirmationDialog("Effacer le journal des demandes ⌘K ?", isPresented: $confirmClear) {
            Button("Effacer le journal", role: .destructive) {
                journal.clear()
                message = "Journal effacé."
                refresh()
            }
        } message: {
            Text("Les \(count) demandes notées sur cet appareil sont supprimées.")
        }
    }

    private func refresh() {
        enabled = journal.isEnabled
        notice = journal.notice
        count = journal.count
    }
}

/// Le fichier exporté du journal ⌘K.
struct CommandJournalFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
