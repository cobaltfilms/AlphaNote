package be.cobaltfilms.alphanote.domain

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
        assertFalse(ShelfBar.matches(vault, "cuisine", mapOf("b" to "Cuisine")))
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
