import Foundation

/// Le dossier de travail d'une réunion : `meetings/<uuid>/`, à côté des pièces
/// jointes, jamais sauvegardé ni synchronisé. Il existe du début de
/// l'enregistrement jusqu'à ce que l'audio soit dans la note ; ce qui en reste
/// au lancement est une réunion à terminer.
struct MeetingSession: Codable, Equatable, Sendable {
    var uuid = UUID().uuidString.lowercased()
    var noteUUID: String
    var startedAt = Date()
    var locale: String
    /// Un fichier importé (son nom), pas un enregistrement.
    var importedName: String?

    static var rootDirectory: URL {
        URL(fileURLWithPath: DatabaseManager.defaultDatabaseDirectoryPath(), isDirectory: true)
            .appendingPathComponent("meetings", isDirectory: true)
    }

    func directory(in root: URL) -> URL { root.appendingPathComponent(uuid, isDirectory: true) }
    func mic(in root: URL) -> URL { directory(in: root).appendingPathComponent("mic.pcm") }
    func system(in root: URL) -> URL { directory(in: root).appendingPathComponent("system.pcm") }
    /// Le m4a importé, gardé tel quel.
    func original(in root: URL) -> URL { directory(in: root).appendingPathComponent("original.m4a") }

    func save(in root: URL) throws {
        try FileManager.default.createDirectory(at: directory(in: root), withIntermediateDirectories: true)
        var folder = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: directory(in: root).appendingPathComponent("session.json"), options: .atomic)
    }

    func remove(in root: URL) { try? FileManager.default.removeItem(at: directory(in: root)) }

    /// Un import interrompu n'a pas encore de `session.json` (un enregistrement
    /// l'écrit en premier) : sa copie du son part, l'original est intact.
    static func removeInterruptedImports(in root: URL) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where NoteIdentifier.isValidUUID(folder.lastPathComponent)
            && !FileManager.default.fileExists(atPath: folder.appendingPathComponent("session.json").path) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Les réunions à terminer, de la plus ancienne à la plus récente. Un
    /// dossier illisible est laissé en place : il contient peut-être du son.
    static func leftovers(in root: URL) -> [MeetingSession] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("session.json")),
                  let session = try? decoder.decode(MeetingSession.self, from: data),
                  session.uuid == folder.lastPathComponent, NoteIdentifier.isValidUUID(session.noteUUID) else { return nil }
            return session
        }.sorted { $0.startedAt < $1.startedAt }
    }
}
