import CommonCrypto
import CryptoKit
import Foundation

// Synchro Wi-Fi, protocole version 2 : la partie cryptographique.
//
// Tout est décrit dans docs/SYNC-LAN.md, et vérifié par des vecteurs partagés
// avec Android (docs/vectors/lan-sync-v2.json ; sync/LanCrypto.kt en face).
// Rien ici ne touche au réseau ni au disque : des fonctions pures, pour que les
// deux plateformes puissent être comparées octet par octet.
//
// Primitives (CryptoKit / CommonCrypto, rien d'autre) :
//   · ECDH sur P-256, clés éphémères, clé publique au format X9.63 (65 octets) ;
//   · HKDF-SHA256, HMAC-SHA256 ;
//   · AES-256-GCM, nonce = compteur, données associées = session + compteur ;
//   · PBKDF2-HMAC-SHA256 pour étirer le code d'appairage.

enum LANProtocol {
    static let version = 2
    static let name = "AlphaNote-LAN-v2"

    static let nonceLength = 16
    static let sessionIdLength = 16
    static let publicKeyLength = 65
    static let tagLength = 32
    static let keyLength = 32
    /// Un compteur de requête ne dépasse jamais cette valeur : bien avant la
    /// limite d'usage d'une clé AES-GCM.
    static let maxCounter: UInt64 = 1 << 32

    /// Étiquette de séparation de domaine : `AlphaNote-LAN-v2 <usage>`.
    static func label(_ purpose: String) -> Data {
        Data("\(name) \(purpose)".utf8)
    }

    /// Concaténation sans ambiguïté : chaque partie précédée de sa longueur
    /// (4 octets, gros-boutiste).
    static func frame(_ parts: [Data]) -> Data {
        var out = Data()
        for part in parts {
            out.append(u32(UInt32(part.count)))
            out.append(part)
        }
        return out
    }

    static func u32(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }

    static func u64(_ value: UInt64) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
}

// MARK: - Code d'appairage

/// Code affiché sur le Mac et saisi sur le téléphone : 80 bits aléatoires en
/// base32 de Crockford (16 caractères, sans I, L, O ni U), montrés par groupes
/// de quatre. À usage unique, valable quelques minutes.
enum LANPairingCode {
    static let length = 16
    static let byteCount = 10
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func random() -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "générateur aléatoire indisponible")
        return encode(Data(bytes))
    }

    /// 10 octets → 16 caractères (5 bits par caractère, gros-boutiste).
    static func encode(_ bytes: Data) -> String {
        precondition(bytes.count == byteCount)
        var out = ""
        var buffer: UInt32 = 0
        var bits = 0
        for byte in bytes {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                out.append(alphabet[Int((buffer >> UInt32(bits)) & 31)])
            }
            buffer &= (1 << UInt32(bits)) - 1
        }
        return out
    }

    /// Forme canonique d'une saisie : majuscules, sans espaces ni tirets,
    /// O lu 0, I et L lus 1. Nil si ce n'est pas un code.
    static func normalize(_ text: String) -> String? {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case " ", "-", "\u{00A0}", "\t", "\n", "\r": continue
            case "o", "O": out.append("0")
            case "i", "I", "l", "L": out.append("1")
            default:
                guard scalar.isASCII else { return nil }
                let upper = Character(String(scalar).uppercased())
                guard alphabet.contains(upper) else { return nil }
                out.append(upper)
            }
        }
        return out.count == length ? out : nil
    }

    /// `XXXX-XXXX-XXXX-XXXX`
    static func display(_ code: String) -> String {
        stride(from: 0, to: code.count, by: 4).map { offset -> String in
            let start = code.index(code.startIndex, offsetBy: offset)
            let end = code.index(start, offsetBy: min(4, code.count - offset))
            return String(code[start..<end])
        }.joined(separator: "-")
    }
}

// MARK: - Clés de session

struct LANSessionKeys: Equatable {
    /// Téléphone → Mac.
    let clientToServer: Data
    /// Mac → téléphone.
    let serverToClient: Data
    /// Preuve, dans la réponse d'ouverture, que le Mac connaît la clé d'appairage.
    let confirm: Data
}

// MARK: - Primitives et dérivations

enum LANCrypto {
    enum Failure: Error, Equatable {
        case invalidPublicKey
        case authentication
        case malformed
    }

    static let codeIterations = 100_000

    // MARK: Primitives

    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "générateur aléatoire indisponible")
        return Data(bytes)
    }

    static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    static func hmac(key: Data, _ message: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key)))
    }

    /// Comparaison en temps constant.
    static func isValid(tag: Data, key: Data, _ message: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(tag, authenticating: message, using: SymmetricKey(data: key))
    }

    static func hkdf(ikm: Data, salt: Data, info: Data, length: Int) -> Data {
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt, info: info, outputByteCount: length)
        return key.withUnsafeBytes { Data($0) }
    }

    static func pbkdf2(password: Data, salt: Data, iterations: Int, length: Int) -> Data {
        var derived = Data(count: length)
        let status = derived.withUnsafeMutableBytes { out in
            password.withUnsafeBytes { pw in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        pw.bindMemory(to: Int8.self).baseAddress, password.count,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                        out.bindMemory(to: UInt8.self).baseAddress, length
                    )
                }
            }
        }
        precondition(status == kCCSuccess, "PBKDF2 a échoué (\(status))")
        return derived
    }

    /// Secret ECDH (coordonnée X, 32 octets). La clé publique reçue est
    /// vérifiée (point de la courbe) par CryptoKit.
    static func sharedSecret(_ privateKey: P256.KeyAgreement.PrivateKey, peerPublicKey: Data) throws -> Data {
        guard peerPublicKey.count == LANProtocol.publicKeyLength,
              let peer = try? P256.KeyAgreement.PublicKey(x963Representation: peerPublicKey),
              let secret = try? privateKey.sharedSecretFromKeyAgreement(with: peer) else {
            throw Failure.invalidPublicKey
        }
        return secret.withUnsafeBytes { Data($0) }
    }

    private static func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce {
        try AES.GCM.Nonce(data: LANProtocol.u32(0) + LANProtocol.u64(counter))
    }

    /// AES-256-GCM ; rend `chiffré || étiquette (16 octets)`.
    static func seal(_ plaintext: Data, key: Data, counter: UInt64, aad: Data) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key), nonce: nonce(counter), authenticating: aad)
        // Copie : `box.ciphertext` est une tranche (ses indices ne partent pas de zéro).
        var out = Data(capacity: plaintext.count + 16)
        out.append(box.ciphertext)
        out.append(box.tag)
        return out
    }

    static func open(_ sealed: Data, key: Data, counter: UInt64, aad: Data) throws -> Data {
        guard sealed.count >= 16 else { throw Failure.malformed }
        let split = sealed.index(sealed.endIndex, offsetBy: -16)
        do {
            let box = try AES.GCM.SealedBox(nonce: nonce(counter), ciphertext: sealed[sealed.startIndex..<split], tag: sealed[split...])
            return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: aad)
        } catch {
            throw Failure.authentication
        }
    }

    // MARK: Appairage

    /// Le code (16 caractères canoniques) étiré : ce qui sert de secret partagé
    /// le temps de l'appairage.
    static func codeKey(code: String) -> Data {
        pbkdf2(password: Data(code.utf8), salt: LANProtocol.label("pairing code"),
               iterations: codeIterations, length: LANProtocol.keyLength)
    }

    static func pairTranscript(deviceId: String, deviceName: String, clientKey: Data, clientNonce: Data) -> Data {
        LANProtocol.frame([LANProtocol.label("pair"), Data(deviceId.utf8), Data(deviceName.utf8), clientKey, clientNonce])
    }

    /// Clé de l'étiquette qui prouve, dans la demande, que le téléphone connaît le code.
    static func pairRequestTagKey(codeKey: Data) -> Data {
        hkdf(ikm: codeKey, salt: LANProtocol.label("salt"), info: LANProtocol.label("pair client tag"), length: LANProtocol.keyLength)
    }

    static func pairAcceptTranscript(request: Data, serverKey: Data, serverNonce: Data, serverId: String, serverName: String) -> Data {
        LANProtocol.frame([LANProtocol.label("pair accept"), request, serverKey, serverNonce, Data(serverId.utf8), Data(serverName.utf8)])
    }

    /// Clé d'appairage (gardée par les deux appareils) et clé de confirmation.
    /// Elles dépendent du secret ECDH : connaître le code après coup ne les donne pas.
    static func pairKeys(sharedSecret: Data, codeKey: Data, acceptTranscript: Data) -> (pairKey: Data, confirmKey: Data) {
        let okm = hkdf(ikm: sharedSecret + codeKey, salt: sha256(acceptTranscript),
                       info: LANProtocol.label("pairing"), length: 2 * LANProtocol.keyLength)
        return (Data(okm.prefix(LANProtocol.keyLength)), Data(okm.suffix(LANProtocol.keyLength)))
    }

    // MARK: Session

    static func sessionTranscript(deviceId: String, clientKey: Data, clientNonce: Data) -> Data {
        LANProtocol.frame([LANProtocol.label("session"), Data(deviceId.utf8), clientKey, clientNonce])
    }

    static func sessionHelloTagKey(pairKey: Data) -> Data {
        hkdf(ikm: pairKey, salt: LANProtocol.label("salt"), info: LANProtocol.label("session client tag"), length: LANProtocol.keyLength)
    }

    static func sessionAcceptTranscript(hello: Data, serverKey: Data, sessionId: Data) -> Data {
        LANProtocol.frame([LANProtocol.label("session accept"), hello, serverKey, sessionId])
    }

    static func sessionKeys(sharedSecret: Data, pairKey: Data, acceptTranscript: Data) -> LANSessionKeys {
        let okm = hkdf(ikm: sharedSecret, salt: pairKey,
                       info: LANProtocol.label("session keys") + sha256(acceptTranscript), length: 3 * LANProtocol.keyLength)
        let size = LANProtocol.keyLength
        return LANSessionKeys(
            clientToServer: okm.subdata(in: 0..<size),
            serverToClient: okm.subdata(in: size..<(2 * size)),
            confirm: okm.subdata(in: (2 * size)..<(3 * size))
        )
    }

    // MARK: Requêtes

    static func requestAAD(sessionId: Data, counter: UInt64) -> Data {
        LANProtocol.frame([LANProtocol.label("request"), sessionId, LANProtocol.u64(counter)])
    }

    static func responseAAD(sessionId: Data, counter: UInt64) -> Data {
        LANProtocol.frame([LANProtocol.label("response"), sessionId, LANProtocol.u64(counter)])
    }

    /// Requête en clair avant chiffrement : `MÉTHODE chemin\n` puis le corps.
    static func encodeRequest(method: String, path: String, body: Data) -> Data {
        Data("\(method) \(path)\n".utf8) + body
    }

    static func decodeRequest(_ plaintext: Data) -> (method: String, path: String, body: Data)? {
        guard let newline = plaintext.firstIndex(of: 0x0A),
              let head = String(data: plaintext[plaintext.startIndex..<newline], encoding: .utf8) else { return nil }
        let parts = head.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].hasPrefix("/") else { return nil }
        return (String(parts[0]), String(parts[1]), Data(plaintext[plaintext.index(after: newline)...]))
    }

    /// Réponse en clair avant chiffrement : `statut\n` puis le corps.
    static func encodeResponse(status: Int, body: Data) -> Data {
        Data("\(status)\n".utf8) + body
    }

    static func decodeResponse(_ plaintext: Data) -> (status: Int, body: Data)? {
        guard let newline = plaintext.firstIndex(of: 0x0A),
              let head = String(data: plaintext[plaintext.startIndex..<newline], encoding: .utf8),
              let status = Int(head), (100...599).contains(status) else { return nil }
        return (status, Data(plaintext[plaintext.index(after: newline)...]))
    }

    // MARK: Encodages

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func data(hex: String) -> Data? {
        let scalars = Array(hex.unicodeScalars)
        guard scalars.count % 2 == 0 else { return nil }
        var out = Data(capacity: scalars.count / 2)
        for index in stride(from: 0, to: scalars.count, by: 2) {
            guard let high = nibble(scalars[index]), let low = nibble(scalars[index + 1]) else { return nil }
            out.append(high << 4 | low)
        }
        return out
    }

    private static func nibble(_ scalar: Unicode.Scalar) -> UInt8? {
        switch scalar {
        case "0"..."9": return UInt8(scalar.value - 48)
        case "a"..."f": return UInt8(scalar.value - 87)
        default: return nil
        }
    }
}
