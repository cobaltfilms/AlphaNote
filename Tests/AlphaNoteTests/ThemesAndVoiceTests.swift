import XCTest
import AVFoundation
@testable import AlphaNote

/// Thèmes (ligne « thème : … », classement local) et notes vocales (références
/// audio dans le texte). Mêmes cas que NoteThemesTest.kt côté Android.
final class ThemesAndVoiceTests: XCTestCase {

    // MARK: - Ligne de thème

    func testExplicitThemeIsReadFromItsLine() {
        XCTAssertEqual(NoteThemes.explicit(in: "Tarte\nthème : Recettes"), "Recettes")
        XCTAssertEqual(NoteThemes.explicit(in: "Theme: voyage\nBillets"), "voyage")
        XCTAssertEqual(NoteThemes.explicit(in: "x\nTHÈME :  Deux   mots "), "Deux mots")
        XCTAssertNil(NoteThemes.explicit(in: "Le thème du film est sombre"))
        XCTAssertNil(NoteThemes.explicit(in: "thème :   "))
    }

    func testLastThemeLineWins() {
        XCTAssertEqual(NoteThemes.explicit(in: "thème : A\ntexte\nthème : B"), "B")
    }

    func testSettingThemeReplacesAndRemoves() {
        XCTAssertEqual(NoteThemes.settingTheme("Travail", in: "Réunion"), "Réunion\nthème : Travail")
        XCTAssertEqual(NoteThemes.settingTheme("Perso", in: "Réunion\nthème : Travail"), "Réunion\nthème : Perso")
        XCTAssertEqual(NoteThemes.settingTheme(nil, in: "Réunion\nthème : Travail"), "Réunion")
        XCTAssertEqual(NoteThemes.settingTheme("  ", in: "Réunion\nthème : Travail"), "Réunion")
    }

    /// Écrire ou retirer le thème ne retire que le thème lu : les autres lignes
    /// qui ressemblent à un thème sont du texte (docs/vectors/theme-lines.json,
    /// mêmes cas sur Android).
    func testThemeWritingVectors() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/theme-lines.json")
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var failures: [String] = []
        for item in try XCTUnwrap(root["set"] as? [[String: Any]]) {
            let got = NoteThemes.settingTheme(item["theme"] as? String, in: item["content"] as? String ?? "")
            if got != item["expected"] as? String { failures.append("\(item["name"] ?? "") : obtenu \(got.debugDescription)") }
        }
        for item in try XCTUnwrap(root["voice"] as? [[String: Any]]) {
            let got = NoteAttachments.addingVoiceNote(to: item["content"] as? String ?? "", audioName: item["audio"] as? String ?? "",
                                                      transcript: item["transcript"] as? String ?? "")
            if got != item["expected"] as? String { failures.append("\(item["name"] ?? "") : obtenu \(got.debugDescription)") }
        }
        XCTAssertGreaterThanOrEqual((root["set"] as? [Any] ?? []).count + (root["voice"] as? [Any] ?? []).count, 8)
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    func testThemeLineStaysBeforeTrailingAttachments() {
        let content = "Repérage\n![image](att:a.jpg)\n![audio](att:b.m4a)"
        XCTAssertEqual(
            NoteThemes.settingTheme("Tournage", in: content),
            "Repérage\nthème : Tournage\n![image](att:a.jpg)\n![audio](att:b.m4a)"
        )
    }

    func testThemeKeyIgnoresCaseAndAccents() {
        XCTAssertEqual(NoteThemes.key("Écoles"), NoteThemes.key("ecoles"))
        XCTAssertNotEqual(NoteThemes.key("Travail"), NoteThemes.key("Voyage"))
    }

    func testSectionsAreAlphabeticalWithNoThemeLast() {
        let sections = NoteThemes.sections(
            noteUUIDs: ["1", "2", "3", "4", "5"],
            themes: ["1": "Voyage", "3": "Recettes", "4": "voyage", "5": "Écoles"]
        )
        XCTAssertEqual(sections.map(\.theme), ["Écoles", "Recettes", "Voyage", NoteThemes.none])
        XCTAssertEqual(sections[2].noteUUIDs, ["1", "4"])
        XCTAssertEqual(sections[3].noteUUIDs, ["2"])
    }

    func testPreviewHidesThemeLine() {
        let note = Note(content: "Tarte aux pommes\npommes, beurre\nthème : Recettes")
        XCTAssertEqual(NoteFormatting.preview(for: note), "pommes, beurre")
    }

    // MARK: - Classement

    func testTokensDropAccentsPluralsAndStopWords() {
        XCTAssertEqual(ThemeSorter.tokens("Les gâteaux et l'huile d'olive"), ["gateau", "huile", "olive"])
    }

    func testCatalogRecognisesCommonThemes() {
        XCTAssertEqual(ThemeSorter.catalogTheme(title: "", content: "Recette gâteau\nau chocolat"), "Cuisine")
        XCTAssertEqual(ThemeSorter.catalogTheme(title: "", content: "list\npain\nfromage\nyaourt"), "Cuisine")
        XCTAssertEqual(ThemeSorter.catalogTheme(title: "", content: "Vol Bruxelles Lisbonne\nhôtel réservé, passeport à renouveler"), "Vie perso")
        XCTAssertNil(ThemeSorter.catalogTheme(title: "", content: "Rappeler Jeanne demain matin"))
    }

    /// Lot E : le thème choisi est l'étagère (`shelf`), plus une ligne du texte.
    func testExplicitThemeIsKeptAndTeachesSimilarNotes() {
        let items = [
            ThemeSorter.Item(uuid: "a", title: "", content: "Repérage décor usine\ncomédiens à confirmer", keyword: "", shelf: "Tournage Lyon"),
            ThemeSorter.Item(uuid: "b", title: "", content: "Décor du hangar, repérage jeudi avec les comédiens", keyword: "", shelf: "Tournage Lyon"),
            ThemeSorter.Item(uuid: "c", title: "", content: "Repérage du second décor, comédiens prévenus", keyword: ""),
            ThemeSorter.Item(uuid: "d", title: "", content: "Rappeler Jeanne demain matin", keyword: ""),
        ]
        let themes = ThemeSorter.assign(items)
        XCTAssertEqual(themes["a"], "Tournage Lyon")
        XCTAssertEqual(themes["c"], "Tournage Lyon")
        XCTAssertNil(themes["d"])
    }

    /// Une ligne « thème : … » restée dans le texte (pas encore absorbée, ou
    /// « theme: dark » d'un fichier de réglages) n'est plus le thème : seule
    /// l'étagère compte.
    func testThemeLineInTextIsNotTheShelf() {
        let themes = ThemeSorter.assign([
            ThemeSorter.Item(uuid: "a", title: "", content: "Rappeler Jeanne\nthème : Tournage Lyon", keyword: ""),
            ThemeSorter.Item(uuid: "b", title: "", content: "code\ntheme: dark", keyword: "code", shelf: "Outils"),
        ])
        XCTAssertNil(themes["a"])
        XCTAssertEqual(themes["b"], "Outils")
    }

    func testOneCatalogWordIsNotEnough() {
        XCTAssertNil(ThemeSorter.catalogTheme(title: "", content: "IKEA"))
        XCTAssertNil(ThemeSorter.catalogTheme(title: "", content: "Appeler la banque"))
        XCTAssertEqual(ThemeSorter.catalogTheme(title: "", content: "Banque\nvirement du loyer"), "Argent & papiers")
    }

    func testTerminalDumpGoesToTech() {
        let log = "Jul 20 18:47:36 host kernel: [ 12.345] usb 1-1: new device\n$ sudo dmesg --follow\necho 1 > /sys/bus/pci/rescan"
        XCTAssertTrue(ThemeSorter.looksLikeCode(log))
        XCTAssertFalse(ThemeSorter.looksLikeCode("Cher Luc,\nmerci pour ta lettre (et pour le livre).\nÀ bientôt"))
        let themes = ThemeSorter.assign([ThemeSorter.Item(uuid: "a", title: "", content: "ls -la /var/log\ncd /etc/nginx", keyword: "")])
        XCTAssertEqual(themes["a"], "Informatique")
    }

    func testCodeNoteFallsBackToTechTheme() {
        let themes = ThemeSorter.assign([ThemeSorter.Item(uuid: "a", title: "", content: "code\nfoo(bar)", keyword: "code")])
        XCTAssertEqual(themes["a"], "Informatique")
    }

    func testAssignIsDeterministic() {
        let items = (0..<40).map { index in
            ThemeSorter.Item(uuid: "\(index)", title: "", content: index % 2 == 0 ? "Recette tarte \(index)\nfarine beurre" : "Facture banque \(index)\nvirement", keyword: "")
        }
        XCTAssertEqual(ThemeSorter.assign(items), ThemeSorter.assign(items))
        XCTAssertEqual(ThemeSorter.assign(items)["0"], "Cuisine")
        XCTAssertEqual(ThemeSorter.assign(items)["1"], "Argent & papiers")
    }

    // MARK: - Notes vocales

    func testAudioReferencesAreSeparatedFromImages() {
        let content = "Texte\n![image](att:a.jpg)\n![audio](att:b.m4a)"
        XCTAssertTrue(NoteAttachments.isAudio("b.m4a"))
        XCTAssertTrue(NoteAttachments.isAudio("B.WAV"))
        XCTAssertFalse(NoteAttachments.isAudio("a.jpg"))
        XCTAssertEqual(NoteAttachments.imageNames(in: content), ["a.jpg"])
        XCTAssertEqual(NoteAttachments.audioNames(in: content), ["b.m4a"])
        XCTAssertEqual(NoteAttachments.markdown("b.m4a"), "![audio](att:b.m4a)")
        XCTAssertEqual(NoteAttachments.markdown("a.jpg"), "![image](att:a.jpg)")
        XCTAssertTrue(NoteAttachments.isAudioLine("![audio](att:b.m4a)"))
        XCTAssertFalse(NoteAttachments.isAudioLine("![image](att:a.jpg)"))
    }

    func testEditorRoundTripKeepsAudioReferences() {
        let content = "Texte\n![image](att:a.jpg)\n![audio](att:b.m4a)"
        // macOS, iOS et Android : toutes les pièces jointes sont cachées, et gardées à l'écriture.
        XCTAssertEqual(NoteAttachments.visibleText(content), "Texte")
        XCTAssertEqual(NoteAttachments.withImages(NoteAttachments.visibleText(content), content: content), content)
        XCTAssertEqual(NoteAttachments.withImages("Texte modifié", content: content),
                       "Texte modifié\n![image](att:a.jpg)\n![audio](att:b.m4a)")
    }

    func testAddingVoiceNote() {
        XCTAssertEqual(NoteAttachments.addingVoiceNote(to: "", audioName: "a.m4a", transcript: " Bonjour "), "Bonjour\n![audio](att:a.m4a)")
        XCTAssertEqual(
            NoteAttachments.addingVoiceNote(to: "Idée\nthème : Travail\n![image](att:i.jpg)", audioName: "a.m4a", transcript: "Appeler le client"),
            "Idée\nthème : Travail\n\nAppeler le client\n![image](att:i.jpg)\n![audio](att:a.m4a)"
        )
        XCTAssertEqual(NoteAttachments.addingVoiceNote(to: "Idée", audioName: "a.m4a", transcript: ""), "Idée\n![audio](att:a.m4a)")
    }

    func testRemovingReferenceKeepsTranscript() {
        let content = "Idée\n\nAppeler le client\n![audio](att:a.m4a)\n![audio](att:b.m4a)"
        XCTAssertEqual(NoteAttachments.removingReference("a.m4a", from: content), "Idée\n\nAppeler le client\n![audio](att:b.m4a)")
    }

    func testClockFormat() {
        XCTAssertEqual(VoiceNotePlayer.clock(0), "0:00")
        XCTAssertEqual(VoiceNotePlayer.clock(75.4), "1:15")
    }

    /// Le toast de fin dit ce qui a été gardé et pourquoi le texte manque
    /// (voice-9) : une reconnaissance refusée n'est pas « aucune parole
    /// reconnue », et une note supprimée n'est pas « ajoutée ».
    func testVoiceNoteMessageSaysWhatWasKept() {
        XCTAssertEqual(NoteStore.voiceNoteMessage(.added, transcript: "Bonjour", issue: nil, interrupted: false),
                       "Note vocale ajoutée et transcrite.")
        XCTAssertEqual(NoteStore.voiceNoteMessage(.added, transcript: "", issue: VoiceNoteRecorder.notAuthorizedIssue, interrupted: false),
                       "Note vocale ajoutée sans texte : reconnaissance vocale non autorisée.")
        XCTAssertEqual(NoteStore.voiceNoteMessage(.added, transcript: "", issue: VoiceNoteRecorder.unavailableIssue, interrupted: false),
                       "Note vocale ajoutée sans texte : transcription indisponible pour cette langue.")
        XCTAssertEqual(NoteStore.voiceNoteMessage(.added, transcript: "", issue: VoiceNoteRecorder.silenceIssue, interrupted: false),
                       "Note vocale ajoutée, sans transcription (aucune parole reconnue).")
        XCTAssertEqual(NoteStore.voiceNoteMessage(.added, transcript: "", issue: nil, interrupted: false),
                       "Note vocale ajoutée, sans transcription (aucune parole reconnue).")
        XCTAssertEqual(NoteStore.voiceNoteMessage(.noteDeleted, transcript: "Bonjour", issue: nil, interrupted: false),
                       "La note a été supprimée : l'enregistrement n'a pas été gardé.")
        XCTAssertEqual(NoteStore.voiceNoteMessage(.vault, transcript: "Bonjour", issue: nil, interrupted: false),
                       "La note est passée au coffre : l'enregistrement, qui n'y serait pas chiffré, n'a pas été gardé.")
        XCTAssertEqual(NoteStore.voiceNoteMessage(.revived, transcript: "Bonjour", issue: nil, interrupted: false),
                       "La note avait été supprimée sur un autre appareil : elle revit avec la note vocale.")
        XCTAssertEqual(NoteStore.voiceNoteMessage(.revivedAudioLost, transcript: "Bonjour", issue: nil, interrupted: false),
                       "La note avait été supprimée sur un autre appareil : elle revit avec la transcription, mais l'audio a été perdu.")
        XCTAssertEqual(NoteStore.voiceNoteMessage(.added, transcript: "Bonjour", issue: nil, interrupted: true),
                       "Le micro s'est interrompu. Note vocale ajoutée et transcrite.")
    }

    /// Le son pris par un enregistreur, un lecteur ou une dictée est rendu
    /// quand son propriétaire disparaît sans s'arrêter (barre fermée pendant
    /// une dictée) : sinon le compte restait pris, et la session iOS n'était
    /// plus jamais rendue.
    @MainActor
    func testAudioIsGivenBackWhenItsOwnerGoesAway() async throws {
        let before = AudioUse.ledger
        let stopped = try XCTUnwrap(AudioHold(.dictation))
        XCTAssertNotEqual(AudioUse.ledger, before)
        stopped.release()
        stopped.release()
        XCTAssertEqual(AudioUse.ledger, before, "rendu une seule fois")

        var forgotten = AudioHold(.playback)
        XCTAssertNotNil(forgotten)
        XCTAssertNotEqual(AudioUse.ledger, before)
        forgotten = nil
        let deadline = Date().addingTimeInterval(2)
        while AudioUse.ledger != before, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(AudioUse.ledger, before)
    }

    /// La relance différée d'un segment de transcription ne sert qu'au
    /// segment après lequel elle a été prévue : un enregistrement arrêté puis
    /// un autre lancé pendant le délai n'en reçoit pas un second, qui
    /// prenait la place du sien.
    func testDelayedSegmentRestartOnlyServesItsOwnRecording() {
        XCTAssertTrue(VoiceNoteRecorder.restartIsCurrent(scheduledAfter: 4, currentSegment: 4, isRecording: true))
        XCTAssertFalse(VoiceNoteRecorder.restartIsCurrent(scheduledAfter: 4, currentSegment: 5, isRecording: true), "un autre enregistrement a démarré")
        XCTAssertFalse(VoiceNoteRecorder.restartIsCurrent(scheduledAfter: 4, currentSegment: 4, isRecording: false), "arrêté")
    }

    /// Un nouvel enregistrement attend la fin de l'arrêt du précédent : sinon
    /// le précédent était jeté ou rangé dans le fichier du suivant (voice-2).
    func testRecordingWaitsForThePreviousStop() {
        XCTAssertNil(VoiceNoteRecorder.startRefusal(isRecording: false, isStarting: false, isStopping: false))
        XCTAssertEqual(VoiceNoteRecorder.startRefusal(isRecording: false, isStarting: false, isStopping: true),
                       "L'enregistrement précédent se termine : réessaie dans un instant.")
        XCTAssertNotNil(VoiceNoteRecorder.startRefusal(isRecording: true, isStarting: false, isStopping: false))
        XCTAssertNotNil(VoiceNoteRecorder.startRefusal(isRecording: false, isStarting: true, isStopping: false))
    }

    /// Une longue pause n'arrête plus la transcription pour le reste de
    /// l'enregistrement : relances de plus en plus espacées, jamais
    /// d'abandon (voice-11). Même règle qu'Android (TranscriptionRetry).
    func testTranscriptionKeepsRetryingAfterALongPause() {
        XCTAssertEqual(VoiceNoteRecorder.segmentRestartDelay(afterEmptySegmentsInARow: 0), 0)
        for failures in 1..<VoiceNoteRecorder.emptySegmentsBeforeNotice {
            XCTAssertEqual(VoiceNoteRecorder.segmentRestartDelay(afterEmptySegmentsInARow: failures), 0.4)
        }
        let later = (8...40).map { VoiceNoteRecorder.segmentRestartDelay(afterEmptySegmentsInARow: $0) }
        XCTAssertEqual(later.first, 0.8)
        XCTAssertEqual(later, later.sorted(), "de plus en plus espacé")
        XCTAssertEqual(later.last, 5, "5 s au plus, et toujours une relance")
    }

    /// Micro débranché (le moteur s'arrête) : l'enregistrement est terminé et
    /// gardé ; un changement qui laisse le moteur tourner ne l'arrête pas (voice-4).
    func testAudioStoppingEndsTheRecording() {
        XCTAssertTrue(VoiceNoteRecorder.stopsRecording(.AVAudioEngineConfigurationChange, userInfo: nil, engineRunning: false))
        XCTAssertFalse(VoiceNoteRecorder.stopsRecording(.AVAudioEngineConfigurationChange, userInfo: nil, engineRunning: true))
        XCTAssertFalse(VoiceNoteRecorder.stopsRecording(Notification.Name("autre"), userInfo: nil, engineRunning: false))
        #if os(iOS)
        // Appel ou alarme d'une autre app : arrêté au début de l'interruption, pas à sa fin.
        let began = [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
        let ended = [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue]
        XCTAssertTrue(VoiceNoteRecorder.stopsRecording(AVAudioSession.interruptionNotification, userInfo: began, engineRunning: true))
        XCTAssertFalse(VoiceNoteRecorder.stopsRecording(AVAudioSession.interruptionNotification, userInfo: ended, engineRunning: true))
        XCTAssertFalse(VoiceNoteRecorder.stopsRecording(AVAudioSession.interruptionNotification, userInfo: nil, engineRunning: true))
        #endif
    }

    /// Le branchement, jusqu'où XCTest l'atteint sans micro : un enregistreur
    /// qui n'enregistre pas n'écoute aucune interruption, et `onInterrupted`
    /// n'est jamais appelé. Le chemin « enregistrement en cours → notification
    /// → onInterrupted » demande un vrai départ (micro, autorisation) : il se
    /// vérifie à la main (débrancher un micro, recevoir un appel sur iPhone).
    @MainActor
    func testIdleRecorderIgnoresAudioInterruptions() {
        let recorder = VoiceNoteRecorder()
        var interrupted = 0
        recorder.onInterrupted = { interrupted += 1 }
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: nil)
        #if os(iOS)
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil,
                                        userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        #endif
        XCTAssertEqual(interrupted, 0)
        XCTAssertFalse(recorder.isRecording)
    }

    /// iOS : une lecture, une sonnerie ou une dictée pendant une note vocale ne
    /// change pas la session de l'enregistrement (voice-7), et la session
    /// n'est rendue (musique des autres apps) que quand plus rien ne s'en sert
    /// (ios-app-11, ios-app-A4, voice-A3). La dictée voit le micro pris.
    @MainActor
    func testAudioUseKeepsTheRecordingSessionAndReleasesWhenIdle() {
        var ledger = AudioUse.Ledger()
        XCTAssertEqual(ledger.setting(for: .playback), .playback)
        ledger.begin(.recording)
        XCTAssertTrue(ledger.isRecording, "la dictée attend")
        XCTAssertNil(ledger.setting(for: .playback), "lecture : la session de l'enregistrement reste")
        XCTAssertNil(ledger.setting(for: .dictation))
        ledger.begin(.playback)
        XCTAssertFalse(ledger.end(.playback), "l'enregistrement continue : session gardée")
        XCTAssertTrue(ledger.end(.recording), "plus rien : session rendue")
        XCTAssertTrue(ledger.isIdle)
        XCTAssertFalse(ledger.end(.recording), "rendre deux fois ne rend rien")

        ledger.begin(.dictation)
        ledger.begin(.playback)
        XCTAssertFalse(ledger.end(.dictation))
        XCTAssertTrue(ledger.end(.playback))
    }

    // MARK: - Import Apple Notes (macOS seulement)

    #if os(macOS)
    func testAppleNotesFolderBecomesTheme() {
        XCTAssertEqual(NoteImportService.theme(fromFolder: "Recettes"), "Recettes")
        XCTAssertNil(NoteImportService.theme(fromFolder: "Notes"))
        XCTAssertNil(NoteImportService.theme(fromFolder: nil))
        XCTAssertTrue(NoteImportService.isTrashFolder("Suppressions récentes"))
        XCTAssertTrue(NoteImportService.isTrashFolder("Recently Deleted"))
        XCTAssertFalse(NoteImportService.isTrashFolder("Recettes"))
    }

    func testImportKeepsThemeAndDatesAndCompletesEarlierImports() throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        let service = NoteImportService.shared
        let created = Date(timeIntervalSince1970: 1_600_000_000)

        // Ancien import : tout à plat, daté du jour de l'import.
        var report = service.importEntries([ImportEntry(title: "Tarte", content: "Tarte\npommes")], source: "Test")
        XCTAssertEqual(report.imported, 1)

        // Nouvel import de la même note, avec dossier et date : elle est complétée, pas dupliquée.
        let entries = [
            ImportEntry(title: "Tarte", content: "Tarte\npommes", theme: "Recettes", createdAt: created, updatedAt: created),
            ImportEntry(title: "Lisbonne", content: "Lisbonne\nvol 12 mai", theme: "Voyage", createdAt: created, updatedAt: created),
        ]
        report = service.importEntries(entries, source: "Test")
        XCTAssertEqual(report.imported, 1)
        XCTAssertEqual(report.updated, 1)
        XCTAssertEqual(report.skippedDuplicates, 0)

        let notes = Note.fetchAll()
        XCTAssertEqual(notes.count, 2)
        let tarte = try XCTUnwrap(notes.first { $0.content.hasPrefix("Tarte") })
        XCTAssertEqual(tarte.shelf, "Recettes")
        XCTAssertEqual(tarte.content, "Tarte\npommes")
        XCTAssertEqual(tarte.createdAt.timeIntervalSince1970, created.timeIntervalSince1970, accuracy: 1)
        let lisbonne = try XCTUnwrap(notes.first { $0.content.hasPrefix("Lisbonne") })
        XCTAssertEqual(lisbonne.content, "Lisbonne\nvol 12 mai")
        XCTAssertEqual(lisbonne.shelf, "Voyage")
        XCTAssertEqual(lisbonne.title, "")
        XCTAssertEqual(lisbonne.createdAt.timeIntervalSince1970, created.timeIntervalSince1970, accuracy: 1)

        // Troisième passage : plus rien à faire.
        report = service.importEntries(entries, source: "Test")
        XCTAssertEqual(report.imported, 0)
        XCTAssertEqual(report.updated, 0)
        XCTAssertEqual(report.skippedDuplicates, 2)
    }

    /// Une note dont la première ligne est « mot-clé : titre » (code, list,
    /// math, timer) est reconnue au passage suivant : avant, la clé de la note
    /// enregistrée retirait le mot-clé (effectiveTitle), pas celle de l'entrée,
    /// et chaque import ajoutait une copie (aide : « sans doublon »).
    func testImportDoesNotDuplicateNotesWhoseFirstLineHasAKeyword() throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        let service = NoteImportService.shared
        let entries = [
            ImportEntry(title: "Code : Digicode immeuble", content: "Code : Digicode immeuble\n1234A"),
            ImportEntry(title: "list: Courses", content: "list: Courses\n* pain\n* lait"),
            // Fichier Nextcloud : le titre vient du nom du fichier, pas de la première ligne.
            ImportEntry(title: "Calculs", content: "math: Devis\n12 * 8 ="),
        ]
        var report = service.importEntries(entries, source: "Test")
        XCTAssertEqual(report.imported, 3)
        for _ in 0..<2 {
            report = service.importEntries(entries, source: "Test")
            XCTAssertEqual(report.imported, 0)
            XCTAssertEqual(report.skippedDuplicates, 3)
        }
        XCTAssertEqual(Note.fetchAll().count, 3)

        // Une note écrite ici avec le même titre vient d'un import précédent : reconnue aussi.
        _ = Note.create(Note(content: "list: Marché\n* pommes"))
        report = service.importEntries([ImportEntry(title: "Marché", content: "list: Marché\n* pommes")], source: "Test")
        XCTAssertEqual(report.imported, 0)
        XCTAssertEqual(Note.fetchAll().count, 4)
    }

    /// Un import ne retire pas une ligne « thème : … » du milieu du texte
    /// source (seule une dernière ligne devient l'étagère, `NoteShelves.finalLine`),
    /// et la note est reconnue ensuite (la clé de l'entrée et celle de la note
    /// enregistrée ignorent toutes deux les lignes de thème).
    func testImportKeepsTheThemeLineOfTheSource() throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        let service = NoteImportService.shared
        let own = ImportEntry(title: "Fête", content: "Fête\nThème : pirates\nGâteau, ballons")
        var report = service.importEntries([own], source: "Test")
        XCTAssertEqual(report.imported, 1)
        XCTAssertEqual(Note.fetchAll().first?.content, "Fête\nThème : pirates\nGâteau, ballons")
        report = service.importEntries([own], source: "Test")
        XCTAssertEqual(report.imported, 0)
        XCTAssertEqual(report.skippedDuplicates, 1)

        XCTAssertNil(Note.fetchAll().first?.shelf)

        // Avec un dossier : la ligne du milieu reste du texte, le dossier donne
        // l'étagère ; rien n'est remplacé ni dupliqué.
        let filed = ImportEntry(title: "Noël", content: "Noël\nthème : famille\nsapin", theme: "Fêtes")
        report = service.importEntries([filed], source: "Test")
        XCTAssertEqual(report.imported, 1)
        XCTAssertTrue(Note.fetchAll().contains { $0.content == "Noël\nthème : famille\nsapin" && $0.shelf == "Fêtes" })
        report = service.importEntries([filed], source: "Test")
        XCTAssertEqual(report.imported, 0)
        XCTAssertEqual(report.updated, 0)
        XCTAssertEqual(Note.fetchAll().count, 2)
    }

    /// Apple Notes met un caractère de remplacement (U+FFFC) à la place d'une
    /// pièce jointe : il disparaît du texte, la ligne qu'il occupait seule
    /// aussi, et le compte rendu le dit.
    func testImportDropsAttachmentPlaceholders() throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        let service = NoteImportService.shared
        let entry = ImportEntry(title: "Facture", content: "Facture\n\u{FFFC}\nPayée \u{FFFC}le 3\n\n\u{FFFC}")
        var report = service.importEntries([entry], source: "Test")
        XCTAssertEqual(report.imported, 1)
        XCTAssertEqual(report.withAttachments, 1)
        XCTAssertTrue(report.summary.contains("pièce"), report.summary)
        XCTAssertEqual(Note.fetchAll().first?.content, "Facture\nPayée le 3")
        report = service.importEntries([entry], source: "Test")
        XCTAssertEqual(report.imported, 0)
        XCTAssertEqual(report.skippedDuplicates, 1)
        XCTAssertEqual(report.withAttachments, 0, "déjà importée : rien n'est laissé de côté cette fois")
        XCTAssertFalse(report.summary.contains("pièce"), report.summary)

        // Note sécurisée, coffre fermé : laissée de côté en entier, pas « seul le texte ».
        let secure = ImportEntry(title: "", content: "vault\ncode \u{FFFC}")
        report = service.importEntries([secure], source: "Test")
        XCTAssertEqual(report.skippedVault, 1)
        XCTAssertEqual(report.withAttachments, 0)
    }

    /// Les erreurs d'import s'affichent dans les Réglages, en français.
    func testImportErrorsAreInFrench() async {
        XCTAssertEqual(
            NoteImportError.deniedAppleEvents.errorDescription,
            "Accès à Apple Notes refusé : autorise AlphaNote dans Réglages Système › Confidentialité et sécurité › Automatisation, puis réessaie."
        )
        var texts = [NoteImportError.commandTimedOut, .invalidAppleNotesPayload].map { $0.errorDescription ?? "" }
        // Réglages Nextcloud incomplets : un champ vide à la fois.
        let fields = ["serveur", "identifiant", "mot de passe", "dossier"]
        for missing in fields.indices {
            var values = ["https://cloud.test", "user", "secret", "Notes"]
            values[missing] = " "
            do {
                _ = try await NoteImportService.shared.importNextcloudNotes(
                    serverURL: values[0], username: values[1], password: values[2], folderPath: values[3])
                XCTFail("un champ vide doit être refusé : \(fields[missing])")
            } catch {
                texts.append(error.localizedDescription)
            }
        }
        XCTAssertEqual(texts.count, 6)
        for text in texts {
            XCTAssertFalse(text.isEmpty)
            XCTAssertFalse(text.contains("Apple Notes import") || text.contains(" is missing") || text.contains("returned"), text)
        }
        XCTAssertTrue(texts[2].contains("Nextcloud") && texts[3].contains("Nextcloud"), texts.joined(separator: " / "))
    }
    #endif
}
