import Foundation

enum URLDetector {
    static func extractURLs(from text: String) -> [URL] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return fallbackURLs(from: text)
        }

        let range = NSRange(location: 0, length: (text as NSString).length)
        let matches = detector.matches(in: text, options: [], range: range)
        var urls = matches.compactMap { $0.url }
            .filter { $0.scheme?.hasPrefix("http") == true }
        urls.append(contentsOf: fallbackURLs(from: text))

        var seen = Set<String>()
        return urls.filter { url in
            let key = url.absoluteString
            if seen.contains(key) { return false }
            seen.insert(key)
            return true
        }
    }

    /// Adresses web du texte et leur place, pour les liens de l'éditeur (macOS
    /// et iOS, mêmes règles) : l'adresse telle qu'écrite, avec ou sans
    /// « https:// » (« www.exemple.be » est détectée en https://www.exemple.be).
    static func linkRanges(in text: String) -> [(range: NSRange, url: URL)] {
        let ns = text as NSString
        var links: [(range: NSRange, url: URL)] = []
        for url in extractURLs(from: text) {
            let candidates = [url.absoluteString, url.absoluteString.replacingOccurrences(of: "https://", with: "")]
            var location = 0
            while location < ns.length {
                let rest = NSRange(location: location, length: ns.length - location)
                // La première occurrence, écrite avec ou sans « https:// ».
                guard let found = candidates
                    .map({ ns.range(of: $0, options: [.caseInsensitive], range: rest) })
                    .filter({ $0.location != NSNotFound && $0.length > 0 })
                    .min(by: { ($0.location, -$0.length) < ($1.location, -$1.length) }) else { break }
                links.append((found, url))
                location = NSMaxRange(found)
            }
        }
        return links
    }

    /// L'adresse à télécharger. macOS refuse le HTTP en clair (App Transport
    /// Security, sans exception dans l'Info.plist) : une recette dont le lien
    /// est en http:// (écrit ainsi, ou renvoyé tel quel par NSDataDetector pour
    /// « www.… » sur certaines versions) se lit en https. iOS autorise tout ;
    /// Android aussi : rien n'y change.
    static func fetchable(_ url: URL) -> URL {
        #if os(macOS)
        guard url.scheme?.lowercased() == "http", var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.scheme = "https"
        return components.url ?? url
        #else
        return url
        #endif
    }

    private static func fallbackURLs(from text: String) -> [URL] {
        let pattern = #"(?:\b(?:https?|htrp|htp|ttps)://[^\s<>()]+)|(?:\bwww\.[^\s<>()]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }

        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        var result: [URL] = []
        var seen = Set<String>()

        for match in matches {
            let raw = nsText.substring(with: match.range)
            guard let normalized = normalizeURLLikeString(raw),
                  let url = URL(string: normalized) else { continue }
            let key = url.absoluteString
            if seen.contains(key) { continue }
            seen.insert(key)
            result.append(url)
        }

        return result
    }

    private static func normalizeURLLikeString(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)\"]}"))
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: "([{\""))
        guard !value.isEmpty else { return nil }

        let lower = value.lowercased()
        if lower.hasPrefix("htrp://") || lower.hasPrefix("htp://") || lower.hasPrefix("ttps://") {
            if let range = value.range(of: "://") {
                value = "https://" + value[range.upperBound...]
            }
        } else if lower.hasPrefix("www.") {
            value = "https://" + value
        }

        guard value.lowercased().hasPrefix("http://") || value.lowercased().hasPrefix("https://") else {
            return nil
        }
        return value
    }
}
