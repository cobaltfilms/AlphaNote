import Foundation

/// Jeton de service Cloudflare Access : le serveur JEV publié
/// (https://jev.cobaltfilms.be) refuse toute requête qui ne le présente pas.
/// L'identifiant reste dans les réglages, le secret dans le trousseau.
///
/// Le secret est lu une fois puis gardé en mémoire : une demande ou un rendu
/// d'écran ne relancent pas une lecture (et une invite du trousseau) à chaque
/// fois. `save` l'oublie. Un refus du trousseau (verrouillé, invite refusée)
/// n'est jamais gardé : la demande suivante relit, et le refus est dit.
struct JEVAccessToken: Sendable, Equatable {
    static let clientIDKey = "jevAccessClientID"
    fileprivate static let keychainServer = "cloudflare-access"

    let clientID: String
    let clientSecret: String

    var headers: [String: String] {
        ["CF-Access-Client-Id": clientID, "CF-Access-Client-Secret": clientSecret]
    }

    /// Où vit le secret : le trousseau, remplacé dans les tests (jamais le
    /// vrai trousseau).
    struct SecretStore: Sendable {
        let read: @Sendable (_ clientID: String) throws -> String?
        let write: @Sendable (_ secret: String, _ clientID: String) throws -> Void
        let delete: @Sendable (_ clientID: String) throws -> Void

        static let keychain = SecretStore(
            read: { try KeychainService.shared.readPassword(serverURL: JEVAccessToken.keychainServer, username: $0) },
            write: { try KeychainService.shared.savePassword($0, serverURL: JEVAccessToken.keychainServer, username: $1) },
            delete: { try KeychainService.shared.deletePassword(serverURL: JEVAccessToken.keychainServer, username: $0) }
        )
    }

    nonisolated(unsafe) static var store: SecretStore = .keychain {
        didSet { forgetCachedSecret() }
    }

    private static let cacheLock = NSLock()
    /// Dernier secret lu, pour l'identifiant donné (nil : absent).
    nonisolated(unsafe) private static var cached: (clientID: String, secret: String?)?

    /// Demande arrêtée parce que le trousseau a refusé le secret (barre de commande, rangement, formules).
    static let readRefusedMessage = "Le trousseau a refusé de donner le secret du jeton d'accès : demande non envoyée. Réessaie, et autorise AlphaNote si le trousseau le demande."
    /// Même refus, dit dans Réglages › IA.
    static let readRefusedSettingsMessage = "Le trousseau a refusé de donner le secret du jeton d'accès : les demandes au serveur ne partiront pas. Rouvre ces réglages ou relance une demande, et autorise AlphaNote si le trousseau le demande."

    /// Nil tant que l'identifiant ou le secret manque : JEV est alors appelé
    /// sans jeton (serveur sur le réseau local ou Tailscale).
    static func load(defaults: UserDefaults = .standard) -> JEVAccessToken? {
        lookup(defaults: defaults).token
    }

    /// Le jeton, et si le trousseau a refusé d'en donner le secret.
    static func lookup(defaults: UserDefaults = .standard) -> (token: JEVAccessToken?, refused: Bool) {
        let id = (defaults.string(forKey: clientIDKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return (nil, false) }
        let read = readSecret(clientID: id)
        guard !read.secret.isEmpty else { return (nil, read.refused) }
        return (JEVAccessToken(clientID: id, clientSecret: read.secret), false)
    }

    static func storedSecret(clientID: String) -> String {
        readSecret(clientID: clientID).secret
    }

    /// Le secret enregistré ("" s'il n'y en a pas), et si le trousseau a refusé de le lire.
    static func readSecret(clientID: String) -> (secret: String, refused: Bool) {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return ("", false) }
        cacheLock.lock()
        if let cached, cached.clientID == id {
            cacheLock.unlock()
            return (cached.secret ?? "", false)
        }
        cacheLock.unlock()
        let secret: String?
        do {
            secret = try store.read(id)
        } catch {
            // Pas gardé : la prochaine demande relit (trousseau déverrouillé entre-temps).
            return ("", true)
        }
        cacheLock.lock()
        cached = (id, secret)
        cacheLock.unlock()
        return (secret ?? "", false)
    }

    static func forgetCachedSecret() {
        cacheLock.lock()
        cached = nil
        cacheLock.unlock()
    }

    /// Écrit l'identifiant et le secret, une fois (bouton « Enregistrer »).
    /// L'élément du trousseau de l'identifiant précédent est retiré. Faux si le
    /// trousseau a refusé le secret : l'écran le dit, au lieu de laisser partir
    /// des demandes sans jeton.
    @discardableResult
    static func save(clientID: String, secret: String, defaults: UserDefaults = .standard) -> Bool {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = (defaults.string(forKey: clientIDKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        forgetCachedSecret()
        if !previous.isEmpty, previous != id {
            try? store.delete(previous)
        }
        defaults.set(id, forKey: clientIDKey)
        guard !id.isEmpty else { return true }
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmed.isEmpty {
                try store.delete(id)
            } else {
                try store.write(trimmed, id)
            }
        } catch {
            return false
        }
        cacheLock.lock()
        cached = (id, trimmed.isEmpty ? nil : trimmed)
        cacheLock.unlock()
        return true
    }
}
