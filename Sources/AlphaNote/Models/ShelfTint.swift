import Foundation

/// Couleurs des rayons : douze pastels. Chaque rayon en a une d'office, la même
/// sur tous les appareils ; un choix fait ici reste un réglage de cet appareil.
/// Mêmes valeurs et mêmes règles sur Android (`domain/ShelfTint.kt`),
/// vérifiées par docs/vectors/shelf-tints-v1.json.
enum ShelfTint: String, CaseIterable, Identifiable {
    case rouge, abricot, jaune, vert, menthe, ciel, bleu, indigo, violet, rose, brun, gris

    /// `fill` : l'aplat pastel ; `ink` : la même teinte lisible en texte. De
    /// nuit, le pastel sert aux deux.
    struct Shades: Equatable { let fill, ink, night: UInt32 }

    var id: String { rawValue }

    var label: String {
        switch self {
        case .rouge: return "Rouge"
        case .abricot: return "Abricot"
        case .jaune: return "Jaune"
        case .vert: return "Vert"
        case .menthe: return "Menthe"
        case .ciel: return "Ciel"
        case .bleu: return "Bleu"
        case .indigo: return "Indigo"
        case .violet: return "Violet"
        case .rose: return "Rose"
        case .brun: return "Brun"
        case .gris: return "Gris"
        }
    }

    var shades: Shades {
        switch self {
        case .rouge:   return Shades(fill: 0xF4A6A0, ink: 0x963430, night: 0xF5ABA5)
        case .abricot: return Shades(fill: 0xF7C08A, ink: 0x894A10, night: 0xF5BE8C)
        case .jaune:   return Shades(fill: 0xF3D980, ink: 0x76590A, night: 0xEFD588)
        case .vert:    return Shades(fill: 0xA9D8A0, ink: 0x2C672B, night: 0xA8D8A2)
        case .menthe:  return Shades(fill: 0x9EDCCB, ink: 0x17685A, night: 0x9ADAC9)
        case .ciel:    return Shades(fill: 0x9FD6EC, ink: 0x17627F, night: 0x9BD3EA)
        case .bleu:    return Shades(fill: 0xA6C4F5, ink: 0x2C57A8, night: 0xA5C3F5)
        case .indigo:  return Shades(fill: 0xB5B6F2, ink: 0x4A49A8, night: 0xBABAF5)
        case .violet:  return Shades(fill: 0xD2B2EE, ink: 0x74429B, night: 0xD0B2EE)
        case .rose:    return Shades(fill: 0xF3B0CB, ink: 0x983161, night: 0xF2B0CB)
        case .brun:    return Shades(fill: 0xD6BFA6, ink: 0x6F5238, night: 0xD4BEA6)
        case .gris:    return Shades(fill: 0xC3C8CF, ink: 0x555C66, night: 0xBFC4CB)
        }
    }

    // MARK: Couleur d'un rayon

    private static let known: [String: ShelfTint] = {
        let names: [(String, ShelfTint)] = [
            ("Cuisine", .abricot), ("Image & son", .violet), ("Argent & papiers", .vert), ("Voyage", .ciel),
            ("Loisirs", .rose), ("Vie perso", .jaune), ("Informatique", .bleu), (SensitiveText.shelf, .rouge),
        ]
        return Dictionary(names.map { (NoteThemes.key($0.0), $0.1) }, uniquingKeysWith: { first, _ in first })
    }()

    /// Les autres rayons : tirée de leur nom. Le rouge (à sécuriser) et le gris
    /// (sans rayon) ont déjà un sens.
    private static let pool: [ShelfTint] = [.menthe, .indigo, .brun, .ciel, .rose, .vert, .abricot, .violet, .bleu, .jaune]

    static func original(for shelf: String) -> ShelfTint {
        let key = NoteThemes.key(shelf)
        if let tint = known[key] { return tint }
        // FNV-1a 32 bits : même résultat sur chaque appareil, contrairement à hashValue.
        let hash = key.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return pool[Int(hash % UInt32(pool.count))]
    }

    // MARK: Choix de l'utilisateur

    /// JSON `{"clé du rayon": "teinte"}`.
    static let storageKey = "shelfTints"

    static func choices(in raw: String) -> [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: Data(raw.utf8))) ?? [:]
    }

    static func tint(for shelf: String, in raw: String) -> ShelfTint {
        choices(in: raw)[NoteThemes.key(shelf)].flatMap(ShelfTint.init) ?? original(for: shelf)
    }

    /// Réglage après avoir donné `tint` au rayon ; nil ou la couleur d'office : le choix est oublié.
    static func setting(_ tint: ShelfTint?, for shelf: String, in raw: String) -> String {
        var all = choices(in: raw)
        all[NoteThemes.key(shelf)] = tint == original(for: shelf) ? nil : tint?.rawValue
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return all.isEmpty ? "" : (try? encoder.encode(all)).map { String(decoding: $0, as: UTF8.self) } ?? raw
    }
}
