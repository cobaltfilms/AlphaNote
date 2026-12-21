import Foundation

/// Lit la liste d'ingrédients d'une page de recette, sans IA : la plupart des
/// sites publient la recette en données structurées schema.org
/// (`recipeIngredient`, en JSON-LD ou en microdonnées). On lit cette liste
/// telle quelle ; une page qui n'en publie pas est un échec franc.
enum RecipeIngredientExtractor {

    struct Recipe: Equatable {
        let title: String?
        let ingredients: [String]
    }

    enum Failure: Error, Equatable {
        case http(Int)
        case offline
        case timedOut
        case unreachable
        case unreadable
        case noStructuredRecipe

        /// L'erreur réseau dite en clair : pas de connexion, délai dépassé,
        /// site injoignable ; le reste reste « page illisible ».
        init(_ error: Error) {
            switch (error as? URLError)?.code {
            case .notConnectedToInternet?, .networkConnectionLost?, .dataNotAllowed?, .internationalRoamingOff?:
                self = .offline
            case .timedOut?:
                self = .timedOut
            case .cannotFindHost?, .dnsLookupFailed?, .cannotConnectToHost?:
                self = .unreachable
            default:
                self = .unreadable
            }
        }

        var message: String {
            switch self {
            case let .http(status) where [401, 403, 451].contains(status):
                return "le site refuse de donner la page à l'app (HTTP \(status))"
            case let .http(status) where [404, 410].contains(status):
                return "page introuvable, vérifie le lien (HTTP \(status))"
            case let .http(status) where (500..<600).contains(status):
                return "le site est en panne, réessaie plus tard (HTTP \(status))"
            case let .http(status): return "la page répond HTTP \(status)"
            case .offline: return "pas de connexion à Internet"
            case .timedOut: return "le site n'a pas répondu à temps, réessaie plus tard"
            case .unreachable: return "site injoignable, vérifie le lien et la connexion"
            case .unreadable: return "page illisible"
            case .noStructuredRecipe: return "aucune liste d'ingrédients structurée sur la page"
            }
        }
    }

    static let maxIngredients = 60

    // MARK: - Réseau

    static func fetch(_ url: URL, timeout: TimeInterval = 15) async -> Result<Recipe, Failure> {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        // Certains sites refusent les clients sans User-Agent de navigateur.
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.setValue("fr,en;q=0.8", forHTTPHeaderField: "Accept-Language")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return .failure(.http(http.statusCode))
            }
            let html = decodeHTML(data, declaredCharset: response.textEncodingName)
            guard let recipe = extract(fromHTML: html) else {
                return .failure(.noStructuredRecipe)
            }
            return .success(recipe)
        } catch {
            return .failure(Failure(error))
        }
    }

    /// Le texte d'une page, dans l'ordre des navigateurs : une marque d'ordre
    /// des octets (BOM), puis le charset de l'en-tête HTTP (`declaredCharset`),
    /// puis celui d'une balise `<meta>` des premiers octets, enfin, sans
    /// déclaration, UTF-8 si les octets le sont, sinon windows-1252 (ce que
    /// lisent les navigateurs pour une page ancienne). Un charset déclaré mais
    /// inconnu est ignoré. Même règle qu'Android (docs/vectors/recipe-pages.json, `decoding`).
    static func decodeHTML(_ data: Data, declaredCharset: String? = nil) -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: data.dropFirst(3), as: UTF8.self) }
        if data.starts(with: [0xFF, 0xFE]), let text = String(data: Data(data.dropFirst(2)), encoding: .utf16LittleEndian) { return text }
        if data.starts(with: [0xFE, 0xFF]), let text = String(data: Data(data.dropFirst(2)), encoding: .utf16BigEndian) { return text }
        for label in [declaredCharset, metaCharset(in: data)] {
            if let label, let text = decode(data, label: label) { return text }
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        // Pas du UTF-8 strict : une page UTF-8 avec un octet isolé garde ses
        // accents si les séquences valides l'emportent sur les octets cassés.
        let lenient = String(decoding: data, as: UTF8.self)
        var broken = 0, multibyte = 0
        for scalar in lenient.unicodeScalars {
            if scalar == "\u{FFFD}" { broken += 1 } else if scalar.value > 0x7F { multibyte += 1 }
        }
        return multibyte > broken ? lenient : windows1252(data)
    }

    private static let latin1Labels: Set<String> = [
        "iso-8859-1", "iso8859-1", "iso_8859-1", "latin1", "l1", "us-ascii", "ascii",
        "windows-1252", "cp1252", "x-cp1252"
    ]

    /// Lit `data` avec le charset nommé, ou nil si le nom est inconnu. Les
    /// noms Latin-1 se lisent en windows-1252, comme dans les navigateurs.
    private static func decode(_ data: Data, label: String) -> String? {
        let name = label.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'")).lowercased()
        if name == "utf-8" || name == "utf8" { return String(decoding: data, as: UTF8.self) }
        if latin1Labels.contains(name) { return windows1252(data) }
        let known = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard known != kCFStringEncodingInvalidId else { return nil }
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(known))
        return String(data: data, encoding: encoding)
    }

    private static func windows1252(_ data: Data) -> String {
        String(data: data, encoding: .windowsCP1252)
            ?? String(data: data, encoding: .isoLatin1)
            ?? String(decoding: data, as: UTF8.self)
    }

    private static let metaCharsetPattern = try! NSRegularExpression(
        pattern: #"<meta\b[^>]*?\bcharset\s*=\s*["']?\s*([A-Za-z0-9_.:\-]+)"#, options: [.caseInsensitive])

    /// Le charset d'une balise `<meta charset>` ou `<meta http-equiv content="…; charset=…">`
    /// des 2 048 premiers octets, lus comme de l'ASCII.
    private static func metaCharset(in data: Data) -> String? {
        guard let head = String(data: data.prefix(2048), encoding: .isoLatin1),
              let match = metaCharsetPattern.firstMatch(in: head, range: NSRange(location: 0, length: (head as NSString).length)) else { return nil }
        return (head as NSString).substring(with: match.range(at: 1))
    }

    // MARK: - Analyse (pure)

    static func extract(fromHTML html: String) -> Recipe? {
        guard let recipe = extractFromJSONLD(html) ?? extractFromMicrodata(html) else {
            return nil
        }
        // Certains sites (WordPress) ne publient que les noms, sans quantités
        // (« Ail », « Carottes »…) : on reprend alors la liste visible sous le
        // titre « Ingrédients », si elle recouvre bien ces noms.
        if lacksQuantities(recipe.ingredients),
           let visible = visibleIngredientList(html, matching: recipe.ingredients) {
            return Recipe(title: recipe.title, ingredients: visible)
        }
        return recipe
    }

    // MARK: - Liste visible (quantités absentes des données structurées)

    static func lacksQuantities(_ items: [String]) -> Bool {
        let withDigits = items.filter { $0.rangeOfCharacter(from: .decimalDigits) != nil }.count
        return Double(withDigits) < Double(items.count) * 0.3
    }

    private static let stopHeading = try? NSRegularExpression(
        pattern: #"<h[1-6][^>]*>(?:\s|<[^>]+>)*(pr[ée]paration|instructions?|[ée]tapes|d[ée]roul[ée]|method|directions|steps)"#,
        options: [.caseInsensitive]
    )

    /// Les `<li>` qui suivent un titre « Ingrédients », jusqu'au titre de la
    /// préparation. Gardés seulement s'ils recouvrent au moins 60 % des noms
    /// structurés : un menu ou une autre liste de la page ne passe pas.
    static func visibleIngredientList(_ html: String, matching names: [String]) -> [String]? {
        let page = html.replacingOccurrences(of: #"(?is)<(script|style)\b.*?</\1>"#, with: "", options: .regularExpression)
        guard let anchor = try? NSRegularExpression(pattern: #"ingr[ée]dients?"#, options: [.caseInsensitive]),
              let item = try? NSRegularExpression(pattern: #"<li\b[^>]*>(.*?)</li>"#, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return nil
        }
        let nsPage = page as NSString
        let keys = names.compactMap(matchKey)
        guard !keys.isEmpty else { return nil }

        for match in anchor.matches(in: page, range: NSRange(location: 0, length: nsPage.length)) {
            let start = match.range.location + match.range.length
            var end = min(nsPage.length, start + 20_000)
            if let stop = stopHeading?.firstMatch(in: page, range: NSRange(location: start, length: end - start)) {
                end = stop.range.location
            }
            let segment = NSRange(location: start, length: end - start)
            let lines = clean(item.matches(in: page, range: segment).map { nsPage.substring(with: $0.range(at: 1)) })
                .filter { $0.count <= 200 && !$0.hasSuffix(":") }
            guard lines.count >= (names.count + 1) / 2 else { continue }

            let folded = lines.map(fold)
            let covered = keys.filter { key in folded.contains { $0.contains(key) } }.count
            if Double(covered) >= Double(keys.count) * 0.6 {
                return lines
            }
        }
        return nil
    }

    /// « Patates douces » → « patate » : premier mot, sans accent ni pluriel.
    private static func matchKey(_ name: String) -> String? {
        guard var word = fold(name).split(whereSeparator: { !$0.isLetter }).first.map(String.init) else { return nil }
        if word.count > 4, word.hasSuffix("s") || word.hasSuffix("x") { word.removeLast() }
        return word.count >= 3 ? word : nil
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr"))
            .replacingOccurrences(of: "’", with: "'")
    }

    private static func extractFromJSONLD(_ html: String) -> Recipe? {
        let pattern = #"<script[^>]*type\s*=\s*["']?application/ld\+json["']?[^>]*>(.*?)</script>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return nil
        }
        let nsHTML = html as NSString
        for match in regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length)) {
            let raw = lenientJSON(nsHTML.substring(with: match.range(at: 1)))
            guard let data = raw.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
                  let recipe = findRecipe(in: json) else { continue }
            return recipe
        }
        return nil
    }

    private static let leadingWrappers = [#"^<!--"#, #"^<!\[CDATA\["#, #"^(?s:/\*.*?\*/)"#, #"^//[^\r\n]*"#]
    private static let trailingWrappers = [#"-->$"#, #"\]\]>$"#, #"(?s:/\*(?:(?!\*/).)*\*/)$"#, #"(?:\r\n|\n|\r)[ \t]*//[^\r\n]*$"#]

    /// Le JSON-LD tel que les sites l'écrivent n'est pas toujours du JSON strict
    /// (`JSONSerialization` refuse alors tout le bloc) : enveloppe CDATA ou
    /// commentaire en tête et en queue, retours à la ligne ou tabulations bruts
    /// dans une chaîne (fréquents dans `recipeInstructions`). Seuls les
    /// bords du bloc sont lus comme enveloppe : un « /* » dans une chaîne reste du texte.
    static func lenientJSON(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = true
        while changed {
            changed = false
            for pattern in leadingWrappers + trailingWrappers {
                guard let range = text.range(of: pattern, options: .regularExpression) else { continue }
                text.removeSubrange(range)
                text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            }
        }
        return escapingRawControlCharacters(in: text)
    }

    /// Dans une chaîne JSON, un caractère de contrôle brut (retour à la ligne,
    /// tabulation…) devient son échappement : le texte est gardé, le JSON valide.
    private static func escapingRawControlCharacters(in text: String) -> String {
        var output = String.UnicodeScalarView()
        var inString = false
        var escaped = false
        for scalar in text.unicodeScalars {
            if !inString {
                if scalar == "\"" { inString = true }
                output.append(scalar)
            } else if escaped {
                escaped = false
                output.append(scalar)
            } else if scalar == "\\" {
                escaped = true
                output.append(scalar)
            } else if scalar == "\"" {
                inString = false
                output.append(scalar)
            } else if scalar.value < 0x20 {
                let replacement: String
                switch scalar {
                case "\n": replacement = "\\n"
                case "\r": replacement = "\\r"
                case "\t": replacement = "\\t"
                default: replacement = String(format: "\\u%04x", scalar.value)
                }
                output.append(contentsOf: replacement.unicodeScalars)
            } else {
                output.append(scalar)
            }
        }
        return String(output)
    }

    /// Parcourt le JSON-LD (objets, tableaux, `@graph`) jusqu'au premier
    /// objet `Recipe` qui porte des ingrédients.
    private static func findRecipe(in object: Any) -> Recipe? {
        if let array = object as? [Any] {
            for element in array {
                if let recipe = findRecipe(in: element) { return recipe }
            }
            return nil
        }
        guard let dictionary = object as? [String: Any] else { return nil }

        if isRecipeType(dictionary["@type"]) {
            let items = clean(ingredientStrings(dictionary["recipeIngredient"] ?? dictionary["ingredients"]))
            if !items.isEmpty {
                let title = (dictionary["name"] as? String).map(cleanText).flatMap { $0.isEmpty ? nil : $0 }
                return Recipe(title: title, ingredients: items)
            }
        }
        for value in dictionary.values {
            if let recipe = findRecipe(in: value) { return recipe }
        }
        return nil
    }

    /// Une liste de textes, ou un seul texte : un ingrédient par ligne (jamais
    /// coupé aux virgules : « 200 g de farine, tamisée » reste un ingrédient).
    private static func ingredientStrings(_ value: Any?) -> [String] {
        if let list = value as? [Any] { return list.compactMap { $0 as? String } }
        if let text = value as? String { return text.components(separatedBy: .newlines) }
        return []
    }

    private static func isRecipeType(_ value: Any?) -> Bool {
        if let type = value as? String {
            return type.lowercased().hasSuffix("recipe")
        }
        if let types = value as? [Any] {
            return types.contains { ($0 as? String)?.lowercased().hasSuffix("recipe") == true }
        }
        return false
    }

    /// Les attributs d'une balise, lus comme un navigateur : un guillemet n'ouvre
    /// une valeur qu'après `=`, une valeur sans guillemets (`alt=Grand'mère`)
    /// court jusqu'à l'espace, et une apostrophe égarée ne mange pas la page.
    /// Groupes atomiques et non quantificateurs possessifs : ICU empile un état par
    /// caractère d'un `++` et échoue en silence au-delà de 250 000 caractères
    /// (une image en data: URI dans une balise), pas sur un groupe atomique.
    private static let attributesPattern = #"(?:(?>[^>"'=]+)|=(?>\s*)(?>"[^"]*"|'[^']*'|[^\s>]*)|["'])*"#
    private static let tagPattern = #"<([A-Za-z][A-Za-z0-9]*)(?=[\s/>])("# + attributesPattern + #")>"#
    /// Hors contenu : scripts, styles et commentaires (un `i<n` ou une
    /// apostrophe de JavaScript n'y est pas une balise). Le JSON-LD est lu avant, sur la page entière.
    private static let nonContent = try! NSRegularExpression(
        pattern: #"<!--.*?-->|<script\b.*?</script\s*>|<style\b.*?</style\s*>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators])
    private static let itemprop = try! NSRegularExpression(pattern: #"\bitemprop\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#, options: [.caseInsensitive])
    private static let contentAttribute = try! NSRegularExpression(pattern: #"\bcontent\s*=\s*(?:"([^"]*)"|'([^']*)')"#, options: [.caseInsensitive, .dotMatchesLineSeparators])
    /// Fin d'un ingrédient dont la balise n'est jamais fermée : le prochain
    /// ingrédient, ou la fermeture d'un conteneur (pas celle d'une balise en ligne).
    private static let unclosedEnd = try! NSRegularExpression(
        pattern: #"</(?!(?:a|strong|em|b|i|u|span|small|sup|sub|mark)\b)\w|<[A-Za-z][A-Za-z0-9]*+[^>]*?\bitemprop\s*=\s*["']?(?:recipeIngredient|ingredients)\b"#,
        options: [.caseInsensitive])

    private static func isIngredientProperty(_ attributes: String) -> Bool {
        let ns = attributes as NSString
        guard let match = itemprop.firstMatch(in: attributes, range: NSRange(location: 0, length: ns.length)) else { return false }
        for group in 1...3 where match.range(at: group).location != NSNotFound {
            let tokens = ns.substring(with: match.range(at: group)).lowercased().split(whereSeparator: { $0.isWhitespace })
            return tokens.contains("recipeingredient") || tokens.contains("ingredients")
        }
        return false
    }

    private static func attributeContent(_ attributes: String) -> String? {
        let ns = attributes as NSString
        guard let match = contentAttribute.firstMatch(in: attributes, range: NSRange(location: 0, length: ns.length)) else { return nil }
        for group in 1...2 where match.range(at: group).location != NSNotFound {
            return ns.substring(with: match.range(at: group))
        }
        return nil
    }

    /// Texte entre la balise ouvrante qui finit à `start` et sa fermeture, en
    /// comptant les balises de même nom imbriquées (`<span><span>200 g</span> de
    /// farine</span>`). Balise jamais fermée : jusqu'à `unclosedEnd`.
    private static func elementText(named name: String, after start: Int, in html: NSString) -> String {
        // Un ingrédient tient en quelques lignes : fenêtre bornée, pour qu'une page de
        // milliers de <li> jamais fermés ne soit pas relue en entier à chaque ingrédient.
        let rest = NSRange(location: start, length: min(html.length - start, 20_000))
        if let tags = try? NSRegularExpression(pattern: "</?\(NSRegularExpression.escapedPattern(for: name))(?=[\\s/>])" + attributesPattern + ">", options: [.caseInsensitive]) {
            var depth = 1
            var close: NSRange?
            tags.enumerateMatches(in: html as String, range: rest) { match, _, stop in
                guard let range = match?.range else { return }
                let tag = html.substring(with: range)
                if tag.hasPrefix("</") {
                    depth -= 1
                    if depth == 0 { close = range; stop.pointee = true }
                } else if !tag.hasSuffix("/>") {
                    depth += 1
                }
            }
            if let close { return html.substring(with: NSRange(location: start, length: close.location - start)) }
        }
        let limit = NSRange(location: start, length: min(html.length - start, 600))
        let end = unclosedEnd.firstMatch(in: html as String, range: limit)?.range.location ?? limit.location + limit.length
        return html.substring(with: NSRange(location: start, length: end - start))
    }

    private static func extractFromMicrodata(_ html: String) -> Recipe? {
        // <meta itemprop="recipeIngredient" content="…"> (dans un sens ou dans
        // l'autre, guillemets doubles ou simples) ou <li itemprop="recipeIngredient">…</li>
        // (balises internes possibles). `itemprop="ingredients"`, l'ancien nom, aussi.
        guard html.range(of: "itemprop", options: .caseInsensitive) != nil,
              let tag = try? NSRegularExpression(pattern: tagPattern, options: [.caseInsensitive]) else { return nil }
        let page = nonContent.stringByReplacingMatches(in: html, range: NSRange(location: 0, length: (html as NSString).length), withTemplate: "")
        let nsHTML = page as NSString
        var items: [String] = []
        for match in tag.matches(in: page, range: NSRange(location: 0, length: nsHTML.length)) {
            let attributes = nsHTML.substring(with: match.range(at: 2))
            guard isIngredientProperty(attributes) else { continue }
            if nsHTML.substring(with: match.range(at: 1)).lowercased() == "meta" {
                if let content = attributeContent(attributes) { items.append(content) }
            } else if !attributes.hasSuffix("/") {
                items.append(elementText(named: nsHTML.substring(with: match.range(at: 1)),
                                         after: match.range.location + match.range.length, in: nsHTML))
            }
        }
        let cleaned = clean(items)
        return cleaned.isEmpty ? nil : Recipe(title: nil, ingredients: cleaned)
    }

    // MARK: - Nettoyage

    private static func clean(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in items {
            let text = cleanText(item)
            guard !text.isEmpty else { continue }
            let key = text.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(text)
            if result.count == maxIngredients { break }
        }
        return result
    }

    static func cleanText(_ raw: String) -> String {
        // Balises en ligne retirées sans espace (« d’<a>ail</a> » → « d’ail »),
        // les autres séparent des mots.
        let withoutTags = raw
            .replacingOccurrences(of: #"(?i)</?(a|strong|em|b|i|u|span|small|sup|sub|mark)\b[^>]*>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        return decodeEntities(withoutTags)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "eacute": "é", "egrave": "è", "ecirc": "ê", "euml": "ë", "agrave": "à",
        "acirc": "â", "ccedil": "ç", "icirc": "î", "iuml": "ï", "ocirc": "ô",
        "ucirc": "û", "ugrave": "ù", "oelig": "œ", "deg": "°", "frac12": "½",
        "frac14": "¼", "frac34": "¾", "rsquo": "’", "lsquo": "‘", "hellip": "…",
        "times": "×"
    ]

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        guard let regex = try? NSRegularExpression(pattern: #"&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z0-9]+);"#) else {
            return text
        }
        let nsText = text as NSString
        var result = ""
        var cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
            result += nsText.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let entity = nsText.substring(with: match.range(at: 1))
            var replacement: String?
            if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                replacement = UInt32(entity.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if entity.hasPrefix("#") {
                replacement = UInt32(entity.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                replacement = namedEntities[entity.lowercased()]
            }
            result += replacement ?? nsText.substring(with: match.range)
            cursor = match.range.location + match.range.length
        }
        result += nsText.substring(from: cursor)
        return result
    }
}
