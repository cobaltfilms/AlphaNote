import Foundation
import Speech
import AVFoundation
import Combine

enum SpeechRecognizerError: Error, LocalizedError {
    case notAuthorized
    case notAvailable
    case audioEngineFailedToStart
    case recognitionFailed(String)
    /// Une note vocale enregistre : la dictée attend qu'elle soit finie (un seul micro).
    case microphoneBusy
    case unknown

    var errorDescription: String? {
        switch self {
        case .notAuthorized:
            #if os(macOS)
            return "Reconnaissance vocale non autorisée. Veuillez activer l'accès dans les préférences système."
            #else
            return "Reconnaissance vocale non autorisée. Veuillez activer l'accès dans les Réglages."
            #endif
        case .notAvailable:
            return "La reconnaissance vocale n'est pas disponible sur cet appareil."
        case .audioEngineFailedToStart:
            return "Impossible d'accéder au microphone."
        case .recognitionFailed(let message):
            return "Erreur de reconnaissance: \(message)"
        case .microphoneBusy:
            return "Termine d'abord la note vocale : le micro est pris par l'enregistrement."
        case .unknown:
            return "Une erreur inconnue s'est produite."
        }
    }
}

#if os(macOS)
@MainActor
final class SpeechRecognizer: ObservableObject {
    @Published private(set) var transcript = ""
    @Published private(set) var isListening = false
    @Published private(set) var error: SpeechRecognizerError?

    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()
    /// Le son est pris (`AudioUse`) : rendu à la fin de l'écoute, ou à la
    /// disparition de la barre qui écoutait.
    private var audioHold: AudioHold?
    /// Arrêt à la main en cours : le micro est coupé, le dernier résultat attendu.
    private var isFinishing = false
    /// Écoute en cours ; un résultat d'une écoute finie est ignoré.
    private var session = 0

    private var silenceTimer: DispatchSourceTimer?
    private let silenceQueue = DispatchQueue(label: "com.alphanote.speech.silence")
    private let silenceThreshold: TimeInterval = 3.0

    init(locale: Locale = .current) {
        self.speechRecognizer = SFSpeechRecognizer(locale: locale)
    }

    var isAvailable: Bool {
        speechRecognizer?.isAvailable ?? false
    }

    func requestAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    func startListening() async throws {
        guard !isListening else { return }

        error = nil
        transcript = ""

        // Un seul micro : la dictée attend la fin d'une note vocale.
        guard !AudioUse.isRecordingVoiceNote else {
            error = .microphoneBusy
            return
        }

        guard await requestAuthorization() else {
            error = .notAuthorized
            return
        }

        guard let speechRecognizer, speechRecognizer.isAvailable else {
            error = .notAvailable
            return
        }

        guard let hold = AudioHold(.dictation) else {
            self.error = .audioEngineFailedToStart
            return
        }
        audioHold = hold

        recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
        guard let recognitionRequest else {
            releaseAudio()
            self.error = .unknown
            return
        }

        recognitionRequest.shouldReportPartialResults = true
        recognitionRequest.requiresOnDeviceRecognition = false

        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)

        // Sans micro (ou format nul : sampleRate/canal à 0), installTap lève une
        // exception Objective-C non rattrapable → crash. On coupe court ici.
        guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
            self.recognitionRequest = nil
            releaseAudio()
            error = .audioEngineFailedToStart
            return
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self] buffer, _ in
            self?.recognitionRequest?.append(buffer)
        }

        audioEngine.prepare()

        do {
            try audioEngine.start()
        } catch {
            // Le tap installé ci-dessus doit partir : le prochain essai
            // planterait dans installTap (un seul tap par bus).
            inputNode.removeTap(onBus: 0)
            self.recognitionRequest = nil
            releaseAudio()
            self.error = .audioEngineFailedToStart
            return
        }

        isListening = true
        session += 1
        let current = session
        resetSilenceTimer()

        recognitionTask = speechRecognizer.recognitionTask(with: recognitionRequest) { [weak self] result, recognitionError in
            Task { @MainActor in
                guard let self, self.session == current else { return }

                if let result {
                    self.transcript = result.bestTranscription.formattedString
                    if result.isFinal {
                        self.finish()
                        return
                    }
                    if !self.isFinishing { self.resetSilenceTimer() }
                }

                if recognitionError != nil {
                    self.finish()
                }
            }
        }
    }

    /// Arrêt à la main ou après un silence : le micro se coupe tout de suite,
    /// mais la reconnaissance a encore 1 s pour rendre les derniers mots
    /// entendus ; `isListening` ne passe à faux (ce qui envoie la demande)
    /// qu'ensuite.
    func stopListening() {
        guard isListening, !isFinishing else { return }
        guard recognitionTask != nil else { finish(); return }
        isFinishing = true
        silenceTimer?.cancel()
        silenceTimer = nil
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        let current = session
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self, self.session == current else { return }
            self.finish()
        }
    }

    /// Abandon (✕, Échap, note vocale) : tout s'arrête tout de suite, et le
    /// texte qui arriverait encore est ignoré.
    func cancelListening() {
        finish()
    }

    /// Fin de l'écoute : micro, reconnaissance et son rendus, `isListening` à faux.
    private func finish() {
        guard isListening else { return }
        session += 1
        isFinishing = false
        silenceTimer?.cancel()
        silenceTimer = nil
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        releaseAudio()
        isListening = false
    }

    private func releaseAudio() {
        audioHold?.release()
        audioHold = nil
    }

    private func resetSilenceTimer() {
        silenceTimer?.cancel()

        let timer = DispatchSource.makeTimerSource(queue: silenceQueue)
        timer.schedule(deadline: .now() + silenceThreshold)
        timer.setEventHandler { [weak self] in
            Task { @MainActor in
                guard let self, self.isListening else { return }
                if !self.transcript.isEmpty {
                    self.stopListening()
                }
            }
        }
        silenceTimer = timer
        timer.resume()
    }
}
#else
@MainActor
final class SpeechRecognizer: ObservableObject {
    @Published private(set) var transcript = ""
    @Published private(set) var isListening = false
    @Published private(set) var error: SpeechRecognizerError?

    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let audioEngine = AVAudioEngine()
    /// Le son est pris (`AudioUse`) : rendu à la fin de l'écoute, ou à la
    /// disparition de la barre qui écoutait.
    private var audioHold: AudioHold?
    /// Arrêt à la main en cours : le micro est coupé, le dernier résultat attendu.
    private var isFinishing = false
    /// Écoute en cours ; un résultat d'une écoute finie est ignoré.
    private var session = 0

    private var silenceTimer: DispatchSourceTimer?
    private let silenceQueue = DispatchQueue(label: "com.alphanote.speech.silence")
    private let silenceThreshold: TimeInterval = 3.0

    init(locale: Locale = .current) {
        self.speechRecognizer = SFSpeechRecognizer(locale: locale)
    }

    var isAvailable: Bool {
        speechRecognizer?.isAvailable ?? false
    }

    func requestAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    func startListening() async throws {
        guard !isListening else { return }

        error = nil
        transcript = ""

        // Un seul micro : la dictée attend la fin d'une note vocale.
        guard !AudioUse.isRecordingVoiceNote else {
            error = .microphoneBusy
            return
        }

        guard await requestAuthorization() else {
            error = .notAuthorized
            return
        }

        guard let speechRecognizer, speechRecognizer.isAvailable else {
            error = .notAvailable
            return
        }

        // Catégorie enregistrement, musique baissée ; rendue à la fin de l'écoute.
        guard let hold = AudioHold(.dictation) else {
            self.error = .audioEngineFailedToStart
            return
        }
        audioHold = hold

        recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
        guard let recognitionRequest else {
            releaseAudio()
            self.error = .unknown
            return
        }

        recognitionRequest.shouldReportPartialResults = true
        recognitionRequest.requiresOnDeviceRecognition = false

        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)

        // Sans micro (ou format nul : sampleRate/canal à 0), installTap lève une
        // exception Objective-C non rattrapable → crash. On coupe court ici.
        guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
            self.recognitionRequest = nil
            releaseAudio()
            error = .audioEngineFailedToStart
            return
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self] buffer, _ in
            self?.recognitionRequest?.append(buffer)
        }

        audioEngine.prepare()

        do {
            try audioEngine.start()
        } catch {
            // Le tap installé ci-dessus doit partir : le prochain essai
            // planterait dans installTap (un seul tap par bus).
            inputNode.removeTap(onBus: 0)
            self.recognitionRequest = nil
            releaseAudio()
            self.error = .audioEngineFailedToStart
            return
        }

        isListening = true
        session += 1
        let current = session
        resetSilenceTimer()

        recognitionTask = speechRecognizer.recognitionTask(with: recognitionRequest) { [weak self] result, recognitionError in
            Task { @MainActor in
                guard let self, self.session == current else { return }

                if let result {
                    self.transcript = result.bestTranscription.formattedString
                    if result.isFinal {
                        self.finish()
                        return
                    }
                    if !self.isFinishing { self.resetSilenceTimer() }
                }

                if recognitionError != nil {
                    self.finish()
                }
            }
        }
    }

    /// Arrêt à la main ou après un silence : le micro se coupe tout de suite,
    /// mais la reconnaissance a encore 1 s pour rendre les derniers mots
    /// entendus ; `isListening` ne passe à faux (ce qui envoie la demande)
    /// qu'ensuite.
    func stopListening() {
        guard isListening, !isFinishing else { return }
        guard recognitionTask != nil else { finish(); return }
        isFinishing = true
        silenceTimer?.cancel()
        silenceTimer = nil
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        let current = session
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self, self.session == current else { return }
            self.finish()
        }
    }

    /// Abandon (✕, Échap, note vocale) : tout s'arrête tout de suite, et le
    /// texte qui arriverait encore est ignoré.
    func cancelListening() {
        finish()
    }

    /// Fin de l'écoute : micro, reconnaissance et son rendus, `isListening` à faux.
    private func finish() {
        guard isListening else { return }
        session += 1
        isFinishing = false
        silenceTimer?.cancel()
        silenceTimer = nil
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        releaseAudio()
        isListening = false
    }

    private func releaseAudio() {
        audioHold?.release()
        audioHold = nil
    }

    private func resetSilenceTimer() {
        silenceTimer?.cancel()

        let timer = DispatchSource.makeTimerSource(queue: silenceQueue)
        timer.schedule(deadline: .now() + silenceThreshold)
        timer.setEventHandler { [weak self] in
            Task { @MainActor in
                guard let self, self.isListening else { return }
                if !self.transcript.isEmpty {
                    self.stopListening()
                }
            }
        }
        silenceTimer = timer
        timer.resume()
    }
}
#endif
