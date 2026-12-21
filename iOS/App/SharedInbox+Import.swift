import Foundation
import UIKit

extension SharedInbox {
    /// Côté app : crée une note par texte en attente. Un fichier de la boîte
    /// n'est effacé qu'une fois sa note créée (`SharedInboxImporter`).
    @MainActor
    static func importPending(into store: NoteStore) {
        // Base de secours en mémoire : les partages restent dans la boîte
        // (importés, ils seraient perdus à la fermeture).
        guard let folder, !DatabaseManager.shared.isTemporary else { return }
        // Note sécurisée, coffre fermé : le fichier reste dans la boîte
        // jusqu'à l'ouverture du coffre. Importé maintenant, le texte
        // n'existerait qu'en mémoire, perdu si iOS ferme l'app.
        let result = SharedInboxImporter.importFiles(in: folder) { store.importSharedText($0) }
        // Un seul message, qui dit aussi ce qui reste en attente (illisible ou refusé).
        if let message = result.message {
            store.showToast(message.text, symbol: message.symbol)
        }
    }
}

/// Icône de l'app assortie au thème de couleur, comme les icônes de lancement
/// par thème d'Android. L'icône principale est la corail.
enum AppIconSwitcher {
    @MainActor
    static func apply(theme: String) {
        let app = UIApplication.shared
        guard app.supportsAlternateIcons else { return }
        let wanted: String? = theme == ColorTheme.corail.rawValue ? nil : "AppIcon-\(theme)"
        guard app.alternateIconName != wanted else { return }
        app.setAlternateIconName(wanted) { error in
            if let error { print("[AppIconSwitcher] \(error.localizedDescription)") }
        }
    }
}
