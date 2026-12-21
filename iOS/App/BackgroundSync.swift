import UIKit

/// iOS suspend l'app quelques secondes après son passage en arrière-plan. La
/// synchro différée de 30 s qui suit une modification n'aurait alors lieu qu'au
/// retour au premier plan : l'autre appareil ne verrait rien entre-temps. On
/// demande donc du temps à iOS (une trentaine de secondes) pour la faire partir
/// tout de suite ; s'il le reprend avant la fin, la passe est coupée et le
/// retour au premier plan la relance.
@MainActor
enum BackgroundSync {
    private static var taskID = UIBackgroundTaskIdentifier.invalid

    /// À appeler une fois les sauvegardes en attente écrites (elles annoncent
    /// leur changement à la synchro).
    static func pushPendingChanges() {
        let engine = SyncEngine.shared
        guard engine.hasWorkBeforeSuspension, taskID == .invalid else { return }
        taskID = UIApplication.shared.beginBackgroundTask(withName: "AlphaNote synchro") {
            // Appelé sur le fil principal, avant la suspension : couper la
            // passe et rendre le temps tout de suite.
            MainActor.assumeIsolated {
                engine.cancelForSuspension()
                finish()
            }
        }
        Task { @MainActor in
            await engine.flushPendingLocalChange()
            finish()
        }
    }

    private static func finish() {
        guard taskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(taskID)
        taskID = .invalid
    }
}
