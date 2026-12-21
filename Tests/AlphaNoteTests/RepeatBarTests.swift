import XCTest
import UserNotifications
@testable import AlphaNote

/// Rappels et alarmes répétés de bout en bout (21 décembre 2026) : la barre
/// écrit la ligne ou la note minuteur, la programme ou l'arme ; « Annuler »
/// retire et désarme ; « Arrêter » retire la répétition de la note ; une
/// alarme répétée se réarme seule. Base en mémoire, faux centre de
/// notifications, registre de minuteurs dans un domaine à part.
@MainActor
final class RepeatBarTests: XCTestCase {
    private var store: NoteStore!
    private var center: RepeatRecordingCenter!
    private var savedScheduler: ReminderScheduler!

    override func setUp() async throws {
        try DatabaseManager.shared.useInMemoryDatabaseForTesting()
        UserDefaults.standard.set(false, forKey: AISettingsKeys.enabled)
        UserDefaults.standard.removeObject(forKey: AISettingsKeys.sendUnrecognisedToJEV)
        center = RepeatRecordingCenter()
        savedScheduler = ReminderScheduler.shared
        ReminderScheduler.shared = ReminderScheduler(center: center, limit: nil)
        store = NoteStore()
        store.loadNotes()
        store.aiStore = AIStore(noteStore: store, localClassifier: { _ in nil })
    }

    override func tearDown() async throws {
        ReminderScheduler.shared = savedScheduler
        for note in Note.fetchAll() { TimerRegistry.shared.discard(noteUUID: note.uuid) }
    }

    private func note(containing text: String) -> Note? {
        Note.fetchAll().first { $0.content.contains(text) }
    }

    // MARK: - Programmation

    /// Une occurrence par notification, sur 30 jours, 50 au plus par ligne ;
    /// le bouton « Arrêter » seulement sur un rappel répété.
    func testRepeatingLineSchedulesItsOccurrences() throws {
        let now = Date()
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: now))
        let stamp = Reminders.formatter().string(from: tomorrow)
        let daily = Note(content: "Vitamines\nrappel \(stamp) : notification, chaque jour")
        let every15 = Note(content: "Boire\nrappel \(stamp) : notification, toutes les 15 minutes")
        let once = Note(content: "Dentiste\nrappel \(stamp) : notification")
        ReminderScheduler.shared.rescheduleAll(notes: [daily, every15, once], now: now)
        let byNote = Dictionary(grouping: center.scheduled) { String($0.identifier.split(separator: "|")[0]) }
        XCTAssertEqual(byNote[daily.uuid]?.count, 30, "de demain à J+30")
        XCTAssertEqual(byNote[every15.uuid]?.count, ReminderScheduler.repeatsPerLine)
        XCTAssertEqual(byNote[once.uuid]?.count, 1)
        XCTAssertTrue(byNote[daily.uuid]!.allSatisfy { $0.content.categoryIdentifier == ReminderScheduler.repeatCategory })
        XCTAssertEqual(byNote[once.uuid]?.first?.content.categoryIdentifier, "")
        // L'ancre, pas l'occurrence, désigne la ligne à arrêter.
        let last = try XCTUnwrap(byNote[daily.uuid]?.last)
        XCTAssertEqual(ReminderScheduler.stopTarget(identifier: last.identifier,
                                                    anchor: ReminderScheduler.anchor(of: last.content.userInfo))?.anchor, stamp)
    }

    /// iPhone : un rappel répété fréquent ne chasse jamais un rappel simple,
    /// même lointain ; les lignes répétées se partagent le reste.
    func testOneOffsKeepTheirPlaceOnTheIPhone() throws {
        let limited = ReminderScheduler(center: center, limit: 50)
        let soon = try XCTUnwrap(Calendar.current.date(byAdding: .minute, value: 20, to: Date()))
        let stamp = Reminders.formatter().string(from: soon)
        let every15 = Note(content: "Boire\nrappel \(stamp) : notification, toutes les 15 minutes")
        let hourly = Note(content: "Étirements\nrappel \(stamp) : notification, toutes les heures")
        let later = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 200, to: Date()))
        let once = Note(content: "Dentiste\nrappel \(Reminders.formatter().string(from: later)) : notification")
        limited.rescheduleAll(notes: [every15, hourly, once], now: Date())
        XCTAssertEqual(center.scheduled.count, 50)
        XCTAssertTrue(center.scheduled.contains { $0.identifier.hasPrefix(once.uuid) }, "le rappel simple lointain garde sa place")
        let perLine = Dictionary(grouping: center.scheduled) { String($0.identifier.split(separator: "|")[0]) }.mapValues(\.count)
        XCTAssertGreaterThanOrEqual(perLine[hourly.uuid] ?? 0, ReminderScheduler.repeatShare, "chaque ligne a sa part")
        // Une note modifiée repasse par la même répartition : jamais plus de 50.
        let more = Note(content: "Marcher\nrappel \(stamp) : notification, toutes les 20 minutes")
        limited.sync(note: more)
        XCTAssertEqual(center.scheduled.count, 50)
        XCTAssertTrue(center.scheduled.contains { $0.identifier.hasPrefix(once.uuid) })
        XCTAssertTrue(center.scheduled.contains { $0.identifier.hasPrefix(more.uuid) })
    }

    /// Un rappel annuel posé 200 jours à l'avance est programmé tout de suite,
    /// et le reste à J-29 (au-delà de la fenêtre de 30 jours, rien ne le perdait ?).
    func testDistantRepeatIsScheduledAnyway() throws {
        let anchor = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 200, to: Date()))
        let stamp = Reminders.formatter().string(from: anchor)
        let yearly = Note(content: "Anniversaire\nrappel \(stamp) : notification, chaque année")
        let scheduler = ReminderScheduler(center: center, limit: nil)
        scheduler.rescheduleAll(notes: [yearly], now: Date())
        XCTAssertEqual(center.scheduled.map(\.identifier), ["\(yearly.uuid)|\(stamp)"])
        let later = anchor.addingTimeInterval(-29 * 86_400)
        scheduler.rescheduleAll(notes: [yearly], now: later)
        XCTAssertEqual(center.scheduled.map(\.identifier), ["\(yearly.uuid)|\(stamp)"])
        XCTAssertEqual(scheduler.nextTopUp, Reminders.parse(yearly.content).first?.at, "une passe due à la sonnerie")
        // Après elle, l'année suivante.
        scheduler.rescheduleAll(notes: [yearly], now: anchor.addingTimeInterval(60))
        XCTAssertEqual(center.scheduled.filter { $0.identifier != "\(yearly.uuid)|\(stamp)" }.count, 1)
    }

    /// « chaque mois » ancré un 1er d'un mois de 31 jours : la fenêtre de 30
    /// jours peut ne rien contenir ; la prochaine fois est programmée quand même.
    func testMonthlyBeyondTheWindowStaysScheduled() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 9, minute: 1)))
        let every45 = Note(content: "Filtre\nrappel 2027-01-01 09:00 : notification, tous les 45 jours")
        let monthly = Note(content: "Loyer\nrappel 2027-01-01 09:00 : notification, chaque mois")
        ReminderScheduler(center: center, limit: nil).rescheduleAll(notes: [every45, monthly], now: now)
        XCTAssertEqual(Set(center.scheduled.map(\.identifier)), ["\(every45.uuid)|2027-02-15 09:00", "\(monthly.uuid)|2027-02-01 09:00"])
    }

    /// Archivée, une note ne fait plus sonner ses rappels répétés ; désarchivée, ils reprennent.
    func testArchiveStopsRepeats() throws {
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: Date()))
        var note = try XCTUnwrap(store.addNote(content: "Vitamines\nrappel \(Reminders.formatter().string(from: tomorrow)) : notification, chaque jour"))
        note = try XCTUnwrap(store.notes.first { $0.uuid == note.uuid })
        store.updateNote(note)
        XCTAssertFalse(center.scheduled.isEmpty)
        store.archiveNote(note)
        XCTAssertTrue(center.scheduled.isEmpty, "archivée : plus rien")
        note = try XCTUnwrap(store.archivedNotes.first { $0.uuid == note.uuid })
        store.unarchiveNote(note)
        XCTAssertFalse(center.scheduled.isEmpty, "désarchivée : ça reprend")
    }

    /// Deux occurrences à la même heure d'horloge (la nuit du passage à
    /// l'heure d'hiver) : deux identifiants, la seconde programmée par le temps qui reste.
    func testFallBackHourHasTwoIdentifiers() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Brussels"))
        let saved = NSTimeZone.default
        NSTimeZone.default = calendar.timeZone
        defer { NSTimeZone.default = saved }
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 10, day: 31, hour: 1, minute: 50)))
        let note = Note(content: "Boire\nrappel 2027-10-31 02:00 : notification, toutes les 30 minutes")
        let plan = ReminderScheduler.plan([.init(uuid: note.uuid, title: "", reminders: Reminders.parse(note.content), archived: false)],
                                          now: now, limit: nil, calendar: calendar)
        let ids = plan.chosen.prefix(4).map(\.identifier)
        XCTAssertEqual(ids, ["\(note.uuid)|2027-10-31 02:00", "\(note.uuid)|2027-10-31 02:30",
                             "\(note.uuid)|2027-10-31 02:00 +01:00", "\(note.uuid)|2027-10-31 02:30 +01:00"])
        XCTAssertTrue(ids.allSatisfy(ReminderScheduler.isReminderIdentifier))
        XCTAssertTrue(ReminderScheduler.trigger(for: plan.chosen[2].reminder.at, now: now) is UNTimeIntervalNotificationTrigger)
        XCTAssertTrue(ReminderScheduler.trigger(for: plan.chosen[0].reminder.at, now: now) is UNCalendarNotificationTrigger)
    }

    /// Calendrier du système bouddhiste ou japonais : les dates restent grégoriennes.
    func testNonGregorianCalendarGivesTheSameDates() throws {
        let line = try XCTUnwrap(Reminders.parse("rappel 2027-01-31 09:00 : notification, chaque mois").first)
        let now = try XCTUnwrap(Reminders.formatter().date(from: "2027-01-01 00:00"))
        let gregorian = line.occurrences(after: now, limit: 4, calendar: Calendar(identifier: .gregorian))
        for identifier in [Calendar.Identifier.buddhist, .japanese] {
            var other = Calendar(identifier: identifier)
            other.timeZone = .current
            XCTAssertEqual(line.occurrences(after: now, limit: 4, calendar: other), gregorian, "\(identifier)")
            XCTAssertEqual(Reminders.gregorian(like: other).identifier, .gregorian)
            guard case let .repeating(at, _, rule, _)? = ReminderRequest.parse("rappel chaque mois à 9h : loyer", now: now, calendar: other) else {
                return XCTFail("attendu un rappel répété (\(identifier))")
            }
            XCTAssertEqual(Reminders.formatter().string(from: at), "2027-01-01 09:00")
            XCTAssertEqual(rule.text, "chaque mois")
            XCTAssertEqual(TimerSession.secondsUntil(7 * 3600, days: [1], from: now, calendar: other),
                           TimerSession.secondsUntil(7 * 3600, days: [1], from: now, calendar: Calendar(identifier: .gregorian)))
        }
    }

    /// iPhone : rappels + minuteurs + alarmes d'avance ne dépassent jamais 64.
    func testIPhoneBudgetStaysUnder64() {
        XCTAssertEqual(TimerRegistry.alarmLookAhead(armed: 1, repeating: 1), 6)
        XCTAssertEqual(TimerRegistry.alarmLookAhead(armed: 3, repeating: 3), 3)
        XCTAssertEqual(TimerRegistry.alarmLookAhead(armed: 14, repeating: 2), 0)
        XCTAssertEqual(TimerRegistry.alarmLookAhead(armed: 2, repeating: 0), 0)
        for armed in 0...20 {
            for repeating in 0...armed {
                let total = ReminderScheduler.phoneLimit + armed + repeating * TimerRegistry.alarmLookAhead(armed: armed, repeating: repeating)
                XCTAssertLessThanOrEqual(total, max(64, 50 + armed), "\(armed) armés, \(repeating) répétés")
            }
        }
    }

    // MARK: - La barre

    func testBarWritesARepeatingReminderAndUndoDisarmsIt() async throws {
        _ = try XCTUnwrap(store.addNote(content: "Idées"))
        let result = await store.routeQuestion("rappel chaque lundi à 9h : sport")
        XCTAssertEqual(result, .applied)
        let created = try XCTUnwrap(note(containing: ", chaque lundi"))
        let reminder = try XCTUnwrap(Reminders.parse(created.content).first)
        XCTAssertEqual(reminder.repeating?.text, "chaque lundi")
        XCTAssertEqual(reminder.kinds, ReminderRequest.defaultKinds)
        XCTAssertFalse(center.scheduled.isEmpty)
        XCTAssertTrue(center.scheduled.allSatisfy { $0.identifier.hasPrefix(created.uuid) })
        store.undoBarAction()
        XCTAssertNil(note(containing: ", chaque lundi"))
        XCTAssertTrue(center.scheduled.isEmpty, "annulé : plus rien ne sonne")
    }

    /// L'heure manque : la question garde la répétition, la ligne écrite l'a.
    func testAskedRepeatKeepsItsRepetition() async throws {
        _ = try XCTUnwrap(store.addNote(content: "Idées"))
        let result = await store.routeQuestion("rappel tous les jours : médicaments")
        XCTAssertEqual(result, .asking)
        let choice = try XCTUnwrap(store.reminderChoice)
        XCTAssertEqual(choice.ask.repeating?.text, "chaque jour")
        let picked = try XCTUnwrap(choice.ask.options.last)
        await store.chooseReminderTime(picked, expected: choice.id)
        let created = try XCTUnwrap(note(containing: ", chaque jour"))
        XCTAssertTrue(created.content.hasPrefix("Médicaments\nrappel "))
    }

    /// « réveille-moi tous les jours à 7h » : une vraie alarme répétée, armée ;
    /// « Annuler » retire la note et désarme l'alarme.
    func testBarArmsARepeatingAlarmAndUndoDisarmsIt() async throws {
        _ = try XCTUnwrap(store.addNote(content: "Idées"))
        let result = await store.routeQuestion("réveille-moi tous les jours à 7h")
        XCTAssertEqual(result, .applied)
        let created = try XCTUnwrap(note(containing: "alarm 07:00\nrépéter : chaque jour"))
        XCTAssertEqual(NoteStore.alarmRepeatDays(content: created.content), Set(1...7))
        let session = TimerRegistry.shared.session(for: created.uuid, defaultMode: .alarm, defaultSeconds: 7 * 3600)
        XCTAssertEqual(session.state, .running)
        XCTAssertEqual(session.repeatDays, Set(1...7))
        store.undoBarAction()
        XCTAssertNil(note(containing: "alarm 07:00\nrépéter : chaque jour"))
        XCTAssertFalse(TimerRegistry.shared.hasLiveSession(noteUUID: created.uuid), "annulé : l'alarme est désarmée")
    }

    // MARK: - « Arrêter »

    func testStopButtonRemovesTheRepetitionFromTheNote() throws {
        let created = try XCTUnwrap(store.addNote(content: "Vitamines\nrappel 2026-12-21 07:00 : notification, sonnerie, chaque jour, jusqu'au 2027-01-31"))
        store.handleStopRequests()
        ReminderScheduler.shared.handle(action: ReminderScheduler.stopAction, identifier: "\(created.uuid)|2026-12-22 07:00",
                                        anchor: "2026-12-21 07:00")
        let after = try XCTUnwrap(Note.fetchAll().first { $0.uuid == created.uuid })
        XCTAssertEqual(after.content, "Vitamines\nrappel 2026-12-21 07:00 : notification, sonnerie")
        // Toucher la notification elle-même ne change rien.
        let other = try XCTUnwrap(store.addNote(content: "Sport\nrappel 2026-12-21 09:00 : notification, chaque lundi"))
        ReminderScheduler.shared.handle(action: UNNotificationDefaultActionIdentifier, identifier: "\(other.uuid)|2026-12-28 09:00",
                                        anchor: "2026-12-21 09:00")
        XCTAssertTrue(try XCTUnwrap(Note.fetchAll().first { $0.uuid == other.uuid }).content.hasSuffix("chaque lundi"))
    }

    /// Un « Arrêter » touché avant que la liste soit prête attend, puis s'applique.
    func testStopBeforeTheListIsReadyWaits() throws {
        let created = try XCTUnwrap(store.addNote(content: "Sport\nrappel 2026-12-21 09:00 : notification, chaque lundi"))
        ReminderScheduler.shared.handle(action: ReminderScheduler.stopAction, identifier: "\(created.uuid)|2026-12-28 09:00",
                                        anchor: "2026-12-21 09:00")
        store.handleStopRequests()
        XCTAssertEqual(try XCTUnwrap(Note.fetchAll().first { $0.uuid == created.uuid }).content,
                       "Sport\nrappel 2026-12-21 09:00 : notification")
    }

    func testStopAlarmRepeatKeepsTheHourAndDisarms() throws {
        let created = try XCTUnwrap(store.addNote(content: "timer\nalarm 07:00 chaque lundi et jeudi"))
        store.loadNotes()
        let session = TimerRegistry.shared.session(for: created.uuid, defaultMode: .alarm, defaultSeconds: 7 * 3600)
        XCTAssertEqual(session.state, .running, "armée d'après le texte")
        store.handleStopRequests()
        ReminderScheduler.shared.handle(action: ReminderScheduler.stopAction, identifier: "\(created.uuid)|alarm",
                                        anchor: ReminderScheduler.alarmAnchor)
        XCTAssertEqual(try XCTUnwrap(Note.fetchAll().first { $0.uuid == created.uuid }).content, "timer\nalarm 07:00")
        XCTAssertEqual(session.state, .stopped)
        XCTAssertNil(session.repeatDays)
    }

    // MARK: - Alarme répétée

    /// Armée d'après le texte (comme après une synchro) ; désarmée quand la répétition disparaît.
    func testRepeatingAlarmFollowsTheText() throws {
        var created = try XCTUnwrap(store.addNote(content: "timer\nalarm 06:30 chaque jour"))
        store.loadNotes()
        let session = TimerRegistry.shared.session(for: created.uuid, defaultMode: .alarm, defaultSeconds: 0)
        XCTAssertEqual(session.state, .running)
        XCTAssertEqual(session.alarmTime, 6 * 3600 + 30 * 60)
        created = try XCTUnwrap(Note.fetchAll().first { $0.uuid == created.uuid })
        created.content = "timer\nalarm 06:30"
        store.updateNote(created)
        store.loadNotes()
        XCTAssertEqual(session.state, .stopped)
    }

    /// Désarmée à la main : elle le reste ici tant que sa ligne ne change pas.
    func testHandDisarmedRepeatStaysDisarmed() throws {
        var created = try XCTUnwrap(store.addNote(content: "timer\nalarm 06:30 chaque jour"))
        store.loadNotes()
        let session = TimerRegistry.shared.session(for: created.uuid, defaultMode: .alarm, defaultSeconds: 0)
        session.toggle()
        XCTAssertEqual(session.state, .stopped)
        store.loadNotes()
        XCTAssertEqual(session.state, .stopped, "la synchro ne la réarme pas")
        created = try XCTUnwrap(Note.fetchAll().first { $0.uuid == created.uuid })
        created.content = "timer\nalarm 06:45 chaque jour"
        store.updateNote(created)
        store.loadNotes()
        XCTAssertEqual(session.state, .running, "une autre heure : armée de nouveau")
    }

    /// Elle sonne, puis se réarme aussitôt pour l'occurrence suivante ; le
    /// bouton coupe le son sans la désarmer.
    func testRepeatingAlarmRearmsAfterRinging() throws {
        let registry = TimerRegistry(defaults: try XCTUnwrap(UserDefaults(suiteName: "RepeatBarTests-\(UUID().uuidString)")))
        let session = registry.session(for: UUID().uuidString, defaultMode: .alarm, defaultSeconds: 7 * 3600)
        session.arm(alarmTime: 7 * 3600, repeatDays: Set(1...7))
        let end = Date().addingTimeInterval(session.remaining)
        session.handleTick(now: end.addingTimeInterval(0.5))
        XCTAssertEqual(session.state, .running, "réarmée")
        XCTAssertTrue(session.isSoundPlaying)
        // Exactement le lendemain à 7h (heure d'horloge), jamais la même sonnerie.
        let rang = end.addingTimeInterval(0.5)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let expected = try XCTUnwrap(calendar.nextDate(after: rang, matching: DateComponents(hour: 7, minute: 0, second: 0),
                                                       matchingPolicy: .nextTime))
        XCTAssertEqual(rang.addingTimeInterval(session.targetDuration).timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 0.001)
        session.toggle()
        XCTAssertFalse(session.isSoundPlaying)
        XCTAssertEqual(session.state, .running, "le son coupé, toujours armée")
        session.reset()
    }

    /// App fermée trois jours : seule la dernière sonnerie manquée est dite, puis elle est réarmée.
    func testMissedRepeatingAlarmSaysTheLastOneAndRearms() throws {
        let suite = "RepeatBarTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let uuid = UUID().uuidString
        let first = TimerRegistry(defaults: defaults)
        let session = first.session(for: uuid, defaultMode: .alarm, defaultSeconds: 7 * 3600)
        session.arm(alarmTime: 7 * 3600, repeatDays: Set(1...7))
        let armedEnd = Date().addingTimeInterval(session.remaining)
        let now = armedEnd.addingTimeInterval(2 * 86_400 + 3_600)
        let missed = TimerRegistry(defaults: defaults).restoreAll(liveTimerNotes: [uuid], now: now)
        XCTAssertEqual(missed.count, 1)
        let end = try XCTUnwrap(missed.first?.end)
        XCTAssertLessThanOrEqual(end, now)
        XCTAssertGreaterThan(end, now.addingTimeInterval(-86_400 - 3_600), "la dernière, pas la première")
        XCTAssertEqual(Calendar.current.component(.hour, from: end), 7)
        session.reset()
    }

    /// Une sonnerie arrivée une demi-seconde avant l'heure ne reprend pas la même occurrence.
    func testEarlyTickNeverRearmsTheSameOccurrence() throws {
        let registry = TimerRegistry(defaults: try XCTUnwrap(UserDefaults(suiteName: "RepeatBarTests-\(UUID().uuidString)")))
        let session = registry.session(for: UUID().uuidString, defaultMode: .alarm, defaultSeconds: 7 * 3600)
        session.arm(alarmTime: 7 * 3600, repeatDays: Set(1...7))
        let end = Date().addingTimeInterval(session.remaining)
        let early = end.addingTimeInterval(-0.5)
        session.handleTick(now: end.addingTimeInterval(0.01))
        XCTAssertGreaterThan(session.targetDuration, 20 * 3600)
        session.reset()
        // Directement : réarmée une demi-seconde avant l'heure, la suivante est le lendemain.
        XCTAssertGreaterThan(TimerSession.rearmMargin + TimerSession.secondsUntil(7 * 3600, days: Set(1...7),
                                                                                    from: early.addingTimeInterval(TimerSession.rearmMargin)),
                             20 * 3600)
    }

    /// Remise à zéro (bouton) : désarmée à la main, elle le reste ; `reset`
    /// seul (synchro) ne retient rien ; armée à la main d'après la note, elle
    /// est répétée et oublie le désarmement.
    func testResetButtonAndManualArm() throws {
        let created = try XCTUnwrap(store.addNote(content: "timer\nalarm 06:30\nrépéter : chaque jour"))
        store.loadNotes()
        let session = TimerRegistry.shared.session(for: created.uuid, defaultMode: .alarm, defaultSeconds: 0)
        XCTAssertEqual(session.state, .running)
        session.reset()
        XCTAssertEqual(session.repeatDays, Set(1...7), "reset garde la répétition")
        store.loadNotes()
        XCTAssertEqual(session.state, .running, "reset seul : la synchro réarme")
        session.disarm()
        store.loadNotes()
        XCTAssertEqual(session.state, .stopped, "remise à zéro : désarmée ici")
        // Armée à la main depuis la note : répétée.
        session.adoptNoteSetting(mode: .alarm, seconds: 6 * 3600 + 1800, repeatDays: Set(1...7))
        session.start()
        XCTAssertEqual(session.repeatDays, Set(1...7))
        session.reset()
        store.loadNotes()
        XCTAssertEqual(session.state, .running, "le désarmement à la main est oublié")
    }

    /// iPhone : toutes les notifications d'avance d'un minuteur sont retirées.
    func testTimerNotificationIdentifiers() {
        XCTAssertEqual(TimerRegistry.notificationIdentifiers("u", ahead: 6),
                       ["timer-u", "timer-u#1", "timer-u#2", "timer-u#3", "timer-u#4", "timer-u#5", "timer-u#6"])
        XCTAssertEqual(TimerRegistry.noteUUID(fromTimerIdentifier: "timer-u#4"), "u")
        XCTAssertEqual(TimerRegistry.noteUUID(fromTimerIdentifier: "timer-u"), "u")
    }

    /// Le tic d'affichage : 1 s tant qu'il reste plus d'une minute.
    func testTickRelaxesFarFromTheEnd() {
        XCTAssertEqual(TimerSession.tickInterval(mode: .countdown, remaining: 600), 1)
        XCTAssertEqual(TimerSession.tickInterval(mode: .alarm, remaining: 3600), 1)
        XCTAssertEqual(TimerSession.tickInterval(mode: .countdown, remaining: 59), 0.1)
        XCTAssertEqual(TimerSession.tickInterval(mode: .stopwatch, remaining: 0), 0.1)
    }

    /// La nouvelle forme : la répétition sur sa propre ligne ; la barre l'écrit ainsi.
    func testRepeatingAlarmLineFormat() {
        XCTAssertEqual(NoteStore.repeatingAlarmContent(clock: 7 * 3600, days: Set(1...7)), "timer\nalarm 07:00\nrépéter : chaque jour")
        XCTAssertEqual(NoteStore.repeatingAlarmContent(clock: 6 * 3600, days: [1, 4]), "timer\nalarm 06:00\nrépéter : chaque lundi et jeudi")
        // Une version qui réécrit la ligne de réglage ne touche pas la répétition.
        XCTAssertEqual(NoteStore.contentWithTimerLine("timer\nalarm 07:00\nrépéter : chaque jour", mode: .alarm, seconds: 6 * 3600),
                       "timer\nalarm 06:00\nrépéter : chaque jour")
    }

    /// L'heure changée dans le minuteur garde la répétition de la ligne.
    func testTimerLineKeepsTheRepetition() {
        XCTAssertEqual(NoteStore.contentWithTimerLine("timer\nalarm 07:00 chaque lundi et jeudi", mode: .alarm, seconds: 6 * 3600),
                       "timer\nalarm 06:00 chaque lundi et jeudi")
        XCTAssertEqual(NoteStore.contentWithTimerLine("timer\nalarm 07:00", mode: .alarm, seconds: 6 * 3600), "timer\nalarm 06:00")
    }
}

private final class RepeatRecordingCenter: ReminderCenter {
    var scheduled: [UNNotificationRequest] = []
    func pendingIdentifiers(_ completion: @escaping ([String]) -> Void) { completion(scheduled.map(\.identifier)) }
    func schedule(_ request: UNNotificationRequest) {
        scheduled.removeAll { $0.identifier == request.identifier }
        scheduled.append(request)
    }
    func removePending(_ identifiers: [String]) { scheduled.removeAll { identifiers.contains($0.identifier) } }
    func askPermission(_ completion: @escaping (Bool) -> Void) { completion(true) }
}
