package be.cobaltfilms.alphanote.domain

/**
 * Conversion d'unités et de devises. Port de Evaluation/Converter.swift et de
 * UnitCatalog.swift : mêmes unités, mêmes facteurs, mêmes noms, mêmes textes
 * (cas communs : docs/vectors/math-notes.json).
 * Synchrone : les devises lisent le cache de [CurrencyRateService] et
 * ne rendent rien tant que le taux n'est pas chargé.
 *
 * Exemples : "12 km to mi", "100 USD to EUR", "30°C to °F", "2 h to min"
 */
class Converter(private val rateService: CurrencyRateService = CurrencyRateService.shared) {

    /** Une unité : famille, facteur vers la base, décalage (température). */
    data class UnitDef(val canonical: String, val family: String, val toBase: Double, val offset: Double = 0.0)

    /**
     * Résultat d'une conversion : le texte écrit dans la note, et la valeur en
     * pleine précision (une variable définie par une conversion garde ses
     * décimales, pas seulement les quatre affichées).
     */
    data class Conversion(val display: String, val value: Double, val unit: String?)

    sealed class Attempt {
        data class Converted(val conversion: Conversion) : Attempt()
        /** Paire de devises reconnue, taux pas encore chargé. */
        data object WaitingForRate : Attempt()
        /** Paire de devises reconnue, que les fournisseurs ne cotent pas. */
        data object RateUnavailable : Attempt()
        data object None : Attempt()
    }

    fun convert(expression: String): String? = (attempt(expression) as? Attempt.Converted)?.conversion?.display

    /** [style] : écriture du nombre du résultat (point par défaut, virgule pour une langue à virgule). */
    fun attempt(expression: String, style: NumberStyle = NumberStyle.DOT): Attempt {
        val cleaned = NumberText.normalizeGrouping(expression).trim().trim { it == '=' }.trim()
        val (left, right) = splitConversion(cleaned) ?: return Attempt.None
        val parse = parseLeftHandValue(left) ?: return Attempt.None
        val toRaw = normalizeToken(right)

        convertUnit(parse.value, parse.unit, toRaw, style)?.let { return Attempt.Converted(it) }
        return convertCurrency(parse.value, parse.currency, toRaw, style)
    }

    /** Convertit une valeur entre deux unités de la même famille, ou null. */
    fun convertValue(value: Double, fromToken: String, toToken: String): Double? {
        val from = unitDefinition(fromToken) ?: return null
        val to = unitDefinition(toToken) ?: return null
        return convertBetween(value, from, to)
    }

    fun unitDefinition(token: String): UnitDef? {
        val canonical = canonicalUnitToken(token) ?: return null
        return UNITS[canonical]
    }

    // ---- Parsing ----

    private data class ParseValue(val value: Double, val unit: String, val currency: String)

    /**
     * Coupe au DERNIER « to / in / en » dont la partie droite est une unité ou
     * une devise connue : « 10 in to cm » se lit 10 pouces en cm, pas « 10 »
     * puis « to cm ». Null si aucune coupure ne mène à une unité. (Le blanc qui
     * suit le mot n'est pas consommé : « in to » reste lisible.)
     */
    fun splitConversion(expression: String): Pair<String, String>? {
        for (match in SEPARATOR.findAll(expression).toList().asReversed()) {
            val left = expression.substring(0, match.range.first).trim()
            val right = expression.substring(match.range.last + 1).trim()
            if (left.isEmpty() || right.isEmpty() || !isConversionTarget(right)) continue
            return left to right
        }
        return null
    }

    private fun isConversionTarget(right: String): Boolean {
        val token = normalizeToken(right)
        if (canonicalUnitToken(token) != null) return true
        return currencyFromSymbol(token).isNotEmpty() || isCurrencyCode(token.uppercase())
    }

    private fun isCurrencyCode(code: String): Boolean = code.length == 3 && code in CurrencyRateService.KNOWN_CODES

    private fun parseLeftHandValue(left: String): ParseValue? {
        val numberMatch = LEADING_NUMBER.find(left) ?: return null
        val value = numberMatch.value.replace(",", ".").toDoubleOrNull() ?: return null
        val before = left.substring(0, numberMatch.range.first).trim()
        val after = left.substring(numberMatch.range.last + 1).trim()

        val symbolCurrency = currencyFromSymbol(before.ifEmpty { after })
        val fromCurrency = symbolCurrency.ifEmpty { normalizeCurrency(before.ifEmpty { after }) }
        val fromUnitRaw = normalizeToken(after.ifEmpty { before })
        return ParseValue(value, fromUnitRaw, fromCurrency)
    }

    // ---- Unités ----

    private fun convertUnit(value: Double, from: String, to: String, style: NumberStyle): Conversion? {
        val toDef = unitDefinition(to) ?: return null
        val converted = convertValue(value, from, to) ?: return null
        if (!converted.isFinite()) return null
        val label = if (toDef.family == "temperature") displayUnit(toDef.canonical) else to
        return Conversion("${NumberText.format(converted, style)} $label", converted, toDef.canonical)
    }

    // ---- Devises ----

    private fun convertCurrency(value: Double, from: String, to: String, style: NumberStyle): Attempt {
        val fromCode = from.uppercase()
        val symbolTarget = currencyFromSymbol(to)
        val toCode = symbolTarget.ifEmpty { to.uppercase() }
        if (!isCurrencyCode(fromCode) || !isCurrencyCode(toCode)) return Attempt.None

        val rate = when {
            fromCode == toCode -> 1.0
            else -> rateService.rate(fromCode, toCode)
                ?: return if (rateService.isUnavailable(fromCode, toCode)) Attempt.RateUnavailable else Attempt.WaitingForRate
        }
        val result = value * rate
        if (!result.isFinite()) return Attempt.None
        return Attempt.Converted(Conversion("${NumberText.format(result, style)} $toCode", result, canonicalUnitToken(toCode)))
    }

    // ---- Helpers ----

    private fun currencyFromSymbol(token: String): String = when (token.trim()) {
        "$" -> "USD"
        "€" -> "EUR"
        "£" -> "GBP"
        "¥", "￥" -> "JPY"
        else -> ""
    }

    private fun normalizeCurrency(token: String): String {
        val value = token.trim().uppercase()
        return if (value.length == 3 && value.all { it.isLetter() }) value else ""
    }

    private fun normalizeToken(token: String): String = token.lowercase().trim().replace(" ", "")

    companion object {
        /** Séparateur « to / in / en » ; le blanc qui suit reste à lire (voir [splitConversion]). */
        private val SEPARATOR = Regex("(?i)[\\t\\n\\f\\r\\p{Z}]+(to|in|en)(?=[\\t\\n\\f\\r\\p{Z}])")
        private val LEADING_NUMBER = Regex("[-+]?${NumberText.NUMBER_PATTERN}")

        fun formatNumber(value: Double): String = NumberText.format(value)

        private val CURRENCY_QUESTION = Regex(
            "^([$€£¥]?)[\\t\\n\\f\\r\\p{Z}]*[-+]?[0-9]+(?:[.,][0-9]+)?[\\t\\n\\f\\r\\p{Z}]*([A-Za-z]{3}|[$€£¥])?" +
                "[\\t\\n\\f\\r\\p{Z}]+(?:to|in|en)[\\t\\n\\f\\r\\p{Z}]+([A-Za-z]{3}|[$€£¥])[\\t\\n\\f\\r\\p{Z}]*=?$",
            RegexOption.IGNORE_CASE
        )

        /**
         * « 100 USD to EUR », « $100 en eur », « 50 € to usd » : une conversion de devises, même
         * sans taux en cache (la note affiche le résultat dès que les taux arrivent). Un mot de
         * trois lettres qui n'est pas une devise (« abc ») n'en est pas une. Comme Swift
         * (AIStore.looksLikeCurrencyConversion ; cas communs : docs/vectors/math-notes.json).
         */
        fun looksLikeCurrencyConversion(question: String): Boolean {
            val match = CURRENCY_QUESTION.find(question.trim { it.isWhitespace() || it == '\u00A0' || it == '\u2009' || it == '\u202F' }) ?: return false
            fun isCurrency(token: String) = token.length == 1 || token.uppercase() in CurrencyRateService.KNOWN_CODES
            val leading = match.groupValues[1]
            val trailing = match.groupValues[2]
            val target = match.groupValues[3]
            if (!isCurrency(target)) return false
            return leading.isNotEmpty() || (trailing.isNotEmpty() && isCurrency(trailing))
        }

        /** Jeton canonique d'une unité (ou devise), null si inconnu. */
        fun canonicalUnitToken(rawToken: String): String? {
            val token = rawToken.trim()
            if (token.isEmpty()) return null
            when (token) {
                "￥" -> return "¥"
                "€", "$", "£", "¥" -> return token
            }
            val lowered = token.lowercase()
            if (lowered in CURRENCY_TOKENS) return lowered
            return ALIASES[lowered]
        }

        fun unitFamily(canonical: String): String = UNITS[canonical]?.family
            ?: if (canonical in CURRENCY_TOKENS) "currency" else "unknown"

        fun currencyCode(unit: String): String = when (unit.lowercase()) {
            "€", "eur" -> "eur"
            "$", "usd" -> "usd"
            "£", "gbp" -> "gbp"
            "¥", "jpy" -> "jpy"
            else -> unit.lowercase()
        }

        /**
         * Valeur convertie entre deux unités données par leur jeton CANONIQUE (« m2 », « cm3 », « °c »),
         * null si l'une est inconnue ou si les familles diffèrent. [convertValue] lit des noms écrits
         * (« m² », « sqm ») : « m2 » n'en est pas un, et les unités d'aire et de volume s'y perdaient.
         * Équivalent de `UnitCatalog.convert` sur Mac et iOS.
         */
        fun convertCanonical(value: Double, from: String, to: String): Double? {
            val source = UNITS[from] ?: return null
            val target = UNITS[to] ?: return null
            return convertBetween(value, source, target)
        }

        /** Valeur convertie entre deux unités de la même famille, null sinon. */
        fun convertBetween(value: Double, from: UnitDef, to: UnitDef): Double? {
            if (from.family != to.family) return null
            if (from.canonical == to.canonical) return value
            val base = (value + from.offset) * from.toBase
            return base / to.toBase - to.offset
        }

        /**
         * Le carré (2) ou le cube (3) d'une longueur : « m » → « m2 », « cm » → « cm3 ». null pour une
         * autre grandeur (« h », « € ») ou si la table n'a pas cette unité (« km » au cube) : la puissance
         * d'une variable à unité n'a alors pas de résultat. Équivalent de `UnitCatalog.power`.
         */
        fun powerOfUnit(canonical: String, exponent: Int): String? {
            if (UNITS[canonical]?.family != "length" || (exponent != 2 && exponent != 3)) return null
            val candidate = "$canonical$exponent"
            return if (UNITS[candidate]?.family == (if (exponent == 2) "area" else "volume")) candidate else null
        }

        /** Écriture d'une unité dans un résultat (« °C », « m² », « µg »). */
        fun displayUnit(canonical: String): String = when (canonical) {
            "°c" -> "°C"
            "°f" -> "°F"
            "k" -> "K"
            "mm2" -> "mm²"
            "cm2" -> "cm²"
            "m2" -> "m²"
            "km2" -> "km²"
            "ft2" -> "ft²"
            "in2" -> "in²"
            "yd2" -> "yd²"
            "mi2" -> "mi²"
            "m3" -> "m³"
            "cm3" -> "cm³"
            "mm3" -> "mm³"
            "in3" -> "in³"
            "ft3" -> "ft³"
            "yd3" -> "yd³"
            else -> canonical
        }

        private val CURRENCY_TOKENS = setOf("$", "€", "£", "¥", "usd", "eur", "gbp", "jpy", "chf", "cad")

        private fun u(c: String, family: String, toBase: Double, offset: Double = 0.0) = c to UnitDef(c, family, toBase, offset)

        /**
         * Bases : m, m², L, kg, kelvin (avec décalage), s. Mêmes facteurs que
         * UnitCatalog.swift. La tasse est la tasse américaine (1/16 de gallon US,
         * 236,5882365 ml), comme le gallon, le quart et la pinte.
         */
        val UNITS: Map<String, UnitDef> = mapOf(
            u("mm", "length", 0.001), u("cm", "length", 0.01), u("m", "length", 1.0), u("km", "length", 1000.0),
            u("in", "length", 0.0254), u("ft", "length", 0.3048), u("yd", "length", 0.9144), u("mi", "length", 1609.344),
            u("mm2", "area", 1e-6), u("cm2", "area", 1e-4), u("m2", "area", 1.0), u("km2", "area", 1e6),
            u("ft2", "area", 0.09290304), u("in2", "area", 0.00064516), u("yd2", "area", 0.83612736),
            u("mi2", "area", 2_589_988.110336), u("ha", "area", 10_000.0), u("acre", "area", 4046.8564224), u("are", "area", 100.0),
            u("ml", "volume", 0.001), u("cl", "volume", 0.01), u("l", "volume", 1.0),
            u("m3", "volume", 1000.0), u("cm3", "volume", 0.001), u("mm3", "volume", 1e-6),
            u("in3", "volume", 0.016387064), u("ft3", "volume", 28.316846592), u("yd3", "volume", 764.554857984),
            u("gal", "volume", 3.785411784), u("qt", "volume", 0.946352946), u("pt", "volume", 0.473176473),
            u("cup", "volume", 0.2365882365), u("floz", "volume", 0.0295735295625),
            u("tbsp", "volume", 0.01478676478125), u("tsp", "volume", 0.00492892159375),
            u("µg", "mass", 1e-9), u("mg", "mass", 1e-6), u("g", "mass", 0.001), u("kg", "mass", 1.0), u("t", "mass", 1000.0),
            u("lb", "mass", 0.45359237), u("oz", "mass", 0.028349523125), u("st", "mass", 6.35029318),
            // Température : base kelvin. (v + offset) * toBase = K.
            u("°c", "temperature", 1.0, 273.15), u("°f", "temperature", 5.0 / 9.0, 459.67), u("k", "temperature", 1.0, 0.0),
            u("s", "duration", 1.0), u("min", "duration", 60.0), u("h", "duration", 3600.0),
            u("j", "duration", 86400.0), u("sem", "duration", 604_800.0)
        )

        /** Noms acceptés (minuscules) → unité canonique. */
        private val ALIASES: Map<String, String> = buildMap {
            val groups = listOf(
                "mm" to listOf("mm", "millimeter", "millimetre", "millimeters", "millimetres"),
                "cm" to listOf("cm", "centimeter", "centimetre", "centimeters", "centimetres"),
                "m" to listOf("m", "meter", "metre", "meters", "metres"),
                "km" to listOf("km", "kilometer", "kilometre", "kilometers", "kilometres"),
                "in" to listOf("in", "inch", "inches", "\"", "″"),
                "ft" to listOf("ft", "foot", "feet", "'", "′"),
                "yd" to listOf("yd", "yard", "yards"),
                "mi" to listOf("mi", "mile", "miles"),
                "mm2" to listOf("mm²", "sqmm", "squaremillimeter", "squaremillimeters", "squaremm"),
                "cm2" to listOf("cm²", "sqcm", "squarecentimeter", "squarecentimeters", "squarecm"),
                "m2" to listOf("m²", "sqm", "sqmeter", "sqmeters", "squaremeter", "squaremeters", "squarem"),
                "km2" to listOf("km²", "sqkm", "squarekilometer", "squarekilometers", "squarekm"),
                "ft2" to listOf("ft²", "sqft", "squarefoot", "squarefeet", "squareft"),
                "in2" to listOf("in²", "sqin", "squareinch", "squareinches", "squarein"),
                "yd2" to listOf("yd²", "sqyd", "squareyard", "squareyards", "squareyd"),
                "mi2" to listOf("mi²", "sqmi", "squaremile", "squaremiles", "squaremi"),
                "ha" to listOf("ha", "hectare", "hectares"),
                "acre" to listOf("acre", "acres"),
                "are" to listOf("are", "ares"),
                "ml" to listOf("ml", "milliliter", "millilitre", "milliliters", "millilitres"),
                "cl" to listOf("cl", "centiliter", "centilitre", "centiliters", "centilitres"),
                "l" to listOf("l", "liter", "litre", "liters", "litres"),
                "m3" to listOf("m³", "cubicmeter", "cubicmeters"),
                "cm3" to listOf("cm³", "cc", "cubiccentimeter", "cubiccentimeters"),
                "mm3" to listOf("mm³", "cubicmillimeter", "cubicmillimeters"),
                "in3" to listOf("in³", "cubicinch", "cubicinches"),
                "ft3" to listOf("ft³", "cubicfoot", "cubicfeet"),
                "yd3" to listOf("yd³", "cubicyard", "cubicyards"),
                "gal" to listOf("gal", "gallon", "gallons"),
                "qt" to listOf("qt", "quart", "quarts"),
                "pt" to listOf("pt", "pint", "pints"),
                "cup" to listOf("cup", "cups"),
                "floz" to listOf("floz", "flozs", "fluidounce", "fluidounces"),
                "tbsp" to listOf("tbsp", "tablespoon", "tablespoons"),
                "tsp" to listOf("tsp", "teaspoon", "teaspoons"),
                "µg" to listOf("µg", "μg", "ug", "mcg", "microgram", "micrograms"),
                "mg" to listOf("mg", "milligram", "milligrams", "mgs"),
                "g" to listOf("g", "gram", "grams", "gs"),
                "kg" to listOf("kg", "kilogram", "kilograms", "kgs"),
                "t" to listOf("t", "tonne", "tonnes", "metricton", "metrictons"),
                "lb" to listOf("lb", "lbs", "pound", "pounds"),
                "oz" to listOf("oz", "ozs", "ounce", "ounces"),
                "st" to listOf("st", "stone", "stones"),
                "°c" to listOf("c", "°c", "celsius", "centigrade"),
                "°f" to listOf("f", "°f", "fahrenheit"),
                "k" to listOf("k", "kelvin", "kelvins"),
                "s" to listOf("s", "sec", "secs", "second", "seconds"),
                "min" to listOf("min", "mins", "mn", "minute", "minutes"),
                "h" to listOf("h", "hr", "hrs", "hour", "hours"),
                "j" to listOf("j", "jour", "jours", "day", "days"),
                "sem" to listOf("sem", "semaine", "semaines", "week", "weeks")
            )
            for ((canonical, names) in groups) for (name in names) put(name, canonical)
        }
    }
}
