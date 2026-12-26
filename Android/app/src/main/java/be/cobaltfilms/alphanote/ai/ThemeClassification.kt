package be.cobaltfilms.alphanote.ai

import be.cobaltfilms.alphanote.domain.NoteOrganizer
import be.cobaltfilms.alphanote.domain.NoteThemes
import be.cobaltfilms.alphanote.domain.SensitiveText
import be.cobaltfilms.alphanote.domain.ShelfBar
import be.cobaltfilms.alphanote.domain.ShelfChoice
import be.cobaltfilms.alphanote.model.Note

/**
 * Rangement par rayon à la JEV : le serveur de décision CLASSE chaque note
 * dans un rayon selon un schéma strict, il ne rédige rien. Port de
 * AI/Features/ThemeClassificationFeature.swift.
 *
 * Uniquement à la demande (« Ranger avec JEV ») : c'est le seul endroit où le
 * **contenu** de notes part vers le serveur (titre et début du texte). Seules
 * partent les notes de « Sans rayon » : ni choisi, ni proposé. Jamais une note
 * du coffre, ni une note qui semble contenir une donnée sensible
 * ([SensitiveText], reconnue ici). Une réponse manquante ou « fourre_tout »
 * laisse la note sans rayon : pas de classement forcé, et elle repartira si on
 * relance. Un rayon n'existe que par ses notes : ranger la première le crée.
 */
object ThemeClassificationFeature {
    /** [theme] : le rayon donné à la note (Note.shelf, jamais une ligne du texte). Null : la note n'est pas rangée. */
    class Shelf(val choice: String, val theme: String?, val description: String)

    /**
     * Les rayons, décrits en phrases : c'est la description qui fait la
     * qualité de la réponse. Mêmes noms que le catalogue local (`ThemeSorter`).
     */
    val shelves: List<Shelf> = listOf(
        Shelf("informatique", "Informatique",
            "commandes de terminal, serveurs, réseau, NAS, Linux, Docker, code, journaux d'erreurs, matériel d'ordinateur, numéros de série et licences de logiciels"),
        Shelf("image_et_son", "Image & son",
            "travail de l'image et du son : tournage, montage, étalonnage, DaVinci Resolve, DCP, mastering, caméras, mixage"),
        Shelf("argent_et_papiers", "Argent & papiers",
            "factures, banque, TVA, impôts, contrats, clients, démarches administratives, candidatures, attestations"),
        Shelf("voyage", "Voyage",
            "préparer ou raconter un voyage : vols, trains, hôtels, itinéraires, valise, visites, vacances"),
        Shelf("loisirs", "Loisirs",
            "temps libre : livres, films et séries à voir, musique, jeux, sport, randonnées, concerts, expositions, sorties, idées de cadeaux"),
        Shelf("vie_perso", "Vie perso",
            "famille, enfants, école, santé, rendez-vous médicaux, maison, travaux et réparations, réflexions personnelles"),
        Shelf("cuisine", "Cuisine",
            "recettes, ingrédients, courses alimentaires"),
        // Pour ce que la règle locale n'a pas vu : les autres ne partent pas.
        Shelf("a_securiser", SensitiveText.SHELF,
            "la note contient elle-même un secret ou une donnée sensible : mot de passe, code d'accès, clé, numéro de carte, de compte ou de pièce d'identité"),
        Shelf("fourre_tout", null,
            "note trop courte ou trop vague pour être rangée (un mot, un lien seul, un minuteur, des chiffres sans contexte)"),
    )

    const val instructions = """Tu classes une note personnelle (français ou anglais) dans un seul rayon.
Réponds uniquement selon le schéma, sans rédiger. En cas de doute, fourre_tout."""

    val rayonField = JEVField.Str(
        choices = shelves.map { it.choice },
        description = "Le rayon où ranger la note. " + shelves.joinToString(". ") { "${it.choice} = ${it.description}" } + "."
    )

    val schema: JEVSchema get() = mapOf("rayon" to rayonField)

    /** Longueur de texte envoyée par note. */
    const val EXCERPT_LENGTH = 700
    const val BATCH_SIZE = 8

    /**
     * Notes à proposer au serveur : celles de « Sans rayon » ([themes] : rayon
     * choisi ou proposé, par uuid), hors coffre, pas vides, et sans donnée
     * sensible, même si [themes] est en retard sur le texte.
     */
    fun candidates(notes: List<Note>, themes: Map<String, String>): List<Note> = notes.filter { note ->
        !note.isDeleted && !note.isVault && ShelfBar.contains(note, ShelfChoice.Unsorted, themes) &&
            NoteOrganizer.meaningfulLines(note).isNotEmpty() && !SensitiveText.isSensitive(note.title, note.content)
    }

    // ---- Messages ----

    /** Ce que dit « Ranger avec JEV ? » avant d'envoyer quoi que ce soit. */
    fun confirmation(count: Int, server: String): String {
        val names = shelves.mapNotNull { it.theme }.joinToString(", ")
        return "Le titre et le début de $count note${if (count > 1) "s" else ""} sans rayon (archives comprises) partiront vers $server, " +
            "qui choisit pour chacune un rayon parmi : $names. Un rayon qui n'existe pas encore est créé ; le texte des notes ne change pas.\n\n" +
            "Ne partent jamais : les notes sécurisées, celles qui ont déjà un rayon, choisi ou proposé, et celles qui semblent contenir " +
            "un mot de passe ou un numéro sensible."
    }

    const val NOTHING_TO_SEND = "Rien à envoyer : les notes sans rayon sont vides, au coffre ou contiennent une donnée sensible, ou tout est déjà rangé."

    /** Bilan : « 3 notes rangées (Voyage 2, Loisirs 1), 2 laissées sans rayon. » */
    fun summary(names: List<String>, unsorted: Int, failed: Int): String {
        val counts = names.groupingBy { it }.eachCount()
        val detail = shelves.mapNotNull { it.theme }.mapNotNull { name -> counts[name]?.let { "$name $it" } }.joinToString(", ")
        val parts = mutableListOf(if (names.isEmpty()) "Aucune note rangée" else "${names.size} note${if (names.size > 1) "s rangées" else " rangée"} ($detail)")
        if (unsorted > 0) parts.add("$unsorted laissée${if (unsorted > 1) "s" else ""} sans rayon")
        if (failed > 0) parts.add("$failed sans réponse")
        return parts.joinToString(", ") + "."
    }

    /** Ce qui part au serveur pour une note : son titre, puis le début du texte utile. */
    fun fragment(note: Note): String {
        val text = NoteThemes.classifiableText(note.title, note.content)
        val title = note.title.trim()
        val body = NoteThemes.prefix(text.body.trim(), EXCERPT_LENGTH)
        return if (title.isEmpty()) body else title + "\n" + body
    }

    data class Outcome(
        /** uuid → rayon décidé par le serveur. */
        val themes: Map<String, String> = emptyMap(),
        /** Notes que le serveur a laissées au fourre-tout. */
        val unsorted: Int = 0,
        /** Notes sans réponse exploitable. */
        val failed: Int = 0,
        /** Message de la première erreur de transport, s'il y en a eu une. */
        val error: String? = null
    )

    /**
     * Classe les notes par lots. Une erreur de serveur arrête tout de suite :
     * ce qui est déjà décidé est rendu, le reste compte comme échec.
     */
    suspend fun classify(
        notes: List<Note>,
        config: JEVConfig,
        transport: JEVTransport = OkHttpJEVTransport,
        progress: suspend (done: Int, total: Int) -> Unit = { _, _ -> }
    ): Outcome {
        val themes = LinkedHashMap<String, String>()
        var unsorted = 0
        var failed = 0
        val byChoice = shelves.associateBy { it.choice }
        var index = 0
        while (index < notes.size) {
            val batch = notes.subList(index, minOf(index + BATCH_SIZE, notes.size))
            when (val result = JEVClient.decider(config, instructions, schema, batch.map(::fragment), transport)) {
                is JEVOutcome.Erreur -> return Outcome(themes, unsorted, failed + notes.size - index, result.message)
                is JEVOutcome.Ok -> for ((note, decision) in batch.zip(result.value)) {
                    val shelf = (decision["rayon"] as? JEVValue.Str)?.let { byChoice[it.value] }
                    when {
                        shelf == null -> failed++
                        shelf.theme != null -> themes[note.uuid] = shelf.theme
                        else -> unsorted++
                    }
                }
            }
            index += batch.size
            progress(index, notes.size)
        }
        return Outcome(themes, unsorted, failed)
    }
}
