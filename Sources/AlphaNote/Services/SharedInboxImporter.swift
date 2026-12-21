import Foundation

/// Boîte de partage d'iOS : l'extension « Partager › AlphaNote » dépose un
/// fichier .txt par texte reçu, l'app en fait une note à son retour au premier
/// plan. Un fichier n'est effacé qu'une fois sa note créée : s'il n'a pas pu
/// l'être (base occupée ou pleine) ou si la note attend l'ouverture du coffre, il
/// reste dans la boîte et le passage suivant le reprend.
enum SharedInboxImporter {
    struct Result: Equatable {
        var created = 0
        /// Notes sécurisées : le fichier attend l'ouverture du coffre.
        var waiting = 0
        /// Notes que la base n'a pas pu écrire : le fichier est gardé.
        var failed = 0
        /// Fichiers illisibles (droits, disque) : gardés, et le retour dans l'app le dit.
        var unreadable = 0

        /// Le toast du retour dans l'app : un seul message, qui dit aussi les
        /// partages restés en attente quand d'autres ont donné une note.
        var message: (text: String, symbol: String)? {
            let stuck = failed + unreadable
            let createdText = created == 1 ? "Note créée depuis un partage" : "\(created) notes créées depuis des partages"
            if stuck > 0, created > 0 {
                let rest = stuck == 1 ? "un autre n'a pas pu l'être, il reste en attente."
                                      : "\(stuck) autres n'ont pas pu l'être, ils restent en attente."
                return ("\(createdText) ; \(rest)", "exclamationmark.triangle.fill")
            }
            if stuck > 0 {
                return (stuck == 1 ? "La note partagée n'a pas pu être créée. Elle reste en attente."
                                   : "\(stuck) notes partagées n'ont pas pu être créées. Elles restent en attente.",
                        "exclamationmark.triangle.fill")
            }
            if created > 0 { return (createdText, "square.and.arrow.down") }
            if waiting > 0 {
                return (waiting == 1 ? "Ouvre le coffre pour importer la note sécurisée partagée."
                                     : "Ouvre le coffre pour importer les \(waiting) notes sécurisées partagées.",
                        "lock.fill")
            }
            return nil
        }
    }

    /// `handle` crée la note (`NoteStore.importSharedText`).
    static func importFiles(in folder: URL, handle: (String) -> NoteStore.SharedTextImport) -> Result {
        var result = Result()
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter({ $0.pathExtension == "txt" })
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) else { return result }
        for file in files {
            // Illisible (droits, disque) : gardé, jamais jeté sans l'avoir lu.
            guard let data = try? Data(contentsOf: file) else { result.unreadable += 1; continue }
            // L'extension écrit de l'UTF-8 ; un octet abîmé ne fait pas perdre le texte.
            let text = String(decoding: data, as: UTF8.self)
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            switch handle(text) {
            case .created:
                result.created += 1
                try? FileManager.default.removeItem(at: file)
            case .waitsForVault:
                result.waiting += 1
            case .failed:
                result.failed += 1
            }
        }
        return result
    }
}
