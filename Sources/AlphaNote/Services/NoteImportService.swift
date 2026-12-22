import Foundation

struct NoteImportReport {
    let source: String
    let scanned: Int
    let imported: Int
    let skippedDuplicates: Int
    let skippedEmpty: Int
    let failed: Int
    /// Notes déjà importées, complétées par ce passage (dossier → thème, date d'origine).
    var updated: Int = 0
    /// Notes de la corbeille de la source, laissées de côté.
    var skippedTrashed: Int = 0
    /// Notes sécurisées (« vault » en première ligne) non importées : coffre
    /// fermé, elles auraient été écrites en clair.
    var skippedVault: Int = 0
    /// Notes dont le texte portait une pièce jointe (photo, dessin, tableau) :
    /// seul le texte est importé.
    var withAttachments: Int = 0

    var summary: String {
        if scanned == 0 {
            return "\(source) : aucune note trouvée."
        }
        var parts = ["\(imported) importée(s) sur \(scanned)"]
        if updated > 0 { parts.append("\(updated) déjà là, complétée(s) (thème, date)") }
        if skippedDuplicates > 0 { parts.append("\(skippedDuplicates) doublon(s) ignoré(s)") }
        if skippedEmpty > 0 { parts.append("\(skippedEmpty) vide(s) ou verrouillée(s)") }
        if skippedTrashed > 0 { parts.append("\(skippedTrashed) dans la corbeille") }
        if failed > 0 { parts.append("\(failed) en échec") }
        if withAttachments > 0 { parts.append("\(withAttachments) avec des pièces jointes, non importées (seul le texte l'est)") }
        if skippedVault > 0 {
            parts.append("\(skippedVault) note(s) sécurisée(s) non importée(s) : ouvre d'abord le coffre, puis relance l'import")
        }
        return "\(source) : " + parts.joined(separator: ", ") + "."
    }
}

enum NoteImportError: LocalizedError {
    case invalidConfiguration(String)
    case commandFailed(String)
    case commandTimedOut
    case deniedAppleEvents
    case invalidAppleNotesPayload

    var errorDescription: String? {
        switch self {
        case let .invalidConfiguration(message):
            return message
        case let .commandFailed(message):
            return message
        case .commandTimedOut:
            return "L'import depuis Apple Notes a pris trop de temps. Ouvre Apple Notes, puis réessaie en gardant AlphaNote au premier plan."
        case .deniedAppleEvents:
            return "Accès à Apple Notes refusé : autorise AlphaNote dans Réglages Système › Confidentialité et sécurité › Automatisation, puis réessaie."
        case .invalidAppleNotesPayload:
            return "Apple Notes a renvoyé une réponse inattendue."
        }
    }
}

final class NoteImportService {
    static let shared = NoteImportService()

    private init() {}

    func importNextcloudNotes(
        serverURL: String,
        username: String,
        password: String,
        folderPath: String,
        vault: VaultImportAccess? = nil
    ) async throws -> NoteImportReport {
        let cleanedServer = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedFolder = folderPath.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanedServer.isEmpty else {
            throw NoteImportError.invalidConfiguration("L'adresse du serveur Nextcloud manque.")
        }
        guard !cleanedUsername.isEmpty else {
            throw NoteImportError.invalidConfiguration("L'identifiant Nextcloud manque.")
        }
        guard !cleanedPassword.isEmpty else {
            throw NoteImportError.invalidConfiguration("Le mot de passe d'application Nextcloud manque.")
        }
        guard !cleanedFolder.isEmpty else {
            throw NoteImportError.invalidConfiguration("Le dossier de notes Nextcloud manque.")
        }

        let client = try NextcloudWebDAVClient(
            serverURL: cleanedServer,
            username: cleanedUsername,
            password: cleanedPassword
        )
        let remoteFiles = try await client.listTextFiles(relativeFolderPath: cleanedFolder, recursive: true)

        let entries: [ImportEntry] = remoteFiles.map { file in
            ImportEntry(
                title: titleFromPath(file.path),
                content: normalizeImportedText(file.content)
            )
        }

        let report = importEntries(entries, source: "Nextcloud Notes", vault: vault)
        notifyNotesChanged()
        return report
    }

    /// Importe Apple Notes en gardant ce qui range les notes : le dossier
    /// devient le thème, les dates d'origine sont conservées, la corbeille
    /// (« Suppressions récentes ») est laissée de côté. Relancer l'import
    /// complète les notes déjà importées sans les dupliquer.
    func importAppleNotes(vault: VaultImportAccess? = nil) throws -> NoteImportReport {
        let rawNotes = try fetchAppleNotesInBatches()
        let kept = rawNotes.filter { !Self.isTrashFolder($0.folder) }
        let entries: [ImportEntry] = kept.map(Self.entry(from:))

        var report = importEntries(entries, source: "Apple Notes", vault: vault)
        report.skippedTrashed = rawNotes.count - kept.count
        notifyNotesChanged()
        return report
    }

    /// Dossier « Suppressions récentes » d'Apple Notes, dans les langues courantes.
    static func isTrashFolder(_ folder: String?) -> Bool {
        guard let folder else { return false }
        return trashFolderKeys.contains(NoteThemes.key(folder))
    }

    private static let trashFolderKeys: Set<String> = Set([
        "Recently Deleted", "Suppressions récentes", "Supprimées récemment", "Onlangs verwijderd",
        "Zuletzt gelöscht", "Eliminados recientemente", "Eliminati di recente",
    ].map(NoteThemes.key))

    /// Dossier par défaut : il ne dit rien du sujet, la note reste sans thème écrit.
    private static let defaultFolderKeys: Set<String> = Set(["Notes", "Notities", "Notizen", "Notas", "Note"].map(NoteThemes.key))

    static func theme(fromFolder folder: String?) -> String? {
        guard let folder else { return nil }
        let name = NoteThemes.normalized(folder)
        guard !name.isEmpty, !defaultFolderKeys.contains(NoteThemes.key(name)) else { return nil }
        return name
    }

    private static func entry(from dto: AppleNoteDTO) -> ImportEntry {
        ImportEntry(
            title: (dto.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            content: dto.plaintext ?? "",
            theme: theme(fromFolder: dto.folder),
            createdAt: dto.created.flatMap(Self.isoDate),
            updatedAt: dto.modified.flatMap(Self.isoDate)
        )
    }

    private static func isoDate(_ raw: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: raw)
    }

    /// `vault` : le coffre, ouvert au début de l'import (`VaultKeyring.importAccess`).
    /// Sans lui, les notes sécurisées sont laissées de côté, jamais écrites en clair.
    func importEntries(_ entries: [ImportEntry], source: String, vault: VaultImportAccess? = nil) -> NoteImportReport {
        let existing = Note.fetchAllIncludingDeleted()
        // Une note déjà importée se reconnaît même après avoir reçu un thème,
        // et une note sécurisée par son texte en clair (coffre ouvert).
        // Deux clés : celle de l'import (titre enregistré, sinon première ligne
        // telle quelle : « list: Courses » reste « list: Courses ») et l'ancienne
        // (`effectiveTitle`, qui retire le mot-clé), pour reconnaître aussi une
        // note écrite ici ou venue d'un fichier nommé d'après son titre.
        func keys(of note: Note) -> [String] {
            let content = VaultEnvelope.isSealed(note.content) ? vault?.open(note.content) ?? note.content : note.content
            let body = normalizeImportedText(NoteThemes.removingTheme(from: content))
            return [importKey(title: note.title, body: body), dedupeKey(title: note.effectiveTitle, content: body)]
        }
        var dedupeSet = Set(existing.flatMap(keys(of:)))
        var liveByKey: [String: Note] = [:]
        for note in existing where !note.isDeleted && !note.isVault {
            for key in keys(of: note) { liveByKey[key] = note }
        }
        var nextPosition = (existing.map(\.position).max() ?? -1) + 1

        var imported = 0
        var updated = 0
        var skippedDuplicates = 0
        var skippedEmpty = 0
        var failed = 0
        var skippedVault = 0
        // Seules les notes importées ici, sans leurs pièces jointes : un
        // doublon ou une note du coffre laissée de côté ne l'est pas « sans
        // ses pièces jointes ».
        var withAttachments = 0

        for entry in entries {
            let cleanedTitle = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanedContent = normalizeImportedText(entry.content)
            if cleanedTitle.isEmpty && cleanedContent.isEmpty {
                skippedEmpty += 1
                continue
            }
            if cleanedContent.isEmpty {
                skippedEmpty += 1
                continue
            }

            let finalTitle = cleanedTitle.isEmpty ? fallbackTitle(from: cleanedContent) : cleanedTitle
            // Titre laissé libre quand c'est déjà la première ligne : il suivra le texte.
            let storedTitle = finalTitle == fallbackTitle(from: cleanedContent) ? "" : finalTitle
            let key = importKey(title: storedTitle, body: normalizeImportedText(NoteThemes.removingTheme(from: cleanedContent)))
            if dedupeSet.contains(key) {
                if let live = liveByKey[key], complete(live, with: entry) {
                    updated += 1
                } else {
                    skippedDuplicates += 1
                }
                continue
            }

            var note = Note(position: nextPosition)
            note.title = storedTitle
            note.content = cleanedContent
            note.detectKeyword()
            // Une dernière ligne « thème : … » (export Markdown) devient
            // l'étagère ; le dossier d'origine n'en donne une qu'à une note qui
            // n'en a pas (comme `complete`). Une note sécurisée n'en a jamais.
            if !note.isVault {
                let absorbed = NoteShelves.finalLine(cleanedContent)
                if let absorbed {
                    note.content = absorbed.content
                    note.detectKeyword()
                }
                if let shelf = absorbed?.shelf ?? entry.theme {
                    note.shelf = NoteShelves.normalizedName(shelf)
                    note.shelfUpdatedAt = CloudNoteDTO.wholeMilliseconds(Date())
                }
            }
            // Note sécurisée : écrite chiffrée, jamais en clair (la synchro
            // l'enverrait). Coffre fermé : laissée de côté, le compte rendu le
            // dit, un nouvel import la reprendra.
            if note.isVault, !VaultEnvelope.isSealed(note.content) {
                guard let sealed = vault?.seal(note.content) else {
                    skippedVault += 1
                    continue
                }
                note.content = sealed
            }
            if let createdAt = entry.createdAt {
                note.createdAt = createdAt
                note.updatedAt = entry.updatedAt ?? createdAt
            }

            let created = Note.create(note, preservingDates: entry.createdAt != nil)
            if created.id == nil {
                failed += 1
                continue
            }

            dedupeSet.insert(key)
            nextPosition += 1
            imported += 1
            if entry.content.contains(Self.attachmentPlaceholder) { withAttachments += 1 }
        }

        var report = NoteImportReport(
            source: source,
            scanned: entries.count,
            imported: imported,
            skippedDuplicates: skippedDuplicates,
            skippedEmpty: skippedEmpty,
            failed: failed,
            updated: updated
        )
        report.skippedVault = skippedVault
        report.withAttachments = withAttachments
        return report
    }

    /// Complète une note importée par une version précédente : étagère tirée
    /// du dossier si elle n'en a pas, date de création d'origine. Faux : rien à faire.
    private func complete(_ note: Note, with entry: ImportEntry) -> Bool {
        var shelved = false
        if let theme = entry.theme, note.shelf == nil, !note.isVault {
            shelved = Note.setShelf(theme, forUUID: note.uuid)
        }
        var completed = note
        if let createdAt = entry.createdAt, abs(note.createdAt.timeIntervalSince(createdAt)) > 86_400 {
            completed.createdAt = createdAt
        }
        guard completed != note else { return shelved }
        Note.update(completed)
        return true
    }

    private func notifyNotesChanged() {
        Task { @MainActor in
            NotificationCenter.default.post(name: .alphaNoteDidSync, object: nil)
            SyncEngine.shared.notifyLocalChange()
        }
    }

    /// Clé d'une note à l'import : le titre enregistré, sinon sa première ligne
    /// (même calcul pour une note déjà là et pour une entrée), et son texte sans
    /// ligne de thème.
    private func importKey(title: String, body: String) -> String {
        let stored = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return dedupeKey(title: stored.isEmpty ? fallbackTitle(from: body) : stored, content: body)
    }

    private func dedupeKey(title: String, content: String) -> String {
        let normalizedTitle = title
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedContent = content
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(normalizedTitle)|\(normalizedContent)"
    }

    private func titleFromPath(_ path: String) -> String {
        let clean = (path as NSString).lastPathComponent
        let base = (clean as NSString).deletingPathExtension
        let humanized = base.replacingOccurrences(of: "_", with: " ")
        return humanized.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func fallbackTitle(from content: String) -> String {
        if let firstNonEmpty = content
            .components(separatedBy: .newlines)
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty }) {
            return String(firstNonEmpty.prefix(80))
        }
        return "Imported note"
    }

    /// Apple Notes met ce caractère de remplacement à la place d'une pièce
    /// jointe (photo, dessin, tableau) dans le texte brut.
    private static let attachmentPlaceholder = "\u{FFFC}"

    private func normalizeImportedText(_ text: String) -> String {
        let normalizedNewlines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")

        // Le caractère de pièce jointe est retiré, et la ligne qu'il occupait seul avec.
        let lines = normalizedNewlines
            .components(separatedBy: .newlines)
            .compactMap { raw -> String? in
                let line = raw.replacingOccurrences(of: Self.attachmentPlaceholder, with: "")
                if line != raw, line.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
                return line.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            }

        return lines
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func fetchAppleNotesInBatches() throws -> [AppleNoteDTO] {
        var offset = 0
        let batchSize = 20
        var collected: [AppleNoteDTO] = []
        var expectedTotal: Int?
        var guardLoopCount = 0

        while true {
            let batch: AppleNotesBatchDTO
            do {
                batch = try runAppleNotesBatch(offset: offset, limit: batchSize)
            } catch let noteError as NoteImportError {
                switch noteError {
                case .commandTimedOut:
                    throw NoteImportError.commandFailed("Apple Notes n'a pas répondu à temps (à partir de la note \(offset + 1)).")
                default:
                    throw noteError
                }
            } catch {
                throw NoteImportError.commandFailed("Apple Notes a échoué à partir de la note \(offset + 1) : \(error.localizedDescription)")
            }
            if batch.offset != offset {
                throw NoteImportError.commandFailed("Apple Notes a renvoyé un lot de notes inattendu.")
            }
            if expectedTotal == nil {
                expectedTotal = max(0, batch.total)
            }

            if batch.notes.isEmpty {
                break
            }

            collected.append(contentsOf: batch.notes)
            offset += batch.notes.count
            guardLoopCount += 1

            if let expectedTotal, offset >= expectedTotal {
                break
            }

            if guardLoopCount > 2_000 {
                throw NoteImportError.commandFailed("Import interrompu : Apple Notes a renvoyé trop de lots de notes.")
            }
        }

        return collected
    }

    private func runAppleNotesBatch(offset: Int, limit: Int) throws -> AppleNotesBatchDTO {
        let script = """
        function run(argv) {
            var offset = parseInt(argv[0], 10);
            if (isNaN(offset) || offset < 0) offset = 0;
            var limit = parseInt(argv[1], 10);
            if (isNaN(limit) || limit < 1) limit = 120;

            var notesApp = Application("Notes");
            var notes = notesApp.notes();
            var total = notes.length;
            var end = offset + limit;
            if (end > total) end = total;

            var rows = [];
            for (var i = offset; i < end; i++) {
                var n = notes[i];
                var title = "";
                var plain = "";
                var folder = null;
                var created = null;
                var modified = null;
                try { title = String(n.name()); } catch (e) { title = ""; }
                try { plain = String(n.plaintext()); } catch (e) { plain = ""; }
                try { folder = String(n.container().name()); } catch (e) { folder = null; }
                try { created = n.creationDate().toISOString(); } catch (e) { created = null; }
                try { modified = n.modificationDate().toISOString(); } catch (e) { modified = null; }
                rows.push({
                    name: title,
                    plaintext: plain,
                    folder: folder,
                    created: created,
                    modified: modified
                });
            }
            return JSON.stringify({
                total: total,
                offset: offset,
                notes: rows
            });
        }
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", script, "\(offset)", "\(limit)"]

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        var outputData = Data()
        var errorData = Data()
        let dataLock = NSLock()

        outputPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            dataLock.lock()
            outputData.append(chunk)
            dataLock.unlock()
        }

        errorPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            dataLock.lock()
            errorData.append(chunk)
            dataLock.unlock()
        }

        try process.run()
        let timeoutSeconds: TimeInterval = 60
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        if process.isRunning {
            process.terminate()
            outputPipe.fileHandleForReading.readabilityHandler = nil
            errorPipe.fileHandleForReading.readabilityHandler = nil
            throw NoteImportError.commandTimedOut
        }

        outputPipe.fileHandleForReading.readabilityHandler = nil
        errorPipe.fileHandleForReading.readabilityHandler = nil

        let outputTail = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let errorTail = errorPipe.fileHandleForReading.readDataToEndOfFile()
        dataLock.lock()
        outputData.append(outputTail)
        errorData.append(errorTail)
        let output = String(data: outputData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let errorText = String(data: errorData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        dataLock.unlock()

        guard process.terminationStatus == 0 else {
            let lower = errorText.lowercased()
            if errorText.contains("-1743") || lower.contains("not authorized to send apple events") {
                throw NoteImportError.deniedAppleEvents
            }
            throw NoteImportError.commandFailed(errorText.isEmpty ? "L'export depuis Apple Notes a échoué." : errorText)
        }

        guard !output.isEmpty else {
            throw NoteImportError.invalidAppleNotesPayload
        }

        guard let data = output.data(using: .utf8) else {
            throw NoteImportError.invalidAppleNotesPayload
        }
        let decoder = JSONDecoder()
        return try decoder.decode(AppleNotesBatchDTO.self, from: data)
    }
}

struct ImportEntry {
    let title: String
    let content: String
    var theme: String?
    var createdAt: Date?
    var updatedAt: Date?
}

private struct AppleNoteDTO: Decodable {
    let name: String?
    let plaintext: String?
    let folder: String?
    let created: String?
    let modified: String?
}

private struct AppleNotesBatchDTO: Decodable {
    let total: Int
    let offset: Int
    let notes: [AppleNoteDTO]
}
