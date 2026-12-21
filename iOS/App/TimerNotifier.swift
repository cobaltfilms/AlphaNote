import Foundation
import UIKit
import UserNotifications

/// Fin de minuteur quand l'app n'est plus au premier plan : iOS suspend l'app,
/// la sonnerie en boucle de TimerSession ne peut plus jouer. On programme donc
/// une notification locale à l'heure de fin, avec la sonnerie choisie (version
/// .caf d'environ 28 s générée par scripts/ios.sh). Au premier plan, la
/// notification est masquée quand la session sonne elle-même.
///
/// TimerNotifier est le délégué des notifications de l'app : les rappels de
/// notes (ReminderScheduler) sont présentés comme sur le Mac.
@MainActor
final class TimerNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = TimerNotifier()
    private var askedPermission = false

    func install() {
        UNUserNotificationCenter.current().delegate = self
        TimerSession.onStateChange = { [weak self] session in
            self?.update(for: session)
        }
        // Minuteur oublié sans session vivante (note supprimée, archivée ou
        // changée de mode avant d'être rechargée) : sa fin ne sonne plus.
        TimerSession.onForgotten = { noteUUID in
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: Self.identifiers(noteUUID))
            center.removeDeliveredNotifications(withIdentifiers: Self.identifiers(noteUUID))
        }
    }

    private func identifier(_ session: TimerSession) -> String { "timer-\(session.id)" }

    /// Alarme répétée, app suspendue des jours durant : les occurrences
    /// suivantes sont aussi programmées (« timer-uuid#1 »…), sinon seule la
    /// prochaine sonnerait avant qu'on rouvre l'app.
    static let repeatAhead = 6

    nonisolated static func identifiers(_ noteUUID: String) -> [String] {
        TimerRegistry.notificationIdentifiers(noteUUID, ahead: repeatAhead)
    }

    nonisolated static func noteUUID(fromTimerIdentifier identifier: String) -> String {
        TimerRegistry.noteUUID(fromTimerIdentifier: identifier)
    }

    private func update(for session: TimerSession) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: Self.identifiers(session.id))

        // Le titre de la note, lu une fois par changement d'état.
        let title = noteTitle(for: session.id)
        let request: UNNotificationRequest
        // Terminé en retard (app suspendue ou fermée à l'heure de fin) : la
        // notification programmée a déjà sonné, pas de seconde bannière.
        if session.state == .finished, !session.finishedLate, UIApplication.shared.applicationState != .active {
            // L'app tournait encore en arrière-plan (session audio) : elle sonne
            // elle-même, la bannière sert seulement à y revenir.
            request = UNNotificationRequest(identifier: identifier(session), content: content(for: session, sound: nil, title: title), trigger: nil)
        } else if session.state == .running, session.mode != .stopwatch, session.remaining > 0 {
            // Si iOS suspend l'app, c'est cette notification qui sonnera.
            request = UNNotificationRequest(identifier: identifier(session), content: content(for: session, sound: Self.sound(), title: title),
                                            trigger: Self.trigger(for: session))
        } else {
            if session.state != .finished {
                center.removeDeliveredNotifications(withIdentifiers: [identifier(session)])
            }
            return
        }

        var requests = [request]
        if session.state == .running, session.mode == .alarm, let days = session.repeatDays {
            // Budget de 64 : autant d'avance que la place laissée par les rappels et les autres minuteurs.
            let counts = TimerRegistry.shared.armedCounts()
            let ahead = TimerRegistry.alarmLookAhead(armed: max(1, counts.armed), repeating: max(1, counts.repeating),
                                                     maximum: Self.repeatAhead)
            var end = Date().addingTimeInterval(max(1, session.remaining))
            for index in stride(from: 1, through: ahead, by: 1) {
                let from = end.addingTimeInterval(TimerSession.rearmMargin)
                end = from.addingTimeInterval(TimerSession.secondsUntil(session.alarmTime, days: days, from: from))
                let parts = Reminders.gregorian().dateComponents([.year, .month, .day, .hour, .minute, .second], from: end)
                requests.append(UNNotificationRequest(identifier: "\(identifier(session))#\(index)",
                                                      content: content(for: session, sound: Self.sound(), title: title),
                                                      trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
            }
        }
        Task {
            if !askedPermission {
                askedPermission = true
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            for request in requests { try? await center.add(request) }
        }
    }

    /// Un minuteur sonne après sa durée. Une alarme sonne à son heure, à
    /// l'heure du lieu : sa date est donnée sans fuseau, lue dans celui du
    /// moment, et un fuseau changé app suspendue ne la décale pas.
    private static func trigger(for session: TimerSession) -> UNNotificationTrigger {
        guard session.mode == .alarm else {
            return UNTimeIntervalNotificationTrigger(timeInterval: max(1, session.remaining), repeats: false)
        }
        let end = Date(timeIntervalSinceReferenceDate: Date().addingTimeInterval(max(1, session.remaining)).timeIntervalSinceReferenceDate.rounded())
        let parts = Reminders.gregorian().dateComponents([.year, .month, .day, .hour, .minute, .second], from: end)
        return UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
    }

    private func content(for session: TimerSession, sound: UNNotificationSound?, title: String?) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = session.mode == .alarm ? "Alarme \(TimerSession.clock(session.alarmTime))" : "Minuteur terminé"
        // Décision 7 : le titre de la note seulement si le réglage le permet.
        content.body = ReminderNotificationText.timerBody(noteTitle: title)
        content.sound = sound
        content.interruptionLevel = .timeSensitive
        // Alarme répétée : « Arrêter la répétition » (retire les jours de la note).
        if session.mode == .alarm, session.repeatDays != nil {
            content.categoryIdentifier = ReminderScheduler.alarmRepeatCategory
            content.userInfo = ["anchor": ReminderScheduler.alarmAnchor]
        }
        return content
    }

    private func noteTitle(for uuid: String) -> String? {
        Note.fetchAll().first(where: { $0.uuid == uuid }).map(NoteFormatting.displayTitle)
    }

    private static func sound() -> UNNotificationSound {
        let name = "alarm-\(AlarmSound.current == .systeme ? AlarmSound.minuterie.rawValue : AlarmSound.current.rawValue).caf"
        guard Bundle.main.url(forResource: name, withExtension: nil) != nil else { return .default }
        return UNNotificationSound(named: UNNotificationSoundName(name))
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// « Arrêter » (rappel répété) et « Arrêter la répétition » (alarme
    /// répétée, identifiant « timer-uuid ») : la note est réécrite.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        var identifier = request.identifier
        if identifier.hasPrefix("timer-") { identifier = Self.noteUUID(fromTimerIdentifier: identifier) + "|alarm" }
        let action = response.actionIdentifier
        let anchor = ReminderScheduler.anchor(of: request.content.userInfo)
        await ReminderScheduler.shared.handle(action: action, identifier: identifier, anchor: anchor)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let identifier = notification.request.identifier
        guard identifier.hasPrefix("timer-") else {
            // Rappel d'une note : sonnerie de l'app, comme sur le Mac.
            let kinds = ReminderScheduler.kinds(of: notification)
            await ReminderScheduler.shared.playSonnerie(for: kinds)
            return ReminderScheduler.presentationOptions(for: kinds)
        }
        // App au premier plan : la session de la note sonne déjà en boucle.
        // Sans session vivante pour elle, c'est la notification qui sonne.
        let noteUUID = Self.noteUUID(fromTimerIdentifier: identifier)
        return await TimerRegistry.shared.hasLiveSession(noteUUID: noteUUID) ? [] : [.banner, .sound]
    }
}
