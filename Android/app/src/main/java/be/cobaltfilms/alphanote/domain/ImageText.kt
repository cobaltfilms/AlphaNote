package be.cobaltfilms.alphanote.domain

/**
 * Texte reconnu dans une image (décision 10, lot F), même format que la
 * version Apple (`Models/ImageText.swift`) ; cas partagés dans
 * docs/vectors/image-text.json.
 *
 * Le texte vient d'un moteur sur l'appareil (ML Kit ici, Vision sur Apple) :
 * c'est du texte venu de l'extérieur. Chaque ligne est nettoyée puis précédée
 * de « > » : aucune ne peut devenir un en-tête de mode, une ligne de rappel, de
 * thème, de réglage de minuteur ou une pièce jointe. Le bloc rejoint le texte
 * comme une transcription vocale, en paragraphe à part juste au-dessus des
 * pièces jointes (gardées en fin de note).
 */
object ImageText {
    const val HEADER = "Texte de l'image :"
    const val MAX_LINES = 200
    const val MAX_LINE_CODE_POINTS = 1000

    /** Le bloc à insérer, ou null : rien à insérer (vide, ni lettre ni chiffre). */
    fun block(recognized: String): String? {
        val lines = ExternalText.cleanedLines(recognized, MAX_LINE_CODE_POINTS)
        if (lines.none { line -> line.codePoints().anyMatch { Character.isLetterOrDigit(it) } }) return null
        val kept = lines.take(MAX_LINES).map { "> $it" }.toMutableList()
        if (lines.size > MAX_LINES) kept += "> …"
        return (listOf(HEADER) + kept).joinToString("\n")
    }

    /**
     * La note avec le bloc à la fin du texte (thème gardé dernier, pièces jointes
     * en fin) ; null si [image] n'est plus une pièce jointe de la note.
     */
    fun inserting(block: String, image: String, content: String): String? {
        val refs = NoteAttachments.attachmentNames(content)
        if (image !in refs) return null
        val theme = NoteThemes.explicit(content)
        var body = NoteThemes.removingTheme(content).split("\n")
            .filterNot(NoteAttachments::isImageLine).joinToString("\n").trimEnd('\n', ' ')
        body += if (body.isEmpty()) block else "\n\n$block"
        body = NoteThemes.appendingThemeLine(theme, body)
        return body + "\n" + refs.joinToString("\n") { NoteAttachments.markdown(it) }
    }

    /**
     * « Annuler » : retire la dernière occurrence du bloc (lignes entières) et
     * la ligne vide qui la précède ; null si le bloc n'est plus là.
     */
    fun removing(block: String, content: String): String? {
        val lines = content.split("\n")
        val target = block.split("\n")
        if (target.isEmpty() || lines.size < target.size) return null
        var start = -1
        for (i in lines.size - target.size downTo 0) {
            if (lines.subList(i, i + target.size) == target) { start = i; break }
        }
        if (start < 0) return null
        // Seule une ligne exactement vide part avec le bloc ; une ligne d'espaces reste.
        val from = if (start > 0 && lines[start - 1] == "") start - 1 else start
        return (lines.subList(0, from) + lines.subList(start + target.size, lines.size)).joinToString("\n")
    }
}

/**
 * Ce qu'une reconnaissance terminée écrit dans la note. Deux temps : [recognize]
 * (le moteur tourne, la note peut changer pendant ce temps), puis [place], fait
 * sur la note telle qu'elle est au moment d'écrire. Jamais une note du coffre
 * (avant comme après) ni une note minuteur ; rien si le réglage est coupé, si
 * l'image n'a pas de texte ou n'est plus dans la note.
 */
object ImageTextFlow {
    /**
     * Le bloc à écrire, ou null. [recognize] : le moteur (ML Kit, un faux dans
     * les tests) ; null ou exception : rien. Le moteur ne tourne pas si la note
     * n'accepte pas de texte d'image.
     */
    suspend fun recognize(
        recognize: suspend () -> String?,
        enabled: () -> Boolean,
        read: suspend () -> be.cobaltfilms.alphanote.model.Note?,
        belongsToVault: (be.cobaltfilms.alphanote.model.Note) -> Boolean
    ): String? {
        if (!enabled()) return null
        val note = read() ?: return null
        if (!accepts(note, belongsToVault)) return null
        val recognized = try { recognize() } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (e: Exception) { null }
        val block = ImageText.block(recognized ?: return null) ?: return null
        return block.takeIf { enabled() }
    }

    /** La note avec le bloc, ou null : note du coffre, minuteur, supprimée, ou image retirée. */
    fun place(block: String, image: String, note: be.cobaltfilms.alphanote.model.Note?,
              belongsToVault: (be.cobaltfilms.alphanote.model.Note) -> Boolean): String? {
        if (note == null || !accepts(note, belongsToVault)) return null
        return ImageText.inserting(block, image, note.content)
    }

    /** Une note qui peut recevoir le texte d'une image (et une image). */
    fun accepts(note: be.cobaltfilms.alphanote.model.Note, belongsToVault: (be.cobaltfilms.alphanote.model.Note) -> Boolean = { false }): Boolean =
        !note.isDeleted && !note.isVault && !belongsToVault(note) &&
            note.keyword != "timer" && note.detectKeyword() != "timer"
}
