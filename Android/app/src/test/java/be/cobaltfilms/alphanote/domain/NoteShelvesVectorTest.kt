package be.cobaltfilms.alphanote.domain

import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.sync.CloudJsonCoder
import be.cobaltfilms.alphanote.sync.CloudNoteDto
import be.cobaltfilms.alphanote.sync.SyncMergePolicy
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Étagères hors du texte : les vecteurs communs (docs/vectors/shelves-v1.json),
 * lus aussi par ShelfVectorTests.swift côté Mac et iPhone.
 */
class NoteShelvesVectorTest {
    private val root: JSONObject by lazy {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/shelves-v1.json")
            if (file.isFile) return@lazy JSONObject(file.readText(Charsets.UTF_8))
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/shelves-v1.json introuvable")
    }

    private fun cases(section: String): List<JSONObject> {
        val array = root.getJSONObject(section).getJSONArray("cases")
        return (0 until array.length()).map { array.getJSONObject(it) }
    }

    private fun list(array: JSONArray): List<JSONObject> = (0 until array.length()).map { array.getJSONObject(it) }

    private fun JSONObject.str(key: String): String? = if (isNull(key)) null else getString(key)
    private fun JSONObject.date(key: String): Long? = str(key)?.let(CloudJsonCoder::parseInstant)
    private fun JSONObject.obj(key: String): JSONObject? = if (isNull(key)) null else getJSONObject(key)

    private fun shelf(value: JSONObject?): ShelfState? = value?.let { ShelfState(it.str("shelf"), it.date("shelfUpdatedAt")) }

    private fun dto(value: JSONObject?): CloudNoteDto? = value?.let { CloudJsonCoder.decodeNote(it.toString()) }

    private fun note(source: JSONObject): Note {
        val content = source.optString("content")
        val keyword = if (source.has("keyword")) source.getString("keyword") else Note(content = content).detectKeyword()
        return Note(
            uuid = "6f1c2d3e-4a5b-4c6d-8e9f-0a1b2c3d4e5f",
            content = content,
            keyword = keyword,
            archived = source.optBoolean("archived", false),
            isDeleted = source.optBoolean("isDeleted", false),
            lastModifiedByDeviceId = source.optString("lastModifiedByDeviceId"),
            createdAt = 1_700_000_000_000,
            updatedAt = source.date("updatedAt") ?: 1_700_000_000_000,
            shelf = source.str("shelf").orEmpty(),
            shelfUpdatedAt = source.date("shelfUpdatedAt")
        )
    }

    private fun check(failures: List<String>) = assertTrue(failures.joinToString("\n"), failures.isEmpty())

    @Test fun mergeVectors() {
        val failures = mutableListOf<String>()
        val all = cases("merge")
        for (item in all) {
            val a = shelf(item.obj("a"))
            val b = shelf(item.obj("b"))
            val expected = shelf(item.obj("expected"))
            val ab = NoteShelves.merge(a, b)
            val ba = NoteShelves.merge(b, a)
            if (ab != expected || ba != expected) failures += "${item.getString("name")} : $ab / $ba"
        }
        assertTrue(all.size >= 9)
        check(failures)
    }

    @Test fun absorbVectors() {
        val failures = mutableListOf<String>()
        for (item in cases("absorb")) {
            val got = NoteShelves.absorb(item.getString("content"), item.str("previous"))
            val expected = item.obj("expected")?.let { NoteShelves.Absorbed(it.getString("content"), it.getString("shelf")) }
            if (got != expected) failures += "${item.getString("name")} : $got"
        }
        check(failures)
    }

    @Test fun importFinalLineVectors() {
        val failures = mutableListOf<String>()
        val all = cases("importFinalLine")
        for (item in all) {
            val got = NoteShelves.finalLine(item.getString("content"))
            val expected = item.obj("expected")?.let { NoteShelves.Absorbed(it.getString("content"), it.getString("shelf")) }
            if (got != expected) failures += "${item.getString("name")} : $got"
        }
        assertTrue(all.isNotEmpty())
        check(failures)
    }

    @Test fun migrationVectors() {
        val failures = mutableListOf<String>()
        for (item in cases("migrate")) {
            val name = item.getString("name")
            val got = NoteShelves.migrated(note(item.getJSONObject("note")))
            val expected = item.obj("expected")
            if (expected == null) {
                if (got != null) failures += "$name : ne devait pas changer"
                continue
            }
            if (got == null) { failures += "$name : rien migré"; continue }
            if (got.content != expected.getString("content")) failures += "$name : texte ${got.content}"
            if (got.updatedAt != expected.date("updatedAt")) failures += "$name : updatedAt"
            if (got.lastModifiedByDeviceId != expected.getString("lastModifiedByDeviceId")) failures += "$name : appareil"
            if (got.shelfName != expected.str("shelf")) failures += "$name : étagère ${got.shelf}"
            if (got.shelfUpdatedAt != expected.date("shelfUpdatedAt")) failures += "$name : shelfUpdatedAt"
            // Rejouée sur son résultat : plus rien.
            if (NoteShelves.migrated(got) != null) failures += "$name : pas idempotente"
        }
        check(failures)
    }

    @Test fun stampVectors() {
        val failures = mutableListOf<String>()
        for (item in cases("stamp")) {
            val got = NoteShelves.stamp(checkNotNull(item.date("now")), item.date("previous"))
            if (got != item.date("expected")) failures += "${item.getString("name")} : $got"
        }
        check(failures)
    }

    @Test fun markdownVectors() {
        val failures = mutableListOf<String>()
        for (item in cases("markdown")) {
            val got = NoteShelves.markdownText(note(item.getJSONObject("note")))
            if (got != item.getString("expected")) failures += "${item.getString("name")} : $got"
        }
        check(failures)
    }

    @Test fun syncMergeVectors() {
        val failures = mutableListOf<String>()
        for (item in cases("sync")) {
            val name = item.getString("name")
            val local = dto(item.obj("local"))
            val incoming = checkNotNull(dto(item.getJSONObject("incoming")))
            val expected = checkNotNull(dto(item.getJSONObject("expected")))
            val got = NoteShelves.mergedVersion(local, incoming)
            if (got != expected) failures += "$name :\n  obtenu  $got\n  attendu $expected"
            // Ce que la base écrit : versionToWrite rend null quand rien ne change.
            val written = SyncMergePolicy.versionToWrite(local, incoming) != null
            if (written != item.getBoolean("written")) failures += "$name : écrite $written"
        }
        check(failures)
    }

    @Test fun uploadVectors() {
        val failures = mutableListOf<String>()
        for (item in cases("upload")) {
            val name = item.getString("name")
            val local = checkNotNull(dto(item.getJSONObject("local")))
            val remote = dto(item.obj("remote"))
            for (policy in SyncMergePolicy.ShelfUploadPolicy.values()) {
                val key = policy.name.lowercase()
                val got = SyncMergePolicy.shouldUploadLocal(local, remote, policy)
                if (got != item.getBoolean(key)) failures += "$name ($key) : $got"
            }
        }
        check(failures)
    }

    @Test fun wireVectors() {
        val wire = root.getJSONObject("wire")
        val failures = mutableListOf<String>()
        for (item in list(wire.getJSONArray("decode"))) {
            val name = item.getString("name")
            val got = checkNotNull(dto(item.getJSONObject("json")))
            val expected = item.getJSONObject("expected")
            if (!expected.getBoolean("known")) {
                if (got.shelf != null) failures += "$name : devait être inconnue"
            } else if (got.shelf != ShelfState(expected.str("shelf"), expected.date("shelfUpdatedAt"))) {
                failures += "$name : ${got.shelf}"
            }
        }
        for (item in list(wire.getJSONArray("encode"))) {
            val name = item.getString("name")
            val source = item.getJSONObject("note")
            // Le modèle peut porter un nom pour une note du coffre : jamais écrit.
            val n = note(source).copy(updatedAt = 1_700_000_000_000, shelf = source.str("shelf").orEmpty())
            val dto = CloudNoteDto.fromNote(n).copy(shelf = ShelfState(source.str("shelf"), source.date("shelfUpdatedAt")))
            val json = JSONObject(CloudJsonCoder.encodeNote(dto))
            val expected = item.getJSONObject("expected")
            if (!json.has("shelf") || !json.has("shelfUpdatedAt")) { failures += "$name : clés absentes"; continue }
            if (json.str("shelf") != expected.str("shelf")) failures += "$name : shelf ${json.opt("shelf")}"
            if (json.date("shelfUpdatedAt") != expected.date("shelfUpdatedAt")) failures += "$name : shelfUpdatedAt"
            // Et par le chemin de l'app (Note -> DTO) : même résultat.
            val viaNote = JSONObject(CloudJsonCoder.encodeNote(CloudNoteDto.fromNote(n.copy(shelfUpdatedAt = source.date("shelfUpdatedAt")))))
            if (viaNote.str("shelf") != expected.str("shelf")) failures += "$name : shelf (Note) ${viaNote.opt("shelf")}"
        }
        for (item in list(wire.getJSONArray("signature"))) {
            val got = checkNotNull(dto(item.getJSONObject("note"))).syncSignature()
            if (got != item.getString("expected")) failures += "${item.getString("name")} : $got"
        }
        check(failures)
    }
}
