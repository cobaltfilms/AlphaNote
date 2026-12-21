import Foundation

/// Table unique des unités, partagée par `Converter` et `MathDocumentEvaluator`.
/// Mêmes unités, mêmes facteurs et mêmes noms que `Converter.UNITS` /
/// `Converter.canonicalUnitToken` sur Android (cas communs :
/// docs/vectors/math-notes.json). Les facteurs sont écrits ici, pas lus dans
/// Foundation : `Dimension` arrondit (livre 0,453592, tasse 240 ml) et le
/// téléphone obtiendrait d'autres chiffres pour le même calcul.
///
/// Base : m, m², L, kg, kelvin (avec décalage), s (jusqu'au jour et à la semaine).
/// Tailles, débits, images et fps : `QuantityCalculator`, sensible à la casse (« Mb » ≠ « MB »). La tasse est la tasse
/// américaine (1/16 de gallon US, 236,5882365 ml), comme le gallon, le quart
/// et la pinte de la même table.
enum UnitCatalog {
    struct Unit {
        let canonical: String
        let family: String
        /// Facteur vers l'unité de base de la famille.
        let toBase: Double
        /// Décalage appliqué avant le facteur (températures).
        let offset: Double
    }

    private static func unit(_ canonical: String, _ family: String, _ toBase: Double, _ offset: Double = 0) -> (String, Unit) {
        (canonical, Unit(canonical: canonical, family: family, toBase: toBase, offset: offset))
    }

    static let units: [String: Unit] = Dictionary(uniqueKeysWithValues: [
        unit("mm", "length", 0.001), unit("cm", "length", 0.01), unit("m", "length", 1), unit("km", "length", 1000),
        unit("in", "length", 0.0254), unit("ft", "length", 0.3048), unit("yd", "length", 0.9144), unit("mi", "length", 1609.344),
        unit("mm2", "area", 1e-6), unit("cm2", "area", 1e-4), unit("m2", "area", 1), unit("km2", "area", 1e6),
        unit("ft2", "area", 0.09290304), unit("in2", "area", 0.00064516), unit("yd2", "area", 0.83612736),
        unit("mi2", "area", 2_589_988.110336), unit("ha", "area", 10_000), unit("acre", "area", 4046.8564224), unit("are", "area", 100),
        unit("ml", "volume", 0.001), unit("cl", "volume", 0.01), unit("l", "volume", 1),
        unit("m3", "volume", 1000), unit("cm3", "volume", 0.001), unit("mm3", "volume", 1e-6),
        unit("in3", "volume", 0.016387064), unit("ft3", "volume", 28.316846592), unit("yd3", "volume", 764.554857984),
        unit("gal", "volume", 3.785411784), unit("qt", "volume", 0.946352946), unit("pt", "volume", 0.473176473),
        unit("cup", "volume", 0.2365882365), unit("floz", "volume", 0.0295735295625),
        unit("tbsp", "volume", 0.01478676478125), unit("tsp", "volume", 0.00492892159375),
        unit("µg", "mass", 1e-9), unit("mg", "mass", 1e-6), unit("g", "mass", 0.001), unit("kg", "mass", 1), unit("t", "mass", 1000),
        unit("lb", "mass", 0.45359237), unit("oz", "mass", 0.028349523125), unit("st", "mass", 6.35029318),
        // Température : base kelvin, (v + décalage) × facteur = K.
        unit("°c", "temperature", 1, 273.15), unit("°f", "temperature", 5.0 / 9.0, 459.67), unit("k", "temperature", 1, 0),
        unit("s", "duration", 1), unit("min", "duration", 60), unit("h", "duration", 3600),
        unit("j", "duration", 86400), unit("sem", "duration", 604_800)
    ])

    private static let currencyTokens: Set<String> = ["$", "€", "£", "¥", "usd", "eur", "gbp", "jpy", "chf", "cad"]

    /// Noms acceptés (minuscules) → unité canonique.
    private static let aliases: [String: String] = {
        let groups: [(String, [String])] = [
            ("mm", ["mm", "millimeter", "millimetre", "millimeters", "millimetres"]),
            ("cm", ["cm", "centimeter", "centimetre", "centimeters", "centimetres"]),
            ("m", ["m", "meter", "metre", "meters", "metres"]),
            ("km", ["km", "kilometer", "kilometre", "kilometers", "kilometres"]),
            ("in", ["in", "inch", "inches", "\"", "″"]),
            ("ft", ["ft", "foot", "feet", "'", "′"]),
            ("yd", ["yd", "yard", "yards"]),
            ("mi", ["mi", "mile", "miles"]),
            ("mm2", ["mm²", "sqmm", "squaremillimeter", "squaremillimeters", "squaremm"]),
            ("cm2", ["cm²", "sqcm", "squarecentimeter", "squarecentimeters", "squarecm"]),
            ("m2", ["m²", "sqm", "sqmeter", "sqmeters", "squaremeter", "squaremeters", "squarem"]),
            ("km2", ["km²", "sqkm", "squarekilometer", "squarekilometers", "squarekm"]),
            ("ft2", ["ft²", "sqft", "squarefoot", "squarefeet", "squareft"]),
            ("in2", ["in²", "sqin", "squareinch", "squareinches", "squarein"]),
            ("yd2", ["yd²", "sqyd", "squareyard", "squareyards", "squareyd"]),
            ("mi2", ["mi²", "sqmi", "squaremile", "squaremiles", "squaremi"]),
            ("ha", ["ha", "hectare", "hectares"]),
            ("acre", ["acre", "acres"]),
            ("are", ["are", "ares"]),
            ("ml", ["ml", "milliliter", "millilitre", "milliliters", "millilitres"]),
            ("cl", ["cl", "centiliter", "centilitre", "centiliters", "centilitres"]),
            ("l", ["l", "liter", "litre", "liters", "litres"]),
            ("m3", ["m³", "cubicmeter", "cubicmeters"]),
            ("cm3", ["cm³", "cc", "cubiccentimeter", "cubiccentimeters"]),
            ("mm3", ["mm³", "cubicmillimeter", "cubicmillimeters"]),
            ("in3", ["in³", "cubicinch", "cubicinches"]),
            ("ft3", ["ft³", "cubicfoot", "cubicfeet"]),
            ("yd3", ["yd³", "cubicyard", "cubicyards"]),
            ("gal", ["gal", "gallon", "gallons"]),
            ("qt", ["qt", "quart", "quarts"]),
            ("pt", ["pt", "pint", "pints"]),
            ("cup", ["cup", "cups"]),
            ("floz", ["floz", "flozs", "fluidounce", "fluidounces"]),
            ("tbsp", ["tbsp", "tablespoon", "tablespoons"]),
            ("tsp", ["tsp", "teaspoon", "teaspoons"]),
            ("µg", ["µg", "μg", "ug", "mcg", "microgram", "micrograms"]),
            ("mg", ["mg", "milligram", "milligrams", "mgs"]),
            ("g", ["g", "gram", "grams", "gs"]),
            ("kg", ["kg", "kilogram", "kilograms", "kgs"]),
            ("t", ["t", "tonne", "tonnes", "metricton", "metrictons"]),
            ("lb", ["lb", "lbs", "pound", "pounds"]),
            ("oz", ["oz", "ozs", "ounce", "ounces"]),
            ("st", ["st", "stone", "stones"]),
            ("°c", ["c", "°c", "celsius", "centigrade"]),
            ("°f", ["f", "°f", "fahrenheit"]),
            ("k", ["k", "kelvin", "kelvins"]),
            ("s", ["s", "sec", "secs", "second", "seconds"]),
            ("min", ["min", "mins", "mn", "minute", "minutes"]),
            ("h", ["h", "hr", "hrs", "hour", "hours"]),
            ("j", ["j", "jour", "jours", "day", "days"]),
            ("sem", ["sem", "semaine", "semaines", "week", "weeks"])
        ]
        var table: [String: String] = [:]
        for (canonical, names) in groups {
            for name in names { table[name] = canonical }
        }
        return table
    }()

    /// Jeton canonique d'une unité ou d'une devise, nil si inconnu.
    static func canonical(_ rawToken: String) -> String? {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty { return nil }
        switch token {
        case "￥": return "¥"
        case "€", "$", "£", "¥": return token
        default: break
        }
        let lowered = token.lowercased()
        if currencyTokens.contains(lowered) { return lowered }
        return aliases[lowered]
    }

    static func family(of canonical: String) -> String {
        if let unit = units[canonical] { return unit.family }
        return currencyTokens.contains(canonical) ? "currency" : "unknown"
    }

    /// Code de devise (minuscules) d'un jeton de devise : « € » et « eur » → « eur ».
    static func currencyCode(for unit: String) -> String {
        switch unit.lowercased() {
        case "€", "eur": return "eur"
        case "$", "usd": return "usd"
        case "£", "gbp": return "gbp"
        case "¥", "jpy": return "jpy"
        default: return unit.lowercased()
        }
    }

    /// Valeur convertie entre deux unités de la même famille, nil sinon.
    static func convert(_ value: Double, from: String, to: String) -> Double? {
        guard let source = units[from], let target = units[to], source.family == target.family else { return nil }
        if from == to { return value }
        let base = (value + source.offset) * source.toBase
        return base / target.toBase - target.offset
    }

    /// Le carré (2) ou le cube (3) d'une longueur : « m » → « m2 », « cm » → « cm3 ».
    /// nil pour une autre grandeur (« h », « € ») ou si la table n'a pas cette
    /// unité (« km » au cube) : la puissance d'une variable à unité n'a alors pas de résultat.
    static func power(of canonical: String, _ exponent: Int) -> String? {
        guard units[canonical]?.family == "length", exponent == 2 || exponent == 3 else { return nil }
        let candidate = "\(canonical)\(exponent)"
        return units[candidate]?.family == (exponent == 2 ? "area" : "volume") ? candidate : nil
    }

    /// Écriture d'une unité dans un résultat (« °C », « m² », « µg »).
    static func display(_ canonical: String) -> String {
        switch canonical {
        case "°c": return "°C"
        case "°f": return "°F"
        case "k": return "K"
        case "mm2": return "mm²"
        case "cm2": return "cm²"
        case "m2": return "m²"
        case "km2": return "km²"
        case "ft2": return "ft²"
        case "in2": return "in²"
        case "yd2": return "yd²"
        case "mi2": return "mi²"
        case "m3": return "m³"
        case "cm3": return "cm³"
        case "mm3": return "mm³"
        case "in3": return "in³"
        case "ft3": return "ft³"
        case "yd3": return "yd³"
        default: return canonical
        }
    }
}
