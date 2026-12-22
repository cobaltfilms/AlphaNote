import Foundation

/// Étagère d'une note, hors de son texte (décision 9, docs/ETAGERES-HORS-CONTENU.md).
///
/// Le thème d'une note n'est plus une ligne « thème : … » de son texte : c'est
/// un champ à part, `shelf`, daté par `shelfUpdatedAt`. Ranger une note ne
/// change ni son texte, ni `updatedAt`, ni `lastModifiedByDeviceId` : jamais de
/// conflit de texte, et la note ne repart que pour son étagère.
///
/// Même format et mêmes règles qu'Android (`domain/NoteShelves.kt`), vérifiés
/// par docs/vectors/shelves-v1.json.
struct ShelfState: Equatable, Sendable {
    /// Nom normalisé (`NoteThemes.normalized`), nil : pas d'étagère.
    var name: String?
    /// Date du dernier rangement (à la milliseconde), nil : jamais rangée.
    var updatedAt: Date?

    init(name: String?, updatedAt: Date?) {
        self.name = NoteShelves.normalizedName(name)
        self.updatedAt = updatedAt.map(CloudNoteDTO.wholeMilliseconds)
    }

    static let never = ShelfState(name: nil, updatedAt: nil)
}

extension Note {
    /// Texte de la recherche sémantique : titre, texte, puis le nom de
    /// l'étagère (une note rangée sur « Cuisine » se trouve en cherchant
    /// « cuisine »). Sans étagère, le texte d'avant le Lot E, au caractère près.
    var searchableText: String {
        effectiveTitle + "\n" + content + (shelf.map { "\n" + $0 } ?? "")
    }
}

enum NoteShelves {
    /// Nom d'étagère présentable, nil quand il est vide.
    static func normalizedName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let name = NoteThemes.normalized(raw)
        return name.isEmpty ? nil : name
    }

    // MARK: - Fusion

    /// Étagère gardée entre deux copies. Nil : la copie n'en dit rien (écrite
    /// par une 0.7.0, sans les clés) et n'a pas d'avis. Le rangement le plus
    /// récent gagne ; à égalité, un nom l'emporte sur « pas d'étagère », puis
    /// la plus petite `NoteThemes.key`, puis le plus petit nom (points de code) :
    /// le même résultat sur chaque appareil, quel que soit l'ordre.
    static func merge(_ lhs: ShelfState?, _ rhs: ShelfState?) -> ShelfState? {
        guard let lhs else { return rhs }
        guard let rhs else { return lhs }
        return wins(lhs, over: rhs) ? lhs : rhs
    }

    /// `lhs` l'emporte sur `rhs` (ou lui est identique).
    static func wins(_ lhs: ShelfState, over rhs: ShelfState) -> Bool {
        switch (lhs.updatedAt, rhs.updatedAt) {
        case let (l?, r?) where l != r: return l > r
        case (_?, nil): return true
        case (nil, _?): return false
        default: break
        }
        switch (lhs.name, rhs.name) {
        case (nil, nil): return true
        case (_?, nil): return true
        case (nil, _?): return false
        case let (l?, r?):
            let lk = NoteThemes.key(l), rk = NoteThemes.key(r)
            if lk != rk { return codePointsPrecede(lk, rk) }
            return l == r || codePointsPrecede(l, r)
        }
    }

    /// Ordre des points de code Unicode : le même en Swift et en Kotlin.
    static func codePointsPrecede(_ lhs: String, _ rhs: String) -> Bool {
        lhs.unicodeScalars.map(\.value).lexicographicallyPrecedes(rhs.unicodeScalars.map(\.value))
    }

    // MARK: - Absorption d'une ligne « thème : … »

    struct Absorbed: Equatable {
        /// Le texte sans la ligne (ni celles qui répètent ce thème).
        let content: String
        /// Le nom lu, tel qu'il est écrit.
        let shelf: String
    }

    /// Une ligne « thème : X » ne devient une étagère que dans une note de
    /// texte ordinaire : pas dans une note code, math, liste, minuteur ou du
    /// coffre (en-tête de mode en première ligne, ou texte scellé), dont le
    /// texte reste toujours tel quel (« theme: dark » d'un réglage, une ligne
    /// « thème : » d'une liste).
    static func takesThemeLines(_ content: String) -> Bool {
        Note.detectedKeyword(in: content).isEmpty && !VaultEnvelope.isSealed(content)
    }

    /// Nom d'une ligne de thème quand il devient une étagère tel quel : nil
    /// si la ligne n'en est pas une, ou si son nom changerait en devenant une
    /// étagère (espaces à resserrer, plus de 40 caractères, espace autre que
    /// l'espace ordinaire). Une telle ligne est du texte (« Thème : la
    /// liberté chez Camus, dissertation à rendre lundi… ») et le reste,
    /// intacte. Même règle qu'Android.
    static func exactName(inLine raw: String) -> String? {
        guard let written = NoteThemes.writtenName(inLine: raw), !written.isEmpty,
              !written.unicodeScalars.contains(where: { $0 != " " && $0.properties.generalCategory == .spaceSeparator }),
              NoteThemes.normalized(written) == written else { return nil }
        return written
    }

    /// Une ligne « thème : X » ajoutée au texte (tapée, écrite par une 0.7.0)
    /// devient l'étagère. C'est la dernière ligne de thème du texte, et elle
    /// n'est prise que si elle est nouvelle par rapport à `previous` (le texte
    /// d'avant : à l'ouverture de la note, la ligne d'ici avant la synchro ;
    /// nil : aucun) : plus de lignes de ce nom qu'avant. Elle ne l'est jamais
    /// dans une note à mode (`takesThemeLines`) ni quand son nom changerait
    /// (`exactName`) : la note garde alors son texte tel quel. Nil : rien à
    /// absorber.
    static func absorb(_ content: String, previous: String?) -> Absorbed? {
        guard takesThemeLines(content) else { return nil }
        let lines = content.components(separatedBy: "\n")
        guard let last = lines.last(where: { NoteThemes.explicit(in: $0) != nil }),
              let name = exactName(inLine: last) else { return nil }
        let target = NoteThemes.key(name)
        guard lineCount(lines, key: target) > lineCount((previous ?? "").components(separatedBy: "\n"), key: target) else { return nil }
        let kept = lines.filter { exactName(inLine: $0).map(NoteThemes.key) != target }
        return Absorbed(content: kept.joined(separator: "\n"), shelf: name)
    }

    /// Import (fichiers, Nextcloud Notes, export Markdown) : seule une
    /// **dernière** ligne « thème : X » (avant les pièces jointes et les
    /// lignes vides de la fin) devient l'étagère, comme l'écrit l'export
    /// Markdown, aux mêmes conditions qu'`absorb` (note de texte, nom exact).
    /// Ailleurs dans le texte, une telle ligne reste du texte (« Thème :
    /// pirates » d'une liste de fête). Nil : pas de ligne finale.
    static func finalLine(_ content: String) -> Absorbed? {
        guard takesThemeLines(content) else { return nil }
        var lines = content.components(separatedBy: "\n")
        var index = lines.count - 1
        while index >= 0, NoteAttachments.isImageLine(lines[index]) || lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
            index -= 1
        }
        guard index >= 0, let name = exactName(inLine: lines[index]) else { return nil }
        lines.remove(at: index)
        return Absorbed(content: lines.joined(separator: "\n"), shelf: name)
    }

    private static func lineCount(_ lines: [String], key: String) -> Int {
        lines.filter { exactName(inLine: $0).map(NoteThemes.key) == key }.count
    }

    // MARK: - Dates de rangement

    /// Date d'un rangement fait ici : maintenant, et toujours après le
    /// précédent (+ 1 ms au moins), même quand celui-ci vient d'une horloge en
    /// avance : un nouveau choix l'emporte toujours sur l'ancien.
    static func stamp(now: Date, after previous: Date?) -> Date {
        let current = CloudNoteDTO.milliseconds(now)
        guard let previous else { return CloudNoteDTO.wholeMilliseconds(now) }
        return Date(timeIntervalSince1970: Double(max(current, CloudNoteDTO.milliseconds(previous) + 1)) / 1000)
    }

    // MARK: - Migration (une fois par appareil, puis à chaque lancement)

    /// Ce que la migration change dans une note.
    struct Migration: Equatable {
        let content: String
        let keyword: String
        let shelf: String
        let shelfUpdatedAt: Date
        let updatedAt: Date
    }

    /// Passage au nouveau format : la ligne de thème d'une note active ou
    /// archivée, hors coffre, jamais rangée encore, devient son étagère, datée
    /// de la version qui la portait. Le texte perd la ligne et gagne 1 ms
    /// (`lastModifiedByDeviceId` ne change pas) : le même résultat sur chaque
    /// appareil, envoyé une fois par le premier. Nil : la note ne change pas.
    static func migration(content: String, updatedAt: Date, isDeleted: Bool, shelfUpdatedAt: Date?) -> Migration? {
        guard !isDeleted, shelfUpdatedAt == nil, let absorbed = absorb(content, previous: nil) else { return nil }
        let stamp = CloudNoteDTO.wholeMilliseconds(updatedAt)
        return Migration(content: absorbed.content, keyword: Note.detectedKeyword(in: absorbed.content),
                         shelf: absorbed.shelf, shelfUpdatedAt: stamp, updatedAt: stamp.addingTimeInterval(0.001))
    }

    static func migrated(_ note: Note) -> Note? {
        guard !note.isVault, let change = migration(content: note.content, updatedAt: note.updatedAt,
                                                    isDeleted: note.isDeleted, shelfUpdatedAt: note.shelfUpdatedAt) else { return nil }
        var migrated = note
        migrated.content = change.content
        migrated.keyword = change.keyword
        migrated.shelf = change.shelf
        migrated.shelfUpdatedAt = change.shelfUpdatedAt
        migrated.updatedAt = change.updatedAt
        return migrated
    }

    // MARK: - Export Markdown

    /// Texte d'une note dans un export Markdown : son étagère en dernière ligne
    /// (`thème : X`, avant les pièces jointes). Le fichier ressemble à ceux
    /// d'avant et se réimporte tel quel : l'import en refait l'étagère.
    /// Une note à mode (code, liste…) n'a pas cette ligne : l'import ne la
    /// reprendrait pas, elle resterait dans son texte.
    static func markdownText(of note: Note) -> String {
        guard !note.isVault, takesThemeLines(note.content) else { return note.content }
        return NoteThemes.appendingThemeLine(note.shelf, to: note.content)
    }

    // MARK: - Synchro

    /// Version gardée quand `incoming` arrive et que `local` est la ligne d'ici
    /// (nil : la note est nouvelle). Le texte suit la règle de toujours
    /// (`SyncEngine.isStrictlyNewer`) ; l'étagère se fusionne à part (`merge`).
    /// Une copie écrite par une 0.7.0 (sans les clés) qui gagne et porte une
    /// nouvelle ligne de thème : la ligne est absorbée (texte + 1 ms, même
    /// appareil), et ne remplace l'étagère que si sa version est plus récente.
    /// Une note du coffre n'a jamais de nom d'étagère.
    static func mergedVersion(local: CloudNoteDTO?, incoming: CloudNoteDTO) -> CloudNoteDTO {
        var received = incoming
        if received.isVaultNote, let shelf = received.shelf {
            received.shelf = ShelfState(name: nil, updatedAt: shelf.updatedAt)
        }
        let textFromIncoming = local.map { SyncEngine.isStrictlyNewer(received, than: $0) } ?? true
        var text = textFromIncoming ? received : local!
        var incomingShelf = received.shelf
        if textFromIncoming, received.shelf == nil, !received.isDeleted, !received.isVaultNote,
           let absorbed = absorb(received.content, previous: local?.content) {
            text = text.withText(content: absorbed.content,
                                 updatedAt: received.updatedAt.addingTimeInterval(0.001))
            incomingShelf = ShelfState(name: absorbed.shelf, updatedAt: received.updatedAt)
        }
        var shelf = merge(local?.shelf ?? (local == nil ? nil : .never), incomingShelf) ?? .never
        if text.isVaultNote { shelf.name = nil }
        text.shelf = shelf
        return text
    }
}
