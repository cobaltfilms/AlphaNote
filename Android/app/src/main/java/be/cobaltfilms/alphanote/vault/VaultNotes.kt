package be.cobaltfilms.alphanote.vault

import be.cobaltfilms.alphanote.model.Note

/**
 * Règles d'une note sécurisée à l'écran et à l'écriture, sans Android
 * (testées par VaultNotesTest). Mêmes règles que NoteStore.swift.
 */
object VaultNotes {
    /** Coffre ouvert, mais l'enveloppe ne s'ouvre pas avec le mot de passe de cet appareil. */
    const val UNOPENABLE_MESSAGE = "Cette note a été chiffrée avec un autre mot de passe maître : elle ne s'ouvre pas sur cet appareil et reste intacte."

    /**
     * La note appartient au coffre : en-tête « vault » dans le texte affiché,
     * ou ligne enregistrée scellée. L'en-tête effacé pendant la frappe ne la
     * fait pas sortir du coffre (l'écriture la garde chiffrée) : l'écran non plus.
     */
    fun belongsToVault(shown: Note, stored: Note?): Boolean = shown.isVault || stored?.isVault == true

    /**
     * Écran du coffre plutôt que l'éditeur : coffre fermé, ou texte affiché
     * encore scellé (chiffré avec un autre mot de passe maître). L'éditeur ne
     * reçoit jamais une enveloppe.
     */
    fun showsLockScreen(vaultNote: Boolean, shown: Note, unlocked: Boolean): Boolean =
        vaultNote && (!unlocked || VaultEnvelope.isSealed(shown.content))

    /**
     * Une enveloppe affichée ne se modifie pas : retouchée, elle se lirait
     * encore comme scellée mais ne s'ouvrirait plus, avec aucun mot de passe.
     */
    fun acceptsEdit(shown: Note): Boolean = !VaultEnvelope.isSealed(shown.content)

    /** Au verrouillage : la ligne enregistrée (chiffrée) remplace le texte en clair à l'écran, sauf s'il attend d'être écrit. */
    fun afterLock(shown: Note, stored: Note?, waiting: Boolean): Note =
        if (!waiting && stored != null && belongsToVault(shown, stored)) stored else shown

    /**
     * À chiffrer à l'ouverture du coffre : note « vault » restée en clair
     * (texte partagé, import, synchro), ou enveloppe de l'ancien format dont la
     * ligne de titre garde du texte. L'en-tête est relu : une ligne écrite par
     * une version d'avant (« vault » puis U+2028, mot-clé enregistré vide) l'est aussi.
     */
    fun needsSealing(note: Note): Boolean =
        !note.isDeleted && note.content.isNotEmpty() &&
            (((note.keyword == VaultEnvelope.KEYWORD || note.detectKeyword() == VaultEnvelope.KEYWORD) && !VaultEnvelope.isSealed(note.content)) ||
                VaultEnvelope.needsResealing(note.content))

    /** Titre et texte d'où lire les rappels : aucun pour une note sécurisée (ceux d'avant son entrée au coffre sont annulés). */
    fun reminderSource(note: Note): Pair<String, String> = if (note.isVault) "" to "" else note.effectiveTitle to note.content

    /** Mise en place sur un deuxième appareil : notes que ce mot de passe n'ouvre pas. */
    fun unopenableNotice(count: Int): String? = when {
        count <= 0 -> null
        count == 1 -> "Coffre ouvert. Une note sécurisée a été chiffrée avec un autre mot de passe maître : elle reste intacte, mais ne s'ouvre pas ici."
        else -> "Coffre ouvert. $count notes sécurisées ont été chiffrées avec un autre mot de passe maître : elles restent intactes, mais ne s'ouvrent pas ici."
    }

    const val PASSWORD_NOT_SAVED = "Le Keystore d'Android a refusé d'enregistrer le mot de passe maître (jamais en clair) : le coffre reste ouvert pour cette session, il sera redemandé ensuite."
}
