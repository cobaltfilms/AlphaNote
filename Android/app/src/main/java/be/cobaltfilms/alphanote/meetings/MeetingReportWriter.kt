package be.cobaltfilms.alphanote.meetings

import be.cobaltfilms.alphanote.ai.JEVConfig
import be.cobaltfilms.alphanote.ai.JEVOutcome
import be.cobaltfilms.alphanote.ai.JEVTransport
import be.cobaltfilms.alphanote.ai.OkHttpJEVTransport
import be.cobaltfilms.alphanote.ai.WritingFeature
import be.cobaltfilms.alphanote.domain.ExternalText

/**
 * Rédige le compte rendu d'une réunion par le serveur JEV, seul moteur sur
 * Android, et seulement quand on appuie sur « Envoyer au serveur JEV » (décision
 * de Paul, 26 décembre 2026). Rien n'est écrit dans la note sans « Ajouter à la
 * note ». Même déroulé que Meetings/MeetingReportWriter.swift. Annuler la
 * coroutine arrête tout, appel réseau compris.
 */
class MeetingReportWriter(private val config: JEVConfig, private val transport: JEVTransport = OkHttpJEVTransport) {
    /** [text] : le Markdown de l'aperçu, exactement ce qui s'écrira. [warnings] : ce qu'il faut vérifier. */
    data class Result(val text: String, val warnings: List<String>)

    /** Plus rien ne marchera (serveur injoignable, refus) : on s'arrête. */
    private class Stop(override val message: String) : Exception(message)

    /** Nom du modèle, quand le serveur le donne. */
    private var modelName: String? = null

    private suspend fun ask(instructions: String, text: String): String =
        when (val reply = WritingFeature.chat(instructions, text, config, transport)) {
            is JEVOutcome.Ok -> { modelName = reply.value.model; reply.value.content }
            is JEVOutcome.Erreur -> throw Stop(reply.message)
        }

    /** [notes] : le texte tapé par l'utilisateur. [progress] : parties lues, parties en tout. */
    suspend fun write(notes: String, transcript: String, progress: (Int, Int) -> Unit = { _, _ -> }): JEVOutcome<Result> {
        val parts = MeetingReport.split(transcript, MeetingReport.MAX_PART_CODE_POINTS)
        if (parts.isEmpty()) return JEVOutcome.Erreur(EMPTY_MESSAGE)
        val read = mutableListOf<MeetingReport>()
        val unread = mutableListOf<String>()
        try {
            parts.forEachIndexed { index, part ->
                progress(index, parts.size)
                val report = MeetingReport.parse(ask(MeetingReport.SERVER_PART_PROMPT, MeetingReport.input(part, notes)))
                if (report != null) read += report.grounded(part) else unread += "${place(part)} : réponse du serveur illisible."
            }
        } catch (stop: Stop) {
            return JEVOutcome.Erreur(stop.message)
        }
        if (read.isEmpty()) return JEVOutcome.Erreur(unread.first())
        progress(parts.size, parts.size)
        val report = MeetingReport.merged(read, condensed(read.map { it.summary }.filter { it.isNotEmpty() }))
        if (report.isEmpty) return JEVOutcome.Erreur(NOTHING_MESSAGE)

        var text = report.markdown(WritingFeature.ENGINE_LABEL + modelName?.let { " — $it" }.orEmpty())
        val many = unread.size > 1
        if (unread.isNotEmpty()) {
            text += "\n\n*Incomplet : ${unread.size} partie${if (many) "s" else ""} sur ${parts.size} n'${if (many) "ont" else "a"} pas été lue${if (many) "s" else ""}.*"
        }
        val warnings = unread.map { "Partie non lue — $it" }.toMutableList()
        // Ni le nom du modèle (« 32b ») côté compte rendu, ni les horodatages côté transcription : personne ne les a dits.
        val numbers = MeetingReport.unheardNumbers(report.markdown(""), notes + "\n" + transcript.replace(CLOCKS, ""))
        if (numbers.isNotEmpty()) warnings += "À vérifier, jamais entendu tel quel : ${numbers.joinToString(", ")}."
        // Dernier garde-fou, celui de la rédaction : aucune ligne ne pilote la note.
        return when (val shown = WritingFeature.shown(text, "")) {
            is JEVOutcome.Ok -> JEVOutcome.Ok(Result(shown.value, warnings))
            is JEVOutcome.Erreur -> JEVOutcome.Erreur(shown.message)
        }
    }

    /** « à partir de 12:30 ». */
    private fun place(part: String): String = PLACE.find(part)?.let { "à partir de ${it.groupValues[1]}" } ?: "suite"

    /**
     * Un seul résumé à partir de ceux des parties. Si le serveur n'y arrive
     * pas, ils restent bout à bout : rien ne se perd.
     */
    private suspend fun condensed(summaries: List<String>): String {
        var current = summaries
        while (current.size > 1) {
            val groups = MeetingReport.split(current.joinToString("\n"), MeetingReport.MAX_SUMMARY_CODE_POINTS)
            if (groups.size >= current.size) break
            current = groups.map { group -> condense(group) ?: return current.joinToString(" ") }
        }
        return current.joinToString(" ")
    }

    private suspend fun condense(group: String): String? {
        val reply = try { ask(MeetingReport.CONDENSE_PROMPT, group) } catch (_: Stop) { return null }
        val text = reply.replace(MeetingReport.THINK, "")
        if ("<think>" in text) return null
        return ExternalText.cleanedLines(text).joinToString(" ").takeIf { it.isNotEmpty() }
    }

    companion object {
        const val NOTHING_MESSAGE = "Le moteur n'a rien relevé dans cette réunion : rien n'est écrit."
        const val EMPTY_MESSAGE = "La réunion n'a pas de transcription : rien à résumer."
        private val CLOCKS = Regex("""(?m)^\[[0-9:]+\] """)
        private val PLACE = Regex("""^\[([0-9:]+)\]""")
    }
}
