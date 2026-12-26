import AVFoundation
import CoreMedia
import Speech

/// Transcription d'une réunion sur l'appareil (Mac et iPhone, version 26 ou
/// plus) : `SpeechTranscriber`, sinon `DictationTranscriber` pour les langues
/// qu'il n'a pas (le néerlandais). Le même chemin sert en direct et sur un
/// fichier ; il est environ 60 fois plus rapide que la parole.
enum MeetingSpeech {
    static let localeKey = "meetingLocale"
    static let tooOld = "La transcription demande macOS 26 ou iOS 26 : l'audio est gardé, sans texte."

    enum Failure: LocalizedError {
        case unavailable
        case language(String)
        case download(String)

        var errorDescription: String? {
            switch self {
            case .unavailable: return MeetingSpeech.tooOld
            case let .language(name): return "La transcription n'existe pas en \(name) sur cet appareil : l'audio est gardé, sans texte."
            case let .download(detail): return "Le modèle de langue n'a pas pu être téléchargé (\(detail)) : l'audio est gardé, « Transcrire » réessaie."
            }
        }
    }

    /// Un résultat : ce qui est entendu maintenant (provisoire) ou pour de bon.
    enum Heard: Sendable {
        case partial(String)
        case final([MeetingTranscript.Segment])
    }

    static func name(of locale: String) -> String {
        Locale(identifier: "fr").localizedString(forIdentifier: locale) ?? locale
    }

    /// Langue choisie la dernière fois, sinon celle du système.
    static var preferredLocale: String {
        let stored = UserDefaults.standard.string(forKey: localeKey) ?? ""
        return stored.isEmpty ? Locale.current.identifier(.bcp47) : stored
    }

    /// Langues proposées : celle du système et les plus probables ici, une
    /// seule par langue, puis les autres par ordre alphabétique.
    static func availableLocales() async -> [String] {
        guard #available(macOS 26.0, iOS 26.0, *) else { return [] }
        let supported = await SpeechTranscriber.supportedLocales + DictationTranscriber.supportedLocales
        var byLanguage: [String: String] = [:]
        let region = Locale.current.region?.identifier
        for locale in supported {
            guard let language = locale.language.languageCode?.identifier else { continue }
            let id = locale.identifier(.bcp47)
            // Le pays du système d'abord (fr-BE, nl-BE), sinon le pays principal (fr-FR).
            let rank = { (id: String) -> Int in
                let country = Locale(identifier: id).region?.identifier
                return country == region ? 0 : country == language.uppercased() ? 1 : id == "en-GB" ? 1 : 2
            }
            if let known = byLanguage[language], (rank(known), known) <= (rank(id), id) { continue }
            byLanguage[language] = id
        }
        let first = [Locale.current.language.languageCode?.identifier ?? "fr", "fr", "nl", "en", "de"]
        return byLanguage.sorted { a, b in
            let (ia, ib) = (first.firstIndex(of: a.key) ?? 99, first.firstIndex(of: b.key) ?? 99)
            return ia == ib ? name(of: a.value) < name(of: b.value) : ia < ib
        }.map(\.value)
    }

    /// Transcrit un son, au rythme où il arrive, jusqu'à sa fin. `live` : pour
    /// l'affichage, le texte suit la parole (moins d'une seconde) mais ponctue
    /// moins bien ; sans, le moteur attend une dizaine de secondes de contexte.
    /// `preparing` : vrai pendant le téléchargement du modèle de langue.
    static func transcribe<Audio: AsyncSequence & Sendable>(
        _ audio: Audio, locale: String, who: MeetingTranscript.Speaker?, live: Bool = false,
        preparing: @escaping @Sendable (Bool) -> Void = { _ in },
        heard: @escaping @Sendable (Heard) -> Void = { _ in }
    ) async throws -> [Piece] where Audio.Element == PCMChunk {
        guard #available(macOS 26.0, iOS 26.0, *) else { throw Failure.unavailable }
        let wanted = Locale(identifier: locale)
        var spoken: [Piece] = []
        func receive(_ text: AttributedString, _ range: CMTimeRange, _ isFinal: Bool) {
            guard isFinal else { heard(.partial(String(text.characters))); return }
            let pieces = Self.pieces(text, range: range)
            spoken += pieces
            heard(.final(cut(pieces, who: who)))
        }
        if SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) {
            let module = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: live ? [.volatileResults, .fastResults] : [], attributeOptions: [.audioTimeRange])
            let run = try await start(module, audio, preparing)
            for try await result in module.results { receive(result.text, result.range, result.isFinal) }
            try await run.value
        } else if let locale = await DictationTranscriber.supportedLocale(equivalentTo: wanted) {
            let module = DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                                              reportingOptions: [.volatileResults], attributeOptions: [.audioTimeRange])
            let run = try await start(module, audio, preparing)
            for try await result in module.results { receive(result.text, result.range, result.isFinal) }
            try await run.value
        } else {
            throw Failure.language(name(of: locale))
        }
        return spoken
    }

    /// Installe le modèle de langue s'il manque, puis lance l'analyse.
    @available(macOS 26.0, iOS 26.0, *)
    private static func start<Audio: AsyncSequence & Sendable>(
        _ module: any SpeechModule, _ audio: Audio, _ preparing: @Sendable (Bool) -> Void
    ) async throws -> Task<Void, Error> where Audio.Element == PCMChunk {
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                preparing(true)
                defer { preparing(false) }
                try await request.downloadAndInstall()
            }
        } catch {
            throw Failure.download(error.localizedDescription)
        }
        // Presque toujours 16 kHz 16 bits, notre format ; sinon converti.
        let target = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: MeetingAudio.format) ?? MeetingAudio.format
        let analyzer = SpeechAnalyzer(modules: [module])
        return Task {
            do {
                let inputs = audio.map { chunk in
                    AnalyzerInput(buffer: try chunk.converted(to: target), bufferStartTime: CMTime(value: CMTimeValue(chunk.position), timescale: CMTimeScale(MeetingAudio.sampleRate)))
                }
                if let last = try await analyzer.analyzeSequence(inputs) {
                    try await analyzer.finalizeAndFinish(through: last)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        }
    }

    @available(macOS 26.0, iOS 26.0, *)
    private static func pieces(_ text: AttributedString, range: CMTimeRange) -> [Piece] {
        var pieces: [Piece] = []
        for run in text.runs {
            let time = run.audioTimeRange
            let start = time?.start.seconds ?? pieces.last?.end ?? range.start.seconds
            pieces.append(Piece(text: String(text[run.range].characters), start: start, end: time?.end.seconds ?? start))
        }
        return pieces
    }

    struct Piece: Equatable, Sendable { let text: String; let start: Double; let end: Double }

    /// Le moteur rend parfois une minute d'un bloc : coupé à la fin d'une
    /// phrase, à un silence de plus d'une seconde, ou au bout de 30 secondes.
    static func sentences(_ pieces: [Piece]) -> [[Piece]] {
        var result: [[Piece]] = []
        var open: [Piece] = []
        for piece in pieces {
            if let first = open.first, let end = open.map(\.end).max(), piece.start - end > 1 || piece.end - first.start > 30 {
                result.append(open)
                open = []
            }
            open.append(piece)
            if let last = piece.text.trimmingCharacters(in: .whitespaces).last, ".?!…".contains(last) {
                result.append(open)
                open = []
            }
        }
        return open.isEmpty ? result : result + [open]
    }

    static func joined(_ pieces: [Piece], who: MeetingTranscript.Speaker?) -> MeetingTranscript.Segment? {
        let text = pieces.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = pieces.first?.start, let end = pieces.map(\.end).max(), !text.isEmpty else { return nil }
        return .init(start: start, end: end, who: who, text: text)
    }

    static func cut(_ pieces: [Piece], who: MeetingTranscript.Speaker?) -> [MeetingTranscript.Segment] {
        sentences(pieces).compactMap { joined($0, who: who) }
    }
}

/// Un morceau de son et sa place dans l'enregistrement (en échantillons).
struct PCMChunk: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
    let position: Int

    func converted(to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        guard buffer.format != format else { return buffer }
        guard let converter = AVAudioConverter(from: buffer.format, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 64)
        else { throw MeetingAudio.Failure.unreadable }
        var given = false
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            if given { status.pointee = .endOfStream; return nil }
            given = true
            status.pointee = .haveData
            return self.buffer
        }
        if let failure { throw failure }
        return output
    }
}

/// Une piste brute relue par le moteur à son rythme : jamais toute en mémoire.
struct PCMFileChunks: AsyncSequence, Sendable {
    typealias Element = PCMChunk
    let url: URL
    /// Part déjà lue, de 0 à 1.
    var progress: @Sendable (Double) -> Void = { _ in }

    final class Iterator: AsyncIteratorProtocol {
        private let handle: FileHandle?
        private let total: Double
        private let progress: @Sendable (Double) -> Void
        private var position = 0

        init(_ url: URL, _ progress: @escaping @Sendable (Double) -> Void) {
            handle = try? FileHandle(forReadingFrom: url)
            total = Swift.max(1, MeetingAudio.duration(of: url) * MeetingAudio.sampleRate)
            self.progress = progress
        }

        func next() async throws -> PCMChunk? {
            try Task.checkCancellation()
            guard let buffer = try handle.flatMap({ try MeetingAudio.read($0, frames: 16_000) }) else {
                try? handle?.close()
                return nil
            }
            defer { position += Int(buffer.frameLength) }
            progress(Double(position) / total)
            return PCMChunk(buffer: buffer, position: position)
        }
    }

    func makeAsyncIterator() -> Iterator { Iterator(url, progress) }
}
