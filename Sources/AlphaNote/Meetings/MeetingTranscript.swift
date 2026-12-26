import Foundation

/// La transcription d'une réunion (0.11.0, docs/REUNIONS.md) : des passages
/// horodatés, avec qui parle quand deux pistes ont été enregistrées. Elle vit
/// dans un fichier joint à la note (`<uuid>.transcript.json`), pas dans son
/// texte : une heure de réunion fait 55 000 caractères. Même format qu'Android
/// (meetings/MeetingTranscript.kt) ; cas partagés : docs/vectors/meetings-v1.json.
struct MeetingTranscript: Codable, Equatable, Sendable {
    enum Speaker: String, Codable, Sendable {
        /// Le micro de cet appareil.
        case me
        /// Le son du Mac : les participants à distance.
        case others

        var label: String { self == .me ? "Moi" : "Les autres" }
    }

    struct Segment: Codable, Equatable, Sendable {
        /// Secondes depuis le début de l'enregistrement.
        var start: Double
        var end: Double
        /// Nil : une seule piste, on ne sait pas qui parle.
        var who: Speaker?
        var text: String
        /// Une voix parmi plusieurs de la même piste, numérotée à partir de 1.
        /// Nil : une seule voix, ou voix non distinguées.
        var voice: Int?
    }

    static let currentVersion = 1

    var version = MeetingTranscript.currentVersion
    /// Le fichier audio de la même note (son nom de pièce jointe).
    var audio: String
    var startedAt: Date
    var duration: Double
    /// Langue transcrite (« fr-BE »).
    var locale: String
    var segments: [Segment]
    /// Les noms donnés aux voix par l'utilisateur (« 2 » : « Karim »).
    var voices: [String: String]?

    // MARK: - Qui parle

    /// « Karim », « Voix 2 », « Moi », « Les autres » ; nil : on ne sait pas.
    func label(_ segment: Segment) -> String? {
        guard let voice = segment.voice else { return segment.who?.label }
        return voices?[String(voice)] ?? "Voix \(voice)"
    }

    /// Un nom sur une ligne, 40 signes au plus, sans « : » qui couperait « Nom : texte ».
    static func cleanName(_ name: String) -> String {
        let line = ExternalText.cleanedLines(name).joined(separator: " ").split { $0 == ":" || $0 == " " }.joined(separator: " ")
        return String(String.UnicodeScalarView(line.unicodeScalars.prefix(40))).trimmingCharacters(in: .whitespaces)
    }

    /// Le même texte, une voix renommée ; un nom vide revient à « Voix 2 ».
    func naming(voice: Int, _ name: String) -> MeetingTranscript {
        let clean = Self.cleanName(name)
        var copy = self
        var names = voices ?? [:]
        names[String(voice)] = clean.isEmpty ? nil : clean
        copy.voices = names.isEmpty ? nil : names
        return copy
    }

    // MARK: - Fichier

    static func decode(_ data: Data) -> MeetingTranscript? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let read = try? decoder.decode(MeetingTranscript.self, from: data), read.version == currentVersion else { return nil }
        return read
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    static func load(noteUUID: String, name: String, root: URL = NoteAttachments.rootDirectory) -> MeetingTranscript? {
        NoteAttachments.fileURL(noteUUID: noteUUID, name: name, root: root)
            .flatMap { try? Data(contentsOf: $0) }.flatMap(decode)
    }

    // MARK: - Texte

    /// « 1:02:03 » au-delà d'une heure, « 2:03 » sinon.
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? "\(h):" + String(format: "%02d:%02d", m, s) : "\(m):" + String(format: "%02d", s)
    }

    /// Les passages, nettoyés, mis dans l'ordre et regroupés : deux passages
    /// qui se suivent, de la même personne, forment un paragraphe d'une minute
    /// au plus.
    var paragraphs: [Segment] {
        var result: [Segment] = []
        for segment in Self.sorted(segments) {
            let text = ExternalText.cleanedLines(segment.text).joined(separator: " ")
            guard !text.isEmpty else { continue }
            if let last = result.last, last.who == segment.who, last.voice == segment.voice, segment.start - last.end < 3, segment.end - last.start <= 60 {
                result[result.count - 1].text += " " + text
                result[result.count - 1].end = max(last.end, segment.end)
            } else {
                result.append(Segment(start: segment.start, end: segment.end, who: segment.who, text: text, voice: segment.voice))
            }
        }
        return result
    }

    func line(_ paragraph: Segment) -> String {
        "[\(Self.clock(paragraph.start))] " + (label(paragraph).map { "\($0) : " } ?? "") + paragraph.text
    }

    /// Le texte montré, copié et donné au moteur du compte rendu.
    var plainText: String { paragraphs.map(line).joined(separator: "\n") }

    /// Tri stable par début.
    private static func sorted(_ segments: [Segment]) -> [Segment] {
        segments.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
    }

    // MARK: - Écho

    /// Sans casque, le micro réentend les participants par les haut-parleurs :
    /// un passage du micro dont presque tous les mots sont dits au même moment
    /// par le son du Mac est un écho, retiré. Un passage trop court pour en
    /// juger (« oui », « d'accord ») est gardé.
    static func withoutEcho(_ segments: [Segment]) -> [Segment] {
        let others = segments.filter { $0.who == .others }.map { ($0, words($0.text)) }
        guard !others.isEmpty else { return segments }
        return segments.filter { segment in
            guard segment.who == .me else { return true }
            let spoken = words(segment.text)
            guard spoken.count >= 4 else { return true }
            var heard: [String: Int] = [:]
            for (other, otherWords) in others where other.start < segment.end + 2 && other.end > segment.start - 2 {
                for word in otherWords { heard[word, default: 0] += 1 }
            }
            var found = 0
            for word in spoken where (heard[word] ?? 0) > 0 {
                heard[word]! -= 1
                found += 1
            }
            return Double(found) / Double(spoken.count) < 0.8
        }
    }

    static func words(_ text: String) -> [String] {
        AIStore.folded(text).unicodeScalars
            .split { !ExternalText.isLetterOrDigit($0) }
            .map { String(String.UnicodeScalarView($0)) }
    }
}
