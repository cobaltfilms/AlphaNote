import SwiftUI
import AppKit

struct HelpCenterView: View {
    @State private var selectedSection: HelpSection = .quickStart

    var body: some View {
        NavigationSplitView {
            List(HelpSection.allCases, selection: $selectedSection) { section in
                Label(section.title, systemImage: section.symbol)
                    .tag(section)
            }
            .listStyle(.sidebar)
            .navigationTitle("Aide AlphaNote")
            .padding(.top, 6)
        } detail: {
            ScrollView {
                markdownView(for: selectedSection.markdown)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(28)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .navigationTitle(selectedSection.title)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Ouvrir le guide") {
                        Self.openGuideInExternalViewer()
                    }
                }
            }
        }
        .frame(minWidth: 840, minHeight: 620)
    }

    @ViewBuilder
    private func markdownView(for markdown: String) -> some View {
        HelpMarkdownView(markdown: markdown)
    }

    static func openGuideInExternalViewer() {
        if let url = HelpDocumentationLoader.guideURL {
            NSWorkspace.shared.open(url)
            return
        }

        let fallback = HelpDocumentationLoader.fullGuideMarkdown
        guard !fallback.isEmpty else { return }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("AlphaNote-Guide-Complet.md")
        try? fallback.write(to: tempURL, atomically: true, encoding: .utf8)
        NSWorkspace.shared.open(tempURL)
    }
}

struct HelpMarkdownView: View {
    let markdown: String

    enum RowKind: Equatable {
        case h1
        case h2
        case h3
        case bullet
        case numbered(String)
        case body
        case code
        case empty

        /// Une ligne ordinaire qui suit peut la continuer.
        var continues: Bool {
            switch self {
            case .bullet, .numbered, .body: return true
            case .h1, .h2, .h3, .code, .empty: return false
            }
        }
    }

    struct Row: Identifiable {
        let id = UUID()
        let kind: RowKind
        let text: String
    }

    private var rows: [Row] { Self.rows(from: markdown) }

    /// Une ligne par rangée, sauf les lignes qui continuent la précédente
    /// (le guide est coupé à 80 colonnes) : elles rejoignent son paragraphe,
    /// puce ou numéro. Un titre n'a qu'une ligne ; deux espaces en fin de
    /// ligne forcent le retour à la ligne, comme en Markdown.
    static func rows(from markdown: String) -> [Row] {
        var rows: [Row] = []
        var previousEndsWithBreak = false
        var inCodeBlock = false
        for rawLine in markdown.components(separatedBy: .newlines) {
            // Bloc ``` : chaque ligne telle quelle, en police fixe.
            if rawLine.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inCodeBlock.toggle()
                continue
            }
            if inCodeBlock {
                rows.append(Row(kind: .code, text: rawLine))
                continue
            }
            let row = parseRow(rawLine)
            defer { previousEndsWithBreak = rawLine.hasSuffix("  ") }
            if row.kind == .body, !previousEndsWithBreak, let last = rows.last, last.kind.continues {
                rows[rows.count - 1] = Row(kind: last.kind, text: last.text + " " + row.text)
            } else {
                rows.append(row)
            }
        }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(rows) { row in
                rowView(row)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func rowView(_ row: Row) -> some View {
        switch row.kind {
        case .h1:
            formattedText(row.text)
                .font(.system(size: 30, weight: .bold))
                .padding(.top, 10)
                .padding(.bottom, 4)
        case .h2:
            formattedText(row.text)
                .font(.system(size: 21, weight: .semibold))
                .padding(.top, 8)
                .padding(.bottom, 3)
        case .h3:
            formattedText(row.text)
                .font(.system(size: 17, weight: .semibold))
                .padding(.top, 6)
                .padding(.bottom, 2)
        case .bullet:
            HStack(alignment: .top, spacing: 8) {
                Text("•")
                    .font(.system(size: 14, weight: .semibold))
                formattedText(row.text)
                    .font(.system(size: 15))
                    .lineSpacing(3)
            }
        case let .numbered(number):
            HStack(alignment: .top, spacing: 8) {
                Text(number)
                    .font(.system(size: 14, weight: .semibold))
                formattedText(row.text)
                    .font(.system(size: 15))
                    .lineSpacing(3)
            }
        case .body:
            formattedText(row.text)
                .font(.system(size: 15))
                .lineSpacing(3)
        case .code:
            Text(row.text)
                .font(.system(size: 14, design: .monospaced))
        case .empty:
            Color.clear
                .frame(height: 6)
        }
    }

    private static func parseRow(_ rawLine: String) -> Row {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        if line.isEmpty {
            return Row(kind: .empty, text: "")
        }

        if line.hasPrefix("# ") {
            return Row(kind: .h1, text: String(line.dropFirst(2)))
        }

        if line.hasPrefix("## ") {
            return Row(kind: .h2, text: String(line.dropFirst(3)))
        }

        if line.hasPrefix("### ") {
            return Row(kind: .h3, text: String(line.dropFirst(4)))
        }

        if line.hasPrefix("- ") {
            return Row(kind: .bullet, text: String(line.dropFirst(2)))
        }

        if let numbered = parseNumberedLine(line) {
            return numbered
        }

        return Row(kind: .body, text: line)
    }

    private static func parseNumberedLine(_ line: String) -> Row? {
        let pattern = #"^(\d+\.)\s+(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(
                in: line,
                range: NSRange(line.startIndex..., in: line)
              ),
              let numberRange = Range(match.range(at: 1), in: line),
              let textRange = Range(match.range(at: 2), in: line) else {
            return nil
        }

        return Row(kind: .numbered(String(line[numberRange])), text: String(line[textRange]))
    }

    private func formattedText(_ text: String) -> Text {
        if let attributed = try? AttributedString(markdown: text) {
            return Text(attributed)
        }
        return Text(text)
    }
}

enum HelpSection: String, CaseIterable, Identifiable {
    case quickStart
    case shortcuts
    case noteModes
    case sync
    case settings
    case troubleshooting
    case fullGuide

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quickStart:
            return "Démarrage"
        case .shortcuts:
            return "Raccourcis"
        case .noteModes:
            return "Modes de notes"
        case .sync:
            return "Synchronisation"
        case .settings:
            return "Réglages"
        case .troubleshooting:
            return "Dépannage"
        case .fullGuide:
            return "Guide complet"
        }
    }

    var symbol: String {
        switch self {
        case .quickStart:
            return "play.circle"
        case .shortcuts:
            return "keyboard"
        case .noteModes:
            return "square.and.pencil"
        case .sync:
            return "arrow.triangle.2.circlepath"
        case .settings:
            return "gearshape"
        case .troubleshooting:
            return "wrench.and.screwdriver"
        case .fullGuide:
            return "doc.text"
        }
    }

    var markdown: String {
        switch self {
        case .quickStart:
            return """
            # Démarrage rapide

            1. Appuyez sur le raccourci global (⌥A par défaut, réglable) : la fenêtre apparaît au-dessus de tout.
            2. Écrivez. C'est tout.
            3. Tapez `math`, `list`, `code` ou `timer` en première ligne pour changer le mode — ou choisissez-le dans la pastille en haut à droite.
            4. Échap cache la fenêtre. Les notes vides disparaissent toutes seules.

            ## Naviguer

            - `⌥⌘L` ouvre le volet des notes à gauche (recherche, épinglées, archives). Il pousse l'éditeur et reste ouvert tant que vous ne le refermez pas ; ↑ / ↓ dans la recherche changent de note.
            - Swipe horizontal sur le trackpad, ou `⌥⌘←` / `⌥⌘→`, pour passer d'une note à l'autre.
            - `⌘K` ouvre la demande en langage naturel (« minuteur 25 min », « courses : pain, lait »). Les règles d'AlphaNote décident de l'action ; une phrase non reconnue va dans la note « Boîte de réception ». « traduis en anglais », « résume », « réécris plus court » montrent un aperçu avant d'écrire. « Annuler » (dans le message, 10 s, ou Notes › « Annuler la dernière action de la barre ») la défait.
            - Rappels : « rappelle-moi demain à 9h d'appeler Marc », « dans 20 minutes sortir le linge ». Quand l'heure manque (« … demain », « … ce soir », « … lundi »), la barre propose des heures et « Autre heure… » : rien n'est créé avant le choix, Échap garde la demande.
            - Rappels répétés : « rappel chaque lundi à 9h : sport », « rappelle-moi toutes les 2 heures de boire de l'eau », « … jusqu'au 31 décembre ». « réveille-moi tous les jours à 7h » crée une alarme répétée. La notification a un bouton « Arrêter » qui retire la répétition de la note, sur tous les appareils.

            ## Principes

            - **Local-first** : vos notes vivent dans une base SQLite sur votre Mac.
            - **Éphémère** : AlphaNote est un bloc-notes, pas une archive. Épinglez ce qui doit rester.
            - **Les mots sont des commandes** : la première ligne pilote le mode.
            """
        case .shortcuts:
            return """
            # Raccourcis

            - Raccourci global (par défaut `⌥A`) : afficher / masquer AlphaNote
            - `Échap` : fermer la question d'un rappel, sinon la demande ⌘K, sinon cacher la fenêtre (Échap dans la recherche referme le volet)
            - `⌥⌘N` : nouvelle note
            - `⌥⌘←` / `⌥⌘→` : note précédente / suivante
            - `⌥⌘↑` / `⌥⌘↓` : rayon précédent / suivant
            - `⌥⌘L` : afficher / masquer le volet des notes
            - `⇧⌘F` : rechercher dans les notes
            - `⌘K` : demande en langage naturel
            - `⌥⌘I` : Markdown brut / interprété (note de texte)
            - `⌥⌘R` : note vocale (enregistrer, puis terminer)
            - `⌥⌘U` : réunion (enregistrer ou importer, puis terminer)
            - `⌘V` avec une image, ou glisser une image dans la note : l'ajouter (menu Notes › Ajouter une image…)
            - `⌥⌘1` … `⌥⌘6` : mode Texte, Math, Liste, Code, Minuteur, Coffre
            - `⇧⌘L` (réglable) : convertir la note en liste
            - `⌥⌘P` : épingler / désépingler
            - `⌥⌘E` : archiver
            - `⌥⌘⌫` : supprimer
            - `⌘F` : rechercher dans la note (`⌘G` / `⇧⌘G` : suivant / précédent, `⌥⌘F` : remplacer)
            - `⌘,` : réglages · `⇧⌘H` : cette aide
            """
        case .noteModes:
            return """
            # Modes de notes

            Le mode est décidé par la première ligne (`math`, `list`, `code`, `timer`, avec ou sans `: titre`).
            Un seul éditeur sert à tous les modes : changer de mode ne fait jamais perdre le curseur.

            ## Texte

            Aucune première ligne spéciale. Les adresses web deviennent cliquables.

            - Markdown : le switch « Brut | Interprété » de la barre du haut (`⌥⌘I`) met la note en forme : titres, gras, italique, listes, cases, citations, code, tableaux, liens. Interprété, la note se lit et ses cases se cochent ; pour écrire, repasse en brut. Le choix est gardé pour chaque note, sur cet appareil.

            ## `math`

            - Variables : `loyer: 900`, réutilisables dans les lignes suivantes.
            - Résultat inline sur toute ligne terminée par `=` : `loyer * 12 =`.
            - Fonctions : `sqrt`, `abs`, `round`, `floor`, `ceil`, `ln`, `log`, `exp`, `sin`, `cos`, `tan`, `min`, `max`, factorielle `5!`, constante `pi`.
            - Pourcentages : `prix - 15% =`, variables en % (`tva: 21%` puis `total + tva =`).
            - Unités : `10 kg + 500 g =`, `12 km to mi =`, `72°F to °C =`.
            - Devises : `100 USD to EUR =` (taux BCE, mis en cache une heure ; `…` le temps du chargement).
            - Nombres belges : `1 250,50 € + 100 € =`, `1.250,50 € * 2 =`.
            - Les résultats suivent la langue du système : `148,5 Go`, `132 840 images` en français ; `148.5 Go`, `132840 images` en anglais. Une note reçue dans l'autre écriture n'est pas réécrite.
            - TVA à 21 % sauf taux écrit : `100 HT en TTC =`, `121 TTC en HT =`, `TVA sur 250 =`, `100 HT en TTC (6 %) =`. Au cent près : `19,99 HT en TTC =` → `24,19`. Le réglage (Réglages › Général) est le taux que ⌘K écrit dans une nouvelle ligne.
            - Dates : `jours jusqu'au 15 mars =`, `dans 45 jours =`.
            - Durées : `1h32m15s en min =`, `5000 s en durée =` (`1 h 23 min 20 s`), `8 h 30 min * 5 =` (`42 h 30 min` : des jours seulement si la ligne en a). `jours` et `semaines` sont des unités : `3 jours + 4 jours =` → `7 j`.
            - Tailles et débits : `combien de Go pour 90 min à 220 Mb/s =`, `2 To à 400 Mo/s =`, `1 Go en Mo =` (Go décimaux, Gio binaires, `b` = bit, `o`/`B` = octet).
            - Images : `1h32m15s en images à 24 fps =`, `132840 images à 24 fps en timecode =`.
            - Timecode non-drop avec ses fps : `01:00:00:00 + 00:00:10:12 à 25 fps =`, `durée entre 01:00:00:00 et 01:10:00:00 à 25 fps =`. 23,976 et 29,97 comptent comme 24 et 30 images par seconde ; le drop-frame n'est pas pris en charge.
            - `//` commence un commentaire.

            ## `list`

            - Chaque ligne est un élément ; cliquez la case en marge pour cocher. Un rappel, la ligne de thème et une image n'ont pas de case.
            - `# Titre` pour une section, `// texte` pour un commentaire.
            - Entrée après une ligne commençant par `- ` continue la puce.
            - Une ligne cochée porte le déclencheur (par défaut `/x`), réglable dans Apparence.

            ## `code`

            - Police monospace, retrait conservé.

            ## `timer`

            - Minuteur, chrono ou alarme ; préréglages 5 à 60 min, réglage fin à la seconde (pas de 5 s).
            - Alarme : sonne à l'heure choisie (demain si elle est passée). « réveille-moi à 7h30 » la crée et l'arme.
            - Le minuteur continue si vous changez de note ou cachez la fenêtre, et survit au redémarrage.
            - À la fin : sonnerie en boucle jusqu'à « Arrêter la sonnerie », et l'icône du Dock rebondit. Sonnerie au choix dans Réglages › Général › Minuteur (▶︎ pour écouter).
            """
        case .sync:
            return """
            # Synchronisation Nextcloud

            ## Configuration

            1. Ouvrez **Réglages › Synchronisation**.
            2. Activez « Synchroniser via Nextcloud ».
            3. Saisissez l'URL du serveur (en `https://` : `http://` est refusé), l'utilisateur et un mot de passe d'application.
            4. « Tester la connexion ».

            ## Fonctionnement

            - Un fichier JSON par note dans `AlphaNote/notes/`, identifié par UUID.
            - Sync toutes les N minutes, et 30 s après une modification locale.
            - Les notes distantes inchangées (même ETag) ne sont pas re-téléchargées.
            - Conflit : la modification la plus récente gagne.
            - Le rayon d'une note (menu › « Ranger dans un rayon… ») est à part du texte : la ranger ne change ni le texte ni sa date, et le rangement le plus récent gagne, sans conflit avec le texte. Taper `thème : X` dans une note la range quand vous la quittez.
            - Mettez à jour tous vos appareils ensemble : une 0.7.0 ne voit pas les rayons. N'utilisez jamais « Ranger avec JEV » sur une 0.7.0 : elle réécrirait des lignes `thème : …` qui remplaceraient les rayons.
            - Suppressions propagées ; purge après 30 jours.

            ## Sécurité

            - Le mot de passe est dans le trousseau macOS, jamais dans la base. Il y est gardé dès que la synchro est activée, que le champ est validé ou que la page est quittée.
            - Les versions publiées après la 0.6.2 sont signées Developer ID et notarisées ; un build local reste ad hoc, change d'identité à chaque build, et macOS redemande alors l'accès au trousseau.

            # Synchronisation Wi-Fi

            - **Réglages › Synchronisation › Réseau local** : activez, puis « Appairer un téléphone » et recopiez le code sur le téléphone (valable 5 minutes, une seule fois).
            - Les échanges sont chiffrés ; seul le texte des notes passe (pas les pièces jointes).
            - Après la mise à jour depuis la 0.6.2, les anciens appairages, non chiffrés, sont effacés : appairez de nouveau.
            """
        case .settings:
            return """
            # Réglages

            ## Général

            - Raccourci global : activé / combinaison (cliquez, puis appuyez). Une combinaison déjà prise par une autre app est refusée, en rouge sous le champ, et l'ancienne reste active.
            - Toujours au premier plan, Dock, barre des menus.
            - Suppression des notes vides quand la fenêtre se cache.
            - Minuteur : la sonnerie de fin (▶︎ pour l'écouter).
            - Rappels : « Afficher le texte des rappels sur l'écran verrouillé » (désactivé par défaut : la notification dit seulement « Rappel AlphaNote » et l'heure, partout, même Mac déverrouillé).
            - Images : « Reconnaître le texte des images » (activé par défaut). Le texte d'une image collée, déposée ou choisie est lu sur le Mac (Vision) et écrit sous la note, chaque ligne précédée de `>`, après « Texte de l'image : » ; « Retirer le texte » dans le message le retire. Rien n'est envoyé ; ni dans le coffre ni dans une note minuteur (pas d'image). 10 images au plus à la fois, 50 Mo chacune ; un fichier qui n'est pas une image glissé dans la note ne fait rien. Les transcriptions vocales sont nettoyées de même : une ligne dictée qui piloterait la note reçoit « — » devant.

            ## Apparence

            - Thème (système, clair, sombre) et taille du texte.
            - Couleurs : Encre & or, Corail, Sauge, Lavande, Framboise ou Bleu nuit — accent, couleur complémentaire et fonds assortis. L'icône du Dock suit pendant que l'app tourne.
            - Couleurs des rayons : douze pastels au choix, ici ou par clic droit sur un rayon dans le volet. Réglage de cet appareil.
            - Déclencheur « coché » et raccourci « Convertir en liste ».

            ## Synchronisation

            - Nextcloud (WebDAV) et imports Nextcloud Notes / Apple Notes.

            ## IA

            - Ce que fait Entrée dans la barre ⌘K est décidé par les règles d'AlphaNote, jamais par un modèle. Une demande non reconnue va dans la note « Boîte de réception ».
            - Suggestions : le modèle de l'appareil peut proposer un mode (« Appliquer : … » dans le message, jamais appliqué seul). Le serveur JEV ne reçoit une demande non reconnue que si « Envoyer à JEV les demandes non reconnues » est activé (désactivé par défaut). Le schéma envoyé est affiché.
            - Deux exceptions, sur demande : en mode math, l'IA peut rédiger une formule à partir d'une demande en mots (marquée « à vérifier », désactivable) ; et ⌘K « traduis en anglais », « résume cette note », « résumé en 3 points », « réécris plus court / plus formel / plus simple », « corrige les fautes » rédige la note d'où part la demande. Apple Intelligence sur l'appareil d'abord ; si elle échoue, le serveur JEV ne reçoit la note que sur « Envoyer au serveur JEV » dans l'aperçu (ou directement si « Rédiger d'abord avec » le choisit). Le résultat s'affiche dans un aperçu qui nomme le moteur : rien n'est écrit sans « Remplacer la note » ou « Insérer en dessous », et « Annuler » le défait. Les consignes envoyées sont affichées ; une note sécurisée n'est jamais lue.
            - Un lien de recette devient la liste de ses ingrédients, lue dans la page (sans IA).
            - « Journal des demandes ⌘K (local) » (désactivé par défaut) : chaque demande ⌘K, ce que la règle en a fait et votre choix ensuite (Appliquer, Annuler) sont notés dans un fichier privé de l'app, jamais dans les notes, jamais synchronisé ni envoyé, jamais une demande faite depuis le coffre. « Exporter… » crée un fichier JSON, « Effacer le journal » le vide. 5 000 demandes au plus ; il se coupe tout seul 21 jours après son activation (horloge de l'appareil) et le dit.

            ## Coffre

            - Fermeture automatique (1 minute à 1 heure sans usage), « Verrouiller maintenant ».
            - « Oublier le mot de passe sur cet appareil » : les notes sécurisées restent chiffrées ; il faudra ressaisir le mot de passe maître.

            ## Mises à jour

            - Canal appcast, vérification au lancement et à la demande.
            - Installation seulement depuis les versions publiées sur github.com/cobaltfilms/AlphaNote, et seulement si l'app téléchargée est signée Developer ID par Cobalt Films (même équipe, même identifiant) et notarisée par Apple.
            - Un build local signé ad hoc ne peut rien vérifier : il ouvre la page de la version, à installer à la main. Les versions jusqu'à la 0.6.2 installaient la mise à jour sans contrôler sa signature.

            ## Avancé

            - Dossier de la base (déplacement sûr avec relance), exports JSON et Markdown.
            """
        case .troubleshooting:
            return """
            # Dépannage

            ## Le raccourci global ne répond pas

            - Vérifiez qu'il est activé dans Réglages › Général. Une ligne rouge sous le champ dit si le système refuse la combinaison (déjà prise par une autre app) : choisissez-en une autre.
            - Le raccourci est physique : sur un clavier AZERTY, l'étiquette affichée suit la disposition.

            ## La sync échoue

            - Vérifiez URL, utilisateur, mot de passe d'application, puis « Tester la connexion ».
            - Le WebDAV doit répondre sur `remote.php/dav/files/<utilisateur>/`.

            ## Une conversion de devise affiche `…`

            - Les taux se chargent en arrière-plan (sans réseau, ils restent indisponibles). Le résultat apparaît dès réception.

            ## Où sont mes données

            - Réglages › Avancé affiche le dossier de la base et permet de l'ouvrir dans le Finder.
            - Si le dossier choisi n'est pas accessible au lancement (disque pas monté), AlphaNote le dit : « Réessayer » une fois le disque monté, ou utiliser le dossier par défaut pour cette session. Le réglage est gardé ; « Toujours utiliser le dossier par défaut » oublie un dossier qui ne reviendra pas.
            - Si la base ne s'ouvre pas du tout, AlphaNote le dit aussi, sans toucher au fichier ; en continuant, rien de la session n'est conservé et la synchronisation reste arrêtée.

            ## Une note a disparu

            - Volet des notes › Archives. Les notes vides sont supprimées à la fermeture (réglable).
            """
        case .fullGuide:
            return HelpDocumentationLoader.fullGuideMarkdown
        }
    }
}

private enum HelpDocumentationLoader {
    static var guideURL: URL? {
        let candidates: [(String, String, String?)] = [
            ("ALPHANOTE_HELP_FR", "md", "Docs"),
            ("ALPHANOTE_HELP_FR", "md", nil),
            ("ALPHANOTE_HELP_FR", "md", "Resources/Docs")
        ]

        for candidate in candidates {
            let url = Bundle.module.url(
                forResource: candidate.0,
                withExtension: candidate.1,
                subdirectory: candidate.2
            )
            if let url {
                return url
            }
        }

        let projectRelativePath = "Sources/AlphaNote/Resources/Docs/ALPHANOTE_HELP_FR.md"
        let cwdURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let cwdGuideURL = cwdURL.appendingPathComponent(projectRelativePath)
        if FileManager.default.fileExists(atPath: cwdGuideURL.path) {
            return cwdGuideURL
        }

        return nil
    }

    static var fullGuideMarkdown: String {
        if let url = guideURL,
           let text = try? String(contentsOf: url, encoding: .utf8),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }

        return """
        # Guide complet

        ## État
        Le fichier embarqué du guide complet n'a pas été trouvé dans le bundle de l'application.

        ## Où trouver la version source
        - `Sources/AlphaNote/Resources/Docs/ALPHANOTE_HELP_FR.md`

        ## Actions recommandées
        - Nettoyer et reconstruire l'application.
        - Vérifier que le fichier est bien inclus dans la cible SPM.
        - Ouvrir le centre d’aide depuis le menu Help pour retester le chargement.
        """
    }
}
