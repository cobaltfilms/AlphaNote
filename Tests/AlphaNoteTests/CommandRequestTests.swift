import XCTest
@testable import AlphaNote

/// Demandes ⌘K appliquées à de vraies notes (base en mémoire, IA désactivée :
/// le modèle local ou les mots-clés décident). Rien n'est envoyé au réseau et
/// Apple Intelligence n'est jamais appelée : la rédaction des formules est
/// coupée ici, elle a ses propres tests (RecipeAndFormulaTests).
@MainActor
final class CommandRequestTests: XCTestCase {
    private var store: NoteStore!

    override func setUp() async throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        UserDefaults.standard.set(false, forKey: AISettingsKeys.enabled)
        UserDefaults.standard.set(false, forKey: AISettingsKeys.formulaDraftEnabled)
        store = NoteStore()
        store.loadNotes()
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: AISettingsKeys.formulaDraftEnabled)
    }

    private func content(of note: Note) -> String? {
        note.id.flatMap { Note.fetchByID($0)?.content }
    }

    // MARK: - Listes (ai-1)

    /// Une demande de liste depuis une note de texte ne l'écrase jamais : la
    /// liste va dans une nouvelle note.
    func testListRequestNeverOverwritesATextNote() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Réunion lundi\nBudget à revoir"))
        await store.aiStore.routeQuestion("courses : pain, lait")
        XCTAssertEqual(content(of: note), "Réunion lundi\nBudget à revoir")
        let list = try XCTUnwrap(store.currentNote)
        XCTAssertNotEqual(list.id, note.id)
        XCTAssertEqual(list.content, "list: Courses\n* pain\n* lait")
    }

    /// « transforme cette note en liste » convertit la note et garde chaque ligne.
    func testConvertRequestKeepsEveryLine() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Réunion lundi\nBudget à revoir"))
        await store.aiStore.routeQuestion("transforme cette note en liste")
        XCTAssertEqual(content(of: note), "list\nRéunion lundi\nBudget à revoir")
    }

    /// Les éléments s'ajoutent à une liste existante, son titre reste.
    func testItemsAreAppendedToTheCurrentList() async throws {
        let note = try XCTUnwrap(store.addNote(content: "list: Noël\n* sapin"))
        await store.aiStore.routeQuestion("ajoute des guirlandes et des bougies à la liste")
        XCTAssertEqual(content(of: note), "list: Noël\n* sapin\n* des guirlandes\n* des bougies")
    }

    // MARK: - Calcul (ai-12)

    /// La demande écrit l'expression et son résultat : l'éditeur montre la note telle
    /// quelle, comme une version reçue, sans la recalculer (w2-m1).
    func testTimesWithAnXIsAnExpression() async throws {
        let note = try XCTUnwrap(store.addNote(content: ""))
        await store.aiStore.routeQuestion("combien font 15 x 4")
        XCTAssertEqual(content(of: note), "math: Calcul\n15 x 4 = 60")
    }

    /// Passer une note en math est une modification faite ici : ses résultats sont
    /// écrits tout de suite (l'éditeur ne recalcule pas la version qu'il reçoit).
    func testSwitchingToMathWritesTheResults() throws {
        let note = try XCTUnwrap(store.addNote(content: "Budget\nloyer: 900\nloyer * 12 =\n2 + 2 = 5"))
        store.setMode(.math, for: try XCTUnwrap(store.notes.first { $0.id == note.id }))
        XCTAssertEqual(content(of: note), "math\nBudget\nloyer: 900\nloyer * 12 = 10800\n2 + 2 = 4")
    }

    // MARK: - Rappels datés (ai-3)

    /// Un rappel daté devient une ligne de rappel (format des rappels de
    /// l'app), avec son texte, au lieu d'une alarme au prochain 18:00.
    func testDatedReminderBecomesAReminderLineWithItsText() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Réunion lundi"))
        await store.aiStore.routeQuestion("rappel le 24 décembre 2030 à 18h : acheter du pain")
        XCTAssertEqual(content(of: note), "Réunion lundi", "la note d'origine reste intacte")
        let created = try XCTUnwrap(store.currentNote)
        XCTAssertNotEqual(created.id, note.id)
        XCTAssertEqual(created.content, "Acheter du pain\nrappel 2030-12-24 18:00 : notification, sonnerie, vibration")
        XCTAssertEqual(Reminders.parse(created.content).first?.at,
                       Reminders.formatter().date(from: "2030-12-24 18:00"))
    }

    /// Classée minuteur (comme par JEV), une alarme sans jour, avec verbe et
    /// article, est armée comme avant : pas de rappel intitulé « Mets une ».
    func testAlarmWithAVerbStaysAnAlarm() async throws {
        let cases = ["mets une alarme à 7h": "timer\nalarm 07:00", "règle un réveil à 6h30": "timer\nalarm 06:30",
                     "programme une alarme à 6h45": "timer\nalarm 06:45", "mets-moi une alarme à 7h": "timer\nalarm 07:00"]
        for (question, expected) in cases {
            store.aiStore = AIStore(noteStore: store) // numéro de demande 0
            let note = try XCTUnwrap(store.addNote(content: ""))
            let noteID = try XCTUnwrap(note.id)
            let outcome = await store.aiStore.apply(decision: ModeDecision(mode: .timer, source: .jev),
                                                    question: question, noteID: noteID, request: 0)
            XCTAssertEqual(outcome?.wroteNote, true, question)
            XCTAssertEqual(content(of: note), expected, question)
            TimerRegistry.shared.discard(noteUUID: note.uuid)
        }
    }

    /// Avec un jour, la même alarme devient un rappel daté, sans « Mets une »
    /// pour titre ; « soir » dans la tâche ne décale pas l'heure.
    func testDatedAlarmAndEveningWordsInTheTask() async throws {
        let now = try XCTUnwrap(Reminders.formatter().date(from: "2030-12-20 08:00"))
        let cases = ["mets une alarme demain à 7h": "Rappel\nrappel 2030-12-21 07:00 : notification, sonnerie, vibration",
                     "rappel demain à 9h : préparer le dîner de ce soir":
                        "Préparer le dîner de ce soir\nrappel 2030-12-21 09:00 : notification, sonnerie, vibration"]
        for (question, expected) in cases {
            store.aiStore = AIStore(noteStore: store, now: { now })
            let note = try XCTUnwrap(store.addNote(content: ""))
            let noteID = try XCTUnwrap(note.id)
            let outcome = await store.aiStore.apply(decision: ModeDecision(mode: .timer, source: .jev),
                                                    question: question, noteID: noteID, request: 0)
            XCTAssertEqual(outcome?.wroteNote, true, question)
            XCTAssertEqual(content(of: note), expected, question)
        }
    }

    // MARK: - Attente : note relue, annulation (ai-8, ai-10)

    /// Rédacteur de formules factice qui attend qu'on le libère : le test
    /// écrit dans la note, change de note ou annule pendant l'attente.
    private final class SlowDrafter: @unchecked Sendable {
        let entered = Gate()
        let release = Gate()
        private(set) var calls = 0

        var drafter: FormulaDraftFeature.OnDeviceDrafter {
            FormulaDraftFeature.OnDeviceDrafter(name: "Test", isAvailable: { true }, draft: { _ in
                self.calls += 1
                await self.entered.open()
                await self.release.wait()
                return .ok(["aire: 2 ^ 2 ="])
            })
        }
    }

    actor Gate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            isOpen = true
            waiters.forEach { $0.resume() }
            waiters.removeAll()
        }
    }

    private func useDrafter(_ slow: SlowDrafter) {
        UserDefaults.standard.set(true, forKey: AISettingsKeys.formulaDraftEnabled)
        store.aiStore = AIStore(noteStore: store, formulas: FormulaDraftFeature(onDevice: slow.drafter))
    }

    private static let formulaQuestion = "calcule l'aire d'un carré de côté 2"
    private static let formulaBlock = "// calcule l'aire d'un carré de côté 2 — formule proposée par l'IA (Test), à vérifier\naire: 2 ^ 2 = 4"

    /// Ce qui est tapé pendant que la formule se rédige reste dans la note.
    func testResultIsWrittenOnTheLiveNote() async throws {
        let slow = SlowDrafter()
        useDrafter(slow)
        var note = try XCTUnwrap(store.addNote(content: "Idées"))
        let route = Task { await store.routeQuestion(Self.formulaQuestion) }
        await slow.entered.wait()
        note.content = "Idées\nligne tapée pendant l'attente"
        store.edit(note)
        await slow.release.open()
        let result = await route.value
        XCTAssertEqual(result, .applied)
        XCTAssertEqual(content(of: note), "math: Calcul\n\(Self.formulaBlock)\n\nIdées\nligne tapée pendant l'attente")
    }

    /// Changer de note pendant l'attente : le résultat va dans la note de la
    /// demande, l'autre reste intacte.
    func testResultGoesToTheNoteOfTheRequest() async throws {
        let slow = SlowDrafter()
        useDrafter(slow)
        let first = try XCTUnwrap(store.addNote(content: ""))
        let route = Task { await store.routeQuestion(Self.formulaQuestion) }
        await slow.entered.wait()
        let second = try XCTUnwrap(store.addNote(content: "Autre note"))
        XCTAssertEqual(store.currentNote?.id, second.id)
        await slow.release.open()
        _ = await route.value
        XCTAssertEqual(content(of: first), "math: Calcul\n\(Self.formulaBlock)")
        XCTAssertEqual(content(of: second), "Autre note")
    }

    /// Une demande annulée n'écrit rien, même si la réponse arrive ensuite.
    func testCancelledRequestWritesNothing() async throws {
        let slow = SlowDrafter()
        useDrafter(slow)
        let note = try XCTUnwrap(store.addNote(content: "Idées"))
        let route = Task { await store.routeQuestion(Self.formulaQuestion) }
        await slow.entered.wait()
        XCTAssertTrue(store.isAIProcessing)
        store.cancelRouting()
        XCTAssertFalse(store.isAIProcessing, "la barre redevient utilisable tout de suite")
        await slow.release.open()
        let result = await route.value
        XCTAssertEqual(result, .cancelled)
        XCTAssertEqual(content(of: note), "Idées")
    }

    // MARK: - Rien d'appliqué, échecs (ai-6, ai-14)

    /// Une phrase non reconnue n'est plus jetée (« Aucun mode appliqué ») :
    /// elle va dans la Boîte de réception, la note ouverte reste intacte.
    func testPlainRequestGoesToTheInbox() async throws {
        store.aiStore = AIStore(noteStore: store, localClassifier: { _ in nil })
        let note = try XCTUnwrap(store.addNote(content: "Idées"))
        let result = await store.aiStore.routeQuestion("je pense donc je suis")
        XCTAssertEqual(store.lastRoute?.mode, .plain)
        XCTAssertEqual(result, .applied)
        XCTAssertEqual(content(of: note), "Idées")
        XCTAssertEqual(store.aiStatusMessage, "Ajouté à la Boîte de réception (note créée).")
    }

    /// Le serveur a échoué mais le modèle local a répondu : la raison est dite.
    func testServerFailureIsShownWhateverTheSource() {
        let decision = ModeDecision(mode: .math, source: .local, echec: "Accès refusé par le serveur de décision.")
        XCTAssertEqual(AIStore.message(for: decision, detail: "Conversion notée."),
                       "Mode MATH via modèle local — Conversion notée. (JEV : Accès refusé par le serveur de décision.)")
        XCTAssertEqual(NoteStore.routeSymbol(decision), "exclamationmark.triangle")
        XCTAssertEqual(NoteStore.routeSymbol(ModeDecision(mode: .math, source: .jev)), "sparkles")
        XCTAssertEqual(NoteStore.routeSymbol(ModeDecision(mode: .math, source: .local)), "text.magnifyingglass")
    }

    func testToastLastsLongEnoughToRead() {
        XCTAssertEqual(NoteStore.toastDuration(for: "Court.", failure: false), 4)
        XCTAssertEqual(NoteStore.toastDuration(for: "Court.", failure: true), 8)
        XCTAssertEqual(NoteStore.toastDuration(for: String(repeating: "a", count: 210), failure: false), 14)
    }

    // MARK: - Devises (ai-17), code (ai-19)

    /// Sans taux en cache, « 100 USD to EUR » est une conversion : la note
    /// attend les taux (« … ») et l'affiche dès leur arrivée. Aucune formule
    /// n'est demandée.
    func testCurrencyWithoutRateIsNotSentToTheDrafter() async throws {
        let slow = SlowDrafter()
        await slow.release.open()
        UserDefaults.standard.set(true, forKey: AISettingsKeys.formulaDraftEnabled)
        let rates = CurrencyRateService(persists: false)
        rates.fetcher = { _ in throw URLError(.notConnectedToInternet) }
        store.aiStore = AIStore(noteStore: store, converter: Converter(rateService: rates),
                                formulas: FormulaDraftFeature(onDevice: slow.drafter))
        let note = try XCTUnwrap(store.addNote(content: ""))
        let result = await store.aiStore.routeQuestion("100 USD to EUR")
        XCTAssertEqual(store.lastRoute?.mode, .math)
        XCTAssertEqual(result, .applied)
        XCTAssertEqual(content(of: note), "math: Calcul\n100 USD to EUR = …")
        XCTAssertEqual(slow.calls, 0)
        XCTAssertTrue(AIStore.looksLikeCurrencyConversion("$100 usd en eur"))
        XCTAssertFalse(AIStore.looksLikeCurrencyConversion("10 km to mi"))
    }

    /// « écris une fonction… » ne fait pas passer une note de texte en code.
    func testWriteCodeRequestLeavesATextNoteAlone() async throws {
        let note = try XCTUnwrap(store.addNote(content: "Idées"))
        let result = await store.aiStore.routeQuestion("écris une fonction python qui trie une liste")
        XCTAssertEqual(store.lastRoute?.mode, .code)
        XCTAssertEqual(result, .unchanged)
        XCTAssertEqual(content(of: note), "Idées")

        let converted = await store.aiStore.routeQuestion("passe cette note en code")
        XCTAssertEqual(store.lastRoute?.mode, .code)
        XCTAssertEqual(converted, .applied)
        XCTAssertEqual(content(of: note), "code\nIdées")
    }

    // MARK: - Dictée (ai-9, ai-A3)

    /// Fermer la barre pendant la dictée ne l'envoie pas ; une dictée finie, si.
    func testAbandonedDictationIsNotSubmitted() {
        XCTAssertTrue(AIStore.shouldSubmitDictation(isListening: false, draft: "minuteur 5 minutes", isRouting: false, cancelled: false))
        XCTAssertFalse(AIStore.shouldSubmitDictation(isListening: false, draft: "minuteur 5 minutes", isRouting: false, cancelled: true))
        XCTAssertFalse(AIStore.shouldSubmitDictation(isListening: true, draft: "minuteur", isRouting: false, cancelled: false))
        XCTAssertFalse(AIStore.shouldSubmitDictation(isListening: false, draft: "minuteur", isRouting: true, cancelled: false))
        XCTAssertFalse(AIStore.shouldSubmitDictation(isListening: false, draft: "  ", isRouting: false, cancelled: false))
    }

    #if os(macOS)
    /// Pas de micro, ou reconnaissance indisponible : le message le dit, sans
    /// renvoyer vers la Confidentialité, qui n'y peut rien (ai-15).
    func testDictationErrorsSayWhatHappened() {
        XCTAssertTrue(NoteListView.dictationMessage(.notAuthorized).contains("Confidentialité"))
        XCTAssertFalse(NoteListView.dictationMessage(.audioEngineFailedToStart).contains("Confidentialité"))
        XCTAssertTrue(NoteListView.dictationMessage(.audioEngineFailedToStart).contains("micro"))
        XCTAssertFalse(NoteListView.dictationMessage(.notAvailable).contains("Confidentialité"))
    }
    #endif

    // MARK: - Minuteur (ai-A1)

    func testHourAndMinutesWithoutUnit() {
        XCTAssertEqual(KeywordIntentRouter.parseTimerRequest("minuteur 1h30")?.totalSeconds, 5_400)
        XCTAssertEqual(KeywordIntentRouter.parseTimerRequest("timer 2 h 15")?.totalSeconds, 8_100)
        XCTAssertEqual(KeywordIntentRouter.parseTimerRequest("minuteur 1 h 30 min")?.totalSeconds, 5_400)
        XCTAssertEqual(KeywordIntentRouter.parseTimerRequest("minuteur 2h")?.totalSeconds, 7_200)
        XCTAssertEqual(KeywordIntentRouter.parseTimerRequest("minuteur 10 heures 5 minutes")?.totalSeconds, 36_300)
    }
}
