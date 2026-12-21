import XCTest
import UserNotifications
@testable import AlphaNote

/// Barre ⌘K, lot B (rappels) : l'app demande quand l'heure manque
/// (décision 8), « dans 20 minutes … » fait un rappel avec les mots, type
/// par défaut sonnerie + vibration + notification, et les mots ne vont sur
/// l'écran verrouillé que si le réglage le permet (décision 7). Base en
/// mémoire, aucun modèle réel, aucune notification système (pas d'app .app).
@MainActor
final class ReminderBarTests: XCTestCase {
    private var store: NoteStore!

    override func setUp() async throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        UserDefaults.standard.set(false, forKey: AISettingsKeys.enabled)
        UserDefaults.standard.removeObject(forKey: AISettingsKeys.sendUnrecognisedToJEV)
        UserDefaults.standard.removeObject(forKey: ReminderNotificationText.showWordsKey)
        store = NoteStore()
        store.loadNotes()
        store.aiStore = AIStore(noteStore: store, localClassifier: { _ in nil })
    }

    private var savedScheduler: ReminderScheduler!

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: ReminderNotificationText.showWordsKey)
        if let savedScheduler { ReminderScheduler.shared = savedScheduler }
    }

    /// Un planificateur à faux centre : ce que la barre programme et désarme.
    private func recordScheduling() -> RecordingCenter {
        let center = RecordingCenter()
        savedScheduler = ReminderScheduler.shared
        ReminderScheduler.shared = ReminderScheduler(center: center, limit: nil)
        return center
    }

    private var reminderNotes: [Note] {
        Note.fetchAll().filter { !Reminders.parse($0.content).isEmpty }
    }

    private var inboxes: [Note] {
        Note.fetchAll().filter { $0.effectiveTitle == AIStore.inboxTitle }
    }

    // MARK: - L'app demande (décision 8)

    /// « rappelle-moi d'appeler Marc demain » : rien n'est écrit, ni rappel
    /// ni Boîte de réception ; la question propose des heures et « Autre heure… ».
    func testMissingTimeAsksAndWritesNothing() async throws {
        let origin = try XCTUnwrap(store.addNote(content: "Idées"))
        let before = Note.fetchAll().count
        let result = await store.routeQuestion("rappelle-moi d'appeler Marc demain")
        XCTAssertEqual(result, .asking)
        XCTAssertEqual(Note.fetchAll().count, before, "rien n'est créé avant le choix")
        XCTAssertTrue(inboxes.isEmpty)
        XCTAssertNil(store.toast, "pas de message : la question s'affiche")
        let choice = try XCTUnwrap(store.reminderChoice)
        XCTAssertEqual(choice.ask.text, "Appeler Marc")
        XCTAssertEqual(choice.ask.kind, .time)
        XCTAssertEqual(choice.ask.options.count, 3)
        XCTAssertNotNil(choice.ask.other)
        XCTAssertEqual(choice.originNoteID, origin.id)
    }

    /// Un choix crée le rappel (note « Appeler Marc » + ligne de rappel, type
    /// par défaut), annulable comme toute action de la barre.
    func testChoosingCreatesTheReminderAndCanBeUndone() async throws {
        let origin = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("rappelle-moi d'appeler Marc demain")
        let choice = try XCTUnwrap(store.reminderChoice)
        let chosen = choice.ask.options[1]
        let result = await store.chooseReminderTime(chosen, expected: choice.id)
        XCTAssertEqual(result, .applied)
        XCTAssertNil(store.reminderChoice)
        let created = try XCTUnwrap(reminderNotes.first)
        XCTAssertEqual(created.content, "Appeler Marc\n" + Reminders.line(at: chosen, kinds: [.notification, .sonnerie, .vibration]))
        XCTAssertEqual(Reminders.parse(created.content).first?.kinds, [.notification, .sonnerie, .vibration])
        XCTAssertEqual(store.toast?.actions, [.undoBarAction(try XCTUnwrap(store.aiStore.lastAction?.id))])
        store.undoBarAction()
        XCTAssertTrue(reminderNotes.isEmpty)
        XCTAssertEqual(store.currentNote?.id, origin.id)
    }

    /// Annuler un rappel choisi le désarme : sa notification en attente part.
    func testUndoOfAChosenReminderDisarmsIt() async throws {
        let center = recordScheduling()
        _ = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("rappelle-moi d'appeler Marc demain")
        let choice = try XCTUnwrap(store.reminderChoice)
        await store.chooseReminderTime(choice.ask.options[0], expected: choice.id)
        let created = try XCTUnwrap(reminderNotes.first)
        let identifier = created.uuid + "|" + Reminders.formatter().string(from: choice.ask.options[0])
        XCTAssertEqual(center.scheduled.map(\.identifier), [identifier])
        store.undoBarAction()
        XCTAssertTrue(reminderNotes.isEmpty)
        XCTAssertEqual(center.scheduled.map(\.identifier), [], "le rappel annulé ne sonne plus")
    }

    /// Une heure passée pendant que la question attendait : refusée, la question reste.
    func testPassedChoiceKeepsTheQuestion() async throws {
        _ = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("rappel demain : acheter du pain")
        let choice = try XCTUnwrap(store.reminderChoice)
        let result = await store.chooseReminderTime(Date().addingTimeInterval(-5), expected: choice.id)
        XCTAssertEqual(result, .unchanged)
        XCTAssertEqual(store.reminderChoice?.id, choice.id)
        XCTAssertTrue(store.toast?.text.contains("choisis-en une autre") == true, store.toast?.text ?? "")
        XCTAssertTrue(reminderNotes.isEmpty)
    }

    /// Notes rechargées sans la note d'origine (supprimée ailleurs, autre base) : la question disparaît.
    func testQuestionDisappearsWhenItsNoteIsGone() async throws {
        let origin = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("rappel demain : acheter du pain")
        XCTAssertNotNil(store.reminderChoice)
        store.loadNotes()
        XCTAssertNotNil(store.reminderChoice, "la note est toujours là")
        store.deleteNote(try XCTUnwrap(store.notes.first { $0.id == origin.id }))
        store.loadNotes()
        XCTAssertNil(store.reminderChoice)
    }

    /// Minuteur et alarme (iPhone, app suspendue) : le titre de la note seulement si le réglage le permet.
    func testTimerNotificationFollowsTheSetting() {
        XCTAssertEqual(ReminderNotificationText.timerBody(noteTitle: "Œufs"), "AlphaNote")
        XCTAssertEqual(ReminderNotificationText.timerBody(noteTitle: "Œufs", showWords: true), "Œufs")
        XCTAssertEqual(ReminderNotificationText.timerBody(noteTitle: "  ", showWords: true), "AlphaNote")
        XCTAssertEqual(ReminderNotificationText.timerBody(noteTitle: nil, showWords: true), "AlphaNote")
    }

    /// Échap / Annuler : rien n'est créé ; un vieux bouton ne crée rien non plus.
    func testDismissingCreatesNothing() async throws {
        _ = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("rappel demain : acheter du pain")
        let choice = try XCTUnwrap(store.reminderChoice)
        store.dismissReminderChoice()
        XCTAssertNil(store.reminderChoice)
        let result = await store.chooseReminderTime(choice.ask.options[0], expected: choice.id)
        XCTAssertEqual(result, .cancelled)
        XCTAssertTrue(reminderNotes.isEmpty)
        XCTAssertNil(store.aiStore.lastAction)
    }

    /// Une nouvelle demande remplace la question ; le bouton de l'ancienne ne fait rien.
    func testNewRequestReplacesTheQuestion() async throws {
        _ = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("rappel demain : acheter du pain")
        let old = try XCTUnwrap(store.reminderChoice)
        await store.routeQuestion("rappelle-moi d'appeler Marc ce soir")
        let current = try XCTUnwrap(store.reminderChoice)
        XCTAssertNotEqual(old.id, current.id)
        XCTAssertEqual(current.ask.text, "Appeler Marc")
        let stale = await store.chooseReminderTime(old.ask.options[0], expected: old.id)
        XCTAssertEqual(stale, .cancelled)
        XCTAssertTrue(reminderNotes.isEmpty)
    }

    /// « Autre heure… » : une heure passée n'écrit rien (la question reste).
    func testPastTimeIsRefused() async throws {
        _ = try XCTUnwrap(store.addNote(content: "Idées"))
        await store.routeQuestion("rappel demain : acheter du pain")
        let choice = try XCTUnwrap(store.reminderChoice)
        let result = await store.chooseReminderTime(Date().addingTimeInterval(-60), expected: choice.id)
        XCTAssertEqual(result, .unchanged)
        XCTAssertTrue(reminderNotes.isEmpty)
    }

    /// L'heure dite ne pose aucune question.
    func testExplicitTimeAsksNothing() async throws {
        _ = try XCTUnwrap(store.addNote(content: "Idées"))
        let result = await store.routeQuestion("rappel le 24 décembre 2030 à 18h : acheter du pain")
        XCTAssertEqual(result, .applied)
        XCTAssertNil(store.reminderChoice)
        XCTAssertEqual(reminderNotes.count, 1)
    }

    // MARK: - « dans 20 minutes … »

    /// Avant : dans la Boîte de réception. Maintenant un rappel avec les mots,
    /// dans une note dont la première ligne est la tâche.
    func testDurationMakesAReminderWithTheWords() async throws {
        _ = try XCTUnwrap(store.addNote(content: "Idées"))
        let start = Date()
        let result = await store.routeQuestion("dans 20 minutes sortir le linge")
        XCTAssertEqual(result, .applied)
        XCTAssertTrue(inboxes.isEmpty)
        let note = try XCTUnwrap(reminderNotes.first)
        XCTAssertEqual(note.effectiveTitle, "Sortir le linge")
        let at = try XCTUnwrap(Reminders.parse(note.content).first?.at)
        XCTAssertGreaterThanOrEqual(at.timeIntervalSince(start), 20 * 60 - 60)
        XCTAssertLessThanOrEqual(at.timeIntervalSince(start), 21 * 60 + 5)
    }

    // MARK: - Texte de la notification (décision 7)

    private struct NotificationCase: Decodable {
        let words: String
        let at: String
        let showWords: Bool
        let title: String
        let body: String
    }

    /// Mêmes textes qu'Android : docs/vectors/reminder-notifications.json.
    func testNotificationTextVectors() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/vectors/reminder-notifications.json")
        struct Root: Decodable { let cases: [NotificationCase] }
        let cases = try JSONDecoder().decode(Root.self, from: Data(contentsOf: url)).cases
        XCTAssertGreaterThanOrEqual(cases.count, 4)
        let formatter = Reminders.formatter()
        for item in cases {
            let at = try XCTUnwrap(formatter.date(from: item.at))
            let text = ReminderNotificationText.content(words: item.words, at: at, showWords: item.showWords)
            XCTAssertEqual(text.title, item.title, item.words)
            XCTAssertEqual(text.body, item.body, item.words)
            // Le contenu programmé est le même.
            let content = ReminderScheduler.notificationContent(words: item.words, reminder: Reminder(at: at, kinds: [.notification]),
                                                                 showWords: item.showWords)
            XCTAssertEqual(content.title, item.title, item.words)
            XCTAssertEqual(content.body, item.body, item.words)
        }
    }

    /// Désactivé par défaut : sans réglage, ni les mots ni le titre de la note.
    func testWordsAreHiddenByDefault() throws {
        XCTAssertFalse(ReminderNotificationText.showsWords)
        let at = try XCTUnwrap(Reminders.formatter().date(from: "2026-12-21 09:00"))
        let content = ReminderScheduler.notificationContent(words: "Appeler Marc", reminder: Reminder(at: at, kinds: [.notification, .sonnerie]))
        XCTAssertEqual(content.title, "Rappel AlphaNote")
        XCTAssertFalse(content.body.contains("Marc"))
        UserDefaults.standard.set(true, forKey: ReminderNotificationText.showWordsKey)
        XCTAssertEqual(ReminderScheduler.notificationContent(words: "Appeler Marc", reminder: Reminder(at: at, kinds: [.notification])).title,
                       "Appeler Marc")
    }

    /// Un rappel programmé par un faux centre porte le texte choisi par le réglage.
    func testScheduledRequestFollowsTheSetting() throws {
        let center = RecordingCenter()
        let scheduler = ReminderScheduler(center: center, limit: nil)
        let at = Date().addingTimeInterval(3600)
        let content = "Appeler Marc\n" + Reminders.line(at: at, kinds: ReminderRequest.defaultKinds)
        scheduler.sync(noteUUID: "u1", title: "Appeler Marc", content: content, isVault: false)
        XCTAssertEqual(center.scheduled.last?.content.title, "Rappel AlphaNote")
        UserDefaults.standard.set(true, forKey: ReminderNotificationText.showWordsKey)
        scheduler.sync(noteUUID: "u1", title: "Appeler Marc", content: content, isVault: false)
        XCTAssertEqual(center.scheduled.last?.content.title, "Appeler Marc")
        // Une note du coffre n'a jamais de rappel, réglage ou pas.
        let count = center.scheduled.count
        scheduler.sync(noteUUID: "u2", title: "secret", content: content, isVault: true)
        XCTAssertEqual(center.scheduled.count, count)
    }
}

/// Faux centre de notifications : garde les demandes programmées.
private final class RecordingCenter: ReminderCenter {
    var scheduled: [UNNotificationRequest] = []
    func pendingIdentifiers(_ completion: @escaping ([String]) -> Void) { completion(scheduled.map(\.identifier)) }
    func schedule(_ request: UNNotificationRequest) { scheduled.append(request) }
    func removePending(_ identifiers: [String]) { scheduled.removeAll { identifiers.contains($0.identifier) } }
    func askPermission(_ completion: @escaping (Bool) -> Void) { completion(true) }
}
