import AVFoundation
import XCTest
@testable import AlphaNote

/// Une réunion après l'enregistrement : la terminer, la reprendre au
/// lancement, l'importer, la retranscrire, en rédiger le compte rendu. Base en
/// mémoire, dossiers temporaires, fausse reconnaissance vocale, faux moteurs :
/// ni micro, ni modèle, ni réseau.
@MainActor
final class MeetingControllerTests: XCTestCase {
    private var store: NoteStore!
    private var folder: URL!
    private var root: URL { folder.appendingPathComponent("meetings", isDirectory: true) }
    private let automatic = UserDefaults.standard.object(forKey: MeetingReportWriter.automaticKey)

    override func setUp() async throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("reunion-\(UUID().uuidString)", isDirectory: true)
        store = NoteStore()
        store.attachmentsRoot = folder.appendingPathComponent("attachments", isDirectory: true)
        store.loadNotes()
        UserDefaults.standard.set(true, forKey: MeetingReportWriter.automaticKey)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults.standard.set(automatic, forKey: MeetingReportWriter.automaticKey)
    }

    private nonisolated static func model(_ engine: WritingFeature.Engine, _ asked: Asked) -> MeetingModel {
        MeetingModel(engine: engine, name: { nil }, part: { text in
            asked.add(text)
            var report = MeetingReport()
            report.summary = "On a parlé du montage."
            report.decisions = ["Le montage est verrouillé vendredi."]
            return report
        }, condense: { $0 })
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var texts: [String] = []
        func add(_ text: String) { lock.withLock { texts.append(text) } }
        var all: [String] { lock.withLock { texts } }
    }

    private func controller(device: Asked = Asked(), server: Asked = Asked(), isDeviceAvailable: Bool = true,
                            speech: MeetingController.Speech? = nil,
                            voices: @escaping MeetingController.Voices = { _ in [] }) -> MeetingController {
        MeetingController(root: root, device: Self.model(.device, device), isDeviceAvailable: { isDeviceAvailable }, server: { nil },
                          speech: speech ?? { _, _, who, _, _ in
                              who == .me ? [.init(text: "Le montage est verrouillé vendredi.", start: 0, end: 1)]
                                         : [.init(text: "D'accord pour nous.", start: 1.2, end: 2)]
                          }, voices: voices)
    }

    private func write(_ url: URL, signal: Bool = true, seconds: Int = 2) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let samples = (0..<seconds * 16_000).map { signal ? Int16(sin(Double($0) * 0.2) * 9_000) : 0 }
        try samples.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: url)
    }

    private func leftover(for note: Note, system: Bool = true) throws -> MeetingSession {
        let session = MeetingSession(noteUUID: note.uuid, locale: "fr-BE")
        try session.save(in: root)
        try write(session.mic(in: root))
        if system { try write(session.system(in: root)) }
        return session
    }

    private func wait(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), what)
    }

    private func live(_ note: Note) throws -> Note { try XCTUnwrap(store.notes.first { $0.uuid == note.uuid }) }

    func testAnInterruptedMeetingIsFinishedAtLaunch() async throws {
        let note = try XCTUnwrap(store.addNote(content: "mes notes"))
        let session = try leftover(for: note)
        // Un import coupé en route, et un dossier de session abîmé qui contient peut-être du son.
        let halfImport = root.appendingPathComponent(UUID().uuidString.lowercased()), damaged = root.appendingPathComponent(UUID().uuidString.lowercased())
        try write(halfImport.appendingPathComponent("mic.pcm"))
        try write(damaged.appendingPathComponent("mic.pcm"))
        try Data("{".utf8).write(to: damaged.appendingPathComponent("session.json"))
        let asked = Asked()
        let controller = controller(device: asked)
        controller.recover(store: store)
        try await wait("compte rendu") { controller.reports[note.uuid] != nil }

        let written = try live(note)
        XCTAssertEqual(NoteAttachments.visibleText(written.content).trimmingCharacters(in: .whitespacesAndNewlines), "mes notes")
        XCTAssertEqual(NoteAttachments.audioNames(in: written.content).count, 1)
        let transcript = try XCTUnwrap(controller.transcripts(in: written, root: store.attachmentsRoot).first?.transcript)
        XCTAssertEqual(transcript.segments.map(\.who), [.me, .others])
        XCTAssertEqual(controller.meetingAudio(in: written, root: store.attachmentsRoot), Set(NoteAttachments.audioNames(in: written.content)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: session.directory(in: root).path), "dossier de travail resté")
        XCTAssertFalse(FileManager.default.fileExists(atPath: halfImport.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: damaged.path))
        XCTAssertNil(controller.phases[note.uuid])
        // Les notes guident, la transcription est lue ; rien n'est écrit sans choix.
        XCTAssertTrue(asked.all.joined().contains("Le montage est verrouillé vendredi."))
        XCTAssertFalse(written.content.contains(MeetingReport.title))
        let report = try XCTUnwrap(controller.presented)
        XCTAssertNil(controller.add(report, store: store))
        XCTAssertTrue(try live(note).content.contains(MeetingReport.title))
        XCTAssertNil(controller.reports[note.uuid])
        // Refaire le compte rendu ne relit pas l'ancien comme des notes.
        XCTAssertEqual(MeetingController.ownNotes(try live(note)).trimmingCharacters(in: .whitespacesAndNewlines), "mes notes")
        store.undoBarAction()
        XCTAssertFalse(try live(note).content.contains(MeetingReport.title))
    }

    func testOneTrackSaysNobodyAndSilenceIsNotKept() async throws {
        let alone = try XCTUnwrap(store.addNote(content: "seul"))
        let quiet = try XCTUnwrap(store.addNote(content: "muet"))
        _ = try leftover(for: alone, system: false)
        let mute = MeetingSession(noteUUID: quiet.uuid, locale: "fr-BE")
        try mute.save(in: root)
        try write(mute.mic(in: root), signal: false)
        let controller = controller(isDeviceAvailable: false)
        controller.recover(store: store)
        try await wait("fin") { MeetingSession.leftovers(in: self.root).isEmpty && controller.phases.isEmpty }
        XCTAssertEqual(controller.transcripts(in: try live(alone), root: store.attachmentsRoot).first?.transcript.segments.map(\.who), [nil])
        XCTAssertEqual(try live(quiet).content, "muet")
        XCTAssertTrue(controller.reports.isEmpty, "sans modèle sur l'appareil, rien d'automatique")
    }

    /// Deux personnes autour du même micro, puis un nom donné à l'une.
    func testVoicesAreToldApartAndNamed() async throws {
        let note = try XCTUnwrap(store.addNote(content: "à deux"))
        _ = try leftover(for: note, system: false)
        let controller = controller(isDeviceAvailable: false, speech: { _, _, _, _, _ in
            [.init(text: "On livre quand ?", start: 0, end: 2), .init(text: " Mardi matin.", start: 2.5, end: 4)]
        }, voices: { _ in [.init(start: 0, end: 2.2, voice: 8), .init(start: 2.4, end: 4, voice: 3)] })
        controller.recover(store: store)
        try await wait("fin") { MeetingSession.leftovers(in: self.root).isEmpty && controller.phases.isEmpty }
        let made = try XCTUnwrap(controller.transcripts(in: try live(note), root: store.attachmentsRoot).first)
        XCTAssertEqual(made.transcript.plainText, "[0:00] Voix 1 : On livre quand ?\n[0:02] Voix 2 : Mardi matin.")
        controller.rename(voice: 2, to: "Karim", transcript: made.name, in: try live(note), store: store)
        let named = controller.transcripts(in: try live(note), root: store.attachmentsRoot)
        XCTAssertEqual(named.map(\.transcript.plainText), ["[0:00] Voix 1 : On livre quand ?\n[0:02] Karim : Mardi matin."])
        XCTAssertNotEqual(named.first?.name, made.name)
        XCTAssertEqual(controller.meetingAudio(in: try live(note), root: store.attachmentsRoot), [made.transcript.audio])
    }

    /// Modèles introuvables (hors ligne la première fois) : le texte reste, et on le dit.
    func testMissingVoicesKeepTheText() async throws {
        let note = try XCTUnwrap(store.addNote(content: "hors ligne"))
        _ = try leftover(for: note)
        let controller = controller(isDeviceAvailable: false, voices: { _ in throw URLError(.notConnectedToInternet) })
        controller.recover(store: store)
        try await wait("fin") { MeetingSession.leftovers(in: self.root).isEmpty && controller.phases.isEmpty }
        XCTAssertEqual(controller.transcripts(in: try live(note), root: store.attachmentsRoot).first?.transcript.segments.map(\.who), [.me, .others])
        XCTAssertTrue(store.toast?.text.contains("voix n'ont pas été distinguées") == true, store.toast?.text ?? "pas de message")
    }

    func testANoteGoneMeanwhileGivesTheMeetingANewOne() async throws {
        let note = try XCTUnwrap(store.addNote(content: "partie"))
        _ = try leftover(for: note)
        store.deleteNote(note)
        let controller = controller(isDeviceAvailable: false)
        controller.recover(store: store)
        try await wait("nouvelle note") { self.store.notes.contains { !NoteAttachments.transcriptNames(in: $0.content).isEmpty } }
        let written = try XCTUnwrap(store.notes.first { !NoteAttachments.transcriptNames(in: $0.content).isEmpty })
        XCTAssertNotEqual(written.uuid, note.uuid)
        XCTAssertTrue(written.title.hasPrefix("Réunion du "), written.title)
    }

    func testANoteTurnedIntoAListGetsNoMeeting() async throws {
        let note = try XCTUnwrap(store.addNote(content: "list\npain"))
        _ = try leftover(for: note)
        let controller = controller(isDeviceAvailable: false)
        controller.recover(store: store)
        try await wait("nouvelle note") { self.store.notes.contains { !NoteAttachments.transcriptNames(in: $0.content).isEmpty } }
        let written = try XCTUnwrap(store.notes.first { !NoteAttachments.transcriptNames(in: $0.content).isEmpty })
        XCTAssertNotEqual(written.uuid, note.uuid)
        XCTAssertEqual(try live(note).content, "list\npain")
        XCTAssertTrue(controller.phases.isEmpty)
    }

    /// Le nom du moteur n'est pas un nombre entendu ; une heure affichée non plus.
    func testNumberWarningsIgnoreEngineNamesAndClocks() async throws {
        let model = MeetingModel(engine: .server, name: { "qwen-32b" }, part: { _ in
            var report = MeetingReport()
            report.decisions = ["Budget de 45 000 €.", "Livraison le 27."]
            return report
        }, condense: { $0 })
        guard case let .ok(result) = await MeetingReportWriter.write(notes: "", transcript: "[12:27] Moi : le budget est de 45 000 euros.", model: model) else {
            return XCTFail("pas de compte rendu")
        }
        XCTAssertEqual(result.warnings, ["À vérifier, jamais entendu tel quel : 27."])
    }

    /// Une réponse coupée (le modèle s'emballe) : la partie est relue en deux,
    /// au lieu d'un compte rendu perdu.
    func testACutAnswerIsReadAgainInHalves() async throws {
        let asked = Asked()
        let model = MeetingModel(engine: .device, partScalars: 1_500, name: { nil }, part: { text in
            asked.add(text)
            if text.unicodeScalars.count > 1_000 { throw MeetingModel.Failure.tooLong }
            var report = MeetingReport()
            report.decisions = ["Partie \(text.contains("DEBUT") ? "une" : "suivante")."]
            return report
        }, condense: { $0 })
        let transcript = (0..<30).map { "[0:\(10 + $0)] \($0 == 0 ? "DEBUT" : "suite") " + String(repeating: "mot ", count: 9) }.joined(separator: "\n")
        guard case let .ok(result) = await MeetingReportWriter.write(notes: "", transcript: transcript, model: model) else {
            return XCTFail("compte rendu perdu")
        }
        XCTAssertTrue(result.text.contains("Partie une.") && result.text.contains("Partie suivante."), result.text)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        XCTAssertGreaterThan(asked.all.count, 2)
    }

    func testFailedTranscriptionKeepsTheAudioAndCanBeRetried() async throws {
        let note = try XCTUnwrap(store.addNote(content: "x"))
        _ = try leftover(for: note)
        let failing = controller(speech: { _, _, _, _, _ in throw MeetingSpeech.Failure.unavailable })
        failing.recover(store: store)
        try await wait("audio") { !NoteAttachments.audioNames(in: (try? self.live(note))?.content ?? "").isEmpty }
        XCTAssertTrue(NoteAttachments.transcriptNames(in: try live(note).content).isEmpty)
        XCTAssertTrue(store.toast?.text.contains("macOS 26") == true, store.toast?.text ?? "pas de message")

        let audio = try XCTUnwrap(NoteAttachments.audioNames(in: try live(note).content).first)
        let working = controller()
        await working.transcribe(audio, in: try live(note), store: store, locale: "fr-BE")
        let first = try XCTUnwrap(NoteAttachments.transcriptNames(in: try live(note).content).first)
        XCTAssertEqual(working.transcripts(in: try live(note), root: store.attachmentsRoot).first?.transcript.segments.map(\.who), [.me, .others], "les deux pistes relues")
        // Dans une autre langue : la nouvelle remplace l'ancienne.
        await working.transcribe(audio, in: try live(note), store: store, locale: "nl-BE")
        let names = NoteAttachments.transcriptNames(in: try live(note).content)
        XCTAssertEqual(names.count, 1)
        XCTAssertNotEqual(names.first, first)
        let old = try XCTUnwrap(NoteAttachments.fileURL(noteUUID: note.uuid, name: first, root: store.attachmentsRoot))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
    }

    func testImport() async throws {
        let raw = folder.appendingPathComponent("s.pcm")
        try write(raw)
        let file = folder.appendingPathComponent("Repérages Gand.m4a")
        try MeetingAudio.encode(tracks: [raw], to: file)
        let note = try XCTUnwrap(store.addNote())
        let controller = controller(isDeviceAvailable: false)
        await controller.importAudio(file, into: note, store: store, locale: "nl-BE")
        let written = try live(note)
        XCTAssertEqual(written.title, "Repérages Gand")
        let audio = try XCTUnwrap(NoteAttachments.audioNames(in: written.content).first)
        let kept = try XCTUnwrap(NoteAttachments.fileURL(noteUUID: note.uuid, name: audio, root: store.attachmentsRoot))
        XCTAssertEqual(try Data(contentsOf: kept), try Data(contentsOf: file), "un m4a est gardé tel quel")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        let bad = folder.appendingPathComponent("faux.mp3")
        try Data("texte".utf8).write(to: bad)
        await controller.importAudio(bad, into: try live(note), store: store, locale: "fr-BE")
        XCTAssertEqual(NoteAttachments.audioNames(in: try live(note).content).count, 1)
        XCTAssertTrue(controller.phases.isEmpty)
        XCTAssertTrue(MeetingSession.leftovers(in: root).isEmpty)
    }

    func testWhereAMeetingMayGo() {
        XCTAssertNil(MeetingController.refusal(for: Note(content: "texte")))
        XCTAssertNotNil(MeetingController.refusal(for: Note(content: "vault\nsecret")))
        XCTAssertNotNil(MeetingController.refusal(for: Note(content: "math\n1+1")))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Brussels")!
        XCTAssertEqual(MeetingController.title(Date(timeIntervalSince1970: 1_798_290_300), calendar: calendar), "Réunion du 26 décembre 2026, 14:05")
    }

    func testBannerSaysWhatIsMissing() {
        XCTAssertEqual(MeetingBanner.issues(mic: .heard, system: .heard, seconds: 60), [])
        XCTAssertEqual(MeetingBanner.issues(mic: .silent, system: .silent, seconds: 5), [])
        XCTAssertEqual(MeetingBanner.issues(mic: .silent, system: .silent, seconds: 30).count, 2)
        XCTAssertEqual(MeetingBanner.issues(mic: .heard, system: .off, seconds: 30), [])
        XCTAssertEqual(MeetingBanner.issues(mic: .heard, system: .failed("non"), seconds: 0), ["non"])
    }
}
