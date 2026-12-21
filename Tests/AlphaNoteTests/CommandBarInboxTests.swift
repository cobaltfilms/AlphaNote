import XCTest
@testable import AlphaNote

/// Barre ⌘K, lot A (décisions 1, 2, 4, 5 et 15 du 21 décembre 2026) : les
/// règles du code décident, une demande non reconnue va dans la note « Boîte
/// de réception », un modèle ne fait que suggérer, et chaque action se défait
/// (« Annuler », en mémoire seulement). Base en mémoire, IA coupée, aucun
/// modèle réel : le classifieur local est remplacé.
@MainActor
final class CommandBarInboxTests: XCTestCase {
    private var store: NoteStore!

    override func setUp() async throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        UserDefaults.standard.set(false, forKey: AISettingsKeys.enabled)
        UserDefaults.standard.set(false, forKey: AISettingsKeys.formulaDraftEnabled)
        UserDefaults.standard.removeObject(forKey: AISettingsKeys.sendUnrecognisedToJEV)
        store = NoteStore()
        store.loadNotes()
        useClassifier { _ in nil }
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: AISettingsKeys.formulaDraftEnabled)
    }

    private func useClassifier(_ classify: @escaping (String) -> LocalModeClassifier.Decision?) {
        store.aiStore = AIStore(noteStore: store, localClassifier: classify)
    }

    private func content(of note: Note) -> String? {
        note.id.flatMap { Note.fetchByID($0)?.content }
    }

    private var inboxes: [Note] {
        Note.fetchAll().filter { $0.effectiveTitle == AIStore.inboxTitle && !$0.isVault }
    }

    // MARK: - Calculs du métier (lot C)

    /// « 2 To à 400 Mo/s », « 100 HT en TTC », un timecode : la phrase est notée
    /// telle quelle, la note la calcule, aucun modèle n'est appelé.
    func testWorkCalculationsAreWrittenAsMathLines() async throws {
        UserDefaults.standard.removeObject(forKey: MathSettings.vatRateKey)
        let note = try XCTUnwrap(store.addNote(content: "math: Rushes"))
        var result = await store.routeQuestion("2 To à 400 Mo/s ?")
        XCTAssertEqual(result, .applied, "2 To à 400 Mo/s ?")
        result = await store.routeQuestion("100 € HT en TTC")
        XCTAssertEqual(result, .applied, "100 € HT en TTC")
        result = await store.routeQuestion("01:00:00:00 + 00:00:10:12 à 25 fps")
        XCTAssertEqual(result, .applied, "01:00:00:00 + 00:00:10:12 à 25 fps")
        result = await store.routeQuestion("1 250,50 € + 300 €")
        XCTAssertEqual(result, .applied, "1 250,50 € + 300 €")
        XCTAssertEqual(content(of: note), """
            math: Rushes
            2 To à 400 Mo/s = 1 h 23 min 20 s
            100 € HT en TTC = 121€
            01:00:00:00 + 00:00:10:12 à 25 fps = 01:00:10:12
            1 250,50 € + 300 € = 1550.5€
            """)
        XCTAssertTrue(inboxes.isEmpty)
    }

    /// Les mots d'appel ne sont pas écrits (revue S1), et le taux du réglage est
    /// écrit dans une ligne de TVA quand il n'est pas 21 % (revue S3).
    func testCallWordsAreDroppedAndTheVATRateIsWritten() async throws {
        let key = MathSettings.vatRateKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        UserDefaults.standard.set(6.0, forKey: key)
        let note = try XCTUnwrap(store.addNote(content: "math: Devis"))
        var result = await store.routeQuestion("calcule 100 HT en TTC")
        XCTAssertEqual(result, .applied)
        result = await store.routeQuestion("convertis 1 Go en Mo")
        XCTAssertEqual(result, .applied)
        result = await store.routeQuestion("calcule 100 HT en TTC à 12 %")
        XCTAssertEqual(result, .applied)
        XCTAssertEqual(content(of: note), """
            math: Devis
            100 HT en TTC (6 %) = 106
            1 Go en Mo = 1000 Mo
            100 HT en TTC à 12 % = 112
            """)
        // Plus tard, le réglage change : la ligne écrite garde son taux et son résultat.
        UserDefaults.standard.set(21.0, forKey: key)
        let written = try XCTUnwrap(content(of: note))
        XCTAssertEqual(MathInlineApplier.withResults(written, evaluator: MathDocumentEvaluator()), written)
        XCTAssertTrue(inboxes.isEmpty)
    }

    // MARK: - Boîte de réception (décision 4)

    /// Avant : « Aucun mode appliqué », le texte était jeté. Maintenant il va
    /// dans la Boîte de réception, la note ouverte reste intacte et ouverte.
    func testUnrecognisedTextGoesToTheInbox() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Idées"))
        let result = await store.routeQuestion("appeler le garagiste")
        XCTAssertEqual(result, .applied)
        XCTAssertEqual(content(of: note), "Idées")
        XCTAssertEqual(store.currentNote?.id, note.id, "la note ouverte reste ouverte")
        XCTAssertEqual(inboxes.map(\.content), ["Boîte de réception\n\nappeler le garagiste"])
        XCTAssertEqual(inboxes.first?.keyword, "", "une note de texte")
        XCTAssertTrue(store.toast?.text.contains("Ajouté à la Boîte de réception") == true, store.toast?.text ?? "")
        XCTAssertEqual(store.toast?.actions, [.undoBarAction(try XCTUnwrap(store.aiStore.lastAction?.id))])

        await store.routeQuestion("acheter un cadeau pour Léa")
        XCTAssertEqual(inboxes.map(\.content), ["Boîte de réception\n\nappeler le garagiste\n\nacheter un cadeau pour Léa"])
    }

    /// Une demande qui ressemble à un en-tête de mode (« code ») ne change pas
    /// la Boîte de réception de mode.
    func testInboxStaysPlainText() async throws {
        _ = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("code")
        XCTAssertEqual(inboxes.first?.keyword, "")
        XCTAssertEqual(inboxes.first?.content, "Boîte de réception\n\ncode")
    }

    /// Jamais dans une note du coffre, archivée ou minuteur du même titre : une
    /// vraie Boîte de réception est créée à côté.
    func testInboxIsNeverAVaultArchivedOrTimerNote() async throws {
        let vault = try XCTUnwrap(store.addNote(content: "vault: Boîte de réception\nsecret"))
        let archived = try XCTUnwrap(store.addNote(content: "Boîte de réception\n\nvieux"))
        _ = store.archiveNote(try XCTUnwrap(store.notes.first { $0.id == archived.id }))
        let origin = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("appeler le garagiste")
        XCTAssertEqual(content(of: archived), "Boîte de réception\n\nvieux")
        XCTAssertFalse(store.notes.first { $0.id == vault.id }?.content.contains("garagiste") ?? false)
        let created = try XCTUnwrap(store.notes.first { AIStore.isInbox($0) })
        XCTAssertNotEqual(created.id, archived.id)
        XCTAssertEqual(created.content, "Boîte de réception\n\nappeler le garagiste")
        XCTAssertEqual(content(of: origin), "Idées")
    }

    /// Depuis une note du coffre, rien n'est écrit, même dans la Boîte de réception.
    func testVaultNoteSendsNothingToTheInbox() async throws {
        _ = try XCTUnwrap(store.addNote(content: "vault: Banque\ncode 9876"))
        let result = await store.aiStore.routeQuestion("appeler le garagiste")
        XCTAssertEqual(result, .unchanged)
        XCTAssertTrue(inboxes.isEmpty)
    }

    // MARK: - Règles d'abord (décisions 1 et 15)

    /// Une règle reconnaît la demande : aucun modèle n'est appelé.
    func testRulesCallNoModel() async throws {
        useClassifier { question in XCTFail("modèle appelé pour « \(question) »"); return nil }
        for question in ["minuteur 5 minutes", "courses : pain, lait", "12 * 8", "https://cuisine.invalid/tarte"] {
            _ = try XCTUnwrap(store.addNote(content: ""))
            await store.aiStore.routeQuestion(question)
        }
        XCTAssertTrue(inboxes.isEmpty)
    }

    /// Dans une note liste, une phrase non reconnue ne devient plus un élément
    /// de la liste (la note ouverte ne décide pas) : elle va dans la Boîte, et
    /// la note ouverte ne suggère rien non plus (seuls les modèles suggèrent).
    func testOpenNoteDoesNotDecide() async throws {
        let list = try XCTUnwrap(store.addNote(content: "list: Courses\n* pain"))
        await store.routeQuestion("du beurre")
        XCTAssertEqual(content(of: list), "list: Courses\n* pain")
        XCTAssertNil(store.aiStore.lastAction?.suggestion)
        XCTAssertNil(AIStore.suggestion(from: ModeDecision(mode: .list, source: .motsCles)))
        XCTAssertEqual(store.toast?.actions, [.undoBarAction(try XCTUnwrap(store.aiStore.lastAction?.id))])
    }

    /// Les règles ne se déclenchent plus sur une phrase qui contient une heure,
    /// des nombres ou des virgules : rien n'est armé, calculé ni listé (relecture).
    func testSentencesWithNumbersAreNotCommands() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Idées"))
        let count = Note.fetchAll().count
        for question in ["dîner chez Anne à 20h", "Anne arrive le 24/12", "rdv 12-14 mars", "écran 1920x1080",
                         "Anne, Marc, Léa viennent samedi"] {
            let result = await store.routeQuestion(question)
            XCTAssertEqual(result, .applied, question)
            XCTAssertEqual(content(of: note), "Idées", question)
            XCTAssertFalse(TimerRegistry.shared.hasLiveSession(noteUUID: note.uuid), question)
        }
        XCTAssertEqual(inboxes.first?.content, "Boîte de réception\n\ndîner chez Anne à 20h\n\nAnne arrive le 24/12\n\nrdv 12-14 mars\n\nécran 1920x1080\n\nAnne, Marc, Léa viennent samedi")
        XCTAssertEqual(Note.fetchAll().count, count + 1, "la Boîte seulement : ni minuteur ni liste créés")
    }

    /// Une note intitulée « Boîte de réception » mais en liste n'est pas la Boîte.
    func testInboxMustBeAPlainNote() async throws {
        let list = try XCTUnwrap(store.addNote(content: "list: Boîte de réception\n* x"))
        _ = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("appeler le garagiste")
        XCTAssertEqual(content(of: list), "list: Boîte de réception\n* x")
        XCTAssertEqual(store.notes.filter(AIStore.isInbox).map(\.content), ["Boîte de réception\n\nappeler le garagiste"])
    }

    // MARK: - Suggestions (décision 2)

    /// Le modèle local propose ; rien n'est appliqué avant « Appliquer : … »,
    /// qui applique le mode à la note d'origine puis retire la demande de la Boîte.
    func testSuggestionIsAppliedOnlyOnConfirmation() async throws {
        useClassifier { _ in LocalModeClassifier.Decision(mode: .list, confidence: 0.9) }
        let origin = try XCTUnwrap(store.addNote(content: ""))
        await store.routeQuestion("pain lait beurre")
        XCTAssertEqual(content(of: origin), "", "rien n'est appliqué sans confirmation")
        let action = try XCTUnwrap(store.aiStore.lastAction)
        XCTAssertEqual(action.suggestion, AIStore.Suggestion(mode: .list, source: .local))
        XCTAssertTrue(store.toast?.text.contains("Suggestion (modèle local) : LISTE") == true, store.toast?.text ?? "")
        XCTAssertEqual(store.toast?.actions, [.applySuggestion(.list, action.id), .undoBarAction(action.id)])
        XCTAssertEqual(inboxes.count, 1)

        await store.perform(.applySuggestion(.list, action.id))
        XCTAssertTrue(inboxes.isEmpty, "la Boîte créée par la demande disparaît")
        XCTAssertEqual(content(of: origin), "list: Liste\n* pain lait beurre")
        XCTAssertEqual(store.lastRoute, ModeDecision(mode: .list, source: .local))
        // L'action appliquée se défait à son tour, et la demande retourne dans la Boîte.
        store.undoBarAction()
        XCTAssertEqual(content(of: origin), "")
        XCTAssertEqual(inboxes.map(\.content), ["Boîte de réception\n\npain lait beurre"])
    }

    /// Relecture : une suggestion qui n'écrit rien (formule sans moteur) ne
    /// fait plus perdre la demande, qui reste dans la Boîte avec son annulation.
    func testSuggestionThatWritesNothingKeepsTheInbox() async throws {
        useClassifier { _ in LocalModeClassifier.Decision(mode: .math, confidence: 0.9) }
        let origin = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("aire d'un carré de côté 2")
        let action = try XCTUnwrap(store.aiStore.lastAction)
        await store.perform(.applySuggestion(.math, action.id))
        XCTAssertEqual(content(of: origin), "Idées")
        XCTAssertEqual(inboxes.map(\.content), ["Boîte de réception\n\naire d'un carré de côté 2"])
        XCTAssertEqual(store.aiStore.lastAction?.id, action.id)
        XCTAssertTrue(store.toast?.text.contains("La demande reste dans la Boîte de réception.") == true, store.toast?.text ?? "")
    }

    /// Un vieux toast ne défait pas une action plus récente ; « Appliquer »
    /// est ignoré pendant qu'une demande est en cours.
    func testToastButtonsBelongToTheirAction() async throws {
        useClassifier { _ in LocalModeClassifier.Decision(mode: .list, confidence: 0.9) }
        let note = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("pain lait beurre")
        let old = try XCTUnwrap(store.aiStore.lastAction)
        await store.routeQuestion("12 * 8")
        XCTAssertEqual(content(of: note), "math: Calcul\n12 * 8 = 96\n\nIdées")
        await store.perform(.undoBarAction(old.id))
        XCTAssertEqual(content(of: note), "math: Calcul\n12 * 8 = 96\n\nIdées", "la nouvelle action reste")
        XCTAssertEqual(store.toast?.text, AIStore.staleActionMessage)
        await store.perform(.applySuggestion(.list, old.id))
        XCTAssertEqual(content(of: note), "math: Calcul\n12 * 8 = 96\n\nIdées")

        store.undoBarAction()
        await store.routeQuestion("pain lait beurre")
        let current = try XCTUnwrap(store.aiStore.lastAction)
        store.isAIProcessing = true
        await store.perform(.applySuggestion(.list, current.id))
        store.isAIProcessing = false
        XCTAssertEqual(store.aiStore.lastAction?.id, current.id, "ignoré pendant une demande")
        XCTAssertEqual(content(of: note), "Idées")
    }

    /// Un modèle qui répond « texte », ou trop peu sûr, ne propose rien.
    func testUnsureModelSuggestsNothing() async throws {
        useClassifier { _ in LocalModeClassifier.Decision(mode: .math, confidence: 0.1) }
        _ = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("appeler le garagiste")
        XCTAssertNil(store.aiStore.lastAction?.suggestion)
        XCTAssertNil(AIStore.suggestion(from: ModeDecision(mode: .plain, source: .jev)))
    }

    // MARK: - Annuler (étape 2)

    func testUndoRestoresTheNoteAndDeletesWhatWasCreated() async throws {
        // Calcul ajouté à une note de texte.
        let text = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("12 * 8")
        XCTAssertEqual(content(of: text), "math: Calcul\n12 * 8 = 96\n\nIdées")
        store.undoBarAction()
        XCTAssertEqual(content(of: text), "Idées")
        XCTAssertNil(store.aiStore.lastAction)

        // Liste créée à côté d'une note de texte : supprimée, la note d'origine rouverte.
        let before = Note.fetchAll().count
        await store.routeQuestion("courses : pain, lait")
        XCTAssertEqual(Note.fetchAll().count, before + 1)
        XCTAssertNotEqual(store.currentNote?.id, text.id)
        store.undoBarAction()
        XCTAssertEqual(Note.fetchAll().count, before)
        XCTAssertEqual(store.currentNote?.id, text.id)
        XCTAssertTrue(store.toast?.text.contains("annulée") == true)

        // Ajout à la Boîte de réception existante : seul ce paragraphe part.
        let inbox = try XCTUnwrap(store.createNoteKeepingSelection(content: "Boîte de réception\n\nvieux"))
        await store.routeQuestion("appeler le garagiste")
        XCTAssertEqual(content(of: inbox), "Boîte de réception\n\nvieux\n\nappeler le garagiste")
        store.undoBarAction()
        XCTAssertEqual(content(of: inbox), "Boîte de réception\n\nvieux")
        XCTAssertEqual(store.toast?.text, "Ajout à la Boîte de réception annulé.")
    }

    /// La note a changé depuis l'action : rien n'est annulé, le texte tapé reste.
    func testUndoRefusesWhenTheNoteChanged() async throws {
        let list = try XCTUnwrap(store.addNote(content: "list: Noël\n* sapin"))
        await store.routeQuestion("ajoute des bougies à la liste")
        XCTAssertEqual(content(of: list), "list: Noël\n* sapin\n* des bougies")
        var edited = try XCTUnwrap(store.notes.first { $0.id == list.id })
        edited.content += "\n* guirlandes"
        store.edit(edited)
        store.undoBarAction()
        XCTAssertEqual(content(of: list), "list: Noël\n* sapin\n* des bougies\n* guirlandes")
        XCTAssertTrue(store.toast?.text.contains("rien n'est annulé") == true, store.toast?.text ?? "")
    }

    /// Une note créée par la barre puis épinglée n'est pas supprimée par « Annuler ».
    func testUndoRefusesWhenTheCreatedNoteWasPinned() async throws {
        _ = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("courses : pain, lait")
        var list = try XCTUnwrap(store.currentNote)
        list.isPinned = true
        store.updateNote(list)
        store.undoBarAction()
        XCTAssertNotNil(Note.fetchAll().first { $0.id == list.id })
        XCTAssertTrue(store.toast?.text.contains("rien n'est annulé") == true, store.toast?.text ?? "")
    }

    /// Seules les notes écrites par l'action sont défaites : une autre note
    /// changée entre-temps (synchro, frappe) reste telle quelle.
    func testUndoTouchesOnlyWhatTheActionWrote() async throws {
        let other = try XCTUnwrap(store.addNote(content: "Autre"))
        let note = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("12 * 8")
        XCTAssertEqual(store.aiStore.lastAction.map { Array($0.edited.keys) }, [try XCTUnwrap(note.id)])
        var changed = try XCTUnwrap(store.notes.first { $0.id == other.id })
        changed.content = "Autre, reçue par synchro"
        store.updateNote(changed)
        store.undoBarAction()
        XCTAssertEqual(content(of: note), "Idées")
        XCTAssertEqual(content(of: other), "Autre, reçue par synchro")
    }

    /// Une note passée au coffre : l'annulation qui la touche est oubliée
    /// (son texte ne reste pas en clair en mémoire).
    func testVaultNoteIsForgotten() async throws {
        var note = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("12 * 8")
        XCTAssertNotNil(store.aiStore.lastAction)
        note = try XCTUnwrap(store.notes.first { $0.id == note.id })
        note.content = "vault: Idées\nsecret"
        store.updateNote(note)
        XCTAssertNil(store.aiStore.lastAction)
    }

    /// Une alarme armée par la barre est désarmée, la note redevient vide.
    func testUndoDisarmsTheAlarm() async throws {
        let note = try XCTUnwrap(store.addNote(content: ""))
        await store.routeQuestion("réveille-moi à 7h30")
        XCTAssertEqual(content(of: note), "timer\nalarm 07:30")
        XCTAssertTrue(TimerRegistry.shared.hasLiveSession(noteUUID: note.uuid))
        XCTAssertEqual(store.aiStore.lastAction?.armedTimers, [note.uuid])
        store.undoBarAction()
        XCTAssertFalse(TimerRegistry.shared.hasLiveSession(noteUUID: note.uuid))
        XCTAssertEqual(content(of: note), "")
    }

    /// Un rappel programmé par la barre disparaît avec sa note.
    func testUndoRemovesTheReminderNote() async throws {
        let origin = try XCTUnwrap(store.addNote(content: "Réunion"))
        await store.routeQuestion("rappel le 24 décembre 2030 à 18h : acheter du pain")
        let created = try XCTUnwrap(store.currentNote)
        XCTAssertNotEqual(created.id, origin.id)
        store.undoBarAction()
        XCTAssertNil(Note.fetchAll().first { $0.id == created.id })
        XCTAssertEqual(store.currentNote?.id, origin.id)
    }

    /// Rien d'écrit, rien à annuler ; une demande refusée n'efface pas
    /// l'annulation précédente.
    func testNothingWrittenKeepsThePreviousUndo() async throws {
        _ = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("appeler le garagiste")
        let action = store.aiStore.lastAction
        XCTAssertNotNil(action)
        await store.routeQuestion("minuteur 3 jours")
        XCTAssertEqual(store.aiStore.lastAction, action)
        XCTAssertEqual(store.toast?.actions, [], "pas d'« Annuler » pour une demande qui n'a rien écrit")
    }

    func testToastActions() {
        XCTAssertEqual(NoteStore.toastActions(for: nil), [])
        var action = AIStore.BarAction(originNoteID: 1, question: "x")
        XCTAssertEqual(NoteStore.toastActions(for: action), [.undoBarAction(action.id)])
        action.suggestion = AIStore.Suggestion(mode: .math, source: .jev)
        XCTAssertEqual(NoteStore.toastActions(for: action), [.applySuggestion(.math, action.id), .undoBarAction(action.id)])
        XCTAssertEqual(ToastAction.applySuggestion(.math, action.id).label, "Appliquer : MATH")
        XCTAssertEqual(NoteStore.undoToastDuration, 10)
    }
}
