import CommonCrypto
import CryptoKit
import Foundation

/// Note sécurisée telle qu'elle est stockée et synchronisée :
///
///     vault: Jetons Cloudflare                 ← en clair (titre, liste, recherche)
///     ANVAULT1.<sel>.<itérations>.<scellé>     ← corps chiffré
///
/// Le corps (tout ce qui suit la première ligne, qui s'arrête à la première fin
/// de ligne : LF, CRLF, CR, U+2028…) est chiffré en AES-256-GCM avec une clé
/// dérivée du mot de passe maître (PBKDF2-HMAC-SHA256). Un LF seul sépare
/// toujours le titre de la ligne ANVAULT1. Le sel et le nombre d'itérations
/// voyagent dans l'enveloppe : n'importe quel appareil qui connaît le mot de
/// passe peut la rouvrir, sans métadonnées à synchroniser. Base64 URL sans
/// remplissage, sous sa seule forme canonique ; scellé = nonce (12) ‖ chiffré
/// ‖ tag (16). Même format sur Android (VaultEnvelope.kt) ; vecteurs communs
/// dans VaultTests.swift et VaultEnvelopeTest.kt.
enum VaultEnvelope {
    static let keyword = "vault"
    static let prefix = "ANVAULT1."
    static let iterations = 600_000
    /// Itérations acceptées dans une enveloppe reçue. Le nombre voyage dans la
    /// note synchronisée : sans borne, une note forgée (« …4000000000… »)
    /// figeait l'appareil des heures ou faisait planter la conversion en UInt32.
    static let iterationRange = 100_000...5_000_000
    static let saltLength = 16
    /// Données associées : une enveloppe d'une autre application ou d'un autre
    /// format ne s'ouvre pas par erreur.
    private static let associatedData = Data("alphanote-vault-v1".utf8)

    struct Parsed: Equatable {
        let header: String
        let salt: Data
        let iterations: Int
        let sealed: Data
    }

    enum Failure: Error, Equatable {
        case wrongKey
        case malformed
    }

    // MARK: - Lecture du format

    static func isVaultHeader(_ firstLine: String) -> Bool {
        let line = firstLine.trimmingCharacters(in: .whitespaces).lowercased()
        return line == keyword || line.hasPrefix(keyword + ":")
    }

    /// Ligne de titre d'un contenu à sceller, et le reste, fin de ligne
    /// comprise. Le titre s'arrête à la première fin de ligne, quelle qu'elle
    /// soit (LF, CRLF, CR, U+2028…), cherchée sur les scalaires Unicode : en
    /// Swift, CRLF est un seul caractère, différent de "\n", et la recherche
    /// par caractère laissait tout le texte sur la ligne de titre, en clair.
    /// Même règle que VaultEnvelope.kt.
    static func split(_ content: String) -> (header: String, rest: String) {
        let scalars = content.unicodeScalars
        guard let end = scalars.firstIndex(where: isLineTerminator) else { return (content, "") }
        return (String(Substring(scalars[..<end])), String(Substring(scalars[end...])))
    }

    /// Fins de ligne reconnues (celles de `CharacterSet.newlines`, comme la
    /// détection du mot-clé) : LF, VT, FF, CR, NEL, LS, PS.
    static func isLineTerminator(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0A...0x0D, 0x85, 0x2028, 0x2029: return true
        default: return false
        }
    }

    /// Le contenu est-il déjà scellé (corps = une enveloppe) ?
    static func isSealed(_ content: String) -> Bool {
        parse(content) != nil
    }

    /// Enveloppe de l'ancien format dont la ligne de titre contient une fin de
    /// ligne (CR, CRLF, U+2028…) : du texte y est resté lisible, ou macOS ≤ 0.6.2
    /// ne la relit pas. À rouvrir et resceller quand le coffre est ouvert.
    static func needsResealing(_ content: String) -> Bool {
        guard let parsed = parse(content) else { return false }
        return parsed.header.unicodeScalars.contains(where: isLineTerminator)
    }

    /// Relit la ligne de titre puis la ligne ANVAULT1. Le titre va jusqu'au
    /// premier LF (format actuel ; un CR final y reste dans l'ancien format
    /// Android des textes à fins de ligne Windows) ou, à défaut, jusqu'au
    /// premier LF qui ne suit pas un CR (ancien format macOS, dont la ligne de
    /// titre gardait le texte) : tout ce que l'une ou l'autre app relisait
    /// reste lisible, rien de plus. Même règle que VaultEnvelope.kt.
    static func parse(_ content: String) -> Parsed? {
        let scalars = content.unicodeScalars
        guard let firstLF = scalars.firstIndex(of: "\n") else { return nil }
        if let parsed = parse(scalars, lineFeed: firstLF) { return parsed }
        var lineFeed = firstLF
        while lineFeed != scalars.startIndex, scalars[scalars.index(before: lineFeed)] == "\r" {
            guard let next = scalars[scalars.index(after: lineFeed)...].firstIndex(of: "\n") else { return nil }
            lineFeed = next
        }
        return lineFeed == firstLF ? nil : parse(scalars, lineFeed: lineFeed)
    }

    private static func parse(_ scalars: String.UnicodeScalarView, lineFeed: String.UnicodeScalarView.Index) -> Parsed? {
        var token = scalars[scalars.index(after: lineFeed)...]
        while let first = token.first, isEnvelopeSpace(first) { token.removeFirst() }
        while let last = token.last, isEnvelopeSpace(last) { token.removeLast() }
        // L'en-tête peut être en cours de frappe (« vaul: … ») : seul le corps compte.
        guard token.starts(with: prefix.unicodeScalars) else { return nil }
        let parts = String(Substring(token.dropFirst(prefix.unicodeScalars.count)))
            .split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let salt = canonicalBase64URL(parts[0]), salt.count == saltLength,
              let iterations = canonicalDecimal(parts[1]), iterationRange.contains(iterations),
              let sealed = canonicalBase64URL(parts[2]), sealed.count >= 12 + 16 else {
            return nil
        }
        return Parsed(header: String(Substring(scalars[..<lineFeed])), salt: salt, iterations: iterations, sealed: sealed)
    }

    /// Blancs tolérés autour de la ligne ANVAULT1 (les mêmes sur Android).
    private static func isEnvelopeSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar == " " || scalar == "\t" || isLineTerminator(scalar)
    }

    /// Base64 URL sans remplissage, sous la seule forme qu'écrit `base64URL` :
    /// un autre alphabet, un remplissage ou un champ retouché est refusé, à
    /// l'identique sur Android.
    private static func canonicalBase64URL(_ field: Substring) -> Data? {
        let text = String(field)
        guard let data = Data(base64URL: text), data.base64URL == text else { return nil }
        return data
    }

    /// Entier décimal écrit comme `String(n)` : ni signe +, ni zéro en tête,
    /// ni chiffres non ASCII (Kotlin les acceptait, Swift non).
    private static func canonicalDecimal(_ field: Substring) -> Int? {
        guard let value = Int(field), String(value) == field else { return nil }
        return value
    }

    // MARK: - Clés

    /// `iterations` doit être dans `iterationRange` (garanti par `parse` pour une
    /// enveloppe reçue) ; hors de cette plage, c'est une erreur de programmation.
    static func deriveKey(password: String, salt: Data, iterations: Int = iterations) -> SymmetricKey {
        guard iterationRange.contains(iterations), let rounds = UInt32(exactly: iterations) else {
            preconditionFailure("PBKDF2 : nombre d'itérations hors plage (\(iterations))")
        }
        let passwordData = Data(password.precomposedStringWithCanonicalMapping.utf8)
        var derived = Data(count: 32)
        let status = derived.withUnsafeMutableBytes { derivedBytes in
            salt.withUnsafeBytes { saltBytes in
                passwordData.withUnsafeBytes { passwordBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBytes.baseAddress?.assumingMemoryBound(to: Int8.self), passwordData.count,
                        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds,
                        derivedBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), 32
                    )
                }
            }
        }
        precondition(status == kCCSuccess, "PBKDF2 a échoué (\(status))")
        return SymmetricKey(data: derived)
    }

    static func randomSalt() -> Data {
        Data((0..<saltLength).map { _ in UInt8.random(in: .min ... .max) })
    }

    // MARK: - Sceller / ouvrir

    /// Chiffre tout ce qui suit la première ligne ; celle-ci reste en clair.
    static func seal(_ content: String, key: SymmetricKey, salt: Data, iterations: Int = iterations,
                     nonce: AES.GCM.Nonce = AES.GCM.Nonce()) throws -> String {
        // Tout ce qui suit le titre, fin de ligne comprise (LF, CRLF, U+2028…) :
        // l'ouverture rend exactement le texte scellé. La ligne ANVAULT1 suit
        // toujours un LF seul, que toutes les versions relisent.
        let (header, rest) = split(content)
        let box = try AES.GCM.seal(Data(rest.utf8), using: key, nonce: nonce, authenticating: associatedData)
        guard let combined = box.combined else { throw Failure.malformed }
        return header + "\n" + prefix + salt.base64URL + "." + String(iterations) + "." + combined.base64URL
    }

    /// Contenu en clair (titre + corps) d'une note scellée.
    static func open(_ content: String, key: SymmetricKey) throws -> String {
        guard let parsed = parse(content) else { throw Failure.malformed }
        return try open(parsed, key: key)
    }

    static func open(_ parsed: Parsed, key: SymmetricKey) throws -> String {
        do {
            let box = try AES.GCM.SealedBox(combined: parsed.sealed)
            let body = try AES.GCM.open(box, using: key, authenticating: associatedData)
            guard let text = String(data: body, encoding: .utf8) else { throw Failure.malformed }
            return parsed.header + text
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.wrongKey
        }
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL: String) {
        var base64 = base64URL
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }
}
