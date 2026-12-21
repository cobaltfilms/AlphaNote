import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import AlphaNote

/// Pièces jointes copiées avec la note, images aplaties sur blanc, exports qui
/// n'écrasent rien, boîte de partage iOS. Dossiers temporaires et base en mémoire.
@MainActor
final class ImportExportTests: XCTestCase {
    private var root: URL!
    private var store: NoteStore!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("alphanote-ie-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        UserDefaults.standard.set(false, forKey: AISettingsKeys.enabled)
        store = NoteStore()
        store.attachmentsRoot = root.appendingPathComponent("attachments", isDirectory: true)
        store.loadNotes()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ text: String, name: String, noteUUID: String, in attachments: URL? = nil) throws {
        let base = attachments ?? root.appendingPathComponent("attachments", isDirectory: true)
        let url = try XCTUnwrap(NoteAttachments.fileURL(noteUUID: noteUUID, name: name, root: base))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(noteUUID: String, name: String, in attachments: URL? = nil) -> String? {
        let base = attachments ?? root.appendingPathComponent("attachments", isDirectory: true)
        return NoteAttachments.fileURL(noteUUID: noteUUID, name: name, root: base)
            .flatMap { try? Data(contentsOf: $0) }.flatMap { String(data: $0, encoding: .utf8) }
    }

    // MARK: - Dupliquer une note avec ses pièces jointes (import-export-3)

    /// La copie reçoit un nouvel UUID : ses fichiers (image, note vocale) sont
    /// copiés dans son dossier, sinon ses références mènent nulle part. Une
    /// référence dont le fichier manque ici est retirée de la copie.
    func testDuplicatedNoteGetsItsOwnAttachmentFiles() throws {
        let content = "Voyage\n![image](att:a.jpg)\n![audio](att:b.m4a)\n![image](att:absente.jpg)"
        let original = try XCTUnwrap(store.addNote(content: content))
        try write("image", name: "a.jpg", noteUUID: original.uuid)
        try write("voix", name: "b.m4a", noteUUID: original.uuid)

        store.duplicateNote(original)

        let copy = try XCTUnwrap(Note.fetchAll().first { $0.uuid != original.uuid })
        XCTAssertNotEqual(copy.uuid, original.uuid)
        XCTAssertEqual(read(noteUUID: copy.uuid, name: "a.jpg"), "image")
        XCTAssertEqual(read(noteUUID: copy.uuid, name: "b.m4a"), "voix")
        XCTAssertEqual(copy.content, "Voyage\n![image](att:a.jpg)\n![audio](att:b.m4a)")
        // L'original garde ses fichiers et son texte.
        XCTAssertEqual(read(noteUUID: original.uuid, name: "a.jpg"), "image")
        XCTAssertEqual(try XCTUnwrap(Note.fetchByUUID(original.uuid)).content, content)

        // Supprimer l'original ne prive pas la copie de ses fichiers.
        NoteAttachments.removeAll(noteUUID: original.uuid, root: root.appendingPathComponent("attachments", isDirectory: true))
        XCTAssertEqual(read(noteUUID: copy.uuid, name: "a.jpg"), "image")
    }

    func testCopyingAttachmentsReturnsTheContentTheCopyCanKeep() throws {
        let attachments = root.appendingPathComponent("elsewhere", isDirectory: true)
        let from = UUID().uuidString.lowercased(), to = UUID().uuidString.lowercased()
        try write("un", name: "1.jpg", noteUUID: from, in: attachments)
        let content = "Notes\n\(NoteAttachments.markdown("1.jpg"))\n\(NoteAttachments.markdown("1.jpg"))\n\(NoteAttachments.markdown("2.m4a"))\nfin"
        let kept = NoteAttachments.copyingAttachments(of: content, from: from, to: to, root: attachments)
        XCTAssertEqual(read(noteUUID: to, name: "1.jpg", in: attachments), "un")
        XCTAssertNil(read(noteUUID: to, name: "2.m4a", in: attachments))
        XCTAssertEqual(kept, "Notes\n\(NoteAttachments.markdown("1.jpg"))\n\(NoteAttachments.markdown("1.jpg"))\nfin")

        // Un UUID qui n'en est pas un ne sort jamais du dossier : rien n'est copié, rien n'est gardé.
        XCTAssertEqual(NoteAttachments.copyingAttachments(of: content, from: from, to: "../x", root: attachments),
                       "Notes\nfin")
        // Sans pièce jointe, le texte reste tel quel.
        XCTAssertEqual(NoteAttachments.copyingAttachments(of: "Texte\n\n", from: from, to: to, root: attachments), "Texte\n\n")
    }

    // MARK: - Images transparentes (import-export-15)

    private func transparentPNG(side: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.clear(CGRect(x: 0, y: 0, width: side, height: side))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    /// Les pixels transparents d'un PNG deviennent blancs, pas noirs, une fois l'image réencodée en JPEG.
    func testTransparentImageIsFlattenedOnWhite() throws {
        let jpeg = try XCTUnwrap(NoteAttachments.normalizedJPEG(from: try transparentPNG(side: 10)))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertGreaterThan(pixel[0], 240, "rouge")
        XCTAssertGreaterThan(pixel[1], 240, "vert")
        XCTAssertGreaterThan(pixel[2], 240, "bleu")
    }

    // MARK: - Export Markdown (import-export-11)

    #if os(macOS) // Réglages › Export : NoteExport n'est pas dans l'app iOS

    private func notes(_ titles: [String]) -> [Note] {
        titles.enumerated().map { index, title in
            var note = Note(content: "\(title)\ncorps \(index)")
            note.id = Int64(index + 1)
            return note
        }
    }

    /// Un export n'écrase jamais un fichier du dossier choisi : il écrit dans
    /// un dossier à part, daté, nouveau à chaque export.
    func testMarkdownExportNeverOverwritesExistingFiles() throws {
        let chosen = root.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        let mine = chosen.appendingPathComponent("Courses.md")
        try Data("mon fichier".utf8).write(to: mine)
        let day = Date(timeIntervalSince1970: 1_800_000_000)

        let first = NoteExport.exportMarkdown(notes(["Courses", "Courses", "Idées"]), into: chosen, date: day)
        XCTAssertEqual(first.written, 3)
        XCTAssertEqual(first.failed, 0)
        XCTAssertEqual(try String(contentsOf: mine, encoding: .utf8), "mon fichier")
        XCTAssertNotEqual(first.folder, chosen)
        XCTAssertEqual(first.folder.deletingLastPathComponent().standardizedFileURL, chosen.standardizedFileURL)
        let names = try FileManager.default.contentsOfDirectory(atPath: first.folder.path).sorted()
        XCTAssertEqual(names, ["Courses 2.md", "Courses.md", "Idées.md"])
        XCTAssertEqual(try String(contentsOf: first.folder.appendingPathComponent("Courses.md"), encoding: .utf8), "Courses\ncorps 0")

        // Même jour, même dossier choisi : un autre sous-dossier, le premier export reste intact.
        let second = NoteExport.exportMarkdown(notes(["Courses"]), into: chosen, date: day)
        XCTAssertNotEqual(second.folder, first.folder)
        XCTAssertEqual(second.written, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: first.folder.path).count, 3)
    }

    func testMarkdownFileNamesAreSafeAndUnique() {
        var used = Set<String>()
        let names = ["a/b:c", ".caché", "A", "a", String(repeating: "x", count: 90), ""].enumerated().map { index, title in
            NoteExport.markdownFileName(title: title, fallbackID: Int64(index), used: &used)
        }
        XCTAssertEqual(names[0], "a-b-c.md")
        XCTAssertFalse(names[1].hasPrefix("."), names[1])
        XCTAssertEqual(names[2], "A.md")
        XCTAssertEqual(names[3], "a 2.md")
        XCTAssertEqual(names[4].count, 60 + 3)
        XCTAssertEqual(names[5], "Note 5.md")
        XCTAssertEqual(Set(names.map { $0.lowercased() }).count, names.count)
    }

    func testJSONExportUsesTheSyncFormat() throws {
        var note = Note(content: "Idée\nproche")
        note.uuid = "11111111-2222-3333-4444-555555555555"
        let data = try NoteExport.jsonData(for: [note])
        let decoded = try CloudJSONCoder.makeDecoder().decode([CloudNoteDTO].self, from: data)
        XCTAssertEqual(decoded.map(\.uuid), [note.uuid])
        XCTAssertEqual(decoded.first?.content, "Idée\nproche")
    }

    #endif

    // MARK: - Boîte de partage iOS (import-export-A7)

    private func inbox(_ files: [String: Data]) throws -> URL {
        let folder = root.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, data) in files { try data.write(to: folder.appendingPathComponent(name)) }
        return folder
    }

    private func remaining(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    /// Un texte partagé n'est effacé de la boîte qu'une fois sa note créée.
    func testSharedTextIsDeletedOnlyOnceItsNoteExists() throws {
        let folder = try inbox([
            "1-ok.txt": Data("Lien utile".utf8),
            "2-refus.txt": Data("Pas écrit".utf8),
            "3-coffre.txt": Data("vault: X\nsecret".utf8),
            "4-vide.txt": Data("  \n".utf8),
            "5-autre.dat": Data("ignoré".utf8),
        ])
        var seen: [String] = []
        let result = SharedInboxImporter.importFiles(in: folder) { text in
            seen.append(text)
            if text.hasPrefix("Pas") { return .failed }
            if text.hasPrefix("vault") { return .waitsForVault }
            return .created
        }
        XCTAssertEqual(seen, ["Lien utile", "Pas écrit", "vault: X\nsecret"])
        XCTAssertEqual(result.created, 1)
        XCTAssertEqual(result.failed, 1)
        XCTAssertEqual(result.waiting, 1)
        XCTAssertEqual(remaining(folder), ["2-refus.txt", "3-coffre.txt", "5-autre.dat"])

        // Le passage suivant (la base répond, le coffre est ouvert) les reprend.
        let again = SharedInboxImporter.importFiles(in: folder) { _ in .created }
        XCTAssertEqual(again.created, 2)
        XCTAssertEqual(remaining(folder), ["5-autre.dat"])
    }

    /// Un partage illisible est gardé et compté ; le retour dans l'app le dit
    /// en un seul message, même quand d'autres partages ont donné une note.
    func testSharedInboxReportsWhatStaysWaitingInOneMessage() throws {
        let folder = try inbox(["1-ok.txt": Data("Lien utile".utf8), "3-refus.txt": Data("Pas écrit".utf8)])
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("2-illisible.txt"), withIntermediateDirectories: false)
        let result = SharedInboxImporter.importFiles(in: folder) { $0.hasPrefix("Pas") ? .failed : .created }
        XCTAssertEqual(result.created, 1)
        XCTAssertEqual(result.failed, 1)
        XCTAssertEqual(result.unreadable, 1)
        XCTAssertEqual(remaining(folder), ["2-illisible.txt", "3-refus.txt"])

        let mixed = try XCTUnwrap(result.message)
        XCTAssertEqual(mixed.text, "Note créée depuis un partage ; 2 autres n'ont pas pu l'être, ils restent en attente.")
        XCTAssertEqual(mixed.symbol, "exclamationmark.triangle.fill")
        XCTAssertEqual(SharedInboxImporter.Result(created: 2, failed: 1).message?.text,
                       "2 notes créées depuis des partages ; un autre n'a pas pu l'être, il reste en attente.")
        XCTAssertEqual(SharedInboxImporter.Result(unreadable: 1).message?.text,
                       "La note partagée n'a pas pu être créée. Elle reste en attente.")
        XCTAssertEqual(SharedInboxImporter.Result(created: 1).message?.text, "Note créée depuis un partage")
        XCTAssertEqual(SharedInboxImporter.Result(waiting: 2).message?.text, "Ouvre le coffre pour importer les 2 notes sécurisées partagées.")
        XCTAssertNil(SharedInboxImporter.Result().message)
    }

    /// Un fichier qui n'est pas de l'UTF-8 valide est importé (caractères de remplacement), pas perdu.
    func testSharedTextThatIsNotValidUTF8IsStillImported() throws {
        var bytes = Data("Reçu ".utf8)
        bytes.append(0xFF)
        let folder = try inbox(["1.txt": bytes])
        var seen: [String] = []
        let result = SharedInboxImporter.importFiles(in: folder) { seen.append($0); return .created }
        XCTAssertEqual(result.created, 1)
        XCTAssertTrue(seen.first?.hasPrefix("Reçu ") == true)
        XCTAssertEqual(remaining(folder), [])
    }
}
