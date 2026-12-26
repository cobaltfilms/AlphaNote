package be.cobaltfilms.alphanote.domain

import be.cobaltfilms.alphanote.ai.NoteMode
import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.vault.VaultEnvelope

/**
 * Lecture du Markdown d'une note de texte (port de `Models/NoteMarkdown.swift`,
 * mêmes règles : docs/vectors/markdown-v1.json). Le texte n'est jamais modifié,
 * sauf une case cochée ([toggledTask]).
 *
 * Écarts voulus avec CommonMark, pour des notes : un retour à la ligne reste un
 * retour à la ligne ; un retrait de quatre espaces n'est pas du code ; « • » est
 * une puce ; une étoile entre deux chiffres (« 2*3*4 ») reste une étoile. Le HTML
 * reste du texte, et une image distante n'est jamais chargée : son adresse
 * devient un lien.
 */
object NoteMarkdown {
    enum class Kind { HEADING, PARAGRAPH, BULLET, ORDERED, TASK, QUOTE, CODE, RULE, TABLE }
    enum class Alignment { LEADING, CENTER, TRAILING }

    data class Block(
        val kind: Kind,
        /** Ligne du texte où commence le bloc (une seule par bloc). */
        val line: Int,
        /** Titre : 1 à 6. Liste : profondeur, 0 en haut. Citation : 1 et plus. */
        val level: Int = 0,
        val text: String = "",
        /** Numéro tel qu'écrit (« 3. ») ; langage d'un bloc de code. */
        val marker: String = "",
        val checked: Boolean = false,
        /** Tableau : l'en-tête, puis les lignes, toutes de même longueur. */
        val rows: List<List<String>> = emptyList(),
        val alignments: List<Alignment> = emptyList()
    ) {
        val isListItem get() = kind == Kind.BULLET || kind == Kind.ORDERED || kind == Kind.TASK
    }

    data class Style(
        val bold: Boolean = false, val italic: Boolean = false, val strike: Boolean = false,
        val code: Boolean = false, val link: String? = null
    )

    data class Span(val text: String, val style: Style = Style())

    // Blocs

    fun blocks(text: String): List<Block> {
        val lines = text.split("\n").map(::Line)
        val blocks = mutableListOf<Block>()
        // Retraits des listes ouvertes, du plus à gauche au plus à droite.
        val indents = mutableListOf<Int>()
        var previousIsBlank = true
        var index = 0
        fun appendToLast(words: String) { blocks[blocks.lastIndex] = blocks.last().let { it.copy(text = it.text + "\n" + words) } }
        while (index < lines.size) {
            val line = lines[index]
            val start = index
            index++
            if (line.rest.isEmpty()) { previousIsBlank = true; continue }
            val afterBlank = previousIsBlank
            previousIsBlank = false

            val fence = line.fence
            if (fence != null) {
                val content = mutableListOf<String>()
                while (index < lines.size && !lines[index].closes(fence)) content += lines[index++].raw
                index++
                blocks += Block(Kind.CODE, start, text = content.joinToString("\n"), marker = fence.info)
                indents.clear()
                continue
            }
            val heading = line.heading
            if (heading != null) {
                blocks += Block(Kind.HEADING, start, level = heading.first, text = heading.second)
                indents.clear()
                continue
            }
            if (line.isRule) {
                blocks += Block(Kind.RULE, start)
                indents.clear()
                continue
            }
            val quote = line.quote
            if (quote != null) {
                val last = blocks.lastOrNull()
                if (!afterBlank && last?.kind == Kind.QUOTE && last.level == quote.first) appendToLast(quote.second)
                else blocks += Block(Kind.QUOTE, start, level = quote.first, text = quote.second)
                indents.clear()
                continue
            }
            val item = line.item
            if (item != null) {
                while (indents.isNotEmpty() && indents.last() > line.indent) indents.removeAt(indents.lastIndex)
                if (indents.isEmpty() || line.indent >= indents.last() + 2) indents += line.indent
                blocks += Block(item.kind, start, level = indents.size - 1, text = item.text, marker = item.marker, checked = item.checked)
                continue
            }
            val table = lines.getOrNull(index)?.tableAlignments
            if (table != null && line.hasPipe && line.cells.size == table.size) {
                val rows = mutableListOf(line.cells)
                index++
                while (index < lines.size && lines[index].hasPipe) {
                    val cells = lines[index++].cells
                    rows += List(table.size) { cells.getOrElse(it) { "" } }
                }
                blocks += Block(Kind.TABLE, start, rows = rows, alignments = table)
                indents.clear()
                continue
            }
            val last = blocks.lastOrNull()
            if (!afterBlank && last != null && (last.kind == Kind.PARAGRAPH || (last.isListItem && line.indent >= 2))) {
                appendToLast(line.rest)
            } else {
                blocks += Block(Kind.PARAGRAPH, start, text = line.rest)
                indents.clear()
            }
        }
        return blocks
    }

    /** Le texte avec la case de la ligne [line] cochée ou décochée ; null si cette ligne n'a pas (ou plus) de case. */
    fun toggledTask(text: String, line: Int): String? {
        val lines = text.split("\n").toMutableList()
        val source = lines.getOrNull(line) ?: return null
        val item = Line(source).item?.takeIf { it.kind == Kind.TASK } ?: return null
        lines[line] = source.replaceRange(item.box, item.box + 1, if (item.checked) " " else "x")
        return lines.joinToString("\n")
    }

    // Dans une ligne

    fun spans(text: String): List<Span> = InlineParser(text).run {
        parse(0, text.length, Style(), 0)
        spans
    }

    // Réglage

    private const val KEPT_NOTES = 500

    /** Les notes de texte, au coffre ou non ; les autres modes ont leur propre affichage. */
    fun applies(note: Note): Boolean = NoteMode.fromKeyword(note.keyword).let { it == NoteMode.PLAIN || it == NoteMode.VAULT }

    /**
     * Le texte à interpréter. Note du coffre (déchiffrée) : sans sa ligne
     * « vault: … », déjà montrée comme titre. Une ligne vide la remplace, pour
     * que les cases gardent leur numéro de ligne ([toggledTask]).
     */
    fun body(text: String, inVault: Boolean): String {
        if (!inVault) return text
        val header = VaultEnvelope.header(text)
        return if (Note.detectedKeyword(header) == VaultEnvelope.KEYWORD) text.substring(header.length) else text
    }

    /** [raw] : notes montrées interprétées sur cet appareil (réglage local, pas dans la note). */
    fun isInterpreted(uuid: String, raw: String): Boolean = uuid in raw.split(",")

    fun setting(interpreted: Boolean, uuid: String, raw: String): String {
        val others = raw.split(",").filter { it.isNotEmpty() && it != uuid }
        return (if (interpreted) others + uuid else others).takeLast(KEPT_NOTES).joinToString(",")
    }

    private val HEADING_MARK = Regex("^#{1,6}[ \\t]+")

    /** Première ligne « # Titre » : le titre sans son dièse Markdown. */
    fun withoutHeadingMark(line: String): String = line.replace(HEADING_MARK, "")

    // Ligne

    private fun isBlank(c: Char) = c == ' ' || c == '\t'
    private fun isSpace(c: Char) = isBlank(c) || c == '\n' || c == '\u00A0' || c == '\u202F'
    private fun isDigit(c: Char) = c in '0'..'9'
    private fun isPunctuation(c: Char) = c in '!'..'/' || c in ':'..'@' || c in '['..'`' || c in '{'..'~'
    private fun String.trimmed() = trim { isBlank(it) }

    private class Item(val kind: Kind, val text: String, val marker: String = "", val checked: Boolean = false, val box: Int = 0)
    private class Fence(val sign: Char, val count: Int, val info: String)

    private class Line(source: String) {
        val raw = source.removeSuffix("\r")
        /** La ligne sans ses blancs de bord. */
        val rest = raw.trimmed()
        private val lead = raw.takeWhile(::isBlank)
        /** Retrait en colonnes (une tabulation en vaut quatre). */
        val indent = lead.sumOf { if (it == '\t') 4.toInt() else 1 }

        private fun run(sign: Char) = rest.takeWhile { it == sign }.length

        val heading: Pair<Int, String>? get() {
            val level = run('#')
            if (level !in 1..6 || level >= rest.length || !isBlank(rest[level])) return null
            val text = rest.substring(level).trimmed()
            // « ## Titre ## » : les dièses de fin ne sont pas du titre.
            val before = text.trimEnd('#')
            return level to if (before.length < text.length && before.isNotEmpty() && isBlank(before.last())) before.trimmed() else text
        }

        val fence: Fence? get() {
            val sign = rest.firstOrNull()?.takeIf { it == '`' || it == '~' } ?: return null
            val count = run(sign)
            val info = rest.substring(count).trimmed()
            return if (count < 3 || (sign == '`' && '`' in info)) null else Fence(sign, count, info)
        }

        fun closes(fence: Fence) = rest.length >= fence.count && rest.all { it == fence.sign }

        val isRule: Boolean get() {
            val sign = rest.firstOrNull()?.takeIf { it == '-' || it == '*' || it == '_' } ?: return false
            return rest.all { it == sign || isBlank(it) } && rest.count { it == sign } >= 3
        }

        val quote: Pair<Int, String>? get() {
            var level = 0
            var index = 0
            while (index < rest.length && rest[index] == '>') {
                level++
                index++
                while (index < rest.length && isBlank(rest[index])) index++
            }
            return if (level == 0) null else level to rest.substring(index)
        }

        val item: Item? get() {
            val first = rest.firstOrNull() ?: return null
            if (first == '-' || first == '*' || first == '+' || first == '•') {
                if (rest.length < 2 || !isBlank(rest[1])) return null
                val content = rest.substring(1).trimmed()
                if (content.length >= 3 && content[0] == '[' && content[2] == ']' && (content.length == 3 || isBlank(content[3])) && content[1] in " xX") {
                    val box = lead.length + rest.length - content.length + 1
                    return Item(Kind.TASK, content.substring(3).trimmed(), checked = content[1] != ' ', box = box)
                }
                return Item(Kind.BULLET, content)
            }
            val digits = rest.takeWhile(::isDigit).length
            if (digits !in 1..9 || digits + 1 >= rest.length || rest[digits] !in ".)" || !isBlank(rest[digits + 1])) return null
            return Item(Kind.ORDERED, rest.substring(digits + 1).trimmed(), marker = rest.substring(0, digits + 1))
        }

        /** Coupée aux « | » non protégés par « \ ». */
        private val pieces: List<String> by lazy {
            val pieces = mutableListOf<String>()
            var start = 0
            var index = 0
            while (index < rest.length) {
                if (rest[index] == '\\') { index += 2; continue }
                if (rest[index] == '|') { pieces += rest.substring(start, index); start = index + 1 }
                index++
            }
            pieces + rest.substring(start)
        }

        val hasPipe get() = pieces.size > 1

        val cells: List<String> get() {
            var all = pieces.map { it.trimmed() }
            if (all.size > 1 && all.first().isEmpty()) all = all.drop(1)
            if (all.size > 1 && all.last().isEmpty()) all = all.dropLast(1)
            return all
        }

        /** « | --- | :-: | --: | » : la ligne qui fait un tableau de celle d'avant. */
        val tableAlignments: List<Alignment>? get() {
            if ('|' !in rest || !rest.all { it == '|' || it == '-' || it == ':' || isBlank(it) }) return null
            return cells.map { cell ->
                val left = cell.startsWith(":")
                val right = cell.endsWith(":")
                val dashes = cell.drop(if (left) 1 else 0).dropLast(if (right) 1 else 0)
                if (dashes.isEmpty() || dashes.any { it != '-' }) return null
                if (left && right) Alignment.CENTER else if (right) Alignment.TRAILING else Alignment.LEADING
            }
        }
    }

    /**
     * Styles dans la ligne, en une passe de gauche à droite. Le travail reste
     * proportionnel au texte : un marqueur sans fermeture n'est cherché qu'une
     * fois, et l'imbrication est limitée.
     */
    private class InlineParser(private val text: String) {
        private class Code(val end: Int, val ticks: Int)
        private class Link(val from: Int, val to: Int, val address: String, val end: Int)

        val spans = mutableListOf<Span>()
        /** Début d'un `code` → sa fin et la longueur de ses accents graves. */
        private val codes = HashMap<Int, Code>()

        init { findCodes() }

        private fun run(index: Int, end: Int): Int {
            var next = index
            while (next < end && text[next] == text[index]) next++
            return next - index
        }

        private fun findCodes() {
            val starts = HashMap<Int, MutableList<Int>>()
            var index = 0
            while (index < text.length) {
                if (text[index] != '`') { index++; continue }
                val count = run(index, text.length)
                starts.getOrPut(count) { mutableListOf() } += index
                index += count
            }
            if (starts.isEmpty()) return
            val used = HashMap<Int, Int>()
            index = 0
            while (index < text.length) {
                if (text[index] == '\\') { index += 2; continue }
                if (text[index] != '`') { index++; continue }
                val count = run(index, text.length)
                val candidates = starts[count].orEmpty()
                var next = used[count] ?: 0
                while (next < candidates.size && candidates[next] <= index) next++
                used[count] = next
                if (next < candidates.size) {
                    codes[index] = Code(candidates[next] + count, count)
                    index = candidates[next] + count
                } else index += count
            }
        }

        private fun emit(from: Int, to: Int, style: Style) { if (from < to) emit(text.substring(from, to), style) }

        private fun emit(words: String, style: Style) {
            if (words.isEmpty()) return
            val last = spans.lastOrNull()
            if (last?.style == style) spans[spans.lastIndex] = Span(last.text + words, style) else spans += Span(words, style)
        }

        fun parse(start: Int, end: Int, style: Style, nesting: Int) {
            var index = start
            // Début du texte ordinaire pas encore écrit.
            var plain = start
            // Marqueurs déjà cherchés en vain plus à gauche : pas de fermeture à droite non plus.
            val hopeless = HashSet<Int>()

            while (index < end) {
                val c = text[index]
                if (c == '\\' && index + 1 < end && (isPunctuation(text[index + 1]) || text[index + 1] == '\n')) {
                    emit(plain, index, style)
                    plain = index + 1
                    index += 2
                    continue
                }
                if (c == '`') {
                    val code = codes[index]
                    if (code != null && code.end <= end) {
                        emit(plain, index, style)
                        var content = text.substring(index + code.ticks, code.end - code.ticks)
                        if (content.length > 2 && content.first() == ' ' && content.last() == ' ' && content.any { it != ' ' }) {
                            content = content.substring(1, content.length - 1)
                        }
                        emit(content, style.copy(code = true))
                        index = code.end
                        plain = index
                    } else index += run(index, end)
                    continue
                }
                if (style.link == null) {
                    val isImage = c == '!' && index + 1 < end && text[index + 1] == '['
                    val link = if (isImage || c == '[') link(if (isImage) index + 1 else index, end) else null
                    if (link != null) {
                        emit(plain, index, style)
                        val linked = style.copy(link = link.address)
                        if (link.from == link.to) emit(link.address, linked) else parse(link.from, link.to, linked, nesting + 1)
                        index = link.end
                        plain = index
                        continue
                    }
                    val isWrapped = c == '<'
                    val from = if (isWrapped) index + 1 else index
                    val address = if (isWrapped || index == 0 || !text[index - 1].isLetterOrDigit()) address(from, end) else null
                    if (address != null && (!isWrapped || (address.second < end && text[address.second] == '>'))) {
                        emit(plain, index, style)
                        emit(from, address.second, style.copy(link = address.first))
                        index = if (isWrapped) address.second + 1 else address.second
                        plain = index
                        continue
                    }
                }
                if (c == '*' || c == '_' || c == '~') {
                    val count = run(index, end)
                    val found = if (nesting < MAX_NESTING && opens(index, count, end)) closing(index, count, end, hopeless) else null
                    if (found != null) {
                        val (at, length) = found
                        emit(plain, index, style)
                        val inner = if (c == '~') style.copy(strike = true)
                            else style.copy(bold = style.bold || length >= 2, italic = style.italic || length != 2)
                        parse(index + length, at, inner, nesting + 1)
                        index = at + length
                        plain = index
                    } else index += count
                    continue
                }
                index++
            }
            emit(plain, end, style)
        }

        // Gras, italique, barré

        private fun opens(index: Int, count: Int, end: Int): Boolean {
            if (index + count >= end || isSpace(text[index + count])) return false
            return when (text[index]) {
                '~' -> count == 2
                '_' -> count <= 3 && (index == 0 || !text[index - 1].isLetterOrDigit())
                else -> count <= 3 && !isMultiplication(index, count)
            }
        }

        /** « 2*3 » : une multiplication, pas un marqueur. */
        private fun isMultiplication(index: Int, count: Int) =
            count == 1 && index > 0 && index + 1 < text.length && isDigit(text[index - 1]) && isDigit(text[index + 1])

        private fun closing(index: Int, count: Int, end: Int, hopeless: MutableSet<Int>): Pair<Int, Int>? {
            val sign = text[index]
            for (length in if (count == 3) listOf(3, 1, 2) else listOf(count)) {
                val key = sign.code * 4 + length
                if (key in hopeless) continue
                closer(sign, length, index + length, end)?.let { return it to length }
                hopeless += key
            }
            return null
        }

        private fun closer(sign: Char, length: Int, from: Int, end: Int): Int? {
            var index = from
            while (index < end) {
                if (text[index] == '\\') { index += 2; continue }
                if (text[index] == '`') { index = codes[index]?.end ?: (index + run(index, end)); continue }
                if (text[index] != sign) { index++; continue }
                val count = run(index, end)
                val next = index + count
                if (count >= length && !(length == 1 && count == 2) && index > from && !isSpace(text[index - 1]) &&
                    (sign != '~' || count == 2) &&
                    (sign != '_' || next >= text.length || !text[next].isLetterOrDigit()) &&
                    (sign != '*' || !isMultiplication(index, count))
                ) return next - length
                index = next
            }
            return null
        }

        // Liens

        /** Adresses qu'une note peut ouvrir ; les autres restent du texte. */
        private fun safe(address: String): String? {
            if (address.any { isSpace(it) || it < ' ' }) return null
            val lower = address.lowercase()
            if (listOf("https://", "http://", "mailto:").any { lower.startsWith(it) && lower.length > it.length }) return address
            return if (lower.startsWith("www.") && lower.length > 4) "https://$address" else null
        }

        private fun link(start: Int, end: Int): Link? {
            var depth = 0
            var index = start
            val limit = minOf(end, start + MAX_LINK_TEXT)
            while (index < limit) {
                val c = text[index]
                if (c == '\\') { index += 2; continue }
                val code = codes[index]
                if (code != null) { index = code.end; continue }
                if (c == '[') depth++
                if (c == ']') { depth--; if (depth == 0) break }
                index++
            }
            if (index >= limit || index + 1 >= end || text[index + 1] != '(') return null
            val close = index
            index += 2
            val last = minOf(end, index + MAX_ADDRESS)
            while (index < last && isBlank(text[index])) index++
            val address: String
            if (index < last && text[index] == '<') {
                val from = index + 1
                while (index < last && text[index] != '>') index++
                if (index >= last) return null
                address = text.substring(from, index)
                index++
            } else {
                val from = index
                var open = 0
                while (index < last && !isSpace(text[index])) {
                    if (text[index] == '(') open++
                    if (text[index] == ')') { if (open == 0) break; open-- }
                    index++
                }
                address = text.substring(from, index)
            }
            while (index < last && isBlank(text[index])) index++
            // Titre facultatif : [texte](adresse "titre").
            if (index < last && (text[index] == '"' || text[index] == '\'')) {
                val sign = text[index]
                index++
                while (index < last && text[index] != sign) index++
                index++
                while (index < last && isBlank(text[index])) index++
            }
            if (index >= last || text[index] != ')') return null
            return safe(address)?.let { Link(start + 1, close, it, index + 1) }
        }

        /**
         * Adresse web écrite telle quelle. La ponctuation qui la suit n'en fait
         * pas partie, une parenthèse fermante seulement si elle ne ferme rien.
         */
        private fun address(start: Int, end: Int): Pair<String, Int>? {
            val prefix = PREFIXES.firstOrNull { start + it.length <= end && text.startsWithAscii(it, start) } ?: return null
            var index = start
            var opened = 0
            var closed = 0
            while (index < end && !isSpace(text[index]) && text[index] !in "<>\"`") {
                if (text[index] == '(') opened++
                if (text[index] == ')') closed++
                index++
            }
            while (index > start) {
                val last = text[index - 1]
                if (last == ')' && closed > opened) closed-- else if (last !in ".,;:!?]}*_~") break
                index--
            }
            if (index <= start + prefix.length) return null
            return safe(text.substring(start, index))?.let { it to index }
        }

        private fun String.startsWithAscii(prefix: String, at: Int) =
            prefix.indices.all { this[at + it] == prefix[it] || (this[at + it] in 'A'..'Z' && this[at + it] + 32 == prefix[it]) }

        private companion object {
            const val MAX_NESTING = 10
            const val MAX_LINK_TEXT = 500
            const val MAX_ADDRESS = 2_000
            val PREFIXES = listOf("https://", "http://", "www.")
        }
    }
}
