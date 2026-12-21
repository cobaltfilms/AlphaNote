package be.cobaltfilms.alphanote.domain

/**
 * Formateur pour le mode liste.
 * Portage fidèle de Models/ListModeFormatter.swift (macOS), mêmes règles.
 *
 * - En-tête "list" ou "list:" en première ligne
 * - Texte gardé tel quel : lignes vides entre les groupes, retraits, puces
 * - Énumérations d'une ligne (« pain, lait ») coupées en lignes, seulement
 *   à la conversion d'une note qui n'est pas encore une liste
 */
object ListModeFormatter {

    /**
     * Normalise le contenu pour le mode liste.
     * @param content le contenu brut de la note
     * @param forceListHeader sans effet : l'en-tête est toujours posé (gardé pour les appelants)
     * @param splitCommas couper les énumérations aux virgules ; null : seulement
     *   si le texte n'a pas encore d'en-tête de liste (une liste garde ses lignes).
     *   Jamais coupées : une virgule entre deux chiffres (« 1,5 kg »), une ligne
     *   à puce, un commentaire, un titre, un rappel, un thème, une pièce jointe.
     * @return le contenu normalisé
     */
    fun normalizeForListMode(content: String, forceListHeader: Boolean = false, splitCommas: Boolean? = null): String {
        val rawLines = content.lines()
        val headerIndex = rawLines.indexOfFirst { it.trim().isNotEmpty() }
        val firstLine = if (headerIndex >= 0) rawLines[headerIndex].trim() else ""
        val hasListHeader = isListHeader(firstLine)

        val headerLine = if (hasListHeader) firstLine else "list"
        val bodySource = if (hasListHeader) rawLines.drop(headerIndex + 1) else rawLines
        val split = splitCommas ?: !hasListHeader

        val bodyLines = mutableListOf<String>()
        for (line in bodySource) {
            val trimmed = line.trim()
            val items = if (split && !keepsItsCommas(trimmed)) items(trimmed) else null
            if (items != null) bodyLines.addAll(items) else bodyLines.add(line)
        }
        // Lignes vides du début et de la fin : sans objet. Celles du milieu séparent des groupes : gardées.
        while (bodyLines.isNotEmpty() && bodyLines.first().isBlank()) bodyLines.removeAt(0)
        while (bodyLines.isNotEmpty() && bodyLines.last().isBlank()) bodyLines.removeAt(bodyLines.size - 1)

        // Éviter le doublon "list" / "list"
        if (headerLine.lowercase() == "list" &&
            bodyLines.size == 1 &&
            bodyLines[0].trim().lowercase() == "list"
        ) {
            bodyLines.clear()
        }

        return if (bodyLines.isEmpty()) {
            headerLine
        } else {
            (listOf(headerLine) + bodyLines).joinToString("\n")
        }
    }

    /** Lignes que la mise en liste ne coupe jamais aux virgules. */
    private fun keepsItsCommas(trimmed: String): Boolean =
        isComment(trimmed) || isHeading(trimmed) || isBullet(trimmed) ||
            Reminders.isReminderLine(trimmed) || NoteThemes.isThemeLine(trimmed) ||
            NoteAttachments.names(trimmed).isNotEmpty()

    /**
     * Les éléments d'une ligne coupée à chaque virgule, sauf entre deux chiffres
     * (« 1,5 kg »). Null : rien à couper, la ligne reste telle quelle.
     */
    private fun items(trimmed: String): List<String>? {
        val parts = mutableListOf<String>()
        val current = StringBuilder()
        for ((index, char) in trimmed.withIndex()) {
            val decimal = char == ',' && index > 0 && index + 1 < trimmed.length &&
                trimmed[index - 1] in '0'..'9' && trimmed[index + 1] in '0'..'9'
            if (char == ',' && !decimal) {
                parts.add(current.toString())
                current.clear()
            } else {
                current.append(char)
            }
        }
        if (parts.isEmpty()) return null
        parts.add(current.toString())
        val items = parts.map { it.trim() }.filter { it.isNotEmpty() }
        return items.ifEmpty { null }
    }

    fun isListHeader(line: String): Boolean {
        val trimmed = line.trim().lowercase()
        return trimmed == "list" || trimmed.startsWith("list:")
    }

    fun isComment(line: String): Boolean {
        return line.trim().startsWith("//")
    }

    fun isHeading(line: String): Boolean {
        val trimmed = line.trim()
        return trimmed.startsWith("###") || trimmed.startsWith("##") || trimmed.startsWith("#")
    }

    /** Élément à puce (« - », « * », « • » suivis d'un espace), case cochée comprise. */
    fun isBullet(line: String): Boolean = bullet.containsMatchIn(line)

    private val bullet = Regex("""^\s*[-*•]\s""")
}
