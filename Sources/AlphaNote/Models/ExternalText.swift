import Foundation

/// Texte venu de l'extérieur — texte reconnu dans une image, transcription
/// d'une note vocale — nettoyé avant d'être écrit dans une note (garde-fou de
/// docs/IA-REFONTE.md §8, lot F du 22 décembre 2026). Mêmes règles qu'Android
/// (domain/ExternalText.kt) ; cas partagés : docs/vectors/image-text.json et
/// docs/vectors/voice-transcripts.json.
///
/// Nettoyage d'une ligne : fins de ligne de toutes sortes (LF, CR, CR LF, VT,
/// FF, NEL, U+2028, U+2029) coupées ; tabulation → espace ; caractères de
/// contrôle (Cc) et de format (Cf) retirés ; espaces (tabulation et Zs)
/// resserrés ; « ![ » remplacé par « [ » (comparaison littérale, scalaire par
/// scalaire : un accent combinant qui suit ne le protège pas) jusqu'à ce qu'il
/// n'en reste plus ; ligne rognée ; lignes vides retirées.
enum ExternalText {
    /// Devant une ligne de transcription qui piloterait la note : visible et
    /// court, comme le « — » que la rédaction met devant un en-tête de mode.
    static let inertPrefix = "— "

    /// Les lignes nettoyées, sans lignes vides.
    static func cleanedLines(_ text: String, maxLineScalars: Int? = nil) -> [String] {
        splitLines(text).map { cleaned($0, maxLineScalars: maxLineScalars) }.filter { !$0.isEmpty }
    }

    /// Une transcription vocale telle qu'elle s'écrit dans la note : nettoyée,
    /// et chaque ligne qui se lirait comme un en-tête de mode, un rappel, un
    /// thème, un réglage de minuteur ou sa répétition reçoit « — » devant (une
    /// pièce jointe ne peut plus en être une). Vide : rien à écrire.
    static func transcript(_ raw: String) -> String {
        cleanedLines(raw).map { isSteering($0) ? inertPrefix + $0 : $0 }.joined(separator: "\n")
    }

    /// Une ligne qui, écrite telle quelle, pilote la note.
    static func isSteering(_ line: String) -> Bool {
        Note(content: line).keyword != ""
            || Reminders.isReminderLine(line)
            || NoteThemes.isThemeLine(line)
            || NoteStore.timerSettingWord(of: line) != nil
            || line.range(of: NoteStore.alarmRepeatPattern, options: [.regularExpression, .caseInsensitive]) != nil
            || NoteAttachments.isImageLine(line)
            || !NoteAttachments.names(in: line).isEmpty
    }

    /// Lettre (L*) ou chiffre décimal (Nd), comme Character.isLetterOrDigit en Kotlin.
    static func isLetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber:
            return true
        default:
            return false
        }
    }

    private static func splitLines(_ text: String) -> [String] {
        var lines: [String] = []
        var current = String.UnicodeScalarView()
        var previousCR = false
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0A:
                if !previousCR { lines.append(String(current)); current = .init() }
                previousCR = false
            case 0x0D, 0x0B, 0x0C, 0x85, 0x2028, 0x2029:
                lines.append(String(current)); current = .init()
                previousCR = scalar.value == 0x0D
            default:
                previousCR = false
                current.append(scalar)
            }
        }
        lines.append(String(current))
        return lines
    }

    private static func cleaned(_ raw: String, maxLineScalars: Int?) -> String {
        var out: [Unicode.Scalar] = []
        var pendingSpace = false
        for scalar in raw.unicodeScalars {
            if scalar.value == 0x09 || scalar.properties.generalCategory == .spaceSeparator {
                pendingSpace = true
                continue
            }
            switch scalar.properties.generalCategory {
            case .control, .format: continue
            default: break
            }
            if pendingSpace, !out.isEmpty { out.append(" ") }
            pendingSpace = false
            out.append(scalar)
        }
        // « ![ » → « [ », sur les scalaires : jamais une comparaison de graphèmes.
        var index = 0
        while index + 1 < out.count {
            if out[index] == "!", out[index + 1] == "[" {
                out.remove(at: index)
                index = max(0, index - 1)
            } else {
                index += 1
            }
        }
        if let limit = maxLineScalars, out.count > limit {
            out = Array(out.prefix(limit)) + ["…"]
        }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: out)
        return String(view)
    }
}
