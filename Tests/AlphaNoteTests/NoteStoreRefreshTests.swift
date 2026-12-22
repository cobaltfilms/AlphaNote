import XCTest
@testable import AlphaNote

/// Ce que montrent la liste et la note ouverte après une écriture faite
/// ailleurs (synchro Nextcloud ou Wi-Fi, import), le Mac et l'iPhone : la note
/// ouverte reste la même, la frappe n'est jamais perdue, une copie restée en
/// retard ne réécrit pas ce que la synchro a apporté, et recharger ne touche
/// jamais au texte des notes. Base en mémoire.
@MainActor
final class NoteStoreRefreshTests: XCTestCase {
    private var store: NoteStore!
    private let phone = "android-test-phone"

    override func setUp() async throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        UserDefaults.standard.set(false, forKey: AISettingsKeys.enabled)
        store = NoteStore()
        store.loadNotes()
    }

    /// Ce que fait une synchro (`LANDatabaseNoteStore.merge`, `SyncEngine`) :
    /// la version d'un autre appareil fusionnée dans la base, sans passer par le NoteStore.
    @discardableResult
    private func receive(_ note: Note) throws -> Note {
        XCTAssertTrue(try XCTUnwrap(Note.mergeFromSync(CloudNoteDTO(note: note), lastSyncedAt: nil)).written)
        return try XCTUnwrap(Note.fetchByUUID(note.uuid))
    }

    /// La version enregistrée de `note`, modifiée sur le téléphone une minute plus tard.
    @discardableResult
    private func changedOnThePhone(_ note: Note, _ change: (inout Note) -> Void) throws -> Note {
        var remote = try XCTUnwrap(Note.fetchByID(try XCTUnwrap(note.id)))
        change(&remote)
        remote.updatedAt = Date().addingTimeInterval(60)
        remote.lastModifiedByDeviceId = phone
        return try receive(remote)
    }

    private func type(_ text: String, into note: Note) throws {
        var edited = try XCTUnwrap(store.notes.first { $0.id == note.id })
        edited.content = text
        store.edit(edited)
    }

    private func stored(_ note: Note) throws -> Note {
        try XCTUnwrap(Note.fetchByID(try XCTUnwrap(note.id)))
    }

    // MARK: La note ouverte

    /// Une note créée sur le téléphone arrive en tête de liste : la fenêtre
    /// reste sur la note ouverte (avant : même position, donc une autre note).
    func testANoteArrivingBySyncKeepsTheOpenNote() throws {
        let first = try XCTUnwrap(store.addNote(content: "première"))
        _ = try XCTUnwrap(store.addNote(content: "deuxième"))
        store.selectNote(id: try XCTUnwrap(first.id))

        let later = Date().addingTimeInterval(60)
        try receive(Note(content: "du téléphone", lastModifiedByDeviceId: phone, createdAt: later, updatedAt: later))
        store.loadNotes()

        XCTAssertEqual(store.notes.first?.content, "du téléphone")
        XCTAssertEqual(store.currentNote?.id, first.id)
        XCTAssertEqual(store.currentNote?.content, "première")
        XCTAssertEqual(store.openNoteRemovedElsewhere, 0)
        XCTAssertNil(store.toast)
    }

    /// Supprimer ici la note ouverte n'est pas « sur un autre appareil ».
    func testDeletingHereSaysNothing() throws {
        _ = try XCTUnwrap(store.addNote(content: "a"))
        let b = try XCTUnwrap(store.addNote(content: "b"))
        store.deleteNote(try XCTUnwrap(store.notes.first { $0.id == b.id }))
        store.loadNotes()
        XCTAssertEqual(store.openNoteRemovedElsewhere, 0)
        XCTAssertNil(store.toast)
    }

    /// La note ouverte supprimée sur le téléphone : la note qui la suivait est
    /// ouverte, et le Mac le dit.
    func testOpenNoteDeletedElsewhereOpensTheNextOneAndSaysSo() throws {
        let a = try XCTUnwrap(store.addNote(content: "a"))
        let b = try XCTUnwrap(store.addNote(content: "b"))
        _ = try XCTUnwrap(store.addNote(content: "c"))
        store.selectNote(id: try XCTUnwrap(b.id))
        XCTAssertEqual(store.notes.map(\.content).prefix(3), ["c", "b", "a"])

        try changedOnThePhone(b) { $0.isDeleted = true; $0.deletedAt = Date() }
        let later = Date().addingTimeInterval(60)
        try receive(Note(content: "nouvelle", lastModifiedByDeviceId: phone, createdAt: later, updatedAt: later))
        store.loadNotes()

        XCTAssertEqual(store.currentNote?.id, a.id)
        XCTAssertEqual(store.openNoteRemovedElsewhere, 1, "l'éditeur iOS se ferme")
        XCTAssertEqual(store.toast?.text, "La note « b » a été supprimée sur un autre appareil.")
    }

    func testOpenNoteArchivedElsewhereSaysSo() throws {
        let a = try XCTUnwrap(store.addNote(content: "a"))
        let b = try XCTUnwrap(store.addNote(content: "b"))
        store.selectNote(id: try XCTUnwrap(b.id))

        try changedOnThePhone(b) { $0.archived = true }
        store.loadNotes()

        XCTAssertEqual(store.currentNote?.id, a.id)
        XCTAssertEqual(store.archivedNotes.map(\.id), [b.id])
        XCTAssertEqual(store.openNoteRemovedElsewhere, 1)
        XCTAssertEqual(store.toast?.text, "La note « b » a été archivée sur un autre appareil.")
    }

    // MARK: La frappe

    /// ⌥⌘N moins de 400 ms après la frappe : la note quittée garde tout ce
    /// qui a été tapé (avant : la copie relue en base, sans les derniers mots).
    func testReloadKeepsWhatWasJustTyped() throws {
        let note = try XCTUnwrap(store.addNote())
        try type("Appeler Marc demain 9h", into: note)
        store.addNote()

        XCTAssertEqual(store.notes.first { $0.id == note.id }?.content, "Appeler Marc demain 9h")
        XCTAssertEqual(try stored(note).content, "Appeler Marc demain 9h")
    }

    /// Le téléphone a renommé et épinglé la note ; la frappe sur le Mac, faite
    /// sur une copie pas encore rechargée, n'écrit que le texte.
    func testTypingOnAStaleCopyKeepsWhatTheSyncChanged() throws {
        let note = try XCTUnwrap(store.addNote(content: "courses"))
        try changedOnThePhone(note) { $0.title = "Courses du samedi"; $0.isPinned = true }

        try type("courses\npain", into: note)
        store.flushPendingSaves()

        let saved = try stored(note)
        XCTAssertEqual(saved.content, "courses\npain")
        XCTAssertEqual(saved.title, "Courses du samedi")
        XCTAssertTrue(saved.isPinned)
        XCTAssertEqual(saved.lastModifiedByDeviceId, DeviceIdentity.currentDeviceID)
    }

    /// Supprimée sur le téléphone pendant qu'on tape sur le Mac : la frappe,
    /// plus récente, est gardée (la note revit), la note reste ouverte.
    func testTypingInANoteDeletedElsewhereKeepsTheText() throws {
        let note = try XCTUnwrap(store.addNote(content: "idée"))
        try changedOnThePhone(note) { $0.isDeleted = true; $0.deletedAt = Date() }

        try type("idée\nà garder", into: note)
        store.loadNotes()

        let saved = try stored(note)
        XCTAssertFalse(saved.isDeleted)
        XCTAssertNil(saved.deletedAt)
        XCTAssertEqual(saved.content, "idée\nà garder")
        XCTAssertEqual(store.currentNote?.id, note.id)
    }

    // MARK: Le texte des notes

    /// Recharger (lancement, synchro) ne réécrit pas une liste reçue : ni son
    /// texte, ni sa date, ni l'appareil qui l'a modifiée en dernier.
    func testLoadingNeverRewritesAListNote() throws {
        let text = "list: Courses\nFarine 1,5 kg\nRome, Italie\n\n  - sous-élément\nrappel 2026-12-21 09:00 : notification, sonnerie"
        let stamp = Date(timeIntervalSince1970: 1_800_000_000)
        let received = try receive(Note(content: text, lastModifiedByDeviceId: phone, createdAt: stamp, updatedAt: stamp))

        store.loadNotes()

        let after = try XCTUnwrap(Note.fetchByUUID(received.uuid))
        XCTAssertEqual(after.content, text)
        XCTAssertEqual(after.updatedAt, received.updatedAt)
        XCTAssertEqual(after.lastModifiedByDeviceId, phone)
    }

    /// ⇧⌘L sur une note : ses énumérations deviennent des lignes. Sur une note
    /// déjà en liste : rien ne change.
    func testListModeSplitsCommasOnlyWhenConverting() throws {
        let note = try XCTUnwrap(store.addNote(content: "pain, lait"))
        store.setMode(.list, for: note)
        XCTAssertEqual(try stored(note).content, "list\npain\nlait")

        let list = try XCTUnwrap(store.addNote(content: "list\nRome, Italie\nFarine 1,5 kg"))
        store.setMode(.list, for: try XCTUnwrap(store.notes.first { $0.id == list.id }))
        XCTAssertEqual(try stored(list).content, "list\nRome, Italie\nFarine 1,5 kg")
    }

    // MARK: Notes vocales et notes vides

    private func memo(for note: Note, _ transcript: String = "Appeler le client") -> VoiceNoteResult {
        VoiceNoteResult(noteUUID: note.uuid, audioName: "memo.m4a", transcript: transcript, duration: 12)
    }

    /// Une note vocale dans une note encore vide : la fenêtre se cache (ou
    /// l'éditeur se ferme) pendant l'enregistrement, le nettoyage des notes
    /// vides passe. La note reste, et l'enregistrement la rejoint (voice-1).
    func testCleanupKeepsTheNoteOfAVoiceNoteInProgress() throws {
        _ = try XCTUnwrap(store.addNote(content: "autre note"))
        let target = try XCTUnwrap(store.addNote())
        let session = store.beginVoiceNote(noteUUID: target.uuid)

        store.deleteEmptyNotes()
        XCTAssertFalse(try stored(target).isDeleted)

        XCTAssertEqual(store.addVoiceNote(memo(for: target)), .added)
        store.endVoiceNote(session)
        XCTAssertEqual(try stored(target).content, "Appeler le client\n![audio](att:memo.m4a)")
        store.deleteEmptyNotes()
        XCTAssertFalse(try stored(target).isDeleted)
    }

    /// ⌥⌘→ ou un balayage depuis la note qui enregistre : elle n'est pas
    /// supprimée comme une note vide quittée (voice-1).
    func testNavigationKeepsTheNoteOfAVoiceNoteInProgress() throws {
        _ = try XCTUnwrap(store.addNote(content: "autre note"))
        let target = try XCTUnwrap(store.addNote())
        let session = store.beginVoiceNote(noteUUID: target.uuid)

        store.navigateNext()
        XCTAssertFalse(try stored(target).isDeleted)
        XCTAssertNotEqual(store.currentNote?.id, target.id)

        store.endVoiceNote(session)
        store.selectNote(id: try XCTUnwrap(target.id))
        store.navigateNext()
        XCTAssertTrue(try stored(target).isDeleted, "sans enregistrement, une note vide quittée part")
    }

    /// Une note vide mais titrée ou épinglée n'est pas vide : ni le nettoyage
    /// ni la navigation ne la suppriment (mac-list-ui-13, notes-core-10).
    func testTitledOrPinnedNotesAreNotEmpty() throws {
        _ = try XCTUnwrap(store.addNote(content: "autre note"))
        let titled = try XCTUnwrap(store.addNote())
        store.renameNote(try XCTUnwrap(store.notes.first { $0.id == titled.id }), to: "Idées projet")
        let pinned = try XCTUnwrap(store.addNote())
        store.togglePin(try XCTUnwrap(store.notes.first { $0.id == pinned.id }))
        let blank = try XCTUnwrap(store.addNote(content: " \n\t"))

        store.deleteEmptyNotes()
        XCTAssertFalse(try stored(titled).isDeleted)
        XCTAssertFalse(try stored(pinned).isDeleted)
        XCTAssertTrue(try stored(blank).isDeleted)

        store.selectNote(id: try XCTUnwrap(titled.id))
        store.navigateNext()
        XCTAssertFalse(try stored(titled).isDeleted)
        XCTAssertFalse(store.isDisposable(try XCTUnwrap(store.notes.first { $0.id == pinned.id })), "suppression confirmée")
    }

    /// Vide en mémoire, mais titrée ou épinglée en base depuis (synchro pas
    /// encore rechargée) : le nettoyage relit la base et la garde.
    func testCleanupRereadsTitleAndPinInTheDatabase() throws {
        _ = try XCTUnwrap(store.addNote(content: "autre note"))
        let renamed = try XCTUnwrap(store.addNote())
        let pinned = try XCTUnwrap(store.addNote())
        var row = try stored(renamed)
        row.title = "Réunion lundi"
        row.updatedAt = row.updatedAt.addingTimeInterval(60)
        try receive(row)
        row = try stored(pinned)
        row.isPinned = true
        row.updatedAt = row.updatedAt.addingTimeInterval(60)
        try receive(row)
        XCTAssertEqual(store.notes.first { $0.id == renamed.id }?.title, "")

        store.deleteEmptyNotes()
        XCTAssertFalse(try stored(renamed).isDeleted)
        XCTAssertFalse(try stored(pinned).isDeleted)
    }

    /// Supprimer à la main la note qui enregistre arrête l'enregistrement
    /// (bannière et micro), seule ou avec d'autres (mac-list-ui-A2).
    func testDeletingTheRecordedNoteStopsTheRecording() throws {
        let target = try XCTUnwrap(store.addNote())
        var stopped = 0
        _ = store.beginVoiceNote(noteUUID: target.uuid) { stopped += 1 }
        XCTAssertFalse(store.isDisposable(try XCTUnwrap(store.notes.first { $0.id == target.id })), "pas sans confirmation")

        store.deleteNote(try XCTUnwrap(store.notes.first { $0.id == target.id }))
        XCTAssertEqual(stopped, 1)
        XCTAssertFalse(store.isRecordingVoiceNote(in: target.uuid))

        let other = try XCTUnwrap(store.addNote())
        _ = store.beginVoiceNote(noteUUID: other.uuid) { stopped += 1 }
        store.deleteNotes([try XCTUnwrap(store.notes.first { $0.id == other.id })])
        XCTAssertEqual(stopped, 2)
    }

    /// Ce qu'est devenu l'enregistrement est dit (voice-9) : supprimée ici,
    /// la note ne revit pas ; supprimée sur un autre appareil, elle revit avec
    /// l'enregistrement, comme après une frappe ; au coffre, l'audio n'est pas gardé.
    func testVoiceNoteOutcomeSaysWhatWasKept() throws {
        _ = try XCTUnwrap(store.addNote(content: "autre note"))
        let deletedHere = try XCTUnwrap(store.addNote(content: "réunion"))
        store.deleteNote(try XCTUnwrap(store.notes.first { $0.id == deletedHere.id }))
        XCTAssertEqual(store.addVoiceNote(memo(for: deletedHere)), .noteDeleted)
        XCTAssertTrue(try stored(deletedHere).isDeleted)

        // Les pièces jointes dans un dossier temporaire, jamais dans le vrai.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("alphanote-voice-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        store.attachmentsRoot = root

        let deletedElsewhere = try XCTUnwrap(store.addNote(content: "réunion"))
        try changedOnThePhone(deletedElsewhere) { $0.isDeleted = true; $0.deletedAt = Date() }
        store.loadNotes()
        let audio = try XCTUnwrap(NoteAttachments.fileURL(noteUUID: deletedElsewhere.uuid, name: "memo.m4a", root: root))
        try FileManager.default.createDirectory(at: audio.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: audio)
        XCTAssertEqual(store.addVoiceNote(memo(for: deletedElsewhere)), .revived)
        let revived = try stored(deletedElsewhere)
        XCTAssertFalse(revived.isDeleted)
        XCTAssertEqual(revived.content, "réunion\n\nAppeler le client\n![audio](att:memo.m4a)")
        XCTAssertTrue(store.notes.contains { $0.id == deletedElsewhere.id })

        // La suppression reçue a emporté le dossier de la note, et l'audio avec :
        // la transcription revit, sans référence à un fichier absent, et c'est dit.
        let lost = try XCTUnwrap(store.addNote(content: "point"))
        try changedOnThePhone(lost) { $0.isDeleted = true; $0.deletedAt = Date() }
        store.loadNotes()
        XCTAssertEqual(store.addVoiceNote(memo(for: lost)), .revivedAudioLost)
        XCTAssertEqual(try stored(lost).content, "point\n\nAppeler le client")
        XCTAssertFalse(try stored(lost).isDeleted)
        let silent = try XCTUnwrap(store.addNote(content: "rien"))
        try changedOnThePhone(silent) { $0.isDeleted = true; $0.deletedAt = Date() }
        store.loadNotes()
        XCTAssertEqual(store.addVoiceNote(memo(for: silent, "")), .noteDeleted, "rien à garder : elle ne revit pas")
        XCTAssertTrue(try stored(silent).isDeleted)

        let secure = try XCTUnwrap(store.addNote(content: "autre"))
        try changedOnThePhone(secure) { $0.content = "vault\nsecret"; $0.keyword = "vault" }
        store.loadNotes()
        XCTAssertEqual(store.addVoiceNote(memo(for: secure)), .vault)
        XCTAssertFalse(try stored(secure).content.contains("memo.m4a"))
    }

    /// Au-delà de la dernière note, une note est créée ; revenir en arrière
    /// depuis elle, encore vide, ramène à la note quittée (mac-list-ui-9).
    func testGoingBackFromTheNoteCreatedPastTheLastReturnsToTheNoteLeft() throws {
        let oldest = try XCTUnwrap(store.addNote(content: "la plus ancienne"))
        _ = try XCTUnwrap(store.addNote(content: "milieu"))
        _ = try XCTUnwrap(store.addNote(content: "la plus récente"))
        if let blank = store.notes.first(where: { $0.content.isEmpty }) { store.deleteNote(blank) }
        XCTAssertEqual(store.notes.last?.id, oldest.id)

        store.selectNote(id: try XCTUnwrap(oldest.id))
        store.navigateNext()
        let created = try XCTUnwrap(store.currentNote)
        XCTAssertEqual(created.content, "")
        store.navigatePrevious()
        XCTAssertEqual(store.currentNote?.id, oldest.id)
        XCTAssertTrue(try stored(created).isDeleted)
    }

    /// Le champ de titre d'une note qu'on quitte (⌥⌘→, clic dans la liste) écrit
    /// son titre avec la copie de la note qu'il affichait : le titre est écrit,
    /// jamais le texte de cette copie par-dessus la frappe plus récente (editor-12).
    func testRenamingFromAStaleCopyKeepsTheNewerText() throws {
        let note = try XCTUnwrap(store.addNote(content: "Courses"))
        let stale = try XCTUnwrap(store.notes.first { $0.id == note.id })
        try type("Courses\npain\nlait", into: note)
        store.renameNote(stale, to: "  Budget ")

        XCTAssertEqual(try stored(note).title, "Budget")
        XCTAssertEqual(try stored(note).content, "Courses\npain\nlait")
        XCTAssertEqual(store.notes.first { $0.id == note.id }?.content, "Courses\npain\nlait")

        // Supprimée entre-temps (son champ de titre disparaît avec elle) : rien n'est récrit.
        store.deleteNote(try XCTUnwrap(store.notes.first { $0.id == note.id }))
        store.renameNote(stale, to: "Autre")
        XCTAssertTrue(try stored(note).isDeleted)
        XCTAssertEqual(try stored(note).title, "Budget")
    }
}
