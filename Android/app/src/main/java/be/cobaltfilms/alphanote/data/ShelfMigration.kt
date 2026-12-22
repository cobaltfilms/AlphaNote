package be.cobaltfilms.alphanote.data

import android.content.Context
import android.content.SharedPreferences
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Passage aux étagères (décision Q2 de Paul, docs/ETAGERES-HORS-CONTENU.md §2) :
 * avant la première synchro, Nextcloud ou Wi-Fi, chaque ligne « thème : … »
 * devient l'étagère de sa note ([NoteRepository.migrateShelves], une
 * transaction). Elle tourne à chaque lancement (une fois par processus) : une
 * ligne écrite par une 0.7.0 rouverte entre-temps, ou tapée ici avant que
 * l'app ne soit tuée, est reprise aux mêmes règles. Elle ne touche qu'aux notes
 * jamais rangées (shelfUpdatedAt nul) : rejouée, elle ne change rien. Le repère
 * `shelvesMigratedV1`, posé après la première réussite, ne sert plus qu'à le savoir.
 *
 * Chaque passe de synchro ([be.cobaltfilms.alphanote.sync.SyncEngine],
 * [be.cobaltfilms.alphanote.sync.LanSyncCoordinator]) l'attend d'abord : une
 * synchro lancée hors de l'app (bouton d'une notification) ne peut pas la devancer.
 */
class ShelfMigrationGate(
    private val prefs: SharedPreferences,
    private val migrate: suspend () -> Int
) {
    private val mutex = Mutex()
    @Volatile private var done = false

    /** Rend le nombre de notes rangées par cet appel (0 si déjà fait). Une erreur remonte : pas de synchro sans migration. */
    suspend fun ensure(): Int {
        if (done) return 0
        return mutex.withLock {
            if (done) return@withLock 0
            val count = migrate()
            if (!prefs.getBoolean(KEY, false)) prefs.edit().putBoolean(KEY, true).commit()
            done = true
            count
        }
    }

    companion object {
        const val KEY = "shelvesMigratedV1"
    }
}

object ShelfMigration {
    @Volatile private var gate: ShelfMigrationGate? = null

    private fun gate(context: Context, repository: NoteRepository): ShelfMigrationGate =
        gate ?: synchronized(this) {
            gate ?: ShelfMigrationGate(
                context.applicationContext.getSharedPreferences("alphanote_shelves", Context.MODE_PRIVATE)
            ) { repository.migrateShelves() }.also { gate = it }
        }

    /** Avant toute synchro (et au lancement) : la migration est faite, une fois par processus. */
    suspend fun ensure(context: Context, repository: NoteRepository): Int = gate(context, repository).ensure()
}
