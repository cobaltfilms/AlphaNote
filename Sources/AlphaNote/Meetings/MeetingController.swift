import AVFoundation
import Combine
import Foundation

/// Mène les réunions de bout en bout (docs/REUNIONS.md) : enregistrer, terminer,
/// reprendre ce qu'un arrêt de l'app a laissé, importer, retranscrire, rédiger
/// le compte rendu. Un seul pour l'app : une réunion continue quand on change
/// de note, d'écran, ou qu'on cache la fenêtre.
@MainActor
final class MeetingController: ObservableObject {
    static let shared = MeetingController()

    /// Ce qui se fait dans une note après la réunion.
    enum Phase: Equatable {
        case preparing
        case language
        case transcribing(Double)
        case voices
        case writing(done: Int, total: Int)

        var label: String {
            switch self {
            case .preparing: return "Enregistrement de l'audio…"
            case .language: return "Téléchargement du modèle de langue…"
            case let .transcribing(part): return "Transcription… \(Int(part * 100)) %"
            case .voices: return "Reconnaissance des voix…"
            case let .writing(done, total): return "Compte rendu… \(min(done + 1, total)) sur \(total)"
            }
        }
    }

    /// Un compte rendu rédigé (ou raté), gardé en mémoire jusqu'à ce qu'il soit
    /// ajouté à la note ou refait : fermer l'aperçu ne le perd pas.
    struct Report: Identifiable {
        let id = UUID()
        let noteUUID: String
        let engine: WritingFeature.Engine
        let outcome: JEVOutcome<MeetingReportWriter.Result>
    }

    let recorder = MeetingRecorder()
    /// La note de la réunion qui s'enregistre.
    @Published private(set) var recordingNoteUUID: String?
    @Published private(set) var phases: [String: Phase] = [:]
    @Published private(set) var reports: [String: Report] = [:]
    /// L'aperçu ouvert.
    @Published var presented: Report?

    private var session: MeetingSession?
    private var token: UUID?
    private var isStarting = false
    private var writing: [String: Task<Void, Never>] = [:]
    private var recovered = false
    private weak var store: NoteStore?
    private let root: URL
    private let device: MeetingModel
    private let isDeviceAvailable: () -> Bool
    private let server: () -> JEVConfig?
    private let speech: Speech

    /// Transcrit une piste brute (remplacé dans les tests).
    typealias Speech = @Sendable (_ track: URL, _ locale: String, _ who: MeetingTranscript.Speaker,
                                  _ progress: @escaping @Sendable (Double) -> Void,
                                  _ preparing: @escaping @Sendable (Bool) -> Void) async throws -> [MeetingSpeech.Piece]
    /// Dit quand parle chaque voix d'une piste (remplacé dans les tests).
    typealias Voices = @Sendable (_ track: URL) async throws -> [MeetingVoices.Turn]
    private let voices: Voices

    init(root: URL = MeetingSession.rootDirectory, device: MeetingModel = .device,
         isDeviceAvailable: @escaping () -> Bool = { MeetingModel.isDeviceAvailable },
         server: @escaping () -> JEVConfig? = { AIStore.currentServer() },
         speech: @escaping Speech = { track, locale, who, progress, preparing in
             try await MeetingSpeech.transcribe(PCMFileChunks(url: track, progress: progress), locale: locale, who: who, preparing: preparing)
         },
         voices: @escaping Voices = { try await MeetingVoices.turns(in: $0) }) {
        self.speech = speech
        self.voices = voices
        self.root = root
        self.device = device
        self.isDeviceAvailable = isDeviceAvailable
        self.server = server
        recorder.onWriteFailure = { [weak self] in self?.finish(because: "Le disque est plein. ") }
    }

    var isRecording: Bool { recordingNoteUUID != nil }
    var hasServer: Bool { server() != nil }

    // MARK: - Où une réunion peut aller

    /// Pourquoi une réunion ne va pas dans cette note, ou nil.
    static func refusal(for note: Note) -> String? {
        if note.isVault { return "Pas de réunion dans une note sécurisée : l'audio n'y serait pas chiffré." }
        return note.keyword.isEmpty ? nil : "Une réunion va dans une note de texte."
    }

    static func title(_ date: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "d MMMM yyyy, HH:mm"
        return "Réunion du " + formatter.string(from: date)
    }

    /// La note reçoit un titre si elle n'en a aucun (ni titre, ni texte).
    private func nameIfUntitled(_ uuid: String, _ title: String, in store: NoteStore) {
        guard let note = store.notes.first(where: { $0.uuid == uuid }), note.title.isEmpty,
              NoteAttachments.textWithoutImages(note.content).isEmpty else { return }
        store.renameNote(note, to: title)
    }

    // MARK: - Enregistrer

    /// Rend pourquoi la réunion n'a pas démarré, ou nil.
    func start(in note: Note, store: NoteStore, locale: String, withSystemAudio: Bool) async -> String? {
        guard !isRecording, !isStarting else { return "Une réunion s'enregistre déjà." }
        if let refusal = Self.refusal(for: note) { return refusal }
        isStarting = true
        defer { isStarting = false }
        self.store = store
        let session = MeetingSession(noteUUID: note.uuid, locale: locale)
        // Inscrite avant le départ : aucun nettoyage ne supprime la note.
        let token = store.beginVoiceNote(noteUUID: note.uuid) { [weak self, weak store] in
            self?.abandon()
            store?.showToast("Note supprimée : la réunion en cours est abandonnée.", symbol: "mic.slash")
        }
        self.token = token
        if let failure = await recorder.start(session, root: root, withSystemAudio: withSystemAudio) {
            store.endVoiceNote(token)
            self.token = nil
            return failure
        }
        self.session = session
        recordingNoteUUID = note.uuid
        nameIfUntitled(note.uuid, Self.title(session.startedAt), in: store)
        return nil
    }

    /// Termine la réunion ; ce qui est écrit reste sur le disque tant que
    /// l'audio n'est pas dans la note.
    @discardableResult
    func finish(because prefix: String = "") -> Task<Void, Never>? {
        guard let session, let store else { return nil }
        self.session = nil
        let token = self.token
        self.token = nil
        phases[session.noteUUID] = .preparing
        recordingNoteUUID = nil
        return Task {
            recorder.stop()
            await process(session, store: store, prefix: prefix)
            store.endVoiceNote(token)
        }
    }

    /// « Abandonner », confirmé : rien n'est gardé.
    func abandon() {
        guard let session else { return }
        recorder.halt()
        session.remove(in: root)
        self.session = nil
        recordingNoteUUID = nil
        store?.endVoiceNote(token)
        token = nil
    }

    /// L'app quitte : le son est déjà sur le disque, la réunion sera ajoutée à
    /// sa note au prochain lancement.
    func suspendForQuit() {
        guard isRecording else { return }
        recorder.halt()
    }

    /// Au lancement : termine les réunions que l'app n'a pas pu finir. Jamais
    /// quand la base choisie n'est pas ouverte : leurs notes n'y seraient pas.
    func recover(store: NoteStore) {
        guard !recovered, DatabaseManager.shared.isChosenDatabaseOpen else { return }
        recovered = true
        self.store = store
        MeetingSession.removeInterruptedImports(in: root)
        let pending = MeetingSession.leftovers(in: root).filter { $0.uuid != session?.uuid }
        guard !pending.isEmpty else { return }
        let sessions = pending.compactMap { leftover -> (MeetingSession, UUID)? in
            var session = leftover
            if !store.notes.contains(where: { $0.uuid == session.noteUUID }), !store.archivedNotes.contains(where: { $0.uuid == session.noteUUID }) {
                // Sa note n'est plus là : la réunion en reçoit une autre.
                guard let created = store.createNoteKeepingSelection(content: "") else { return nil }
                session.noteUUID = created.uuid
                try? session.save(in: root)
            }
            phases[session.noteUUID] = .preparing
            return (session, store.beginVoiceNote(noteUUID: session.noteUUID))
        }
        Task {
            for (session, token) in sessions {
                nameIfUntitled(session.noteUUID, session.importedName ?? Self.title(session.startedAt), in: store)
                await process(session, store: store, prefix: "Réunion interrompue, reprise. ")
                store.endVoiceNote(token)
            }
        }
    }

    // MARK: - Terminer

    private struct Made: Sendable {
        var audioName: String
        var transcriptName: String?
        var transcript: MeetingTranscript?
        var issue: String?
    }

    private func process(_ session: MeetingSession, store: NoteStore, prefix: String) async {
        var session = session
        var prefix = prefix
        // Devenue liste, calcul, code ou minuteur entre-temps : la réunion n'y
        // serait pas lisible, elle reçoit sa propre note.
        if let note = (store.notes + store.archivedNotes).first(where: { $0.uuid == session.noteUUID }), !note.isVault, !note.keyword.isEmpty,
           let created = store.createNoteKeepingSelection(content: "") {
            phases[session.noteUUID] = nil
            session.noteUUID = created.uuid
            try? session.save(in: root)
            phases[created.uuid] = .preparing
            nameIfUntitled(created.uuid, session.importedName ?? Self.title(session.startedAt), in: store)
            prefix += "La note n'est plus une note de texte : la réunion est dans une nouvelle note. "
        }
        let token = store.beginVoiceNote(noteUUID: session.noteUUID)
        defer { store.endVoiceNote(token) }
        let uuid = session.noteUUID
        let (root, attachments) = (self.root, store.attachmentsRoot)
        do {
            let made = try await Self.make(session, root: root, attachments: attachments, speech: speech, voices: MeetingVoices.isEnabled ? voices : nil) { [weak self] phase in
                Task { @MainActor [weak self] in
                    if let self, self.phases[uuid] != nil, self.writing[uuid] == nil { self.phases[uuid] = phase }
                }
            }
            // Avant le compte rendu, qui pose la sienne.
            phases[uuid] = nil
            guard let made else {
                session.remove(in: root)
                store.showToast(prefix + "Aucun son n'a été capté : rien n'a été gardé.", symbol: "mic.slash", duration: 8)
                return
            }
            let outcome = store.addVoiceNote(VoiceNoteResult(noteUUID: uuid, audioName: made.audioName, transcript: "",
                                                             duration: made.transcript?.duration ?? 0, transcriptName: made.transcriptName))
            session.remove(in: root)
            store.showToast(prefix + Self.message(outcome, issue: made.issue), symbol: outcome == .added ? "waveform" : "mic.slash",
                            duration: made.issue == nil ? 5 : 10)
            if outcome == .added, made.transcript?.segments.isEmpty == false, MeetingReportWriter.isAutomatic, isDeviceAvailable() {
                writeReport(noteUUID: uuid, with: .device, store: store)
            }
        } catch {
            phases[uuid] = nil
            // Le dossier reste : nouvel essai au prochain lancement.
            store.showToast("\(prefix)La réunion n'a pas pu être ajoutée : \(error.localizedDescription) L'enregistrement est gardé, nouvel essai au prochain lancement.",
                            symbol: "exclamationmark.triangle", duration: 15)
        }
    }

    static func message(_ outcome: NoteStore.VoiceNoteOutcome, issue: String?) -> String {
        switch outcome {
        case .added: return issue ?? "Réunion ajoutée et transcrite."
        case .revived: return "La note avait été supprimée sur un autre appareil : elle revit avec la réunion."
        case .revivedAudioLost, .noteDeleted: return "La note a été supprimée : la réunion n'a pas été gardée."
        case .vault: return "La note est passée au coffre : la réunion, qui n'y serait pas chiffrée, n'a pas été gardée."
        }
    }

    /// Hors du fil principal : encode l'audio, transcrit ce qui ne l'a pas été
    /// en direct, écrit les deux pièces jointes. Nil : aucun son.
    private nonisolated static func make(_ session: MeetingSession, root: URL, attachments: URL, speech: @escaping Speech, voices: Voices?, phase: @escaping @Sendable (Phase) -> Void) async throws -> Made? {
        let mic = session.mic(in: root), system = session.system(in: root)
        // Une piste muette de bout en bout (rien n'a joué sur le Mac, micro coupé) ne compte pas.
        let hasMic = hasSignal(mic), hasSystem = hasSignal(system)
        guard hasMic || hasSystem else { return nil }
        let tracks = (hasMic ? [mic] : []) + (hasSystem ? [system] : [])

        let audioName = NoteAttachments.newAudioName(), transcriptName = NoteAttachments.newTranscriptName()
        guard let audio = NoteAttachments.fileURL(noteUUID: session.noteUUID, name: audioName, root: attachments),
              let text = NoteAttachments.fileURL(noteUUID: session.noteUUID, name: transcriptName, root: attachments) else {
            throw MeetingAudio.Failure.encoding("identifiant de note invalide.")
        }
        try FileManager.default.createDirectory(at: audio.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = session.original(in: root)
        if FileManager.default.fileExists(atPath: original.path) {
            try FileManager.default.copyItem(at: original, to: audio)
        } else {
            try MeetingAudio.encode(tracks: tracks, to: audio)
        }

        var made = Made(audioName: audioName)
        do {
            let (segments, voiceIssue) = try await transcribe(me: hasMic ? mic : nil, others: hasSystem ? system : nil,
                                                locale: session.locale, speech: speech, voices: voices, phase: phase)
            let transcript = MeetingTranscript(audio: audioName, startedAt: session.startedAt,
                                               duration: tracks.map(MeetingAudio.duration).max() ?? 0, locale: session.locale, segments: segments)
            if segments.isEmpty {
                made.issue = "Réunion ajoutée, sans texte : aucune parole reconnue en \(MeetingSpeech.name(of: session.locale))."
            } else {
                try transcript.encoded().write(to: text, options: .atomic)
                made.transcriptName = transcriptName
                made.transcript = transcript
                made.issue = voiceIssue.map { "Réunion ajoutée et transcrite. " + $0 }
            }
        } catch {
            made.issue = (error as? MeetingSpeech.Failure)?.errorDescription ?? "La transcription a échoué : l'audio est gardé, « Transcrire » réessaie."
        }
        return made
    }

    /// Chaque piste, en même temps. Une seule piste, ou des participants
    /// jamais entendus (réunion en personne) : on ne dit pas qui parle.
    private nonisolated static func transcribe(me: URL?, others: URL?, locale: String, speech: @escaping Speech, voices: Voices?, phase: @escaping @Sendable (Phase) -> Void) async throws -> (segments: [MeetingTranscript.Segment], issue: String?) {
        phase(.transcribing(0))
        let preparing: @Sendable (Bool) -> Void = { phase($0 ? .language : .transcribing(0)) }
        // Les voix, en même temps que le texte. Sans elles (téléchargement
        // impossible), la transcription reste entière, et on le dit.
        @Sendable func turns(_ url: URL?) async -> Result<[MeetingVoices.Turn], Error> {
            guard let url, let voices else { return .success([]) }
            do { return .success(MeetingVoices.numbered(try await voices(url))) } catch { return .failure(error) }
        }
        @Sendable func read(_ url: URL?, _ who: MeetingTranscript.Speaker, shows: Bool) async throws -> [MeetingSpeech.Piece] {
            guard let url else { return [] }
            return try await speech(url, locale, who, { if shows { phase(.transcribing($0)) } }, preparing)
        }
        async let mine = read(me, .me, shows: true)
        async let theirs = read(others, .others, shows: me == nil)
        async let myVoices = turns(me)
        async let theirVoices = turns(others)
        let (a, b) = try await (mine, theirs)
        if voices != nil { phase(.voices) }
        let (here, there) = (await myVoices, await theirVoices)
        var issue: String?
        for case let .failure(error) in [here, there] { issue = "Les voix n'ont pas été distinguées : \(error.localizedDescription)" }
        let near = MeetingVoices.segments(a, who: .me, turns: (try? here.get()) ?? [])
        let far = MeetingVoices.segments(b, who: .others, turns: (try? there.get()) ?? [])
        return (MeetingVoices.merged(near: near, far: far), issue)
    }

    /// Donne un nom à une voix de la transcription `name`. Un fichier joint ne
    /// change jamais : la version renommée prend sa place.
    func rename(voice: Int, to newName: String, transcript name: String, in note: Note, store: NoteStore) {
        let root = store.attachmentsRoot
        guard let old = transcripts(in: note, root: root).first(where: { $0.name == name })?.transcript else { return }
        let renamed = old.naming(voice: voice, newName)
        let target = NoteAttachments.newTranscriptName()
        guard renamed != old, let url = NoteAttachments.fileURL(noteUUID: note.uuid, name: target, root: root) else { return }
        do {
            try renamed.encoded().write(to: url, options: .atomic)
            // Un compte rendu rédigé avec « Voix 2 » n'est plus à jour.
            if store.attachTranscript(target, replacing: name, noteUUID: note.uuid) { reports[note.uuid] = nil }
        } catch {
            store.showToast("Le nom n'a pas été enregistré : \(error.localizedDescription)", symbol: "exclamationmark.triangle", duration: 8)
        }
    }

    private nonisolated static func hasSignal(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        while let data = try? handle.read(upToCount: 1 << 20), !data.isEmpty {
            if data.contains(where: { $0 != 0 }) { return true }
        }
        return false
    }

    // MARK: - Importer, retranscrire

    /// Un fichier audio du disque, ajouté à la note comme une réunion.
    func importAudio(_ url: URL, into note: Note, store: NoteStore, locale: String) async {
        let uuid = note.uuid
        if let refusal = Self.refusal(for: note) { store.showToast(refusal, symbol: "lock"); return }
        guard phases[uuid] == nil else { store.showToast("Une réunion se termine déjà dans cette note.", symbol: "hourglass"); return }
        self.store = store
        phases[uuid] = .preparing
        let token = store.beginVoiceNote(noteUUID: uuid)
        let name = url.deletingPathExtension().lastPathComponent
        let root = self.root
        let made: Result<MeetingSession, Error> = await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
            let session = MeetingSession(noteUUID: uuid, startedAt: created ?? Date(), locale: locale, importedName: name)
            do {
                try FileManager.default.createDirectory(at: session.directory(in: root), withIntermediateDirectories: true)
                try MeetingAudio.decode(url, to: [session.mic(in: root)])
                if url.pathExtension.lowercased() == "m4a" { try FileManager.default.copyItem(at: url, to: session.original(in: root)) }
                // En dernier : un import interrompu n'est pas une réunion à reprendre.
                try session.save(in: root)
                return .success(session)
            } catch {
                session.remove(in: root)
                return .failure(error)
            }
        }.value
        switch made {
        case let .success(session):
            nameIfUntitled(uuid, name, in: store)
            await process(session, store: store, prefix: "")
        case let .failure(error):
            phases[uuid] = nil
            store.showToast("« \(url.lastPathComponent) » n'a pas été importé : \(error.localizedDescription)", symbol: "exclamationmark.triangle", duration: 10)
        }
        store.endVoiceNote(token)
    }

    /// Transcrit un enregistrement déjà dans la note : l'essai précédent a
    /// échoué, ou la langue n'était pas la bonne.
    func transcribe(_ audioName: String, in note: Note, store: NoteStore, locale: String) async {
        let uuid = note.uuid
        let attachments = store.attachmentsRoot
        guard phases[uuid] == nil, let audio = NoteAttachments.fileURL(noteUUID: uuid, name: audioName, root: attachments) else { return }
        self.store = store
        let old = transcript(of: audioName, in: note, root: attachments)
        phases[uuid] = .transcribing(0)
        defer { phases[uuid] = nil }
        let speech = self.speech
        let voices = MeetingVoices.isEnabled ? self.voices : nil
        let result: Result<(name: String, issue: String?)?, Error> = await Task.detached(priority: .userInitiated) { [weak self] in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("transcription-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                // Nos réunions à deux pistes : 16 kHz stéréo, Moi à gauche.
                let format = try AVAudioFile(forReading: audio).fileFormat
                let split = format.channelCount == 2 && format.sampleRate == MeetingAudio.sampleRate
                let me = folder.appendingPathComponent("mic.pcm"), others = folder.appendingPathComponent("system.pcm")
                try MeetingAudio.decode(audio, to: split ? [me, others] : [me])
                let (segments, issue) = try await Self.transcribe(me: me, others: split ? others : nil, locale: locale, speech: speech, voices: voices) { [weak self] phase in
                    Task { @MainActor [weak self] in if self?.phases[uuid] != nil { self?.phases[uuid] = phase } }
                }
                guard !segments.isEmpty else { return .success(nil) }
                let name = NoteAttachments.newTranscriptName()
                guard let target = NoteAttachments.fileURL(noteUUID: uuid, name: name, root: attachments) else { return .success(nil) }
                let transcript = MeetingTranscript(audio: audioName, startedAt: old?.transcript.startedAt ?? Date(),
                                                   duration: MeetingAudio.duration(of: me), locale: locale, segments: segments)
                try transcript.encoded().write(to: target, options: .atomic)
                return .success((name, issue))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case let .success(made?):
            guard store.attachTranscript(made.name, replacing: old?.name, noteUUID: uuid) else { return }
            reports[uuid] = nil
            store.showToast((["Transcription prête (\(MeetingSpeech.name(of: locale)))."] + [made.issue].compactMap { $0 }).joined(separator: " "),
                            symbol: "text.quote", duration: made.issue == nil ? 5 : 10)
        case .success(nil):
            store.showToast("Aucune parole reconnue en \(MeetingSpeech.name(of: locale)).", symbol: "mic.slash", duration: 8)
        case let .failure(error):
            store.showToast("Pas de transcription : \(error.localizedDescription)", symbol: "exclamationmark.triangle", duration: 10)
        }
    }

    func transcripts(in note: Note, root: URL) -> [(name: String, transcript: MeetingTranscript)] {
        NoteAttachments.transcriptNames(in: note.content).compactMap { name in
            // Un fichier joint ne change jamais : lu une seule fois.
            let key = "\(note.uuid)/\(name)" as NSString
            if let known = Self.cache.object(forKey: key) { return (name, known.transcript) }
            guard let read = MeetingTranscript.load(noteUUID: note.uuid, name: name, root: root) else { return nil }
            Self.cache.setObject(Cached(read), forKey: key)
            return (name, read)
        }
    }

    private func transcript(of audioName: String, in note: Note, root: URL) -> (name: String, transcript: MeetingTranscript)? {
        transcripts(in: note, root: root).first { $0.transcript.audio == audioName }
    }

    /// Les enregistrements de la note qui ont leur transcription.
    func meetingAudio(in note: Note, root: URL) -> Set<String> {
        Set(transcripts(in: note, root: root).map(\.transcript.audio))
    }

    /// « Transcrire » pour les enregistrements de la note ; nil : pas sur cet
    /// appareil, ou un travail y est déjà en cours.
    func transcribing(_ note: Note, store: NoteStore) -> ((String) -> Void)? {
        guard #available(macOS 26.0, iOS 26.0, *), phases[note.uuid] == nil, recordingNoteUUID != note.uuid,
              Self.refusal(for: note) == nil else { return nil }
        return { [weak self] name in
            Task { await self?.transcribe(name, in: note, store: store, locale: MeetingSpeech.preferredLocale) }
        }
    }

    private final class Cached {
        let transcript: MeetingTranscript
        init(_ transcript: MeetingTranscript) { self.transcript = transcript }
    }
    private static let cache = NSCache<NSString, Cached>()

    // MARK: - Compte rendu

    /// Rédige en arrière-plan ; l'aperçu s'ouvre si la note est à l'écran.
    /// `.server` : seulement depuis « Envoyer au serveur JEV ».
    func writeReport(noteUUID uuid: String, with engine: WritingFeature.Engine, store: NoteStore) {
        guard phases[uuid] == nil, writing[uuid] == nil,
              let note = (store.notes + store.archivedNotes).first(where: { $0.uuid == uuid }), !note.isVault else { return }
        self.store = store
        let model: MeetingModel
        switch engine {
        case .device: model = device
        case .server:
            guard let config = server() else { return }
            model = .server(config)
        }
        let transcript = transcripts(in: note, root: store.attachmentsRoot).map(\.transcript.plainText).joined(separator: "\n")
        let notes = Self.ownNotes(note)
        presented = nil
        phases[uuid] = .writing(done: 0, total: MeetingReport.parts(transcript: transcript, limit: model.partScalars).count)
        writing[uuid] = Task { [weak self] in
            let outcome = await MeetingReportWriter.write(notes: notes, transcript: transcript, model: model) { done, total in
                Task { @MainActor in
                    if self?.writing[uuid] != nil { self?.phases[uuid] = .writing(done: done, total: max(total, 1)) }
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.writing[uuid] = nil
            self.phases[uuid] = nil
            let report = Report(noteUUID: uuid, engine: engine, outcome: outcome)
            self.reports[uuid] = report
            if store.currentNote?.uuid == uuid {
                self.presented = report
            } else {
                store.showToast("Le compte rendu de « \(note.effectiveTitle) » est prêt.", symbol: "text.badge.checkmark", duration: 8)
            }
        }
    }

    /// Arrête la rédaction en cours : aucune réponse tardive n'est montrée.
    func cancelReport(noteUUID uuid: String) {
        writing[uuid]?.cancel()
        writing[uuid] = nil
        phases[uuid] = nil
    }

    func isWriting(_ uuid: String) -> Bool { writing[uuid] != nil }

    /// « Ajouter à la note ». Rend pourquoi rien n'est écrit, ou nil.
    func add(_ report: Report, store: NoteStore) -> String? {
        guard case let .ok(result) = report.outcome else { return nil }
        if let refusal = store.addMeetingReport(result.text, engine: report.engine.label, noteUUID: report.noteUUID) { return refusal }
        reports[report.noteUUID] = nil
        presented = nil
        return nil
    }

    /// Ce que l'utilisateur a écrit : sans pièces jointes ni ligne de pilotage,
    /// ni un compte rendu déjà ajouté.
    static func ownNotes(_ note: Note) -> String {
        let text = WritingFeature.parts(of: note.content, keyword: note.keyword).text
        return text.components(separatedBy: "\n").prefix { $0 != MeetingReport.title }.joined(separator: "\n")
    }
}
