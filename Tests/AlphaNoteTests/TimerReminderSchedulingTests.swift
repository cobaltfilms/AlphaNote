import XCTest
import UserNotifications
@testable import AlphaNote

/// Centre de notifications factice : la liste des demandes en attente est
/// prise à l'appel, mais la réponse n'arrive qu'à `deliverReplies()`, comme
/// la réponse XPC du vrai centre, après les ajouts déjà envoyés.
private final class FakeReminderCenter: ReminderCenter {
    private(set) var pending: [String: UNNotificationRequest] = [:]
    private var replies: [() -> Void] = []
    var permission = true
    /// Lectures des demandes en attente : une par passe complète (rescheduleAll).
    private(set) var pendingQueries = 0

    func pendingIdentifiers(_ completion: @escaping ([String]) -> Void) {
        pendingQueries += 1
        let snapshot = Array(pending.keys)
        replies.append { completion(snapshot) }
    }

    func schedule(_ request: UNNotificationRequest) { pending[request.identifier] = request }
    func removePending(_ identifiers: [String]) { identifiers.forEach { pending[$0] = nil } }
    func askPermission(_ completion: @escaping (Bool) -> Void) { completion(permission) }

    func deliverReplies() {
        let waiting = replies
        replies = []
        waiting.forEach { $0() }
    }
}

@MainActor
final class TimerReminderSchedulingTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "alphanote-timer-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        TimerSession.lateFinishIsSilent = Self.platformLateFinishIsSilent
    }

    private static let platformLateFinishIsSilent = TimerSession.lateFinishIsSilent

    private func reminderNote(_ uuid: String, at stamp: String) -> Note {
        Note(uuid: uuid, content: "Dentiste\nrappel \(stamp) : notification, sonnerie")
    }

    private func futureStamp(days: Int) -> String {
        Reminders.formatter().string(from: Date().addingTimeInterval(TimeInterval(days) * 86_400))
    }

    // MARK: - Rappels (reminders-organizer-1, -2)

    /// Sauvegarder deux fois la même note ne doit pas effacer son rappel : le
    /// retrait demandé avant l'ajout arrivait après lui.
    func testSavingTwiceKeepsTheReminder() {
        let center = FakeReminderCenter()
        let scheduler = ReminderScheduler(center: center)
        let note = reminderNote("note-a", at: futureStamp(days: 2))

        scheduler.sync(note: note)
        center.deliverReplies()
        XCTAssertEqual(center.pending.count, 1)

        scheduler.sync(note: note) // une frappe ailleurs dans la note
        center.deliverReplies()
        XCTAssertEqual(center.pending.count, 1, "le rappel inchangé doit rester programmé")

        scheduler.rescheduleAll(notes: [note]) // lancement, synchro
        center.deliverReplies()
        XCTAssertEqual(center.pending.count, 1, "le rappel inchangé doit rester programmé après une synchro")
    }

    /// Un rappel déplacé remplace l'ancien ; un rappel retiré disparaît.
    func testMovedOrRemovedReminderIsUnscheduled() throws {
        let center = FakeReminderCenter()
        let scheduler = ReminderScheduler(center: center)
        let first = futureStamp(days: 2)
        let second = futureStamp(days: 3)
        scheduler.sync(note: reminderNote("note-a", at: first))
        center.deliverReplies()

        scheduler.sync(note: reminderNote("note-a", at: second))
        center.deliverReplies()
        XCTAssertEqual(Array(center.pending.keys), ["note-a|\(second)"])

        scheduler.sync(note: Note(uuid: "note-a", content: "Dentiste"))
        center.deliverReplies()
        XCTAssertTrue(center.pending.isEmpty)
    }

    /// iOS garde au plus 64 notifications en attente : seuls les rappels les
    /// plus proches sont programmés (la place restante est celle des
    /// minuteurs), et les suivants prennent la place de ceux qui ont sonné.
    func testOnlyTheNearestRemindersAreScheduledWhenTheSystemLimitsThem() {
        let center = FakeReminderCenter()
        let scheduler = ReminderScheduler(center: center, limit: 3)
        let stamps = (1...5).map { futureStamp(days: $0) }
        let lines = stamps.reversed().map { "rappel \($0) : notification" }.joined(separator: "\n")
        let note = Note(uuid: "agenda", content: "Agenda\n" + lines)
        let ids = stamps.map { "agenda|\($0)" }
        scheduler.rescheduleAll(notes: [note])
        center.deliverReplies()
        XCTAssertEqual(Set(center.pending.keys), Set(ids.prefix(3)))

        // Une sauvegarde de la note ne dépasse pas la limite.
        scheduler.sync(note: Note(uuid: "agenda", content: note.content + "\npain"))
        center.deliverReplies()
        XCTAssertEqual(Set(center.pending.keys), Set(ids.prefix(3)))

        // Les deux plus proches ont sonné : au retour dans l'app, les suivants prennent leur place.
        center.removePending(Array(ids.prefix(2)))
        scheduler.rescheduleAll(notes: [note], now: Date().addingTimeInterval(2 * 86_400 + 3_600))
        center.deliverReplies()
        XCTAssertEqual(Set(center.pending.keys), Set(ids.suffix(3)))

        // Sans limite (Mac) : tous.
        let mac = FakeReminderCenter()
        ReminderScheduler(center: mac, limit: nil).rescheduleAll(notes: [note])
        mac.deliverReplies()
        XCTAssertEqual(Set(mac.pending.keys), Set(ids))
    }

    /// Le choix des plus proches, seul (rappels simples).
    func testNearestRemindersSelection() {
        let now = Date()
        func entry(_ uuid: String, _ offsets: [TimeInterval]) -> ReminderScheduler.Entry {
            .init(uuid: uuid, title: "", reminders: offsets.map { Reminder(at: now.addingTimeInterval($0), kinds: [.notification]) },
                  archived: false)
        }
        let entries = [entry("c", [300]), entry("a", [100]), entry("b", [200])]
        func chosen(_ limit: Int?) -> Set<String> {
            Set(ReminderScheduler.plan(entries, now: now, limit: limit).chosen.map(\.noteUUID))
        }
        XCTAssertEqual(chosen(2), ["a", "b"])
        XCTAssertEqual(chosen(5), ["a", "b", "c"])
        XCTAssertEqual(chosen(nil), ["a", "b", "c"])
        let tie = ReminderScheduler.plan([entry("x", [60]), entry("w", [60])], now: now, limit: 1).chosen.map(\.noteUUID)
        XCTAssertEqual(tie, ["w"], "à égalité : l'ordre des identifiants")
    }

    /// Après une synchro, la note supprimée sur un autre appareil, ou dont le
    /// rappel y a été retiré, ne sonne plus ici.
    func testRescheduleAllRemovesRemindersOfNotesChangedElsewhere() {
        let center = FakeReminderCenter()
        let scheduler = ReminderScheduler(center: center)
        let kept = reminderNote("note-kept", at: futureStamp(days: 2))
        let deleted = reminderNote("note-deleted", at: futureStamp(days: 2))
        let edited = reminderNote("note-edited", at: futureStamp(days: 4))
        scheduler.rescheduleAll(notes: [kept, deleted, edited])
        center.deliverReplies()
        XCTAssertEqual(center.pending.count, 3)

        // Synchro : « note-deleted » a disparu, « note-edited » n'a plus sa ligne de rappel.
        scheduler.rescheduleAll(notes: [kept, Note(uuid: "note-edited", content: "Dentiste (annulé)")])
        center.deliverReplies()
        XCTAssertEqual(Set(center.pending.keys), ["note-kept|\(futureStamp(days: 2))"])
    }

    /// Une sauvegarde ou une synchro juste après l'heure d'un rappel ne retire
    /// pas sa notification, peut-être pas encore délivrée : seuls les rappels
    /// retirés du texte partent. Même règle qu'Android
    /// (ReminderSchedulerTest.aSyncJustAfterTheReminderTimeDoesNotCancelItsAlarm).
    func testASyncJustAfterTheReminderTimeKeepsItsNotification() {
        let center = FakeReminderCenter()
        let scheduler = ReminderScheduler(center: center)
        let justPast = Reminders.formatter().string(from: Date().addingTimeInterval(-60))
        let identifier = "note-a|\(justPast)"
        // Programmée avant l'heure, pas encore délivrée.
        center.schedule(UNNotificationRequest(identifier: identifier, content: UNMutableNotificationContent(), trigger: nil))

        scheduler.sync(note: reminderNote("note-a", at: justPast))
        center.deliverReplies()
        scheduler.rescheduleAll(notes: [reminderNote("note-a", at: justPast)])
        center.deliverReplies()
        XCTAssertEqual(Array(center.pending.keys), [identifier])

        scheduler.sync(note: Note(uuid: "note-a", content: "Dentiste"))
        center.deliverReplies()
        XCTAssertTrue(center.pending.isEmpty, "retiré du texte : il part")
    }

    /// Une note mise au coffre (ici ou sur un autre appareil, reçue par
    /// synchro) perd ses rappels : son titre, tiré de son texte, ne reste pas
    /// programmé pour l'écran verrouillé. Même scénario qu'Android
    /// (ReminderSchedulerTest.vaultNoteKeepsNoReminderOnTheLockScreen).
    func testVaultNoteKeepsNoReminderOnTheLockScreen() {
        // Mots affichés (réglage de la décision 7) : on vérifie que le titre ne reste pas.
        UserDefaults.standard.set(true, forKey: ReminderNotificationText.showWordsKey)
        defer { UserDefaults.standard.removeObject(forKey: ReminderNotificationText.showWordsKey) }
        let center = FakeReminderCenter()
        let scheduler = ReminderScheduler(center: center)
        let stamp = futureStamp(days: 2)
        scheduler.rescheduleAll(notes: [reminderNote("note-a", at: stamp)])
        center.deliverReplies()
        XCTAssertEqual(center.pending.values.map(\.content.title), ["Dentiste"])

        let vault = Note(uuid: "note-a", content: "vault\nDentiste\nrappel \(stamp) : notification, sonnerie")
        XCTAssertTrue(vault.isVault)
        scheduler.rescheduleAll(notes: [vault])
        center.deliverReplies()
        XCTAssertTrue(center.pending.isEmpty, "le texte d'une note du coffre ne s'affiche jamais")

        // Mise au coffre ici : la sauvegarde retire aussi le rappel.
        scheduler.sync(note: reminderNote("note-b", at: stamp))
        center.deliverReplies()
        scheduler.sync(note: Note(uuid: "note-b", content: "vault\nDentiste\nrappel \(stamp) : notification, sonnerie"))
        center.deliverReplies()
        XCTAssertTrue(center.pending.isEmpty)
    }

    // MARK: - Minuteurs (timer-1, timer-5, timer-A4, timer-A5, ios-app-5)

    private func runningSnapshot(_ mode: TimerSession.Mode, target: TimeInterval, startedAgo: TimeInterval,
                                 alarmTime: Int? = nil) -> TimerSession.Snapshot {
        TimerSession.Snapshot(mode: mode, state: .running, targetDuration: target, elapsed: 0,
                              runStartDate: Date().addingTimeInterval(-startedAgo), alarmTime: alarmTime)
    }

    private func store(_ snapshots: [String: TimerSession.Snapshot]) throws {
        defaults.set(try JSONEncoder().encode(snapshots), forKey: "timerSessionsV1")
    }

    /// Au lancement, un minuteur en marche reprend vie sans que sa note soit
    /// ouverte ; celui dont la fin est passée app fermée est signalé une fois.
    func testLaunchRestoresRunningTimersAndReportsMissedOnesOnce() throws {
        try store([
            "running": runningSnapshot(.countdown, target: 600, startedAgo: 60),
            "missed": runningSnapshot(.countdown, target: 300, startedAgo: 900),
            "alarm": runningSnapshot(.alarm, target: 3600, startedAgo: 10, alarmTime: 8 * 3600)
        ])
        let registry = TimerRegistry(defaults: defaults)

        let missed = registry.restoreAll(liveTimerNotes: ["running", "missed", "alarm"])
        XCTAssertEqual(missed.map(\.noteUUID), ["missed"])
        XCTAssertTrue(registry.hasLiveSession(noteUUID: "running"))
        XCTAssertTrue(registry.hasLiveSession(noteUUID: "alarm"))
        let running = registry.session(for: "running", defaultMode: .countdown, defaultSeconds: 600)
        XCTAssertEqual(running.state, .running)
        let late = registry.session(for: "missed", defaultMode: .countdown, defaultSeconds: 300)
        XCTAssertEqual(late.state, .finished)
        XCTAssertFalse(late.isSoundPlaying, "une fin passée app fermée ne sonne pas en boucle")
        XCTAssertEqual(registry.storedSnapshots()["missed"]?.state, .finished, "enregistrée terminée : signalée une seule fois")

        // Lancement suivant : rien de nouveau à signaler.
        let again = TimerRegistry(defaults: defaults)
        XCTAssertTrue(again.restoreAll(liveTimerNotes: ["running", "missed", "alarm"]).isEmpty)
        running.reset()
        registry.session(for: "alarm", defaultMode: .alarm, defaultSeconds: 8 * 3600).reset()
        again.discard(noteUUID: "running")
        again.discard(noteUUID: "alarm")
    }

    /// La note supprimée ou archivée ailleurs, ou qui n'est plus un minuteur,
    /// perd sa session au rechargement : rien ne sonne sans écran.
    func testReloadDiscardsSessionsOfNotesThatAreNoLongerTimers() throws {
        try store(["gone": runningSnapshot(.countdown, target: 600, startedAgo: 10)])
        let registry = TimerRegistry(defaults: defaults)
        registry.restoreAll(liveTimerNotes: ["gone"])
        XCTAssertEqual(registry.session(for: "gone", defaultMode: .countdown, defaultSeconds: 600).state, .running)

        registry.restoreAll(liveTimerNotes: [])
        XCTAssertFalse(registry.hasLiveSession(noteUUID: "gone"))
        XCTAssertNil(registry.storedSnapshots()["gone"])
    }

    /// Choisir une nouvelle durée après la fin prépare un nouveau tour.
    func testNewDurationAfterTheEndResetsTheTimer() throws {
        try store(["done": runningSnapshot(.countdown, target: 300, startedAgo: 900)])
        let registry = TimerRegistry(defaults: defaults)
        let session = registry.session(for: "done", defaultMode: .countdown, defaultSeconds: 300)
        XCTAssertEqual(session.state, .finished)

        session.setTargetDuration(600)
        XCTAssertEqual(session.state, .stopped)
        XCTAssertEqual(session.displayTime, "10:00")
        XCTAssertEqual(session.progress, 0)
    }

    /// Un minuteur à l'arrêt reprend le réglage changé dans la note (synchro) ;
    /// en marche, il garde le sien.
    func testStoppedTimerAdoptsTheNoteSetting() {
        let registry = TimerRegistry(defaults: defaults)
        let session = registry.session(for: "pasta", defaultMode: .countdown, defaultSeconds: 600)
        session.adoptNoteSetting(mode: .countdown, seconds: 1500)
        XCTAssertEqual(session.targetDuration, 1500)
        session.adoptNoteSetting(mode: .alarm, seconds: 7 * 3600 + 1800)
        XCTAssertEqual(session.mode, .alarm)
        XCTAssertEqual(session.alarmTime, 7 * 3600 + 1800)

        session.adoptNoteSetting(mode: .countdown, seconds: 300)
        session.start()
        session.adoptNoteSetting(mode: .countdown, seconds: 900)
        XCTAssertEqual(session.targetDuration, 300, "un minuteur en marche garde sa durée")
        session.reset()
    }

    /// Minuteur enregistré sans session vivante oublié (note supprimée,
    /// archivée ou changée de mode avant d'être rechargée) : iOS retire aussi
    /// sa notification de fin, sinon elle sonnerait quand même. Une session
    /// vivante le fait elle-même en s'arrêtant (onStateChange).
    func testForgettingAStoredTimerWithoutLiveSessionCancelsItsNotification() throws {
        var forgotten: [String] = []
        TimerSession.onForgotten = { forgotten.append($0) }
        defer { TimerSession.onForgotten = nil }
        try store([
            "gone": runningSnapshot(.countdown, target: 600, startedAgo: 10),
            "eggs": runningSnapshot(.countdown, target: 420, startedAgo: 10)
        ])
        let registry = TimerRegistry(defaults: defaults)
        registry.restoreAll(liveTimerNotes: ["eggs"])
        XCTAssertEqual(forgotten, ["gone"])
        XCTAssertTrue(registry.discard(noteUUID: "eggs"))
        XCTAssertEqual(forgotten, ["gone"], "session vivante : onStateChange s'en charge")

        try store(["tea": runningSnapshot(.countdown, target: 180, startedAgo: 10)])
        XCTAssertTrue(TimerRegistry(defaults: defaults).discard(noteUUID: "tea"))
        XCTAssertEqual(forgotten, ["gone", "tea"])
    }

    /// Fuseau horaire changé (voyage) : une alarme armée « à 7h » sonne à 7h
    /// à l'heure du lieu, pas après la durée calculée à l'armement ; que l'app
    /// tourne (NSSystemTimeZoneDidChange) ou qu'elle ait été fermée
    /// (rechargée au lancement). Même scénario qu'Android
    /// (TimerRegistryTest.armedAlarmFollowsATimeZoneChange).
    func testArmedAlarmFollowsATimeZoneChange() throws {
        let saved = NSTimeZone.default
        defer { NSTimeZone.default = saved }
        let brussels = try XCTUnwrap(TimeZone(identifier: "Europe/Brussels"))
        let london = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        func remaining(_ session: TimerSession) -> TimeInterval { session.targetDuration - session.elapsed }

        NSTimeZone.default = brussels
        let registry = TimerRegistry(defaults: defaults)
        registry.observeTimeZoneChanges()
        let alarm = registry.session(for: "wake", defaultMode: .alarm, defaultSeconds: 7 * 3600)
        alarm.arm(alarmTime: 7 * 3600)
        let countdown = registry.session(for: "pasta", defaultMode: .countdown, defaultSeconds: 600)
        countdown.start()
        XCTAssertEqual(remaining(alarm), TimerSession.secondsUntil(7 * 3600), accuracy: 2)

        NSTimeZone.default = london
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        XCTAssertEqual(remaining(alarm), TimerSession.secondsUntil(7 * 3600), accuracy: 2, "7h à Londres")
        XCTAssertEqual(remaining(countdown), 600, accuracy: 2, "un minuteur garde sa durée")

        alarm.reset()
        countdown.reset()

        // App fermée pendant le voyage retour : armée à Londres, recalée au lancement suivant.
        var londonCalendar = Calendar(identifier: .gregorian)
        londonCalendar.timeZone = london
        try store(["trip": runningSnapshot(.alarm, target: TimerSession.secondsUntil(7 * 3600, calendar: londonCalendar),
                                           startedAgo: 0, alarmTime: 7 * 3600)])
        NSTimeZone.default = brussels
        let relaunched = TimerRegistry(defaults: defaults)
        relaunched.restoreAll(liveTimerNotes: ["trip"])
        let restored = relaunched.session(for: "trip", defaultMode: .alarm, defaultSeconds: 7 * 3600)
        XCTAssertEqual(remaining(restored), TimerSession.secondsUntil(7 * 3600), accuracy: 2, "7h à Bruxelles")
        restored.reset()
    }

    #if os(macOS) // le minuteur strict (App Nap) n'existe que sur le Mac
    /// Mac : changer l'heure d'une alarme armée recale aussi le minuteur
    /// strict (celui que l'App Nap ne retarde pas), pas seulement l'affichage.
    /// Il visait l'ancienne heure : trop tard, ou trop tôt et plus rien ensuite.
    func testRetimingAnArmedAlarmMovesItsStrictDeadline() throws {
        let registry = TimerRegistry(defaults: defaults)
        let session = registry.session(for: "wake", defaultMode: .alarm, defaultSeconds: 7 * 3600)
        let hour = Calendar.current.component(.hour, from: Date())
        for (first, second) in [((hour + 3) % 24 * 3600, (hour + 5) % 24 * 3600), ((hour + 5) % 24 * 3600, (hour + 3) % 24 * 3600)] {
            session.arm(alarmTime: first)
            session.setAlarmTime(second)
            let deadline = try XCTUnwrap(session.deadlineDate)
            XCTAssertEqual(deadline.timeIntervalSinceNow, TimerSession.secondsUntil(second), accuracy: 2,
                           "\(TimerSession.clock(first)) → \(TimerSession.clock(second))")
        }
        session.reset()
        XCTAssertNil(session.deadlineDate)
    }
    #endif

    /// iOS : l'app reprend la main bien après la fin (suspendue) : la
    /// notification a déjà sonné, la session finit sans sonnerie en boucle.
    func testLateTickFinishesSilentlyWhenAskedTo() {
        TimerSession.lateFinishIsSilent = true
        let registry = TimerRegistry(defaults: defaults)
        let session = registry.session(for: "late", defaultMode: .countdown, defaultSeconds: 60)
        session.start()
        session.handleTick(now: Date().addingTimeInterval(20 * 60))
        XCTAssertEqual(session.state, .finished)
        XCTAssertFalse(session.isSoundPlaying)
        XCTAssertTrue(session.finishedLate)
        session.reset()
        XCTAssertFalse(session.finishedLate)
    }

    /// Archiver une note dont le minuteur tourne l'arrête, et le toast
    /// d'archivage le dit (un seul toast à la fois sur le Mac).
    func testArchiveToastSaysWhenTimersStop() {
        XCTAssertEqual(NoteStore.archivedToast(count: 1, stoppedTimers: 0), "Note archivée")
        XCTAssertEqual(NoteStore.archivedToast(count: 1, stoppedTimers: 1), "Note archivée — son minuteur est arrêté.")
        XCTAssertEqual(NoteStore.archivedToast(count: 3, stoppedTimers: 0), "3 note(s) archivée(s)")
        XCTAssertEqual(NoteStore.archivedToast(count: 3, stoppedTimers: 1), "3 note(s) archivée(s) — un minuteur arrêté")
        XCTAssertEqual(NoteStore.archivedToast(count: 3, stoppedTimers: 2), "3 note(s) archivée(s) — 2 minuteurs arrêtés")
    }
}

/// Archiver une note, en archiver plusieurs ou la sortir du mode minuteur
/// arrête son minuteur en marche (sinon il sonnerait sans écran pour
/// l'arrêter), et le dit (timer-5). NoteStore réel sur une base en mémoire,
/// avec le registre partagé qu'il utilise. Même scénario qu'Android
/// (TimerRegistryTest.archivingOrLeavingTimerModeStopsTheTimerAndSaysSo).
@MainActor
final class TimerStopTests: XCTestCase {
    private var store: NoteStore!
    private var started: [TimerSession] = []

    override func setUp() async throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        UserDefaults.standard.set(false, forKey: AISettingsKeys.enabled)
        store = NoteStore()
        store.loadNotes()
    }

    override func tearDown() async throws {
        // Rien ne doit rester en marche ni enregistré pour les tests suivants.
        for session in started { TimerRegistry.shared.discard(noteUUID: session.id) }
        started = []
    }

    /// Une note minuteur, telle que la liste la montre, et son minuteur lancé.
    private func runningTimerNote(_ setting: String = "countdown 10:00") throws -> (note: Note, session: TimerSession) {
        let created = try XCTUnwrap(store.addNote(content: "timer\n\(setting)"))
        let note = try XCTUnwrap(store.notes.first { $0.id == created.id })
        XCTAssertEqual(note.keyword, NoteMode.timer.rawValue)
        let parameters = store.timerParameters(for: note)
        let session = TimerRegistry.shared.session(for: note.uuid, defaultMode: parameters.mode, defaultSeconds: parameters.seconds)
        session.start()
        started.append(session)
        XCTAssertEqual(session.state, .running)
        return (note, session)
    }

    private func isGone(_ note: Note) -> Bool {
        !TimerRegistry.shared.hasLiveSession(noteUUID: note.uuid) && TimerRegistry.shared.storedSnapshots()[note.uuid] == nil
    }

    func testArchivingANoteStopsItsRunningTimer() throws {
        let (note, session) = try runningTimerNote()
        XCTAssertTrue(store.archiveNote(note), "le minuteur arrêté est rendu, pour le toast")
        XCTAssertEqual(session.state, .stopped)
        XCTAssertFalse(session.isSoundPlaying)
        XCTAssertTrue(isGone(note), "rien ne le relance au prochain lancement")
        XCTAssertEqual(NoteStore.archivedToast(count: 1, stoppedTimers: 1), "Note archivée — son minuteur est arrêté.")

        // Rechargement (synchro) : la note archivée ne fait pas revivre son minuteur.
        store.loadNotes()
        XCTAssertTrue(isGone(note))

        // Une note sans minuteur en marche : rien de plus à dire.
        let plain = try XCTUnwrap(store.addNote(content: "courses"))
        XCTAssertFalse(store.archiveNote(plain))
    }

    func testArchivingSeveralNotesStopsTheirTimers() throws {
        let pasta = try runningTimerNote()
        let wakeUp = try runningTimerNote("alarm 07:00")
        let plain = try XCTUnwrap(store.addNote(content: "courses"))
        let batch = [pasta.note, wakeUp.note, plain].compactMap { note in store.notes.first { $0.id == note.id } }
        XCTAssertEqual(batch.count, 3)

        let stopped = store.archiveNotes(batch)
        XCTAssertEqual(stopped, 2)
        XCTAssertEqual(pasta.session.state, .stopped)
        XCTAssertEqual(wakeUp.session.state, .stopped)
        XCTAssertTrue(isGone(pasta.note))
        XCTAssertTrue(isGone(wakeUp.note))
        XCTAssertEqual(NoteStore.archivedToast(count: batch.count, stoppedTimers: stopped), "3 note(s) archivée(s) — 2 minuteurs arrêtés")
    }

    #if os(macOS)
    /// Mac : un minuteur ou une alarme arrivé au bout app fermée n'a pas
    /// sonné : le toast dit qu'il s'est terminé (pas qu'il a sonné), une fois.
    func testTimerThatEndedWhileTheAppWasClosedIsToldOnce() throws {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        for (content, mode, said) in [("timer: Pâtes\ncountdown 10:00", TimerSession.Mode.countdown, "Le minuteur « Pâtes » s'est terminé"),
                                      ("timer: Réveil\nalarm 07:30", .alarm, "L'alarme « Réveil » s'est terminée")] {
            let created = try XCTUnwrap(store.addNote(content: content))
            let start = Date().addingTimeInterval(-20 * 60)
            var stored = TimerRegistry.shared.storedSnapshots()
            stored[created.uuid] = TimerSession.Snapshot(mode: mode, state: .running, targetDuration: 600, elapsed: 0, runStartDate: start)
            UserDefaults.standard.set(try JSONEncoder().encode(stored), forKey: "timerSessionsV1")
            defer { TimerRegistry.shared.discard(noteUUID: created.uuid) }

            store.loadNotes() // lancement
            XCTAssertEqual(store.toast?.text,
                           "\(said) à \(formatter.string(from: start.addingTimeInterval(600))) pendant qu'AlphaNote était fermée.")
            store.showToast("autre chose")
            store.loadNotes()
            XCTAssertEqual(store.toast?.text, "autre chose", "dit une seule fois")
        }
    }
    #else
    /// iPhone : la notification programmée au départ du minuteur (TimerNotifier)
    /// a sonné à l'heure de fin, même app fermée. Au lancement, le minuteur est
    /// montré terminé, sans sonner une seconde fois ni ajouter de toast.
    func testTimerThatEndedWhileTheAppWasClosedIsShownFinishedWithoutAToast() throws {
        for (content, mode) in [("timer: Pâtes\ncountdown 10:00", TimerSession.Mode.countdown),
                                ("timer: Réveil\nalarm 07:30", .alarm)] {
            let created = try XCTUnwrap(store.addNote(content: content))
            let start = Date().addingTimeInterval(-20 * 60)
            var stored = TimerRegistry.shared.storedSnapshots()
            stored[created.uuid] = TimerSession.Snapshot(mode: mode, state: .running, targetDuration: 600, elapsed: 0, runStartDate: start)
            UserDefaults.standard.set(try JSONEncoder().encode(stored), forKey: "timerSessionsV1")
            defer { TimerRegistry.shared.discard(noteUUID: created.uuid) }

            store.loadNotes() // lancement
            XCTAssertNil(store.toast, "la notification système l'a déjà dit")
            let session = TimerRegistry.shared.session(for: created.uuid, defaultMode: mode, defaultSeconds: 600)
            XCTAssertEqual(session.state, .finished)
            XCTAssertTrue(session.finishedLate, "terminé app fermée : pas de seconde bannière")
            XCTAssertFalse(session.isSoundPlaying, "ne sonne pas une seconde fois")
        }
    }
    #endif

    func testLeavingTimerModeStopsTheTimerAndSaysSo() throws {
        let kept = try runningTimerNote()
        store.setMode(.timer, for: kept.note)
        XCTAssertEqual(kept.session.state, .running, "toujours un minuteur : il continue")
        XCTAssertNil(store.toast)

        let (note, session) = try runningTimerNote()
        store.setMode(.list, for: try XCTUnwrap(store.notes.first { $0.id == note.id }))
        XCTAssertEqual(session.state, .stopped)
        XCTAssertTrue(isGone(note))
        XCTAssertEqual(store.toast?.text, "Minuteur arrêté : la note n'est plus en mode minuteur.")
    }
}

/// Une lecture de la base en échec n'est pas une base vide : rien n'arrête
/// les minuteurs en marche ni ne retire les rappels programmés. Android rend
/// déjà la main sur une erreur de lecture (TimerRegistry.reconcile,
/// ReminderScheduler.rescheduleAll).
@MainActor
final class UnreadableDatabaseTests: XCTestCase {
    private var started: [TimerSession] = []

    override func setUp() async throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        UserDefaults.standard.set(false, forKey: AISettingsKeys.enabled)
    }

    override func tearDown() async throws {
        for session in started { TimerRegistry.shared.discard(noteUUID: session.id) }
        started = []
        // Une base neuve pour les tests suivants.
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
    }

    /// La table illisible, comme une base abîmée ou verrouillée.
    private func breakTheDatabase() throws {
        try DatabaseManager.shared.getDBQueue().write { try $0.execute(sql: "DROP TABLE note") }
    }

    func testUnreadableDatabaseDoesNotStopRunningTimers() throws {
        let store = NoteStore()
        store.loadNotes()
        let created = try XCTUnwrap(store.addNote(content: "timer\ncountdown 10:00"))
        let session = TimerRegistry.shared.session(for: created.uuid, defaultMode: .countdown, defaultSeconds: 600)
        session.start()
        started.append(session)

        try breakTheDatabase()
        store.loadNotes() // synchro
        XCTAssertEqual(session.state, .running)
        XCTAssertTrue(TimerRegistry.shared.hasLiveSession(noteUUID: created.uuid))
        XCTAssertEqual(TimerRegistry.shared.storedSnapshots()[created.uuid]?.state, .running)
    }

    func testUnreadableDatabaseKeepsTheScheduledReminders() throws {
        let center = FakeReminderCenter()
        let scheduler = ReminderScheduler(center: center)
        let stamp = Reminders.formatter().string(from: Date().addingTimeInterval(2 * 86_400))
        scheduler.rescheduleAll(notes: [Note(uuid: "note-a", content: "Dentiste\nrappel \(stamp) : notification")])
        center.deliverReplies()
        XCTAssertEqual(center.pending.count, 1)

        try breakTheDatabase()
        scheduler.rescheduleAll() // lancement, synchro
        center.deliverReplies()
        XCTAssertEqual(Array(center.pending.keys), ["note-a|\(stamp)"])
    }
}

/// Retour dans l'app (iOS) puis synchro : la passe complète des rappels lit et
/// analyse toutes les notes sur le fil principal. Elle ne se refait que si la
/// base a changé, si le fuseau a changé, ou si un rappel programmé a sonné
/// alors que d'autres attendaient leur place (les 50 plus proches) (w5-p2).
@MainActor
final class ReminderPassTests: XCTestCase {
    override func setUp() async throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
    }

    override func tearDown() async throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
    }

    private func stamp(days: Double) -> String {
        Reminders.formatter().string(from: Date().addingTimeInterval(days * 86_400))
    }

    func testANewPassRunsOnlyWhenTheNotesChanged() {
        let center = FakeReminderCenter()
        let scheduler = ReminderScheduler(center: center)
        let note = Note.create(Note(content: "Dentiste\nrappel \(stamp(days: 2)) : notification"))
        scheduler.rescheduleAll() // lancement
        center.deliverReplies()
        XCTAssertEqual(center.pendingQueries, 1)
        XCTAssertEqual(center.pending.count, 1)

        // Retour dans l'app, puis la synchro qui ne reçoit rien : aucune relecture.
        XCTAssertFalse(scheduler.rescheduleIfNeeded())
        XCTAssertFalse(scheduler.rescheduleIfNeeded())
        XCTAssertEqual(center.pendingQueries, 1)

        // Une note reçue (ou écrite ici) : la passe suivante a lieu, une fois.
        var moved = note
        moved.content = "Dentiste\nrappel \(stamp(days: 3)) : notification"
        Note.update(moved)
        XCTAssertTrue(scheduler.rescheduleIfNeeded())
        center.deliverReplies()
        XCTAssertEqual(Array(center.pending.keys), ["\(note.uuid)|\(stamp(days: 3))"])
        XCTAssertFalse(scheduler.rescheduleIfNeeded())
        XCTAssertEqual(center.pendingQueries, 2)
    }

    /// La fin de synchro est annoncée plusieurs fois (notes reçues, fin, pièces
    /// jointes) : sans changement de la base, aucune de ces annonces ne relit tout.
    func testSyncAnnouncementsWithoutChangesDoNotRereadEveryNote() async {
        let center = FakeReminderCenter()
        let scheduler = ReminderScheduler(center: center)
        _ = Note.create(Note(content: "Dentiste\nrappel \(stamp(days: 2)) : notification"))
        scheduler.start(takingDelegation: false)
        XCTAssertEqual(center.pendingQueries, 1)
        for _ in 0..<3 { NotificationCenter.default.post(name: .alphaNoteDidSync, object: nil) }
        for _ in 0..<5 { await Task.yield() }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(center.pendingQueries, 1)
    }

    /// Les 50 plus proches : quand un rappel programmé a sonné et que d'autres
    /// attendent, le retour dans l'app leur fait place, sans autre changement.
    func testTheNextRemindersTakeTheirPlaceOnceAnEarlierOneRang() {
        let center = FakeReminderCenter()
        let scheduler = ReminderScheduler(center: center, limit: 3)
        let stamps = (1...5).map { stamp(days: Double($0)) }
        let note = Note.create(Note(content: "Agenda\n" + stamps.map { "rappel \($0) : notification" }.joined(separator: "\n")))
        let ids = stamps.map { "\(note.uuid)|\($0)" }
        scheduler.rescheduleAll()
        center.deliverReplies()
        XCTAssertEqual(Set(center.pending.keys), Set(ids.prefix(3)))

        XCTAssertFalse(scheduler.rescheduleIfNeeded(now: Date().addingTimeInterval(3_600)), "rien n'a sonné")
        center.removePending([ids[0]]) // délivré
        XCTAssertTrue(scheduler.rescheduleIfNeeded(now: Date().addingTimeInterval(86_400 + 3_600)))
        center.deliverReplies()
        XCTAssertEqual(Set(center.pending.keys), Set(ids[1...3]))
    }

    /// Sans aucun rappel en attente de place, le temps qui passe ne relance rien.
    func testTimePassingAloneRunsNoPassWhenEveryReminderIsScheduled() {
        let center = FakeReminderCenter()
        let scheduler = ReminderScheduler(center: center, limit: 3)
        _ = Note.create(Note(content: "Dentiste\nrappel \(stamp(days: 1)) : notification"))
        scheduler.rescheduleAll()
        center.deliverReplies()
        XCTAssertFalse(scheduler.rescheduleIfNeeded(now: Date().addingTimeInterval(2 * 86_400)))
    }
}
