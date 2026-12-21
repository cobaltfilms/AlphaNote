import SwiftUI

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
            } header: {
                Text("Moteurs en service")
            } footer: {
                HelpNote("Une demande reconnue par les règles ne part nulle part. Avec un serveur JEV, seule la phrase d'une demande non reconnue lui est envoyée, et seulement si « Envoyer à JEV les demandes non reconnues » est activé ; une formule en mots peut aussi lui être envoyée (« Rédiger d'abord avec »). Le contenu des notes ne part que si vous lancez « Ranger avec JEV » (titre et début des notes sans thème, après confirmation), jamais celui des notes sécurisées. Une demande dictée passe par la reconnaissance vocale d'Apple. La recherche reste locale.")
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
                            Text("Seul cas où le contenu de notes est envoyé : le titre et les \(ThemeClassificationFeature.excerptLength) premiers caractères de chaque note sans thème. Jamais une note sécurisée.\n\n" + ThemeClassificationFeature.instructions + "\n\n" + ThemeClassificationFeature.field.description)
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

    nonisolated static let rulesDetail = "Le code décide : calcul, conversion, liste, minuteur, alarme, rappel daté, lien de recette, passage en code. Une demande non reconnue est ajoutée telle quelle à la note « Boîte de réception ». Aucun modèle ne décide."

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
