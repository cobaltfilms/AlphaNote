package be.cobaltfilms.alphanote

import android.content.Intent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Texte partagé depuis une autre app : une seule note par partage. L'activité
 * recréée (rotation, mode sombre, taille du texte, retour après la mort du
 * processus) ou relancée depuis les apps récentes retrouve le même Intent :
 * avant, chaque fois une seconde note identique.
 */
class SharedTextIntentTest {
    private fun read(text: String? = "https://exemple.org/article", flags: Int = 0, restored: Boolean = false,
                     action: String? = Intent.ACTION_SEND, type: String? = "text/plain") =
        SharedTextIntent.textToImport(action, type, text, flags, restored)

    @Test
    fun aNewShareIsImportedOnce() {
        assertEquals("https://exemple.org/article", read())
        assertEquals("pain, lait", read(text = "  pain, lait \n"))
    }

    /** Rotation, mode sombre, retour après la mort du processus : l'état sauvegardé est là, le partage a déjà fait sa note. */
    @Test
    fun aRecreatedActivityDoesNotImportItAgain() {
        assertNull(read(restored = true))
    }

    /** Relancée depuis les apps récentes après un retour arrière : l'Intent de départ est rejoué, sans état sauvegardé. */
    @Test
    fun aRelaunchFromRecentsDoesNotImportItAgain() {
        assertNull(read(flags = Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY))
        assertNull(read(flags = Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY or Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    @Test
    fun onlyNonEmptyPlainTextIsImported() {
        assertNull(read(action = Intent.ACTION_MAIN))
        assertNull(read(type = "image/png"))
        assertNull(read(text = null))
        assertNull(read(text = "  \n "))
    }
}
