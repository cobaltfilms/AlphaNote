package be.cobaltfilms.alphanote.ui.screens

import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.ui.screens.OpenNoteRefresh.Action
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * La note ouverte quand une synchro (Wi-Fi, Nextcloud) a réécrit sa ligne :
 * mêmes scénarios que NoteStoreRefreshTests.swift (macOS, iOS).
 */
class OpenNoteRefreshTest {
    private val phone = "android-test-phone"
    private val mac = "mac-test"
    private val open = Note(id = 7, uuid = "note-7", content = "courses\npain", lastModifiedByDeviceId = phone,
        createdAt = 1_800_000_000_000, updatedAt = 1_800_000_000_000)

    private fun decide(stored: Note?, editing: Boolean = false, shown: Note? = open) =
        OpenNoteRefresh.decide(shown, stored, editing, phone)

    /** Le Mac a ajouté des éléments : l'écran les montre (avant : l'ancien texte, réécrit à la frappe suivante). */
    @Test fun aNewerVersionFromAnotherDeviceIsShown() {
        val fromMac = open.copy(content = "courses\npain\nlait\nœufs", updatedAt = open.updatedAt + 60_000, lastModifiedByDeviceId = mac)
        assertEquals(Action.Show(fromMac), decide(fromMac))
    }

    /** Renommée, épinglée ou archivée ailleurs : l'écran le montre aussi. */
    @Test fun otherFieldsFollowToo() {
        val renamed = open.copy(title = "Courses du samedi", isPinned = true, updatedAt = open.updatedAt + 1, lastModifiedByDeviceId = mac)
        assertEquals(Action.Show(renamed), decide(renamed))
    }

    /** Pendant la frappe (pas encore écrite, ou en cours d'écriture), l'écran ne bouge pas : la frappe est la plus récente. */
    @Test fun whatIsBeingTypedIsKept() {
        val fromMac = open.copy(content = "courses\nlait", updatedAt = open.updatedAt + 60_000, lastModifiedByDeviceId = mac)
        assertEquals(Action.Keep, decide(fromMac, editing = true))
    }

    /** Une relecture faite avant notre propre écriture arrive en retard : elle ne remplace rien. */
    @Test fun aReadOlderThanTheScreenIsIgnored() {
        val stale = open.copy(content = "courses", updatedAt = open.updatedAt - 400)
        assertEquals(Action.Keep, decide(stale))
    }

    @Test fun ourOwnSaveChangesNothing() = assertEquals(Action.Keep, decide(open))

    /** Supprimée sur le Mac : l'écran se ferme. Supprimée ici (menu, nettoyage des notes vides) : l'écran part déjà. */
    @Test fun deletedElsewhereClosesTheNote() {
        val deletedOnMac = open.copy(isDeleted = true, deletedAt = open.updatedAt + 1, updatedAt = open.updatedAt + 1, lastModifiedByDeviceId = mac)
        assertEquals(Action.Gone, decide(deletedOnMac))
        assertEquals(Action.Gone, decide(null))
        val deletedHere = deletedOnMac.copy(lastModifiedByDeviceId = phone)
        assertEquals(Action.Keep, decide(deletedHere))
    }

    /** Le message de la liste nomme la note (même texte que macOS et iOS). */
    @Test fun theListSaysWhichNoteWasDeleted() {
        assertEquals("La note « b » a été supprimée sur un autre appareil.", OpenNoteRefresh.deletedElsewhereMessage("b"))
        assertEquals("La note ouverte a été supprimée sur un autre appareil.", OpenNoteRefresh.deletedElsewhereMessage(""))
    }

    /** Rien d'ouvert, ou une autre note pas encore chargée : rien à faire. */
    @Test fun nothingOpenNothingToDo() {
        assertEquals(Action.Keep, decide(open.copy(content = "autre", updatedAt = open.updatedAt + 1), shown = null))
    }

    /**
     * android-ui-8 (w5-a1) : la même note rouverte (rotation, retour) pendant la
     * frappe. La lecture de la base, faite avant la dernière lettre, ne remplace
     * pas l'écran : sinon la frappe suivante repartait de l'ancien texte.
     */
    @Test fun reopeningTheSameNoteKeepsWhatIsBeingTyped() {
        val typed = open.copy(content = "courses\npain\nlai")
        assertEquals(typed, OpenNoteRefresh.opening(shown = typed, loaded = open, typing = true))
        // Rien en attente : la ligne relue (synchro comprise) est montrée.
        assertEquals(open, OpenNoteRefresh.opening(shown = typed, loaded = open, typing = false))
        // Une autre note : toujours celle demandée.
        val other = open.copy(id = 8, uuid = "note-8", content = "autre")
        assertEquals(other, OpenNoteRefresh.opening(shown = typed, loaded = other, typing = true))
        assertEquals(null, OpenNoteRefresh.opening(shown = typed, loaded = null, typing = false))
    }
}
