import SwiftUI
import AppKit

struct UpdateSheet: View {
    @ObservedObject var updater: UpdateManager
    /// Fenêtre autonome (menu « Rechercher des mises à jour… ») : la fermer.
    /// Sinon la feuille des Réglages se referme d'elle-même.
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var environmentDismiss

    private func dismiss() {
        if let onClose { onClose() } else { environmentDismiss() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: iconName)
                    .font(.system(size: 28))
                    .foregroundStyle(.tint)
                Text(title).font(.headline)
            }

            content

            HStack {
                Spacer()
                buttons
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private var iconName: String {
        switch updater.phase {
        case .available: return "arrow.down.circle.fill"
        case .manualInstall: return "safari"
        case .failed: return "exclamationmark.triangle.fill"
        case .upToDate: return "checkmark.circle.fill"
        default: return "arrow.triangle.2.circlepath"
        }
    }

    private var title: String {
        switch updater.phase {
        case .checking: return "Recherche de mises à jour…"
        case .upToDate: return "Vous êtes à jour"
        case .available(let info): return "AlphaNote \(info.version) est disponible"
        case .downloading: return "Téléchargement…"
        case .installing: return "Installation…"
        case .manualInstall: return "À installer depuis la page de la version"
        case .failed: return "Problème de mise à jour"
        case .idle: return "Mises à jour"
        }
    }

    @ViewBuilder private var content: some View {
        switch updater.phase {
        case .checking:
            ProgressView().controlSize(.small)
        case .upToDate:
            Text("AlphaNote \(updater.currentVersion) est la dernière version.")
                .font(.callout).foregroundStyle(.secondary)
        case .available(let info):
            VStack(alignment: .leading, spacing: 8) {
                let buildSuffix = info.build.map { " (\($0))" } ?? ""
                Text("Vous avez \(updater.currentVersion). Mise à jour vers \(info.version)\(buildSuffix).")
                    .font(.callout).foregroundStyle(.secondary)
                if !updater.installsInPlace {
                    Text("Cette copie d'AlphaNote n'est pas signée Developer ID : elle ne peut pas vérifier une mise à jour ni l'installer elle-même. La page de la version s'ouvrira dans le navigateur.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let notes = info.notes, !notes.isEmpty {
                    ScrollView {
                        Text(LocalizedStringKey(notes))
                            .font(.callout)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 160)
                    .padding(8)
                    .background(Color(NSColor.textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
        case .downloading(let p):
            ProgressView(value: p) { Text("Téléchargement…").font(.caption) }
        case .installing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Installation et relance…").font(.callout)
            }
        case .manualInstall:
            Text("Téléchargez le zip sur la page qui vient de s'ouvrir, puis remplacez AlphaNote dans le dossier Applications. Cette étape n'a lieu qu'une fois : les versions signées Developer ID se mettent ensuite à jour seules, après vérification de leur signature.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let message):
            Text(message).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .idle:
            EmptyView()
        }
    }

    @ViewBuilder private var buttons: some View {
        switch updater.phase {
        case .available(let info):
            Button("Plus tard") { dismiss() }
            Button(updater.installsInPlace ? "Télécharger et installer" : "Ouvrir la page de la version") {
                updater.downloadAndInstall(info)
            }
            .keyboardShortcut(.defaultAction)
        case .downloading, .installing:
            Button("Annuler") { dismiss() }.disabled(true)
        case .manualInstall(let page):
            Button("Rouvrir la page") { NSWorkspace.shared.open(page) }
            Button("Fermer") { dismiss() }.keyboardShortcut(.defaultAction)
        case .failed:
            Button("Fermer") { dismiss() }
            Button("Réessayer") { updater.check(userInitiated: true) }
        default:
            Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
        }
    }
}
