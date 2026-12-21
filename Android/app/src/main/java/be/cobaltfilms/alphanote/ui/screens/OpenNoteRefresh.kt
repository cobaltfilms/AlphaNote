package be.cobaltfilms.alphanote.ui.screens

import be.cobaltfilms.alphanote.model.Note

/**
 * La note ouverte face à sa ligne dans la base, réécrite pendant qu'elle est
 * affichée : synchro Wi-Fi ou Nextcloud (automatique ou non), restauration.
 * Règle pure, testée sans Android ; [NoteViewModel.followOpenNote] l'applique.
 */
internal object OpenNoteRefresh {
    sealed interface Action {
        /** Rien à changer à l'écran. */
        data object Keep : Action
        /** La version enregistrée remplace celle de l'écran. */
        data class Show(val note: Note) : Action
        /** Supprimée sur un autre appareil : l'écran se ferme. */
        data object Gone : Action
    }

    /**
     * @param shown la note à l'écran, ou null (aucune, ou pas encore chargée)
     * @param stored sa ligne dans la base, déjà déchiffrée pour l'affichage ; null : effacée
     * @param editing une frappe pas encore écrite, ou en cours d'écriture
     * @param deviceId cet appareil
     */
    fun decide(shown: Note?, stored: Note?, editing: Boolean, deviceId: String): Action {
        // La frappe est la version la plus récente : elle sera écrite telle quelle (texte seulement).
        if (shown == null || editing) return Action.Keep
        if (stored == null) return Action.Gone
        // Relecture faite avant notre dernière écriture, arrivée après elle : déjà dépassée.
        if (stored.updatedAt < shown.updatedAt) return Action.Keep
        // Supprimée ici (menu, nettoyage des notes vides) : l'écran part déjà de lui-même.
        if (stored.isDeleted) return if (stored.lastModifiedByDeviceId != deviceId) Action.Gone else Action.Keep
        return if (stored != shown) Action.Show(stored) else Action.Keep
    }

    /**
     * Note relue par open() (rotation, retour sur la même note) : une frappe pas
     * encore écrite, ou en cours d'écriture, sur cette même note l'emporte sur la
     * ligne lue (plus ancienne qu'elle) ; sinon la frappe suivante repartait de
     * l'ancien texte et les dernières lettres étaient perdues (android-ui-8).
     *
     * @param shown la note à l'écran
     * @param loaded la note relue (ligne déchiffrée, ou copie en attente du coffre) ; null : introuvable
     * @param typing une frappe sur cette note pas encore écrite, ou une écriture en cours
     */
    fun opening(shown: Note?, loaded: Note?, typing: Boolean): Note? =
        if (typing && loaded != null && shown?.id == loaded.id) shown else loaded

    /** Ce que dit la liste quand l'écran s'est fermé : la note est nommée (même texte que NoteStore, macOS et iOS). */
    fun deletedElsewhereMessage(title: String): String {
        val subject = if (title.isEmpty()) "La note ouverte" else "La note « ${if (title.length > 40) title.take(40) + "…" else title} »"
        return "$subject a été supprimée sur un autre appareil."
    }
}
