import Foundation

/// Texte reçu par l'extension de partage (« Partager › AlphaNote ») : elle le
/// dépose dans le conteneur du groupe d'apps, l'app en fait une note au retour
/// au premier plan. Même effet que l'intent SEND text/plain d'Android.
enum SharedInbox {
    static let appGroup = "group.be.cobaltfilms.alphanote"
    private static let folderName = "Inbox"

    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent(folderName, isDirectory: true)
    }

    /// Côté extension : texte reçu en octets. UTF-8, ou UTF-16 marqué (BOM) ;
    /// sinon UTF-8 avec caractères de remplacement, comme l'app relit la boîte
    /// (`SharedInboxImporter`) : un octet abîmé ne fait pas perdre le texte.
    static func text(from data: Data) -> String {
        if let text = String(data: data, encoding: .utf8) { return text }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
           let text = String(data: data, encoding: .utf16) { return text }
        return String(decoding: data, as: UTF8.self)
    }

    /// Côté extension : un fichier .txt par partage.
    static func deposit(_ text: String) throws {
        guard let folder else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8)).txt")
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}
