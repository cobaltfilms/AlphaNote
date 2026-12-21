import Foundation
import GRDB
import UserNotifications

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
    static let shared = ReminderScheduler()

    // UNUserNotificationCenter exige une vraie application (.app) : absente sous `swift test` ou `swift run`.
    private static var systemCenter: UNUserNotificationCenter? {
        Bundle.main.bundlePath.hasSuffix(".app") ? UNUserNotificationCenter.current() : nil
    }
    private let injectedCenter: ReminderCenter?
    private var center: ReminderCenter? { injectedCenter ?? Self.systemCenter }
    private let alarm = AlarmPlayer()
    private nonisolated static let kindsKey = "kinds"
    private static let separator = "|"
    /// Nombre de rappels programmés à la fois (nil : tous).
    private let limit: Int?
    /// Heure du plus lointain rappel programmé quand la limite en laisse
    /// d'autres attendre leur place (nil : tous sont programmés).
    private var horizon: Date?
    /// État de la base lu juste avant la dernière passe complète faite d'après
    /// elle (nil : à refaire), et heure du plus proche rappel programmé quand
    /// d'autres attendent leur place : passée, l'un a sonné, une place est libre.
    private var lastPass: PassStamp?
    private var nextTopUp: Date?

    /// `center` : un faux centre, en test. `limit` : voir `platformLimit`.
    init(center: ReminderCenter? = nil, limit: Int? = ReminderScheduler.platformLimit) {
        injectedCenter = center
        self.limit = limit
        super.init()
    }

    /// iOS garde au plus 64 notifications en attente par app : au-delà, les
    /// demandes sont perdues sans un mot, et le minuteur lancé ensuite ne
    /// sonnerait pas app suspendue. Les rappels y sont donc programmés par
    /// les 50 plus proches, la place restante est celle des minuteurs.
    nonisolated static var platformLimit: Int? {
        #if os(iOS)
        return 50
        #else
        return nil
        #endif
    }

    /// À appeler une fois au lancement : reprogramme tout, et à chaque
    /// synchro. Sur le Mac, prend aussi la délégation (sonnerie de l'app
    /// quand AlphaNote est au premier plan) ; sur iOS, TimerNotifier la garde
    /// et présente les rappels de la même façon.
    func start(takingDelegation: Bool = true) {
        if takingDelegation, injectedCenter == nil { Self.systemCenter?.delegate = self }
        rescheduleAll()
        NotificationCenter.default.addObserver(forName: .alphaNoteDidSync, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.rescheduleIfNeeded() }
        }
    }

    /// Remplace les rappels de la note par ceux de son texte.
    /// Une note sécurisée n'a jamais de rappel : son texte est chiffré.
    /// Titre affiché de la note (sa première ligne sans titre écrit), comme
    /// Android : un rappel demandé dans la barre (« rappel demain à 9h :
    /// appeler Marc ») porte sa tâche dans la notification.
    func sync(note: Note) {
        sync(noteUUID: note.uuid, title: note.effectiveTitle, content: note.content, isVault: note.isVault)
    }

    func sync(noteUUID: String, title: String, content: String, isVault: Bool) {
        guard let center else { return }
        let parsed = isVault ? [] : Reminders.parse(content)
        // Au-delà du plus lointain rappel programmé, il attend sa place (rescheduleAll).
        let reminders = horizon.map { last in parsed.filter { $0.at <= last } } ?? parsed
        let prefix = noteUUID + Self.separator
        let wanted = Set(reminders.map { prefix + Self.stamp($0.at) })
        // Seuls les rappels qui ne sont plus dans le texte sont retirés : un
        // rappel inchangé est simplement reprogrammé (même identifiant, la
        // demande est remplacée). Tout retirer puis tout rajouter le perdait :
        // le retrait, lu avant l'ajout, arrivait après lui.
        center.pendingIdentifiers { pending in
            let stale = Self.stale(pending: pending, wanted: wanted) { $0.hasPrefix(prefix) }
            if !stale.isEmpty { center.removePending(stale) }
        }
        schedule(reminders, noteUUID: noteUUID, title: title, on: center)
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
        var wanted = Set<String>()
        var upcoming: [String: Date] = [:]
        var withReminders: [(note: Note, reminders: [Reminder])] = []
        for note in notes where !note.isVault && note.content.localizedCaseInsensitiveContains("rappel") {
            let reminders = Reminders.parse(note.content)
            withReminders.append((note, reminders))
            for reminder in reminders {
                let identifier = note.uuid + Self.separator + Self.stamp(reminder.at)
                // Passé : gardé s'il attend encore d'être délivré, pas reprogrammé.
                if reminder.at > now { upcoming[identifier] = reminder.at } else { wanted.insert(identifier) }
            }
        }
        // Les plus proches seulement quand le système limite les demandes en
        // attente (iOS) ; les suivants prennent la place de ceux qui ont sonné
        // au prochain passage (lancement, retour dans l'app, synchro).
        let chosen = Self.nearest(upcoming, limit: limit)
        wanted.formUnion(chosen)
        horizon = chosen.count < upcoming.count ? chosen.compactMap { upcoming[$0] }.max() : nil
        nextTopUp = horizon == nil ? nil : chosen.compactMap { upcoming[$0] }.min()
        for (note, reminders) in withReminders {
            let kept = reminders.filter { chosen.contains(note.uuid + Self.separator + Self.stamp($0.at)) }
            schedule(kept, noteUUID: note.uuid, title: note.effectiveTitle, on: center, now: now)
        }
        guard removesStale else { return }
        center.pendingIdentifiers { pending in
            let stale = Self.stale(pending: pending, wanted: wanted, concerning: Self.isReminderIdentifier)
            if !stale.isEmpty { center.removePending(stale) }
        }
    }

    /// Retour dans l'app (iOS) et fin de synchro (annoncée jusqu'à trois fois) :
    /// la passe complète, qui lit et analyse toutes les notes sur le fil principal,
    /// ne se refait que si la base a changé depuis la dernière (une écriture, ici ou
    /// reçue), si le fuseau a changé, ou si un rappel programmé a sonné alors que
    /// d'autres attendaient leur place (les `limit` plus proches). Rend vrai si elle a eu lieu.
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

    /// Les rappels à programmer parmi ceux à venir (identifiant → heure) :
    /// tous, ou les `limit` plus proches.
    nonisolated static func nearest(_ upcoming: [String: Date], limit: Int?) -> Set<String> {
        guard let limit, upcoming.count > limit else { return Set(upcoming.keys) }
        return Set(upcoming.sorted { ($0.value, $0.key) < ($1.value, $1.key) }.prefix(limit).map(\.key))
    }

    /// Les demandes en attente à retirer : celles qui concernent ces rappels et
    /// ne sont plus voulues.
    nonisolated static func stale(pending: [String], wanted: Set<String>,
                                  concerning: (String) -> Bool) -> [String] {
        pending.filter { concerning($0) && !wanted.contains($0) }
    }

    /// Identifiant d'un rappel de note (« uuid|AAAA-MM-JJ HH:MM »), pas d'un minuteur iOS (« timer-… »).
    nonisolated static func isReminderIdentifier(_ identifier: String) -> Bool {
        identifier.range(of: #"^[^|]+\|\d{4}-\d{2}-\d{2} \d{2}:\d{2}$"#, options: .regularExpression) != nil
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

    private func schedule(_ reminders: [Reminder], noteUUID: String, title: String, on center: ReminderCenter, now: Date = Date()) {
        let future = reminders.filter { $0.at > now }
        guard !future.isEmpty else { return }
        checkPermission { _ in }
        for reminder in future {
            let body = UNMutableNotificationContent()
            body.title = title.isEmpty ? "Rappel" : title
            body.body = "Rappel de \(Self.clock(reminder.at))"
            body.interruptionLevel = .timeSensitive
            body.userInfo = [Self.kindsKey: reminder.kinds.map(\.rawValue)]
            body.sound = reminder.kinds.contains(.sonnerie) ? .default : nil
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: reminder.at)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            let identifier = noteUUID + Self.separator + Self.stamp(reminder.at)
            center.schedule(UNNotificationRequest(identifier: identifier, content: body, trigger: trigger))
        }
    }

    private static func stamp(_ date: Date) -> String {
        Reminders.formatter().string(from: date)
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

    private static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
