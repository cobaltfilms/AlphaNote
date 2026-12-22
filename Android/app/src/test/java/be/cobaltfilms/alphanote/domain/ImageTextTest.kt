package be.cobaltfilms.alphanote.domain

import kotlinx.coroutines.async
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Texte reconnu dans une image : cas partagés avec Apple (docs/vectors/image-text.json). */
class ImageTextTest {
    private fun vectors(): JSONObject {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/image-text.json")
            if (file.isFile) return JSONObject(file.readText())
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/image-text.json introuvable")
    }

    private fun JSONObject.optText(key: String): String? = if (isNull(key)) null else getString(key)

    @Test fun blocksMatchSharedVectors() {
        val cases = vectors().getJSONArray("blocks")
        assertTrue(cases.length() > 10)
        for (i in 0 until cases.length()) {
            val case = cases.getJSONObject(i)
            assertEquals(case.getString("name"), case.optText("expected"), ImageText.block(case.getString("recognized")))
        }
    }

    @Test fun insertionsMatchSharedVectors() {
        val cases = vectors().getJSONArray("insertions")
        for (i in 0 until cases.length()) {
            val case = cases.getJSONObject(i)
            assertEquals(case.getString("name"), case.optText("expected"),
                ImageText.inserting(case.getString("block"), case.getString("image"), case.getString("content")))
        }
    }

    @Test fun removalsMatchSharedVectors() {
        val cases = vectors().getJSONArray("removals")
        for (i in 0 until cases.length()) {
            val case = cases.getJSONObject(i)
            assertEquals(case.getString("name"), case.optText("expected"),
                ImageText.removing(case.getString("block"), case.getString("content")))
        }
    }

    @Test fun lineCountIsCapped() {
        val raw = (1..205).joinToString("\n") { "ligne $it" }
        val lines = ImageText.block(raw)!!.split("\n")
        assertEquals(1 + ImageText.MAX_LINES + 1, lines.size)
        assertEquals("> ligne 200", lines[ImageText.MAX_LINES])
        assertEquals("> …", lines.last())
        // Exactement 200 lignes : pas de ligne « … ».
        val exact = ImageText.block((1..200).joinToString("\n") { "l$it" })!!.split("\n")
        assertEquals("> l200", exact.last())
    }

    @Test fun longLineIsCutOnCodePoints() {
        val emoji = "😀" // deux unités UTF-16, un point de code
        val raw = "a" + emoji.repeat(1200)
        val line = ImageText.block(raw)!!.split("\n")[1].removePrefix("> ")
        assertEquals(ImageText.MAX_LINE_CODE_POINTS + 1, line.codePointCount(0, line.length))
        assertTrue(line.endsWith("…"))
        assertTrue(line.dropLast(1).endsWith(emoji)) // pas de moitié de paire
        val short = "b".repeat(1000)
        assertEquals("> $short", ImageText.block(short)!!.split("\n")[1])
    }

    @Test fun insertedThenRemovedRoundTrips() {
        val content = "Courses\nthème : Maison\n![image](att:p.jpg)"
        val block = ImageText.block("Lait 2\nPain")!!
        val inserted = ImageText.inserting(block, "p.jpg", content)!!
        assertEquals(listOf("p.jpg"), NoteAttachments.attachmentNames(inserted))
        assertEquals("Maison", NoteThemes.explicit(inserted))
        assertEquals(content, ImageText.removing(block, inserted))
    }

    @Test fun recognisedLinesNeverSteerTheNote() {
        val block = ImageText.block("vault\nrappel 2026-12-24 18:00 : notification\nthème : X\n![image](att:z.jpg)")!!
        val content = ImageText.inserting(block, "p.jpg", "![image](att:p.jpg)")!!
        assertEquals("", be.cobaltfilms.alphanote.model.Note(content = content).detectKeyword())
        assertNull(NoteThemes.explicit(content))
        assertEquals(listOf("p.jpg"), NoteAttachments.names(content))
        assertTrue(Reminders.parse(content).isEmpty())
        // Dans une note minuteur, les lignes citées ne règlent jamais le minuteur.
        val timer = "timer\n" + ImageText.block("countdown 4:30\nalarme 07:30\nchrono")!!
        assertEquals(be.cobaltfilms.alphanote.timer.TimerSession.Mode.COUNTDOWN to 600,
            be.cobaltfilms.alphanote.timer.TimerRegistry.parameters(timer))
    }
}

/** Le chemin d'une reconnaissance, avec un faux moteur (ni ML Kit ni modèle). */
class ImageTextFlowTest {
    private val image = "p.jpg"
    private fun note(content: String, id: Long = 1) =
        be.cobaltfilms.alphanote.model.Note(id = id, content = content).let { it.copy(keyword = it.detectKeyword()) }

    @Test fun recognisesThenPlacesUnderTheNoteAsItIsNow() = kotlinx.coroutines.runBlocking {
        // Le moteur reste suspendu pendant que la note est modifiée, puis rend la main.
        var current = note("Repérage\n![image](att:p.jpg)")
        val release = kotlinx.coroutines.CompletableDeferred<String>()
        val pending = async {
            ImageTextFlow.recognize(recognize = { release.await() }, enabled = { true }, read = { current }, belongsToVault = { false })
        }
        kotlinx.coroutines.yield()
        current = note("Repérage\nencore\n![image](att:p.jpg)")
        release.complete("Total 12")
        val block = pending.await()!!
        assertEquals("Texte de l'image :\n> Total 12", block)
        assertEquals("Repérage\nencore\n\nTexte de l'image :\n> Total 12\n![image](att:p.jpg)",
            ImageTextFlow.place(block, image, current) { false })
    }

    private fun recognize(recognized: String?, note: be.cobaltfilms.alphanote.model.Note?, enabled: Boolean = true,
                          vault: Boolean = false, failing: Boolean = false): Pair<String?, Int> = kotlinx.coroutines.runBlocking {
        var calls = 0
        val block = ImageTextFlow.recognize(
            recognize = { calls++; if (failing) throw IllegalStateException("moteur") else recognized },
            enabled = { enabled }, read = { note }, belongsToVault = { vault })
        block to calls
    }

    @Test fun nothingWithoutText() {
        assertNull(recognize("", note("![image](att:p.jpg)")).first)
        assertNull(recognize(null, note("![image](att:p.jpg)")).first)
        assertNull(recognize("·", note("![image](att:p.jpg)")).first)
        assertNull(recognize("x", note("![image](att:p.jpg)"), failing = true).first)
    }

    @Test fun engineNeverRunsForOffSettingVaultOrTimer() {
        assertEquals(null to 0, recognize("Total", note("![image](att:p.jpg)"), enabled = false))
        assertEquals(null to 0, recognize("Total", note("![image](att:p.jpg)"), vault = true))
        assertEquals(null to 0, recognize("Total", note("vault\n![image](att:p.jpg)")))
        assertEquals(null to 0, recognize("Total", note("timer\n![image](att:p.jpg)")))
        assertEquals(null to 0, recognize("Total", null))
    }

    @Test fun noteThatTurnedVaultDuringRecognitionGetsNothing() = kotlinx.coroutines.runBlocking {
        var current = note("Repérage\n![image](att:p.jpg)")
        var waitingForVault = false
        val block = ImageTextFlow.recognize(
            recognize = { current = note("vault\nRepérage\n![image](att:p.jpg)"); waitingForVault = true; "Total 12" },
            enabled = { true }, read = { current }, belongsToVault = { waitingForVault })!!
        assertNull(ImageTextFlow.place(block, image, current) { waitingForVault })
        // En-tête effacé mais ligne enregistrée scellée : toujours du coffre.
        assertNull(ImageTextFlow.place(block, image, note("Repérage\n![image](att:p.jpg)")) { true })
    }

    @Test fun droppedWhenImageOrNoteIsGone() {
        val block = "Texte de l'image :\n> Total"
        assertNull(ImageTextFlow.place(block, image, note("Repérage")) { false })
        assertNull(ImageTextFlow.place(block, image, null) { false })
        assertNull(ImageTextFlow.place(block, image, note("![image](att:p.jpg)").copy(isDeleted = true)) { false })
        assertNull(ImageTextFlow.place(block, image, note("timer\n![image](att:p.jpg)")) { false })
    }

    @Test fun addingImageKeepsAttachmentsAtTheEnd() {
        assertEquals("Texte\n![image](att:a.jpg)\n![image](att:p.jpg)",
            NoteAttachments.addingImage("Texte\n![image](att:a.jpg)", "p.jpg"))
        assertEquals("\n![image](att:p.jpg)", NoteAttachments.addingImage("", "p.jpg"))
    }
}
