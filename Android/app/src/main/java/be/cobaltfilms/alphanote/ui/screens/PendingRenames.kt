package be.cobaltfilms.alphanote.ui.screens

import kotlinx.coroutines.Job
import kotlinx.coroutines.joinAll

/**
 * Renommages lancés et pas encore écrits. Le nettoyage des notes vides les
 * attend : une note nouvelle dont seul le titre vient d'être tapé, puis
 * Retour, n'a encore ni texte ni titre dans la base quand la liste revient,
 * et le nettoyage l'effaçait avec le titre (w5-a3).
 */
class PendingRenames {
    private val jobs = mutableSetOf<Job>()

    fun track(job: Job) {
        synchronized(jobs) { jobs += job }
        job.invokeOnCompletion { synchronized(jobs) { jobs -= job } }
    }

    /** Rend la main quand tous les renommages lancés avant l'appel sont écrits. */
    suspend fun awaitAll() {
        synchronized(jobs) { jobs.toList() }.joinAll()
    }
}
