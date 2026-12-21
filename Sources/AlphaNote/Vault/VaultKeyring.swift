import Combine
import CryptoKit
import Foundation
import LocalAuthentication
#if os(macOS)
import AppKit
#endif

/// Où vit le mot de passe maître : le trousseau, ou la mémoire (tests).
/// `read()` rend nil quand il n'y en a pas, et lève une erreur quand le
/// trousseau refuse ou échoue : les deux ne se confondent pas.
protocol VaultPasswordStore: AnyObject {
    func read() throws -> String?
    func save(_ password: String) throws
    func delete()
}

/// Le coffre des notes sécurisées : garde le mot de passe maître (trousseau),
/// dérive et met en cache les clés tant que le coffre est ouvert, et le
/// referme après quelques minutes sans usage. Déverrouillage par Touch ID /
/// Face ID (ou le mot de passe de session en secours), sinon par le mot de
/// passe maître.
@MainActor
final class VaultKeyring: ObservableObject {
    static let shared = VaultKeyring()

    static let autoLockKey = "vaultAutoLockMinutes"
    static let autoLockDefault = 5

    enum UnlockError: LocalizedError, Equatable {
        case notConfigured
        case wrongPassword
        case passwordTooShort
        case biometricsUnavailable
        case cancelled
        case keychainUnavailable

        var errorDescription: String? {
            switch self {
            case .notConfigured: return "Aucun mot de passe maître n'est défini sur cet appareil."
            case .wrongPassword: return "Mot de passe maître incorrect."
            case .passwordTooShort: return "Le mot de passe maître doit faire au moins 8 caractères."
            case .biometricsUnavailable: return "Déverrouillage biométrique indisponible : utilise le mot de passe maître."
            case .cancelled: return "Déverrouillage annulé."
            case .keychainUnavailable: return "Le trousseau a refusé de lire le mot de passe maître : il est toujours défini, réessaie (et autorise AlphaNote si le trousseau le demande)."
            }
        }
    }

    @Published private(set) var isUnlocked = false
    /// Émis une fois le coffre ouvert, quand il peut chiffrer. `$isUnlocked`
    /// prévient avant le changement : `isUnlocked` y vaut encore false.
    let didUnlock = PassthroughSubject<Void, Never>()
    /// Verrouillage demandé à l'instant : l'écran du coffre ne relance pas
    /// Touch ID de lui-même.
    private(set) var lastManualLock: Date?
    @Published private(set) var isConfigured: Bool

    private static let primarySaltKey = "vaultPrimarySalt"
    /// Coffre défini sur cet appareil (rien de secret) : le lancement ne lit
    /// plus le trousseau, seule l'ouverture le fait.
    private static let configuredKey = "vaultConfigured"

    private var password: String?
    private let passwordStore: VaultPasswordStore
    /// Clés dérivées, par sel ET nombre d'itérations : une note reçue avec le
    /// même sel mais d'autres itérations ne doit ni réutiliser ni remplacer la
    /// clé qui scelle les notes de cet appareil.
    private struct KeyID: Hashable {
        let salt: Data
        let iterations: Int
    }
    private var keys: [KeyID: SymmetricKey] = [:]
    private var lockTask: Task<Void, Never>?
    /// Échéance de la refermeture automatique, à l'heure murale : la veille
    /// compte. Nil quand le coffre est fermé ou le délai désactivé.
    private(set) var autoLockDeadline: Date?
    /// Durée d'une minute du délai, et heure murale : remplacées par les tests.
    var autoLockMinute: TimeInterval = 60
    var wallClock: () -> Date = Date.init
    private var wakeObserver: NSObjectProtocol?
    private let defaults: UserDefaults

    /// `storesSecrets: false` pour les tests : rien n'est écrit au trousseau.
    convenience init(defaults: UserDefaults = .standard, storesSecrets: Bool = true) {
        self.init(defaults: defaults, passwordStore: storesSecrets ? KeychainVaultPasswordStore() : MemoryVaultPasswordStore())
    }

    init(defaults: UserDefaults, passwordStore: VaultPasswordStore) {
        self.defaults = defaults
        self.passwordStore = passwordStore
        if let configured = defaults.object(forKey: Self.configuredKey) as? Bool {
            isConfigured = configured
        } else {
            // Versions d'avant ce drapeau, ou préférences effacées : le
            // trousseau dit si un mot de passe existe (sans élément, il répond
            // sans rien demander). S'il refuse, le coffre est supposé défini :
            // l'ouverture le relira, plutôt qu'un formulaire de mise en place
            // trompeur.
            do {
                isConfigured = try passwordStore.read() != nil
                if isConfigured { defaults.set(true, forKey: Self.configuredKey) }
            } catch {
                isConfigured = true
            }
        }
        #if os(macOS)
        // Au réveil, l'échéance passée pendant la veille ferme le coffre.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.lockIfExpired() }
        }
        #endif
    }

    // MARK: - Mise en place

    /// Définit le mot de passe maître sur cet appareil. S'il existe déjà des
    /// notes sécurisées (venues d'un autre appareil), le mot de passe doit en
    /// ouvrir au moins une : c'est lui qui a servi à les chiffrer. Toutes sont
    /// essayées (un calcul de clé par sel) ; rend le nombre de celles qu'il
    /// n'ouvre pas (chiffrées avec un autre mot de passe).
    @discardableResult
    func setUp(password: String, existingSealed: [String]) throws -> Int {
        guard password.count >= 8 else { throw UnlockError.passwordTooShort }
        var derived: [KeyID: SymmetricKey] = [:]
        var adopted: Data?
        var unopenable = 0
        for envelope in existingSealed.compactMap(VaultEnvelope.parse) {
            let id = KeyID(salt: envelope.salt, iterations: envelope.iterations)
            let key = derived[id] ?? VaultEnvelope.deriveKey(password: password, salt: envelope.salt, iterations: envelope.iterations)
            derived[id] = key
            if (try? VaultEnvelope.open(envelope, key: key)) != nil {
                if adopted == nil { adopted = envelope.salt }
            } else {
                unopenable += 1
            }
        }
        if !derived.isEmpty, adopted == nil { throw UnlockError.wrongPassword }
        if let adopted { defaults.set(adopted.base64URL, forKey: Self.primarySaltKey) }
        try passwordStore.save(password)
        defaults.set(true, forKey: Self.configuredKey)
        isConfigured = true
        // Clés déjà vérifiées : pas recalculées.
        keys.merge(derived) { current, _ in current }
        open(with: password)
        return unopenable
    }

    /// Oublie le mot de passe maître sur cet appareil (les notes restent
    /// chiffrées ; il faudra le ressaisir pour les lire).
    func forget() {
        lock()
        passwordStore.delete()
        defaults.set(false, forKey: Self.configuredKey)
        isConfigured = false
    }

    // MARK: - Ouvrir / fermer

    func unlock(password candidate: String) throws {
        guard isConfigured else { throw UnlockError.notConfigured }
        let stored = try storedPassword()
        guard Self.constantTimeEquals(candidate, stored) else { throw UnlockError.wrongPassword }
        open(with: stored)
    }

    /// Touch ID / Face ID, avec le mot de passe de session en secours. Le
    /// trousseau n'est lu qu'après : il ne bloque plus l'écran avant la demande.
    func unlockWithBiometrics() async throws {
        guard isConfigured else { throw UnlockError.notConfigured }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            throw UnlockError.biometricsUnavailable
        }
        do {
            try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "ouvrir les notes sécurisées")
        } catch {
            throw UnlockError.cancelled
        }
        open(with: try storedPassword())
    }

    /// Verrouillage demandé (bouton, menu) plutôt qu'automatique.
    func lockNow() {
        lock()
        lastManualLock = Date()
    }

    var justLockedManually: Bool {
        lastManualLock.map { Date().timeIntervalSince($0) < 3 } ?? false
    }

    func lock() {
        lockTask?.cancel()
        lockTask = nil
        autoLockDeadline = nil
        password = nil
        keys.removeAll()
        isUnlocked = false
    }

    /// Délai changé dans Réglages : l'échéance repart avec le nouveau délai.
    func restartAutoLock() {
        if isUnlocked { touch() }
    }

    /// Ferme le coffre si l'échéance est passée (minuteur, réveil après la veille).
    func lockIfExpired(now: Date? = nil) {
        guard isUnlocked, let autoLockDeadline, (now ?? wallClock()) >= autoLockDeadline else { return }
        lock()
    }

    // MARK: - Chiffrer / déchiffrer

    /// Scelle le contenu d'une note sécurisée. Nil si le coffre est fermé.
    func seal(_ content: String) -> String? {
        guard isUnlocked, let salt = primarySalt, let key = key(for: salt, iterations: VaultEnvelope.iterations) else {
            return nil
        }
        touch()
        return try? VaultEnvelope.seal(content, key: key, salt: salt)
    }

    /// Texte en clair d'une note scellée. Nil si fermé ou si le mot de passe
    /// de cet appareil ne l'ouvre pas. Ne repousse pas la refermeture :
    /// l'éditeur relit la note à chaque rafraîchissement (chaque synchro).
    func open(_ content: String) -> String? {
        guard isUnlocked, let parsed = VaultEnvelope.parse(content),
              let key = key(for: parsed.salt, iterations: parsed.iterations) else {
            return nil
        }
        return try? VaultEnvelope.open(parsed, key: key)
    }

    /// Pour un import (hors du fil principal) : chiffrer comme `seal`, relire
    /// avec les clés déjà calculées (aucun PBKDF2 pendant l'import). Nil si le
    /// coffre est fermé : l'import laisse alors les notes sécurisées de côté.
    func importAccess() -> VaultImportAccess? {
        guard isUnlocked, let salt = primarySalt, let primary = key(for: salt, iterations: VaultEnvelope.iterations) else {
            return nil
        }
        let known = keys
        return VaultImportAccess(
            seal: { try? VaultEnvelope.seal($0, key: primary, salt: salt) },
            open: { content in
                guard let parsed = VaultEnvelope.parse(content),
                      let key = known[KeyID(salt: parsed.salt, iterations: parsed.iterations)] else { return nil }
                return try? VaultEnvelope.open(parsed, key: key)
            }
        )
    }

    // MARK: - Interne

    private var primarySalt: Data? {
        defaults.string(forKey: Self.primarySaltKey).flatMap(Data.init(base64URL:))
    }

    private func open(with password: String) {
        self.password = password
        // Sel de cet appareil perdu (préférences effacées, réinstallation iOS,
        // autre domaine de réglages) alors que le trousseau garde le mot de
        // passe : un nouveau sel, sinon plus rien ne serait chiffré. Chaque
        // enveloppe porte son sel : les notes déjà scellées restent lisibles.
        if primarySalt == nil {
            defaults.set(VaultEnvelope.randomSalt().base64URL, forKey: Self.primarySaltKey)
        }
        isUnlocked = true
        touch()
        didUnlock.send()
    }

    private func key(for salt: Data, iterations: Int) -> SymmetricKey? {
        let id = KeyID(salt: salt, iterations: iterations)
        if let key = keys[id] { return key }
        guard let password, VaultEnvelope.iterationRange.contains(iterations) else { return nil }
        let key = VaultEnvelope.deriveKey(password: password, salt: salt, iterations: iterations)
        keys[id] = key
        return key
    }

    /// Refermeture automatique après N minutes sans ouverture ni écriture.
    /// L'attente suit une horloge qui avance pendant la veille et que l'heure
    /// murale ne déplace pas : à son terme, le coffre se ferme, même si l'heure
    /// murale (corrigée par NTP) retarde un peu sur l'échéance. Celle-ci ne
    /// sert qu'au réveil, quand la veille l'a dépassée. Chaque nouvelle
    /// échéance annule l'attente précédente.
    private func touch() {
        let minutes = defaults.object(forKey: Self.autoLockKey) as? Int ?? Self.autoLockDefault
        lockTask?.cancel()
        lockTask = nil
        guard isUnlocked, minutes > 0 else {
            autoLockDeadline = nil
            return
        }
        let delay = TimeInterval(minutes) * autoLockMinute
        autoLockDeadline = wallClock().addingTimeInterval(delay)
        lockTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay), clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.lock()
        }
    }

    /// Mot de passe enregistré. Absent : le coffre n'est plus défini ici
    /// (formulaire de mise en place) ; trousseau qui refuse : erreur à part,
    /// le coffre reste défini.
    private func storedPassword() throws -> String {
        let stored: String?
        do {
            stored = try passwordStore.read()
        } catch {
            throw UnlockError.keychainUnavailable
        }
        guard let stored else {
            defaults.set(false, forKey: Self.configuredKey)
            isConfigured = false
            throw UnlockError.notConfigured
        }
        return stored
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// Le coffre tel qu'un import le voit, pris à son début, coffre ouvert :
/// chiffrer une note sécurisée importée, relire celles déjà là (doublons).
/// Les clés ne vivent que le temps de l'import.
struct VaultImportAccess: @unchecked Sendable {
    let seal: (String) -> String?
    let open: (String) -> String?
}

/// Mot de passe maître au trousseau (même élément qu'avant).
final class KeychainVaultPasswordStore: VaultPasswordStore {
    private static let server = "alphanote-vault"
    private static let account = "master"

    func read() throws -> String? {
        try KeychainService.shared.readPassword(serverURL: Self.server, username: Self.account)
    }

    func save(_ password: String) throws {
        try KeychainService.shared.savePassword(password, serverURL: Self.server, username: Self.account)
    }

    func delete() {
        try? KeychainService.shared.deletePassword(serverURL: Self.server, username: Self.account)
    }
}

/// Mot de passe « enregistré » en mémoire seulement (tests : rien au trousseau).
final class MemoryVaultPasswordStore: VaultPasswordStore {
    private var password: String?
    func read() throws -> String? { password }
    func save(_ password: String) throws { self.password = password }
    func delete() { password = nil }
}
