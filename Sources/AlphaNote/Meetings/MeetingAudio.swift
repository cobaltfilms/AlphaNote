import AVFoundation

/// Le son d'une réunion pendant qu'elle s'enregistre : du PCM brut, 16 kHz,
/// 16 bits, mono, petit-boutiste, sans en-tête. Un m4a interrompu (plantage,
/// batterie) est illisible ; du PCM brut ne l'est jamais. L'encodage se fait à
/// la fin (`encode`), et de nouveau au lancement si l'app s'est arrêtée avant.
enum MeetingAudio {
    static let sampleRate = 16_000.0
    static let bytesPerFrame = 2
    static let bitRatePerTrack = 32_000

    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true)!

    enum Failure: LocalizedError {
        case unreadable
        case empty
        case encoding(String)

        var errorDescription: String? {
            switch self {
            case .unreadable: return "Ce fichier audio ne se lit pas."
            case .empty: return "Il n'y a aucun son dans cet enregistrement."
            case let .encoding(detail): return "Le fichier audio n'a pas pu être écrit : \(detail)"
            }
        }
    }

    static func duration(of url: URL) -> Double {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.doubleValue ?? 0
        return size / Double(bytesPerFrame) / sampleRate
    }

    /// Un tampon de `frames` échantillons lus dans un fichier brut ; nil à la fin.
    static func read(_ handle: FileHandle, frames: Int) throws -> AVAudioPCMBuffer? {
        guard let data = try handle.read(upToCount: frames * bytesPerFrame), data.count >= bytesPerFrame else { return nil }
        let count = data.count / bytesPerFrame
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(count)
        data.withUnsafeBytes { raw in
            _ = raw.copyBytes(to: UnsafeMutableRawBufferPointer(start: buffer.int16ChannelData![0], count: count * bytesPerFrame))
        }
        return buffer
    }

    /// Les pistes brutes (une ou deux) dans un m4a : mono, ou stéréo avec la
    /// première à gauche. La plus courte est complétée par du silence.
    static func encode(tracks: [URL], to target: URL) throws {
        let frames = tracks.map { Int(duration(of: $0) * sampleRate) }
        guard let longest = frames.max(), longest > 0 else { throw Failure.empty }
        let channels = AVAudioChannelCount(tracks.count)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: Int(channels), AVEncoderBitRateKey: bitRatePerTrack * Int(channels)
        ]
        do {
            let handles = try tracks.map { try FileHandle(forReadingFrom: $0) }
            defer { handles.forEach { try? $0.close() } }
            let file = try AVAudioFile(forWriting: target, settings: settings, commonFormat: .pcmFormatInt16, interleaved: true)
            let chunk = 16_000 * 10
            var written = 0
            while written < longest {
                try autoreleasepool {
                    let count = min(chunk, longest - written)
                    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(count))!
                    buffer.frameLength = AVAudioFrameCount(count)
                    let samples = buffer.int16ChannelData![0]
                    samples.update(repeating: 0, count: count * handles.count)
                    for (channel, handle) in handles.enumerated() {
                        guard let part = try read(handle, frames: count) else { continue }
                        let source = part.int16ChannelData![0]
                        for frame in 0..<Int(part.frameLength) { samples[frame * handles.count + channel] = source[frame] }
                    }
                    try file.write(from: buffer)
                    written += count
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw Failure.encoding(error.localizedDescription)
        }
    }

    /// Un fichier audio quelconque (m4a, mp3, wav, aiff…) en pistes brutes.
    /// `targets` : une (tout est mélangé), ou deux pour relire Moi à gauche et
    /// Les autres à droite.
    static func decode(_ source: URL, to targets: [URL]) throws {
        guard let file = try? AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false), file.length > 0 else {
            throw Failure.unreadable
        }
        let split = targets.count == 2 && file.processingFormat.channelCount == 2
        let tracks = try targets.map { try PCMTrack(url: $0) }
        defer { tracks.forEach { $0.close() } }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else { throw Failure.unreadable }
        while file.framePosition < file.length {
            try autoreleasepool {
                do { try file.read(into: buffer) } catch { throw Failure.unreadable }
                for (index, track) in tracks.enumerated() { track.append(buffer, channel: split ? index : nil) }
                if buffer.frameLength == 0 { file.framePosition = file.length }
            }
        }
        guard tracks.contains(where: { $0.frames > 0 }) else { throw Failure.empty }
        if let error = tracks.compactMap(\.failure).first { throw error }
    }
}

/// Une piste brute en cours d'écriture : reçoit les tampons d'une source (au
/// format qu'elle a), les ramène à 16 kHz mono, comble les trous par du
/// silence pour que les horodatages restent justes, et passe le même son à la
/// transcription en direct.
final class PCMTrack: @unchecked Sendable {
    /// Au-delà, un retard de la source est un trou (micro débranché, Mac muet).
    private static let gapFrames = Int(MeetingAudio.sampleRate * 0.4)

    private let lock = NSLock()
    private let handle: FileHandle
    private var converter: AVAudioConverter?
    private var written = 0
    private var heard = false
    private var error: Error?
    private var closed = false
    /// Le son écrit et la position de son premier échantillon.
    var onAudio: (@Sendable (AVAudioPCMBuffer, Int) -> Void)?

    init(url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        handle = try FileHandle(forWritingTo: url)
        written = Int(try handle.seekToEnd()) / MeetingAudio.bytesPerFrame
    }

    var frames: Int { lock.withLock { written } }
    /// Un son a été entendu (pas seulement du silence numérique).
    var hasSignal: Bool { lock.withLock { heard } }
    /// Une écriture a échoué (disque plein).
    var failure: Error? { lock.withLock { error } }

    /// `at` : secondes, depuis le début, de la fin de ce tampon ; nil : à la
    /// suite. `channel` : ce canal seulement ; nil : tous mélangés.
    func append(_ buffer: AVAudioPCMBuffer, at end: Double? = nil, channel: Int? = nil) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, let mono = Self.mono(buffer, channel: channel), let converted = convert(mono) else { return }
        if let end {
            let missing = Int(end * MeetingAudio.sampleRate) - Int(converted.frameLength) - written
            if missing > Self.gapFrames { writeSilence(missing) }
        }
        write(converted)
    }

    /// Complète par du silence jusqu'à `seconds` (fin de la réunion).
    func pad(to seconds: Double) {
        lock.lock()
        defer { lock.unlock() }
        let missing = Int(seconds * MeetingAudio.sampleRate) - written
        if !closed, missing > Self.gapFrames { writeSilence(missing) }
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        try? handle.close()
    }

    private func writeSilence(_ count: Int) {
        var left = count
        while left > 0 {
            let size = min(left, 160_000)
            let silence = AVAudioPCMBuffer(pcmFormat: MeetingAudio.format, frameCapacity: AVAudioFrameCount(size))!
            silence.frameLength = AVAudioFrameCount(size)
            silence.int16ChannelData![0].update(repeating: 0, count: size)
            write(silence)
            left -= size
        }
    }

    private func write(_ buffer: AVAudioPCMBuffer) {
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }
        let samples = buffer.int16ChannelData![0]
        if !heard { heard = (0..<count).contains { samples[$0] != 0 } }
        do {
            try handle.write(contentsOf: Data(bytes: samples, count: count * MeetingAudio.bytesPerFrame))
        } catch {
            if self.error == nil { self.error = error }
            return
        }
        onAudio?(buffer, written)
        written += count
    }

    /// Mono 32 bits. Une interface à plus de deux entrées a rarement plus d'un
    /// micro branché : ses canaux s'additionnent au lieu de se diluer.
    private static func mono(_ buffer: AVAudioPCMBuffer, channel: Int?) -> AVAudioPCMBuffer? {
        guard let source = buffer.floatChannelData, buffer.frameLength > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false),
              let result = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength) else { return nil }
        result.frameLength = buffer.frameLength
        let count = Int(buffer.format.channelCount), stride = buffer.stride
        let channels = channel.map { [min($0, count - 1)] } ?? Array(0..<count)
        let gain: Float = channels.count == 2 ? 0.5 : 1
        let target = result.floatChannelData![0]
        for frame in 0..<Int(buffer.frameLength) {
            var sum: Float = 0
            for index in channels { sum += source[index][frame * stride] }
            target[frame] = max(-1, min(1, sum * gain))
        }
        return result
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: MeetingAudio.format)
        }
        guard let converter else { return nil }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * MeetingAudio.sampleRate / buffer.format.sampleRate) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: MeetingAudio.format, frameCapacity: capacity) else { return nil }
        var given = false
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            // Le flux continue au prochain tampon : jamais « fin ».
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        return failure == nil ? output : nil
    }
}
