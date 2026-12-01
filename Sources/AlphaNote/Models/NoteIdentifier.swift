import CryptoKit
import Foundation

/// Identifiants venus de l'extérieur (synchro Wi-Fi, Nextcloud, import).
///
/// L'UUID d'une note devient un nom de dossier (`attachments/<uuid>/`) et un nom
/// de fichier distant (`notes/<uuid>.json`) ; le nom d'une pièce jointe devient
/// un nom de fichier. Une valeur comme `../../../../Movies` ferait donc sortir
/// une suppression du dossier d'AlphaNote. Tout ce qui entre passe par ici, et
/// les fonctions qui touchent au disque (`NoteAttachments`) revérifient.
///
/// Mêmes règles sur Android (`domain/NoteIdentifier.kt`).
enum NoteIdentifier {
    static let maxUUIDLength = 100
    static let maxAttachmentNameLength = 200

    /// `^[a-z0-9_-]{1,100}$`. Écrit sans expression régulière : avec
    /// NSRegularExpression, « $ » accepte aussi un saut de ligne final.
    ///
    /// Minuscules seulement : le disque d'un Mac ne distingue pas la casse, et
    /// une note d'UUID `ABC…` partagerait le dossier de pièces jointes de la
    /// note `abc…` — la supprimer viderait le dossier de l'autre. AlphaNote n'a
    /// jamais créé que des UUID en minuscules ; une seule écriture est admise.
    static func isValidUUID(_ uuid: String) -> Bool {
        let scalars = uuid.unicodeScalars
        guard (1...maxUUIDLength).contains(scalars.count) else { return false }
        return scalars.allSatisfy { isWordScalar($0) && !("A"..."Z").contains($0) }
    }

    /// `^[A-Za-z0-9_-][A-Za-z0-9._-]{0,199}$` : pas de point initial, donc ni
    /// « . », ni « .. », ni fichier caché ; pas de séparateur de chemin.
    static func isValidAttachmentName(_ name: String) -> Bool {
        let scalars = name.unicodeScalars
        guard (1...maxAttachmentNameLength).contains(scalars.count),
              let first = scalars.first, isWordScalar(first) else { return false }
        return scalars.allSatisfy { isWordScalar($0) || $0 == "." }
    }

    /// UUID de remplacement d'une note mise en quarantaine parce que le sien
    /// n'est pas valide. Calculé à partir de l'ancien : deux appareils qui ont
    /// reçu la même note lui donnent le même, sans créer de doublon.
    static func quarantineUUID(for uuid: String) -> String {
        let digest = SHA256.hash(data: Data(uuid.utf8))
        return "q-" + digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "A"..."Z", "a"..."z", "0"..."9", "_", "-": return true
        default: return false
        }
    }
}
