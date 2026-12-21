import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import AVFoundation
import Combine

/// État d'un minuteur, indépendant de la vue : il survit au changement de
/// note, à la fermeture de la fenêtre et au redémarrage (persisté dans
/// UserDefaults par UUID de note). La sonnerie appartient à la session, pas à
/// la vue, pour qu'un compte à rebours sonne même si la note n'est plus affichée.
@MainActor
final class TimerSession: ObservableObject, Identifiable {
    enum Mode: String, CaseIterable, Codable {
        /// `alarm` : sonne à une heure donnée (« alarm 07:30 »), pas après une durée.
        case stopwatch, countdown, alarm

        var label: String {
            switch self {
            case .stopwatch: return "Chrono"
            case .countdown: return "Minuteur"
            case .alarm: return "Alarme"
            }
        }

        init?(keyword: String) {
            let lower = keyword.lowercased()
            if lower.contains("alarm") { self = .alarm }
            else if lower.contains("stopwatch") || lower.contains("chrono") { self = .stopwatch }
            // « pomodoro » : ancien mode, relu comme un minuteur.
            else if lower.contains("countdown") || lower.contains("minuteur") || lower.contains("pomodoro") { self = .countdown }
            else { return nil }
        }

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Mode(rawValue: raw) ?? .countdown
        }
    }

    enum State: String, Codable {
        case stopped, running, paused, finished
    }

    let id: String

    @Published private(set) var mode: Mode
    @Published private(set) var state: State = .stopped
    @Published private(set) var targetDuration: TimeInterval
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var isSoundPlaying = false
    /// Heure de l'alarme, en secondes depuis minuit (mode `alarm`).
    @Published private(set) var alarmTime: Int
    /// Alarme répétée (« alarm 07:00 chaque jour ») : les jours ISO où elle
    /// sonne ; elle se réarme seule après chaque sonnerie. Nil : alarme simple.
    @Published private(set) var repeatDays: Set<Int>?
    /// Terminé sans sonner : la fin est passée pendant que l'app était fermée
    /// ou suspendue (la notification système a déjà sonné, ou le Mac le dit).
    private(set) var finishedLate = false

    private var runStartDate: Date?
    private var tick: Timer?
    #if os(macOS)
    /// Fin exacte d'un minuteur ou d'une alarme en marche : un minuteur strict,
    /// que l'App Nap ne retarde pas quand la fenêtre est cachée. Le tic de
    /// 0,1 s ne sert qu'à l'affichage.
    private var deadline: DispatchSourceTimer?
    /// Quand ce minuteur strict sonnera (lu par les tests).
    private(set) var deadlineDate: Date?
    #endif
    private let alarm = AlarmPlayer()
    /// Le registre qui enregistre la session (le registre partagé sauf en test).
    fileprivate weak var registry: TimerRegistry?

    init(id: String, mode: Mode, targetDuration: TimeInterval, alarmTime: Int = 7 * 3600) {
        self.id = id
        self.mode = mode
        self.targetDuration = targetDuration
        self.alarmTime = Self.normalizedClock(alarmTime)
    }

    // MARK: - Lecture

    var remaining: TimeInterval { max(0, targetDuration - elapsed) }

    var displayTime: String {
        if mode == .alarm { return Self.clock(alarmTime) }
        let total = mode == .stopwatch ? elapsed : remaining
        return Self.format(total)
    }

    /// Valeur écrite dans la note : la durée, ou l'heure pour une alarme.
    var settingSeconds: TimeInterval {
        mode == .alarm ? TimeInterval(alarmTime) : targetDuration
    }

    var progress: Double {
        guard mode != .stopwatch, targetDuration > 0 else { return 0 }
        return min(1, elapsed / targetDuration)
    }

    // MARK: - Commandes

    func setMode(_ newMode: Mode) {
        guard newMode != mode else { return }
        let leavingAlarm = mode == .alarm
        mode = newMode
        reset()
        // La durée servait au compte à rebours jusqu'à l'alarme.
        if leavingAlarm { targetDuration = 10 * 60 }
        persist()
    }

    /// Change l'heure de l'alarme ; armée, elle se recale sur la nouvelle heure.
    func setAlarmTime(_ secondsSinceMidnight: Int) {
        alarmTime = Self.normalizedClock(secondsSinceMidnight)
        if mode == .alarm, state == .running {
            elapsed = 0
            runStartDate = Date()
            targetDuration = Self.secondsUntil(alarmTime, days: repeatDays)
            // Le minuteur strict du Mac visait l'ancienne heure.
            scheduleTick()
        }
        persist()
    }

    /// Fuseau horaire changé : une alarme armée se recale sur son heure, à
    /// l'heure du lieu. Une fin déjà passée est laissée au tic, qui la termine.
    func followTimeZone(now: Date = Date()) {
        guard mode == .alarm, state == .running, let runStartDate,
              runStartDate.addingTimeInterval(targetDuration - elapsed) > now else { return }
        setAlarmTime(alarmTime)
    }

    /// Passe en alarme à cette heure et l'arme (demande en langage naturel).
    /// `repeatDays` : alarme répétée, réarmée après chaque sonnerie.
    func arm(alarmTime secondsSinceMidnight: Int, repeatDays: Set<Int>? = nil) {
        if mode != .alarm { setMode(.alarm) }
        reset()
        alarmTime = Self.normalizedClock(secondsSinceMidnight)
        self.repeatDays = repeatDays
        start()
    }

    /// Désarmer à la main (bouton, remise à zéro) : comme `reset`, et une
    /// alarme répétée le reste sur cet appareil tant que sa ligne ne change pas.
    /// `reset` seul (synchro, changement de mode) ne retient rien et garde la répétition.
    func disarm() {
        if mode == .alarm, let days = repeatDays, state != .stopped {
            (registry ?? TimerRegistry.shared).rememberDisarmed(id, signature: Self.repeatSignature(alarmTime, days))
        }
        reset()
    }

    /// La répétition retirée de la note (ici ou ailleurs) : l'alarme qu'elle
    /// armait est désarmée.
    func dropRepeat() {
        guard repeatDays != nil else { return }
        repeatDays = nil
        reset()
    }

    func setTargetDuration(_ seconds: TimeInterval) {
        // Terminé : une nouvelle durée prépare le prochain tour (sonnerie
        // arrêtée, cadran plein), au lieu d'un « Terminé » à moitié écoulé.
        if state == .finished { reset() }
        targetDuration = max(1, seconds)
        if state == .running, mode != .stopwatch, elapsed >= targetDuration {
            finish()
        }
        persist()
    }

    func toggle() {
        switch state {
        // Une alarme répétée qui sonne : le bouton coupe le son, elle reste
        // armée pour la suivante.
        case .running where mode == .alarm && repeatDays != nil && isSoundPlaying:
            stopSound()
        // Une alarme ne se met pas en pause : on la désarme. Une alarme répétée
        // désarmée à la main le reste sur cet appareil tant que sa ligne ne change pas.
        case .running:
            mode == .alarm ? disarm() : pause()
        case .stopped, .paused: start()
        case .finished:
            reset()
            start()
        }
    }

    /// Réglage lu dans la note, changé ailleurs (synchro, autre appareil,
    /// texte modifié) : un minuteur à l'arrêt le reprend, pour que « Démarrer »
    /// lance ce que la note dit. En marche, en pause ou terminé, il garde le
    /// sien. À appeler hors de l'évaluation d'une vue.
    /// `repeatDays` : la répétition de l'alarme lue dans la note (« répéter :
    /// chaque jour ») ; armée à la main, l'alarme est alors répétée.
    func adoptNoteSetting(mode newMode: Mode, seconds: Int, repeatDays days: Set<Int>? = nil) {
        guard state == .stopped else { return }
        if newMode == .alarm { repeatDays = days }
        switch newMode {
        case .alarm:
            let clock = Self.normalizedClock(seconds)
            guard mode != .alarm || alarmTime != clock else { return }
            mode = .alarm
            alarmTime = clock
        case .countdown:
            let duration = TimeInterval(max(1, seconds))
            guard mode != .countdown || targetDuration != duration else { return }
            mode = .countdown
            targetDuration = duration
        case .stopwatch:
            guard mode != .stopwatch else { return }
            mode = .stopwatch
        }
    }

    func start() {
        guard state != .running else { return }
        stopSound()
        finishedLate = false
        // Armée à la main : un désarmement à la main précédent est oublié.
        if mode == .alarm, repeatDays != nil { (registry ?? TimerRegistry.shared).forgetDisarmed(id) }
        if mode == .alarm {
            elapsed = 0
            targetDuration = Self.secondsUntil(alarmTime, days: repeatDays)
        }
        runStartDate = Date()
        state = .running
        scheduleTick()
        persist()
    }

    func pause() {
        guard state == .running else { return }
        syncElapsed()
        runStartDate = nil
        stopTicking()
        state = .paused
        persist()
    }

    func reset() {
        stopTicking()
        runStartDate = nil
        elapsed = 0
        finishedLate = false
        state = .stopped
        stopSound()
        persist()
    }

    func stopSound() {
        alarm.stop()
        isSoundPlaying = false
    }

    // MARK: - Mécanique

    /// Le tic d'affichage : 0,1 s dans la dernière minute (et pour le chrono),
    /// 1 s avant, pour ne pas réveiller l'app dix fois par seconde pendant des heures.
    private var tickInterval: TimeInterval = 0.1

    static func tickInterval(mode: Mode, remaining: TimeInterval) -> TimeInterval {
        mode != .stopwatch && remaining > 60 ? 1 : 0.1
    }

    private func scheduleTick() {
        tick?.invalidate()
        tickInterval = Self.tickInterval(mode: mode, remaining: remaining)
        let timer = Timer(timeInterval: tickInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.handleTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tick = timer
        #if os(macOS)
        deadline?.cancel()
        deadline = nil
        deadlineDate = nil
        if mode != .stopwatch {
            let source = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
            source.schedule(wallDeadline: .now() + max(0, remaining))
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.handleTick() }
            }
            source.resume()
            deadline = source
            deadlineDate = Date().addingTimeInterval(max(0, remaining))
        }
        #endif
    }

    private func stopTicking() {
        tick?.invalidate()
        tick = nil
        #if os(macOS)
        deadline?.cancel()
        deadline = nil
        deadlineDate = nil
        #endif
    }

    /// Sur iOS, une fin passée de plus de 2 s quand l'app reprend la main
    /// (suspendue entre-temps) ne sonne pas : la notification a déjà sonné à
    /// l'heure. Sur le Mac, sonner en retard (après une veille) est le seul
    /// signal : la session sonne.
    static var lateFinishIsSilent: Bool = {
        #if os(iOS)
        return true
        #else
        return false
        #endif
    }()

    /// Un tic : avance le temps écoulé, et termine à l'heure. `now` : pour les tests.
    func handleTick(now: Date = Date()) {
        guard state == .running else { return }
        syncElapsed(now: now)
        // Entrée dans la dernière minute : le tic repasse à 0,1 s (le Mac garde son minuteur strict).
        if tickInterval > 0.1, Self.tickInterval(mode: mode, remaining: remaining) == 0.1, tick != nil {
            tick?.invalidate()
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.handleTick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            tick = timer
            tickInterval = 0.1
        }
        if mode != .stopwatch, elapsed >= targetDuration {
            finish(ring: !(Self.lateFinishIsSilent && elapsed - targetDuration > 2), now: now)
        }
    }

    private func syncElapsed(now: Date = Date()) {
        guard let runStartDate else { return }
        elapsed += now.timeIntervalSince(runStartDate)
        self.runStartDate = now
    }

    private func finish(ring: Bool = true, now: Date = Date()) {
        stopTicking()
        runStartDate = nil
        elapsed = targetDuration
        finishedLate = !ring
        state = .finished
        persist()
        if ring {
            playSound()
            #if os(macOS)
            // Sans application (tests) : pas de rebond du Dock.
            NSApp?.requestUserAttention(.criticalRequest)
            #else
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            #endif
        }
        rearmIfRepeating(now: now)
    }

    /// Alarme répétée qui vient de sonner (ou dont l'heure est passée app
    /// fermée) : armée aussitôt pour l'occurrence suivante ; le son continue
    /// jusqu'à ce qu'on l'arrête.
    func rearmIfRepeating(now: Date = Date()) {
        guard mode == .alarm, repeatDays != nil, state == .finished else { return }
        elapsed = 0
        runStartDate = now
        // Cherchée 30 s plus loin : une sonnerie arrivée une fraction de seconde
        // avant l'heure ne reprend jamais la même occurrence.
        let from = now.addingTimeInterval(Self.rearmMargin)
        targetDuration = Self.rearmMargin + Self.secondsUntil(alarmTime, days: repeatDays, from: from)
        state = .running
        scheduleTick()
        persist()
    }

    static let rearmMargin: TimeInterval = 30

    /// « 25200|1,4 » : l'heure et les jours d'une alarme répétée, pour
    /// reconnaître celle qu'on a désarmée à la main.
    static func repeatSignature(_ alarmTime: Int, _ days: Set<Int>) -> String {
        "\(normalizedClock(alarmTime))|" + days.sorted().map(String.init).joined(separator: ",")
    }

    private func playSound() {
        alarm.play(AlarmSound.current, loop: true)
        isSoundPlaying = true
    }

    static func format(_ interval: TimeInterval) -> String {
        let totalSeconds = Int(interval)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    /// « 07:30 » pour 27 000 s depuis minuit.
    static func clock(_ secondsSinceMidnight: Int) -> String {
        let value = normalizedClock(secondsSinceMidnight)
        return String(format: "%02d:%02d", value / 3600, (value % 3600) / 60)
    }

    static func normalizedClock(_ seconds: Int) -> Int {
        let day = 24 * 3600
        return ((seconds / 60 * 60) % day + day) % day
    }

    /// Délai jusqu'à la prochaine fois que l'horloge affiche cette heure
    /// (demain si elle est passée). Une heure sautée au passage à l'heure
    /// d'été sonne décalée d'autant (02:30 → 03:30) ; une heure vécue deux
    /// fois en octobre sonne à la prochaine des deux. Mêmes règles qu'Android :
    /// docs/vectors/timer-notes.json.
    static func secondsUntil(_ secondsSinceMidnight: Int, from now: Date = Date(), calendar: Calendar = .current) -> TimeInterval {
        secondsUntil(secondsSinceMidnight, days: nil, from: now, calendar: calendar)
    }

    /// Calendrier grégorien du fuseau donné : les heures et les jours d'une
    /// alarme ou d'un rappel ne dépendent pas du calendrier choisi dans le
    /// système (bouddhiste, japonais…).

    /// Alarme répétée : la prochaine fois que l'horloge affiche cette heure un
    /// des jours ISO dits (1 = lundi). Nil : n'importe quel jour.
    static func secondsUntil(_ secondsSinceMidnight: Int, days: Set<Int>?, from now: Date = Date(),
                             calendar: Calendar = .current) -> TimeInterval {
        let calendar = Reminders.gregorian(like: calendar)
        let value = normalizedClock(secondsSinceMidnight)
        let zone = calendar.timeZone
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0) ?? zone
        guard let today = calendar.date(from: calendar.dateComponents([.year, .month, .day], from: now)) else { return 24 * 3600 }
        for offset in 0...(days == nil ? 2 : 8) {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            if let days, !days.contains((calendar.component(.weekday, from: day) + 5) % 7 + 1) { continue }
            var parts = calendar.dateComponents([.year, .month, .day], from: day)
            parts.hour = value / 3600
            parts.minute = (value % 3600) / 60
            // L'heure affichée lue comme de l'UTC, puis chaque décalage du jour :
            // une heure qui existe deux fois donne deux instants.
            guard let wall = utc.date(from: parts) else { continue }
            let offsets = Set([zone.secondsFromGMT(for: day), zone.secondsFromGMT(for: day.addingTimeInterval(36 * 3600))])
            var instants = offsets.map { wall.addingTimeInterval(-TimeInterval($0)) }
                .filter { zone.secondsFromGMT(for: $0) == Int(wall.timeIntervalSince($0)) }
            // Heure sautée : décalée de la durée du saut, comme Calendar.date(from:).
            if instants.isEmpty, let shifted = calendar.date(from: parts) { instants = [shifted] }
            if let next = instants.sorted().first(where: { $0 > now }) {
                return max(1, next.timeIntervalSince(now))
            }
        }
        return 24 * 3600
    }

    // MARK: - Persistance

    struct Snapshot: Codable {
        let mode: Mode
        let state: State
        let targetDuration: TimeInterval
        let elapsed: TimeInterval
        let runStartDate: Date?
        var alarmTime: Int? = nil
        /// Alarme répétée (absent des anciens enregistrements : alarme simple).
        var repeatDays: [Int]? = nil
    }

    func snapshot() -> Snapshot {
        Snapshot(mode: mode, state: state, targetDuration: targetDuration, elapsed: elapsed, runStartDate: runStartDate,
                 alarmTime: alarmTime, repeatDays: repeatDays.map { $0.sorted() })
    }

    /// Reprend l'état enregistré. Une fin passée pendant que l'app était
    /// fermée termine la session sans sonner (`finishedLate`) ; c'est au
    /// registre de l'enregistrer et de le dire (`TimerRegistry.restoreAll`).
    func restore(from snapshot: Snapshot, now: Date = Date()) {
        mode = snapshot.mode
        if let saved = snapshot.alarmTime { alarmTime = Self.normalizedClock(saved) }
        repeatDays = snapshot.repeatDays.map(Set.init)
        targetDuration = snapshot.targetDuration
        elapsed = snapshot.elapsed
        state = snapshot.state
        if snapshot.state == .running, let start = snapshot.runStartDate {
            elapsed += now.timeIntervalSince(start)
            if mode != .stopwatch, elapsed >= targetDuration {
                elapsed = targetDuration
                state = .finished
                finishedLate = true
            } else {
                runStartDate = now
                scheduleTick()
            }
        }
    }

    /// Appelé à chaque changement d'état. iOS s'en sert pour programmer la
    /// notification de fin, qui sonne quand l'app n'est plus au premier plan.
    static var onStateChange: ((TimerSession) -> Void)?

    /// Appelé quand le minuteur enregistré d'une note sans session vivante est
    /// oublié (`TimerRegistry.discard`) : aucune session ne passe par
    /// `onStateChange`, iOS y retire la notification de fin programmée.
    static var onForgotten: ((String) -> Void)?

    fileprivate func persist() {
        (registry ?? TimerRegistry.shared).persist(self)
        Self.onStateChange?(self)
    }
}

/// Une session par note (clé = UUID), restaurée depuis UserDefaults : au
/// lancement pour les minuteurs en marche (`restoreAll`), à la demande pour
/// les autres.
@MainActor
final class TimerRegistry {
    static let shared: TimerRegistry = {
        let registry = TimerRegistry()
        registry.observeTimeZoneChanges()
        return registry
    }()
    private let defaultsKey = "timerSessionsV1"
    private let defaults: UserDefaults
    private var sessions: [String: TimerSession] = [:]
    private var timeZoneObserver: NSObjectProtocol?

    /// `defaults` : un domaine à part pour les tests.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func session(for noteUUID: String, defaultMode: TimerSession.Mode, defaultSeconds: Int) -> TimerSession {
        if let existing = sessions[noteUUID] {
            return existing
        }
        // Pour une alarme, defaultSeconds est l'heure (secondes depuis minuit).
        let session = defaultMode == .alarm
            ? TimerSession(id: noteUUID, mode: .alarm, targetDuration: 10 * 60, alarmTime: defaultSeconds)
            : TimerSession(id: noteUUID, mode: defaultMode, targetDuration: TimeInterval(defaultSeconds))
        session.registry = self
        if let snapshot = storedSnapshots()[noteUUID] {
            session.restore(from: snapshot)
        }
        sessions[noteUUID] = session
        return session
    }

    /// Un minuteur terminé pendant que l'app était fermée.
    struct Missed: Equatable {
        let noteUUID: String
        let mode: TimerSession.Mode
        /// L'heure où il a sonné (ou aurait dû sonner).
        let end: Date
    }

    /// Au lancement et après chaque rechargement des notes (synchro) : chaque
    /// minuteur ou alarme en marche reprend vie, pour sonner même si sa note
    /// n'est pas affichée ; celui dont la fin est passée pendant que l'app
    /// était fermée est enregistré terminé, une seule fois, et rendu pour être
    /// signalé. Les sessions des notes qui ne sont plus des minuteurs
    /// (supprimées, archivées, changées de mode, ici ou sur un autre
    /// appareil) sont arrêtées et oubliées.
    /// `keepingOthers` : la base ouverte n'est pas celle de l'utilisateur
    /// (repli au lancement) ; les sessions des notes absentes ne sont ni
    /// arrêtées, ni oubliées, ni reprises (personne ne pourrait les arrêter).
    @discardableResult
    func restoreAll(liveTimerNotes: Set<String>, keepingOthers: Bool = false, now: Date = Date()) -> [Missed] {
        if !keepingOthers {
            for uuid in Set(sessions.keys).union(storedSnapshots().keys) where !liveTimerNotes.contains(uuid) {
                discard(noteUUID: uuid)
            }
        }
        var missed: [Missed] = []
        for (uuid, snapshot) in storedSnapshots().sorted(by: { $0.key < $1.key })
        where liveTimerNotes.contains(uuid) && snapshot.state == .running && snapshot.mode != .stopwatch && sessions[uuid] == nil {
            let session = TimerSession(id: uuid, mode: snapshot.mode, targetDuration: snapshot.targetDuration)
            session.registry = self
            session.restore(from: snapshot, now: now)
            sessions[uuid] = session
            // Fuseau changé app fermée : l'alarme se recale sur l'heure du lieu.
            session.followTimeZone()
            if session.state == .finished {
                session.persist()
                let start = snapshot.runStartDate ?? now
                var end = start.addingTimeInterval(max(0, snapshot.targetDuration - snapshot.elapsed))
                // Alarme répétée : seule la dernière occurrence manquée est dite,
                // puis la suivante est armée.
                if let days = session.repeatDays {
                    for _ in 0..<1_000 {
                        let from = end.addingTimeInterval(TimerSession.rearmMargin)
                        let next = from.addingTimeInterval(TimerSession.secondsUntil(session.alarmTime, days: days, from: from))
                        guard next <= now else { break }
                        end = next
                    }
                    session.rearmIfRepeating(now: now)
                }
                missed.append(Missed(noteUUID: uuid, mode: snapshot.mode, end: end))
            }
        }
        return missed
    }

    // MARK: Alarmes répétées

    /// iPhone : 64 notifications en attente au plus par app ; les rappels en
    /// prennent 50 (`ReminderScheduler.platformLimit`), les minuteurs et
    /// alarmes le reste.
    nonisolated static let timerBudget = 14

    /// Combien d'occurrences d'avance chaque alarme répétée armée peut
    /// programmer (6 au plus) : une place par minuteur ou alarme armé, le
    /// reste partagé entre les alarmes répétées, sans jamais dépasser le budget.
    nonisolated static func alarmLookAhead(armed: Int, repeating: Int, maximum: Int = 6) -> Int {
        guard repeating > 0 else { return 0 }
        return max(0, min(maximum, (timerBudget - armed) / repeating))
    }

    /// Identifiants des notifications iPhone d'un minuteur : « timer-uuid », puis
    /// les sonneries d'avance d'une alarme répétée (« timer-uuid#1 »…). Toutes
    /// sont retirées à chaque changement, quel que soit le nombre programmé.
    nonisolated static func notificationIdentifiers(_ noteUUID: String, ahead: Int = 6) -> [String] {
        ["timer-\(noteUUID)"] + (0..<max(0, ahead)).map { "timer-\(noteUUID)#\($0 + 1)" }
    }

    /// « timer-uuid#2 » → « uuid ».
    nonisolated static func noteUUID(fromTimerIdentifier identifier: String) -> String {
        String(identifier.dropFirst("timer-".count).split(separator: "#").first ?? "")
    }

    /// Minuteurs et alarmes en marche enregistrés, et parmi eux les alarmes répétées.
    func armedCounts() -> (armed: Int, repeating: Int) {
        let running = storedSnapshots().values.filter { $0.state == .running && $0.mode != .stopwatch }
        return (running.count, running.filter { $0.mode == .alarm && $0.repeatDays != nil }.count)
    }

    private let disarmedKey = "timerRepeatDisarmedV1"

    /// Au lancement et après chaque synchro : une alarme répétée est armée
    /// d'après le texte de sa note, sur chaque appareil, sauf si on l'a
    /// désarmée à la main ici (tant que sa ligne ne change pas). Rend vrai si
    /// elle vient d'être armée.
    @discardableResult
    func ensureRepeating(noteUUID: String, alarmTime: Int, days: Set<Int>) -> Bool {
        let signature = TimerSession.repeatSignature(alarmTime, days)
        var disarmed = defaults.dictionary(forKey: disarmedKey) as? [String: String] ?? [:]
        if let stale = disarmed[noteUUID], stale != signature {
            disarmed.removeValue(forKey: noteUUID)
            defaults.set(disarmed, forKey: disarmedKey)
        }
        let session = self.session(for: noteUUID, defaultMode: .alarm, defaultSeconds: alarmTime)
        if session.mode == .alarm, session.repeatDays == days, session.alarmTime == TimerSession.normalizedClock(alarmTime),
           session.state == .running { return false }
        if disarmed[noteUUID] == signature { return false }
        // Une alarme qui sonne encore n'est pas coupée par la synchro.
        if session.isSoundPlaying { return false }
        session.arm(alarmTime: alarmTime, repeatDays: days)
        return true
    }

    /// La note n'a plus de répétition : l'alarme qu'elle armait est désarmée.
    func dropRepeat(noteUUID: String) {
        var disarmed = defaults.dictionary(forKey: disarmedKey) as? [String: String] ?? [:]
        if disarmed.removeValue(forKey: noteUUID) != nil { defaults.set(disarmed, forKey: disarmedKey) }
        if let live = sessions[noteUUID] {
            live.dropRepeat()
        } else if storedSnapshots()[noteUUID]?.repeatDays != nil {
            discard(noteUUID: noteUUID)
        }
    }

    fileprivate func rememberDisarmed(_ noteUUID: String, signature: String) {
        var disarmed = defaults.dictionary(forKey: disarmedKey) as? [String: String] ?? [:]
        disarmed[noteUUID] = signature
        defaults.set(disarmed, forKey: disarmedKey)
    }

    /// La barre arme l'alarme répétée demandée : un désarmement à la main est oublié.
    func forgetDisarmed(_ noteUUID: String) {
        var disarmed = defaults.dictionary(forKey: disarmedKey) as? [String: String] ?? [:]
        if disarmed.removeValue(forKey: noteUUID) != nil { defaults.set(disarmed, forKey: disarmedKey) }
    }

    /// Fuseau horaire changé (voyage) : chaque alarme armée « à 7h » sonne à
    /// 7h à l'heure du lieu, pas après la durée calculée à l'armement.
    func followTimeZoneChange() {
        for session in sessions.values { session.followTimeZone() }
    }

    /// Le registre partagé suit les changements de fuseau pendant que l'app
    /// tourne ; app fermée, `restoreAll` recale au lancement suivant.
    func observeTimeZoneChanges() {
        timeZoneObserver = NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                NSTimeZone.resetSystemTimeZone()
                self?.followTimeZoneChange()
            }
        }
    }

    /// Une session vivante existe pour cette note : elle sonne elle-même dans
    /// l'app (la notification système n'a pas à sonner en plus).
    func hasLiveSession(noteUUID: String) -> Bool {
        sessions[noteUUID] != nil
    }

    /// Arrête et oublie la session de la note. Rend vrai si un minuteur
    /// tournait, était en pause ou sonnait : de quoi le dire.
    @discardableResult
    func discard(noteUUID: String) -> Bool {
        let live = sessions[noteUUID]
        var all = storedSnapshots()
        let wasActive = live.map { $0.state != .stopped || $0.isSoundPlaying }
            ?? all[noteUUID].map { $0.state == .running || $0.state == .paused } ?? false
        live?.reset()
        sessions.removeValue(forKey: noteUUID)
        // Rien d'enregistré pour cette note (archivage, suppression d'une note
        // ordinaire) : rien à réécrire.
        if all.removeValue(forKey: noteUUID) != nil {
            save(all)
            // Sans session vivante, rien n'a retiré sa notification de fin.
            if live == nil { TimerSession.onForgotten?(noteUUID) }
        }
        return wasActive
    }

    fileprivate func persist(_ session: TimerSession) {
        var all = storedSnapshots()
        if session.state == .stopped {
            all.removeValue(forKey: session.id)
        } else {
            all[session.id] = session.snapshot()
        }
        save(all)
    }

    func storedSnapshots() -> [String: TimerSession.Snapshot] {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([String: TimerSession.Snapshot].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func save(_ snapshots: [String: TimerSession.Snapshot]) {
        if let data = try? JSONEncoder().encode(snapshots) {
            defaults.set(data, forKey: defaultsKey)
        }
    }
}
