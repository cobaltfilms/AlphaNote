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
            center.removePendingNotificationRequests(withIdentifiers: ["timer-\(noteUUID)"])
            center.removeDeliveredNotifications(withIdentifiers: ["timer-\(noteUUID)"])
        }
    }

    private func identifier(_ session: TimerSession) -> String { "timer-\(session.id)" }

    private func update(for session: TimerSession) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier(session)])

        let request: UNNotificationRequest
        // Terminé en retard (app suspendue ou fermée à l'heure de fin) : la
        // notification programmée a déjà sonné, pas de seconde bannière.
        if session.state == .finished, !session.finishedLate, UIApplication.shared.applicationState != .active {
            // L'app tournait encore en arrière-plan (session audio) : elle sonne
            // elle-même, la bannière sert seulement à y revenir.
            request = UNNotificationRequest(identifier: identifier(session), content: content(for: session, sound: nil), trigger: nil)
        } else if session.state == .running, session.mode != .stopwatch, session.remaining > 0 {
            // Si iOS suspend l'app, c'est cette notification qui sonnera.
            request = UNNotificationRequest(identifier: identifier(session), content: content(for: session, sound: Self.sound()),
                                            trigger: Self.trigger(for: session))
        } else {
            if session.state != .finished {
                center.removeDeliveredNotifications(withIdentifiers: [identifier(session)])
            }
            return
        }

        Task {
            if !askedPermission {
                askedPermission = true
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            try? await center.add(request)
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
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: end)
        return UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
    }

    private func content(for session: TimerSession, sound: UNNotificationSound?) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = session.mode == .alarm ? "Alarme \(TimerSession.clock(session.alarmTime))" : "Minuteur terminé"
        content.body = noteTitle(for: session.id) ?? "AlphaNote"
        content.sound = sound
        content.interruptionLevel = .timeSensitive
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
        let noteUUID = String(identifier.dropFirst("timer-".count))
        return await TimerRegistry.shared.hasLiveSession(noteUUID: noteUUID) ? [] : [.banner, .sound]
    }
}
