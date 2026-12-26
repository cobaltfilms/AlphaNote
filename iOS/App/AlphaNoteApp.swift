import SwiftUI
import UserNotifications

/// Réglages propres à l'interface (mêmes clés que macOS quand elles existent).
enum AppSettings {
    static let themeKey = "theme"                    // system | light | dark
    static let autoCleanupKey = "autoCleanup"        // notes vides supprimées à l'ouverture de la liste
    static let confirmDeleteKey = "confirmDelete"    // confirmation avant de supprimer une note non vide
    static let fontSizeKey = "fontSize"
    static let listCheckTriggerKey = "listCheckTrigger"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            themeKey: "system",
            autoCleanupKey: true,
            confirmDeleteKey: true,
            fontSizeKey: 17.0,
            listCheckTriggerKey: "/x",
            ColorTheme.storageKey: ColorTheme.or.rawValue,
            AlarmSound.storageKey: AlarmSound.minuterie.rawValue
        ])
    }

    static func colorScheme(for raw: String) -> ColorScheme? {
        switch raw {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}

@main
struct AlphaNoteApp: App {
    @StateObject private var store = NoteStore()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppSettings.themeKey) private var theme = "system"
    @AppStorage(ColorTheme.storageKey) private var colorTheme = ColorTheme.or.rawValue
    @State private var showSettings = false
    /// La base ne s'ouvre pas : dit au lancement (l'app tourne sur une base
    /// vide en mémoire, sans synchro ; le fichier n'est pas touché).
    @State private var showDatabaseProblem = false

    /// Les tests unitaires tournent dans l'app (hôte de test) : son travail de
    /// lancement n'a pas lieu, ni dans `init`, ni à l'apparition de la scène, ni
    /// quand elle devient active (en retard, il écrivait dans la base en mémoire
    /// qu'un test venait d'installer). Les tests d'interface lancent l'app
    /// normalement.
    private let hostsUnitTests = UnitTestHost.isHostingUnitTests()

    init() {
        AppSettings.registerDefaults()
        guard !hostsUnitTests else { return }
        DatabaseManager.shared.setup()
        _showDatabaseProblem = State(initialValue: DatabaseManager.shared.isTemporary)
        TimerNotifier.shared.install()
        // Rappels reçus par synchro ou écrits ailleurs : programmés au
        // lancement et après chaque synchro. TimerNotifier reste le délégué.
        ReminderScheduler.shared.start(takingDelegation: false)
        // Tests d'interface : coffre vierge (le trousseau du simulateur persiste).
        if ProcessInfo.processInfo.arguments.contains("-resetVault") {
            VaultKeyring.shared.forget()
        }
    }

    var body: some Scene {
        WindowGroup {
            if hostsUnitTests {
                // Ni liste ni base : le nettoyage des notes vides à l'apparition
                // de la liste aurait vidé la base d'un test.
                Color.clear
            } else {
                rootView
            }
        }
        .onChange(of: scenePhase) { _, phase in
            guard !hostsUnitTests else { return }
            handle(phase)
        }
    }

    private var rootView: some View {
        NoteListView(showSettings: $showSettings)
            .environmentObject(store)
            .preferredColorScheme(AppSettings.colorScheme(for: theme))
            .tint(Palette.accentColor)
            .id(colorTheme) // nouvelles couleurs : on reconstruit les vues
            // Hors du sous-arbre reconstruit : changer de couleurs depuis
            // les Réglages ne les referme pas.
            .sheet(isPresented: $showSettings) {
                SettingsView()
                    .environmentObject(store)
                    .tint(Palette.accentColor)
            }
            .alert("La base de notes ne s'ouvre pas", isPresented: $showDatabaseProblem) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Le fichier n'a pas été modifié. AlphaNote démarre avec une base vide : rien de ce qui sera écrit maintenant ne sera conservé, et la synchronisation est arrêtée. Ferme complètement l'app puis rouvre-la pour réessayer.")
            }
            .onAppear {
                store.loadNotes()
                store.handleStopRequests()
                // Une réunion que l'app n'a pas pu finir (fermée, plantée).
                MeetingController.shared.recover(store: store)
                SyncEngine.shared.start()
                SharedInbox.importPending(into: store)
            }
            .onReceive(NotificationCenter.default.publisher(for: .alphaNoteDidSync)) { _ in
                store.flushPendingSaves()
                store.loadNotes()
            }
            // Notes sécurisées partagées coffre fermé : importées à son
            // ouverture. Pas `$isUnlocked` : il prévient avant le
            // changement, le coffre s'y lit encore fermé.
            .onReceive(VaultKeyring.shared.didUnlock) { _ in
                SharedInbox.importPending(into: store)
            }
    }

    private func handle(_ phase: ScenePhase) {
        switch phase {
        case .active:
            SharedInbox.importPending(into: store)
            // Fuseau changé pendant que l'app était suspendue : les
            // alarmes armées se recalent sur l'heure du lieu.
            TimerRegistry.shared.followTimeZoneChange()
            // Rappels sonnés entre-temps : les suivants prennent leur place
            // (iOS garde au plus 64 notifications en attente). Sans note
            // changée ni rappel sonné depuis la dernière passe, rien n'est relu ;
            // la synchro lancée ensuite fait de même (w5-p2).
            ReminderScheduler.shared.rescheduleIfNeeded()
            SyncEngine.shared.runManualSync()
        case .background:
            // Rien ne doit rester en attente quand iOS suspend l'app, et
            // le coffre se referme.
            store.flushPendingSaves()
            VaultKeyring.shared.lock()
            // La synchro différée de 30 s ne passerait pas : iOS suspend
            // l'app d'ici quelques secondes. Elle part maintenant.
            BackgroundSync.pushPendingChanges()
        default:
            break
        }
    }
}
