package be.cobaltfilms.alphanote.domain

import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.ui.screens.displayTitle
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Markdown d'une note : vecteurs communs avec le Mac et l'iPhone (NoteMarkdownTests.swift). */
class NoteMarkdownTest {
    private val root: JSONObject by lazy {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/markdown-v1.json")
            if (file.isFile) return@lazy JSONObject(file.readText(Charsets.UTF_8))
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/markdown-v1.json introuvable")
    }

    private fun objects(array: JSONArray) = (0 until array.length()).map(array::getJSONObject)
    private fun strings(array: JSONArray?) = if (array == null) emptyList() else (0 until array.length()).map(array::getString)

    @Test fun blocks() {
        for (item in objects(root.getJSONArray("blocks"))) {
            val expected = objects(item.getJSONArray("expected")).map { block ->
                val rows = block.optJSONArray("rows")
                NoteMarkdown.Block(
                    NoteMarkdown.Kind.valueOf(block.getString("kind").uppercase()), block.getInt("line"), block.optInt("level"),
                    block.optString("text"), block.optString("marker"), block.optBoolean("checked"),
                    if (rows == null) emptyList() else (0 until rows.length()).map { strings(rows.getJSONArray(it)) },
                    strings(block.optJSONArray("alignments")).map { NoteMarkdown.Alignment.valueOf(it.uppercase()) }
                )
            }
            assertEquals(item.getString("name"), expected, NoteMarkdown.blocks(item.getString("text")))
        }
    }

    @Test fun inline() {
        for (item in objects(root.getJSONArray("inline"))) {
            val expected = objects(item.getJSONArray("expected")).map { span ->
                val style = span.optString("style")
                NoteMarkdown.Span(span.getString("text"), NoteMarkdown.Style('b' in style, 'i' in style, 's' in style, 'c' in style,
                    if (span.has("link")) span.getString("link") else null))
            }
            assertEquals(item.getString("text"), expected, NoteMarkdown.spans(item.getString("text")))
        }
    }

    @Test fun toggleChangesOnlyTheBox() {
        for (item in objects(root.getJSONArray("toggle"))) {
            val expected = if (item.isNull("expected")) null else item.getString("expected")
            assertEquals(expected, NoteMarkdown.toggledTask(item.getString("text"), item.getInt("line")))
        }
    }

    @Test fun settingIsKeptPerNote() {
        for (item in objects(root.getJSONArray("setting"))) {
            val after = NoteMarkdown.setting(item.getBoolean("on"), item.getString("uuid"), item.getString("raw"))
            assertEquals(item.getString("after"), after)
            assertEquals(item.getBoolean("on"), NoteMarkdown.isInterpreted(item.getString("uuid"), after))
        }
        val many = (0 until 600).fold("") { raw, index -> NoteMarkdown.setting(true, "n$index", raw) }
        assertEquals(500, many.split(",").size)
        assertTrue(NoteMarkdown.isInterpreted("n599", many))
    }

    /** Note du coffre ouverte : sans sa ligne « vault: … », et la case cochée est la bonne dans le texte entier. */
    @Test fun aVaultNoteIsInterpretedWithoutItsHeader() {
        val text = "vault: Visa\n# Codes\n- [ ] appeler"
        val blocks = NoteMarkdown.blocks(NoteMarkdown.body(text, inVault = true))
        assertEquals(listOf(NoteMarkdown.Kind.HEADING, NoteMarkdown.Kind.TASK), blocks.map { it.kind })
        assertEquals("vault: Visa\n# Codes\n- [x] appeler", NoteMarkdown.toggledTask(text, blocks[1].line))
        assertEquals("", NoteMarkdown.body("vault: Visa", inVault = true))
        assertEquals(text, NoteMarkdown.body(text, inVault = false))
        assertTrue(NoteMarkdown.applies(Note(content = text, keyword = "vault")))
        assertTrue(!NoteMarkdown.applies(Note(content = "list\n- pain", keyword = "list")))
    }

    @Test fun automaticTitleLosesItsHeadingMark() {
        val titles = root.getJSONArray("titles")
        for (index in 0 until titles.length()) {
            val (line, title) = strings(titles.getJSONArray(index))
            assertEquals(title, displayTitle(Note(content = "$line\ntexte")))
        }
        assertEquals("# Choisi", displayTitle(Note(title = "# Choisi", content = "texte")))
    }

    /** Un texte hostile (marqueurs jamais fermés) ne bloque pas l'affichage. */
    @Test(timeout = 20_000) fun unclosedMarkersStayFast() {
        for (piece in listOf("*a ", "**a _b ", "[", "[a](", "`a ``b ", "~~a ", "https://a) ", "((((", "> ", "***a* ")) {
            val text = piece.repeat(20_000 / piece.length)
            assertTrue(NoteMarkdown.spans(text).isNotEmpty())
            assertTrue(NoteMarkdown.blocks(text).isNotEmpty())
        }
    }
}
