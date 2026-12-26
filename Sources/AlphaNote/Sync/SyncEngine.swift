import Foundation
import SwiftUI

extension Notification.Name {
    /// Une synchro a modifié la base : les listes de notes se rechargent.
    static let alphaNoteDidSync = Notification.Name("alphaNoteDidSync")
}

enum SyncRunTrigger {
    case startup
    case manual
    case scheduled
    case localChange
}

enum SyncStatus: Equatable {
    case idle
    case syncing
    case success(Date)
    case error(String)
}

/// Ce dont une passe de notes a besoin sur le serveur Nextcloud (abstrait pour
/// les tests, qui n'ouvrent jamais le réseau).
protocol NextcloudNoteRemote: AnyObject {
    func listNotes() async throws -> [RemoteFileEntry]
    func fetchNote(uuid: String) async throws -> RemoteNotePayload?
    func uploadNote(_ dto: CloudNoteDTO, etag: String?) async throws -> String?
    func deleteNote(uuid: String) async throws
    func deleteAttachments(noteUUID: String) async throws
    func uploadManifest(_ manifest: ManifestDTO) async throws
}

extension NextcloudWebDAVClient: NextcloudNoteRemote {}

/// Ce que le serveur avait de chaque note la dernière fois que cet appareil a
/// lu ou écrit son fichier, par compte : l'ETag du fichier, et l'empreinte
/// (`CloudNoteDTO.syncSignature`) de la version d'ici qui lui correspond.
/// Une note dont le fichier n'a pas changé n'est envoyée que si son empreinte
/// a changé ici depuis — quelle que soit la cause (modification, synchro
/// Wi-Fi, suppression) et quelles que soient ses dates. `lastSyncedAt`, que la
/// synchro Wi-Fi écrit aussi, n'entre plus dans la décision.
struct NextcloudSyncState: Equatable {
    var etags: [String: String] = [:]
    var signatures: [String: String] = [:]
    /// La version échangée : sa date de modification (`updatedAt`) et le
    /// moment de l'échange, en ms depuis 1970. Une ligne d'ici plus ancienne
    /// que cette version et que la synchro n'a pas touchée depuis l'échange
    /// (base restaurée d'une sauvegarde) n'est pas envoyée sur la foi de son
    /// empreinte : le fichier est relu et les vraies copies comparées.
    /// Absente (état d'une version précédente) : pas de contrôle.
    var versions: [String: Exchange] = [:]

    struct Exchange: Equatable {
        let updatedAt: Int64
        let at: Int64

        /// Forme gardée dans les préférences : « updatedAt/at ».
        var stored: String { "\(updatedAt)/\(at)" }

        init(updatedAt: Int64, at: Int64) {
            self.updatedAt = updatedAt
            self.at = at
        }

        init?(stored: String) {
            let parts = stored.split(separator: "/")
            guard parts.count == 2, let updatedAt = Int64(parts[0]), let at = Int64(parts[1]) else { return nil }
            self.init(updatedAt: updatedAt, at: at)
        }
    }

    init(etags: [String: String] = [:], signatures: [String: String] = [:], versions: [String: Exchange] = [:]) {
        self.etags = etags
        self.signatures = signatures
        self.versions = versions
    }

    /// Le fichier `uuid` du serveur porte `etag` et correspond à la version
    /// d'ici d'empreinte `signature`. Sans ETag, rien n'est retenu : la note
    /// sera relue à la prochaine synchro.
    mutating func record(_ uuid: String, etag: String?, signature: String) {
        guard let etag, !etag.isEmpty else { return forget(uuid) }
        etags[uuid] = etag
        signatures[uuid] = signature
        versions[uuid] = nil
    }

    /// Comme `record(_:etag:signature:)`, avec la date de cette version et
    /// celle de l'échange (`at`, qui est aussi le `lastSyncedAt` écrit ici).
    mutating func record(_ uuid: String, etag: String?, version: CloudNoteDTO, at: Date) {
        record(uuid, etag: etag, signature: version.syncSignature)
        if etags[uuid] != nil {
            versions[uuid] = Exchange(updatedAt: Self.milliseconds(version.updatedAt), at: Self.milliseconds(at))
        }
    }

    /// La ligne d'ici est-elle une copie plus ancienne que la version
    /// échangée, revenue sans passer par la synchro (restauration) ? Une
    /// modification faite ici après l'échange garde le `lastSyncedAt` de
    /// l'échange : elle n'est pas concernée, même datée plus tôt (horloges
    /// décalées entre appareils).
    func isStaleCopy(_ uuid: String, updatedAt: Date, lastSyncedAt: Date?) -> Bool {
        guard let exchanged = versions[uuid] else { return false }
        return Self.milliseconds(updatedAt) < exchanged.updatedAt
            && (lastSyncedAt.map(Self.milliseconds) ?? 0) < exchanged.at
    }

    mutating func forget(_ uuid: String) {
        etags[uuid] = nil
        signatures[uuid] = nil
        versions[uuid] = nil
    }

    /// Jusqu'à la 0.11.0, le rayon reçu pour une note du coffre était ignoré
    /// ici, et son fichier retenu comme lu : il ne serait plus jamais relu. Une
    /// fois par compte, ces fichiers le sont donc de nouveau.
    mutating func forgetVaultNotes(in notes: [Note]) {
        for note in notes where note.isVault { forget(note.uuid) }
    }

    static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }
}

/// Bilan d'une passe de notes.
struct NextcloudNotesReport: Equatable {
    /// Notes reçues du serveur et enregistrées ici.
    var received = 0
    /// Notes envoyées au serveur.
    var sent = 0
    /// Notes illisibles sur le serveur, ou refusées par lui : laissées telles quelles.
    var skipped = 0
    /// Suppressions de plus de 30 jours retirées du serveur et d'ici.
    var purged = 0
    /// Notes sécurisées dont le texte n'est pas chiffré : gardées ici, jamais envoyées.
    var withheld = 0

    var changedAnything: Bool { received > 0 || sent > 0 || purged > 0 }
}

@MainActor
final class SyncEngine: ObservableObject {
    static let shared = SyncEngine()

    static let syncEnabledKey = "syncEnabled"
    static let syncIntervalMinutesKey = "syncIntervalMinutes"
    static let nextcloudServerURLKey = "nextcloudServerURL"
    static let nextcloudUsernameKey = "nextcloudUsername"
    nonisolated private static let remoteETagsKey = "syncRemoteETagsV1"
    nonisolated private static let remoteSignaturesKey = "syncRemoteSignaturesV1"
    nonisolated private static let remoteVersionsKey = "syncRemoteVersionsV1"
    /// Comptes dont les notes du coffre ont été relues avec leur rayon.
    nonisolated private static let vaultShelvesReadKey = "syncVaultShelvesReadV1"
    nonisolated static let tombstoneRetentionDays = 30
    /// Notes téléchargées en même temps.
    nonisolated static let downloadParallelism = 8

    @Published private(set) var status: SyncStatus = .idle

    private var timer: Timer?
    private var syncTask: Task<Void, Never>?
    private var localChangeTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var rerunRequested = false
    /// Une modification locale attend sa synchro différée (`notifyLocalChange`).
    private var localChangePending = false
    /// Délai entre une modification locale et la sync qui la pousse.
    private let localChangeDelay: UInt64 = 30_000_000_000

    private init() {
        UserDefaults.standard.register(defaults: [
            Self.syncEnabledKey: false,
            Self.syncIntervalMinutesKey: 5
        ])
    }

    func start() {
        configureTimer()
        if isSyncEnabled {
            runSync(trigger: .startup)
        }
    }

    func configureTimer() {
        timer?.invalidate()
        timer = nil
        guard isSyncEnabled else { return }

        let rawValue = UserDefaults.standard.integer(forKey: Self.syncIntervalMinutesKey)
        let interval = TimeInterval((rawValue > 0 ? rawValue : 5) * 60)
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.runSync(trigger: .scheduled) }
        }
    }

    /// Une modification locale programme une sync différée (regroupe les
    /// frappes successives), sans attendre le prochain intervalle.
    /// Annonces de changement local reçues (les tests vérifient qu'une
    /// modification enregistrée est bien annoncée).
    private(set) var localChangeAnnouncements = 0

    func notifyLocalChange() {
        localChangeAnnouncements += 1
        guard isSyncEnabled else { return }
        localChangeTask?.cancel()
        localChangePending = true
        localChangeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: self?.localChangeDelay ?? 30_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.localChangePending = false
                self?.runSync(trigger: .localChange)
            }
        }
    }

    /// Une modification attend sa synchro différée, ou une passe est en cours :
    /// iOS suspend l'app peu après son passage en arrière-plan, et ce travail
    /// ne reprendrait qu'au retour au premier plan.
    var hasWorkBeforeSuspension: Bool { localChangePending || syncTask != nil }

    /// Fait partir tout de suite la synchro que `notifyLocalChange` différait de
    /// 30 s, et rend la main quand la passe est finie (une passe déjà en cours,
    /// et celle qu'une modification arrivée pendant elle relance, sont attendues
    /// aussi). iOS : appelée au passage en arrière-plan, dans le temps que
    /// `beginBackgroundTask` accorde.
    func flushPendingLocalChange() async {
        if localChangePending {
            localChangeTask?.cancel()
            localChangeTask = nil
            localChangePending = false
            runSync(trigger: .localChange)
        }
        while let running = syncTask { await running.value }
    }

    /// Le temps accordé par iOS est écoulé : la passe en cours est coupée (ce
    /// qui est déjà reçu est gardé, `saveProgress`), et reprendra au retour au
    /// premier plan. Rien n'est signalé comme une erreur.
    func cancelForSuspension() {
        retryTask?.cancel()
        rerunRequested = false
        syncTask?.cancel()
    }

    func runManualSync() {
        runSync(trigger: .manual)
    }

    func testConnection() async throws {
        let configuration = try currentConfiguration()
        let password = try currentPassword(configuration: configuration)
        let client = try NextcloudWebDAVClient(serverURL: configuration.serverURL, username: configuration.username, password: password)
        defer { client.finishTasksAndInvalidate() }
        try await client.testConnection()
    }

    private func runSync(trigger: SyncRunTrigger) {
        // Base de secours en mémoire (la vraie ne s'ouvre pas) : une base vide
        // et jetable ne parle pas au serveur.
        guard isSyncEnabled, !DatabaseManager.shared.isTemporary else { return }
        guard syncTask == nil else {
            rerunRequested = true
            return
        }

        syncTask = Task { [weak self] in
            guard let self else { return }
            await self.performSync(trigger: trigger)
            await MainActor.run {
                self.syncTask = nil
                if self.rerunRequested {
                    self.rerunRequested = false
                    self.runSync(trigger: .localChange)
                }
            }
        }
    }

    private func performSync(trigger: SyncRunTrigger) async {
        status = .syncing

        do {
            let configuration = try currentConfiguration()
            let password = try currentPassword(configuration: configuration)
            let client = try NextcloudWebDAVClient(serverURL: configuration.serverURL, username: configuration.username, password: password)
            // Les connexions de la passe sont fermées à la fin, jamais laissées
            // à l'abandon jusqu'à ce que le serveur les coupe.
            defer { client.finishTasksAndInvalidate() }
            let etagScope = "\(configuration.username)@\(configuration.serverURL)"
            var syncState = Self.storedState(scope: etagScope)
            let vaultShelvesRead = UserDefaults.standard.stringArray(forKey: Self.vaultShelvesReadKey) ?? []
            if !vaultShelvesRead.contains(etagScope) { syncState.forgetVaultNotes(in: Note.fetchAllIncludingDeleted()) }
            let syncTimestamp = Date()

            let report: NextcloudNotesReport
            do {
                report = try await Self.syncNotes(
                    remote: client, state: &syncState, now: syncTimestamp,
                    saveProgress: { progress in Self.storeState(progress, scope: etagScope) },
                    // La fenêtre se recharge dès la réception, sans attendre les
                    // envois : une erreur plus loin n'y laisse pas l'ancienne
                    // copie des notes reçues.
                    notesReceived: {
                        await MainActor.run { NotificationCenter.default.post(name: .alphaNoteDidSync, object: nil) }
                    }
                )
            } catch {
                // Ce qui a été reçu avant la coupure n'est pas relu au prochain essai.
                Self.storeState(syncState, scope: etagScope)
                throw error
            }
            Self.storeState(syncState, scope: etagScope)
            if !vaultShelvesRead.contains(etagScope) {
                UserDefaults.standard.set(vaultShelvesRead + [etagScope], forKey: Self.vaultShelvesReadKey)
            }
            let finalNotes = Note.fetchAllIncludingDeleted()

            // Les notes sont à jour : l'interface se recharge sans attendre les fichiers.
            NotificationCenter.default.post(name: .alphaNoteDidSync, object: nil)

            // Pièces jointes, après les notes : un échec ici est compté, jamais
            // propagé — la synchro des notes est déjà faite.
            let attachments = await AttachmentSync.run(client: client, notes: finalNotes, scope: etagScope)
            if attachments.downloaded > 0 {
                // Les rangées « Enregistrée sur un autre appareil » deviennent lisibles.
                NotificationCenter.default.post(name: .alphaNoteDidSync, object: nil)
            }
            guard !Task.isCancelled else {
                status = .idle
                return
            }
            if report.withheld > 0 {
                status = .error(Self.withheldMessage(report.withheld))
            } else if report.skipped > 0 {
                status = .error("Synchronisation faite, mais \(report.skipped) note(s) illisible(s) ou refusée(s) par le serveur ont été ignorées.")
            } else if attachments.failed > 0 {
                status = .error("Notes synchronisées, mais \(attachments.failed) pièce(s) jointe(s) n'ont pas pu être envoyées ou reçues. Nouvel essai à la prochaine synchro.")
            } else {
                status = .success(syncTimestamp)
            }
        } catch {
            // Passe coupée à la suspension de l'app : ni erreur à afficher, ni
            // nouvel essai dans une minute (le retour au premier plan relance).
            guard !Self.isCancellation(error) else {
                status = .idle
                return
            }
            status = .error(Self.describe(error))
            if Self.isNetworkFailure(error) { scheduleRetry() }
        }
    }

    nonisolated static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    /// Coupure ou lenteur réseau : nouvel essai dans une minute, sans attendre
    /// l'intervalle (5 min par défaut).
    private func scheduleRetry() {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.runSync(trigger: .scheduled) }
        }
    }

    /// Même texte qu'Android (SyncEngine.kt).
    nonisolated static func withheldMessage(_ count: Int) -> String {
        "Synchronisation faite, mais \(count) note(s) sécurisée(s) dont le texte n'était pas chiffré sont restées sur cet appareil. Ouvrez le coffre pour les chiffrer : elles partiront ensuite."
    }

    nonisolated static func isNetworkFailure(_ error: Error) -> Bool {
        (error as NSError).domain == NSURLErrorDomain
    }

    nonisolated static func describe(_ error: Error) -> String {
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return error.localizedDescription }
        switch nsError.code {
        case NSURLErrorTimedOut:
            return "Le serveur Nextcloud a mis trop de temps à répondre. Nouvel essai dans une minute."
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost:
            return "Pas de connexion réseau. Nouvel essai dans une minute."
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorCannotConnectToHost:
            return "Serveur Nextcloud injoignable. Nouvel essai dans une minute."
        default:
            return "Erreur réseau (\(nsError.localizedDescription)). Nouvel essai dans une minute."
        }
    }

    // MARK: Passe de notes (testée avec un faux serveur)

    /// Une passe de notes avec le serveur :
    ///  · seules les notes dont le fichier a changé sur le serveur sont lues,
    ///    quelques-unes à la fois, puis fusionnées une à une (`Note.mergeFromSync`) ;
    ///    l'état est remis à `saveProgress` après chaque lot : une passe
    ///    interrompue ne repart pas de zéro ;
    ///  · une note illisible est ignorée et comptée, sans bloquer les autres,
    ///    et son fichier n'est jamais écrasé sans avoir été lu ;
    ///  · une note est envoyée quand elle l'emporte sur la copie du serveur,
    ///    ou, si le fichier n'a pas changé, quand elle a changé ici depuis le
    ///    dernier échange (`NextcloudSyncState`) ;
    ///  · les suppressions de plus de 30 jours quittent le serveur, puis la base ;
    ///  · le manifeste n'est réécrit que si quelque chose a changé.
    nonisolated static func syncNotes(
        remote: NextcloudNoteRemote,
        state: inout NextcloudSyncState,
        now: Date = Date(),
        deviceID: String = DeviceIdentity.currentDeviceID,
        attachmentsRoot: URL = NoteAttachments.rootDirectory,
        saveProgress: @Sendable (NextcloudSyncState) -> Void = { _ in },
        notesReceived: @Sendable () async -> Void = {}
    ) async throws -> NextcloudNotesReport {
        var report = NextcloudNotesReport()
        let entries = try await remote.listNotes()
        let localRows = Dictionary(Note.fetchAllIncludingDeleted().map { ($0.uuid, $0) }, uniquingKeysWith: { first, _ in first })

        var listed = Set<String>()
        /// ETag de chaque fichier distant tel qu'on le connaît maintenant.
        var remoteETags: [String: String] = [:]
        /// Copies du serveur lues pendant cette passe.
        var copies: [String: CloudNoteDTO] = [:]
        var unreadable = Set<String>()
        var toFetch: [(uuid: String, etag: String?)] = []

        for entry in entries {
            guard let uuid = uuidFromRemoteHref(entry.href), listed.insert(uuid).inserted else { continue }
            if let etag = entry.etag, state.etags[uuid] == etag, state.signatures[uuid] != nil,
               let row = localRows[uuid], !state.isStaleCopy(uuid, updatedAt: row.updatedAt, lastSyncedAt: row.lastSyncedAt) {
                remoteETags[uuid] = etag // inchangé depuis notre dernier échange : pas relu
            } else {
                // Absente d'ici, changée sur le serveur, ou plus ancienne ici que
                // la version échangée (base restaurée d'une sauvegarde) : relue,
                // et comparée à la vraie copie du serveur.
                toFetch.append((uuid, entry.etag))
            }
        }

        var start = 0
        while start < toFetch.count {
            let chunk = Array(toFetch[start..<min(start + downloadParallelism, toFetch.count)])
            start += chunk.count
            let results = await fetchAll(chunk.map(\.uuid), from: remote)
            for (item, result) in zip(chunk, results) {
                let payload: RemoteNotePayload?
                switch result {
                case let .success(value):
                    payload = value
                case let .failure(error):
                    if stopsTheRun(error) { throw error }
                    // JSON abîmé, autre format : ignorée et comptée. Son fichier
                    // n'est pas remplacé par la version d'ici sans avoir été lu.
                    unreadable.insert(item.uuid)
                    report.skipped += 1
                    continue
                }
                // Disparue entre la liste et la lecture, ou pas à son nom : comme absente.
                guard let payload else { continue }
                // L'ETag de la liste d'abord : c'est à lui que la prochaine liste sera comparée.
                let etag = item.etag ?? payload.etag
                if let etag { remoteETags[item.uuid] = etag }
                copies[item.uuid] = payload.dto
                guard apply(payload.dto, etag: etag, state: &state, report: &report, now: now, attachmentsRoot: attachmentsRoot) else {
                    report.skipped += 1
                    continue
                }
            }
            saveProgress(state)
        }
        // Les notes reçues sont en base : la fenêtre peut les montrer avant les envois.
        if report.received > 0 { await notesReceived() }

        let cutoff = Calendar.current.date(byAdding: .day, value: -tombstoneRetentionDays, to: now) ?? now
        var uploaded = Set<String>()

        // Un UUID invalide ne devient jamais un nom de fichier distant
        // (au lancement, `DatabaseManager` a déjà renuméroté ces notes).
        for note in Note.fetchAllIncludingDeleted() where NoteIdentifier.isValidUUID(note.uuid) {
            let uuid = note.uuid
            if note.isDeleted, let deletedAt = note.deletedAt, deletedAt < cutoff { continue } // purgée plus bas
            guard !unreadable.contains(uuid) else { continue }
            let local = CloudNoteDTO(note: note)
            let mustUpload: Bool
            if let copy = copies[uuid] {
                mustUpload = shouldUploadLocal(local: local, remote: copy)
            } else if let etag = remoteETags[uuid], state.etags[uuid] == etag {
                // Fichier inchangé sur le serveur : envoyée si elle a changé ici depuis.
                mustUpload = local.syncSignature != state.signatures[uuid]
            } else {
                mustUpload = true // absente du serveur
            }
            guard mustUpload else { continue }
            // Filet de sécurité : une note sécurisée dont le texte n'est pas
            // chiffré ne quitte jamais ce Mac, quel que soit le chemin qui l'a écrite.
            guard !local.exposesVaultText else {
                report.withheld += 1
                continue
            }

            switch try await upload(local, etag: remoteETags[uuid], to: remote, state: &state, report: &report, now: now,
                                    attachmentsRoot: attachmentsRoot) {
            case .sent:
                report.sent += 1
                uploaded.insert(uuid)
            case .notNeeded:
                break
            case .refused:
                report.skipped += 1
            case .withheld:
                report.withheld += 1
            }
        }

        // Suppressions de plus de 30 jours : le fichier, ses pièces jointes, puis
        // la ligne. Pas celles dont le fichier n'a pas pu être lu : un fichier
        // illisible n'est jamais modifié, et la ligne attend qu'il le soit.
        for note in Note.fetchAllIncludingDeleted()
        where note.isDeleted && (note.deletedAt ?? .distantFuture) < cutoff && NoteIdentifier.isValidUUID(note.uuid)
            && !unreadable.contains(note.uuid) {
            try await remote.deleteNote(uuid: note.uuid)
            // Un échec ici ne bloque rien.
            try? await remote.deleteAttachments(noteUUID: note.uuid)
            NoteAttachments.removeAll(noteUUID: note.uuid, root: attachmentsRoot)
            state.forget(note.uuid)
            report.purged += 1
        }
        Note.purgeDeleted(before: cutoff, keeping: unreadable)

        // Fichiers qui ne sont plus sur le serveur : rien à retenir.
        for uuid in Set(state.etags.keys).union(state.signatures.keys) where !listed.contains(uuid) && !uploaded.contains(uuid) {
            state.forget(uuid)
        }

        if report.changedAnything {
            // Le manifeste ne sert qu'à qui parcourt le dossier : réécrit quand
            // la liste des notes a pu changer, et son échec n'arrête rien.
            try? await remote.uploadManifest(ManifestDTO(
                deviceId: deviceID,
                exportedAt: now,
                noteUUIDs: Note.fetchAllIncludingDeleted().map(\.uuid).filter(NoteIdentifier.isValidUUID)
            ))
        }
        return report
    }

    private enum UploadOutcome {
        case sent
        /// Le serveur avait mieux : sa version a été enregistrée ici, rien n'est parti.
        case notNeeded
        /// Le serveur a refusé cette note (ou a encore changé) : nouvel essai à la prochaine synchro.
        case refused
        /// Note sécurisée dont le texte n'est pas chiffré : jamais envoyée.
        case withheld
    }

    /// Fusionne la copie du serveur ; vrai si la base a pu l'enregistrer (ou
    /// garder mieux). L'état retient le fichier dès que le serveur et cette
    /// base sont d'accord sur la version.
    private nonisolated static func apply(
        _ copy: CloudNoteDTO, etag: String?, state: inout NextcloudSyncState, report: inout NextcloudNotesReport,
        now: Date, attachmentsRoot: URL
    ) -> Bool {
        guard let merged = Note.mergeFromSync(copy, lastSyncedAt: now) else { return false }
        if merged.written { report.received += 1 }
        if merged.deletedHere {
            // Supprimée ailleurs : ses pièces jointes ne restent pas sur ce disque
            // (après la note vocale qui s'y enregistre peut-être).
            NoteAttachments.Recordings.removeAfterSyncDeletion(noteUUID: copy.uuid, root: attachmentsRoot)
        }
        if !shouldUploadLocal(local: merged.stored, remote: copy) {
            state.record(copy.uuid, etag: etag, version: merged.stored, at: now)
        }
        return true
    }

    /// Envoie la note avec If-Match `etag` (nil : nouveau fichier). Si le
    /// fichier a changé depuis notre lecture (412), il est relu et fusionné, et
    /// la note d'ici n'est renvoyée que si elle l'emporte encore : jamais
    /// d'écrasement sans condition d'une version qu'on n'a pas lue.
    private nonisolated static func upload(
        _ local: CloudNoteDTO, etag: String?, to remote: NextcloudNoteRemote, state: inout NextcloudSyncState,
        report: inout NextcloudNotesReport, now: Date, attachmentsRoot: URL
    ) async throws -> UploadOutcome {
        var dto = local
        var ifMatch = etag
        for attempt in 0..<2 {
            do {
                let newETag = try await remote.uploadNote(dto, etag: ifMatch)
                Note.markLastSynced(forUUID: dto.uuid, at: now)
                state.record(dto.uuid, etag: newETag, version: dto, at: now)
                return .sent
            } catch NextcloudClientError.httpStatus(412) where attempt == 0 {
                let payload: RemoteNotePayload?
                do {
                    payload = try await remote.fetchNote(uuid: dto.uuid)
                } catch {
                    if stopsTheRun(error) { throw error }
                    return .refused
                }
                guard let payload else {
                    // Le fichier a disparu entre-temps : la note d'ici le recrée.
                    ifMatch = nil
                    continue
                }
                guard apply(payload.dto, etag: payload.etag, state: &state, report: &report, now: now,
                            attachmentsRoot: attachmentsRoot),
                      let current = Note.fetchByUUID(dto.uuid).map(CloudNoteDTO.init(note:)) else { return .refused }
                guard shouldUploadLocal(local: current, remote: payload.dto) else { return .notNeeded }
                // Ce qui l'emporte maintenant passe le même filet que la première version.
                guard !current.exposesVaultText else { return .withheld }
                dto = current
                ifMatch = payload.etag
            } catch {
                if stopsTheRun(error) { throw error }
                return .refused
            }
        }
        return .refused
    }

    /// Lit ces notes en même temps ; le résultat suit l'ordre de `uuids`.
    private nonisolated static func fetchAll(_ uuids: [String], from remote: NextcloudNoteRemote) async -> [Result<RemoteNotePayload?, Error>] {
        await withTaskGroup(of: (Int, Result<RemoteNotePayload?, Error>).self) { group in
            for (index, uuid) in uuids.enumerated() {
                group.addTask {
                    do {
                        return (index, .success(try await remote.fetchNote(uuid: uuid)))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var results = [Result<RemoteNotePayload?, Error>](repeating: .success(nil), count: uuids.count)
            for await (index, result) in group { results[index] = result }
            return results
        }
    }

    /// Ce qui arrête la passe : le réseau, les identifiants, l'annulation. Le
    /// reste (note illisible, refus du serveur pour une note) ne concerne
    /// qu'une note.
    nonisolated static func stopsTheRun(_ error: Error) -> Bool {
        if error is CancellationError || isNetworkFailure(error) { return true }
        switch error as? NextcloudClientError {
        case .unauthorized?, .forbidden?: return true
        default: return false
        }
    }

    private var isSyncEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.syncEnabledKey) as? Bool ?? false
    }

    private func currentConfiguration() throws -> SyncConfiguration {
        let url = UserDefaults.standard.string(forKey: Self.nextcloudServerURLKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let username = UserDefaults.standard.string(forKey: Self.nextcloudUsernameKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !url.isEmpty else { throw SyncConfigurationError.missingServerURL }
        guard !username.isEmpty else { throw SyncConfigurationError.missingUsername }
        return SyncConfiguration(serverURL: url, username: username)
    }

    private func currentPassword(configuration: SyncConfiguration) throws -> String {
        let password = try KeychainService.shared.readPassword(serverURL: configuration.serverURL, username: configuration.username)
        guard let password, !password.isEmpty else { throw SyncConfigurationError.missingPassword }
        return password
    }

    // MARK: ETags et empreintes (par compte)

    /// `syncRemoteETagsV1` garde son format (lu aussi par les versions
    /// précédentes) ; les empreintes sont à part. Sans empreinte (première
    /// synchro de cette version), chaque note est relue une fois : ce qui est
    /// plus récent ici repart, ce qui avait manqué au serveur y retourne.
    nonisolated static func storedState(scope: String, defaults: UserDefaults = .standard) -> NextcloudSyncState {
        let etags = defaults.dictionary(forKey: remoteETagsKey) as? [String: [String: String]] ?? [:]
        let signatures = defaults.dictionary(forKey: remoteSignaturesKey) as? [String: [String: String]] ?? [:]
        let versions = defaults.dictionary(forKey: remoteVersionsKey) as? [String: [String: String]] ?? [:]
        return NextcloudSyncState(etags: etags[scope] ?? [:], signatures: signatures[scope] ?? [:],
                                  versions: (versions[scope] ?? [:]).compactMapValues(NextcloudSyncState.Exchange.init(stored:)))
    }

    nonisolated static func storeState(_ state: NextcloudSyncState, scope: String, defaults: UserDefaults = .standard) {
        var etags = defaults.dictionary(forKey: remoteETagsKey) as? [String: [String: String]] ?? [:]
        etags[scope] = state.etags
        defaults.set(etags, forKey: remoteETagsKey)
        var signatures = defaults.dictionary(forKey: remoteSignaturesKey) as? [String: [String: String]] ?? [:]
        signatures[scope] = state.signatures
        defaults.set(signatures, forKey: remoteSignaturesKey)
        // En texte, comme les deux autres (un entier de 64 bits n'est pas sûr dans un plist).
        var versions = defaults.dictionary(forKey: remoteVersionsKey) as? [String: [String: String]] ?? [:]
        versions[scope] = state.versions.mapValues(\.stored)
        defaults.set(versions, forKey: remoteVersionsKey)
    }

    // MARK: Fusion (pure, testée)

    nonisolated static func merge(localByUUID: [String: Note], remoteByUUID: [String: CloudNoteDTO]) -> [String: CloudNoteDTO] {
        let localAsDTO = localByUUID.mapValues(CloudNoteDTO.init(note:))
        var merged: [String: CloudNoteDTO] = [:]
        for uuid in Set(localAsDTO.keys).union(remoteByUUID.keys) {
            switch (localAsDTO[uuid], remoteByUUID[uuid]) {
            case let (lhs?, rhs?): merged[uuid] = resolveConflict(lhs, rhs)
            case let (lhs?, nil): merged[uuid] = lhs
            case let (nil, rhs?): merged[uuid] = rhs
            case (nil, nil): break
            }
        }
        return merged
    }

    nonisolated static func resolveConflict(_ lhs: CloudNoteDTO, _ rhs: CloudNoteDTO) -> CloudNoteDTO {
        if lhs.updatedAt > rhs.updatedAt { return lhs }
        if rhs.updatedAt > lhs.updatedAt { return rhs }
        if lhs.lastModifiedByDeviceId < rhs.lastModifiedByDeviceId { return lhs }
        if rhs.lastModifiedByDeviceId < lhs.lastModifiedByDeviceId { return rhs }
        if lhs.isDeleted != rhs.isDeleted { return lhs.isDeleted ? lhs : rhs }
        return lhs
    }

    /// `lhs` l'emporte sur `rhs` dans `resolveConflict`, sans égalité parfaite
    /// (même date, même appareil, même état de suppression).
    nonisolated static func isStrictlyNewer(_ lhs: CloudNoteDTO, than rhs: CloudNoteDTO) -> Bool {
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
        if lhs.lastModifiedByDeviceId != rhs.lastModifiedByDeviceId { return lhs.lastModifiedByDeviceId < rhs.lastModifiedByDeviceId }
        return lhs.isDeleted && !rhs.isDeleted
    }

    /// Faut-il envoyer la note d'ici ? `remote` est la copie de l'autre côté
    /// telle qu'elle vient d'être lue (nil : il ne l'a pas). Identiques : rien
    /// à envoyer ; sinon seulement si celle d'ici l'emporte. Le cas « fichier
    /// inchangé sur le serveur » ne passe pas par ici (`NextcloudSyncState`).
    ///
    /// L'étagère compte à part : la note part aussi quand son étagère
    /// l'emporte sur celle de la copie (`NoteShelves.merge`). Une copie sans
    /// les clés (écrite par une 0.7.0) n'a pas d'avis : avec Nextcloud, une
    /// note rangée part une fois pour remettre son étagère dans le fichier ;
    /// en Wi-Fi (`.lan`), rien ne part, sinon chaque passe renverrait toutes
    /// les notes rangées à un Mac resté en 0.7.0.
    nonisolated static func shouldUploadLocal(local: CloudNoteDTO, remote: CloudNoteDTO?,
                                              policy: ShelfUploadPolicy = .nextcloud) -> Bool {
        guard let remote else { return true }
        if !local.hasSameText(as: remote), isStrictlyNewer(local, than: remote) { return true }
        let mine = local.shelf ?? .never
        guard let theirs = remote.shelf else {
            return policy == .nextcloud && mine.updatedAt != nil
        }
        return mine != theirs && NoteShelves.wins(mine, over: theirs)
    }

    enum ShelfUploadPolicy: String, Sendable {
        case nextcloud
        case lan
    }

    nonisolated static func uuidFromRemoteHref(_ href: String) -> String? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.hasSuffix("/") else { return nil }
        let filename = URL(string: trimmed)?.lastPathComponent ?? (trimmed as NSString).lastPathComponent
        guard filename.hasSuffix(".json") else { return nil }
        let raw = String(filename.dropLast(5))
        let uuid = raw.removingPercentEncoding ?? raw
        // Le nom du fichier distant devient l'UUID local : mêmes règles.
        return NoteIdentifier.isValidUUID(uuid) ? uuid : nil
    }
}

/// Où le mot de passe d'application Nextcloud est gardé : le trousseau (un
/// double en mémoire dans les tests).
protocol NextcloudPasswordStore {
    func savePassword(_ password: String, serverURL: String, username: String) throws
    func readPassword(serverURL: String, username: String) throws -> String?
}

extension KeychainService: NextcloudPasswordStore {}

/// Le champ « Mot de passe d'application » des réglages (macOS, iOS).
enum NextcloudPasswordField {
    /// Garde le mot de passe tapé pour ce compte (serveur et identifiant, sans
    /// espaces autour, comme les lit la synchro). Appelé avant un test ou une
    /// synchro, mais aussi quand la synchro est activée, quand le champ est
    /// validé et quand on quitte la page : sinon la synchro ne le trouvait pas
    /// et le mot de passe tapé était perdu. Rien si un champ est vide (un champ
    /// vide n'efface jamais le mot de passe gardé) ou si ce mot de passe est
    /// déjà gardé. Vrai s'il vient d'être écrit.
    @discardableResult
    static func persist(_ password: String, serverURL: String, username: String,
                        in store: NextcloudPasswordStore = KeychainService.shared) throws -> Bool {
        let server = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !server.isEmpty, !user.isEmpty, !password.isEmpty else { return false }
        if (try? store.readPassword(serverURL: server, username: user)) == password { return false }
        try store.savePassword(password, serverURL: server, username: user)
        return true
    }

    /// Un compte tel que la synchro le lit : serveur et identifiant sans espaces autour.
    struct Account: Equatable {
        let serverURL: String
        let username: String

        init(serverURL: String, username: String) {
            self.serverURL = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
            self.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var isComplete: Bool { !serverURL.isEmpty && !username.isEmpty }
    }

    /// Compte sous lequel l'enregistrement automatique (page quittée, synchro
    /// activée) range le mot de passe du champ. `typedFor` : le compte affiché
    /// quand il a été tapé pour la dernière fois, nil s'il n'a pas été tapé
    /// (montré depuis le trousseau, ou déjà enregistré). Celui-là s'il était
    /// complet, sinon (tapé avant le serveur et l'identifiant) le compte affiché
    /// s'il est complet. Jamais le mot de passe d'un compte rangé sous un autre,
    /// ni sous un serveur ou un identifiant encore en cours de saisie.
    static func accountForAutomaticSave(typedFor: Account?, current: Account) -> Account? {
        guard let typedFor else { return nil }
        if typedFor.isComplete { return typedFor }
        return current.isComplete ? current : nil
    }

    /// Le mot de passe gardé pour ce compte, nil s'il n'y en a pas.
    static func stored(serverURL: String, username: String,
                       in store: NextcloudPasswordStore = KeychainService.shared) throws -> String? {
        let server = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !server.isEmpty, !user.isEmpty else { return nil }
        return try store.readPassword(serverURL: server, username: user)
    }
}

private struct SyncConfiguration {
    let serverURL: String
    let username: String
}

enum SyncConfigurationError: LocalizedError {
    case missingServerURL
    case missingUsername
    case missingPassword

    var errorDescription: String? {
        switch self {
        case .missingServerURL: return "L'adresse du serveur Nextcloud manque."
        case .missingUsername: return "L'identifiant Nextcloud manque."
        case .missingPassword: return "Le mot de passe d'application Nextcloud manque."
        }
    }
}
