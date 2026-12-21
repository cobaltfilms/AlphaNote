import Foundation

/// Résultats math écrits dans le texte : calcule les remplacements ciblés (la
/// queue après le premier « = » de chaque ligne qui change), jamais le texte
/// entier. Logique pure, partagée par l'éditeur macOS (NSTextView) et iOS
/// (UITextView) ; même rôle et mêmes règles que MathInlineApplier sur Android
/// (cas communs : docs/vectors/math-notes.json).
enum MathInlineApplier {
    struct Edit: Equatable {
        let range: NSRange
        let replacement: String
    }

    /// Remplacements à appliquer, dans l'ordre inverse du texte (les plages
    /// restent valides en les appliquant une à une). Avec `caret`, une ligne dont
    /// le résultat contient le curseur est laissée telle quelle : l'utilisateur
    /// y écrit, on attend qu'il en sorte.
    ///
    /// `received` : le texte vient d'ailleurs (autre appareil, ouverture de la
    /// note) ; il est montré tel qu'il est arrivé, sans aucun remplacement, même
    /// avec un résultat faux ou calculé avec d'autres taux. Les résultats ne
    /// sont écrits qu'après une modification faite ici (frappe, collage, ⌘K,
    /// passage en math) ou l'arrivée des taux : sans cela, deux appareils qui
    /// calculent un peu autrement (taux, version de l'app) se réécriraient l'un
    /// l'autre sans fin.
    static func edits(for content: String, caret: Int?, evaluator: MathDocumentEvaluator, received: Bool = false) -> [Edit] {
        guard !received else { return [] }
        let outcomes = evaluator.evaluate(content: content).filter(\.changed)
        guard !outcomes.isEmpty else { return [] }

        // Les débuts de ligne suivent la coupure de l'évaluateur (« \r\n » = deux
        // coupures) : un décalage d'un seul rang écrit le résultat sur une autre ligne.
        var lineStarts: [Int] = []
        var offset = 0
        for line in MathDocumentEvaluator.lines(of: content) {
            lineStarts.append(offset)
            offset += (line as NSString).length + 1
        }
        let length = (content as NSString).length

        var edits: [Edit] = []
        for outcome in outcomes.reversed() {
            guard outcome.index < lineStarts.count else { continue }
            let lineStart = lineStarts[outcome.index]
            let original = outcome.original as NSString
            let lineRange = NSRange(location: lineStart, length: original.length)
            guard NSMaxRange(lineRange) <= length else { continue }

            let equalIndex = original.range(of: "=").location
            guard equalIndex != NSNotFound else { continue }
            let tailRange = NSRange(location: lineStart + equalIndex + 1, length: original.length - equalIndex - 1)

            let transformed = outcome.transformed as NSString
            let transformedEqual = transformed.range(of: "=").location
            guard transformedEqual != NSNotFound else { continue }
            let newTail = transformed.substring(from: transformedEqual + 1)

            // Juste après « = », on remplace ; à l'intérieur d'un résultat, non.
            if let caret, tailRange.length > 0,
               caret > tailRange.location, caret <= NSMaxRange(tailRange) {
                continue
            }
            edits.append(Edit(range: tailRange, replacement: newTail))
        }
        return edits
    }

    /// Position du curseur après les remplacements (donnés dans l'ordre inverse).
    /// `typed` : le changement qui a déclenché le calcul est une saisie (pas une
    /// suppression, pas un annuler). Un résultat inséré pile au curseur — la
    /// frappe de « = » en fin de ligne — le pousse après lui, sans quoi Entrée
    /// couperait la ligne devant le résultat. À la suppression le curseur reste
    /// avant : sinon « = » ne pourrait plus s'effacer en fin de ligne.
    static func adjustedCaret(_ caret: Int, after edits: [Edit], typed: Bool = false) -> Int {
        var location = caret
        for edit in edits {
            let delta = (edit.replacement as NSString).length - edit.range.length
            if edit.range.location < caret {
                location += delta
            } else if typed, edit.range.length == 0, edit.range.location == caret {
                location += delta
            }
        }
        return max(0, location)
    }

    /// Applique les remplacements à une chaîne (tests, et éditeurs sans undo fin).
    static func apply(_ edits: [Edit], to content: String) -> String {
        let result = NSMutableString(string: content)
        for edit in edits { // déjà dans l'ordre inverse
            result.replaceCharacters(in: edit.range, with: edit.replacement)
        }
        return result as String
    }

    /// Le texte avec tous ses résultats, pour une écriture faite ici hors de
    /// l'éditeur (demande ⌘K, passage en mode math) : l'éditeur montre ensuite
    /// cette version sans la recalculer.
    static func withResults(_ content: String, evaluator: MathDocumentEvaluator) -> String {
        apply(edits(for: content, caret: nil, evaluator: evaluator), to: content)
    }
}
