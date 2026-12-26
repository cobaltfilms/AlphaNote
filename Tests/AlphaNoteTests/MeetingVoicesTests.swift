import XCTest
@testable import AlphaNote

final class MeetingVoicesTests: XCTestCase {
    private func piece(_ text: String, _ start: Double, _ end: Double) -> MeetingSpeech.Piece { .init(text: text, start: start, end: end) }

    func testVoicesAreNumberedInSpeakingOrderAndNoiseIsDropped() {
        let turns: [MeetingVoices.Turn] = [.init(start: 5, end: 9, voice: 1), .init(start: 0, end: 4, voice: 7), .init(start: 4.2, end: 4.6, voice: 3)]
        XCTAssertEqual(MeetingVoices.numbered(turns).map(\.voice), [1, 2])
    }

    func testOneVoiceIsNotNumbered() {
        let segments = MeetingVoices.segments([piece("Bonjour.", 0, 1)], who: .me, turns: [.init(start: 0, end: 1, voice: 1)])
        XCTAssertEqual(segments.map(\.voice), [nil])
    }

    /// Les bords d'une prise de parole sont flous : la phrase reste entière.
    func testASentenceMostlyOfOneVoiceStaysWhole() {
        let turns: [MeetingVoices.Turn] = [.init(start: 0, end: 1, voice: 1), .init(start: 1, end: 6, voice: 2)]
        let segments = MeetingVoices.segments([piece("On ", 0.6, 1), piece("livre ", 1, 3), piece("mardi.", 3, 5)], who: nil, turns: turns)
        XCTAssertEqual(segments.map(\.text), ["On livre mardi."])
        XCTAssertEqual(segments.map(\.voice), [2])
    }

    func testASentenceSharedByTwoVoicesIsCut() {
        let turns: [MeetingVoices.Turn] = [.init(start: 0, end: 2, voice: 1), .init(start: 2, end: 4, voice: 2)]
        let segments = MeetingVoices.segments([piece("tu viens ", 0, 2), piece("oui demain", 2, 4)], who: nil, turns: turns)
        XCTAssertEqual(segments.map(\.text), ["tu viens", "oui demain"])
        XCTAssertEqual(segments.map(\.voice), [1, 2])
    }

    func testAWordOutsideEveryTurnGoesToTheNearestVoice() {
        let turns: [MeetingVoices.Turn] = [.init(start: 0, end: 2, voice: 1), .init(start: 6, end: 8, voice: 2)]
        XCTAssertEqual(MeetingVoices.segments([piece("Voilà.", 5, 5.5)], who: nil, turns: turns).map(\.voice), [2])
    }

    private func said(_ text: String, _ start: Double, _ who: MeetingTranscript.Speaker, voice: Int?) -> MeetingTranscript.Segment {
        .init(start: start, end: start + 2, who: who, text: text, voice: voice)
    }

    /// Sans casque : la deuxième voix du micro n'est que l'écho des
    /// participants, même son « d'accord » que la règle d'écho garde.
    func testLoudspeakersAreNotAPersonInTheRoom() {
        let near = [said("Je propose de livrer mardi matin.", 0, .me, voice: 1), said("Nous préférons livrer plutôt jeudi soir.", 3, .me, voice: 2),
                    said("D'accord.", 6, .me, voice: 2)]
        let far = [said("Nous préférons livrer plutôt jeudi soir.", 3, .others, voice: nil), said("D'accord.", 6, .others, voice: nil)]
        let merged = MeetingVoices.merged(near: near, far: far)
        XCTAssertEqual(merged.map(\.who), [.me, .others, .others])
        XCTAssertEqual(merged.map(\.voice), [nil, nil, nil])
    }

    func testNumbersFollowFromOneTrackToTheOther() {
        let near = [said("Je propose de livrer mardi matin.", 0, .me, voice: 1), said("Moi je ne peux pas mardi.", 6, .me, voice: 2)]
        let far = [said("Ici tout le monde est prêt.", 3, .others, voice: 1), said("Il manque encore la musique.", 9, .others, voice: 2)]
        XCTAssertEqual(MeetingVoices.merged(near: near, far: far).map(\.voice), [1, 2, 3, 4])
        XCTAssertEqual(MeetingVoices.merged(near: near, far: []).map(\.who), [nil, nil])
    }

    func testNamesReplaceTheNumber() {
        let transcript = MeetingTranscript(audio: "a.m4a", startedAt: Date(timeIntervalSince1970: 0), duration: 9, locale: "fr-BE", segments: [
            .init(start: 0, end: 1, who: .me, text: "Bonjour.", voice: 1), .init(start: 1, end: 2, who: .me, text: "Salut.", voice: 2),
        ])
        XCTAssertEqual(transcript.plainText, "[0:00] Voix 1 : Bonjour.\n[0:01] Voix 2 : Salut.")
        let named = transcript.naming(voice: 2, " Karim :\n")
        XCTAssertEqual(named.plainText, "[0:00] Voix 1 : Bonjour.\n[0:01] Karim : Salut.")
        XCTAssertEqual(named.naming(voice: 2, "  "), transcript)
        XCTAssertEqual(try MeetingTranscript.decode(named.encoded()), named)
    }

    /// Vrai modèle, vrai son : ALPHANOTE_VOICES_SAMPLE=<fichier audio>,
    /// ALPHANOTE_VOICES_MODELS=<dossier des modèles> (jamais celui de l'app).
    func testRealVoices() async throws {
        guard let path = ProcessInfo.processInfo.environment["ALPHANOTE_VOICES_SAMPLE"],
              let models = ProcessInfo.processInfo.environment["ALPHANOTE_VOICES_MODELS"] else { throw XCTSkip("pas d'échantillon") }
        let pcm = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pcm")
        defer { try? FileManager.default.removeItem(at: pcm) }
        try MeetingAudio.decode(URL(fileURLWithPath: path), to: [pcm])
        async let spoken = MeetingSpeech.transcribe(PCMFileChunks(url: pcm), locale: "fr-FR", who: nil)
        let started = Date()
        let turns = MeetingVoices.numbered(try await MeetingVoices.turns(in: pcm, models: URL(fileURLWithPath: models)))
        let seconds = Date().timeIntervalSince(started)
        let segments = MeetingVoices.segments(try await spoken, who: nil, turns: turns)
        let transcript = MeetingTranscript(audio: "a", startedAt: Date(), duration: MeetingAudio.duration(of: pcm), locale: "fr-FR", segments: segments)
        print("@V \(MeetingAudio.duration(of: pcm)) s de son, voix en \(seconds) s\n\(transcript.plainText)")
        XCTAssertGreaterThan(Set(turns.map(\.voice)).count, 1)
    }
}
