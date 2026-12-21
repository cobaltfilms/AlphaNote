import Foundation
import GRDB
import UserNotifications
#if os(macOS)
import AppKit
#endif

/// Ce que ReminderScheduler demande au centre de notifications : le vrai
/// (`UNUserNotificationCenter`), ou un faux en test.
protocol ReminderCenter: AnyObject {
    /// Identifiants des demandes en attente, rendus plus tard (sur une autre file).
    func pendingIdentifiers(_ completion: @escaping ([String]) -> Void)
    /// Programme la demande ; une demande de même identifiant est remplacée.
    func schedule(_ request: UNNotificationRequest)
    func removePending(_ identifiers: [String])
    /// Demande l'autorisation (la première fois seulement) ; rend si elle est donnée.
    func askPermission(_ completion: @escaping (Bool) -> Void)
}

extension UNUserNotificationCenter: ReminderCenter {
    func pendingIdentifiers(_ completion: @escaping ([String]) -> Void) {
        getPendingNotificationRequests { requests in completion(requests.map(\.identifier)) }
    }

    func schedule(_ request: UNNotificationRequest) {
        add(request, withCompletionHandler: nil)
    }

    func removePending(_ identifiers: [String]) {
        removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    func askPermission(_ completion: @escaping (Bool) -> Void) {
        requestAuthorization(options: [.alert, .sound]) { granted, _ in completion(granted) }
    }
}

/// Rappels de notes sur le Mac (0.6.0) et l'iPhone. Chaque rappel du texte devient une
/// notification système programmée à l'heure dite (UNCalendarNotificationTrigger),
/// qui s'affiche même si AlphaNote est fermée. Les rappels d'une note sont
/// remplacés à chaque sauvegarde, à chaque synchro et au lancement.
///
/// Sonnerie : si AlphaNote tourne, la sonnerie choisie (comme pour les minuteurs)
/// est jouée ; sinon le son système de la notification prend le relais.
/// Vibration : ignorée sur Mac (le Mac n'a pas de moteur de vibration). Le texte
/// reste partagé avec Android, où la vibration existe.
@MainActor
final class ReminderScheduler: NSObject, UNUserNotificationCenterDelegate {
    /// Remplacé en test par un planificateur à faux centre (jamais le vrai système).
    static var shared = ReminderScheduler()

    // UNUserNotificationCenter exige une vraie application (.app) : absente sous `swift test` ou `swift run`.
    private static var systemCenter: UNUserNotificationCenter? {
        Bundle.main.bundlePath.hasSuffix(".app") ? UNUserNotificationCenter.current() : nil
    }
    private let injectedCenter: ReminderCenter?
    private var center: ReminderCenter? { injectedCenter ?? Self.systemCenter }
    private let alarm = AlarmPlayer()
    private nonisolated static let kindsKey = "kinds"
    private nonisolated static let anchorKey = "anchor"
    nonisolated static let repeatCategory = "alphanote.reminder.repeat"
    nonisolated static let stopAction = "alphanote.reminder.stop"
    /// Le bouton « Arrêter » d'un rappel répété : (note, ancre) → la note est
    /// réécrite sans la répétition. Branché par l'app (NoteStore).
    /// Une réponse arrivée avant que la liste soit prête (app lancée par le
    /// bouton) attend ici.
    var onStopRepeat: ((_ noteUUID: String, _ anchor: String) -> Void)? {
        didSet {
            guard let onStopRepeat else { return }
            let waiting = pendingStops
            pendingStops = []
            for stop in waiting { onStopRepeat(stop.0, stop.1) }
        }
    }
    private var pendingStops: [(String, String)] = []
    /// L'« ancre » d'une alarme répétée : la ligne de réglage de la note minuteur.
    nonisolated static let alarmAnchor = "alarm"
    private static let separator = "|"
    /// Nombre de rappels programmés à la fois (nil : tous).
    private let limit: Int?
    /// État de la base lu juste avant la dernière passe complète faite d'après
    /// elle (nil : à refaire), et heure où une nouvelle passe est due : un
    /// rappel programmé a sonné alors que d'autres attendaient leur place, ou
    /// la première occurrence programmée d'un rappel répété est passée.
    private var lastPass: PassStamp?
    private(set) var nextTopUp: Date?
    /// Les notes à rappels de la dernière passe complète, tenues à jour par
    /// `sync` : sur iPhone, une note modifiée repasse par la même répartition
    /// des places que toutes les autres. Nil : pas encore de passe.
    private var known: [String: Entry]?
    private var knownRemovesStale = false
    #if os(macOS)
    private var topUpTimer: Timer?
    #endif

    /// Une note et ses lignes de rappel.
    struct Entry {
        let uuid: String
        let title: String
        let reminders: [Reminder]
        /// Archivée : ses rappels répétés ne sonnent plus (décision de Paul) ;
        /// désarchivée, ils reprennent.
        let archived: Bool
    }

    /// `center` : un faux centre, en test. `limit` : voir `platformLimit`.
    init(center: ReminderCenter? = nil, limit: Int? = ReminderScheduler.platformLimit) {
        injectedCenter = center
        self.limit = limit
        super.init()
    }

    /// iOS garde au plus 64 notifications en attente par app : au-delà, les
    /// demandes sont perdues sans un mot, et le minuteur lancé ensuite ne
    /// sonnerait pas app suspendue. Les rappels y prennent au plus 50 places,
    /// le reste est celui des minuteurs et des alarmes (TimerNotifier).
    nonisolated static let phoneLimit = 50

    nonisolated static var platformLimit: Int? {
        #if os(iOS)
        return phoneLimit
        #else
        return nil
        #endif
    }

    /// À appeler une fois au lancement : reprogramme tout, et à chaque
    /// synchro. Sur le Mac, prend aussi la délégation (sonnerie de l'app
    /// quand AlphaNote est au premier plan), et complète la fenêtre des
    /// rappels répétés quand l'app revient au premier plan et à l'heure due ;
    /// sur iOS, TimerNotifier garde la délégation et le retour dans l'app
    /// appelle `rescheduleIfNeeded`.
    func start(takingDelegation: Bool = true) {
        if takingDelegation, injectedCenter == nil { Self.systemCenter?.delegate = self }
        if injectedCenter == nil { Self.registerCategories() }
        rescheduleAll()
        NotificationCenter.default.addObserver(forName: .alphaNoteDidSync, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.rescheduleIfNeeded() }
        }
        #if os(macOS)
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.rescheduleIfNeeded() }
        }
        #endif
    }

    /// Remplace les rappels de la note par ceux de son texte.
    /// Une note sécurisée n'a jamais de rappel : son texte est chiffré.
    /// Titre affiché de la note (sa première ligne sans titre écrit), comme
    /// Android : un rappel demandé dans la barre (« rappel demain à 9h :
    /// appeler Marc ») porte sa tâche dans la notification.
    func sync(note: Note) {
        sync(noteUUID: note.uuid, title: note.effectiveTitle, content: note.content, isVault: note.isVault, archived: note.archived)
    }

    func sync(noteUUID: String, title: String, content: String, isVault: Bool, archived: Bool = false, now: Date = Date()) {
        guard let center else { return }
        let entry = Entry(uuid: noteUUID, title: title, reminders: isVault ? [] : Reminders.parse(content), archived: archived)
        // Places limitées (iPhone) : la note modifiée passe par la même
        // répartition que toutes les autres, jamais au-delà de la limite.
        if limit != nil, var known {
            known[noteUUID] = entry
            self.known = known
            apply(Array(known.values), now: now, removesStale: knownRemovesStale, on: center)
            return
        }
        let plan = Self.plan([entry], now: now, limit: limit)
        let prefix = noteUUID + Self.separator
        // Seuls les rappels qui ne sont plus dans le texte sont retirés : un
        // rappel inchangé est simplement reprogrammé (même identifiant, la
        // demande est remplacée). Tout retirer puis tout rajouter le perdait :
        // le retrait, lu avant l'ajout, arrivait après lui.
        center.pendingIdentifiers { pending in
            let stale = Self.stale(pending: pending, wanted: plan.wanted) { $0.hasPrefix(prefix) }
            if !stale.isEmpty { center.removePending(stale) }
        }
        schedule(plan.chosen, titles: [noteUUID: title], on: center, now: now)
        if let next = plan.nextTopUp, nextTopUp.map({ next < $0 }) ?? true { setNextTopUp(next) }
    }

    /// Reprogramme les rappels de toutes les notes, au lancement et après une
    /// synchro (les notes reçues ne passent pas par la sauvegarde locale), et
    /// retire ceux qui ne sont plus voulus : note supprimée, mise au coffre ou
    /// rappel retiré, ici ou sur un autre appareil.
    func rescheduleAll(notes: [Note]? = nil, now: Date = Date()) {
        guard let center else { return }
        // Repli (base en mémoire, ou dossier par défaut parce que le dossier
        // choisi est inaccessible) : les vraies notes n'y sont pas, leurs
        // rappels en attente seraient retirés. Ceux des notes ouvertes sont
        // programmés, rien n'est retiré.
        let removesStale = notes != nil || DatabaseManager.shared.isChosenDatabaseOpen
        // Lu avant les notes : une écriture faite pendant la passe en demande une autre.
        lastPass = notes == nil ? Self.passStamp() : nil
        // Lecture de la base en échec : ce n'est pas « plus aucun rappel ».
        guard let notes = notes ?? Note.fetchAllIfReadable() else {
            lastPass = nil
            return
        }
        var entries: [String: Entry] = [:]
        for note in notes where !note.isVault && note.content.localizedCaseInsensitiveContains("rappel") {
            entries[note.uuid] = Entry(uuid: note.uuid, title: note.effectiveTitle, reminders: Reminders.parse(note.content),
                                       archived: note.archived)
        }
        known = entries
        knownRemovesStale = removesStale
        apply(Array(entries.values), now: now, removesStale: removesStale, on: center)
    }

    /// Programme ce que la répartition retient, retire le reste.
    private func apply(_ entries: [Entry], now: Date, removesStale: Bool, on center: ReminderCenter) {
        let plan = Self.plan(entries, now: now, limit: limit)
        setNextTopUp(plan.nextTopUp)
        schedule(plan.chosen, titles: Dictionary(entries.map { ($0.uuid, $0.title) }, uniquingKeysWith: { a, _ in a }),
                 on: center, now: now)
        guard removesStale else { return }
        center.pendingIdentifiers { pending in
            let stale = Self.stale(pending: pending, wanted: plan.wanted, concerning: Self.isReminderIdentifier)
            if !stale.isEmpty { center.removePending(stale) }
        }
    }

    /// Une demande à programmer : sa note, son identifiant, le rappel à son heure.
    struct Planned {
        let noteUUID: String
        let identifier: String
        let reminder: Reminder
    }

    /// La répartition des places, en une fonction pure :
    /// - les rappels simples d'abord, tous (ou les `limit` plus proches) : un
    ///   rappel répété fréquent ne les chasse jamais ;
    /// - puis les places restantes partagées entre les lignes répétées, 10 au
    ///   plus chacune d'abord (`repeatShare`), le reste aux plus proches ;
    /// - une ligne répétée dont la prochaine fois est au-delà des 30 jours la
    ///   programme quand même (un rappel annuel posé des mois à l'avance) ;
    /// - une note archivée ne fait plus sonner ses rappels répétés.
    /// `wanted` : les identifiants à garder (y compris les passés qui attendent
    /// d'être délivrés) ; `nextTopUp` : quand refaire une passe.
    nonisolated static func plan(_ entries: [Entry], now: Date, limit: Int?,
                                 calendar: Calendar = .current) -> (chosen: [Planned], wanted: Set<String>, nextTopUp: Date?) {
        var wanted = Set<String>()
        var oneOffs: [Planned] = []
        var lines: [[Planned]] = []
        for entry in entries.sorted(by: { $0.uuid < $1.uuid }) {
            var used = Set<String>()
            func identifier(_ at: Date) -> String {
                // Deux occurrences à la même heure d'horloge (heure vécue deux
                // fois en octobre) : la seconde porte son décalage UTC.
                var id = entry.uuid + separator + stamp(at)
                if used.contains(id) { id += " " + offset(at) }
                used.insert(id)
                return id
            }
            for reminder in entry.reminders {
                guard reminder.repeating != nil else {
                    let planned = Planned(noteUUID: entry.uuid, identifier: identifier(reminder.at), reminder: reminder)
                    // Passé : gardé s'il attend encore d'être délivré, pas reprogrammé.
                    if reminder.at > now { oneOffs.append(planned) } else { wanted.insert(planned.identifier) }
                    continue
                }
                guard !entry.archived else { continue }
                let line = occurrences(of: [reminder], now: now, calendar: calendar).map {
                    Planned(noteUUID: entry.uuid, identifier: identifier($0.at), reminder: $0)
                }
                if !line.isEmpty { lines.append(line) }
            }
        }
        let byTime: (Planned, Planned) -> Bool = { ($0.reminder.at, $0.identifier) < ($1.reminder.at, $1.identifier) }
        var chosen: [Planned]
        var waiting = false
        if let limit {
            let sortedOneOffs = oneOffs.sorted(by: byTime)
            chosen = Array(sortedOneOffs.prefix(limit))
            waiting = sortedOneOffs.count > limit
            var room = limit - chosen.count
            if !lines.isEmpty, room > 0 {
                let share = max(1, min(repeatShare, room / lines.count))
                let first = lines.flatMap { $0.prefix(share) }.sorted(by: byTime)
                let taken = Array(first.prefix(room))
                room -= taken.count
                let rest = lines.flatMap { $0.dropFirst(share) }.sorted(by: byTime)
                chosen += taken + rest.prefix(room)
                waiting = waiting || first.count > taken.count || rest.count > room
            } else if !lines.isEmpty {
                waiting = true
            }
        } else {
            chosen = oneOffs + lines.flatMap { $0 }
        }
        wanted.formUnion(chosen.map(\.identifier))
        // Une nouvelle passe : quand une demande programmée a sonné alors que
        // d'autres attendaient, et dès que la première occurrence programmée
        // d'un rappel répété est passée (la fenêtre de 30 jours avance).
        let repeating = chosen.filter { $0.reminder.repeating != nil }.map(\.reminder.at).min()
        let anyChosen = waiting ? chosen.map(\.reminder.at).min() : nil
        let next = [repeating, anyChosen].compactMap { $0 }.min()
        return (chosen, wanted, next)
    }

    /// Places d'abord données à chaque ligne répétée sur iPhone.
    nonisolated static let repeatShare = 10

    private func setNextTopUp(_ date: Date?) {
        nextTopUp = date
        #if os(macOS)
        // Le Mac reste souvent ouvert : la passe due se fait à son heure.
        topUpTimer?.invalidate()
        topUpTimer = nil
        guard injectedCenter == nil, let date else { return }
        let timer = Timer(fire: date.addingTimeInterval(1), interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.rescheduleIfNeeded() }
        }
        RunLoop.main.add(timer, forMode: .common)
        topUpTimer = timer
        #endif
    }

    /// Retour dans l'app et fin de synchro (annoncée jusqu'à trois fois) :
    /// la passe complète, qui lit et analyse toutes les notes sur le fil principal,
    /// ne se refait que si la base a changé depuis la dernière (une écriture, ici ou
    /// reçue), si le fuseau a changé, ou si l'heure d'une nouvelle passe est
    /// arrivée (`nextTopUp`). Rend vrai si elle a eu lieu.
    @discardableResult
    func rescheduleIfNeeded(now: Date = Date()) -> Bool {
        guard center != nil else { return false }
        if let lastPass, lastPass == Self.passStamp(), !(nextTopUp.map { $0 <= now } ?? false) { return false }
        rescheduleAll(now: now)
        return true
    }

    /// Ce qui ferait changer une passe complète, hors du temps qui passe : la base
    /// ouverte, ses écritures (`total_changes()` compte celles de sa connexion,
    /// la seule de l'app ; `data_version` celles d'un autre processus) et le fuseau.
    private struct PassStamp: Equatable {
        let database: ObjectIdentifier
        let changes: Int64
        let dataVersion: Int64
        let timeZone: String
    }

    private static func passStamp() -> PassStamp? {
        let queue = DatabaseManager.shared.getDBQueue()
        guard let counts = try? queue.read({ db -> (Int64, Int64) in
            (try Int64.fetchOne(db, sql: "SELECT total_changes()") ?? 0,
             try Int64.fetchOne(db, sql: "PRAGMA data_version") ?? 0)
        }) else { return nil }
        return PassStamp(database: ObjectIdentifier(queue), changes: counts.0, dataVersion: counts.1,
                         timeZone: TimeZone.current.identifier)
    }

    /// Fenêtre des rappels répétés sur Mac et iPhone : les occurrences des 30
    /// prochains jours, 50 au plus par ligne (docs/RAPPELS-REPETES.md).
    nonisolated static let repeatWindow: TimeInterval = 30 * 24 * 3600
    nonisolated static let repeatsPerLine = 50

    /// Chaque occurrence à programmer, comme un rappel à son heure (l'ancre et
    /// la répétition gardées). Un rappel simple reste tel quel, passé compris.
    /// Une ligne dont la prochaine fois tombe au-delà de la fenêtre (rappel
    /// annuel, « tous les 45 jours ») programme quand même cette prochaine fois.
    nonisolated static func occurrences(of reminders: [Reminder], now: Date, calendar: Calendar = .current) -> [Reminder] {
        reminders.flatMap { reminder -> [Reminder] in
            guard reminder.repeating != nil else { return [reminder] }
            var dates = reminder.occurrences(after: now, through: now.addingTimeInterval(repeatWindow), limit: repeatsPerLine, calendar: calendar)
            if dates.isEmpty { dates = reminder.occurrences(after: now, limit: 1, calendar: calendar) }
            return dates.map { Reminder(at: $0, kinds: reminder.kinds, repeating: reminder.repeating, stamp: reminder.stamp) }
        }
    }

    /// Les demandes en attente à retirer : celles qui concernent ces rappels et
    /// ne sont plus voulues.
    nonisolated static func stale(pending: [String], wanted: Set<String>,
                                  concerning: (String) -> Bool) -> [String] {
        pending.filter { concerning($0) && !wanted.contains($0) }
    }

    /// Identifiant d'un rappel de note (« uuid|AAAA-MM-JJ HH:MM »), pas d'un minuteur iOS (« timer-… »).
    nonisolated static func isReminderIdentifier(_ identifier: String) -> Bool {
        identifier.range(of: #"^[^|]+\|\d{4}-\d{2}-\d{2} \d{2}:\d{2}(?: [+-]\d{2}:\d{2})?$"#, options: .regularExpression) != nil
    }

    /// false : les notifications d'AlphaNote sont refusées (Réglages Système) ;
    /// les rappels ne s'afficheront pas. nil : pas encore demandé.
    private(set) var notificationsAllowed: Bool?

    /// Demande l'autorisation (le système ne la pose qu'une fois) et rend la
    /// réponse sur le fil principal ; nil sans centre (tests, `swift run`).
    func checkPermission(_ completion: @escaping @MainActor (Bool?) -> Void) {
        guard let center else { completion(nil); return }
        center.askPermission { granted in
            Task { @MainActor in
                self.notificationsAllowed = granted
                completion(granted)
            }
        }
    }

    private func schedule(_ planned: [Planned], titles: [String: String], on center: ReminderCenter, now: Date = Date()) {
        let future = planned.filter { $0.reminder.at > now }
        guard !future.isEmpty else { return }
        checkPermission { _ in }
        for item in future {
            let body = Self.notificationContent(words: titles[item.noteUUID] ?? "", reminder: item.reminder)
            center.schedule(UNNotificationRequest(identifier: item.identifier, content: body,
                                                  trigger: Self.trigger(for: item.reminder.at, now: now)))
        }
    }

    /// À l'heure d'horloge (elle suit un changement de fuseau) ; une heure
    /// d'horloge vécue deux fois qui ne désigne pas cet instant (la seconde
    /// 02:30 d'octobre) est programmée par le temps qui reste.
    nonisolated static func trigger(for at: Date, now: Date) -> UNNotificationTrigger {
        let calendar = Reminders.gregorian()
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: at)
        if calendar.date(from: parts) != at {
            return UNTimeIntervalNotificationTrigger(timeInterval: max(1, at.timeIntervalSince(now)), repeats: false)
        }
        return UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
    }

    /// Le contenu programmé : les mots seulement si le réglage le permet
    /// (décision 7), mêmes textes qu'Android (`ReminderNotificationText`).
    nonisolated static func notificationContent(words: String, reminder: Reminder,
                                                showWords: Bool = ReminderNotificationText.showsWords) -> UNMutableNotificationContent {
        let body = UNMutableNotificationContent()
        let text = ReminderNotificationText.content(words: words, at: reminder.at, showWords: showWords)
        body.title = text.title
        body.body = text.body
        body.interruptionLevel = .timeSensitive
        body.userInfo = [kindsKey: reminder.kinds.map(\.rawValue), anchorKey: reminder.stamp]
        // Rappel répété : le bouton « Arrêter » (retire la répétition de la note).
        if reminder.repeating != nil { body.categoryIdentifier = repeatCategory }
        body.sound = reminder.kinds.contains(.sonnerie) ? .default : nil
        return body
    }

    nonisolated static func stamp(_ date: Date) -> String {
        Reminders.formatter().string(from: date)
    }

    /// « +01:00 » : le décalage UTC de cet instant, dans le fuseau du moment.
    nonisolated static func offset(_ date: Date) -> String {
        let seconds = TimeZone.current.secondsFromGMT(for: date)
        return String(format: "%@%02d:%02d", seconds < 0 ? "-" : "+", abs(seconds) / 3600, abs(seconds) % 3600 / 60)
    }

    // MARK: - « Arrêter »

    /// Les boutons des notifications d'AlphaNote : « Arrêter » sur un rappel
    /// répété, « Arrêter la répétition » sur une alarme répétée (iPhone).
    static func registerCategories() {
        guard let center = systemCenter else { return }
        // iPhone : l'app s'ouvre pour écrire la note (elle peut ne pas tourner).
        #if os(iOS)
        let options: UNNotificationActionOptions = [.foreground]
        #else
        let options: UNNotificationActionOptions = []
        #endif
        let stop = UNNotificationAction(identifier: stopAction, title: "Arrêter", options: options)
        var categories: Set<UNNotificationCategory> = [
            UNNotificationCategory(identifier: repeatCategory, actions: [stop], intentIdentifiers: [], options: [])
        ]
        let stopAlarm = UNNotificationAction(identifier: stopAction, title: "Arrêter la répétition", options: options)
        categories.insert(UNNotificationCategory(identifier: alarmRepeatCategory, actions: [stopAlarm], intentIdentifiers: [], options: []))
        center.setNotificationCategories(categories)
    }

    nonisolated static let alarmRepeatCategory = "alphanote.alarm.repeat"

    /// La note et l'ancre d'une notification de rappel (« uuid|… » et l'ancre écrite).
    nonisolated static func anchor(of userInfo: [AnyHashable: Any]) -> String? {
        userInfo[anchorKey] as? String
    }

    nonisolated static func stopTarget(identifier: String, anchor: String?) -> (noteUUID: String, anchor: String)? {
        guard let anchor, !anchor.isEmpty,
              let uuid = identifier.split(separator: "|", maxSplits: 1).first else { return nil }
        return (String(uuid), anchor)
    }

    /// Réponse à une notification (Mac ; sur iPhone, TimerNotifier la transmet).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let identifier = response.notification.request.identifier
        let anchor = Self.anchor(of: response.notification.request.content.userInfo)
        let action = response.actionIdentifier
        Task { @MainActor in
            self.handle(action: action, identifier: identifier, anchor: anchor)
            completionHandler()
        }
    }

    /// « Arrêter » touché : la note perd la répétition de cette ligne.
    func handle(action: String, identifier: String, anchor: String?) {
        guard action == Self.stopAction, let target = Self.stopTarget(identifier: identifier, anchor: anchor) else { return }
        if let onStopRepeat { onStopRepeat(target.noteUUID, target.anchor) } else { pendingStops.append((target.noteUUID, target.anchor)) }
    }

    // MARK: - Présentation quand AlphaNote tourne

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let kinds = Self.kinds(of: notification)
        Task { @MainActor in self.playSonnerie(for: kinds) }
        completionHandler(Self.presentationOptions(for: kinds))
    }

    /// Natures du rappel portées par la notification (vide : notification sans nos données).
    nonisolated static func kinds(of notification: UNNotification) -> [ReminderKind] {
        (notification.request.content.userInfo[kindsKey] as? [String] ?? []).compactMap { ReminderKind(rawValue: $0) }
    }

    /// La sonnerie choisie joue une fois ; le son système est alors coupé.
    func playSonnerie(for kinds: [ReminderKind]) {
        if kinds.contains(.sonnerie) { alarm.play(AlarmSound.current, loop: false) }
    }

    nonisolated static func presentationOptions(for kinds: [ReminderKind]) -> UNNotificationPresentationOptions {
        var options: UNNotificationPresentationOptions = [.banner, .list]
        // Sans nature connue (notification sans nos données), le son système reste joué.
        // Avec « sonnerie », la sonnerie de l'app remplace le son système (plus haut).
        if kinds.isEmpty { options.insert(.sound) }
        return options
    }
}
