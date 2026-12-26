import Foundation
#if canImport(FluidAudio)
import CoreML
import FluidAudio
#endif

/// Qui parle, dans une même piste : plusieurs personnes autour d'un micro, ou
/// plusieurs participants à distance. Les voix sont séparées sur l'appareil
/// (FluidAudio, modèles pyannote Community-1 : 21 Mo, téléchargés une fois) ;
/// aucun son ne sort. Le modèle dit quand chaque voix parle ; le code
/// ci-dessous rattache les mots, et l'utilisateur donne les noms.
enum MeetingVoices {
    static let enabledKey = "meetingVoices"
    static var isEnabled: Bool { isSupported && UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// Pas sur macOS 14 : un défaut de Core ML y fait planter ce calcul
    /// (FluidAudio nº 878, corrigé dans macOS 15).
    static var isSupported: Bool {
        #if os(macOS)
        if #available(macOS 15.0, *) { return true }
        return false
        #else
        return true
        #endif
    }

    /// Une prise de parole : `voice` vient du modèle, puis est renumérotée.
    struct Turn: Equatable, Sendable {
        var start: Double
        var end: Double
        var voice: Int
    }

    // MARK: - Règles

    /// Les voix numérotées dans l'ordre où elles parlent. Une voix entendue
    /// moins d'une seconde en tout est un bruit.
    static func numbered(_ turns: [Turn]) -> [Turn] {
        var spoken: [Int: Double] = [:]
        for turn in turns { spoken[turn.voice, default: 0] += turn.end - turn.start }
        var numbers: [Int: Int] = [:]
        return turns.sorted { $0.start < $1.start }.compactMap { turn in
            guard spoken[turn.voice, default: 0] >= 1 else { return nil }
            let number = numbers[turn.voice] ?? numbers.count + 1
            numbers[turn.voice] = number
            return Turn(start: turn.start, end: turn.end, voice: number)
        }
    }

    /// Les phrases, chacune avec sa voix. Une phrase est à qui en dit au moins
    /// 70 % (les bords des prises de parole sont flous) ; sinon elle est
    /// coupée là où la voix change. Une seule voix : rien n'est numéroté.
    static func segments(_ pieces: [MeetingSpeech.Piece], who: MeetingTranscript.Speaker?, turns: [Turn]) -> [MeetingTranscript.Segment] {
        guard Set(turns.map(\.voice)).count > 1 else { return MeetingSpeech.cut(pieces, who: who) }
        return MeetingSpeech.sentences(pieces).flatMap { sentence -> [MeetingTranscript.Segment] in
            var runs: [(voice: Int, pieces: [MeetingSpeech.Piece])] = []
            var spoken: [Int: Double] = [:]
            for piece in sentence {
                let voice = self.voice(of: piece, in: turns)
                spoken[voice, default: 0] += max(piece.end - piece.start, 0.01)
                if runs.last?.voice == voice { runs[runs.count - 1].pieces.append(piece) } else { runs.append((voice, [piece])) }
            }
            if let main = spoken.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), main.value >= 0.7 * spoken.values.reduce(0, +) {
                runs = [(main.key, sentence)]
            }
            // Un mot isolé entre deux autres n'est pas une prise de parole.
            var kept: [(voice: Int, pieces: [MeetingSpeech.Piece])] = []
            for run in runs {
                let length = (run.pieces.last?.end ?? 0) - (run.pieces.first?.start ?? 0)
                if !kept.isEmpty, length < 0.5 || kept[kept.count - 1].voice == run.voice {
                    kept[kept.count - 1].pieces += run.pieces
                } else {
                    kept.append(run)
                }
            }
            return kept.compactMap { run in
                MeetingSpeech.joined(run.pieces, who: who).map { var segment = $0; segment.voice = run.voice; return segment }
            }
        }
    }

    /// La voix qui parle le plus pendant ce mot, sinon la plus proche.
    private static func voice(of piece: MeetingSpeech.Piece, in turns: [Turn]) -> Int {
        var best = (overlap: 0.0, voice: 0), nearest = (distance: Double.infinity, voice: 0)
        for turn in turns {
            let overlap = min(piece.end, turn.end) - max(piece.start, turn.start)
            if overlap > best.overlap { best = (overlap, turn.voice) }
            if -overlap < nearest.distance { nearest = (-overlap, turn.voice) }
        }
        return best.overlap > 0 ? best.voice : nearest.voice
    }

    /// Les deux pistes ensemble. Sans casque, le micro réentend les
    /// participants à distance : une voix du micro dont l'essentiel est de
    /// l'écho est l'un d'eux, pas une personne de plus dans la pièce. « Voix 3 »
    /// désigne une seule personne : les numéros se suivent d'une piste à l'autre.
    static func merged(near: [MeetingTranscript.Segment], far: [MeetingTranscript.Segment]) -> [MeetingTranscript.Segment] {
        func words(_ segments: [MeetingTranscript.Segment]) -> [Int: Int] {
            segments.reduce(into: [:]) { if $1.who != .others, let voice = $1.voice { $0[voice, default: 0] += MeetingTranscript.words($1.text).count } }
        }
        var kept = MeetingTranscript.withoutEcho(near + far)
        let (before, after) = (words(near), words(kept))
        kept.removeAll { segment in
            guard segment.who != .others, let voice = segment.voice else { return false }
            return after[voice, default: 0] * 2 < before[voice, default: 0]
        }
        kept.sort { $0.start < $1.start }
        struct Key: Hashable { let far: Bool; let voice: Int }
        func key(_ segment: MeetingTranscript.Segment) -> Key? { segment.voice.map { Key(far: segment.who == .others, voice: $0) } }
        let voices = Set(kept.compactMap(key))
        var numbers: [Key: Int] = [:]
        return kept.map { segment in
            var segment = segment
            // Une seule voix sur sa piste : « Moi » ou « Les autres » suffit.
            if let key = key(segment), voices.filter({ $0.far == key.far }).count > 1 {
                let number = numbers[key] ?? numbers.count + 1
                numbers[key] = number
                segment.voice = number
            } else {
                segment.voice = nil
            }
            if far.isEmpty { segment.who = nil }
            return segment
        }
    }

    // MARK: - Le modèle

    /// Un dossier à AlphaNote : celui par défaut de FluidAudio est commun à
    /// d'autres apps, et la bibliothèque l'efface quand un chargement échoue.
    static var modelsDirectory: URL {
        URL(fileURLWithPath: DatabaseManager.defaultDatabaseDirectoryPath(), isDirectory: true).appendingPathComponent("models", isDirectory: true)
    }

    struct Unavailable: LocalizedError {
        var errorDescription: String? { "La distinction des voix demande macOS 15." }
    }

    /// Les prises de parole d'une piste brute.
    static func turns(in track: URL, models: URL = modelsDirectory) async throws -> [Turn] {
        #if canImport(FluidAudio)
        guard isSupported else { throw Unavailable() }
        AppLogger.mirrorsToConsole = false
        let manager = OfflineDiarizerManager(config: OfflineDiarizerConfig())
        try await manager.prepareModels(directory: models)
        let result = try await manager.process(audioSource: PCMSamples(url: track), audioLoadingSeconds: 0)
        var numbers: [String: Int] = [:]
        return result.segments.map { segment in
            let voice = numbers[segment.speakerId] ?? numbers.count + 1
            numbers[segment.speakerId] = voice
            return Turn(start: Double(segment.startTimeSeconds), end: Double(segment.endTimeSeconds), voice: voice)
        }
        #else
        throw Unavailable()
        #endif
    }
}

#if canImport(FluidAudio)
/// Une piste brute lue depuis le disque : trois heures n'entrent pas en mémoire.
private struct PCMSamples: AudioSampleSource {
    private let data: Data
    init(url: URL) throws { data = try Data(contentsOf: url, options: .mappedIfSafe) }

    var sampleCount: Int { data.count / MeetingAudio.bytesPerFrame }

    func copySamples(into destination: UnsafeMutablePointer<Float>, offset: Int, count: Int) throws {
        data.withUnsafeBytes { raw in
            for index in 0..<count {
                let place = (offset + index) * MeetingAudio.bytesPerFrame
                destination[index] = place + 1 < raw.count ? Float(raw.loadUnaligned(fromByteOffset: place, as: Int16.self)) / 32_768 : 0
            }
        }
    }
}
#endif
