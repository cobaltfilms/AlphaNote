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
            targetDuration = Self.secondsUntil(alarmTime)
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
    func arm(alarmTime secondsSinceMidnight: Int) {
        if mode != .alarm { setMode(.alarm) }
        reset()
        alarmTime = Self.normalizedClock(secondsSinceMidnight)
        start()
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
        // Une alarme ne se met pas en pause : on la désarme.
        case .running: mode == .alarm ? reset() : pause()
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
    func adoptNoteSetting(mode newMode: Mode, seconds: Int) {
        guard state == .stopped else { return }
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
        if mode == .alarm {
            elapsed = 0
            targetDuration = Self.secondsUntil(alarmTime)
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

    private func scheduleTick() {
        tick?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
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
        if mode != .stopwatch, elapsed >= targetDuration {
            finish(ring: !(Self.lateFinishIsSilent && elapsed - targetDuration > 2))
        }
    }

    private func syncElapsed(now: Date = Date()) {
        guard let runStartDate else { return }
        elapsed += now.timeIntervalSince(runStartDate)
        self.runStartDate = now
    }

    private func finish(ring: Bool = true) {
        stopTicking()
        runStartDate = nil
        elapsed = targetDuration
        finishedLate = !ring
        state = .finished
        persist()
        guard ring else { return }
        playSound()
        #if os(macOS)
        NSApp.requestUserAttention(.criticalRequest)
        #else
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        #endif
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
        let value = normalizedClock(secondsSinceMidnight)
        let zone = calendar.timeZone
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0) ?? zone
        guard let today = calendar.date(from: calendar.dateComponents([.year, .month, .day], from: now)) else { return 24 * 3600 }
        for offset in 0...2 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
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
    }

    func snapshot() -> Snapshot {
        Snapshot(mode: mode, state: state, targetDuration: targetDuration, elapsed: elapsed, runStartDate: runStartDate, alarmTime: alarmTime)
    }

    /// Reprend l'état enregistré. Une fin passée pendant que l'app était
    /// fermée termine la session sans sonner (`finishedLate`) ; c'est au
    /// registre de l'enregistrer et de le dire (`TimerRegistry.restoreAll`).
    func restore(from snapshot: Snapshot, now: Date = Date()) {
        mode = snapshot.mode
        if let saved = snapshot.alarmTime { alarmTime = Self.normalizedClock(saved) }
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
                missed.append(Missed(noteUUID: uuid, mode: snapshot.mode,
                                     end: start.addingTimeInterval(max(0, snapshot.targetDuration - snapshot.elapsed))))
            }
        }
        return missed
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
