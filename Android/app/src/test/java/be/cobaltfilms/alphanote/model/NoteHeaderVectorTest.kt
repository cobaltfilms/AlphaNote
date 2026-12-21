package be.cobaltfilms.alphanote.model

import org.json.JSONObject
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Mot-clé de la première ligne : mêmes cas que CoreLogicTests.swift
 * (docs/vectors/note-headers.json). « vault » suivi d'un U+2028 est une note
 * sécurisée sur le Mac : elle l'est ici aussi, sinon Android l'écrivait en clair.
 */
class NoteHeaderVectorTest {
    private fun vectors(name: String): JSONObject {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/$name")
            if (file.isFile) return JSONObject(file.readText())
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/$name introuvable depuis ${System.getProperty("user.dir")}")
    }

    private fun visible(text: String) = text.map { if (it.code < 0x20 || it.code in 0x7F..0xA0 || it.code > 0x2000) "\\u%04x".format(it.code) else "$it" }.joinToString("")

    @Test
    fun headersAreReadAsOnTheMac() {
        val cases = vectors("note-headers.json").getJSONArray("cases")
        assertTrue(cases.length() > 20)
        val failures = mutableListOf<String>()
        for (index in 0 until cases.length()) {
            val item = cases.getJSONObject(index)
            val content = item.getString("content")
            val expected = item.getString("keyword")
            val keyword = Note(content = content).detectKeyword()
            if (keyword != expected) failures += "« ${visible(content)} » : attendu « $expected », obtenu « $keyword »"
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    /** Titre affiché : mêmes cas que CoreLogicTests.swift (« titles ») ; U+2028 ou NEL ne changent pas le titre d'un appareil à l'autre. */
    @Test
    fun titlesAreShownAsOnTheMac() {
        val cases = vectors("note-headers.json").getJSONArray("titles")
        assertTrue(cases.length() > 10)
        val failures = mutableListOf<String>()
        for (index in 0 until cases.length()) {
            val item = cases.getJSONObject(index)
            val content = item.getString("content")
            val expected = item.getString("expected")
            val shown = Note(content = content, title = item.getString("title")).effectiveTitle
            if (shown != expected) failures += "« ${visible(content)} » : attendu « ${visible(expected)} », obtenu « ${visible(shown)} »"
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }
}
