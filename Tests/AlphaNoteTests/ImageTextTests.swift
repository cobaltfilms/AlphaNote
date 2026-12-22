import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import AlphaNote

/// Texte reconnu dans une image (décision 10, lot F) : nettoyage, place dans
/// la note, annulation, et le chemin complet avec un faux moteur (ni Vision
/// ni modèle). Base en mémoire, pièces jointes dans un dossier temporaire.
@MainActor
final class ImageTextTests: XCTestCase {
    private var store: NoteStore!
    private var root: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("imagetext-\(UUID().uuidString)", isDirectory: true)
        suite = "ImageTextTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        store = NoteStore()
        store.attachmentsRoot = root
        store.imageTextDefaults = defaults
        store.loadNotes()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: - Cas partagés avec Android (docs/vectors/image-text.json)

    private func vectors() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/image-text.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func cases(_ key: String) throws -> [[String: Any]] {
        try XCTUnwrap(vectors()[key] as? [[String: Any]])
    }

    func testSharedBlocks() throws {
        let blocks = try cases("blocks")
        XCTAssertGreaterThan(blocks.count, 10)
        for item in blocks {
            let name = item["name"] as? String ?? "?"
            let recognized = try XCTUnwrap(item["recognized"] as? String, name)
            XCTAssertEqual(ImageText.block(from: recognized), item["expected"] as? String, name)
        }
    }

    func testSharedInsertions() throws {
        for item in try cases("insertions") {
            let name = item["name"] as? String ?? "?"
            let result = ImageText.inserting(try XCTUnwrap(item["block"] as? String), forImage: try XCTUnwrap(item["image"] as? String),
                                             into: try XCTUnwrap(item["content"] as? String))
            XCTAssertEqual(result, item["expected"] as? String, name)
        }
    }

    func testSharedRemovals() throws {
        for item in try cases("removals") {
            let name = item["name"] as? String ?? "?"
            let result = ImageText.removing(try XCTUnwrap(item["block"] as? String), from: try XCTUnwrap(item["content"] as? String))
            XCTAssertEqual(result, item["expected"] as? String, name)
        }
    }

    // MARK: - Bornes

    func testLineCountIsCapped() throws {
        let raw = (1...205).map { "ligne \($0)" }.joined(separator: "\n")
        let lines = try XCTUnwrap(ImageText.block(from: raw)).components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 1 + ImageText.maxLines + 1)
        XCTAssertEqual(lines[ImageText.maxLines], "> ligne 200")
        XCTAssertEqual(lines.last, "> …")
    }

    func testLongLineIsCutOnScalars() throws {
        let raw = String(repeating: "é", count: 1_500)
        let line = try XCTUnwrap(ImageText.block(from: raw)?.components(separatedBy: "\n").last)
        XCTAssertEqual(line.unicodeScalars.count, 2 + ImageText.maxLineScalars + 1)
        XCTAssertTrue(line.hasSuffix("é…"))
    }

    /// Aucune ligne d'un bloc n'est lue comme une ligne qui pilote la note,
    /// même dans une ancienne note minuteur (lecture de toute la note).
    func testRecognisedLinesNeverSteerTheNote() throws {
        let raw = "vault\nrappel 2026-12-24 18:00 : notification\nthème : Travail\n![image](att:x.jpg)\ncountdown 5:00\nRéunion 14:30\nchrono"
        let block = try XCTUnwrap(ImageText.block(from: raw))
        let content = try XCTUnwrap(ImageText.inserting(block, forImage: "p.jpg", into: "![image](att:p.jpg)"))
        var note = Note(content: content)
        note.detectKeyword()
        XCTAssertEqual(note.keyword, "")
        XCTAssertNil(NoteThemes.explicit(in: content))
        XCTAssertEqual(NoteAttachments.names(in: content), ["p.jpg"])
        XCTAssertTrue(Reminders.parse(content).isEmpty)
        // Ancienne note minuteur sans ligne de réglage : le bloc ne change rien.
        let legacy = try XCTUnwrap(ImageText.inserting(block, forImage: "p.jpg", into: "timer\n![image](att:p.jpg)"))
        let parameters = NoteStore.timerParameters(content: legacy)
        XCTAssertEqual(parameters.mode, .countdown)
        XCTAssertEqual(parameters.seconds, 600)
    }

    // MARK: - Transcriptions vocales (docs/vectors/voice-transcripts.json)

    private func voiceVectors() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/voice-transcripts.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    func testSharedVoiceTranscripts() throws {
        let vectors = try voiceVectors()
        let transcripts = try XCTUnwrap(vectors["transcripts"] as? [[String: Any]])
        XCTAssertGreaterThan(transcripts.count, 10)
        for item in transcripts {
            let name = item["name"] as? String ?? "?"
            XCTAssertEqual(ExternalText.transcript(try XCTUnwrap(item["transcript"] as? String, name)),
                           item["expected"] as? String, name)
        }
        for item in try XCTUnwrap(vectors["notes"] as? [[String: Any]]) {
            let name = item["name"] as? String ?? "?"
            let result = NoteAttachments.addingVoiceNote(to: try XCTUnwrap(item["content"] as? String),
                                                         audioName: try XCTUnwrap(item["audio"] as? String),
                                                         transcript: try XCTUnwrap(item["transcript"] as? String))
            XCTAssertEqual(result, item["expected"] as? String, name)
            XCTAssertTrue(Reminders.parse(result).isEmpty, name)
            XCTAssertEqual(Note(content: result).keyword, "", name)
        }
    }

    func testSettingIsOnByDefault() {
        XCTAssertTrue(ImageText.isEnabled(defaults))
        defaults.set(false, forKey: ImageText.settingKey)
        XCTAssertFalse(ImageText.isEnabled(defaults))
    }

    // MARK: - Dans la note, avec un faux moteur

    private struct FakeRecognizer: ImageTextRecognizing {
        let text: String?
        func recognize(_ imageData: Data) async -> String? { text }
    }

    private func png() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func content(_ uuid: String) -> String? {
        Note.fetchByUUID(uuid)?.content
    }

    @discardableResult
    private func addAndRecognize(_ text: String?, to note: Note) async throws -> String {
        store.imageTextRecognizer = FakeRecognizer(text: text)
        let report = await store.importImages([.data(try png())], toNoteUUID: note.uuid)
        return try XCTUnwrap(report.added.first)
    }

    /// Un moteur qui attend qu'on le libère : la note change pendant la reconnaissance.
    private final class GatedRecognizer: ImageTextRecognizing, @unchecked Sendable {
        let text: String
        private var started: CheckedContinuation<Void, Never>?
        private var release: CheckedContinuation<Void, Never>?
        private var didStart = false
        init(text: String) { self.text = text }

        func recognize(_ imageData: Data) async -> String? {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                Task { @MainActor in
                    self.release = continuation
                    self.didStart = true
                    self.started?.resume()
                    self.started = nil
                }
            }
            return text
        }

        @MainActor func waitUntilStarted() async {
            if didStart { return }
            await withCheckedContinuation { started = $0 }
        }

        @MainActor func finish() { release?.resume(); release = nil }
    }

    /// Pendant la reconnaissance, `change` modifie la note ; puis le moteur rend son texte.
    private func importWhile(_ note: Note, _ change: (String) throws -> Void) async throws -> (name: String, report: NoteStore.ImageImportReport) {
        let gate = GatedRecognizer(text: "Total 12")
        store.imageTextRecognizer = gate
        let data = try png()
        let uuid = note.uuid
        let task = Task { await store.importImages([.data(data)], toNoteUUID: uuid) }
        await gate.waitUntilStarted()
        let name = try XCTUnwrap(NoteAttachments.attachmentNames(in: content(uuid) ?? "").last)
        try change(name)
        gate.finish()
        return (name, await task.value)
    }

    private func editCurrent(_ uuid: String, _ transform: (String) -> String) throws {
        var note = try XCTUnwrap(store.notes.first { $0.uuid == uuid })
        note.content = transform(note.content)
        store.edit(note)
    }

    func testImageTextIsWrittenUnderTheNoteAndCanBeUndone() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Repérage"))
        let name = try await addAndRecognize("Facture 42\nTotal 120 €", to: note)
        XCTAssertEqual(content(note.uuid), "Repérage\n\nTexte de l'image :\n> Facture 42\n> Total 120 €\n![image](att:\(name))")
        let file = try XCTUnwrap(NoteAttachments.fileURL(noteUUID: note.uuid, name: name, root: root))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        let undo = try XCTUnwrap(store.toast?.actions.first)
        XCTAssertEqual(undo.label, "Retirer le texte")
        await store.perform(undo)
        XCTAssertEqual(content(note.uuid), "Repérage\n![image](att:\(name))")
    }

    func testImageWithoutTextWritesNothing() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Repérage"))
        let name = try await addAndRecognize("  · — ", to: note)
        XCTAssertEqual(content(note.uuid), "Repérage\n![image](att:\(name))")
        let none = try await addAndRecognize(nil, to: note)
        XCTAssertEqual(content(note.uuid), "Repérage\n![image](att:\(name))\n![image](att:\(none))")
    }

    /// Plusieurs images : les textes s'écrivent dans l'ordre des images ; au-delà de 10, le message le dit.
    func testSeveralImagesKeepTheirOrderAndTheCapIsSaid() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Repérage"))
        final class Counting: ImageTextRecognizing, @unchecked Sendable {
            var count = 0
            func recognize(_ imageData: Data) async -> String? {
                count += 1
                // La première est la plus lente : l'ordre ne doit pas en dépendre.
                if count == 1 { try? await Task.sleep(nanoseconds: 50_000_000) }
                return "Image \(count)"
            }
        }
        store.imageTextRecognizer = Counting()
        let image = try png()
        let report = await store.importImages(Array(repeating: .data(image), count: 12), toNoteUUID: note.uuid)
        XCTAssertEqual(report.added.count, NoteStore.maxImagesAtOnce)
        XCTAssertEqual(report.skipped, 2)
        let text = try XCTUnwrap(content(note.uuid))
        let order = (1...10).compactMap { text.range(of: "> Image \($0)\n")?.lowerBound }
        XCTAssertEqual(order.count, 10)
        XCTAssertEqual(order, order.sorted())
        XCTAssertTrue(try XCTUnwrap(NoteStore.imageImportMessage(report)).contains("2 laissées de côté"))
    }

    func testTooLargeFileIsRefusedWithAMessage() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Repérage"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let big = root.appendingPathComponent("lourde.png")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(NoteStore.maxImageBytes + 1))
        try handle.close()
        let report = await store.importImages([.file(big)], toNoteUUID: note.uuid)
        XCTAssertEqual(report.tooLarge, 1)
        XCTAssertTrue(report.added.isEmpty)
        XCTAssertEqual(content(note.uuid), "Repérage")
        XCTAssertTrue(try XCTUnwrap(store.toast?.text).contains("trop lourde"))
    }

    func testSettingOffRecognisesNothing() async throws {
        defaults.set(false, forKey: ImageText.settingKey)
        let note = try XCTUnwrap(store.addNote(content: "Repérage"))
        let name = try await addAndRecognize("Total 12", to: note)
        XCTAssertEqual(content(note.uuid), "Repérage\n![image](att:\(name))")
    }

    func testVaultAndTimerNotesGetNoImage() async throws {
        let vault = try XCTUnwrap(store.addNote(content: "vault\ncode 1234"))
        var report = await store.importImages([.data(try png())], toNoteUUID: vault.uuid)
        XCTAssertTrue(report.added.isEmpty)
        XCTAssertNotNil(report.refused)
        let timer = try XCTUnwrap(store.addNote(content: "timer\ncountdown 5:00"))
        report = await store.importImages([.data(try png())], toNoteUUID: timer.uuid)
        XCTAssertTrue(report.added.isEmpty)
        XCTAssertEqual(content(timer.uuid), "timer\ncountdown 5:00")
    }

    /// La note passe au coffre pendant la reconnaissance : le texte est jeté.
    func testNoteTurnedVaultDuringRecognitionGetsNoText() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Repérage"))
        _ = try await importWhile(note) { _ in
            try editCurrent(note.uuid) { "vault\n" + $0 }
        }
        let stored = try XCTUnwrap(store.notes.first { $0.uuid == note.uuid })
        XCTAssertTrue(stored.isVault)
        XCTAssertFalse((store.plaintext(of: stored) ?? stored.content).contains("Total 12"))
    }

    /// Une note devenue minuteur pendant la reconnaissance : rien n'est écrit, son réglage ne bouge pas.
    func testNoteTurnedTimerDuringRecognitionGetsNoText() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Repérage"))
        _ = try await importWhile(note) { _ in
            try editCurrent(note.uuid) { "timer\n" + $0 }
        }
        XCTAssertFalse(try XCTUnwrap(content(note.uuid)).contains("Total 12"))
    }

    /// L'image retirée pendant la reconnaissance : le texte est jeté.
    func testImageRemovedDuringRecognitionDropsTheText() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Repérage"))
        _ = try await importWhile(note) { name in
            try editCurrent(note.uuid) { NoteAttachments.removingReference(name, from: $0) }
        }
        XCTAssertEqual(content(note.uuid), "Repérage")
    }

    /// Texte tapé pendant la reconnaissance : gardé, le bloc vient après.
    func testTextTypedDuringRecognitionIsKept() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Repérage"))
        let (name, _) = try await importWhile(note) { _ in
            try editCurrent(note.uuid) { NoteAttachments.withImages("Repérage\nsuite", content: $0) }
        }
        XCTAssertEqual(content(note.uuid), "Repérage\nsuite\n\nTexte de l'image :\n> Total 12\n![image](att:\(name))")
    }

    /// Une autre note ouverte pendant l'import : l'image va à la note qui possède le fichier.
    func testImageGoesToItsOwnNoteWhenAnotherIsOpened() async throws {
        let first = try XCTUnwrap(store.addNote(content: "Première"))
        let (name, _) = try await importWhile(first) { _ in
            _ = store.addNote(content: "Seconde")
        }
        XCTAssertTrue(try XCTUnwrap(content(first.uuid)).hasSuffix("![image](att:\(name))"))
        XCTAssertTrue(NoteAttachments.fileURL(noteUUID: first.uuid, name: name, root: root).map {
            FileManager.default.fileExists(atPath: $0.path) } ?? false)
    }

    /// Le message d'une action de la barre garde ses boutons : « Retirer le texte » s'y ajoute.
    func testImageTextDoesNotReplaceALiveBarToast() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Repérage"))
        let barAction = UUID()
        store.showToast("Mode Liste — ajouté.", actions: [.undoBarAction(barAction)])
        let name = try await addAndRecognize("Total 12", to: note)
        XCTAssertFalse(name.isEmpty)
        let toast = try XCTUnwrap(store.toast)
        XCTAssertEqual(toast.actions.first, .undoBarAction(barAction))
        XCTAssertEqual(toast.actions.count, 2)
        XCTAssertTrue(toast.text.hasPrefix("Mode Liste — ajouté."))
    }

    #if os(macOS)
    /// Mac (nouveau, lot F) : une image seule ou un fichier image collés
    /// deviennent des pièces jointes ; du texte, même accompagné d'une image
    /// (page web), reste du texte ; un fichier qui n'est pas une image (PDF)
    /// déposé est refusé — ni son chemin écrit, ni rien d'importé.
    func testMacTransfers() throws {
        let board = NSPasteboard(name: NSPasteboard.Name("ImageTextTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let image = try png()
        board.clearContents()
        board.setData(image, forType: .png)
        XCTAssertEqual(NoteTextView.transfer(on: board), .images([.data(image)]))

        board.clearContents()
        board.setData(image, forType: .png)
        board.setString("légende", forType: .string)
        XCTAssertEqual(NoteTextView.transfer(on: board), .text)

        board.clearContents()
        board.setString("du texte", forType: .string)
        XCTAssertEqual(NoteTextView.transfer(on: board), .text)
        XCTAssertNil(NoteTextView.dragOperation(for: .text, acceptsImages: true))

        // Fichier image copié dans le Finder (avec son nom en texte).
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("photo.png")
        try image.write(to: file)
        board.clearContents()
        board.writeObjects([file as NSURL])
        board.setString("photo.png", forType: .string)
        XCTAssertEqual(NoteTextView.transfer(on: board), .images([.file(file)]))
        XCTAssertEqual(NoteTextView.dragOperation(for: .images([.file(file)]), acceptsImages: true), .copy)
        XCTAssertEqual(NoteTextView.dragOperation(for: .images([.file(file)]), acceptsImages: false), [])

        // Un PDF, une vidéo : refusés au glisser.
        let pdf = root.appendingPathComponent("devis.pdf")
        try Data("%PDF-1.4".utf8).write(to: pdf)
        let movie = root.appendingPathComponent("rush.mov")
        try Data().write(to: movie)
        board.clearContents()
        board.writeObjects([pdf as NSURL, movie as NSURL])
        XCTAssertEqual(NoteTextView.transfer(on: board), .otherFiles)
        XCTAssertEqual(NoteTextView.dragOperation(for: .otherFiles, acceptsImages: true), [])

        // Une image parmi d'autres fichiers : seule l'image est prise.
        board.clearContents()
        board.writeObjects([pdf as NSURL, file as NSURL])
        XCTAssertEqual(NoteTextView.transfer(on: board), .images([.file(file)]))
    }

    func testMacThumbnailsAreSmallAndCachedPerFileVersion() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("t.png")
        try png().write(to: file)
        let first = await ThumbnailCache.shared.thumbnail(for: file)
        XCTAssertNotNil(first)
        XCTAssertLessThanOrEqual(max(first?.width ?? 0, first?.height ?? 0), ThumbnailCache.maxPixelSize)
        let again = await ThumbnailCache.shared.thumbnail(for: file)
        XCTAssertTrue(first === again)
    }
    #endif

    func testUnreadableImageIsRefused() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Repérage"))
        let report = await store.importImages([.data(Data("pas une image".utf8))], toNoteUUID: note.uuid)
        XCTAssertEqual(report.unreadable, 1)
        XCTAssertEqual(content(note.uuid), "Repérage")
        XCTAssertEqual(store.toast?.text, "1 image illisible.")
    }
}
