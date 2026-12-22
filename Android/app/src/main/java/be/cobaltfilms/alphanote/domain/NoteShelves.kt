package be.cobaltfilms.alphanote.domain

import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.sync.CloudNoteDto
import be.cobaltfilms.alphanote.sync.SyncMergePolicy
import be.cobaltfilms.alphanote.vault.VaultEnvelope

/**
 * Étagère d'une note, hors de son texte (décision 9, docs/ETAGERES-HORS-CONTENU.md).
 *
 * Le thème d'une note n'est plus une ligne « thème : … » de son texte : c'est
 * un champ à part, [Note.shelf], daté par [Note.shelfUpdatedAt]. Ranger une
 * note ne change ni son texte, ni `updatedAt`, ni `lastModifiedByDeviceId` :
 * jamais de conflit de texte, et la note ne repart que pour son étagère.
 *
 * Même format et mêmes règles que le Mac et l'iPhone (`Models/NoteShelves.swift`),
 * vérifiés par docs/vectors/shelves-v1.json (NoteShelvesVectorTest).
 */
class ShelfState(name: String?, updatedAt: Long?) {
    /** Nom normalisé ([NoteThemes.normalized]), null : pas d'étagère. */
    val name: String? = NoteShelves.normalizedName(name)
    /** Date du dernier rangement (ms), null : jamais rangée. */
    val updatedAt: Long? = updatedAt

    fun withName(newName: String?): ShelfState = ShelfState(newName, updatedAt)

    override fun equals(other: Any?): Boolean = other is ShelfState && other.name == name && other.updatedAt == updatedAt
    override fun hashCode(): Int = (name?.hashCode() ?: 0) * 31 + (updatedAt?.hashCode() ?: 0)
    override fun toString(): String = "ShelfState(name=$name, updatedAt=$updatedAt)"

    companion object {
        val NEVER = ShelfState(null, null)
    }
}

object NoteShelves {
    /** Nom d'étagère présentable, null quand il est vide. */
    fun normalizedName(raw: String?): String? {
        if (raw == null) return null
        return NoteThemes.normalized(raw).takeIf { it.isNotEmpty() }
    }

    // ---- Fusion ----

    /**
     * Étagère gardée entre deux copies. Null : la copie n'en dit rien (écrite
     * par une 0.7.0, sans les clés) et n'a pas d'avis. Le rangement le plus
     * récent gagne ; à égalité, un nom l'emporte sur « pas d'étagère », puis la
     * plus petite [NoteThemes.key], puis le plus petit nom (points de code) :
     * le même résultat sur chaque appareil, quel que soit l'ordre.
     */
    fun merge(lhs: ShelfState?, rhs: ShelfState?): ShelfState? {
        if (lhs == null) return rhs
        if (rhs == null) return lhs
        return if (wins(lhs, rhs)) lhs else rhs
    }

    /** [lhs] l'emporte sur [rhs] (ou lui est identique). */
    fun wins(lhs: ShelfState, rhs: ShelfState): Boolean {
        val l = lhs.updatedAt
        val r = rhs.updatedAt
        when {
            l != null && r != null && l != r -> return l > r
            l != null && r == null -> return true
            l == null && r != null -> return false
        }
        val ln = lhs.name
        val rn = rhs.name
        return when {
            ln == null -> rn == null
            rn == null -> true
            else -> {
                val lk = NoteThemes.key(ln)
                val rk = NoteThemes.key(rn)
                if (lk != rk) codePointsPrecede(lk, rk) else ln == rn || codePointsPrecede(ln, rn)
            }
        }
    }

    /** Ordre des points de code Unicode : le même en Kotlin et en Swift (pas l'ordre UTF-16 de compareTo). */
    fun codePointsPrecede(lhs: String, rhs: String): Boolean {
        val a = lhs.codePoints().toArray()
        val b = rhs.codePoints().toArray()
        for (index in 0 until minOf(a.size, b.size)) {
            if (a[index] != b[index]) return a[index] < b[index]
        }
        return a.size < b.size
    }

    // ---- Absorption d'une ligne « thème : … » ----

    data class Absorbed(
        /** Le texte sans la ligne (ni celles qui répètent ce thème). */
        val content: String,
        /** Le nom lu, tel qu'il est écrit. */
        val shelf: String
    )

    /**
     * Une ligne « thème : X » ne devient une étagère que dans une note de texte
     * ordinaire : pas dans une note code, math, liste, minuteur ou du coffre
     * (en-tête de mode en première ligne, ou texte scellé), dont le texte reste
     * toujours tel quel (« theme: dark » d'un réglage, une ligne « thème : »
     * d'une liste).
     */
    fun takesThemeLines(content: String): Boolean =
        Note.detectedKeyword(content).isEmpty() && !VaultEnvelope.isSealed(content)

    /**
     * Nom d'une ligne de thème quand il devient une étagère tel quel : null si
     * la ligne n'en est pas une, ou si son nom changerait en devenant une
     * étagère (espaces à resserrer, plus de 40 caractères, espace autre que
     * l'espace ordinaire). Une telle ligne est du texte (« Thème : la liberté
     * chez Camus, dissertation à rendre lundi… ») et le reste, intacte. Même
     * règle que le Mac et l'iPhone.
     */
    fun exactName(raw: String): String? {
        val written = NoteThemes.writtenName(raw) ?: return null
        if (written.isEmpty()) return null
        if (written.any { it != ' ' && it.category == CharCategory.SPACE_SEPARATOR }) return null
        return written.takeIf { NoteThemes.normalized(it) == it }
    }

    /**
     * Une ligne « thème : X » ajoutée au texte (tapée, écrite par une 0.7.0)
     * devient l'étagère. C'est la dernière ligne de thème du texte, et elle
     * n'est prise que si elle est nouvelle par rapport à [previous] (le texte
     * d'avant ; null : aucun) : plus de lignes de ce nom qu'avant. Jamais dans
     * une note à mode ([takesThemeLines]) ni quand son nom changerait
     * ([exactName]) : la note garde alors son texte tel quel. Null : rien à
     * absorber.
     */
    fun absorb(content: String, previous: String?): Absorbed? {
        if (!takesThemeLines(content)) return null
        val lines = content.split("\n")
        val last = lines.lastOrNull { NoteThemes.explicit(it) != null } ?: return null
        val name = exactName(last) ?: return null
        val target = NoteThemes.key(name)
        if (lineCount(lines, target) <= lineCount((previous ?: "").split("\n"), target)) return null
        val kept = lines.filterNot { line -> exactName(line)?.let(NoteThemes::key) == target }
        return Absorbed(kept.joinToString("\n"), name)
    }

    /**
     * Import (fichiers, Markdown exporté) : seule une DERNIÈRE ligne « thème : X »
     * (avant les pièces jointes et les lignes vides de la fin) devient
     * l'étagère, comme l'écrit l'export Markdown, aux mêmes conditions que
     * [absorb] (note de texte, nom exact) ; seule cette ligne quitte le texte.
     * Ailleurs, une telle ligne reste du texte (« Thème : pirates » d'une liste
     * de fête). Null : pas de ligne finale.
     */
    fun finalLine(content: String): Absorbed? {
        if (!takesThemeLines(content)) return null
        val lines = content.split("\n").toMutableList()
        var index = lines.lastIndex
        while (index >= 0 && (NoteAttachments.isImageLine(lines[index]) || NoteThemes.trimSpaces(lines[index]).isEmpty())) index--
        if (index < 0) return null
        val name = exactName(lines[index]) ?: return null
        lines.removeAt(index)
        return Absorbed(lines.joinToString("\n"), name)
    }

    private fun lineCount(lines: List<String>, key: String): Int =
        lines.count { line -> exactName(line)?.let(NoteThemes::key) == key }

    // ---- Dates de rangement ----

    /**
     * Date d'un rangement fait ici : maintenant, et toujours après le précédent
     * (+ 1 ms au moins), même quand celui-ci vient d'une horloge en avance : un
     * nouveau choix l'emporte toujours sur l'ancien.
     */
    fun stamp(now: Long, previous: Long?): Long = if (previous == null) now else maxOf(now, previous + 1)

    // ---- Migration (une fois par appareil, puis à chaque lancement) ----

    /**
     * Passage au nouveau format : la ligne de thème d'une note active ou
     * archivée de texte ordinaire, hors coffre, jamais rangée encore, devient
     * son étagère, datée de la version qui la portait. Le texte perd la ligne et
     * gagne 1 ms (`lastModifiedByDeviceId` ne change pas) : le même résultat sur
     * chaque appareil, envoyé une fois par le premier. Null : la note ne change pas.
     */
    fun migrated(note: Note): Note? {
        if (note.isDeleted || note.isVault || note.shelfUpdatedAt != null) return null
        val absorbed = absorb(note.content, previous = null) ?: return null
        return note.copy(
            content = absorbed.content,
            keyword = Note.detectedKeyword(absorbed.content),
            shelf = absorbed.shelf,
            shelfUpdatedAt = note.updatedAt,
            updatedAt = note.updatedAt + 1
        )
    }

    // ---- Export Markdown ----

    /**
     * Texte d'une note dans un export Markdown : son étagère en dernière ligne
     * (`thème : X`, avant les pièces jointes), que l'import relit. Une note à
     * mode (code, liste…) ou du coffre n'a pas cette ligne : l'import ne la
     * reprendrait pas, elle resterait dans son texte.
     */
    fun markdownText(note: Note): String =
        if (note.isVault || !takesThemeLines(note.content)) note.content
        else NoteThemes.appendingThemeLine(note.shelfName, note.content)

    // ---- Synchro ----

    /**
     * Version gardée quand [incoming] arrive et que [local] est la ligne d'ici
     * (null : la note est nouvelle). Le texte suit la règle de toujours
     * ([SyncMergePolicy.isStrictlyNewer]) ; l'étagère se fusionne à part
     * ([merge]). Une copie écrite par une 0.7.0 (sans les clés) qui gagne et
     * porte une nouvelle ligne de thème : la ligne est absorbée (texte + 1 ms,
     * même appareil), et ne remplace l'étagère que si sa version est plus
     * récente. Une note du coffre n'a jamais de nom d'étagère.
     */
    fun mergedVersion(local: CloudNoteDto?, incoming: CloudNoteDto): CloudNoteDto {
        var received = incoming
        val receivedShelf = received.shelf
        if (received.isVaultNote && receivedShelf != null) received = received.copy(shelf = receivedShelf.withName(null))
        val textFromIncoming = local == null || SyncMergePolicy.isStrictlyNewer(received, local)
        var text = if (textFromIncoming || local == null) received else local
        var incomingShelf = received.shelf
        if (textFromIncoming && received.shelf == null && !received.isDeleted && !received.isVaultNote) {
            absorb(received.content, previous = local?.content)?.let { absorbed ->
                text = text.withText(absorbed.content, received.updatedAt + 1)
                incomingShelf = ShelfState(absorbed.shelf, received.updatedAt)
            }
        }
        var shelf = merge(local?.shelf ?: (if (local == null) null else ShelfState.NEVER), incomingShelf) ?: ShelfState.NEVER
        if (text.isVaultNote) shelf = shelf.withName(null)
        return text.copy(shelf = shelf)
    }
}
