import AVFoundation
import XCTest
@testable import AlphaNote

/// Le son d'une réunion : pistes brutes, trous, encodage, relecture. Des sons
/// fabriqués, aucun micro. La vraie reconnaissance vocale n'est essayée que si
/// `ALPHANOTE_MEETING_SAMPLE` désigne un fichier audio.
final class MeetingAudioTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("meeting-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func tone(seconds: Double, rate: Double = 48_000, channels: AVAudioChannelCount = 1, interleaved: Bool = false,
                      only: Int? = nil) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: interleaved)!
        let count = Int(seconds * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        for channel in 0..<Int(channels) {
            for frame in 0..<count {
                let value = only == nil || only == channel ? Float(sin(Double(frame) * 2 * .pi * 440 / rate) * 0.5) : 0
                buffer.floatChannelData![channel][frame * buffer.stride] = value
            }
        }
        return buffer
    }

    private func samples(_ url: URL) throws -> [Int16] {
        let data = try Data(contentsOf: url)
        return data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    }

    private func level(_ samples: ArraySlice<Int16>) -> Double {
        samples.isEmpty ? 0 : (samples.reduce(0) { $0 + pow(Double($1), 2) } / Double(samples.count)).squareRoot()
    }

    func testTrackConvertsFillsGapsAndResumes() throws {
        let url = root.appendingPathComponent("mic.pcm")
        let track = try PCMTrack(url: url)
        XCTAssertFalse(track.hasSignal)
        for index in 1...10 { track.append(tone(seconds: 0.1), at: Double(index) * 0.1) }
        // Micro débranché de 1 s à 3 s, puis une interface stéréo entrelacée à 44,1 kHz.
        track.append(tone(seconds: 0.5, rate: 44_100, channels: 2, interleaved: true), at: 3.5)
        track.pad(to: 5)
        track.close()
        XCTAssertTrue(track.hasSignal)
        XCTAssertNil(track.failure)
        let written = try samples(url)
        XCTAssertEqual(Double(written.count) / 16_000, 5, accuracy: 0.02)
        XCTAssertGreaterThan(level(written[2_000..<14_000]), 5_000)
        XCTAssertEqual(level(written[18_000..<46_000]), 0)
        XCTAssertGreaterThan(level(written[50_000..<55_000]), 5_000)
        XCTAssertEqual(level(written[60_000...]), 0)
    }

    func testManyInputsAreNotDiluted() throws {
        let url = root.appendingPathComponent("mic.pcm")
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 8)!
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false, channelLayout: layout)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
        buffer.frameLength = 48_000
        for frame in 0..<48_000 { buffer.floatChannelData![5][frame] = Float(sin(Double(frame) * 0.05) * 0.5) }
        let track = try PCMTrack(url: url)
        track.append(buffer)
        track.close()
        XCTAssertGreaterThan(level(try samples(url)[2_000..<14_000]), 5_000)
    }

    func testEncodeThenDecodeKeepsWhoSpeaks() throws {
        let mic = root.appendingPathComponent("mic.pcm"), system = root.appendingPathComponent("system.pcm")
        let a = try PCMTrack(url: mic), b = try PCMTrack(url: system)
        a.append(tone(seconds: 2)); a.close()
        b.pad(to: 2); b.append(tone(seconds: 2)); b.close()
        let audio = root.appendingPathComponent("a.m4a")
        try MeetingAudio.encode(tracks: [mic, system], to: audio)
        let file = try AVAudioFile(forReading: audio)
        XCTAssertEqual(file.fileFormat.channelCount, 2)
        XCTAssertEqual(Double(file.length) / file.fileFormat.sampleRate, 4, accuracy: 0.2)

        let left = root.appendingPathComponent("l.pcm"), right = root.appendingPathComponent("r.pcm")
        try MeetingAudio.decode(audio, to: [left, right])
        let (l, r) = (try samples(left), try samples(right))
        XCTAssertGreaterThan(level(l[8_000..<24_000]), 5_000)
        XCTAssertLessThan(level(l[40_000..<56_000]), 200)
        XCTAssertLessThan(level(r[8_000..<24_000]), 200)
        XCTAssertGreaterThan(level(r[40_000..<56_000]), 5_000)
    }

    func testUnreadableAndEmpty() throws {
        let text = root.appendingPathComponent("x.mp3")
        try Data("pas du son".utf8).write(to: text)
        XCTAssertThrowsError(try MeetingAudio.decode(text, to: [root.appendingPathComponent("o.pcm")]))
        let empty = root.appendingPathComponent("e.pcm")
        FileManager.default.createFile(atPath: empty.path, contents: nil)
        XCTAssertThrowsError(try MeetingAudio.encode(tracks: [empty], to: root.appendingPathComponent("e.m4a")))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("e.m4a").path))
    }

    func testCutIntoSentences() {
        let pieces: [MeetingSpeech.Piece] = [
            .init(text: "Bonjour", start: 0, end: 0.5), .init(text: " à tous.", start: 0.5, end: 1),
            .init(text: " On", start: 1.2, end: 1.4), .init(text: " commence", start: 1.4, end: 2),
            .init(text: " après la pause", start: 4, end: 5), .init(text: " ", start: 5, end: 5)
        ]
        let cut = MeetingSpeech.cut(pieces, who: .me)
        XCTAssertEqual(cut.map(\.text), ["Bonjour à tous.", "On commence", "après la pause"])
        XCTAssertEqual(cut.map(\.start), [0, 1.2, 4])
        let long = (0..<100).map { MeetingSpeech.Piece(text: " mot", start: Double($0), end: Double($0) + 1) }
        XCTAssertTrue(MeetingSpeech.cut(long, who: nil).allSatisfy { $0.end - $0.start <= 30 })
    }

    /// Part des mots de `b` que `a` contient aussi.
    private static func shared(_ a: [MeetingSpeech.Piece], _ b: [MeetingSpeech.Piece]) -> Double {
        let words = { (segments: [MeetingSpeech.Piece]) in Set(segments.flatMap { MeetingTranscript.words($0.text) }) }
        return Double(words(a).intersection(words(b)).count) / Double(max(1, words(b).count))
    }

    /// Deux pistes transcrites en même temps, comme en réunion.
    func testRealSpeech() async throws {
        guard let path = ProcessInfo.processInfo.environment["ALPHANOTE_MEETING_SAMPLE"] else { throw XCTSkip("pas d'enregistrement d'essai") }
        let locale = ProcessInfo.processInfo.environment["ALPHANOTE_MEETING_LOCALE"] ?? "fr-BE"
        let pcm = root.appendingPathComponent("s.pcm")
        try MeetingAudio.decode(URL(fileURLWithPath: path), to: [pcm])
        let start = Date()
        async let me = MeetingSpeech.transcribe(PCMFileChunks(url: pcm), locale: locale, who: .me)
        async let others = MeetingSpeech.transcribe(PCMFileChunks(url: pcm), locale: locale, who: .others)
        let (a, b) = try await (me, others)
        print("@ \(MeetingAudio.duration(of: pcm)) s de son en \(Date().timeIntervalSince(start)) s")
        XCTAssertFalse(a.isEmpty)
        XCTAssertGreaterThan(Self.shared(a, b), 0.9)
        let transcript = MeetingTranscript(audio: "a.m4a", startedAt: Date(), duration: 1, locale: locale, segments: MeetingSpeech.cut(a, who: .me))
        var ends: [AsyncStream<PCMChunk>.Continuation] = []
        // En direct : le même son, par tampons, dans deux pistes à la fois.
        let source = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let tracks = try (0..<2).map { try PCMTrack(url: root.appendingPathComponent("live\($0).pcm")) }
        let streams = tracks.map { track -> AsyncStream<PCMChunk> in
            let (stream, continuation) = AsyncStream.makeStream(of: PCMChunk.self)
            track.onAudio = { continuation.yield(PCMChunk(buffer: $0, position: $1)) }
            ends.append(continuation)
            return stream
        }
        async let first = MeetingSpeech.transcribe(streams[0], locale: locale, who: .me)
        async let second = MeetingSpeech.transcribe(streams[1], locale: locale, who: .others)
        var elapsed = 0.0
        while source.framePosition < source.length {
            let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: 4_096)!
            try source.read(into: buffer, frameCount: 4_096)
            elapsed += Double(buffer.frameLength) / buffer.format.sampleRate
            tracks.forEach { $0.append(buffer, at: elapsed) }
            // Huit fois plus vite que la parole.
            try await Task.sleep(for: .seconds(Double(buffer.frameLength) / buffer.format.sampleRate / 8))
        }
        tracks.forEach { $0.close() }
        ends.forEach { $0.finish() }
        let live = try await (first, second)
        // Le moteur écrit « 6 » ou « six », « € » ou « euros » d'une analyse à
        // l'autre : les mots entendus sont comparés, pas la graphie.
        for spoken in [live.0, live.1] { XCTAssertGreaterThan(Self.shared(spoken, a), 0.9) }
        XCTAssertEqual(try XCTUnwrap(live.0.last).end, try XCTUnwrap(a.last).end, accuracy: 1)
        transcript.segments.forEach { print("@", String(format: "%.1f–%.1f", $0.start, $0.end), $0.text) }
    }
}
