import UIKit
import UniformTypeIdentifiers

/// « Partager › AlphaNote » : récupère le texte (ou le lien) partagé, le dépose
/// dans la boîte du groupe d'apps et se ferme aussitôt. L'app en fait une note
/// à sa prochaine activation (SharedInbox.importPending).
final class ShareViewController: UIViewController {
    private var started = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
    }

    // À l'apparition, pas au chargement : une erreur s'affiche dans la feuille,
    // qui doit donc être à l'écran.
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        Task { await collectAndFinish() }
    }

    private func collectAndFinish() async {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        var parts: [String] = []
        for item in items {
            if let text = item.attributedContentText?.string, !text.isEmpty {
                parts.append(text)
            }
            for provider in item.attachments ?? [] {
                if let text = await load(provider) { parts.append(text) }
            }
        }
        // Un lien partagé avec son titre arrive souvent deux fois : on dédoublonne.
        var seen = Set<String>()
        let text = parts.filter { seen.insert($0).inserted }.joined(separator: "\n")
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do {
                try SharedInbox.deposit(text)
            } catch {
                // Rien n'est arrivé dans l'app : le dire ici (la plupart des
                // apps qui partagent n'affichent pas l'erreur rendue), plutôt
                // que de fermer comme si tout avait marché.
                await tellNotReceived()
                extensionContext?.cancelRequest(withError: error)
                return
            }
        }
        extensionContext?.completeRequest(returningItems: nil)
    }

    private func load(_ provider: NSItemProvider) async -> String? {
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
            return url.absoluteString
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
           let item = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) {
            // Selon l'app qui partage, le texte arrive en chaîne ou en octets UTF-8.
            if let text = item as? String { return text }
            if let data = item as? Data { return SharedInbox.text(from: data) }
        }
        return nil
    }

    /// Alerte en français, fermée par l'utilisateur avant que la feuille ne se ferme.
    private func tellNotReceived() async {
        let alert = UIAlertController(title: "Texte non reçu",
                                      message: "AlphaNote n'a pas pu recevoir ce texte. Réessaie dans un moment.",
                                      preferredStyle: .alert)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in done.resume() })
            present(alert, animated: true)
        }
    }
}
