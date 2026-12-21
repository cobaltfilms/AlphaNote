import CryptoKit
import Foundation
import Network

// Synchro directe sur le réseau local — protocole version 2 (chiffré).
//
// Le Mac écoute sur le réseau local et s'annonce en Bonjour `_alphanote._tcp`.
// Un téléphone s'appaire une fois avec un code de 16 caractères affiché ici ;
// l'appairage donne aux deux appareils une clé de 256 bits. Ensuite chaque passe
// de synchro ouvre une session (clés éphémères ECDH, authentifiées par la clé
// d'appairage) et chaque requête voyage chiffrée et authentifiée (AES-256-GCM).
// Rien ne circule en clair : ni les notes, ni un jeton rejouable.
//
// Le transport reste du HTTP/1.1 minimal, mais il ne porte plus que trois
// routes (`/v2/pair`, `/v2/session`, `/v2/call/…`) ; les routes des notes sont
// à l'intérieur du canal chiffré. Protocole, modèle de menace et limites :
// docs/SYNC-LAN.md. Cryptographie : LANSyncCrypto.swift. La fusion est celle de
// la synchro Nextcloud (`SyncEngine.resolveConflict`).

extension Notification.Name {
    /// Un téléphone vient de s'appairer : les réglages relisent la liste.
    static let alphaNoteLANPairingDidChange = Notification.Name("alphaNoteLANPairingDidChange")
    /// L'écoute du Mac a changé d'état (annoncée, en attente du réseau, en échec).
    static let alphaNoteLANServerStatusDidChange = Notification.Name("alphaNoteLANServerStatusDidChange")
}

// MARK: - HTTP minimal

struct LANRequest: Equatable {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data
}

struct LANResponse: Equatable {
    let status: Int
    let body: Data
    var contentType = "application/json"

    static func json(_ status: Int, _ object: Any) -> LANResponse {
        LANResponse(status: status, body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data())
    }

    /// Erreur en clair, hors canal chiffré : un code court, jamais de donnée.
    static func error(_ status: Int, _ code: String) -> LANResponse {
        .json(status, ["error": code])
    }

    static func sealed(_ body: Data) -> LANResponse {
        LANResponse(status: 200, body: body, contentType: "application/octet-stream")
    }
}

enum LANHTTP {
    /// En-têtes : au-delà, la requête est refusée sans attendre la suite.
    static let maxHeaderBytes = 16 * 1024
    static let maxPathLength = 256
    /// Corps d'une requête hors session (appairage, ouverture de session) : du petit JSON.
    static let maxPlainBodyBytes = 8 * 1024
    /// Note la plus lourde acceptée dans une requête chiffrée.
    static let maxNoteBytes = 5 * 1024 * 1024
    /// Corps d'une requête chiffrée : la note, sa ligne de requête, l'étiquette GCM.
    static let maxSealedBodyBytes = maxNoteBytes + 1024

    static let sealedPathPrefix = "/v2/call/"

    enum ParseResult: Equatable {
        case incomplete
        case complete(LANRequest)
        case invalid
        case tooLarge
    }

    /// Les en-têtes d'une requête, une fois complets : de quoi décider si le
    /// corps sera lu, avant de l'accumuler.
    struct Head: Equatable {
        let method: String
        let path: String
        let headers: [String: String]
        let contentLength: Int
        /// Nombre d'octets avant le corps (ligne de requête, en-têtes, ligne vide).
        let headerLength: Int
    }

    enum HeadResult: Equatable {
        case incomplete
        case invalid
        case head(Head)
    }

    /// Taille de corps acceptée pour une route : seules les requêtes chiffrées
    /// ont droit à un gros corps.
    static func bodyLimit(path: String) -> Int {
        path.hasPrefix(sealedPathPrefix) ? maxSealedBodyBytes : maxPlainBodyBytes
    }

    /// Lit la ligne de requête et les en-têtes ; le corps n'est pas regardé.
    static func parseHead(_ buffer: Data) -> HeadResult {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEnd = buffer.range(of: separator) else {
            return buffer.count > maxHeaderBytes ? .invalid : .incomplete
        }
        let headerBytes = buffer[buffer.startIndex..<headerEnd.lowerBound]
        guard headerBytes.count <= maxHeaderBytes, let head = String(data: headerBytes, encoding: .utf8) else { return .invalid }
        let lines = head.components(separatedBy: "\r\n")
        let requestLine = lines[0].split(separator: " ")
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1."),
              requestLine[1].hasPrefix("/"), requestLine[1].utf8.count <= maxPathLength else { return .invalid }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].lowercased().trimmingCharacters(in: .whitespaces)
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }

        // Corps délimité par Content-Length seulement (pas de transfert par morceaux).
        guard headers["transfer-encoding"] == nil else { return .invalid }
        let lengthText = headers["content-length"] ?? "0"
        guard !lengthText.isEmpty, lengthText.utf8.count <= 9,
              lengthText.utf8.allSatisfy({ (48...57).contains($0) }), let length = Int(lengthText) else { return .invalid }
        return .head(Head(method: String(requestLine[0]), path: String(requestLine[1]), headers: headers, contentLength: length,
                          headerLength: buffer.distance(from: buffer.startIndex, to: headerEnd.upperBound)))
    }

    /// La requête complète ; `buffer` doit contenir tout le corps annoncé.
    static func request(from head: Head, in buffer: Data) -> LANRequest {
        let bodyStart = buffer.index(buffer.startIndex, offsetBy: head.headerLength)
        let body = buffer[bodyStart..<buffer.index(bodyStart, offsetBy: head.contentLength)]
        return LANRequest(method: head.method, path: head.path, headers: head.headers, body: Data(body))
    }

    /// Lit une requête HTTP/1.1 complète (en-têtes + Content-Length) dans `buffer`.
    static func parse(_ buffer: Data) -> ParseResult {
        switch parseHead(buffer) {
        case .incomplete:
            return .incomplete
        case .invalid:
            return .invalid
        case let .head(head):
            guard head.contentLength <= bodyLimit(path: head.path) else { return .tooLarge }
            guard buffer.count - head.headerLength >= head.contentLength else { return .incomplete }
            return .complete(request(from: head, in: buffer))
        }
    }

    static func serialize(_ response: LANResponse) -> Data {
        let reason: String
        switch response.status {
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 403: reason = "Forbidden"
        case 404: reason = "Not Found"
        case 409: reason = "Conflict"
        case 410: reason = "Gone"
        case 413: reason = "Payload Too Large"
        case 503: reason = "Service Unavailable"
        default: reason = "Error"
        }
        let head = "HTTP/1.1 \(response.status) \(reason)\r\nContent-Type: \(response.contentType)\r\nContent-Length: \(response.body.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + response.body
    }
}

// MARK: - Appairage

/// Un téléphone appairé. Sa clé d'appairage est dans le trousseau (`LANKeyStore`),
/// jamais ici.
struct LANPairedDevice: Codable, Equatable {
    let deviceId: String
    let name: String
    let pairedAt: Date
}

/// Où vivent les clés d'appairage (une par téléphone). Abstrait pour les tests,
/// qui ne touchent jamais au trousseau.
protocol LANKeyStore: AnyObject {
    func loadKeys() throws -> [String: Data]
    func saveKeys(_ keys: [String: Data]) throws
}

/// Trousseau macOS : un seul élément pour toutes les clés (un seul accès au
/// trousseau par lancement), jamais dans les préférences.
final class LANKeychainKeyStore: LANKeyStore {
    private let service = "be.cobaltfilms.alphanote.lan-sync"
    private let account = "pairing-keys-v2"

    func loadKeys() throws -> [String: Data] {
        guard let stored = try KeychainService.shared.readGenericSecret(service: service, account: account) else { return [:] }
        // Contenu illisible : ces clés sont perdues, les téléphones s'appaireront de nouveau.
        return (try? JSONDecoder().decode([String: Data].self, from: Data(stored.utf8))) ?? [:]
    }

    func saveKeys(_ keys: [String: Data]) throws {
        guard !keys.isEmpty else {
            try KeychainService.shared.deleteGenericSecret(service: service, account: account)
            return
        }
        let encoded = String(decoding: try JSONEncoder().encode(keys), as: UTF8.self)
        try KeychainService.shared.saveGenericSecret(encoded, service: service, account: account)
    }
}

/// Clés en mémoire seulement (tests).
final class LANMemoryKeyStore: LANKeyStore {
    var keys: [String: Data] = [:]
    var failure: Error?

    func loadKeys() throws -> [String: Data] {
        if let failure { throw failure }
        return keys
    }

    func saveKeys(_ keys: [String: Data]) throws {
        if let failure { throw failure }
        self.keys = keys
    }
}

/// Source d'aléa du serveur ; remplaçable dans les tests pour des vecteurs fixes.
struct LANEntropy {
    var ephemeralKey: () -> P256.KeyAgreement.PrivateKey = { P256.KeyAgreement.PrivateKey() }
    var bytes: (Int) -> Data = LANCrypto.randomBytes
}

struct LANPairRequest: Equatable {
    let deviceId: String
    let deviceName: String
    let clientKey: Data
    let clientNonce: Data
    let tag: Data
}

struct LANPairResponse: Equatable {
    let serverKey: Data
    let serverNonce: Data
    let serverId: String
    let serverName: String
    let tag: Data
}

enum LANPairOutcome: Equatable {
    case accepted(LANPairResponse)
    /// Pas de code actif, code expiré, trop d'essais, ou preuve du code fausse.
    case refused
    case invalidKey
    /// Le trousseau a refusé d'enregistrer la clé.
    case storageFailed
}

/// Code d'appairage à usage unique (valable 5 minutes, bloqué après 5 essais),
/// téléphones appairés et leurs clés.
final class LANPairing {
    static let codeLifetime: TimeInterval = 5 * 60
    static let maxAttempts = 5
    static let pairedDevicesKey = "lanPairedDevicesV2"
    /// Protocole 1 (HTTP en clair, jeton `Bearer`) : ces appairages sont effacés.
    static let legacyPairedDevicesKey = "lanPairedDevices"
    static let legacyRevokedKey = "lanLegacyPairingsRevoked"
    /// L'avis « appairez de nouveau » n'a pas encore été montré dans la fenêtre des notes.
    static let repairingNoticePendingKey = "lanRepairingNoticePending"
    static let serverIdKey = "lanServerId"
    static let maxDeviceNameLength = 100
    /// Après un refus du trousseau, il n'est pas redemandé avant ce délai par
    /// une requête venue du réseau (seule une action de l'utilisateur le fait).
    static let keychainRetryDelay: TimeInterval = 15 * 60

    private let defaults: UserDefaults
    private let keyStore: LANKeyStore
    /// Code, essais et liste des téléphones : verrou tenu brièvement, jamais
    /// pendant un accès au trousseau (les réglages le prennent sur le fil principal).
    private let lock = NSLock()
    /// Clés et accès au trousseau, qui peut attendre une réponse de l'utilisateur.
    private let keyLock = NSLock()
    private var code: String?
    private var codeKey: Data?
    private var expiresAt = Date.distantPast
    private var attempts = 0
    private var devices: [LANPairedDevice]
    /// Nil tant que le trousseau n'a pas été lu.
    private var keys: [String: Data]?
    private var keysFailedAt: Date?
    private var keychainRefusedPairing = false
    /// Le dernier code a été annulé après `maxAttempts` essais faux.
    private var codeCancelledAfterAttempts = false
    /// Le trousseau n'a pas donné les clés au dernier essai (sous `lock`,
    /// lisible par les réglages sans attendre une question du trousseau).
    private var keychainFailed = false

    init(defaults: UserDefaults = .standard, keyStore: LANKeyStore = LANKeychainKeyStore()) {
        self.defaults = defaults
        self.keyStore = keyStore
        if let data = defaults.data(forKey: Self.pairedDevicesKey),
           let list = try? JSONDecoder().decode([LANPairedDevice].self, from: data) {
            devices = list
        } else {
            devices = []
        }
        revokeLegacyPairings()
    }

    // MARK: Ancien protocole

    /// Efface les appairages du protocole 1 : leurs jetons ont circulé en clair
    /// et ne donnent plus accès à rien. Vrai s'il y en avait.
    @discardableResult
    func revokeLegacyPairings() -> Bool {
        guard defaults.object(forKey: Self.legacyPairedDevicesKey) != nil else { return false }
        defaults.removeObject(forKey: Self.legacyPairedDevicesKey)
        defaults.set(true, forKey: Self.legacyRevokedKey)
        defaults.set(true, forKey: Self.repairingNoticePendingKey)
        return true
    }

    /// Vrai une seule fois, après l'effacement des anciens appairages et tant
    /// qu'aucun téléphone n'a été appairé de nouveau : la fenêtre des notes le
    /// dit alors (sans ouvrir les Réglages). Les appels suivants rendent faux.
    func takeRepairingNotice() -> Bool {
        guard defaults.bool(forKey: Self.repairingNoticePendingKey) else { return false }
        defaults.removeObject(forKey: Self.repairingNoticePendingKey)
        return needsRepairingNotice
    }

    /// Texte de l'avis, montré une fois dans la fenêtre des notes.
    static let repairingNotice = "La synchro Wi-Fi est maintenant chiffrée : l'ancien appairage du téléphone a été effacé. Appairez-le de nouveau dans Réglages › Synchronisation › Réseau local."

    /// Des appairages de l'ancien protocole ont été effacés et aucun téléphone
    /// n'a encore été appairé de nouveau : les réglages le disent.
    var needsRepairingNotice: Bool {
        defaults.bool(forKey: Self.legacyRevokedKey) && pairedDevices.isEmpty
    }

    // MARK: Identité du Mac

    /// Identifiant public de ce Mac (annonce Bonjour, appairage). Ce n'est pas
    /// un secret : ce qui authentifie le Mac, c'est la clé d'appairage.
    var serverId: String {
        lock.lock(); defer { lock.unlock() }
        return lockedServerId()
    }

    private func lockedServerId() -> String {
        if let stored = defaults.string(forKey: Self.serverIdKey), LANCrypto.data(hex: stored)?.count == 16 {
            return stored
        }
        let created = LANCrypto.hex(LANCrypto.randomBytes(16))
        defaults.set(created, forKey: Self.serverIdKey)
        return created
    }

    // MARK: Code

    /// Nouveau code (remplace le précédent), sous sa forme canonique de 16
    /// caractères ; `LANPairingCode.display` le découpe pour l'affichage.
    @discardableResult
    func beginPairing(now: Date = Date()) -> String {
        beginPairing(code: LANPairingCode.random(), now: now)
    }

    /// Le code est toujours tiré au hasard ; seuls les tests en imposent un.
    @discardableResult
    func beginPairing(code newCode: String, now: Date) -> String {
        let newKey = LANCrypto.codeKey(code: newCode)
        lock.lock(); defer { lock.unlock() }
        code = newCode
        codeKey = newKey
        expiresAt = now.addingTimeInterval(Self.codeLifetime)
        attempts = 0
        keychainRefusedPairing = false
        codeCancelledAfterAttempts = false
        return newCode
    }

    /// Ce que les réglages montrent du code : le code tant qu'il vaut, sa fin,
    /// les essais faux déjà faits, et s'il a été annulé après trop d'essais.
    struct CodeStatus: Equatable {
        var code: String?
        var expiresAt: Date?
        var failedAttempts = 0
        var cancelledAfterTooManyAttempts = false

        var remainingAttempts: Int { max(0, LANPairing.maxAttempts - failedAttempts) }
    }

    func codeStatus(now: Date = Date()) -> CodeStatus {
        lock.lock(); defer { lock.unlock() }
        guard code != nil, now < expiresAt else {
            return CodeStatus(cancelledAfterTooManyAttempts: codeCancelledAfterAttempts)
        }
        return CodeStatus(code: code, expiresAt: expiresAt, failedAttempts: attempts)
    }

    /// Le trousseau a refusé les clés d'appairage au dernier essai (ouverture
    /// d'une session par un téléphone, démarrage) : les téléphones ne peuvent
    /// plus se connecter. Les réglages le disent, avec « Réessayer ».
    var keychainUnavailable: Bool {
        lock.lock(); defer { lock.unlock() }
        return keychainFailed
    }

    private func setKeychainFailed(_ failed: Bool) {
        lock.lock(); defer { lock.unlock() }
        keychainFailed = failed
    }

    /// Le dernier appairage a échoué parce que le trousseau a refusé la clé
    /// (le code est consommé, rien n'est enregistré) ; jusqu'au prochain code.
    var pairingRefusedByKeychain: Bool {
        lock.lock(); defer { lock.unlock() }
        return keychainRefusedPairing
    }

    func cancelPairing() {
        lock.lock(); defer { lock.unlock() }
        clearCode()
    }

    /// Le code en cours, tant qu'il est valable.
    var activeCode: String? { activeCode(now: Date()) }

    func activeCode(now: Date) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard now < expiresAt else { return nil }
        return code
    }

    /// Retire le code ; l'avis « Code annulé » ne vaut que pour ce code (un
    /// arrêt de la synchro Wi-Fi l'efface aussi). Après trop d'essais faux,
    /// `complete` le remet juste après.
    private func clearCode() {
        code = nil
        codeKey = nil
        attempts = 0
        expiresAt = .distantPast
        codeCancelledAfterAttempts = false
    }

    // MARK: Téléphones

    var pairedDevices: [LANPairedDevice] {
        lock.lock(); defer { lock.unlock() }
        return devices
    }

    func isPaired(_ deviceId: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return devices.contains { $0.deviceId == deviceId }
    }

    /// Clé d'appairage d'un téléphone appairé ; nil s'il ne l'est pas (ou plus).
    /// Lève une erreur si le trousseau est inaccessible.
    func pairKey(for deviceId: String, now: Date = Date()) throws -> Data? {
        guard isPaired(deviceId) else { return nil }
        keyLock.lock(); defer { keyLock.unlock() }
        return try loadedKeys(now: now)[deviceId]
    }

    /// Lit les clés du trousseau maintenant, à un moment choisi (démarrage du
    /// serveur, appairage) : si macOS doit poser une question, ce n'est pas au
    /// gré d'une requête venue du réseau.
    func preloadKeys(now: Date = Date()) {
        keyLock.lock(); defer { keyLock.unlock() }
        _ = try? loadedKeys(byUser: true, now: now)
    }

    /// À appeler avec `keyLock` tenu. Une requête anonyme porte l'identifiant
    /// (public) d'un téléphone appairé et arrive jusqu'ici : après un échec,
    /// elle ne relance pas le trousseau avant `keychainRetryDelay`.
    private func loadedKeys(byUser: Bool = false, now: Date = Date()) throws -> [String: Data] {
        if let keys { return keys }
        if !byUser, let keysFailedAt, now.timeIntervalSince(keysFailedAt) < Self.keychainRetryDelay,
           now.timeIntervalSince(keysFailedAt) >= 0 {
            throw KeychainServiceError.osStatus(errSecInteractionNotAllowed)
        }
        do {
            let loaded = try keyStore.loadKeys()
            keys = loaded
            keysFailedAt = nil
            setKeychainFailed(false)
            return loaded
        } catch {
            keysFailedAt = now
            setKeychainFailed(true)
            throw error
        }
    }

    private func storeDevices() {
        if let data = try? JSONEncoder().encode(devices) { defaults.set(data, forKey: Self.pairedDevicesKey) }
    }

    /// Nom d'appareil affichable : 1 à 100 caractères, sans caractère de contrôle.
    static func isValidDeviceName(_ name: String) -> Bool {
        let scalars = name.unicodeScalars
        guard (1...maxDeviceNameLength).contains(scalars.count) else { return false }
        return scalars.allSatisfy { $0.value >= 0x20 && !(0x7F...0x9F).contains($0.value) }
    }

    /// Vérifie que le téléphone connaît le code (étiquette de la demande) et,
    /// si oui, termine l'échange de clés : le téléphone est enregistré et la
    /// réponse lui prouve que ce Mac connaît le code lui aussi.
    func complete(_ request: LANPairRequest, serverName: String, now: Date = Date(), entropy: LANEntropy = LANEntropy()) -> LANPairOutcome {
        let transcript = LANCrypto.pairTranscript(deviceId: request.deviceId, deviceName: request.deviceName,
                                                  clientKey: request.clientKey, clientNonce: request.clientNonce)

        // 1. Le code : vérifié et consommé d'un seul geste.
        lock.lock()
        guard let codeKey, now < expiresAt, attempts < Self.maxAttempts else {
            lock.unlock()
            return .refused
        }
        guard LANCrypto.isValid(tag: request.tag, key: LANCrypto.pairRequestTagKey(codeKey: codeKey), transcript) else {
            attempts += 1
            if attempts >= Self.maxAttempts {
                clearCode()
                codeCancelledAfterAttempts = true
            }
            lock.unlock()
            return .refused
        }
        // Il a servi : il ne servira plus, que la suite réussisse ou non.
        clearCode()
        let serverId = lockedServerId()
        lock.unlock()

        // 2. L'échange de clés.
        let ephemeral = entropy.ephemeralKey()
        guard let secret = try? LANCrypto.sharedSecret(ephemeral, peerPublicKey: request.clientKey) else { return .invalidKey }
        let serverKey = ephemeral.publicKey.x963Representation
        let serverNonce = entropy.bytes(LANProtocol.nonceLength)
        let accept = LANCrypto.pairAcceptTranscript(request: transcript, serverKey: serverKey, serverNonce: serverNonce,
                                                    serverId: serverId, serverName: serverName)
        let derived = LANCrypto.pairKeys(sharedSecret: secret, codeKey: codeKey, acceptTranscript: accept)

        // 3. La clé dans le trousseau, puis le téléphone dans la liste.
        keyLock.lock()
        do {
            // Appairage voulu par l'utilisateur (il vient de donner le code) : le trousseau est sollicité.
            var updated = try loadedKeys(byUser: true, now: now)
            updated[request.deviceId] = derived.pairKey
            try keyStore.saveKeys(updated)
            keys = updated
            keyLock.unlock()
        } catch {
            keyLock.unlock()
            lock.lock()
            keychainRefusedPairing = true
            lock.unlock()
            return .storageFailed
        }
        lock.lock()
        keychainRefusedPairing = false
        devices.removeAll { $0.deviceId == request.deviceId }
        devices.append(LANPairedDevice(deviceId: request.deviceId, name: request.deviceName, pairedAt: now))
        storeDevices()
        defaults.removeObject(forKey: Self.legacyRevokedKey)
        defaults.removeObject(forKey: Self.repairingNoticePendingKey)
        lock.unlock()

        return .accepted(LANPairResponse(serverKey: serverKey, serverNonce: serverNonce, serverId: serverId,
                                         serverName: serverName, tag: LANCrypto.hmac(key: derived.confirmKey, accept)))
    }

    /// Retire un téléphone : il ne peut plus ouvrir de session, et sa clé est
    /// effacée du trousseau. Le retrait vaut même si le trousseau est inaccessible.
    func unpair(deviceId: String) {
        lock.lock()
        devices.removeAll { $0.deviceId == deviceId }
        storeDevices()
        lock.unlock()

        // La clé : tout de suite si le trousseau est déjà lu et libre. Sinon en
        // arrière-plan — une question du trousseau est peut-être en attente, et
        // ce fil (celui des réglages) ne doit jamais l'attendre. Le retrait de
        // la liste, ci-dessus, suffit à révoquer le téléphone.
        if keyLock.try() {
            let loaded = keys != nil
            if loaded { removeKey(of: deviceId) }
            keyLock.unlock()
            if loaded { return }
        }
        DispatchQueue.global(qos: .utility).async { [self] in
            keyLock.lock(); defer { keyLock.unlock() }
            removeKey(of: deviceId)
        }
    }

    /// À appeler avec `keyLock` tenu.
    private func removeKey(of deviceId: String) {
        if var updated = try? loadedKeys(byUser: true), updated.removeValue(forKey: deviceId) != nil {
            try? keyStore.saveKeys(updated)
            keys = updated
        }
    }
}

// MARK: - Sessions

/// Sessions ouvertes, en mémoire seulement : elles disparaissent à l'arrêt du
/// serveur et au bout de dix minutes. Le compteur de chaque session ne fait que
/// croître : une requête rejouée est refusée.
final class LANSessionStore {
    static let lifetime: TimeInterval = 10 * 60
    static let maxSessionsPerDevice = 4
    static let maxSessions = 32

    struct Session: Equatable {
        let id: Data
        let deviceId: String
        let keys: LANSessionKeys
        let createdAt: Date
        /// Étiquette de la demande d'ouverture : la même demande ne sert pas deux fois.
        let helloTag: Data
        var lastCounter: UInt64 = 0
    }

    private let lock = NSLock()
    private var sessions: [Data: Session] = [:]

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return sessions.count
    }

    /// Cette demande d'ouverture a-t-elle déjà donné une session encore en vie ?
    func hasSeen(helloTag: Data, deviceId: String, now: Date) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return sessions.values.contains {
            $0.deviceId == deviceId && $0.helloTag == helloTag && now.timeIntervalSince($0.createdAt) < Self.lifetime
        }
    }

    func isOpen(_ sessionId: Data, now: Date) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let session = sessions[sessionId] else { return false }
        return now.timeIntervalSince(session.createdAt) < Self.lifetime
    }

    /// Faux : la même demande d'ouverture a déjà servi (rejeu) ; rien n'est créé.
    @discardableResult
    func open(id: Data, deviceId: String, keys: LANSessionKeys, helloTag: Data, now: Date) -> Bool {
        lock.lock(); defer { lock.unlock() }
        sessions = sessions.filter { now.timeIntervalSince($0.value.createdAt) < Self.lifetime }
        guard !sessions.values.contains(where: { $0.deviceId == deviceId && $0.helloTag == helloTag }) else { return false }

        // Place à faire : par téléphone, puis au total. Les sessions jamais
        // utilisées partent d'abord — c'est tout ce que laisse le rejeu d'une
        // ancienne ouverture, qui ne doit pas chasser une session qui sert.
        func evict(from candidates: [Session], keeping limit: Int) {
            let ordered = candidates.sorted {
                ($0.lastCounter == 0 ? 0 : 1, $0.createdAt) < ($1.lastCounter == 0 ? 0 : 1, $1.createdAt)
            }
            for old in ordered.prefix(max(0, candidates.count - limit)) { sessions[old.id] = nil }
        }
        evict(from: sessions.values.filter { $0.deviceId == deviceId }, keeping: Self.maxSessionsPerDevice - 1)
        evict(from: Array(sessions.values), keeping: Self.maxSessions - 1)
        sessions[id] = Session(id: id, deviceId: deviceId, keys: keys, createdAt: now, helloTag: helloTag)
        return true
    }

    /// Déchiffre une requête. Nil : session inconnue ou expirée, compteur déjà
    /// vu (rejeu), ou contenu qui ne s'authentifie pas. Le compteur n'avance
    /// que pour une requête authentique.
    func openRequest(sessionId: Data, counter: UInt64, sealed: Data, now: Date) -> (session: Session, plaintext: Data)? {
        lock.lock(); defer { lock.unlock() }
        guard var session = sessions[sessionId] else { return nil }
        guard now.timeIntervalSince(session.createdAt) < Self.lifetime else {
            sessions[sessionId] = nil
            return nil
        }
        guard counter > session.lastCounter, counter <= LANProtocol.maxCounter else { return nil }
        guard let plaintext = try? LANCrypto.open(sealed, key: session.keys.clientToServer, counter: counter,
                                                  aad: LANCrypto.requestAAD(sessionId: sessionId, counter: counter)) else { return nil }
        session.lastCounter = counter
        sessions[sessionId] = session
        return (session, plaintext)
    }

    func removeAll(deviceId: String) {
        lock.lock(); defer { lock.unlock() }
        sessions = sessions.filter { $0.value.deviceId != deviceId }
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        sessions.removeAll()
    }
}

// MARK: - Routage

/// Accès aux notes, abstrait pour les tests (la vraie implémentation passe par GRDB).
protocol LANNoteStore {
    func allNotes() -> [CloudNoteDTO]
    /// Fusionne une note reçue et retourne la version qui fait autorité ; nil
    /// si ce Mac n'a pas pu l'enregistrer (le téléphone la compte refusée).
    func merge(incoming: CloudNoteDTO, now: Date) -> CloudNoteDTO?
    /// Comme `merge`, et dit si la base a été écrite (la version reçue l'a
    /// emporté). Par défaut : écrite si la version gardée est la version reçue.
    func mergeReportingWrite(incoming: CloudNoteDTO, now: Date) -> LANMergeOutcome?
}

/// Ce que le Mac a fait d'une note reçue.
struct LANMergeOutcome: Equatable {
    /// La version qui fait autorité, renvoyée au téléphone.
    let stored: CloudNoteDTO
    /// La base du Mac a changé : la fenêtre se recharge.
    let written: Bool
}

extension LANNoteStore {
    func mergeReportingWrite(incoming: CloudNoteDTO, now: Date) -> LANMergeOutcome? {
        merge(incoming: incoming, now: now).map { LANMergeOutcome(stored: $0, written: $0 == incoming) }
    }
}

/// Règle des 30 jours de la synchro Nextcloud, appliquée aussi au Wi-Fi : une
/// suppression plus ancienne n'est plus échangée (l'autre côté l'a peut-être
/// déjà purgée ; la renvoyer la ferait revenir à chaque passe).
enum LANTombstones {
    static func isExpired(_ note: CloudNoteDTO, now: Date) -> Bool {
        guard note.isDeleted, let deletedAt = note.deletedAt else { return false }
        let cutoff = Calendar.current.date(byAdding: .day, value: -SyncEngine.tombstoneRetentionDays, to: now) ?? now
        return deletedAt < cutoff
    }
}

struct LANDatabaseNoteStore: LANNoteStore {
    /// Dossier des pièces jointes (un dossier temporaire dans les tests).
    var attachmentsRoot: URL = NoteAttachments.rootDirectory

    func allNotes() -> [CloudNoteDTO] {
        let now = Date()
        return Note.fetchAllIncludingDeleted().filter { NoteIdentifier.isValidUUID($0.uuid) }.map(CloudNoteDTO.init(note:))
            .filter { !LANTombstones.isExpired($0, now: now) }
    }

    /// Lecture de la ligne et écriture du gagnant en une seule transaction
    /// (`Note.mergeFromSync`) : ni relecture de toute la table à chaque note,
    /// ni modification faite ici entre-temps remplacée par une version plus ancienne.
    func merge(incoming: CloudNoteDTO, now: Date) -> CloudNoteDTO? {
        mergeReportingWrite(incoming: incoming, now: now)?.stored
    }

    func mergeReportingWrite(incoming: CloudNoteDTO, now: Date) -> LANMergeOutcome? {
        // Suppression expirée d'une note que ce Mac n'a pas (ou plus) : rien à garder.
        if LANTombstones.isExpired(incoming, now: now), Note.fetchByUUID(incoming.uuid) == nil {
            return LANMergeOutcome(stored: incoming, written: false)
        }
        guard let result = Note.mergeFromSync(incoming, lastSyncedAt: now) else { return nil }
        if result.deletedHere {
            // Supprimée sur le téléphone : ses pièces jointes ne restent pas sur
            // ce disque (après la note vocale qui s'y enregistre peut-être).
            NoteAttachments.Recordings.removeAfterSyncDeletion(noteUUID: incoming.uuid, root: attachmentsRoot)
        }
        if result.written {
            // Ce qui arrive par le Wi-Fi part aussi vers Nextcloud, sans attendre l'intervalle.
            DispatchQueue.main.async { SyncEngine.shared.notifyLocalChange() }
        }
        return LANMergeOutcome(stored: result.stored, written: result.written)
    }
}

/// Table de routage du serveur. Pure : pas de réseau ici.
///
/// Dehors, en clair : `/v2/pair`, `/v2/session`, `/v2/call/<session>/<compteur>`
/// (et `/v2/info`). Dedans, une fois la requête déchiffrée : `GET /notes` et
/// `PUT /notes/<uuid>` (`handleInner`).
struct LANSyncRouter {
    let pairing: LANPairing
    let sessions: LANSessionStore
    let store: LANNoteStore
    let serverName: String
    var now: () -> Date = { Date() }
    var entropy = LANEntropy()
    /// Appelé quand une note reçue a changé la base du Mac : la fenêtre et
    /// les rappels doivent se recharger (`LANSyncServer` regroupe les appels).
    var onNotesChanged: (() -> Void)?

    func handle(_ request: LANRequest) -> LANResponse {
        let path = request.path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? request.path

        // Protocole 1 (en clair) : plus aucune route, quel que soit le jeton présenté.
        if path.hasPrefix("/v1/") { return .error(410, "obsolete") }

        switch (request.method, path) {
        case ("GET", "/v2/info"):
            return .json(200, ["protocol": LANProtocol.version])
        case ("POST", "/v2/pair"):
            return pair(request.body)
        case ("POST", "/v2/session"):
            return openSession(request.body)
        case ("POST", _) where path.hasPrefix(LANHTTP.sealedPathPrefix):
            return call(path: path, sealed: request.body)
        default:
            return .error(404, "not-found")
        }
    }

    // MARK: Appairage

    private func pair(_ body: Data) -> LANResponse {
        guard let object = Self.object(body) else { return .error(400, "invalid") }
        guard (object["v"] as? Int) == LANProtocol.version else { return .error(400, "version") }
        guard let deviceId = object["deviceId"] as? String, NoteIdentifier.isValidUUID(deviceId),
              let deviceName = object["deviceName"] as? String, LANPairing.isValidDeviceName(deviceName),
              let clientKey = Self.bytes(object["clientKey"], count: LANProtocol.publicKeyLength),
              let clientNonce = Self.bytes(object["clientNonce"], count: LANProtocol.nonceLength),
              let tag = Self.bytes(object["tag"], count: LANProtocol.tagLength) else {
            return .error(400, "invalid")
        }
        let request = LANPairRequest(deviceId: deviceId, deviceName: deviceName, clientKey: clientKey, clientNonce: clientNonce, tag: tag)
        switch pairing.complete(request, serverName: serverName, now: now(), entropy: entropy) {
        case let .accepted(response):
            // Un nouvel appairage remplace l'ancien : ses sessions tombent.
            sessions.removeAll(deviceId: deviceId)
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .alphaNoteLANPairingDidChange, object: nil)
            }
            return .json(200, [
                "serverKey": response.serverKey.base64EncodedString(),
                "serverNonce": response.serverNonce.base64EncodedString(),
                "serverId": response.serverId,
                "serverName": response.serverName,
                "tag": response.tag.base64EncodedString()
            ])
        case .refused:
            // Code faux, expiré ou annulé : les réglages le disent (essais restants).
            Self.postPairingChange()
            return .error(403, "code")
        case .invalidKey:
            return .error(400, "invalid")
        case .storageFailed:
            // Les réglages le disent aussi, pas seulement le téléphone.
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .alphaNoteLANPairingDidChange, object: nil)
            }
            return .error(503, "storage")
        }
    }

    static func postPairingChange() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .alphaNoteLANPairingDidChange, object: nil)
        }
    }

    // MARK: Session

    private func openSession(_ body: Data) -> LANResponse {
        guard let object = Self.object(body) else { return .error(400, "invalid") }
        guard (object["v"] as? Int) == LANProtocol.version else { return .error(400, "version") }
        guard let deviceId = object["deviceId"] as? String, NoteIdentifier.isValidUUID(deviceId),
              let clientKey = Self.bytes(object["clientKey"], count: LANProtocol.publicKeyLength),
              let clientNonce = Self.bytes(object["clientNonce"], count: LANProtocol.nonceLength),
              let tag = Self.bytes(object["tag"], count: LANProtocol.tagLength) else {
            return .error(400, "invalid")
        }

        let pairKey: Data
        do {
            // Téléphone inconnu et preuve fausse donnent la même réponse.
            guard let stored = try pairing.pairKey(for: deviceId, now: now()) else { return .error(401, "unpaired") }
            pairKey = stored
        } catch {
            // Le trousseau refuse les clés : les réglages le disent, avec « Réessayer ».
            Self.postPairingChange()
            return .error(503, "storage")
        }

        let hello = LANCrypto.sessionTranscript(deviceId: deviceId, clientKey: clientKey, clientNonce: clientNonce)
        guard LANCrypto.isValid(tag: tag, key: LANCrypto.sessionHelloTagKey(pairKey: pairKey), hello) else {
            return .error(401, "unpaired")
        }
        // Une ouverture captée puis rejouée : elle ne donnerait qu'une session
        // inutilisable, mais elle prendrait une place. Refusée.
        guard !sessions.hasSeen(helloTag: tag, deviceId: deviceId, now: now()) else { return .error(409, "replay") }

        let ephemeral = entropy.ephemeralKey()
        guard let secret = try? LANCrypto.sharedSecret(ephemeral, peerPublicKey: clientKey) else { return .error(400, "invalid") }
        let serverKey = ephemeral.publicKey.x963Representation
        let sessionId = entropy.bytes(LANProtocol.sessionIdLength)
        let accept = LANCrypto.sessionAcceptTranscript(hello: hello, serverKey: serverKey, sessionId: sessionId)
        let keys = LANCrypto.sessionKeys(sharedSecret: secret, pairKey: pairKey, acceptTranscript: accept)
        guard sessions.open(id: sessionId, deviceId: deviceId, keys: keys, helloTag: tag, now: now()) else {
            return .error(409, "replay")
        }

        return .json(200, [
            "serverKey": serverKey.base64EncodedString(),
            "sessionId": LANCrypto.hex(sessionId),
            "tag": LANCrypto.hmac(key: keys.confirm, accept).base64EncodedString()
        ])
    }

    // MARK: Requête chiffrée

    /// `/v2/call/<session>/<compteur>` → la session et le compteur visés.
    static func callTarget(path rawPath: String) -> (sessionId: Data, counter: UInt64)? {
        let path = rawPath.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? rawPath
        guard path.hasPrefix(LANHTTP.sealedPathPrefix) else { return nil }
        let parts = path.dropFirst(LANHTTP.sealedPathPrefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let sessionId = LANCrypto.data(hex: String(parts[0])), sessionId.count == LANProtocol.sessionIdLength,
              let counter = counter(String(parts[1])) else { return nil }
        return (sessionId, counter)
    }

    private func call(path: String, sealed: Data) -> LANResponse {
        guard let (sessionId, counter) = Self.callTarget(path: path) else { return .error(400, "invalid") }
        guard let (session, plaintext) = sessions.openRequest(sessionId: sessionId, counter: counter, sealed: sealed, now: now()) else {
            return .error(401, "session")
        }
        // Téléphone retiré depuis l'ouverture de la session : elle ne vaut plus rien.
        guard pairing.isPaired(session.deviceId) else {
            sessions.removeAll(deviceId: session.deviceId)
            return .error(401, "session")
        }

        let inner: (status: Int, body: Data)
        if let request = LANCrypto.decodeRequest(plaintext) {
            inner = handleInner(method: request.method, path: request.path, body: request.body)
        } else {
            inner = Self.innerError(400, "requête invalide")
        }
        guard let response = try? LANCrypto.seal(LANCrypto.encodeResponse(status: inner.status, body: inner.body),
                                                 key: session.keys.serverToClient, counter: counter,
                                                 aad: LANCrypto.responseAAD(sessionId: sessionId, counter: counter)) else {
            return .error(500, "seal")
        }
        return .sealed(response)
    }

    /// Les routes des notes, atteintes seulement par une requête déchiffrée et
    /// authentifiée d'un téléphone appairé.
    func handleInner(method: String, path: String, body: Data) -> (status: Int, body: Data) {
        switch (method, path) {
        case ("GET", "/notes"):
            // Filet de sécurité : une note sécurisée dont le texte n'est pas
            // chiffré ne quitte jamais ce Mac, quel que soit le chemin qui l'a écrite.
            let notes = store.allNotes().filter { !$0.exposesVaultText }
            guard let data = try? Self.encoder.encode(notes) else { return Self.innerError(500, "encodage") }
            return (200, data)

        case ("PUT", _) where path.hasPrefix("/notes/"):
            let uuid = String(path.dropFirst("/notes/".count))
            // L'UUID devient un nom de dossier sur ce Mac : `NoteIdentifier`.
            guard body.count <= LANHTTP.maxNoteBytes, NoteIdentifier.isValidUUID(uuid),
                  let incoming = try? Self.decoder.decode(CloudNoteDTO.self, from: body), incoming.uuid == uuid else {
                return Self.innerError(400, "note invalide")
            }
            // Pas enregistrée ici (base pleine, verrouillée…) : le téléphone la compte refusée.
            guard let outcome = store.mergeReportingWrite(incoming: incoming, now: now()) else {
                return Self.innerError(503, "enregistrement impossible")
            }
            // Le Mac a écrit la version du téléphone (note nouvelle ou plus
            // récente) : sa base a changé. Il avait déjà la même, ou mieux : rien à recharger.
            if outcome.written { onNotesChanged?() }
            let winner = outcome.stored
            // Sa version à lui l'emporte, mais son texte sécurisé n'est pas chiffré : elle ne part pas.
            if winner != incoming, winner.exposesVaultText { return Self.innerError(503, "enregistrement impossible") }
            guard let data = try? Self.encoder.encode(winner) else { return Self.innerError(500, "encodage") }
            return (200, data)

        default:
            return Self.innerError(404, "introuvable")
        }
    }

    private static func innerError(_ status: Int, _ message: String) -> (status: Int, body: Data) {
        (status, (try? JSONSerialization.data(withJSONObject: ["error": message])) ?? Data())
    }

    // MARK: Lecture des champs

    private static func object(_ body: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    }

    /// Champ binaire en base64, de longueur exacte.
    private static func bytes(_ value: Any?, count: Int) -> Data? {
        guard let text = value as? String, text.utf8.count <= 4 * count, let data = Data(base64Encoded: text), data.count == count else { return nil }
        return data
    }

    /// Compteur de requête : décimal, de 1 à `LANProtocol.maxCounter`.
    private static func counter(_ text: String) -> UInt64? {
        guard !text.isEmpty, text.utf8.count <= 10, text.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = UInt64(text), value >= 1, value <= LANProtocol.maxCounter else { return nil }
        return value
    }

    /// Même format de note que la synchro Nextcloud (dates ISO 8601 à la milliseconde).
    static var encoder: JSONEncoder { CloudJSONCoder.makeEncoder() }
    static var decoder: JSONDecoder { CloudJSONCoder.makeDecoder() }
}

// MARK: - Serveur réseau

/// Écoute sur le réseau local et annonce le service. Démarré seulement si
/// l'utilisateur l'a activé.
final class LANSyncServer {
    static let shared = LANSyncServer(pairing: LANPairing(), store: LANDatabaseNoteStore())
    static let enabledKey = "lanSyncEnabled"
    static let serviceType = "_alphanote._tcp"
    /// Connexions simultanées. Une de plus ferme la plus ancienne : des
    /// connexions laissées ouvertes sans rien envoyer ne bloquent pas le
    /// téléphone, dont la requête dure une fraction de seconde.
    static let maxConnections = 8

    let pairing: LANPairing
    let sessions = LANSessionStore()
    private let store: LANNoteStore
    private let serverName: String
    private var listener: NWListener?
    /// Connexions ouvertes, de la plus ancienne à la plus récente (file du serveur).
    private var connections: [NWConnection] = []
    private let queue = DispatchQueue(label: "be.cobaltfilms.alphanote.lan-sync")

    /// Durée de vie d'une connexion (une requête, une réponse) : passé ce
    /// délai, elle est fermée où qu'elle en soit.
    var connectionDeadline: TimeInterval = 30

    /// Appelé (sur la file du serveur) quand l'écoute est prête, avec le port.
    var onReady: ((UInt16) -> Void)?

    /// État de l'écoute, montré sous l'interrupteur des réglages.
    enum Status: Equatable {
        case stopped
        case starting
        /// Annoncée sur le réseau local.
        case ready(port: UInt16)
        /// Pas de réseau utilisable pour l'instant (ou accès au réseau local
        /// refusé) : le système réessaie de lui-même.
        case waiting(String)
        /// L'écoute a échoué : nouvel essai après `retryDelay`.
        case failed(String)
    }

    private let statusLock = NSLock()
    private var currentStatus: Status = .stopped
    var status: Status {
        statusLock.lock(); defer { statusLock.unlock() }
        return currentStatus
    }

    /// Appelé (sur la file du serveur) à chaque changement d'état ; les
    /// réglages reçoivent aussi `.alphaNoteLANServerStatusDidChange`.
    var onStatusChange: ((Status) -> Void)?

    /// Après un échec de l'écoute, délai avant un nouvel essai (une écoute
    /// échouée ne repart pas : une nouvelle est créée).
    var retryDelay: TimeInterval = 30
    /// Activée par l'utilisateur (entre `start` et `stop`) : les nouveaux essais n'ont lieu que dans ce cas.
    private var wanted = false
    private var startOptions = (advertise: true, loopbackOnly: false, port: NWEndpoint.Port.any)

    /// Notes reçues : `.alphaNoteDidSync` est posté (fil principal) une fois
    /// par rafale, `notesChangedDelay` après la dernière note qui a changé la
    /// base (une première synchro de milliers de notes ne recharge pas la
    /// fenêtre à chaque note), et au plus tard `notesChangedMaxDelay` après
    /// la première : pendant une longue passe, la fenêtre ne reste pas sur
    /// d'anciennes copies (qu'une frappe réécrirait).
    var notesChangedDelay: TimeInterval = 0.3
    var notesChangedMaxDelay: TimeInterval = 5
    private var notesChangedNotice: DispatchWorkItem?
    private var notesChangedPendingSince: DispatchTime?

    init(pairing: LANPairing, store: LANNoteStore, serverName: String = Host.current().localizedName ?? "AlphaNote") {
        self.pairing = pairing
        self.store = store
        self.serverName = serverName
    }

    var isRunning: Bool { listener != nil }

    /// Réglages de l'écoute : TCP, connexions du lien local seulement (rien de
    /// routé depuis un autre réseau), jamais par le réseau cellulaire.
    static func parameters(loopbackOnly: Bool = false, port: NWEndpoint.Port = .any) -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.acceptLocalOnly = true
        parameters.prohibitedInterfaceTypes = [.cellular]
        if loopbackOnly {
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        }
        return parameters
    }

    /// `advertise`, `loopbackOnly` et `port` ne changent que pour les tests
    /// (écoute sur 127.0.0.1, sans annonce Bonjour, sur un port imposé).
    func start(advertise: Bool = true, loopbackOnly: Bool = false, port: NWEndpoint.Port = .any) {
        // Base de secours en mémoire : les téléphones ne synchronisent pas avec elle.
        guard listener == nil, !wanted, !DatabaseManager.shared.isTemporary else { return }
        wanted = true
        startOptions = (advertise, loopbackOnly, port)
        // Le trousseau est lu maintenant, hors du fil principal : s'il doit poser
        // une question, c'est à l'activation, pas à l'arrivée d'une requête.
        // Une fois seulement : les nouveaux essais de l'écoute ne le redemandent pas.
        queue.async { [pairing] in pairing.preloadKeys() }
        startListener()
    }

    /// Crée et démarre une écoute (à l'activation, et après un échec).
    private func startListener() {
        setStatus(.starting)
        do {
            let listener = try NWListener(using: Self.parameters(loopbackOnly: startOptions.loopbackOnly, port: startOptions.port))
            if startOptions.advertise {
                var txt = NWTXTRecord()
                txt["v"] = String(LANProtocol.version)
                txt["id"] = pairing.serverId
                listener.service = NWListener.Service(name: serverName, type: Self.serviceType, txtRecord: txt)
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener else { return }
                switch state {
                case .ready:
                    let port = listener.port?.rawValue ?? 0
                    self.setStatus(.ready(port: port))
                    self.onReady?(port)
                case let .waiting(error):
                    self.setStatus(.waiting(Self.describe(error)))
                case let .failed(error):
                    self.listenerFailed(listener, error: error)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            listener = nil
            setStatus(.failed(Self.describe(error)))
            scheduleRetry()
        }
    }

    /// Sur la file du serveur. Une écoute échouée ne repart pas : elle est
    /// fermée, et une nouvelle est créée après `retryDelay`, tant que
    /// l'utilisateur n'a pas désactivé la synchro.
    private func listenerFailed(_ failed: NWListener, error: NWError) {
        failed.cancel()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.listener === failed else { return }
            self.listener = nil
            self.setStatus(.failed(Self.describe(error)))
            self.scheduleRetry()
        }
    }

    private func scheduleRetry() {
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay) { [weak self] in
            guard let self, self.wanted, self.listener == nil else { return }
            self.startListener()
        }
    }

    private func setStatus(_ status: Status) {
        statusLock.lock()
        let changed = currentStatus != status
        currentStatus = status
        statusLock.unlock()
        guard changed else { return }
        onStatusChange?(status)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .alphaNoteLANServerStatusDidChange, object: self)
        }
    }

    private static func describe(_ error: Error) -> String {
        if case let .posix(code) = error as? NWError {
            switch code {
            case .EADDRINUSE: return "le port est déjà pris"
            case .EACCES, .EPERM: return "accès au réseau local refusé"
            case .ENETDOWN, .ENETUNREACH: return "pas de réseau"
            default: break
            }
        }
        if case .dns = error as? NWError { return "annonce Bonjour refusée" }
        return (error as NSError).localizedDescription
    }

    func stop() {
        wanted = false
        listener?.cancel()
        listener = nil
        setStatus(.stopped)
        pairing.cancelPairing()
        sessions.removeAll()
        queue.async { [weak self] in
            guard let self else { return }
            let open = self.connections
            self.connections.removeAll()
            open.forEach { $0.cancel() }
        }
    }

    /// Nombre de connexions ouvertes (tests).
    var openConnectionCount: Int { queue.sync { connections.count } }

    /// Retire un téléphone : plus de session, plus de clé.
    func unpair(deviceId: String) {
        pairing.unpair(deviceId: deviceId)
        sessions.removeAll(deviceId: deviceId)
    }

    private var router: LANSyncRouter {
        var router = LANSyncRouter(pairing: pairing, sessions: sessions, store: store, serverName: serverName)
        router.onNotesChanged = { [weak self] in self?.notesChanged() }
        return router
    }

    /// Sur la file du serveur. Sans cet avis, la fenêtre garderait l'ancienne
    /// copie de la note et la réécrirait à la frappe suivante (NoteListView et
    /// ReminderScheduler écoutent `.alphaNoteDidSync`).
    private func notesChanged() {
        notesChangedNotice?.cancel()
        let now = DispatchTime.now()
        let firstChange = notesChangedPendingSince ?? now
        notesChangedPendingSince = firstChange
        let notice = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.notesChangedNotice = nil
            self.notesChangedPendingSince = nil
            DispatchQueue.main.async { NotificationCenter.default.post(name: .alphaNoteDidSync, object: self) }
        }
        notesChangedNotice = notice
        // Pas plus tard que `notesChangedMaxDelay` après la première note de la rafale.
        let deadline = min(now + notesChangedDelay, firstChange + notesChangedMaxDelay)
        queue.asyncAfter(deadline: deadline, execute: notice)
    }

    private func accept(_ connection: NWConnection) {
        while connections.count >= Self.maxConnections {
            connections.removeFirst().cancel()
        }
        connections.append(connection)
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let connection else { return }
            switch state {
            case .failed:
                connection.cancel()
            case .cancelled:
                self?.connections.removeAll { $0 === connection }
            default:
                break
            }
        }
        connection.start(queue: queue)
        // Une connexion qui traîne (requête jamais finie, réponse jamais lue) est fermée.
        queue.asyncAfter(deadline: .now() + connectionDeadline) { [weak connection] in connection?.cancel() }
        receive(connection, into: Inbound())
    }

    /// Ce qu'une connexion a envoyé jusqu'ici. Un seul tampon, jamais partagé :
    /// chaque paquet s'y ajoute sans recopier ce qui précède.
    private final class Inbound {
        var data = Data()
        var head: LANHTTP.Head?
    }

    private func receive(_ connection: NWConnection, into inbound: Inbound) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            if let data { inbound.data.append(data) }

            // Les en-têtes sont lus une fois ; le corps n'est accumulé que s'il est admis.
            if inbound.head == nil {
                switch LANHTTP.parseHead(inbound.data) {
                case .incomplete:
                    break
                case .invalid:
                    return self.send(.error(400, "invalid"), on: connection)
                case let .head(head):
                    if let refusal = self.refusal(for: head) { return self.send(refusal, on: connection) }
                    inbound.head = head
                }
            }
            if let head = inbound.head, inbound.data.count >= head.headerLength + head.contentLength {
                let request = LANHTTP.request(from: head, in: inbound.data)
                inbound.data = Data()
                return self.send(self.router.handle(request), on: connection)
            }
            if isComplete || error != nil {
                connection.cancel()
            } else {
                self.receive(connection, into: inbound)
            }
        }
    }

    /// Décidé sur les en-têtes, avant de lire le corps : sa taille est-elle
    /// admise ? Un gros corps n'est lu que pour une session ouverte ; sinon la
    /// réponse est celle d'une session inconnue.
    private func refusal(for head: LANHTTP.Head) -> LANResponse? {
        guard head.contentLength <= LANHTTP.bodyLimit(path: head.path) else { return .error(413, "too-large") }
        if head.contentLength > LANHTTP.maxPlainBodyBytes {
            guard let target = LANSyncRouter.callTarget(path: head.path), sessions.isOpen(target.sessionId, now: Date()) else {
                return .error(401, "session")
            }
        }
        return nil
    }

    private func send(_ response: LANResponse, on connection: NWConnection) {
        connection.send(content: LANHTTP.serialize(response), completion: .contentProcessed { _ in connection.cancel() })
    }
}
