import AVFoundation
import Combine
import Foundation

/// Enregistre une réunion : le micro et, sur Mac, le son du Mac, chacun dans sa
/// piste brute, transcrits en direct. La source qui s'arrête (micro débranché,
/// appel, casque) ne termine pas la réunion : elle est relancée jusqu'à la fin,
/// et le trou est du silence.
@MainActor
final class MeetingRecorder: ObservableObject {
    /// Ce que donne chaque source, pour le bandeau.
    enum Source: Equatable {
        case off
        /// Rien entendu (encore) : silence, ou autorisation refusée.
        case silent
        case heard
        case failed(String)
    }

    @Published private(set) var startedAt: Date?
    @Published private(set) var mic = Source.off
    @Published private(set) var system = Source.off
    /// Les derniers mots entendus.
    @Published private(set) var live = ""
    /// Pourquoi il n'y a pas de texte en direct ; l'audio continue.
    @Published private(set) var transcriptionIssue: String?
    @Published private(set) var isPreparingLanguage = false

    /// Le disque ne prend plus rien : à l'appelant de terminer, ce qui est écrit est gardé.
    var onWriteFailure: (() -> Void)?

    static let minimumFreeBytes: Int64 = 500_000_000

    private final class Track {
        let pcm: PCMTrack
        let chunks: AsyncStream<PCMChunk>.Continuation
        var transcription: Task<Void, Error>?
        init(pcm: PCMTrack, chunks: AsyncStream<PCMChunk>.Continuation) { self.pcm = pcm; self.chunks = chunks }
    }

    private var micTrack: Track?
    private var systemTrack: Track?
    private var engine: AVAudioEngine?
    private var observers: [NSObjectProtocol] = []
    private var ticker: Task<Void, Never>?
    private var hold: AudioHold?
    private var activity: NSObjectProtocol?
    private var origin: UInt64 = 0
    private var spoken: [(who: MeetingTranscript.Speaker, text: String)] = []
    private var partial: [MeetingTranscript.Speaker: String] = [:]
    #if os(macOS)
    private var tap: SystemAudioTap?
    #endif

    /// Lance l'enregistrement dans le dossier de `session`. Rend pourquoi rien n'a démarré, ou nil.
    func start(_ session: MeetingSession, root: URL, withSystemAudio: Bool) async -> String? {
        guard startedAt == nil else { return "Une réunion s'enregistre déjà." }
        guard await Self.requestMicrophone() else {
            return "Micro non autorisé. Autorise AlphaNote dans les réglages de confidentialité."
        }
        guard !AudioUse.isRecordingVoiceNote, let hold = AudioHold(.recording) else {
            return "Le micro est pris par un autre enregistrement : termine-le d'abord."
        }
        self.hold = hold
        do {
            try session.save(in: root)
            let free = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
            if let free, free < Self.minimumFreeBytes { throw Refusal(text: "Il reste trop peu de place sur le disque pour enregistrer une réunion.") }
            origin = mach_absolute_time()
            micTrack = try makeTrack(session.mic(in: root), locale: session.locale, who: .me)
            try startMic()
        } catch {
            tearDown()
            session.remove(in: root)
            return (error as? Refusal)?.text ?? "Impossible de démarrer l'enregistrement : \(error.localizedDescription)"
        }
        mic = .silent
        #if os(macOS)
        if withSystemAudio { startSystemAudio(session, root: root) }
        #endif
        startedAt = session.startedAt
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Réunion en cours d'enregistrement")
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.tick()
            }
        }
        return nil
    }

    private struct Refusal: Error { let text: String }

    /// Arrête les sources et ferme les pistes. Le texte en direct n'est qu'un
    /// affichage : la transcription gardée est refaite depuis les pistes, avec
    /// le réglage précis du moteur (une à deux secondes par minute de réunion).
    func stop() {
        guard startedAt != nil else { return }
        startedAt = nil
        let length = elapsed(mach_absolute_time())
        let tracks = [micTrack, systemTrack].compactMap { $0 }
        stopSources()
        tracks.forEach {
            $0.transcription?.cancel()
            $0.pcm.pad(to: length)
        }
        tearDown()
    }

    /// ⌘Q ou abandon : tout s'arrête tout de suite, sans attendre la transcription.
    func halt() {
        startedAt = nil
        micTrack?.transcription?.cancel()
        systemTrack?.transcription?.cancel()
        tearDown()
    }

    private func stopSources() {
        ticker?.cancel()
        ticker = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        #if os(macOS)
        tap?.stop()
        tap = nil
        #endif
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        hold?.release()
        hold = nil
    }

    private func tearDown() {
        stopSources()
        for track in [micTrack, systemTrack].compactMap({ $0 }) {
            track.pcm.close()
            track.chunks.finish()
        }
        micTrack = nil
        systemTrack = nil
        (mic, system) = (.off, .off)
        (live, transcriptionIssue, isPreparingLanguage) = ("", nil, false)
        (spoken, partial) = ([], [:])
    }

    // MARK: - Pistes

    private func makeTrack(_ url: URL, locale: String, who: MeetingTranscript.Speaker) throws -> Track {
        let pcm = try PCMTrack(url: url)
        // Le son attend ici pendant le téléchargement du modèle de langue.
        let (stream, continuation) = AsyncStream.makeStream(of: PCMChunk.self)
        pcm.onAudio = { buffer, position in continuation.yield(PCMChunk(buffer: buffer, position: position)) }
        let track = Track(pcm: pcm, chunks: continuation)
        track.transcription = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                _ = try await MeetingSpeech.transcribe(stream, locale: locale, who: who, live: true, preparing: { [weak self] busy in
                    Task { @MainActor [weak self] in self?.isPreparingLanguage = busy }
                }, heard: { [weak self] heard in
                    Task { @MainActor [weak self] in self?.show(heard, from: who) }
                })
            } catch {
                // Plus personne n'écoute : le son n'est plus gardé en mémoire.
                continuation.finish()
                let issue = (error as? MeetingSpeech.Failure)?.errorDescription ?? "Texte en direct interrompu : la transcription sera refaite à la fin."
                await MainActor.run { [weak self] in if self?.startedAt != nil { self?.transcriptionIssue = issue } }
                throw error
            }
        }
        return track
    }

    private func show(_ heard: MeetingSpeech.Heard, from who: MeetingTranscript.Speaker) {
        guard startedAt != nil else { return }
        switch heard {
        case let .partial(text): partial[who] = text
        case let .final(segments):
            partial[who] = nil
            spoken += segments.map { (who, $0.text) }
            spoken = Array(spoken.suffix(6))
        }
        let current = partial.sorted { $0.key.rawValue < $1.key.rawValue }.map { ($0.key, $0.value) }
        live = (spoken.map { ($0.who, $0.text) } + current).map { who, text in
            systemTrack == nil ? text : "\(who.label) : \(text.trimmingCharacters(in: .whitespaces))"
        }.joined(separator: "\n")
    }

    private nonisolated static func seconds(_ time: UInt64, since origin: UInt64) -> Double {
        time > origin ? AVAudioTime.seconds(forHostTime: time - origin) : 0
    }

    private func elapsed(_ time: UInt64) -> Double { Self.seconds(time, since: origin) }

    // MARK: - Micro

    private func startMic() throws {
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        let engine = AVAudioEngine()
        self.engine = engine
        let format = engine.inputNode.outputFormat(forBus: 0)
        // Sans micro (format nul), installTap lève une exception Objective-C.
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Refusal(text: "Aucun microphone disponible.") }
        guard let pcm = micTrack?.pcm else { return }
        let origin = self.origin
        engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { @Sendable buffer, time in
            let start = time.isHostTimeValid ? time.hostTime : mach_absolute_time()
            pcm.append(buffer, at: Self.seconds(start, since: origin) + Double(buffer.frameLength) / buffer.format.sampleRate)
        }
        engine.prepare()
        try engine.start()
        // Micro branché ou débranché : le moteur s'arrête, `tick` le relance.
        observers.append(NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.restartMicIfNeeded() }
        })
    }

    private func restartMicIfNeeded() {
        guard startedAt != nil, engine?.isRunning != true else { return }
        do {
            try startMic()
            mic = .silent
        } catch {
            mic = .failed((error as? Refusal)?.text ?? "Le micro ne répond plus.")
        }
    }

    private static func requestMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    // MARK: - Son du Mac

    #if os(macOS)
    /// Sans lui (refus, ancien macOS), la réunion s'enregistre au micro, et le bandeau le dit.
    private func startSystemAudio(_ session: MeetingSession, root: URL) {
        guard SystemAudioTap.isSupported else {
            system = .failed("Le son du Mac demande macOS 14.4 : seul le micro est enregistré.")
            return
        }
        do {
            let track = try makeTrack(session.system(in: root), locale: session.locale, who: .others)
            systemTrack = track
            let origin = self.origin
            let pcm = track.pcm
            let tap = SystemAudioTap { buffer, time in
                pcm.append(buffer, at: Self.seconds(time, since: origin) + Double(buffer.frameLength) / buffer.format.sampleRate)
            }
            try tap.start()
            self.tap = tap
            system = .silent
        } catch {
            systemTrack?.pcm.close()
            systemTrack?.chunks.finish()
            system = .failed("\(error.localizedDescription) Seul le micro est enregistré.")
        }
    }
    #endif

    // MARK: - Chaque seconde

    private func tick() {
        guard startedAt != nil else { return }
        if micTrack?.pcm.failure != nil || systemTrack?.pcm.failure != nil {
            onWriteFailure?()
            return
        }
        restartMicIfNeeded()
        if mic == .silent, micTrack?.pcm.hasSignal == true { mic = .heard }
        if system == .silent, systemTrack?.pcm.hasSignal == true { system = .heard }
    }
}
