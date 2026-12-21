package be.cobaltfilms.alphanote.reminders

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import androidx.core.app.NotificationCompat
import be.cobaltfilms.alphanote.R
import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.sync.SyncEngine
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Ce qui suit un « Arrêter » touché dans une notification (rappel répété,
 * alarme répétée), app fermée : la synchro qui porte l'arrêt aux autres
 * appareils, et ce qu'on dit quand la note n'est plus là.
 */
internal object RepeatStop {
    sealed interface Outcome {
        /** La répétition est retirée ; [note] : la note réécrite. */
        data class Stopped(val note: Note) : Outcome
        /** Plus rien à arrêter (déjà fait, ici ou sur un autre appareil). */
        data object AlreadyStopped : Outcome
        /** Note supprimée ou au coffre : rien n'est écrit. */
        data object NotFound : Outcome
    }

    /** Texte de la notification « introuvable » (sans titre : la note peut être au coffre). */
    const val NOT_FOUND_TEXT = "Répétition non arrêtée : la note est supprimée ou au coffre."

    /**
     * Une passe de synchro Nextcloud tout de suite. Un récepteur n'a que
     * quelques secondes : coupée au-delà, la note partira à la prochaine
     * synchro (elle est déjà enregistrée). La synchro locale (LAN) part,
     * elle, à la prochaine ouverture de l'app.
     */
    suspend fun requestSync(context: Context) {
        try {
            withTimeoutOrNull(SYNC_BUDGET_MILLIS) { SyncEngine.syncOnce(context) }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            android.util.Log.w("RepeatStop", "Synchro après l'arrêt non faite", error)
        }
    }

    fun notifyNotFound(context: Context) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        val channelId = "repetition_arret"
        if (manager.getNotificationChannel(channelId) == null) {
            manager.createNotificationChannel(
                NotificationChannel(channelId, "Arrêts de répétition", NotificationManager.IMPORTANCE_DEFAULT).apply { setSound(null, null) }
            )
        }
        val notification = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle("AlphaNote")
            .setContentText(NOT_FOUND_TEXT)
            .setTimeoutAfter(10_000)
            .setAutoCancel(true)
            .build()
        runCatching { manager.notify(channelId, 1, notification) }
    }

    /** goAsync laisse environ 10 s au récepteur ; la note est déjà écrite avant. */
    private const val SYNC_BUDGET_MILLIS = 8_000L
}
