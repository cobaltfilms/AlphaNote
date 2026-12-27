package be.cobaltfilms.alphanote.domain

import be.cobaltfilms.alphanote.ai.ThemeClassificationFeature
import be.cobaltfilms.alphanote.model.Note
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Les rayons comme lieux : vecteurs communs avec le Mac et l'iPhone (ShelfBarTests.swift). */
class ShelfBarTest {
    private fun vectors(name: String): JSONObject {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/$name.json")
            if (file.isFile) return JSONObject(file.readText(Charsets.UTF_8))
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/$name.json introuvable")
    }

    private fun objects(array: JSONArray) = (0 until array.length()).map(array::getJSONObject)
    private fun strings(array: JSONArray) = (0 until array.length()).map(array::getString)

    @Test fun jevShelfVectors() {
        val root = vectors("jev-shelves-v1")
        fun keyword(content: String) = content.lineSequence().first().substringBefore(":").takeIf { it in Note.knownKeywords } ?: ""
        val notes = objects(root.getJSONArray("notes")).map {
            val content = it.getString("content")
            val shelf = if (it.has("shelf")) it.getString("shelf") else null
            Note(content = content, keyword = keyword(content), archived = it.optBoolean("archived"), shelf = shelf.orEmpty(), shelfUpdatedAt = shelf?.let { 1L })
        }
        assertEquals(strings(root.getJSONArray("names")), ThemeClassificationFeature.customNames(notes))
        val builtIn = ThemeClassificationFeature.shelves.map { it.choice }
        for (item in objects(root.getJSONArray("choices"))) {
            val names = strings(item.getJSONArray("names"))
            assertEquals(builtIn.dropLast(1) + strings(item.getJSONArray("choices")) + "fourre_tout", ThemeClassificationFeature.shelves(names).map { it.choice })
            val text = ThemeClassificationFeature.confirmation(1, "http://jev.test", names)
            names.forEach { assertTrue(it, it in text) }
        }
        for (item in objects(root.getJSONArray("fragments"))) {
            val content = item.getString("content")
            val note = Note(content = content, title = item.optString("title"), keyword = keyword(content))
            assertEquals(1, ThemeClassificationFeature.candidates(listOf(note), emptyMap()).size)
            assertEquals(item.getString("fragment"), ThemeClassificationFeature.fragment(note))
        }
        assertEquals("3 notes rangées (Voyage 1, Timers 2).", ThemeClassificationFeature.summary(listOf("Timers", "Voyage", "Timers"), 0, 0))
    }

    @Test fun sensitiveVectors() {
        val cases = objects(vectors("sensitive-notes").getJSONArray("cases"))
        assertTrue(cases.size >= 40)
        val wrong = cases.filter { SensitiveText.isSensitive(it.getString("title"), it.getString("content")) != it.getBoolean("sensitive") }
        assertEquals(emptyList<String>(), wrong.map { it.getString("name") })
    }

    @Test fun shelfBarVectors() {
        val root = vectors("shelf-bar-v1")
        for (item in objects(root.getJSONArray("cases"))) {
            val name = item.getString("name")
            val raw = objects(item.getJSONArray("notes"))
            val themes = raw.filter { it.has("theme") }.associate { it.getString("uuid") to it.getString("theme") }
            val active = raw.filterNot { it.has("archived") }.map {
                if (it.has("vault")) Note(uuid = it.getString("uuid"), content = "vault\ntexte", keyword = "vault")
                else Note(uuid = it.getString("uuid"), content = "texte")
            }
            val choice = ShelfChoice.fromRaw(item.getString("choice"))
            val entries = ShelfBar.entries(active, themes, strings(item.getJSONArray("previous")), choice)
            val expected = item.getJSONArray("entries")
            assertEquals(name, (0 until expected.length()).map { ShelfBar.Entry(expected.getJSONArray(it).getString(0), expected.getJSONArray(it).getInt(1)) }, entries)
            assertEquals(name, item.getInt("unsorted"), ShelfBar.unsortedCount(active, themes))
            assertEquals(name, strings(item.getJSONArray("visible")), ShelfBar.visible(entries, choice).map { it.name })
        }
        for (step in objects(root.getJSONArray("steps"))) {
            val got = ShelfBar.step(ShelfChoice.fromRaw(step.getString("from")), step.getInt("delta"), strings(step.getJSONArray("names")))
            assertEquals(step.toString(), step.getString("to"), got.raw)
        }
    }

    @Test fun choiceSurvivesStorage() {
        for (choice in listOf(ShelfChoice.All, ShelfChoice.Unsorted, ShelfChoice.Shelf("Argent & papiers"), ShelfChoice.Shelf("none"))) {
            assertEquals(choice, ShelfChoice.fromRaw(choice.raw))
        }
        assertEquals(ShelfChoice.All, ShelfChoice.fromRaw(null))
    }

    /** L'ancien filtre d'Android ignorait le nom du rayon : même règle que le Mac et l'iPhone maintenant. */
    @Test fun searchCrossesShelvesAndReadsTheirNames() {
        val tart = Note(uuid = "a", content = "Tarte aux poireaux")
        val vault = Note(uuid = "b", content = "vault: Banque\ncuisine", keyword = "vault")
        assertTrue(ShelfBar.matches(tart, " cuisine ", mapOf("a" to "Cuisine")))
        assertFalse(ShelfBar.matches(tart, "voyage", mapOf("a" to "Cuisine")))
        // Le texte d'une note du coffre ne se cherche pas ; son rayon, si.
        assertFalse(ShelfBar.matches(vault, "cuisine", mapOf("b" to "Banque")))
        assertTrue(ShelfBar.matches(vault, "papiers", mapOf("b" to "Argent & papiers")))
    }

    /** Le texte scellé n'aide pas à classer : le titre, en clair, suffit. */
    @Test fun aVaultNoteIsProposedAShelfFromItsTitleOnly() {
        val item = ThemeSorter.item(Note(uuid = "a", content = "vault: Banque et assurance\nrecette farine beurre", keyword = "vault"))
        assertEquals("Banque et assurance", item.title)
        assertEquals("", item.content)
        assertEquals("Argent & papiers", ThemeSorter.assign(listOf(item))["a"])
        assertEquals("", ThemeSorter.item(Note(uuid = "b", content = "vault\nx", keyword = "vault")).title)
    }

    @Test fun sensitiveNoteIsProposedFirstAndTeachesNothing() {
        val themes = ThemeSorter.assign(listOf(
            ThemeSorter.Item("a", "", "Repérage décor usine, comédiens à confirmer", "", shelf = "À sécuriser"),
            ThemeSorter.Item("b", "", "Repérage du second décor usine, comédiens prévenus", ""),
            ThemeSorter.Item("c", "", "Recette gâteau chocolat\nmot de passe : Soleil-42x", ""),
            ThemeSorter.Item("d", "", "mot de passe : Soleil-42x", "", shelf = "Vie perso"),
        ))
        assertNull(themes["b"])
        assertEquals("À sécuriser", themes["c"])
        assertEquals("Vie perso", themes["d"])
    }
}
