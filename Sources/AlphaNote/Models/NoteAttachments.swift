import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pièces jointes des notes (images et notes vocales), même format qu'Android
/// (domain/NoteAttachments.kt).
///
/// Les octets vivent dans `Application Support/AlphaNote/attachments/<uuid de la
/// note>/<nom>` ; le texte de la note ne garde qu'une ligne
/// `![image](att:<nom>.jpg)`, `![audio](att:<nom>.m4a)` ou, pour une réunion,
/// `![transcription](att:<nom>.transcript.json)`. La synchro Nextcloud
/// fait circuler les fichiers à côté des notes (`Sync/AttachmentSync.swift`) :
/// envoyés s'ils manquent sur le serveur, téléchargés s'ils manquent ici,
/// jamais modifiés. La synchro Wi-Fi directe ne transporte que le texte.
///
/// L'UUID de la note et le nom du fichier viennent parfois d'un autre appareil
/// (synchro) : aucun chemin n'est construit sans `directory` / `fileURL`, qui
/// refusent (nil) tout ce qui sortirait du dossier `attachments`.
///
/// Une pièce jointe de la note, c'est une ligne faite d'une seule référence
/// (`isImageLine`) : l'éditeur la cache, la galerie la montre, `withImages` la
/// remet en fin de note, `removingReference` la retire. Une référence écrite au
/// milieu d'une ligne de texte n'est que du texte ; seul `names(in:)` la compte
/// encore, pour les fichiers (synchro, copie, suppression). Même règle qu'Android.
enum NoteAttachments {
    /// Un nom ne commence jamais par un point : « . », « .. » et les fichiers
    /// cachés ne sont pas des pièces jointes (voir `NoteIdentifier`).
    private static let reference = try! NSRegularExpression(pattern: #"!\[[^\]]*\]\(att:([A-Za-z0-9_-][A-Za-z0-9._-]*)\)"#)
    static let maxSide = 1600
    /// Bords d'une ligne de référence : espaces, tabulations, et le « \r » d'une fin de ligne Windows.
    private static let lineEdges = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\r"))

    /// Tous les fichiers que le texte cite, même au milieu d'une ligne, dans l'ordre
    /// d'apparition : pour les fichiers (synchro, copie, suppression), pas pour l'affichage.
    static func names(in content: String) -> [String] {
        let ns = content as NSString
        return reference.matches(in: content, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range(at: 1))
        }
    }

    /// Le fichier d'une ligne faite d'une seule référence ; nil pour toute autre ligne.
    private static func lineReference(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: lineEdges)
        let ns = trimmed as NSString
        guard let match = reference.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              match.range.location == 0, match.range.length == ns.length else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    /// Pièces jointes de la note (lignes de référence), dans l'ordre, sans doublon.
    static func attachmentNames(in content: String) -> [String] {
        var seen = Set<String>()
        return content.components(separatedBy: "\n").compactMap(lineReference).filter { seen.insert($0).inserted }
    }

    /// Extensions des enregistrements (m4a sur Apple et Android, wav en repli).
    static let audioExtensions: Set<String> = ["m4a", "wav"]

    static func isAudio(_ name: String) -> Bool {
        audioExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// Fin du nom d'une transcription de réunion (`MeetingTranscript`).
    static let transcriptSuffix = ".transcript.json"

    static func isTranscript(_ name: String) -> Bool {
        name.lowercased().hasSuffix(transcriptSuffix)
    }

    /// Transcriptions de réunion, dans l'ordre d'apparition.
    static func transcriptNames(in content: String) -> [String] {
        attachmentNames(in: content).filter(isTranscript)
    }

    /// Images seulement, dans l'ordre d'apparition (galeries).
    static func imageNames(in content: String) -> [String] {
        attachmentNames(in: content).filter { !isAudio($0) && !isTranscript($0) }
    }

    /// Notes vocales seulement, dans l'ordre d'apparition.
    static func audioNames(in content: String) -> [String] {
        attachmentNames(in: content).filter(isAudio)
    }

    static func markdown(_ name: String) -> String {
        "![\(isAudio(name) ? "audio" : isTranscript(name) ? "transcription" : "image")](att:\(name))"
    }

    /// Nom de fichier d'un nouvel enregistrement.
    static func newAudioName() -> String { UUID().uuidString.lowercased() + ".m4a" }

    /// Nom de fichier d'une nouvelle transcription : un fichier joint ne change
    /// jamais (la synchro ne le renvoie pas), retranscrire en crée un autre.
    static func newTranscriptName() -> String { UUID().uuidString.lowercased() + transcriptSuffix }

    /// Ligne faite d'une seule référence vers une note vocale.
    static func isAudioLine(_ line: String) -> Bool {
        lineReference(line).map(isAudio) ?? false
    }

    /// Ajoute une note vocale : la transcription, nettoyée, rejoint le texte (paragraphe à
    /// part), la référence du fichier va en fin de note avec les autres pièces
    /// jointes. Une ligne « thème : … » reste à sa place (l'étagère n'est plus
    /// dans le texte).
    static func addingVoiceNote(to content: String, audioName: String, transcript: String) -> String {
        let lines = content.components(separatedBy: "\n")
        var body = lines.filter { !isImageLine($0) }.joined(separator: "\n")
        while body.hasSuffix("\n") || body.hasSuffix(" ") { body.removeLast() }
        // Texte venu de l'extérieur : nettoyé, une ligne qui piloterait la note
        // reçoit « — » devant (ExternalText, docs/vectors/voice-transcripts.json).
        let spoken = ExternalText.transcript(transcript)
        if !spoken.isEmpty {
            body += body.isEmpty ? spoken : "\n\n" + spoken
        }
        let refs = attachmentNames(in: content) + [audioName]
        let tail = refs.map(markdown).joined(separator: "\n")
        return body.isEmpty ? tail : body + "\n" + tail
    }

    /// Retire la référence d'une pièce jointe (la ligne entière). Une ligne de
    /// texte qui la cite au passage reste : c'est du texte.
    static func removingReference(_ name: String, from content: String) -> String {
        content.components(separatedBy: "\n")
            .filter { lineReference($0) != name }
            .joined(separator: "\n")
    }

    /// Supprime tous les fichiers joints d'une note. Ne fait rien (false) si
    /// l'UUID ne désigne pas un dossier situé sous `root`.
    @discardableResult
    static func removeAll(noteUUID: String, root: URL = rootDirectory) -> Bool {
        guard let folder = directory(noteUUID: noteUUID, root: root) else {
            NSLog("AlphaNote — pièces jointes : identifiant de note refusé, rien n'est supprimé.")
            return false
        }
        try? FileManager.default.removeItem(at: folder)
        return true
    }

    // MARK: Note vocale en cours et suppression reçue

    /// Notes dans lesquelles une note vocale s'enregistre, et suppressions
    /// reçues par une synchro qui attendent la fin de l'enregistrement. Le
    /// fichier m4a s'écrit dans le dossier de la note : effacer ce dossier
    /// pendant l'enregistrement le perdrait. Partagé par toutes les fenêtres
    /// et les synchros (Nextcloud, Wi-Fi), qui tournent hors du fil principal.
    /// Même règle qu'Android (NoteAttachments.Recordings).
    enum Recordings {
        private static let lock = NSLock()
        private static var counts: [String: Int] = [:]
        /// Dossier racine de chaque suppression reportée.
        private static var deferred: [String: URL] = [:]

        /// Un enregistrement commence dans cette note.
        static func begin(noteUUID: String) {
            lock.lock(); defer { lock.unlock() }
            counts[noteUUID, default: 0] += 1
        }

        /// Un enregistrement de cette note est fini (ajouté ou abandonné).
        /// Rend le dossier racine d'une suppression reçue entre-temps, quand
        /// plus rien ne s'enregistre dans la note : à faire maintenant si la
        /// note est toujours supprimée.
        static func end(noteUUID: String) -> URL? {
            lock.lock(); defer { lock.unlock() }
            guard let count = counts[noteUUID] else { return nil }
            if count > 1 {
                counts[noteUUID] = count - 1
                return nil
            }
            counts[noteUUID] = nil
            return deferred.removeValue(forKey: noteUUID)
        }

        static func isRecording(noteUUID: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return counts[noteUUID] != nil
        }

        /// Suppression reçue par une synchro : les pièces jointes partent, sauf
        /// pendant un enregistrement dans cette note (reportée à sa fin).
        /// Vrai si elles sont parties maintenant.
        @discardableResult
        static func removeAfterSyncDeletion(noteUUID: String, root: URL) -> Bool {
            lock.lock()
            if counts[noteUUID] != nil {
                deferred[noteUUID] = root
                lock.unlock()
                return false
            }
            lock.unlock()
            return removeAll(noteUUID: noteUUID, root: root)
        }
    }

    /// Ligne faite d'une seule pièce jointe (image ou note vocale).
    static func isImageLine(_ line: String) -> Bool {
        lineReference(line) != nil
    }

    /// Texte montré dans l'éditeur (macOS, iOS, Android) : la note sans ses
    /// lignes de pièces jointes (galerie et barres de lecture à part). Inverse
    /// exact de `withImages` tant que les pièces jointes sont en fin de note, ce
    /// que `withImages` garantit.
    static func visibleText(_ content: String) -> String {
        content.components(separatedBy: "\n").filter { !isImageLine($0) }.joined(separator: "\n")
    }

    /// Contenu stocké : le texte de l'éditeur, puis les pièces jointes de `content`,
    /// chacune une fois. Une référence citée dans une ligne de texte reste dans
    /// ce texte : elle n'est pas ajoutée une fois de plus à chaque frappe.
    static func withImages(_ visible: String, content: String) -> String {
        let refs = attachmentNames(in: content)
        guard !refs.isEmpty else { return visible }
        return visible + "\n" + refs.map(markdown).joined(separator: "\n")
    }

    /// Texte sans les lignes de pièces jointes (pour le partage et l'aperçu).
    static func textWithoutImages(_ content: String) -> String {
        content.components(separatedBy: "\n")
            .filter { !isImageLine($0) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var rootDirectory: URL {
        URL(fileURLWithPath: DatabaseManager.defaultDatabaseDirectoryPath(), isDirectory: true)
            .appendingPathComponent("attachments", isDirectory: true)
    }

    /// Dossier des pièces jointes d'une note ; nil si l'UUID n'est pas un nom
    /// de dossier sûr (`NoteIdentifier.isValidUUID`).
    static func directory(noteUUID: String, root: URL = rootDirectory) -> URL? {
        guard NoteIdentifier.isValidUUID(noteUUID) else { return nil }
        return contained(root.appendingPathComponent(noteUUID, isDirectory: true), in: root)
    }

    /// Fichier d'une pièce jointe ; nil si l'UUID ou le nom ne sont pas sûrs.
    static func fileURL(noteUUID: String, name: String, root: URL = rootDirectory) -> URL? {
        guard NoteIdentifier.isValidAttachmentName(name),
              let folder = directory(noteUUID: noteUUID, root: root) else { return nil }
        return contained(folder.appendingPathComponent(name), in: folder)
    }

    /// Dernier rempart, indépendant des règles de nommage : le chemin
    /// normalisé (sans « . » ni « .. ») doit rester strictement sous `parent`.
    private static func contained(_ url: URL, in parent: URL) -> URL? {
        let base = parent.standardizedFileURL.path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(prefix), path.count > prefix.count else { return nil }
        return url
    }

    /// Copie l'image dans le stockage de l'app, réduite à `maxSide` px et
    /// réencodée en JPEG 85 % (orientation EXIF appliquée). Retourne le nom, ou
    /// nil si les données ne sont pas une image lisible.
    static func importImage(_ data: Data, noteUUID: String, root: URL = rootDirectory) -> String? {
        guard let jpeg = normalizedJPEG(from: data) else { return nil }
        let name = UUID().uuidString.lowercased() + ".jpg"
        guard let target = fileURL(noteUUID: noteUUID, name: name, root: root) else { return nil }
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpeg.write(to: target, options: .atomic)
            return name
        } catch {
            return nil
        }
    }

    /// Copie d'une note : les fichiers que `content` référence passent du dossier
    /// de `sourceUUID` à celui de `targetUUID` (la copie a son propre UUID, donc
    /// son propre dossier ; sans cela ses références ne mènent nulle part, et la
    /// synchro n'envoie rien : absent des deux côtés). Rend le contenu que la
    /// copie peut garder : sans les lignes de référence dont le fichier n'a pas
    /// pu être copié (absent ici, jamais téléchargé, erreur disque). Une même
    /// image citée deux fois n'est copiée qu'une fois.
    static func copyingAttachments(of content: String, from sourceUUID: String, to targetUUID: String,
                                   root: URL = rootDirectory) -> String {
        var tried = Set<String>()
        var lost: [String] = []
        for name in names(in: content) where tried.insert(name).inserted {
            if !copy(name, from: sourceUUID, to: targetUUID, root: root) { lost.append(name) }
        }
        return lost.reduce(content) { removingReference($1, from: $0) }
    }

    private static func copy(_ name: String, from sourceUUID: String, to targetUUID: String, root: URL) -> Bool {
        guard let source = fileURL(noteUUID: sourceUUID, name: name, root: root),
              let target = fileURL(noteUUID: targetUUID, name: name, root: root),
              FileManager.default.fileExists(atPath: source.path) else { return false }
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.copyItem(at: source, to: target)
            }
            return true
        } catch {
            return false
        }
    }

    /// Supprime une pièce jointe. Ne fait rien (false) si l'UUID ou le nom ne
    /// désignent pas un fichier du dossier de la note.
    @discardableResult
    static func remove(noteUUID: String, name: String, root: URL = rootDirectory) -> Bool {
        guard let url = fileURL(noteUUID: noteUUID, name: name, root: root) else { return false }
        try? FileManager.default.removeItem(at: url)
        return true
    }

    static func normalizedJPEG(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
