import CryptoKit
import Foundation

struct CloudNoteDTO: Codable, Equatable {
    let schemaVersion: Int
    let uuid: String
    let content: String
    let keyword: String
    let title: String
    let position: Int
    let isPinned: Bool
    let archived: Bool
    let isDeleted: Bool
    let deletedAt: Date?
    let createdAt: Date
    let updatedAt: Date
    let lastModifiedByDeviceId: String
    /// Étagère de la note (clés `shelf` et `shelfUpdatedAt`). Nil : la copie
    /// n'a pas les clés (écrite par une 0.7.0), son étagère est inconnue.
    /// Toujours écrite, `null` compris (`encode(to:)`).
    var shelf: ShelfState?

    init(note: Note) {
        self.schemaVersion = 1
        self.uuid = note.uuid
        self.content = note.content
        self.keyword = note.keyword
        self.title = note.title
        self.position = note.position
        self.isPinned = note.isPinned
        self.archived = note.archived
        self.isDeleted = note.isDeleted
        self.deletedAt = note.deletedAt.map(Self.wholeMilliseconds)
        self.createdAt = Self.wholeMilliseconds(note.createdAt)
        self.updatedAt = Self.wholeMilliseconds(note.updatedAt)
        self.lastModifiedByDeviceId = note.lastModifiedByDeviceId
        // Une note du coffre n'a jamais de nom d'étagère en clair, ni en base ni sur le fil.
        self.shelf = ShelfState(name: note.isVault ? nil : note.shelf, updatedAt: note.shelfUpdatedAt)
    }

    private init(copying other: CloudNoteDTO, content: String, keyword: String, updatedAt: Date) {
        schemaVersion = other.schemaVersion
        uuid = other.uuid
        self.content = content
        self.keyword = keyword
        title = other.title
        position = other.position
        isPinned = other.isPinned
        archived = other.archived
        isDeleted = other.isDeleted
        deletedAt = other.deletedAt
        createdAt = other.createdAt
        self.updatedAt = Self.wholeMilliseconds(updatedAt)
        lastModifiedByDeviceId = other.lastModifiedByDeviceId
        shelf = other.shelf
    }

    /// La même version avec un autre texte et une autre date (absorption d'une
    /// ligne de thème) : l'appareil d'origine ne change pas.
    func withText(content newContent: String, updatedAt newDate: Date) -> CloudNoteDTO {
        var probe = Note(content: newContent)
        probe.detectKeyword()
        return CloudNoteDTO(copying: self, content: newContent, keyword: probe.keyword, updatedAt: newDate)
    }

    /// Note sécurisée (en-tête « vault » ou texte scellé), comme `Note.isVault`.
    var isVaultNote: Bool { keyword == VaultEnvelope.keyword || VaultEnvelope.isSealed(content) }

    /// Mêmes champs de texte (tout sauf l'étagère).
    func hasSameText(as other: CloudNoteDTO) -> Bool {
        var lhs = self, rhs = other
        lhs.shelf = nil
        rhs.shelf = nil
        return lhs == rhs
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, uuid, content, keyword, title, position, isPinned, archived, isDeleted, deletedAt
        case createdAt, updatedAt, lastModifiedByDeviceId, shelf, shelfUpdatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        uuid = try container.decode(String.self, forKey: .uuid)
        content = try container.decode(String.self, forKey: .content)
        keyword = try container.decode(String.self, forKey: .keyword)
        title = try container.decode(String.self, forKey: .title)
        position = try container.decode(Int.self, forKey: .position)
        isPinned = try container.decode(Bool.self, forKey: .isPinned)
        archived = try container.decode(Bool.self, forKey: .archived)
        isDeleted = try container.decode(Bool.self, forKey: .isDeleted)
        deletedAt = try container.decodeIfPresent(Date.self, forKey: .deletedAt)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        lastModifiedByDeviceId = try container.decode(String.self, forKey: .lastModifiedByDeviceId)
        if container.contains(.shelf) || container.contains(.shelfUpdatedAt) {
            // Un nom illisible (autre type) vaut « pas d'étagère », pas une note refusée.
            let name = (try? container.decodeIfPresent(String.self, forKey: .shelf)) ?? nil
            let date = try container.decodeIfPresent(Date.self, forKey: .shelfUpdatedAt)
            let vault = keyword == VaultEnvelope.keyword || VaultEnvelope.isSealed(content)
            // Reçue pour une note du coffre : le nom est ignoré.
            shelf = ShelfState(name: vault ? nil : name, updatedAt: date)
        } else {
            shelf = nil
        }
    }

    /// Le code généré omettrait les `nil` : les deux clés de l'étagère sont
    /// toujours écrites, `null` compris (une clé absente veut dire « 0.7.0 »).
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(uuid, forKey: .uuid)
        try container.encode(content, forKey: .content)
        try container.encode(keyword, forKey: .keyword)
        try container.encode(title, forKey: .title)
        try container.encode(position, forKey: .position)
        try container.encode(isPinned, forKey: .isPinned)
        try container.encode(archived, forKey: .archived)
        try container.encode(isDeleted, forKey: .isDeleted)
        try container.encodeIfPresent(deletedAt, forKey: .deletedAt)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(lastModifiedByDeviceId, forKey: .lastModifiedByDeviceId)
        let name = isVaultNote ? nil : shelf?.name
        if let name { try container.encode(name, forKey: .shelf) } else { try container.encodeNil(forKey: .shelf) }
        if let date = shelf?.updatedAt { try container.encode(date, forKey: .shelfUpdatedAt) } else { try container.encodeNil(forKey: .shelfUpdatedAt) }
    }

    func toNote(existingID: Int64?, lastSyncedAt: Date?) -> Note {
        let known = shelf ?? .never
        return Note(
            id: existingID,
            uuid: uuid,
            content: content,
            keyword: keyword,
            title: title,
            position: position,
            isPinned: isPinned,
            archived: archived,
            isDeleted: isDeleted,
            deletedAt: deletedAt,
            lastSyncedAt: lastSyncedAt,
            lastModifiedByDeviceId: lastModifiedByDeviceId,
            createdAt: createdAt,
            updatedAt: updatedAt,
            shelf: isVaultNote ? nil : known.name,
            shelfUpdatedAt: known.updatedAt
        )
    }

    /// Les dates d'une note à la milliseconde, comme dans le JSON. Une date
    /// relue en base et la même milliseconde lue dans un fichier ne donnaient
    /// pas toujours le même `Double` (à un millionième de milliseconde près) :
    /// la note semblait différente et repartait au serveur. Toute date d'un
    /// `CloudNoteDTO` passe par ici (`init(note:)` et `CloudJSONCoder`).
    static func wholeMilliseconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds(date)) / 1000)
    }

    static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    /// Note sécurisée (« vault » en première ligne) dont le texte, sous le
    /// titre, n'est pas chiffré (pas d'enveloppe ANVAULT1). Filet de sécurité
    /// des synchros (Nextcloud, Wi-Fi) : une telle version ne quitte jamais
    /// l'appareil, quel que soit le chemin qui l'a écrite. Une note réduite à
    /// sa ligne de titre ne contient rien de secret : elle passe. Même règle
    /// qu'Android (CloudNoteDto.exposesVaultText).
    var exposesVaultText: Bool {
        let (header, rest) = VaultEnvelope.split(content)
        guard keyword == VaultEnvelope.keyword || VaultEnvelope.isVaultHeader(header) else { return false }
        guard !VaultEnvelope.isSealed(content) else { return false }
        return !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Empreinte de cette version de la note (SHA-256 de tous ses champs,
    /// sauf `schemaVersion`). Elle reste sur cet appareil : la synchro
    /// Nextcloud retient celle de la version échangée avec le serveur, pour
    /// savoir si la note a changé ici depuis, quelle que soit la façon dont
    /// elle a changé (modification, synchro Wi-Fi, suppression…). Même calcul
    /// qu'Android (`CloudNoteDto.syncSignature`).
    var syncSignature: String {
        var bytes = Data()
        func add(_ field: String) {
            let utf8 = Array(field.utf8)
            let length = UInt32(utf8.count)
            bytes.append(contentsOf: [UInt8(length >> 24 & 0xff), UInt8(length >> 16 & 0xff), UInt8(length >> 8 & 0xff), UInt8(length & 0xff)])
            bytes.append(contentsOf: utf8)
        }
        add(uuid)
        add(content)
        add(keyword)
        add(title)
        add(String(position))
        add(isPinned ? "1" : "0")
        add(archived ? "1" : "0")
        add(isDeleted ? "1" : "0")
        add(deletedAt.map { String(Self.milliseconds($0)) } ?? "")
        add(String(Self.milliseconds(createdAt)))
        add(String(Self.milliseconds(updatedAt)))
        add(lastModifiedByDeviceId)
        // L'étagère n'entre dans l'empreinte qu'une fois la note rangée : une
        // note jamais rangée garde l'empreinte de la 0.7.0 (rien ne repart).
        if let shelf, let date = shelf.updatedAt {
            add(shelf.name ?? "")
            add(String(Self.milliseconds(date)))
        }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

struct ManifestDTO: Codable, Equatable {
    let schemaVersion: Int
    let deviceId: String
    let exportedAt: Date
    let noteUUIDs: [String]

    init(deviceId: String, exportedAt: Date, noteUUIDs: [String]) {
        self.schemaVersion = 1
        self.deviceId = deviceId
        self.exportedAt = exportedAt
        self.noteUUIDs = noteUUIDs.sorted()
    }
}

enum CloudJSONCoder {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX"
        return formatter
    }()

    /// Lecture seulement : dates écrites sans millisecondes (anciennes versions
    /// Android) ou avec un autre nombre de décimales.
    private static let isoWithFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let isoWithoutFraction: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .formatted(formatter)
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = parseDate(text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Date illisible.")
            }
            return CloudNoteDTO.wholeMilliseconds(date)
        }
        return decoder
    }

    /// Le format écrit (millisecondes) d'abord, puis l'ISO 8601 avec ou sans décimales.
    static func parseDate(_ text: String) -> Date? {
        formatter.date(from: text) ?? isoWithFraction.date(from: text) ?? isoWithoutFraction.date(from: text)
    }
}
