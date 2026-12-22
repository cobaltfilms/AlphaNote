import Foundation
import GRDB

struct Note: Codable, Identifiable, Equatable {
    var id: Int64?
    var uuid: String
    var content: String
    var keyword: String
    var title: String
    var position: Int
    var isPinned: Bool
    var archived: Bool
    var isDeleted: Bool
    var deletedAt: Date?
    var lastSyncedAt: Date?
    var lastModifiedByDeviceId: String
    var aiSummary: String
    var aiLastProcessedAt: Date?
    var createdAt: Date
    var updatedAt: Date
    /// Étagère (thème) de la note, hors de son texte (`NoteShelves`). Nil :
    /// pas d'étagère. Jamais de nom pour une note du coffre.
    var shelf: String?
    /// Date du dernier rangement, nil : jamais rangée. Ranger ne touche ni
    /// `updatedAt` ni `lastModifiedByDeviceId`.
    var shelfUpdatedAt: Date?

    static let knownKeywords: Set<String> = ["math", "list", "code", "timer", VaultEnvelope.keyword]

    /// Note sécurisée (« vault » en première ligne) : corps chiffré au repos.
    var isVault: Bool { keyword == VaultEnvelope.keyword || VaultEnvelope.isSealed(content) }

    /// Note vide, qu'on peut jeter sans rien perdre : ni texte (une pièce
    /// jointe compte comme du texte), ni titre, ni épingle, pas archivée. Le
    /// nettoyage des notes vides et la navigation ne suppriment qu'elles, et
    /// seules elles se suppriment sans confirmation. Une note rangée n'est
    /// jamais vide (« thème : Courses » seul, absorbé, laisse un texte vide et
    /// une étagère). Même règle qu'Android (domain/EmptyNotes.kt).
    var isDisposable: Bool {
        content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isPinned && !archived && shelf == nil
    }

    init(
        id: Int64? = nil,
        uuid: String = UUID().uuidString.lowercased(),
        content: String = "",
        keyword: String = "",
        title: String = "",
        position: Int = 0,
        isPinned: Bool = false,
        archived: Bool = false,
        isDeleted: Bool = false,
        deletedAt: Date? = nil,
        lastSyncedAt: Date? = nil,
        lastModifiedByDeviceId: String = DeviceIdentity.currentDeviceID,
        aiSummary: String = "",
        aiLastProcessedAt: Date? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        shelf: String? = nil,
        shelfUpdatedAt: Date? = nil
    ) {
        self.id = id
        self.uuid = uuid
        self.content = content
        self.keyword = keyword
        self.title = title
        self.position = position
        self.isPinned = isPinned
        self.archived = archived
        self.isDeleted = isDeleted
        self.deletedAt = deletedAt
        self.lastSyncedAt = lastSyncedAt
        self.lastModifiedByDeviceId = lastModifiedByDeviceId
        self.aiSummary = aiSummary
        self.aiLastProcessedAt = aiLastProcessedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.shelf = NoteShelves.normalizedName(shelf)
        self.shelfUpdatedAt = shelfUpdatedAt
        detectKeyword()
    }

    mutating func detectKeyword() {
        keyword = Note.detectedKeyword(in: content)
    }

    /// Mot-clé (mode) que donne la première ligne de `content`, "" : texte ordinaire.
    static func detectedKeyword(in content: String) -> String {
        let rawFirstLine = content.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces) ?? ""
        let firstLine = rawFirstLine.lowercased()

        if Note.knownKeywords.contains(firstLine) {
            return firstLine
        }

        if let colonIndex = rawFirstLine.firstIndex(of: ":") {
            let possibleKeyword = String(rawFirstLine[..<colonIndex]).trimmingCharacters(in: .whitespaces).lowercased()
            if Note.knownKeywords.contains(possibleKeyword) {
                return possibleKeyword
            }
        }

        return ""
    }

    var effectiveTitle: String {
        let explicitTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicitTitle.isEmpty {
            return explicitTitle
        }

        let lines = content.components(separatedBy: .newlines)
        guard let firstNonEmptyRaw = lines.first(where: {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return ""
        }

        if let colonIndex = firstNonEmptyRaw.firstIndex(of: ":") {
            let possibleKeyword = String(firstNonEmptyRaw[..<colonIndex])
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
            if Note.knownKeywords.contains(possibleKeyword) {
                let customTitle = String(firstNonEmptyRaw[firstNonEmptyRaw.index(after: colonIndex)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return customTitle.isEmpty ? possibleKeyword : customTitle
            }
        }

        return firstNonEmptyRaw
    }
}

// MARK: - GRDB Conformances

extension Note: TableRecord, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "note"

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    init(row: Row) {
        id = row["id"]
        uuid = row["uuid"] ?? UUID().uuidString.lowercased()
        content = row["content"]
        keyword = row["keyword"]
        title = row["title"]
        position = row["position"]
        isPinned = row["isPinned"]
        archived = row["archived"] ?? false
        isDeleted = row["isDeleted"] ?? false
        deletedAt = row["deletedAt"]
        lastSyncedAt = row["lastSyncedAt"]
        lastModifiedByDeviceId = row["lastModifiedByDeviceId"] ?? ""
        aiSummary = row["aiSummary"] ?? ""
        aiLastProcessedAt = row["aiLastProcessedAt"]
        createdAt = row["createdAt"]
        updatedAt = row["updatedAt"]
        shelf = row["shelf"]
        shelfUpdatedAt = row["shelfUpdatedAt"]
    }

    func encode(to container: inout PersistenceContainer) {
        container["id"] = id
        container["uuid"] = uuid
        container["content"] = content
        container["keyword"] = keyword
        container["title"] = title
        container["position"] = position
        container["isPinned"] = isPinned
        container["archived"] = archived
        container["isDeleted"] = isDeleted
        container["deletedAt"] = deletedAt
        container["lastSyncedAt"] = lastSyncedAt
        container["lastModifiedByDeviceId"] = lastModifiedByDeviceId
        container["aiSummary"] = aiSummary
        container["aiLastProcessedAt"] = aiLastProcessedAt
        container["createdAt"] = createdAt
        container["updatedAt"] = updatedAt
        container["shelf"] = isVault ? nil : shelf
        container["shelfUpdatedAt"] = shelfUpdatedAt
    }

    /// Colonnes qu'une mise à jour ordinaire écrit : toutes sauf l'étagère,
    /// qui ne s'écrit que par `Note.setShelf` (ou par la fusion d'une synchro).
    /// Une copie en mémoire restée en retard ne ramène jamais une étagère en arrière.
    static let columnsExceptShelf: [String] = [
        "id", "uuid", "content", "keyword", "title", "position", "isPinned", "archived", "isDeleted", "deletedAt",
        "lastSyncedAt", "lastModifiedByDeviceId", "aiSummary", "aiLastProcessedAt", "createdAt", "updatedAt",
    ]
}

// MARK: - CRUD

extension Note {
    static func fetchAll() -> [Note] {
        fetchAll(includeDeleted: false)
    }

    /// Comme `fetchAll()`, mais nil quand la lecture échoue : qui retire ce
    /// qui n'est plus dans la base (minuteurs, rappels) ne doit pas prendre
    /// une erreur de lecture pour une base vide.
    static func fetchAllIfReadable() -> [Note]? {
        read(includeDeleted: false)
    }

    static func fetchAllIncludingDeleted() -> [Note] {
        fetchAll(includeDeleted: true)
    }

    private static func fetchAll(includeDeleted: Bool) -> [Note] {
        read(includeDeleted: includeDeleted) ?? []
    }

    private static func read(includeDeleted: Bool) -> [Note]? {
        let dbQueue = DatabaseManager.shared.getDBQueue()
        do {
            return try dbQueue.read { db in
                var request = Note
                    .order(Column("isPinned").desc, Column("createdAt").desc, Column("id").desc)
                if !includeDeleted {
                    request = request.filter(Column("isDeleted") == false)
                }
                return try request.fetchAll(db)
            }
        } catch {
            print("[Note] fetchAll error: \(error)")
            return nil
        }
    }

    static func fetchByID(_ id: Int64) -> Note? {
        let dbQueue = DatabaseManager.shared.getDBQueue()
        do {
            return try dbQueue.read { db in
                try Note.fetchOne(db, key: id)
            }
        } catch {
            print("[Note] fetchByID error: \(error)")
            return nil
        }
    }

    static func fetchByUUID(_ uuid: String) -> Note? {
        let dbQueue = DatabaseManager.shared.getDBQueue()
        do {
            return try dbQueue.read { db in
                try Note.filter(Column("uuid") == uuid).fetchOne(db)
            }
        } catch {
            print("[Note] fetchByUUID error: \(error)")
            return nil
        }
    }

    @discardableResult
    /// `preservingDates` : import d'une note qui existait ailleurs, ses dates
    /// d'origine sont gardées.
    static func create(_ note: Note, preservingDates: Bool = false) -> Note {
        var newNote = note
        // Vide ou inutilisable comme nom de dossier : un nouvel UUID.
        if !NoteIdentifier.isValidUUID(newNote.uuid) {
            newNote.uuid = UUID().uuidString.lowercased()
        }
        if !preservingDates {
            newNote.createdAt = Date()
            newNote.updatedAt = Date()
        }
        newNote.lastModifiedByDeviceId = DeviceIdentity.currentDeviceID
        if newNote.isVault { newNote.shelf = nil }
        let dbQueue = DatabaseManager.shared.getDBQueue()
        do {
            try dbQueue.write { db in
                try newNote.insert(db)
            }
            return newNote
        } catch {
            print("[Note] create error: \(error)")
            return newNote
        }
    }

    static func update(_ note: Note) {
        var updated = note
        updated.updatedAt = Date()
        updated.detectKeyword()
        updated.lastModifiedByDeviceId = DeviceIdentity.currentDeviceID
        let dbQueue = DatabaseManager.shared.getDBQueue()
        do {
            try dbQueue.write { db in
                try updated.update(db, columns: columnsExceptShelf)
                if updated.isVault, let id = updated.id { try clearShelfOfVaultNote(db, id: id, now: updated.updatedAt) }
            }
        } catch {
            print("[Note] update error: \(error)")
        }
    }

    /// Une note qui passe au coffre perd son étagère, datée de maintenant (et
    /// après le rangement d'avant, `NoteShelves.stamp`) pour que le retrait se
    /// propage. Rien quand elle n'en avait pas.
    private static func clearShelfOfVaultNote(_ db: Database, id: Int64, now: Date) throws {
        guard let row = try Row.fetchOne(db, sql: "SELECT shelfUpdatedAt FROM note WHERE id = ? AND shelf IS NOT NULL",
                                         arguments: [id]) else { return }
        let previous = Date.fromDatabaseValue(row[0] as DatabaseValue)
        try db.execute(
            sql: "UPDATE note SET shelf = NULL, shelfUpdatedAt = ? WHERE id = ?",
            arguments: [NoteShelves.stamp(now: now, after: previous), id]
        )
    }

    /// Range la note (`nil` : la retire de son étagère). Seuls `shelf` et
    /// `shelfUpdatedAt` changent : ni le texte, ni `updatedAt`, ni
    /// `lastModifiedByDeviceId` — pas de conflit de texte. La date est `now`,
    /// et toujours après le rangement d'avant (`NoteShelves.stamp`). Une note
    /// du coffre n'est jamais rangée. Faux : rien n'a changé (même étagère,
    /// coffre, note absente).
    @discardableResult
    static func setShelf(_ name: String?, forUUID uuid: String, at now: Date = Date()) -> Bool {
        let shelf = NoteShelves.normalizedName(name)
        let dbQueue = DatabaseManager.shared.getDBQueue()
        do {
            return try dbQueue.write { db -> Bool in
                guard let row = try Note.filter(Column("uuid") == uuid).fetchOne(db), !row.isVault,
                      row.shelf != shelf else { return false }
                try db.execute(
                    sql: "UPDATE note SET shelf = ?, shelfUpdatedAt = ? WHERE uuid = ?",
                    arguments: [shelf, NoteShelves.stamp(now: now, after: row.shelfUpdatedAt), uuid]
                )
                return true
            }
        } catch {
            print("[Note] setShelf error: \(error)")
            return false
        }
    }

    /// Note créée ici avec une ligne « thème : X » (barre ⌘K, partage, note
    /// nouvelle avec du texte) : rangée tout de suite, la ligne devient
    /// l'étagère. L'import a sa propre règle (`NoteShelves.finalLine`).
    static func shelvingTypedLine(_ note: Note, now: Date = Date()) -> Note {
        guard !note.isVault, note.shelf == nil, let absorbed = NoteShelves.absorb(note.content, previous: nil) else { return note }
        var shelved = note
        shelved.content = absorbed.content
        shelved.detectKeyword()
        shelved.shelf = absorbed.shelf
        shelved.shelfUpdatedAt = CloudNoteDTO.wholeMilliseconds(now)
        return shelved
    }

    /// Ligne « thème : X » tapée dans la note depuis son ouverture (`baseline`) :
    /// elle quitte le texte et devient l'étagère, quand on quitte la note. Le
    /// texte change comme une frappe (date, appareil). Nil : rien à absorber.
    @discardableResult
    static func absorbTypedShelfLine(id: Int64, baseline: String?, now: Date = Date()) -> Note? {
        let dbQueue = DatabaseManager.shared.getDBQueue()
        do {
            return try dbQueue.write { db -> Note? in
                guard var row = try Note.fetchOne(db, key: id), !row.isDeleted, !row.isVault,
                      let absorbed = NoteShelves.absorb(row.content, previous: baseline) else { return nil }
                row.content = absorbed.content
                row.detectKeyword()
                row.updatedAt = now
                row.lastModifiedByDeviceId = DeviceIdentity.currentDeviceID
                row.shelfUpdatedAt = NoteShelves.stamp(now: now, after: row.shelfUpdatedAt)
                row.shelf = absorbed.shelf
                try row.update(db)
                return row
            }
        } catch {
            print("[Note] absorbTypedShelfLine error: \(error)")
            return nil
        }
    }

    /// Titre, épingle et archive seuls, quand ils ont changé : le texte n'est
    /// pas touché (note sécurisée dont le texte attend le coffre).
    static func updateMetadata(_ note: Note) {
        guard let id = note.id else { return }
        let dbQueue = DatabaseManager.shared.getDBQueue()
        do {
            try dbQueue.write { db in
                try db.execute(
                    sql: """
                    UPDATE note
                    SET title = ?, isPinned = ?, archived = ?, updatedAt = ?, lastModifiedByDeviceId = ?
                    WHERE id = ? AND (title IS NOT ? OR isPinned IS NOT ? OR archived IS NOT ?)
                    """,
                    arguments: [note.title, note.isPinned, note.archived, Date(), DeviceIdentity.currentDeviceID,
                                id, note.title, note.isPinned, note.archived]
                )
            }
        } catch {
            print("[Note] updateMetadata error: \(error)")
        }
    }

    /// Enregistre une frappe : le texte seulement (contenu, mot-clé, date,
    /// appareil). Titre, épingle, archive et état de synchro restent ceux de
    /// la base : une copie en mémoire restée en retard sur une synchro ne les
    /// ramène jamais en arrière. Une note supprimée ailleurs pendant la frappe
    /// revit : la frappe est la version la plus récente.
    static func updateText(_ note: Note) {
        guard let id = note.id else { return }
        var typed = note
        typed.detectKeyword()
        let dbQueue = DatabaseManager.shared.getDBQueue()
        do {
            try dbQueue.write { db in
                try db.execute(
                    sql: """
                    UPDATE note
                    SET content = ?,
                        keyword = ?,
                        updatedAt = ?,
                        lastModifiedByDeviceId = ?,
                        isDeleted = 0,
                        deletedAt = NULL
                    WHERE id = ?
                    """,
                    arguments: [typed.content, typed.keyword, Date(), DeviceIdentity.currentDeviceID, id]
                )
                if typed.isVault { try clearShelfOfVaultNote(db, id: id, now: Date()) }
            }
        } catch {
            print("[Note] updateText error: \(error)")
        }
    }

    static func delete(_ note: Note) {
        guard note.id != nil else { return }
        softDelete(note)
    }

    static func softDelete(_ note: Note) {
        guard let id = note.id else { return }
        let dbQueue = DatabaseManager.shared.getDBQueue()
        do {
            try dbQueue.write { db in
                try db.execute(
                    sql: """
                    UPDATE note
                    SET isDeleted = 1,
                        deletedAt = ?,
                        updatedAt = ?,
                        lastModifiedByDeviceId = ?
                    WHERE id = ?
                    """,
                    arguments: [Date(), Date(), DeviceIdentity.currentDeviceID, id]
                )
            }
        } catch {
            print("[Note] delete error: \(error)")
        }
    }

    /// Ce qu'a donné une note reçue d'une synchro.
    struct SyncMergeResult: Equatable {
        /// La note telle qu'elle est en base après coup : la version reçue si
        /// elle l'a emporté, sinon la ligne d'ici, intacte.
        let stored: CloudNoteDTO
        /// La version reçue a été écrite.
        let written: Bool
        /// Elle a supprimé une note qui était vivante ici.
        let deletedHere: Bool
    }

    /// Fusionne une note reçue (Nextcloud ou Wi-Fi) en une seule transaction :
    /// la ligne est relue au moment d'écrire, et la version reçue n'est écrite
    /// que si elle l'emporte sur elle (`SyncEngine.resolveConflict`). Une
    /// modification enregistrée pendant la synchro n'est donc jamais remplacée
    /// par une version plus ancienne. Nil : identifiant refusé, ou la base n'a
    /// pas pu écrire.
    static func mergeFromSync(_ incoming: CloudNoteDTO, lastSyncedAt: Date?) -> SyncMergeResult? {
        guard NoteIdentifier.isValidUUID(incoming.uuid) else {
            NSLog("AlphaNote — synchro : note refusée, identifiant invalide.")
            return nil
        }
        let dbQueue = DatabaseManager.shared.getDBQueue()
        do {
            return try dbQueue.write { db -> SyncMergeResult in
                guard var existing = try Note.filter(Column("uuid") == incoming.uuid).fetchOne(db) else {
                    var inserted = NoteShelves.mergedVersion(local: nil, incoming: incoming)
                        .toNote(existingID: nil, lastSyncedAt: lastSyncedAt)
                    try inserted.insert(db)
                    return SyncMergeResult(stored: CloudNoteDTO(note: inserted), written: true, deletedHere: false)
                }
                let current = CloudNoteDTO(note: existing)
                let winner = NoteShelves.mergedVersion(local: current, incoming: incoming)
                guard winner != current else {
                    return SyncMergeResult(stored: current, written: false, deletedHere: false)
                }
                existing.takeSyncedFields(of: winner.toNote(existingID: existing.id, lastSyncedAt: lastSyncedAt))
                try existing.update(db)
                return SyncMergeResult(stored: CloudNoteDTO(note: existing), written: true,
                                       deletedHere: existing.isDeleted && !current.isDeleted)
            }
        } catch {
            print("[Note] mergeFromSync error: \(error)")
            return nil
        }
    }

    /// Nettoyage automatique d'une note vide (réglage « auto-cleanup ») et
    /// navigation : elle n'est supprimée que si elle est encore vide en base
    /// (`isDisposable` : une synchro a pu la remplir, la renommer, l'épingler
    /// ou l'archiver depuis) et si sa dernière version vient de cet appareil
    /// (celle d'un autre appareil est laissée à son propre nettoyage). La
    /// suppression est datée juste après cette version vide, pas maintenant :
    /// un texte tapé ailleurs après elle l'emporte toujours, et la même version
    /// vide, sur un autre appareil, perd et disparaît.
    @discardableResult
    static func deleteIfStillBlank(_ note: Note, now: Date = Date()) -> Bool {
        guard let id = note.id else { return false }
        let dbQueue = DatabaseManager.shared.getDBQueue()
        do {
            return try dbQueue.write { db -> Bool in
                guard var row = try Note.fetchOne(db, key: id), !row.isDeleted, row.isDisposable,
                      row.lastModifiedByDeviceId.isEmpty || row.lastModifiedByDeviceId == DeviceIdentity.currentDeviceID
                else { return false }
                row.isDeleted = true
                row.deletedAt = now
                row.updatedAt = CloudNoteDTO.wholeMilliseconds(row.updatedAt).addingTimeInterval(0.001)
                row.lastModifiedByDeviceId = DeviceIdentity.currentDeviceID
                try row.update(db)
                return true
            }
        } catch {
            print("[Note] deleteIfStillBlank error: \(error)")
            return false
        }
    }

    /// Champs qu'une version reçue d'une synchro remplace (le résumé IA reste
    /// s'il n'en apporte pas).
    private mutating func takeSyncedFields(of note: Note) {
        content = note.content
        keyword = note.keyword
        title = note.title
        position = note.position
        isPinned = note.isPinned
        archived = note.archived
        isDeleted = note.isDeleted
        deletedAt = note.deletedAt
        lastSyncedAt = note.lastSyncedAt
        lastModifiedByDeviceId = note.lastModifiedByDeviceId
        if !note.aiSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            aiSummary = note.aiSummary
        }
        if note.aiLastProcessedAt != nil {
            aiLastProcessedAt = note.aiLastProcessedAt
        }
        createdAt = note.createdAt
        updatedAt = note.updatedAt
        shelf = note.shelf
        shelfUpdatedAt = note.shelfUpdatedAt
    }

    static func markLastSynced(forUUID uuid: String, at date: Date) {
        let dbQueue = DatabaseManager.shared.getDBQueue()
        do {
            try dbQueue.write { db in
                try db.execute(
                    sql: "UPDATE note SET lastSyncedAt = ? WHERE uuid = ?",
                    arguments: [date, uuid]
                )
            }
        } catch {
            print("[Note] markLastSynced error: \(error)")
        }
    }

    /// Retire les suppressions plus anciennes que `cutoff`, sauf les notes de `keeping`.
    static func purgeDeleted(before cutoff: Date, keeping kept: Set<String> = []) {
        let dbQueue = DatabaseManager.shared.getDBQueue()
        do {
            try dbQueue.write { db in
                let uuids = try String.fetchAll(
                    db, sql: "SELECT uuid FROM note WHERE isDeleted = 1 AND deletedAt IS NOT NULL AND deletedAt < ?",
                    arguments: [cutoff]
                ).filter { !kept.contains($0) }
                for uuid in uuids {
                    try db.execute(sql: "DELETE FROM note WHERE uuid = ? AND isDeleted = 1", arguments: [uuid])
                }
            }
        } catch {
            print("[Note] purgeDeleted error: \(error)")
        }
    }
}
