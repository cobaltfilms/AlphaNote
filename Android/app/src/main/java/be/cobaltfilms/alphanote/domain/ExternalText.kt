package be.cobaltfilms.alphanote.domain

import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.timer.TimerRegistry

/**
 * Texte venu de l'extérieur — texte reconnu dans une image, transcription d'une
 * note vocale — nettoyé avant d'être écrit dans une note (garde-fou de
 * docs/IA-REFONTE.md §8, lot F du 22 décembre 2026). Mêmes règles qu'Apple
 * (`Models/ExternalText.swift`) ; cas partagés : docs/vectors/image-text.json et
 * docs/vectors/voice-transcripts.json.
 *
 * Nettoyage d'une ligne : fins de ligne de toutes sortes (LF, CR, CR LF, VT, FF,
 * NEL, U+2028, U+2029) coupées ; tabulation → espace ; caractères de contrôle
 * (Cc) et de format (Cf) retirés ; espaces (tabulation et Zs) resserrés ;
 * « ![ » remplacé par « [ » (point de code par point de code : un accent
 * combinant qui suit ne le protège pas) jusqu'à ce qu'il n'en reste plus ;
 * ligne rognée ; lignes vides retirées.
 */
object ExternalText {
    /** Devant une ligne de transcription qui piloterait la note. */
    const val INERT_PREFIX = "— "

    /** Les lignes nettoyées, sans lignes vides ; [maxLineCodePoints] : coupe, puis « … ». */
    fun cleanedLines(text: String, maxLineCodePoints: Int? = null): List<String> =
        splitLines(text).map { cleaned(it, maxLineCodePoints) }.filter { it.isNotEmpty() }

    /**
     * Une transcription telle qu'elle s'écrit dans la note : nettoyée, et chaque
     * ligne qui piloterait la note reçoit « — » devant. Vide : rien à écrire.
     */
    fun transcript(raw: String): String =
        cleanedLines(raw).joinToString("\n") { if (isSteering(it)) INERT_PREFIX + it else it }

    /** Une ligne qui, écrite telle quelle, pilote la note. */
    fun isSteering(line: String): Boolean =
        Note(content = line).detectKeyword().isNotEmpty() ||
            Reminders.isReminderLine(line) ||
            NoteThemes.isThemeLine(line) ||
            TimerRegistry.settingWord(line) != null ||
            TimerRegistry.isRepeatLine(line) ||
            NoteAttachments.isImageLine(line) ||
            NoteAttachments.names(line).isNotEmpty()

    private fun splitLines(text: String): List<String> {
        val out = mutableListOf<String>()
        val current = StringBuilder()
        var i = 0
        while (i < text.length) {
            when (val c = text[i]) {
                '\r' -> {
                    out += current.toString(); current.setLength(0)
                    if (i + 1 < text.length && text[i + 1] == '\n') i++
                }
                '\n', '\u000B', '\u000C', '\u0085', '\u2028', '\u2029' -> { out += current.toString(); current.setLength(0) }
                else -> current.append(c)
            }
            i++
        }
        out += current.toString()
        return out
    }

    private fun cleaned(raw: String, maxLineCodePoints: Int?): String {
        val cps = ArrayList<Int>()
        var pendingSpace = false
        var i = 0
        while (i < raw.length) {
            val cp = raw.codePointAt(i)
            i += Character.charCount(cp)
            val type = Character.getType(cp)
            if (cp == '\t'.code || type == Character.SPACE_SEPARATOR.toInt()) { pendingSpace = true; continue }
            if (type == Character.CONTROL.toInt() || type == Character.FORMAT.toInt()) continue
            if (pendingSpace && cps.isNotEmpty()) cps += ' '.code
            pendingSpace = false
            cps += cp
        }
        // « ![ » → « [ », point de code par point de code.
        var index = 0
        while (index + 1 < cps.size) {
            if (cps[index] == '!'.code && cps[index + 1] == '['.code) {
                cps.removeAt(index)
                index = maxOf(0, index - 1)
            } else index++
        }
        var list: List<Int> = cps
        if (maxLineCodePoints != null && list.size > maxLineCodePoints) list = list.take(maxLineCodePoints) + '…'.code
        val sb = StringBuilder()
        list.forEach { sb.appendCodePoint(it) }
        return sb.toString()
    }
}
