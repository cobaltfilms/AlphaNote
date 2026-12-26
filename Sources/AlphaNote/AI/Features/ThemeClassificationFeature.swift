import Foundation

/// Rangement par rayon à la JEV : le serveur de décision CLASSE chaque note
/// dans un rayon selon un schéma strict, il ne rédige rien.
///
/// Uniquement à la demande (« Ranger avec JEV ») : c'est le seul endroit où le
/// **contenu** de notes part vers le serveur (titre et début du texte). Seules
/// partent les notes de « Sans rayon » : ni choisi, ni proposé. Jamais une note
/// du coffre, ni une note qui semble contenir une donnée sensible
/// (`SensitiveText`, reconnue ici). Une réponse manquante ou « fourre_tout »
/// laisse la note sans rayon : pas de classement forcé, et elle repartira si on
/// relance. Un rayon n'existe que par ses notes : ranger la première le crée.
struct ThemeClassificationFeature {
    struct Shelf: Sendable {
        let choice: String
        /// Rayon donné à la note (`Note.shelf`). Nil : la note n'est pas rangée.
        let theme: String?
        let description: String
    }

    /// Les rayons, décrits en phrases : c'est la description qui fait la
    /// qualité de la réponse. Mêmes noms que le catalogue local (`ThemeSorter`).
    static let shelves: [Shelf] = [
        Shelf(choice: "informatique", theme: "Informatique",
              description: "commandes de terminal, serveurs, réseau, NAS, Linux, Docker, code, journaux d'erreurs, matériel d'ordinateur, numéros de série et licences de logiciels"),
        Shelf(choice: "image_et_son", theme: "Image & son",
              description: "travail de l'image et du son : tournage, montage, étalonnage, DaVinci Resolve, DCP, mastering, caméras, mixage"),
        Shelf(choice: "argent_et_papiers", theme: "Argent & papiers",
              description: "factures, banque, TVA, impôts, contrats, clients, démarches administratives, candidatures, attestations"),
        Shelf(choice: "voyage", theme: "Voyage",
              description: "préparer ou raconter un voyage : vols, trains, hôtels, itinéraires, valise, visites, vacances"),
        Shelf(choice: "loisirs", theme: "Loisirs",
              description: "temps libre : livres, films et séries à voir, musique, jeux, sport, randonnées, concerts, expositions, sorties, idées de cadeaux"),
        Shelf(choice: "vie_perso", theme: "Vie perso",
              description: "famille, enfants, école, santé, rendez-vous médicaux, maison, travaux et réparations, réflexions personnelles"),
        Shelf(choice: "cuisine", theme: "Cuisine",
              description: "recettes, ingrédients, courses alimentaires"),
        // Pour ce que la règle locale n'a pas vu : les autres ne partent pas.
        Shelf(choice: "a_securiser", theme: SensitiveText.shelf,
              description: "la note contient elle-même un secret ou une donnée sensible : mot de passe, code d'accès, clé, numéro de carte, de compte ou de pièce d'identité"),
        Shelf(choice: "fourre_tout", theme: nil,
              description: "note trop courte ou trop vague pour être rangée (un mot, un lien seul, un minuteur, des chiffres sans contexte)"),
    ]

    static let instructions = """
    Tu classes une note personnelle (français ou anglais) dans un seul rayon.
    Réponds uniquement selon le schéma, sans rédiger. En cas de doute, fourre_tout.
    """

    static let field: JEVField = .string(
        choices: shelves.map(\.choice),
        description: "Le rayon où ranger la note. " + shelves.map { "\($0.choice) = \($0.description)" }.joined(separator: ". ") + "."
    )

    static let schema: JEVSchema = ["rayon": field]

    /// Longueur de texte envoyée par note.
    static let excerptLength = 700
    static let batchSize = 8

    /// Notes à proposer au serveur : celles de « Sans rayon » (`themes` : rayon
    /// choisi ou proposé, par uuid), hors coffre, pas vides, et sans donnée
    /// sensible, même si `themes` est en retard sur le texte.
    static func candidates(_ notes: [Note], themes: [String: String]) -> [Note] {
        notes.filter { note in
            !note.isDeleted && !note.isVault && ShelfBar.contains(note, in: .unsorted, themes: themes)
                && !NoteOrganizer.meaningfulLines(note).isEmpty
                && !SensitiveText.isSensitive(title: note.title, content: note.content)
        }
    }

    /// Ce qui part au serveur pour une note : son titre, puis le début du texte utile.
    static func fragment(for note: Note) -> String {
        let text = NoteThemes.classifiableText(title: note.title, content: note.content)
        let title = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = String(text.body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(excerptLength))
        return title.isEmpty ? body : title + "\n" + body
    }

    // MARK: - Messages

    /// Ce que dit « Ranger avec JEV ? » avant d'envoyer quoi que ce soit.
    static func confirmation(count: Int, server: String) -> String {
        let names = shelves.compactMap(\.theme).joined(separator: ", ")
        return "Le titre et le début de \(count) note\(count > 1 ? "s" : "") sans rayon (archives comprises) partiront vers \(server), "
            + "qui choisit pour chacune un rayon parmi : \(names). Un rayon qui n'existe pas encore est créé ; le texte des notes ne change pas.\n\n"
            + "Ne partent jamais : les notes sécurisées, celles qui ont déjà un rayon, choisi ou proposé, et celles qui semblent contenir "
            + "un mot de passe ou un numéro sensible."
    }

    static let nothingToSend = "Rien à envoyer : les notes sans rayon sont vides, au coffre ou contiennent une donnée sensible, ou tout est déjà rangé."

    /// Bilan : « 3 notes rangées (Voyage 2, Loisirs 1), 2 laissées sans rayon. »
    static func summary(shelves names: [String], unsorted: Int, failed: Int) -> String {
        let counts = Dictionary(grouping: names, by: { $0 }).mapValues(\.count)
        let detail = shelves.compactMap(\.theme).compactMap { name in counts[name].map { "\(name) \($0)" } }.joined(separator: ", ")
        var parts = [names.isEmpty ? "Aucune note rangée" : "\(names.count) note\(names.count > 1 ? "s rangées" : " rangée") (\(detail))"]
        if unsorted > 0 { parts.append("\(unsorted) laissée\(unsorted > 1 ? "s" : "") sans rayon") }
        if failed > 0 { parts.append("\(failed) sans réponse") }
        return parts.joined(separator: ", ") + "."
    }

    struct Outcome: Sendable, Equatable {
        /// uuid → rayon décidé par le serveur.
        var themes: [String: String] = [:]
        /// Notes que le serveur a laissées au fourre-tout.
        var unsorted = 0
        /// Notes sans réponse exploitable.
        var failed = 0
        /// Message de la première erreur de transport, s'il y en a eu une.
        var error: String?
    }

    /// Classe les notes par lots. Une erreur de serveur arrête tout de suite :
    /// ce qui est déjà décidé est rendu, le reste compte comme échec.
    func classify(
        _ notes: [Note],
        config: JEVConfig,
        transport: JEVTransport = URLSessionJEVTransport(),
        progress: @Sendable (Int, Int) async -> Void = { _, _ in }
    ) async -> Outcome {
        var outcome = Outcome()
        let byChoice = Dictionary(uniqueKeysWithValues: Self.shelves.map { ($0.choice, $0) })
        var index = 0
        while index < notes.count {
            let batch = Array(notes[index..<min(index + Self.batchSize, notes.count)])
            let result = await JEVClient.decider(
                config: config, instructions: Self.instructions, schema: Self.schema,
                fragments: batch.map(Self.fragment(for:)), transport: transport
            )
            switch result {
            case let .erreur(message):
                outcome.error = message
                outcome.failed += notes.count - index
                return outcome
            case let .ok(decisions):
                for (note, decision) in zip(batch, decisions) {
                    guard case let .string(choice)? = decision["rayon"], let shelf = byChoice[choice] else {
                        outcome.failed += 1
                        continue
                    }
                    if let theme = shelf.theme { outcome.themes[note.uuid] = theme } else { outcome.unsorted += 1 }
                }
            }
            index += batch.count
            await progress(index, notes.count)
        }
        return outcome
    }
}
