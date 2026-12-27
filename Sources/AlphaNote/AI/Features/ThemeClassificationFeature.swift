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
///
/// Les rayons créés par l'utilisateur sont proposés avec les autres, décrits par
/// leur nom (`customNames`) : seul ce nom part, jamais les notes qu'ils contiennent.
struct ThemeClassificationFeature {
    struct Shelf: Sendable {
        let choice: String
        /// Rayon donné à la note (`Note.shelf`). Nil : la note n'est pas rangée.
        let theme: String?
        let description: String
    }

    /// Les rayons intégrés, décrits en phrases : c'est la description qui fait la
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
              description: "note qui ne correspond à aucun autre rayon, ou trop courte ou trop vague pour être rangée (un mot, un lien seul, des chiffres sans contexte)"),
    ]

    // MARK: - Rayons de l'utilisateur

    /// Rayons de l'utilisateur proposés au plus : la réponse se dégrade quand la liste s'allonge.
    static let maxCustomShelves = 20

    /// Rayons créés par l'utilisateur : ceux choisis pour des notes actives,
    /// hors coffre (le nom d'un rayon qui ne contient que des notes sécurisées
    /// ne part pas), absents des rayons intégrés et sans donnée sensible dans
    /// le nom. Du plus rempli au moins rempli.
    static func customNames(_ notes: [Note]) -> [String] {
        let builtIn = Set(shelves.compactMap(\.theme).map(NoteThemes.key))
        var names: [String: String] = [:]
        var counts: [String: Int] = [:]
        for note in notes where !note.isDeleted && !note.archived && !note.isVault {
            guard let name = NoteShelves.normalizedName(note.shelf) else { continue }
            let key = NoteThemes.key(name)
            guard !builtIn.contains(key), !SensitiveText.isSensitive(title: "", content: name) else { continue }
            counts[key, default: 0] += 1
            if let known = names[key], !NoteShelves.codePointsPrecede(name, known) { continue }
            names[key] = name
        }
        let keys = names.keys.sorted {
            let lhs = counts[$0] ?? 0, rhs = counts[$1] ?? 0
            return lhs != rhs ? lhs > rhs : NoteShelves.codePointsPrecede($0, $1)
        }
        return keys.prefix(maxCustomShelves).compactMap { names[$0] }
    }

    static func customDescription(_ name: String) -> String {
        "rayon créé par l'utilisateur et nommé « \(name) » : toute note dont le sujet ou le type correspond à ce nom"
    }

    /// Rayons proposés au serveur : les intégrés, ceux de l'utilisateur, puis le
    /// fourre-tout. Le choix reprend le nom (« Vie de chat » → vie_de_chat) :
    /// mesuré, une clé neutre (« rayon_3 ») fait nettement moins bien. Elle ne
    /// sert qu'à un nom sans lettre latine ni chiffre.
    static func shelves(custom: [String]) -> [Shelf] {
        var used = Set(shelves.map(\.choice))
        let own = custom.enumerated().map { index, name -> Shelf in
            let slug = NoteThemes.key(name).split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.joined(separator: "_")
            let base = slug.isEmpty ? "rayon_\(index + 1)" : slug
            var choice = base
            var suffix = 2
            while !used.insert(choice).inserted {
                choice = "\(base)_\(suffix)"
                suffix += 1
            }
            return Shelf(choice: choice, theme: name, description: customDescription(name))
        }
        return shelves.dropLast() + own + shelves.suffix(1)
    }

    static let instructions = """
    Tu classes une note personnelle (français ou anglais) dans un seul rayon.
    Réponds uniquement selon le schéma, sans rédiger. En cas de doute, fourre_tout.
    """

    static func field(_ shelves: [Shelf] = shelves) -> JEVField {
        .string(
            choices: shelves.map(\.choice),
            description: "Le rayon où ranger la note. " + shelves.map { "\($0.choice) = \($0.description)" }.joined(separator: ". ") + "."
        )
    }

    static func schema(custom: [String] = []) -> JEVSchema { ["rayon": field(shelves(custom: custom))] }

    /// Dit au serveur ce qu'est une note minuteur : « countdown 10:00 » seul, ou
    /// « Œuf à la coque », ne le montre pas.
    static let timerType = "Type de note : minuteur (compte à rebours, chronomètre ou alarme)"

    /// Longueur de texte envoyée par note.
    static let excerptLength = 700
    static let batchSize = 8

    /// Notes à proposer au serveur : celles de « Sans rayon » (`themes` : rayon
    /// choisi ou proposé, par uuid), hors coffre, pas vides (un minuteur ne l'est
    /// jamais : son type suffit), et sans donnée sensible, même si `themes` est en retard sur le texte.
    static func candidates(_ notes: [Note], themes: [String: String]) -> [Note] {
        notes.filter { note in
            !note.isDeleted && !note.isVault && ShelfBar.contains(note, in: .unsorted, themes: themes)
                && (note.keyword == "timer" || !NoteOrganizer.meaningfulLines(note).isEmpty)
                && !SensitiveText.isSensitive(title: note.title, content: note.content)
        }
    }

    /// Ce qui part au serveur pour une note : son type si c'est un minuteur, son
    /// titre, puis le début du texte utile.
    static func fragment(for note: Note) -> String {
        let text = NoteThemes.classifiableText(title: note.title, content: note.content)
        let title = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = String(text.body.trimmingCharacters(in: .whitespacesAndNewlines).prefix(excerptLength))
        let type = note.keyword == "timer" ? timerType : ""
        return (title.isEmpty ? [type, body] : [type, title, body]).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // MARK: - Messages

    /// Ce que dit « Ranger avec JEV ? » avant d'envoyer quoi que ce soit.
    static func confirmation(count: Int, server: String, custom: [String] = []) -> String {
        let names = shelves(custom: custom).compactMap(\.theme).joined(separator: ", ")
        return "Le titre et le début de \(count) note\(count > 1 ? "s" : "") sans rayon (archives comprises) partiront vers \(server), "
            + "qui choisit pour chacune un rayon parmi : \(names). Un rayon qui n'existe pas encore est créé ; le texte des notes ne change pas."
            + (custom.isEmpty ? "" : " Le nom des rayons que tu as créés part aussi.") + "\n\n"
            + "Ne partent jamais : les notes sécurisées, celles qui ont déjà un rayon, choisi ou proposé, et celles qui semblent contenir "
            + "un mot de passe ou un numéro sensible."
    }

    static let nothingToSend = "Rien à envoyer : les notes sans rayon sont vides, au coffre ou contiennent une donnée sensible, ou tout est déjà rangé."

    /// Bilan : « 3 notes rangées (Voyage 2, Loisirs 1), 2 laissées sans rayon. »
    static func summary(shelves names: [String], unsorted: Int, failed: Int) -> String {
        let counts = Dictionary(grouping: names, by: { $0 }).mapValues(\.count)
        let builtIn = shelves.compactMap(\.theme)
        let own = counts.keys.filter { !builtIn.contains($0) }.sorted(by: NoteShelves.codePointsPrecede)
        let detail = (builtIn + own).compactMap { name in counts[name].map { "\(name) \($0)" } }.joined(separator: ", ")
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
        custom: [String] = [],
        config: JEVConfig,
        transport: JEVTransport = URLSessionJEVTransport(),
        progress: @Sendable (Int, Int) async -> Void = { _, _ in }
    ) async -> Outcome {
        var outcome = Outcome()
        let byChoice = Dictionary(uniqueKeysWithValues: Self.shelves(custom: custom).map { ($0.choice, $0) })
        let schema = Self.schema(custom: custom)
        var index = 0
        while index < notes.count {
            let batch = Array(notes[index..<min(index + Self.batchSize, notes.count)])
            let result = await JEVClient.decider(
                config: config, instructions: Self.instructions, schema: schema,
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
