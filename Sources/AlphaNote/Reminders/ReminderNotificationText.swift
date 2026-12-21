import Foundation

/// Texte de la notification d'un rappel, le même sur Mac, iPhone et Android
/// (reminders/ReminderNotificationText.kt) : cas partagés dans
/// docs/vectors/reminder-notifications.json.
///
/// Les mots du rappel sont le titre affiché de la note : un rappel demandé
/// dans la barre crée une note dont la première ligne est la tâche, au-dessus
/// de la ligne « rappel … ». Décision 7 : ils ne vont sur l'écran verrouillé
/// et dans l'historique des notifications que si le réglage « Afficher le
/// texte des rappels sur l'écran verrouillé » est activé (désactivé par
/// défaut). Sur Mac et iPhone, la notification entière est alors générique :
/// le système n'offre pas de version publique distincte.
enum ReminderNotificationText {
    /// Clé UserDefaults du réglage ; absente : désactivé.
    static let showWordsKey = "reminderWordsOnLockScreen"
    static let hiddenTitle = "Rappel AlphaNote"

    static var showsWords: Bool { UserDefaults.standard.bool(forKey: showWordsKey) }

    /// Titre et corps de la notification d'un rappel de `words` à `at`.
    static func content(words: String, at: Date, showWords: Bool = showsWords,
                        calendar: Calendar = .current) -> (title: String, body: String) {
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = showWords ? (trimmed.isEmpty ? "Rappel" : trimmed) : hiddenTitle
        return (title, "Rappel de \(clock(at, calendar: calendar))")
    }

    /// Le texte d'une fin de minuteur ou d'alarme (iPhone, app suspendue) :
    /// le titre de la note, ou « AlphaNote » sans lui ou quand le réglage cache les mots.
    static func timerBody(noteTitle: String?, showWords: Bool = showsWords) -> String {
        guard showWords, let title = noteTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            return "AlphaNote"
        }
        return title
    }

    static func clock(_ date: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
