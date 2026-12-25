package be.cobaltfilms.alphanote.domain

import be.cobaltfilms.alphanote.model.Note

/** Ce que montre la liste : toutes les notes, un rayon, ou celles qui n'en ont pas. */
sealed class ShelfChoice {
    data object All : ShelfChoice()
    data object Unsorted : ShelfChoice()
    data class Shelf(val name: String) : ShelfChoice()

    val raw: String
        get() = when (this) {
            All -> "all"
            Unsorted -> "none"
            is Shelf -> PREFIX + name
        }

    /** Nom du rayon montré, null pour « Toutes » et « Sans rayon ». */
    val shelfName: String? get() = (this as? Shelf)?.name

    /** Le même endroit (« Cuisine » et « cuisine » sont un seul rayon). */
    fun isSame(other: ShelfChoice): Boolean =
        if (this is Shelf && other is Shelf) NoteThemes.key(name) == NoteThemes.key(other.name) else this == other

    companion object {
        private const val PREFIX = "shelf:"

        /** Valeur enregistrée ; inconnue ou absente : toutes les notes. */
        fun fromRaw(raw: String?): ShelfChoice = when {
            raw == "none" -> Unsorted
            raw != null && raw.startsWith(PREFIX) -> NoteShelves.normalizedName(raw.removePrefix(PREFIX))?.let(::Shelf) ?: All
            else -> All
        }
    }
}

/**
 * La barre des rayons : ce qu'elle montre et dans quel ordre. `themes` est
 * uuid → rayon choisi ou proposé ([ThemeSorter]). Une note du coffre n'a
 * jamais de rayon : elle n'est que dans « Toutes ». Mêmes règles que côté Apple
 * (`Models/ShelfBar.swift`), vérifiées par docs/vectors/shelf-bar-v1.json.
 */
object ShelfBar {
    /** [count] : notes actives du rayon (les archives ne comptent pas). */
    data class Entry(val name: String, val count: Int) {
        val key: String get() = NoteThemes.key(name)
    }

    const val UNSORTED_TITLE = "Sans rayon"
    /** Rayons montrés sans tout déplier. */
    const val MAX_VISIBLE = 8

    fun shelf(note: Note, themes: Map<String, String>): String? =
        if (note.isVault) null else note.shelfName ?: themes[note.uuid]

    fun contains(note: Note, choice: ShelfChoice, themes: Map<String, String>): Boolean = when (choice) {
        ShelfChoice.All -> true
        ShelfChoice.Unsorted -> !note.isVault && shelf(note, themes) == null
        is ShelfChoice.Shelf -> shelf(note, themes)?.let(NoteThemes::key) == NoteThemes.key(choice.name)
    }

    /**
     * La recherche traverse toutes les notes : texte, titre et nom du rayon.
     * Note du coffre : seul son titre est cherchable.
     */
    fun matches(note: Note, query: String, themes: Map<String, String>): Boolean {
        val lower = query.trim().lowercase()
        if (lower.isEmpty()) return true
        return (if (note.isVault) note.effectiveTitle else note.content).lowercase().contains(lower) ||
            note.title.lowercase().contains(lower) || shelf(note, themes)?.lowercase()?.contains(lower) == true
    }

    /**
     * Rayons des notes actives. [previous] est l'ordre déjà affiché : il ne
     * bouge pas sous le doigt, un nouveau rayon s'ajoute à la fin. Sans lui :
     * du plus rempli au moins rempli. Le rayon choisi reste, même vide.
     */
    fun entries(active: List<Note>, themes: Map<String, String>, previous: List<String>, choice: ShelfChoice): List<Entry> {
        val names = HashMap<String, String>()
        val counts = HashMap<String, Int>()
        for (note in active) {
            val name = shelf(note, themes) ?: continue
            val key = NoteThemes.key(name)
            counts[key] = (counts[key] ?: 0) + 1
            // Deux écritures d'un même rayon : la première dans l'ordre des points de code.
            val known = names[key]
            if (known == null || NoteShelves.codePointsPrecede(name, known)) names[key] = name
        }
        choice.shelfName?.let { names.putIfAbsent(NoteThemes.key(it), it) }
        val kept = previous.map(NoteThemes::key).filter { it in names }
        val added = names.keys.filter { it !in kept }.sortedWith { lhs, rhs ->
            val difference = (counts[rhs] ?: 0) - (counts[lhs] ?: 0)
            if (difference != 0) difference else if (NoteShelves.codePointsPrecede(lhs, rhs)) -1 else 1
        }
        return (kept + added).map { Entry(names[it] ?: it, counts[it] ?: 0) }
    }

    fun unsortedCount(active: List<Note>, themes: Map<String, String>): Int =
        active.count { contains(it, ShelfChoice.Unsorted, themes) }

    /** Les premiers rayons, le rayon choisi toujours compris. */
    fun visible(entries: List<Entry>, choice: ShelfChoice): List<Entry> {
        if (entries.size <= MAX_VISIBLE) return entries
        val head = entries.take(MAX_VISIBLE)
        val chosen = choice.shelfName?.let(NoteThemes::key) ?: return head
        if (head.any { it.key == chosen }) return head
        val entry = entries.firstOrNull { it.key == chosen } ?: return head
        return head.dropLast(1) + entry
    }

    /** Rayon suivant ou précédent : Toutes, les rayons, Sans rayon, puis on recommence. */
    fun step(choice: ShelfChoice, delta: Int, names: List<String>): ShelfChoice {
        val places = listOf(ShelfChoice.All) + names.map(ShelfChoice::Shelf) + ShelfChoice.Unsorted
        val index = places.indexOfFirst { it.isSame(choice) }.coerceAtLeast(0)
        return places[Math.floorMod(index + delta, places.size)]
    }
}
