package be.cobaltfilms.alphanote.domain

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File

/** Couleurs des rayons : vecteurs communs avec le Mac et l'iPhone (ShelfTintTests.swift). */
class ShelfTintTest {
    private val root: JSONObject by lazy {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/shelf-tints-v1.json")
            if (file.isFile) return@lazy JSONObject(file.readText(Charsets.UTF_8))
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/shelf-tints-v1.json introuvable")
    }

    private fun objects(array: JSONArray) = (0 until array.length()).map(array::getJSONObject)

    @Test fun valuesMatchTheSharedVectors() {
        val expected = objects(root.getJSONArray("tints")).map { listOf("id", "fill", "ink", "night").map(it::getString) }
        assertEquals(expected, ShelfTint.entries.map { listOf(it.raw, "%06X".format(it.fill), "%06X".format(it.ink), "%06X".format(it.night)) })
    }

    @Test fun everyShelfHasTheSameColourOnEveryDevice() {
        for (item in objects(root.getJSONArray("original"))) {
            assertEquals(item.getString("shelf"), item.getString("tint"), ShelfTint.original(item.getString("shelf")).raw)
        }
    }

    @Test fun choicesWinAndAreForgottenWithTheOriginalColour() {
        val chosen = root.getJSONObject("chosen")
        val choices = ShelfTint.choices(chosen.getString("raw"))
        for (item in objects(chosen.getJSONArray("cases"))) {
            assertEquals(item.getString("shelf"), item.getString("tint"), ShelfTint.of(item.getString("shelf"), choices).raw)
        }
        for (item in objects(root.getJSONArray("settings"))) {
            val tint = if (item.isNull("tint")) null else ShelfTint.entries.first { it.raw == item.getString("tint") }
            assertEquals(item.getString("shelf"), item.getString("after"), ShelfTint.setting(tint, item.getString("shelf"), item.getString("before")))
        }
    }
}
