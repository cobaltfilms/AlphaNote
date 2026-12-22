import Foundation

/// Texte reconnu dans une image (décision 10 du 21 décembre 2026, lot F).
///
/// Quand une image entre dans une note, son texte est reconnu sur l'appareil
/// (Vision sur Mac et iPhone, ML Kit embarqué sur Android) et écrit dans la
/// note comme une transcription vocale : un paragraphe à part en fin de texte,
/// juste au-dessus des pièces jointes (que l'app garde en fin de note).
///
///     Texte de l'image :
///     > Facture 42
///     > Total 120 €
///
/// Le « > » devant chaque ligne fait qu'un texte venu de l'extérieur ne crée
/// jamais par accident une ligne qui pilote la note : en-tête de mode, rappel,
/// thème, réglage de minuteur, pièce jointe. La recherche le trouve comme le
/// reste du texte. Mêmes règles qu'Android (domain/ImageText.kt), cas partagés
/// dans docs/vectors/image-text.json.
enum ImageText {
    static let header = "Texte de l'image :"
    static let quote = "> "
    static let maxLines = 200
    static let maxLineScalars = 1_000

    /// Réglage « Reconnaître le texte des images » (oui par défaut).
    static let settingKey = "recognizeImageText"
    static let settingHelp = "Sur l'appareil : le texte d'une image ajoutée s'écrit sous la note. Rien n'est envoyé. Jamais dans le coffre."

    static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: settingKey) as? Bool ?? true
    }

    /// Le bloc à écrire pour le texte brut du moteur ; nil s'il n'y a rien à
    /// écrire (texte vide, ou sans aucune lettre ni chiffre).
    static func block(from recognized: String) -> String? {
        var lines = ExternalText.cleanedLines(recognized, maxLineScalars: maxLineScalars)
        guard lines.contains(where: { $0.unicodeScalars.contains(where: ExternalText.isLetterOrDigit) }) else { return nil }
        var truncated = false
        if lines.count > maxLines {
            lines = Array(lines.prefix(maxLines))
            truncated = true
        }
        var out = [header] + lines.map { quote + $0 }
        if truncated { out.append(quote + "…") }
        return out.joined(separator: "\n")
    }

    /// La note avec le bloc, si l'image `name` en est toujours une pièce
    /// jointe ; nil sinon (retirée pendant la reconnaissance : le texte est jeté).
    static func inserting(_ block: String, forImage name: String, into content: String) -> String? {
        let refs = NoteAttachments.attachmentNames(in: content)
        guard refs.contains(name) else { return nil }
        let theme = NoteThemes.explicit(in: content)
        var body = NoteAttachments.visibleText(NoteThemes.removingTheme(from: content))
        while body.hasSuffix("\n") || body.hasSuffix(" ") { body.removeLast() }
        body += body.isEmpty ? block : "\n\n" + block
        body = NoteThemes.appendingThemeLine(theme, to: body)
        return body + "\n" + refs.map(NoteAttachments.markdown).joined(separator: "\n")
    }

    /// « Annuler » : la dernière occurrence du bloc (lignes entières,
    /// comparées scalaire par scalaire, comme en Kotlin) part, avec la ligne
    /// vide qui la précède — vide exactement : une ligne d'espaces reste.
    /// nil : le bloc n'est plus là.
    static func removing(_ block: String, from content: String) -> String? {
        let target = block.components(separatedBy: "\n").map { Array($0.unicodeScalars) }
        var lines = content.components(separatedBy: "\n")
        let scalars = lines.map { Array($0.unicodeScalars) }
        guard !target.isEmpty, lines.count >= target.count else { return nil }
        guard let start = stride(from: lines.count - target.count, through: 0, by: -1)
            .first(where: { Array(scalars[$0..<$0 + target.count]) == target }) else { return nil }
        var from = start
        if from > 0, lines[from - 1].isEmpty { from -= 1 }
        lines.removeSubrange(from..<start + target.count)
        return lines.joined(separator: "\n")
    }
}

/// Moteur de reconnaissance du texte d'une image, sur l'appareil. Les tests
/// en donnent un faux : ils n'ont besoin ni de Vision ni d'un modèle.
protocol ImageTextRecognizing: Sendable {
    /// Le texte brut de l'image (lignes séparées par « \n ») ; nil ou vide : aucun texte.
    func recognize(_ imageData: Data) async -> String?
}
