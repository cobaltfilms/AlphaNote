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
    }

    func toNote(existingID: Int64?, lastSyncedAt: Date?) -> Note {
        Note(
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
            updatedAt: updatedAt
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
