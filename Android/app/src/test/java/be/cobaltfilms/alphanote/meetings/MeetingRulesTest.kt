package be.cobaltfilms.alphanote.meetings

import be.cobaltfilms.alphanote.domain.NoteAttachments
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Réunions : format, coupe, assemblage (docs/vectors/meetings-v1.json, cas
 * partagés avec MeetingTests.swift). Aucun micro, aucun serveur.
 */
class MeetingRulesTest {
    private val vectors: JSONObject by lazy {
        val file = generateSequence(File(System.getProperty("user.dir") ?: ".").absoluteFile) { it.parentFile }
            .map { File(it, "docs/vectors/meetings-v1.json") }.first { it.isFile }
        JSONObject(file.readText())
    }

    private fun cases(section: String): List<JSONObject> = vectors.getJSONArray(section).let { list -> List(list.length(), list::getJSONObject) }

    private fun JSONArray.strings(): List<String> = List(length(), ::getString)

    private fun report(json: JSONObject?): MeetingReport? = json?.let {
        val tasks = it.getJSONArray("tasks")
        MeetingReport(it.getString("summary"), it.getJSONArray("decisions").strings(),
            List(tasks.length(), tasks::getJSONObject).map { task -> MeetingReport.Task(task.getString("who"), task.getString("what"), task.getString("due")) },
            it.getJSONArray("questions").strings())
    }

    /** Une section ajoutée aux vecteurs doit être testée ici aussi. */
    @Test fun everySectionIsCovered() {
        assertEquals(setOf("comment", "transcripts", "voiceNames", "invalid", "echo", "split", "inputs", "open", "grounded", "replies", "merges", "same", "numbers", "markdown", "names"),
            vectors.keySet())
    }

    @Test fun transcriptFileAndText() {
        for (case in cases("transcripts")) {
            val name = case.getString("name")
            val transcript = MeetingTranscript.decode(case.getString("json"))
            assertNotNull(name, transcript)
            assertEquals(name, case.getString("text"), transcript!!.plainText)
            assertEquals(name, case.getString("json"), transcript.encoded())
        }
        for (json in vectors.getJSONArray("invalid").strings()) assertNull(json, MeetingTranscript.decode(json))
    }

    @Test fun voiceNames() {
        for (case in cases("voiceNames")) assertEquals(case.getString("name"), MeetingTranscript.cleanName(case.getString("raw")))
        val transcript = MeetingTranscript.decode(cases("transcripts").last().getString("json"))!!
        assertEquals("Voix 2", transcript.naming(2, " ").let { it.label(it.segments[1]) })
        assertEquals("Léa", transcript.naming(1, "Léa").let { it.label(it.segments[0]) })
    }

    @Test fun echo() {
        for (case in cases("echo")) {
            val list = case.getJSONArray("segments")
            val segments = List(list.length(), list::getJSONObject).map { segment ->
                MeetingTranscript.Segment(segment.getDouble("start"), segment.getDouble("end"),
                    MeetingTranscript.Speaker.entries.first { it.key == segment.getString("who") }, segment.getString("text"))
            }
            val kept = case.getJSONArray("kept").let { List(it.length(), it::getInt) }
            assertEquals(case.getString("name"), kept.map(segments::get), MeetingTranscript.withoutEcho(segments))
        }
    }

    @Test fun splitAndInputs() {
        for (case in cases("split")) {
            val limit = case.getInt("limit")
            val parts = MeetingReport.split(case.getString("text"), limit)
            assertEquals(case.getString("name"), case.getJSONArray("parts").strings(), parts)
            assertTrue(parts.all { codePoints(it) <= limit })
        }
        for (case in cases("inputs")) {
            assertEquals(case.getString("name"), case.getString("input"), MeetingReport.input(case.getString("part"), case.getString("notes")))
        }
    }

    @Test fun openQuestionsAndGroundedNames() {
        for (case in cases("open")) assertEquals("$case", case.getBoolean("open"), MeetingReport.isOpen(case.getString("answer")))
        for (case in cases("grounded")) {
            val report = MeetingReport(tasks = listOf(MeetingReport.Task(case.getString("who"), case.getString("what"), at = case.optString("at"))))
            assertEquals(case.getString("name"), case.getString("kept"), report.grounded(case.getString("part")).tasks.single().who)
        }
    }

    @Test fun serverReplies() {
        for (case in cases("replies")) assertEquals(case.getString("name"), report(case.optJSONObject("report")), MeetingReport.parse(case.getString("raw")))
    }

    @Test fun mergedParts() {
        for (case in cases("same")) assertEquals("$case", case.getBoolean("same"), MeetingReport.isSame(case.getString("a"), case.getString("b")))
        for (case in cases("merges")) {
            val parts = case.getJSONArray("parts").let { list -> List(list.length()) { report(list.getJSONObject(it))!! } }
            assertEquals(case.getString("name"), report(case.getJSONObject("report")), MeetingReport.merged(parts, case.getString("summary")))
        }
    }

    @Test fun numbersAndMarkdown() {
        for (case in cases("numbers")) {
            assertEquals("$case", case.getJSONArray("unheard").strings(), MeetingReport.unheardNumbers(case.getString("report"), case.getString("source")))
        }
        for (case in cases("markdown")) {
            assertEquals(case.getString("name"), case.getString("text"), report(case.getJSONObject("report"))!!.markdown(case.getString("engine")))
        }
    }

    @Test fun attachmentNames() {
        for (case in cases("names")) {
            val content = case.getString("content")
            assertEquals(case.getJSONArray("images").strings(), NoteAttachments.imageNames(content))
            assertEquals(case.getJSONArray("audio").strings(), NoteAttachments.audioNames(content))
            assertEquals(case.getJSONArray("transcripts").strings(), NoteAttachments.transcriptNames(content))
            assertEquals(content, NoteAttachments.withImages(NoteAttachments.visibleText(content), content))
        }
    }
}
