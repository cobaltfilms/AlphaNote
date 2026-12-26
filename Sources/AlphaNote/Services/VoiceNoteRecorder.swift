import Foundation
import Speech
import AVFoundation
import Combine

/// Résultat d'un enregistrement : le fichier est déjà dans les pièces jointes
/// de la note.
struct VoiceNoteResult: Equatable {
    let noteUUID: String
    let audioName: String
    let transcript: String
    let duration: TimeInterval
    /// Réunion : la transcription horodatée, jointe à côté de l'audio.
    var transcriptName: String?
}

/// Qui se sert du son : enregistrement d'une note vocale, lecture (note
/// vocale, sonnerie), dictée. Un seul micro : la dictée attend la fin d'une
/// note vocale (`isRecordingVoiceNote`). Sur iOS, la session audio est
/// partagée : sa catégorie ne change pas pendant un enregistrement (une
/// lecture ou une sonnerie ne le coupe plus), et elle n'est rendue, ce qui
/// relance la musique des autres apps, que quand plus rien ne s'en sert.
@MainActor
enum AudioUse {
    enum Kind: Hashable { case recording, playback, dictation }

    /// Comptes par usage : la règle, sans matériel (testée telle quelle).
    struct Ledger: Equatable {
        private(set) var counts: [Kind: Int] = [:]

        var isRecording: Bool { counts[.recording] != nil }
        var isIdle: Bool { counts.isEmpty }

        /// Réglage de session à poser pour `kind` ; nil : garder celui de
        /// l'enregistrement en cours.
        func setting(for kind: Kind) -> Kind? {
            isRecording && kind != .recording ? nil : kind
        }

        mutating func begin(_ kind: Kind) { counts[kind, default: 0] += 1 }

        /// Vrai : plus rien ne se sert du son, la session peut être rendue.
        mutating func end(_ kind: Kind) -> Bool {
            guard let count = counts[kind] else { return false }
            counts[kind] = count > 1 ? count - 1 : nil
            return counts.isEmpty
        }
    }

    private(set) static var ledger = Ledger()

    static var isRecordingVoiceNote: Bool { ledger.isRecording }

    /// Prend le son pour `kind`. Faux : la session n'a pas pu être activée
    /// (iOS) ; rien n'est pris, et une session que plus rien n'utilise est rendue.
    @discardableResult
    static func begin(_ kind: Kind) -> Bool {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            switch ledger.setting(for: kind) {
            case .recording?: try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            case .playback?: try session.setCategory(.playback, mode: .default)
            case .dictation?: try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            case nil: break
            }
            try session.setActive(true)
        } catch {
            if ledger.isIdle { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
            return false
        }
        #endif
        ledger.begin(kind)
        return true
    }

    /// Rend le son pris pour `kind` (sans effet s'il ne l'était pas).
    static func end(_ kind: Kind) {
        guard ledger.end(kind) else { return }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}

/// Le son pris par un propriétaire (enregistreur, lecteur, dictée) : rendu à
/// `release()`, ou à sa disparition s'il disparaît sans s'arrêter (vue
/// fermée pendant une dictée). Sinon le compte d'`AudioUse` restait pris :
/// la session iOS n'était plus jamais rendue.
final class AudioHold {
    private let kind: AudioUse.Kind
    private var held = true

    /// Nil : le son n'a pas pu être pris (`AudioUse.begin`).
    @MainActor init?(_ kind: AudioUse.Kind) {
        guard AudioUse.begin(kind) else { return nil }
        self.kind = kind
    }

    @MainActor func release() {
        guard held else { return }
        held = false
        AudioUse.end(kind)
    }

    deinit {
        guard held else { return }
        let kind = self.kind
        Task { @MainActor in AudioUse.end(kind) }
    }
}

/// Note vocale : enregistre le micro dans un fichier m4a **et** transcrit en
/// même temps (reconnaissance vocale du système, sur l'appareil quand la langue
/// le permet).
///
/// L'enregistrement est la référence : si la transcription est refusée,
/// indisponible ou s'interrompt, le fichier est gardé et `transcriptionIssue`
/// dit pourquoi le texte manque. La reconnaissance du système s'arrête d'elle-même
/// (silence, ~1 min en mode serveur) : elle est relancée par segments tant que
/// l'enregistrement dure, et les segments sont mis bout à bout.
@MainActor
final class VoiceNoteRecorder: ObservableObject {
    @Published private(set) var isRecording = false
    /// Démarrage en cours (autorisations, micro) : un second appui l'attend.
    @Published private(set) var isStarting = false
    /// Arrêt en cours : le fichier est fermé, la fin de la transcription
    /// attendue (2,5 s au plus). Un nouvel enregistrement attend qu'il finisse.
    @Published private(set) var isStopping = false
    @Published private(set) var startedAt: Date?
    @Published private(set) var transcript = ""
    /// Pourquoi il n'y a pas (ou plus) de transcription. Nil : tout va bien.
    @Published private(set) var transcriptionIssue: String?
    /// Pourquoi l'enregistrement n'a pas démarré.
    @Published private(set) var error: String?

    /// Le micro s'est arrêté seul (appel, micro branché ou débranché) : à
    /// l'appelant de terminer l'enregistrement, qui garde ce qui a été capté.
    var onInterrupted: (() -> Void)?

    nonisolated static let notAuthorizedIssue = "Reconnaissance vocale non autorisée : l'audio est enregistré sans transcription."
    nonisolated static let unavailableIssue = "Transcription indisponible pour cette langue : l'audio est enregistré sans texte."
    nonisolated static let silenceIssue = "Transcription en pause, rien d'entendu : l'audio continue d'être enregistré."

    private let audioEngine = AVAudioEngine()
    private let sink = TapSink()
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private var committed: [String] = []
    private var current = ""
    private var segmentID = 0
    private var failuresInARow = 0
    private var noteUUID = ""
    private var audioName = ""
    private var segmentWaiters: [CheckedContinuation<Void, Never>] = []
    /// Le son pris pour l'enregistrement, rendu à son arrêt (ou à la disparition de l'enregistreur).
    private var recordingHold: AudioHold?
    private var interruptionObservers: [NSObjectProtocol] = []

    /// Pourquoi un enregistrement ne peut pas démarrer maintenant ; nil : il peut.
    nonisolated static func startRefusal(isRecording: Bool, isStarting: Bool, isStopping: Bool) -> String? {
        if isStopping { return "L'enregistrement précédent se termine : réessaie dans un instant." }
        if isRecording || isStarting { return "Un enregistrement est déjà en cours." }
        return nil
    }

    /// Démarre l'enregistrement pour la note. Faux : rien n'a démarré, voir `error`.
    @discardableResult
    func start(noteUUID: String) async -> Bool {
        // Pendant un arrêt, le fichier et la note de l'enregistrement
        // précédent ne doivent pas être remplacés par ceux du suivant.
        if let refusal = Self.startRefusal(isRecording: isRecording, isStarting: isStarting, isStopping: isStopping) {
            error = refusal
            return false
        }
        // Une réunion s'enregistre : un seul micro.
        guard !AudioUse.isRecordingVoiceNote else {
            error = "Un enregistrement est déjà en cours."
            return false
        }
        isStarting = true
        defer { isStarting = false }
        error = nil
        transcriptionIssue = nil
        transcript = ""
        committed = []
        current = ""
        failuresInARow = 0

        guard await Self.requestMicrophone() else {
            error = "Micro non autorisé. Autorise AlphaNote dans les réglages de confidentialité."
            return false
        }

        guard let hold = AudioHold(.recording) else {
            error = "Impossible d'accéder au microphone."
            return false
        }
        // Toute sortie sans enregistrement rend le son (et, sur iOS, la session).
        var started = false
        defer { if !started { hold.release() } }

        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        // Sans micro (format nul), installTap lève une exception Objective-C.
        guard format.sampleRate > 0, format.channelCount > 0 else {
            error = "Aucun microphone disponible."
            return false
        }

        let name = NoteAttachments.newAudioName()
        guard let url = NoteAttachments.fileURL(noteUUID: noteUUID, name: name) else {
            error = "Impossible de créer le fichier audio : identifiant de note invalide."
            return false
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: Int(format.channelCount),
                AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
            ]
            sink.file = try AVAudioFile(forWriting: url, settings: settings,
                                        commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        } catch {
            self.error = "Impossible de créer le fichier audio : \(error.localizedDescription)"
            return false
        }

        let sink = self.sink
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            sink.consume(buffer)
        }
        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            input.removeTap(onBus: 0)
            sink.file = nil
            try? FileManager.default.removeItem(at: url)
            self.error = "Impossible de démarrer le microphone."
            return false
        }

        self.noteUUID = noteUUID
        audioName = name
        startedAt = Date()
        isRecording = true
        started = true
        recordingHold = hold
        // Un nouveau numéro : une relance prévue pour l'enregistrement
        // précédent ne vaut plus, même si la transcription ne démarre pas.
        segmentID += 1
        isStarting = false
        observeInterruptions()
        await startTranscription()
        return true
    }

    /// Arrête, attend la fin du segment de transcription en cours et rend le
    /// résultat. Nil : rien n'était en cours, ou l'enregistrement est trop court.
    func stop() async -> VoiceNoteResult? {
        guard isRecording else { return nil }
        isRecording = false
        isStopping = true
        defer { isStopping = false }
        stopObservingInterruptions()
        // La note et le fichier de cet enregistrement-ci, pris avant l'attente.
        let noteUUID = self.noteUUID
        let audioName = self.audioName
        let duration = startedAt.map { Date().timeIntervalSince($0) } ?? 0
        startedAt = nil

        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        let hadRequest = sink.request != nil
        sink.request?.endAudio()
        sink.file = nil // ferme et finalise le m4a

        if hadRequest, task != nil {
            await waitForSegmentEnd(timeout: 2.5)
        }
        task?.cancel()
        task = nil
        sink.request = nil
        commitCurrent()
        recordingHold?.release()
        recordingHold = nil

        guard duration >= 0.7 else {
            NoteAttachments.remove(noteUUID: noteUUID, name: audioName)
            return nil
        }
        return VoiceNoteResult(noteUUID: noteUUID, audioName: audioName,
                               transcript: transcript.trimmingCharacters(in: .whitespacesAndNewlines),
                               duration: duration)
    }

    /// Abandonne : le fichier est supprimé, rien n'est ajouté à la note.
    func cancel() {
        guard isRecording else { return }
        isRecording = false
        startedAt = nil
        stopObservingInterruptions()
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        sink.request?.endAudio()
        sink.request = nil
        sink.file = nil
        task?.cancel()
        task = nil
        segmentID += 1
        recordingHold?.release()
        recordingHold = nil
        NoteAttachments.remove(noteUUID: noteUUID, name: audioName)
    }

    // MARK: - Interruptions

    /// Le micro qui s'arrête seul arrête l'enregistrement : appel ou alarme
    /// d'une autre app (iOS), micro branché ou débranché (le moteur s'arrête
    /// au changement de périphérique). Le fichier garde ce qui a été capté ;
    /// la bannière ne compte plus un silence qui n'est pas enregistré.
    private func observeInterruptions() {
        stopObservingInterruptions()
        let center = NotificationCenter.default
        interruptionObservers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: audioEngine, queue: .main) { [weak self] notification in
            let name = notification.name
            MainActor.assumeIsolated { self?.audioStopped(name, userInfo: nil) }
        })
        #if os(iOS)
        interruptionObservers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
            let name = notification.name
            let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            MainActor.assumeIsolated { self?.audioStopped(name, userInfo: [AVAudioSessionInterruptionTypeKey: type as Any]) }
        })
        #endif
    }

    private func stopObservingInterruptions() {
        for observer in interruptionObservers { NotificationCenter.default.removeObserver(observer) }
        interruptionObservers = []
    }

    private func audioStopped(_ name: Notification.Name, userInfo: [AnyHashable: Any]?) {
        guard isRecording, Self.stopsRecording(name, userInfo: userInfo, engineRunning: audioEngine.isRunning) else { return }
        onInterrupted?()
    }

    /// La notification arrête-t-elle l'enregistrement ? Changement de
    /// périphérique : si le moteur s'est arrêté. Interruption iOS : à son début.
    nonisolated static func stopsRecording(_ name: Notification.Name, userInfo: [AnyHashable: Any]?, engineRunning: Bool) -> Bool {
        if name == .AVAudioEngineConfigurationChange { return !engineRunning }
        #if os(iOS)
        if name == AVAudioSession.interruptionNotification {
            return (userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
        }
        #endif
        return false
    }

    // MARK: - Transcription

    private func startTranscription() async {
        let authorized = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
        guard isRecording else { return }
        guard authorized else {
            transcriptionIssue = Self.notAuthorizedIssue
            return
        }
        guard let recognizer = Self.makeRecognizer(), recognizer.isAvailable else {
            transcriptionIssue = Self.unavailableIssue
            return
        }
        self.recognizer = recognizer
        startSegment()
    }

    private func startSegment() {
        guard isRecording, let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // Sur l'appareil quand c'est possible : privé, et sans limite de durée.
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        request.addsPunctuation = true

        segmentID += 1
        let id = segmentID
        sink.request = request
        task = recognizer.recognitionTask(with: request) { [weak self] result, failure in
            let text = result?.bestTranscription.formattedString
            let finished = (result?.isFinal ?? false) || failure != nil
            Task { @MainActor in
                self?.handleSegment(id: id, text: text, finished: finished)
            }
        }
    }

    private func handleSegment(id: Int, text: String?, finished: Bool) {
        guard id == segmentID else { return }
        if let text {
            current = text
            publishTranscript()
            // La parole revient après une longue pause : la transcription aussi.
            if transcriptionIssue == Self.silenceIssue, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                transcriptionIssue = nil
            }
        }
        guard finished else { return }

        let wasEmpty = current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        failuresInARow = wasEmpty ? failuresInARow + 1 : 0
        commitCurrent()
        task = nil
        sink.request = nil
        let waiters = segmentWaiters
        segmentWaiters = []
        waiters.forEach { $0.resume() }

        guard isRecording else { return }
        if failuresInARow >= Self.emptySegmentsBeforeNotice {
            // Longue pause, ou reconnaissance qui ne répond plus : on le dit,
            // et on continue d'essayer, plus espacé, jusqu'à la fin.
            transcriptionIssue = Self.silenceIssue
        }
        let delay = Self.segmentRestartDelay(afterEmptySegmentsInARow: failuresInARow)
        let after = segmentID
        Task { @MainActor [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard let self, Self.restartIsCurrent(scheduledAfter: after, currentSegment: self.segmentID, isRecording: self.isRecording) else { return }
            self.startSegment()
        }
    }

    /// La relance différée vaut pour l'enregistrement et le segment après
    /// lesquels elle a été prévue : arrêté, ou un autre lancé pendant le
    /// délai (son premier segment a changé le numéro), elle ne fait rien.
    nonisolated static func restartIsCurrent(scheduledAfter segment: Int, currentSegment: Int, isRecording: Bool) -> Bool {
        isRecording && segment == currentSegment
    }

    nonisolated static let emptySegmentsBeforeNotice = 8

    /// Pause avant de relancer la transcription après un segment fini : aucune
    /// après de la parole ; 0,4 s après un segment vide (silence), puis de plus
    /// en plus espacé, 5 s au plus, sans jamais abandonner tant que
    /// l'enregistrement dure (une longue pause arrêtait la transcription pour
    /// tout le reste).
    nonisolated static func segmentRestartDelay(afterEmptySegmentsInARow failures: Int) -> TimeInterval {
        guard failures > 0 else { return 0 }
        guard failures >= emptySegmentsBeforeNotice else { return 0.4 }
        return min(5, 0.4 * pow(2, Double(failures - emptySegmentsBeforeNotice + 1)))
    }

    private func commitCurrent() {
        let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
        current = ""
        if !text.isEmpty { committed.append(text) }
        publishTranscript()
    }

    private func publishTranscript() {
        let live = current.trimmingCharacters(in: .whitespacesAndNewlines)
        transcript = (committed + (live.isEmpty ? [] : [live])).joined(separator: " ")
    }

    private func waitForSegmentEnd(timeout: TimeInterval) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            segmentWaiters.append(continuation)
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard let self else { return }
                // Délai dépassé : on libère l'attente, le texte partiel reste.
                let waiters = self.segmentWaiters
                self.segmentWaiters = []
                waiters.forEach { $0.resume() }
            }
        }
    }

    /// Langue du système, sinon la même langue dans un autre pays (fr-BE →
    /// fr-FR), sinon le français.
    static func makeRecognizer() -> SFSpeechRecognizer? {
        if let exact = SFSpeechRecognizer(locale: .current) { return exact }
        let language = Locale.current.language.languageCode?.identifier ?? "fr"
        let supported = SFSpeechRecognizer.supportedLocales()
            .filter { $0.language.languageCode?.identifier == language }
            .sorted { $0.identifier < $1.identifier }
        if let match = supported.first, let recognizer = SFSpeechRecognizer(locale: match) { return recognizer }
        return SFSpeechRecognizer(locale: Locale(identifier: "fr-FR"))
    }

    private static func requestMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }
}

/// Reçoit les tampons du micro sur le fil audio : les écrit dans le fichier et
/// les passe au segment de transcription du moment.
private final class TapSink: @unchecked Sendable {
    private let lock = NSLock()
    private var _file: AVAudioFile?
    private var _request: SFSpeechAudioBufferRecognitionRequest?

    var file: AVAudioFile? {
        get { lock.withLock { _file } }
        set { lock.withLock { _file = newValue } }
    }

    var request: SFSpeechAudioBufferRecognitionRequest? {
        get { lock.withLock { _request } }
        set { lock.withLock { _request = newValue } }
    }

    func consume(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let file = _file, request = _request
        lock.unlock()
        try? file?.write(from: buffer)
        request?.append(buffer)
    }
}

/// Lecture des notes vocales : une seule à la fois. Sur iOS, la session audio
/// est rendue à la fin de la lecture (la musique des autres apps reprend), et
/// une lecture pendant un enregistrement ne change pas la session (`AudioUse`).
@MainActor
final class VoiceNotePlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var playingURL: URL?
    private var player: AVAudioPlayer?
    private var audioHold: AudioHold?

    func toggle(_ url: URL) {
        if playingURL == url {
            stop()
            return
        }
        stop()
        audioHold = AudioHold(.playback)
        guard let player = try? AVAudioPlayer(contentsOf: url) else { stop(); return }
        player.delegate = self
        guard player.play() else { stop(); return }
        self.player = player
        playingURL = url
    }

    func stop() {
        player?.stop()
        player = nil
        playingURL = nil
        audioHold?.release()
        audioHold = nil
    }

    /// Durée du fichier, nil s'il est absent ou illisible.
    nonisolated static func duration(of url: URL) -> TimeInterval? {
        // La vue est redessinée à chaque frappe : la durée d'un fichier n'est lue qu'une fois.
        if let known = durations.object(forKey: url as NSURL) { return known.doubleValue }
        guard FileManager.default.fileExists(atPath: url.path),
              let player = try? AVAudioPlayer(contentsOf: url) else { return nil }
        durations.setObject(NSNumber(value: player.duration), forKey: url as NSURL)
        return player.duration
    }

    // NSCache est sûr entre fils.
    private nonisolated(unsafe) static let durations = NSCache<NSURL, NSNumber>()

    nonisolated static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        // Seulement si c'est encore la lecture en cours (pas celle d'après).
        Task { @MainActor in if self.player.map({ ObjectIdentifier($0) }) == finished { self.stop() } }
    }
}
