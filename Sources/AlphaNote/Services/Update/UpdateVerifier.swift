import Foundation
import Security

// MARK: - Origine du paquet

/// D'où une mise à jour a le droit de venir : les releases publiques du dépôt
/// AlphaNote sur GitHub, en HTTPS, rien d'autre. L'appcast peut être modifié
/// (réglage, compte compromis) ; il ne peut pas faire télécharger AlphaNote
/// ailleurs, ni faire ouvrir une page arbitraire. Logique pure, testable.
enum UpdateSource {
    static let host = "github.com"
    static let repositoryPath = "/cobaltfilms/AlphaNote"
    static let downloadPathPrefix = repositoryPath + "/releases/download/"
    static let latestReleasePage = URL(string: "https://github.com/cobaltfilms/AlphaNote/releases/latest")!

    /// `https://github.com/cobaltfilms/AlphaNote/releases/download/<tag>/<fichier>.zip`, exactement.
    static func isAllowedDownload(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == host,
              components.port == nil || components.port == 443,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            return false
        }
        let path = components.percentEncodedPath
        guard path.hasPrefix(downloadPathPrefix), !path.contains("%") else { return false }
        let rest = path.dropFirst(downloadPathPrefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard rest.count == 2, let tag = rest.first, let file = rest.last,
              isSafeSegment(tag), isSafeSegment(file), file.lowercased().hasSuffix(".zip") else {
            return false
        }
        return true
    }

    /// Page de la version (`…/releases/tag/<tag>`) pour une installation à la
    /// main ; la page « latest » si l'adresse n'est pas une release reconnue.
    static func releasePage(for downloadURL: URL) -> URL {
        guard isAllowedDownload(downloadURL) else { return latestReleasePage }
        let tag = downloadURL.path.dropFirst(downloadPathPrefix.count).split(separator: "/").first.map(String.init) ?? ""
        return URL(string: "https://\(host)\(repositoryPath)/releases/tag/\(tag)") ?? latestReleasePage
    }

    private static let segmentCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")

    /// Un nom de tag ou de fichier : ASCII sûr, jamais « . », « .. » ni caché.
    private static func isSafeSegment<S: StringProtocol>(_ segment: S) -> Bool {
        !segment.isEmpty && !segment.hasPrefix(".") && segment.unicodeScalars.allSatisfy(segmentCharacters.contains)
    }
}

// MARK: - Signature du paquet

/// Identité de signature : celle de l'app en cours d'exécution, que la mise à
/// jour doit reproduire à l'identique.
struct UpdateSigningIdentity: Equatable {
    let bundleIdentifier: String
    let teamIdentifier: String

    /// Nil si l'une des valeurs ne peut pas entrer telle quelle dans le
    /// langage d'exigences (guillemets, espaces…) : on n'installe rien.
    init?(bundleIdentifier: String, teamIdentifier: String) {
        let idCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        let teamCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        guard !bundleIdentifier.isEmpty, bundleIdentifier.count <= 255,
              bundleIdentifier.unicodeScalars.allSatisfy(idCharacters.contains),
              teamIdentifier.count == 10,
              teamIdentifier.unicodeScalars.allSatisfy(teamCharacters.contains) else {
            return nil
        }
        self.bundleIdentifier = bundleIdentifier
        self.teamIdentifier = teamIdentifier
    }
}

/// Vérifie qu'un AlphaNote.app téléchargé est signé Developer ID par la même
/// équipe que l'app en cours, sous le même identifiant, et notarisé. C'est ce
/// qui authentifie une mise à jour : ni l'appcast ni le zip ne sont signés à
/// part, la signature de code Apple l'est.
enum UpdateSignature {
    /// Certificat « Developer ID Application » émis par l'autorité Developer ID d'Apple.
    static let developerIDRequirement =
        "anchor apple generic"
        + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
        + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"

    static let validityFlags = SecCSFlags(
        rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)

    enum Failure: LocalizedError, Equatable {
        case unreadableSignature(OSStatus)
        case rejected(OSStatus)

        var errorDescription: String? {
            switch self {
            case let .unreadableSignature(status):
                return "La signature de la mise à jour est illisible (\(status)) ; elle n'a pas été installée."
            case let .rejected(status):
                return "La mise à jour n'est pas signée et notarisée par Cobalt Films (\(status)) ; elle n'a pas été installée."
            }
        }
    }

    /// Exigence complète imposée au paquet téléchargé.
    static func requirementText(for identity: UpdateSigningIdentity) -> String {
        developerIDRequirement
            + " and identifier \"\(identity.bundleIdentifier)\""
            + " and certificate leaf[subject.OU] = \"\(identity.teamIdentifier)\""
            + " and notarized"
    }

    /// Identité de l'app en cours, ou nil si elle n'est pas signée Developer ID
    /// (signature ad hoc, binaire `swift run`, certificat de développement) :
    /// elle ne peut alors rien exiger d'une mise à jour, qui s'installe à la main.
    static func runningIdentity() -> UpdateSigningIdentity? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(developerIDRequirement as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess else {
            return nil
        }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        return signingIdentity(of: staticCode)
    }

    /// Lève une erreur si le bundle n'est pas signé (strictement, toutes
    /// architectures, code imbriqué compris) selon `requirementText(for:)`.
    static func verify(bundleAt url: URL, expected identity: UpdateSigningIdentity) throws {
        var staticCode: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode)
        guard created == errSecSuccess, let staticCode else { throw Failure.unreadableSignature(created) }
        var requirement: SecRequirement?
        let compiled = SecRequirementCreateWithString(requirementText(for: identity) as CFString, [], &requirement)
        guard compiled == errSecSuccess, let requirement else { throw Failure.unreadableSignature(compiled) }
        var error: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(staticCode, validityFlags, requirement, &error)
        error?.release()
        guard status == errSecSuccess else { throw Failure.rejected(status) }
    }

    /// Identifiant + équipe lus dans la signature d'un code (nil sans équipe).
    static func signingIdentity(of staticCode: SecStaticCode) -> UpdateSigningIdentity? {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let info = information as? [String: Any],
              let identifier = info[kSecCodeInfoIdentifier as String] as? String,
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String else {
            return nil
        }
        return UpdateSigningIdentity(bundleIdentifier: identifier, teamIdentifier: team)
    }
}

// MARK: - Version du paquet

/// La signature dit QUI a produit le paquet, pas QUELLE version il contient :
/// une ancienne version d'AlphaNote, elle aussi signée Developer ID et
/// notarisée, satisfait la même exigence. Qui modifie l'appcast ou remplace le
/// zip d'une release pourrait donc faire réinstaller, sous une annonce de
/// « nouvelle version », un AlphaNote ancien dont une faille est connue. Le
/// paquet vérifié doit être strictement plus récent que l'app en cours.
/// Logique pure, testable.
enum UpdateVersionGate {
    enum Failure: LocalizedError, Equatable {
        case unreadableVersion
        case notNewer(found: String, running: String)

        var errorDescription: String? {
            switch self {
            case .unreadableVersion:
                return "La version de la mise à jour téléchargée est illisible ; elle n'a pas été installée."
            case let .notNewer(found, running):
                return "Le paquet téléchargé contient AlphaNote \(found), qui n'est pas plus récent que la version installée (\(running)) ; il n'a pas été installé."
            }
        }
    }

    /// Lève une erreur si `bundleVersion` n'est pas strictement plus récent que `runningVersion`.
    static func check(bundleVersion: String?, runningVersion: String) throws {
        guard let found = bundleVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !found.isEmpty else {
            throw Failure.unreadableVersion
        }
        guard VersionComparator.isNewer(found, than: runningVersion) else {
            throw Failure.notNewer(found: found, running: runningVersion)
        }
    }

    /// `CFBundleShortVersionString` lu dans l'Info.plist du bundle (couvert par
    /// la signature : à appeler après `UpdateSignature.verify`). Lecture
    /// directe du fichier, sans le cache de `Bundle`.
    static func version(ofBundleAt url: URL) -> String? {
        let plist = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }
        return info["CFBundleShortVersionString"] as? String
    }
}

// MARK: - Emplacement de l'app

/// L'app peut-elle se remplacer elle-même là où elle tourne ? Le script
/// d'installation déplace le bundle dans son dossier : il faut pouvoir écrire
/// dans ce dossier et dans le bundle, et ne pas tourner depuis la copie en
/// lecture seule que macOS crée pour une app jamais déplacée (App
/// Translocation). Vérifié AVANT de quitter : sinon l'app se fermait et ne
/// revenait jamais. Logique pure (écriture injectée), testable.
enum UpdateInstallLocation {
    enum Problem: Equatable {
        case notAnAppBundle
        case translocated
        case notWritable(folder: String)

        var message: String {
            switch self {
            case .notAnAppBundle:
                return "AlphaNote ne tourne pas depuis un AlphaNote.app : il ne peut pas se remplacer lui-même. Installez la nouvelle version depuis la page qui vient de s'ouvrir."
            case .translocated:
                return "macOS fait tourner AlphaNote depuis un emplacement temporaire en lecture seule (il n'a jamais été déplacé hors de son dossier de téléchargement) : il ne peut pas se remplacer lui-même. Installez la nouvelle version depuis la page qui vient de s'ouvrir, en glissant AlphaNote dans le dossier Applications."
            case let .notWritable(folder):
                return "AlphaNote ne peut pas écrire dans « \(folder) » (dossier protégé ou volume en lecture seule) : il ne peut pas se remplacer lui-même. Installez la nouvelle version depuis la page qui vient de s'ouvrir."
            }
        }
    }

    static func problem(bundlePath: String,
                        isWritable: (String) -> Bool = { FileManager.default.isWritableFile(atPath: $0) }) -> Problem? {
        let bundle = URL(fileURLWithPath: bundlePath).standardizedFileURL
        guard bundle.pathExtension == "app" else { return .notAnAppBundle }
        if bundle.path.contains("/AppTranslocation/") { return .translocated }
        let folder = bundle.deletingLastPathComponent().path
        guard isWritable(folder), isWritable(bundle.path) else { return .notWritable(folder: folder) }
        return nil
    }
}
