#if os(macOS)
import XCTest
import AppKit
@testable import AlphaNote

/// Quitter pendant une note vocale (⌘Q, menu, mise à jour qui relance l'app) :
/// l'enregistrement est terminé et ajouté à sa note avant que l'app ne quitte,
/// et l'app quitte quand même si cela traîne (voice-3). Le micro n'est pas
/// utilisé : la fin de la note vocale est simulée.
@MainActor
final class VoiceNoteQuitTests: XCTestCase {
    override func tearDown() async throws {
        QuitDuringVoiceNote.finish = nil
    }

    private func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// L'app demande avant de quitter (sans cela, ⌘Q coupait l'enregistrement).
    func testAppAsksBeforeQuitting() {
        XCTAssertTrue(AppDelegate.instancesRespond(to: #selector(NSApplicationDelegate.applicationShouldTerminate(_:))))
    }

    /// La garde appartient à l'enregistrement qui l'a posée : la fin d'un
    /// enregistrement précédent, ou l'échec d'un départ, ne retire pas celle
    /// d'un autre (⌘Q quittait sans attendre la note vocale en cours).
    func testOnlyTheRecordingThatSetTheGateRemovesIt() {
        let first = UUID(), second = UUID()
        QuitDuringVoiceNote.arm(for: first) { }
        QuitDuringVoiceNote.disarm(UUID())
        XCTAssertNotNil(QuitDuringVoiceNote.finish, "un autre départ, raté, ne la retire pas")
        QuitDuringVoiceNote.arm(for: second) { }
        QuitDuringVoiceNote.disarm(first)
        XCTAssertNotNil(QuitDuringVoiceNote.finish, "la fin du précédent ne retire pas celle du suivant")
        QuitDuringVoiceNote.disarm(second)
        XCTAssertNil(QuitDuringVoiceNote.finish)
        QuitDuringVoiceNote.disarm(nil)
    }

    func testQuitsAtOnceWithoutAVoiceNote() {
        QuitDuringVoiceNote.finish = nil
        var replies = 0
        XCTAssertEqual(QuitDuringVoiceNote.terminateReply { _ in replies += 1 }, .terminateNow)
        XCTAssertEqual(replies, 0)
    }

    func testWaitsForTheVoiceNoteThenQuitsOnce() async throws {
        var added = false
        QuitDuringVoiceNote.finish = {
            try? await Task.sleep(nanoseconds: 50_000_000)
            added = true
        }
        var replies: [Bool] = []
        var addedWhenReplied: [Bool] = []
        XCTAssertEqual(QuitDuringVoiceNote.terminateReply(timeout: 0.5) { replies.append($0); addedWhenReplied.append(added) },
                       .terminateLater)
        XCTAssertEqual(replies, [], "l'app attend")

        try await waitUntil { !replies.isEmpty }
        // Au-delà du délai : toujours une seule réponse.
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(replies, [true])
        XCTAssertEqual(addedWhenReplied, [true], "note vocale ajoutée avant de quitter")
    }

    func testQuitsAnywayAfterTheTimeout() async throws {
        var finished = false
        QuitDuringVoiceNote.finish = {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            finished = true
        }
        var replies: [Bool] = []
        var finishedWhenReplied: [Bool] = []
        XCTAssertEqual(QuitDuringVoiceNote.terminateReply(timeout: 0.1) { replies.append($0); finishedWhenReplied.append(finished) },
                       .terminateLater)

        try await waitUntil { !replies.isEmpty }
        XCTAssertEqual(replies, [true], "jamais bloquée")
        XCTAssertEqual(finishedWhenReplied, [false], "sans attendre une fin qui traîne")
    }
}
#endif
