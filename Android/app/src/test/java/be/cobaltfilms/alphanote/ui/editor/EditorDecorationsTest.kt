package be.cobaltfilms.alphanote.ui.editor

import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.TextFieldValue
import be.cobaltfilms.alphanote.ai.NoteMode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Règles de l'éditeur Android, mêmes cas que SharedCoreTests.swift et NoteEditorTests.swift (macOS). */
class EditorDecorationsTest {

    /**
     * Ni rappel, ni thème, ni image n'a de case : cocher la ligne d'un rappel y ajoutait « /x »,
     * elle ne se lisait plus et le rappel était annulé sans un mot (editor-A1, editor-11).
     */
    @Test
    fun onlyListItemsGetABox() {
        val text = "list: Courses\n- pain\n![image](att:a.jpg)\nrappel 2026-12-21 09:00 : notification\nthème : Maison\n# Frais\n// promo\nlait /x"
        val items = EditorDecorations.itemLines(text, "/x")
        assertEquals(listOf("- pain", "lait /x"), items.map { text.substring(it.start, it.end) })
        assertEquals(listOf(false, true), items.map { it.checked })
    }

    /** Une case seulement pour un élément de liste : même table que SharedCoreTests.testListItemPredicate. */
    @Test
    fun listItemPredicate() {
        for (item in listOf("- pain", "lait", "  * beurre /x", "rappel demain matin", "théière", "list")) {
            assertTrue(item, EditorDecorations.isListItem(item))
        }
        for (other in listOf(
            "", "  \t", "\r", "# Rayon frais", "## Boissons", "// à vérifier",
            "rappel 2026-12-21 09:00 : notification", "  Rappel 2026-12-21 09:00 : notification, sonnerie",
            "thème : Maison", "Thème: Maison", "![image](att:a.jpg)", "  ![audio](att:b.m4a)\r"
        )) {
            assertFalse(other, EditorDecorations.isListItem(other))
        }
        assertFalse(EditorDecorations.isListItem("list: Courses", isFirstLine = true))
        assertFalse(EditorDecorations.isListItem("list\r", isFirstLine = true))
        assertTrue("une référence dans du texte est du texte", EditorDecorations.isListItem("photo ![image](att:a.jpg) du devis"))
    }

    /**
     * Cases du mode liste, mêmes cas que SharedCoreTests.testListItemVectors (docs/vectors/list-items.json) :
     * un rappel qu'une ancienne version a coché (« … /x ») garde une case cochée pour qu'on puisse le
     * décocher ; un rappel intact n'en a pas (w5-p4).
     */
    @Test
    fun listItemVectors() {
        var folder: java.io.File? = java.io.File(System.getProperty("user.dir") ?: ".").absoluteFile
        var file: java.io.File? = null
        while (folder != null && file == null) {
            file = java.io.File(folder, "docs/vectors/list-items.json").takeIf { it.isFile }
            folder = folder.parentFile
        }
        val cases = org.json.JSONObject(requireNotNull(file) { "docs/vectors/list-items.json introuvable" }.readText()).getJSONArray("cases")
        val failures = mutableListOf<String>()
        for (i in 0 until cases.length()) {
            val item = cases.getJSONObject(i)
            val name = item.getString("name")
            val line = item.getString("line")
            val trigger = item.getString("trigger")
            val isItem = EditorDecorations.isListItem(line, isFirstLine = item.optBoolean("firstLine", false), trigger = trigger)
            if (isItem != item.getBoolean("item")) failures += "$name : case $isItem"
            if (!isItem) continue
            val items = EditorDecorations.itemLines("list\n$line", trigger)
            val checked = items.singleOrNull()?.checked
            if (checked != item.getBoolean("checked")) failures += "$name : cochée $checked"
            val toggled = EditorDecorations.toggleItem(TextFieldValue(line), EditorDecorations.ItemLine(0, line.length, checked == true), trigger).text
            if (toggled != item.getString("toggled")) failures += "$name : obtenu ${org.json.JSONObject.quote(toggled)}"
        }
        assertTrue(cases.length() >= 15)
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    /** Clavier selon le mode (editor-8) : même table que SharedCoreTests.testKeyboardFollowsTheMode. */
    @Test
    fun keyboardFollowsTheMode() {
        assertEquals(setOf(NoteMode.PLAIN, NoteMode.LIST), NoteMode.entries.filter(EditorDecorations::usesAutocorrection).toSet())
        assertEquals(setOf(NoteMode.MATH, NoteMode.CODE), NoteMode.entries.filterNot(EditorDecorations::usesAutoCapitalization).toSet())
    }

    /**
     * Un toucher dans la marge sous la dernière ligne ne coche rien (editor-5) : la ligne la plus
     * proche était cochée, souvent un rappel. Lignes de 20 px, comme `getLineForVerticalPosition`
     * qui rend la dernière ligne sous le texte.
     */
    @Test
    fun tapInTheMarginBelowTheTextTicksNothing() {
        val text = "list\n- pain\n- lait"
        val items = EditorDecorations.itemLines(text, "/x")
        val starts = listOf(0, 5, 12)
        val lineStartAt = { y: Float -> starts[(y / 20f).toInt().coerceIn(0, starts.size - 1)] }
        val bottom = 60f
        assertEquals("- lait", EditorDecorations.itemAt(items, 50f, bottom, lineStartAt)?.let { text.substring(it.start, it.end) })
        assertEquals("- pain", EditorDecorations.itemAt(items, 25f, bottom, lineStartAt)?.let { text.substring(it.start, it.end) })
        assertNull("en-tête", EditorDecorations.itemAt(items, 5f, bottom, lineStartAt))
        assertNull("marge du bas", EditorDecorations.itemAt(items, 90f, bottom, lineStartAt))
        assertNull("au-dessus du texte", EditorDecorations.itemAt(items, -4f, bottom, lineStartAt))
    }

    /** Toucher une adresse soulignée l'ouvre (editor-15) : « www.… » en https, ponctuation finale exclue. */
    @Test
    fun tappedAddressOpensTheLink() {
        val text = "voir www.example.com/recette. Et https://example.org/a, puis rien"
        assertEquals("https://www.example.com/recette", EditorDecorations.urlAt(text, text.indexOf("www") + 2))
        assertEquals("https://example.org/a", EditorDecorations.urlAt(text, text.indexOf("example.org")))
        assertNull("le point après l'adresse", EditorDecorations.urlAt(text, text.indexOf(". Et")))
        assertNull("après l'adresse, le curseur", EditorDecorations.urlAt(text, text.indexOf(", puis")))
        assertNull(EditorDecorations.urlAt(text, text.indexOf("rien")))
        assertNull(EditorDecorations.urlAt("", 0))
        // w5-a2 : pendant l'édition (champ actif, clavier affiché), toucher une adresse
        // y place le curseur, comme ailleurs dans le texte ; hors édition, il l'ouvre.
        val inside = text.indexOf("www") + 2
        assertNull("en édition : le curseur", EditorDecorations.linkToOpen(text, inside, editing = true))
        assertEquals("https://www.example.com/recette", EditorDecorations.linkToOpen(text, inside, editing = false))
        assertNull(EditorDecorations.linkToOpen(text, text.indexOf("rien"), editing = false))
        // Une parenthèse qui ferme l'adresse en fait partie ; celle qui ferme la phrase, non.
        val wiki = "(voir https://fr.wikipedia.org/wiki/Brie_(fromage))"
        assertEquals(listOf("https://fr.wikipedia.org/wiki/Brie_(fromage)"), EditorDecorations.links(wiki).map { wiki.substring(it.first.first, it.first.last + 1) })
    }

    /** Entrée entre la puce et le texte : la ligne est coupée, la puce n'est pas retirée (editor-9), comme sur Apple. */
    @Test
    fun enterBetweenTheBulletAndTheTextSplitsTheLine() {
        val split = EditorDecorations.continueBullet("- lait", TextFieldValue("- \nlait", TextRange(3)))
        assertEquals("- \n- lait", split?.text)
        assertEquals(TextRange(5), split?.selection)
        // Au milieu du texte, et puce vide : inchangés.
        assertEquals("- la\n- it", EditorDecorations.continueBullet("- lait", TextFieldValue("- la\nit", TextRange(5)))?.text)
        val empty = EditorDecorations.continueBullet("list\n- ", TextFieldValue("list\n- \n", TextRange(8)))
        assertEquals("list\n", empty?.text)
        assertEquals(TextRange(5), empty?.selection)
        // Puce suivie d'espaces seulement : vide aussi, la puce part (comme sur Mac).
        assertEquals(" ", EditorDecorations.continueBullet("-  ", TextFieldValue("- \n ", TextRange(3)))?.text)
    }
}
