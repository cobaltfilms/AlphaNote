import SwiftUI

/// Réglages › IA › Réunions : le compte rendu automatique, les consignes, et
/// (Mac) la lecture par un agent.
struct MeetingSettingsSection: View {
    @AppStorage(MeetingReportWriter.automaticKey) private var isAutomatic = true
    @State private var showsPrompts = false
    #if os(macOS)
    @AppStorage(MeetingMCPServer.enabledKey) private var isMCPEnabled = false
    @State private var copied = false
    #endif

    var body: some View {
        Section {
            HelpToggle("Rédiger le compte rendu à la fin", isOn: $isAutomatic,
                       help: "Par Apple Intelligence, sur l'appareil. Il s'ouvre en aperçu : rien n'est ajouté à la note sans votre accord.")
                .disabled(!MeetingModel.isDeviceAvailable)
            DisclosureGroup("Consignes données au moteur", isExpanded: $showsPrompts) {
                VStack(alignment: .leading, spacing: 10) {
                    prompt("Relever, partie par partie", MeetingReport.partPrompt)
                    prompt("Format demandé au serveur JEV", MeetingReport.jsonShape)
                    prompt("Condenser les résumés", MeetingReport.condensePrompt)
                }
                .padding(.top, 6)
            }
            #if os(macOS)
            HelpToggle("Laisser un agent lire les réunions (MCP)", isOn: $isMCPEnabled,
                       help: "Un agent comme Claude peut lister, chercher et lire vos réunions, sans rien pouvoir y changer.")
            if isMCPEnabled {
                LabeledContent("Commande à donner à l'agent") {
                    Button(copied ? "Copiée" : "Copier") { MeetingClipboard.copy(Self.command); copied = true }
                }
                Text(Self.command)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            #endif
        } header: {
            Text("Réunions")
        } footer: {
            HelpNote("Le son et la transcription restent sur vos appareils (et votre Nextcloud). Le serveur JEV ne reçoit une transcription que si vous touchez « Envoyer au serveur JEV »." + Self.agentNote)
        }
    }

    private func prompt(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold))
            Text(text)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    #if os(macOS)
    static let agentNote = " Ce qu'un agent lit par MCP part chez son fournisseur (Anthropic pour Claude). Il ne voit que les notes qui ont une transcription, jamais les autres ni le coffre."
    /// Le programme de cette copie de l'app.
    static var command: String { "\"\(Bundle.main.executablePath ?? "/Applications/AlphaNote.app/Contents/MacOS/AlphaNote")\" \(MeetingMCPServer.argument)" }
    #else
    static let agentNote = ""
    #endif
}
