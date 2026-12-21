package be.cobaltfilms.alphanote.domain

import be.cobaltfilms.alphanote.model.Note

/**
 * Évalue une note en mode `math` ligne par ligne : variables (`nom: expr`),
 * résultats inline (`expr =`), unités et devises, pourcentages relatifs.
 * Port de Evaluation/MathDocumentEvaluator.swift — logique pure, testable ;
 * mêmes textes sur les deux plateformes (cas communs : docs/vectors/math-notes.json).
 */
class MathDocumentEvaluator(
    private val converter: Converter = Converter(),
    /** « Aujourd'hui » (null : la date du jour, lue une fois par passage) ; fixé par les tests. */
    private val today: QuantityCalculator.Day? = null,
    /** L'écriture des nombres (null : la langue du système) ; fixée par les tests. */
    private val numberStyle: NumberStyle? = null
) {
    /** Le moteur des grandeurs d'un passage : une date du jour, une écriture des nombres. */
    private fun quantityCalculator(): QuantityCalculator =
        QuantityCalculator(today ?: QuantityCalculator.Day.current(), numberStyle ?: NumberStyle.system())


    data class LineOutcome(val index: Int, val original: String, val transformed: String) {
        val changed: Boolean get() = original != transformed
    }

    data class Assignment(val name: String, val expression: String, val showsResult: Boolean)

    data class Result(val display: String, val numericValue: Double?, val unitHint: String?, val isError: Boolean = false)

    private val evaluator = MathEvaluator()

    fun evaluate(content: String): List<LineOutcome> {
        val lines = lines(content)
        val variables = mutableMapOf<String, Double>()
        val variableUnits = mutableMapOf<String, String>()
        val percentVariables = mutableSetOf<String>()
        val ratioVariables = mutableSetOf<String>()
        // Noms définis par une ligne « nom = valeur » (pas « nom: valeur ») : une ligne
        // « nom = autre valeur » plus bas les redéfinit au lieu de réafficher l'ancienne.
        val equalDefined = mutableSetOf<String>()
        val outcomes = mutableListOf<LineOutcome>()
        val quantities = quantityCalculator()

        fun calc(expression: String, forcePercentOutput: Boolean = false): Result? =
            evaluateExpression(expression, variables, variableUnits, percentVariables, forcePercentOutput, quantities)

        fun define(name: String, expression: String, result: Result, byEquals: Boolean = false) {
            val numeric = result.numericValue ?: return
            val key = name.lowercase()
            variables[key] = numeric
            if (byEquals) equalDefined.add(key) else equalDefined.remove(key)
            // Pourcentage seulement s'il est écrit comme tel (« 15% »), pas quand le « % »
            // est déjà appliqué (« 200 - 15% » est un montant).
            if (isPercentDefinition(expression, percentVariables)) percentVariables.add(key) else percentVariables.remove(key)
            // Rapport de deux grandeurs de même nature : affiché en %, mais utilisé comme un nombre.
            if (shouldTreatAsUnitlessRatio(expression, variableUnits)) ratioVariables.add(key) else ratioVariables.remove(key)
            val hint = result.unitHint
            if (hint != null) variableUnits[key] = hint else variableUnits.remove(key)
        }

        lines.forEachIndexed { index, line ->
            val trimmed = line.trim()
            if (trimmed.isEmpty() || trimmed.startsWith("//") || (index == 0 && isMathHeader(trimmed))) {
                outcomes.add(LineOutcome(index, line, line)); return@forEachIndexed
            }

            val assignment = parseVariableAssignment(line)
            if (assignment != null) {
                val result = calc(assignment.expression)
                if (result != null) define(assignment.name, assignment.expression, result)

                // « nom: expr = » affiche aussi le résultat, ou vide un résultat devenu faux
                // (expression inévaluable), comme une ligne « expr = » : seulement si ce qui suit
                // le « = » ressemble à un résultat et que l'expression ressemble à un calcul.
                // « rdv: lundi = 14h » reste tel quel.
                if (assignment.showsResult) {
                    val equalAt = line.indexOf('=')
                    val prefix = line.substring(0, equalAt).trim()
                    val tail = line.substring(equalAt + 1)
                    val transformed = when {
                        result != null -> if (sameResult(tail, result.display)) line else "$prefix = ${result.display}"
                        looksLikeResult(tail, assignment.expression) && looksComputable(assignment.expression, variables, variableUnits) -> "$prefix ="
                        else -> line
                    }
                    outcomes.add(LineOutcome(index, line, transformed))
                } else {
                    outcomes.add(LineOutcome(index, line, line))
                }
                return@forEachIndexed
            }

            val equalIndex = line.indexOf('=')
            if (equalIndex >= 0) {
                val lhs = line.substring(0, equalIndex).trim()
                if (lhs.isEmpty()) { outcomes.add(LineOutcome(index, line, line)); return@forEachIndexed }
                val tail = line.substring(equalIndex + 1)

                val key = lhs.lowercase()
                val tailValue = if (isVariableName(lhs)) calc(tail) else null
                val tailDefinition = if (tailValue?.numericValue != null) tailValue else null
                val current = calc(lhs, percentVariables.contains(key) || ratioVariables.contains(key))
                // « x = 7 » après « x = 5 » (ou « pi = 3 ») : une nouvelle définition, le nombre tapé
                // reste. Sauf si ce qui suit le « = » est justement ce que la note écrirait
                // (« tiers = 0.3333 » après « tiers = 1/3 ») : c'est un résultat, pas une valeur
                // arrondie à reprendre pour la suite.
                val redefinable = key in equalDefined || (key !in variables && MathEvaluator.isConstant(key))
                if (tailDefinition != null && redefinable && !sameResult(tail, current?.display)) {
                    define(lhs, tail, tailDefinition, byEquals = true)
                    outcomes.add(LineOutcome(index, line, line))
                    return@forEachIndexed
                }
                when {
                    // Le résultat déjà écrit dans l'autre écriture (« 148.5 Go » reçu d'un appareil
                    // en anglais) reste tel quel : pas de va-et-vient.
                    current != null ->
                        outcomes.add(LineOutcome(index, line, if (sameResult(tail, current.display)) line else "$lhs = ${current.display}"))
                    tailDefinition != null -> {
                        // « x = 5 », « Réunion = 14h » : une définition, pas un résultat périmé.
                        define(lhs, tail, tailDefinition, byEquals = true)
                        outcomes.add(LineOutcome(index, line, line))
                    }
                    // Expression devenue inévaluable : on vide le résultat qu'elle avait.
                    looksLikeResult(tail, lhs) -> outcomes.add(LineOutcome(index, line, "$lhs ="))
                    // Texte écrit à la main après « = » : jamais effacé.
                    else -> outcomes.add(LineOutcome(index, line, line))
                }
                return@forEachIndexed
            }

            outcomes.add(LineOutcome(index, line, line))
        }
        return outcomes
    }

    fun transformed(content: String): String = evaluate(content).joinToString("\n") { it.transformed }

    /** Noms de variables définis dans la note (pour la coloration). */
    fun variableNames(content: String): Set<String> {
        val names = mutableSetOf<String>()
        lines(content).forEachIndexed { index, line ->
            if (index == 0 && isMathHeader(line.trim())) return@forEachIndexed
            parseVariableAssignment(line)?.let { names.add(it.name) }
        }
        return names
    }

    // ---- Évaluation d'une expression ----

    fun evaluateExpression(
        expression: String,
        variables: Map<String, Double> = emptyMap(),
        variableUnits: Map<String, String> = emptyMap(),
        percentVariables: Set<String> = emptySet(),
        forcePercentOutput: Boolean = false,
        given: QuantityCalculator? = null
    ): Result? {
        val quantities = given ?: quantityCalculator()
        val style = quantities.style
        val grouped = NumberText.normalizeGrouping(expression)
        val expanded = expandRelativePercentVariables(grouped, percentVariables)
        // « tva », « ht », « ttc » sont les mots d'une phrase de TVA, jamais des variables :
        // « ht: 50 » ne change pas « 100 HT en TTC ». « tva: 6% » puis « TVA sur 250 » garde
        // la variable (un taux, comme « tva of 200 »).
        var usable = variables
        if (variables.keys.any { it in VAT_WORDS }) {
            val kind = QuantityCalculator.vatPhrase(expanded)
            if (kind != null) {
                usable = variables.filterKeys { key ->
                    key !in VAT_WORDS || (kind == QuantityCalculator.Companion.VatPhrase.ON && (key == "tva" || key == "vat"))
                }
            }
        }
        // null : une variable à unité élevée à une puissance sans unité correspondante (« km » au cube).
        val substituted = substituteVariables(expanded, usable, variableUnits) ?: return null
        // « 50 dm² » : un mot à exposant collé à un nombre est une unité, pas un mot à ignorer ;
        // inconnue, elle tomberait en silence (« 2 m² + 50 dm² = 52 m² »).
        if (hasUnknownPoweredUnit(substituted)) return null

        // TVA, dates, tailles, débits, images et timecode : un moteur à dimensions
        // (QuantityCalculator). Il ne prend que les lignes qu'il reconnaît en entier.
        quantities.evaluate(substituted)?.let { result ->
            return if (forcePercentOutput && !result.isError && result.unitHint == null) {
                Result("${NumberText.format((result.numericValue ?: 0.0) * 100, style)}%", result.numericValue, null)
            } else {
                result
            }
        }

        // Les variables ont leur unité dans le texte (« 5 km ») : conversion, somme de
        // longueurs de natures différentes… tout passe par le même chemin.
        when (val attempt = converter.attempt(substituted, style)) {
            is Converter.Attempt.Converted ->
                return Result(attempt.conversion.display, attempt.conversion.value, attempt.conversion.unit)
            // Taux pas encore chargé : on affiche une attente plutôt qu'un résultat faux.
            Converter.Attempt.WaitingForRate -> return Result("…", null, null)
            Converter.Attempt.RateUnavailable -> return Result("⚠︎ taux indisponible", null, null, isError = true)
            Converter.Attempt.None -> Unit
        }

        // « 10 km + 5 km to mi » : le calcul d'abord, puis la conversion du total.
        val split = converter.splitConversion(substituted.trim())
        if (split != null) {
            val left = evaluateArithmetic(split.first, grouped, variableUnits, forcePercentOutput = false, style = style)
            if (left != null) {
                if (left.isError) return left
                val value = left.numericValue
                val unit = left.unitHint
                if (value != null && unit != null) {
                    val literal = "${NumberText.plain(value)} ${Converter.displayUnit(unit)} to ${split.second}"
                    return when (val attempt = converter.attempt(literal, style)) {
                        is Converter.Attempt.Converted ->
                            Result(attempt.conversion.display, attempt.conversion.value, attempt.conversion.unit)
                        Converter.Attempt.WaitingForRate -> Result("…", null, null)
                        Converter.Attempt.RateUnavailable -> Result("⚠︎ taux indisponible", null, null, isError = true)
                        Converter.Attempt.None -> Result("⚠︎ unités incompatibles", null, null, isError = true)
                    }
                }
                // Rien à convertir : pas d'unité au départ (« 5 to cm », « x to cm » avec x sans
                // unité, « 5 pommes to cm ») ou une unité inconnue (« 5 dm to cm »). Pas de
                // résultat, plutôt que le nombre recopié comme s'il était converti.
                if (value != null && unit == null) return null
            }
        }

        return evaluateArithmetic(substituted, grouped, variableUnits, forcePercentOutput, style)
    }

    /** Le calcul lui-même : unités et devises ramenées à une seule, puis évaluation. */
    private fun evaluateArithmetic(
        substituted: String,
        original: String,
        variableUnits: Map<String, String>,
        forcePercentOutput: Boolean,
        style: NumberStyle
    ): Result? {
        val hints = detectExplicitUnitHints(substituted)
        // L'unité écrite dans la ligne l'emporte sur celle d'une variable ;
        // sinon la première qui apparaît (jamais l'ordre d'une table).
        val typed = detectExplicitUnitHints(original)
        val preferred = typed.firstOrNull { it in hints } ?: hints.firstOrNull()

        val target: String?
        if (hints.isEmpty()) {
            target = null
        } else if (areCompatible(hints)) {
            target = preferred
        } else {
            // Nature différente : refusé entre termes d'une somme (« 3 km + 2 l »), permis
            // dans un produit ou un quotient (« 8 h * 25 € », « 100 km / 2 h »).
            val kinds = mutableSetOf<String>()
            for (term in splitTopLevelAddSub(substituted).first) {
                val termHints = detectExplicitUnitHints(term)
                if (termHints.isNotEmpty() && areCompatible(termHints)) kinds.add(kind(termHints.first()))
            }
            if (kinds.size > 1) return Result("⚠︎ unités incompatibles", null, null, isError = true)
            // Une seule devise dans le produit : le résultat est dans cette devise.
            val currencies = hints.filter { Converter.unitFamily(it) == "currency" }
            target = if (currencies.map { Converter.currencyCode(it) }.toSet().size == 1) currencies.first() else null
        }

        var label = target
        if (shouldTreatAsUnitlessRatio(original, variableUnits)) label = null

        val normalized = normalizeUnitLiterals(substituted, target)
        val value = evaluator.evaluate(sanitize(normalized)) ?: return null
        val display = if (forcePercentOutput) "${NumberText.format(value * 100, style)}%" else formatWithUnit(value, label, style)
        return Result(display, value, label)
    }

    /** Mêmes unités : une seule famille connue (et une seule devise). */
    private fun areCompatible(hints: List<String>): Boolean {
        val families = hints.map { Converter.unitFamily(it) }.toSet()
        if (families.size != 1 || families.first() == "unknown") return false
        if (families.first() == "currency") return hints.map { Converter.currencyCode(it) }.toSet().size == 1
        return true
    }

    private fun kind(hint: String): String {
        val family = Converter.unitFamily(hint)
        return if (family == "currency") "currency:${Converter.currencyCode(hint)}" else family
    }

    // ---- Variables ----

    /**
     * Remplace chaque variable par sa valeur, d'un seul passage (une valeur substituée
     * n'est jamais relue comme un nom), plus long nom d'abord : « prix ht » avant
     * « prix ». Un nombre décimal, jamais « 1.2E7 » ; avec son unité s'il en a une
     * (« 5 km »), entre parenthèses s'il est négatif. Une variable à unité élevée au
     * carré ou au cube (« côté² », « d^3 ») est calculée ici : « 4 m » puis « ² » donnerait
     * 4 m², pas 16 m². null quand la puissance n'a pas d'unité (« km » au cube, une devise,
     * une autre puissance).
     */
    private fun substituteVariables(expression: String, variables: Map<String, Double>, variableUnits: Map<String, String>): String? {
        if (variables.isEmpty()) return expression
        val names = variables.keys.sortedWith(compareByDescending<String> { it.length }.thenBy { it })
        val output = StringBuilder()
        var index = 0
        fun isWordCharacter(ch: Char) = ch.isLetter() || ch.isDigit() || ch == '_'

        while (index < expression.length) {
            var replaced = false
            if (index == 0 || !isWordCharacter(expression[index - 1])) {
                for (name in names) {
                    val end = index + name.length
                    if (end > expression.length) continue
                    if (expression.substring(index, end).lowercase() != name) continue
                    if (end < expression.length && isWordCharacter(expression[end])) continue
                    val value = variables[name] ?: continue
                    // « m: 5 » puis « 3 m to cm » : après un nombre, « m » est l'unité ;
                    // « c: 5 » puis « 30 °C » : après le degré aussi.
                    if (Converter.canonicalUnitToken(name) != null && followsNumber(expression, index)) continue
                    val unit = variableUnits[name]
                    val power = if (unit.isNullOrEmpty()) null else powerSuffix(expression, end)
                    if (power != null) {
                        val exponent = power.first ?: return null
                        val powered = Converter.powerOfUnit(unit!!, exponent) ?: return null
                        output.append(literal(if (exponent == 2) value * value else value * value * value, powered))
                        index = power.second
                    } else {
                        output.append(literal(value, unit))
                        index = end
                    }
                    replaced = true
                    break
                }
            }
            if (!replaced) {
                output.append(expression[index])
                index++
            }
        }
        return output.toString()
    }

    /**
     * Une puissance écrite juste après un nom : « ² », « ³ », « ^2 », « ^ 3 ». Le premier élément
     * est l'exposant, null quand ce n'est ni 2 ni 3 (« ^4 », « ^(2) », « ^-1 ») ; le second, la
     * fin du texte lu. null s'il n'y a pas de puissance.
     */
    private fun powerSuffix(text: String, start: Int): Pair<Int?, Int>? {
        val power = singlePowerSuffix(text, start) ?: return null
        // Une deuxième puissance de suite (« d²² », « d^2^2 ») n'a pas d'unité non plus.
        if (power.first != null && singlePowerSuffix(text, power.second) != null) return null to power.second
        return power
    }

    private fun singlePowerSuffix(text: String, start: Int): Pair<Int?, Int>? {
        if (start >= text.length) return null
        if (text[start] == '²') return 2 to start + 1
        if (text[start] == '³') return 3 to start + 1
        var cursor = start
        while (cursor < text.length && text[cursor].isWhitespace()) cursor++
        if (cursor >= text.length || text[cursor] != '^') return null
        cursor++
        while (cursor < text.length && text[cursor].isWhitespace()) cursor++
        val digitsStart = cursor
        while (cursor < text.length && text[cursor] in '0'..'9') cursor++
        val digits = text.substring(digitsStart, cursor)
        // « ^2,5 » ou « ^2.5 » : une autre puissance, pas le carré.
        val decimal = cursor + 1 < text.length && (text[cursor] == '.' || text[cursor] == ',') && text[cursor + 1] in '0'..'9'
        if ((digits != "2" && digits != "3") || decimal) return null to cursor
        return (if (digits == "2") 2 else 3) to cursor
    }

    /**
     * Vrai si le texte a la forme d'un calcul : un opérateur, et un chiffre ou le nom d'une
     * variable connue. « a * 2 » ou « prix + b » (prix défini) en ont la forme ; « lundi »,
     * « lundi-mardi » ou « rien » sont des mots, pas un calcul à vider.
     */
    private fun looksComputable(expression: String, variables: Map<String, Double>, variableUnits: Map<String, String>): Boolean {
        if (expression.none { it in "+-*/^%×÷!()" }) return false
        if (expression.any { it in '0'..'9' }) return true
        val substituted = substituteVariables(expression, variables, variableUnits) ?: return true
        return substituted != expression
    }

    private fun followsNumber(text: String, index: Int): Boolean {
        var cursor = index - 1
        while (cursor >= 0 && text[cursor].isWhitespace()) cursor--
        return cursor >= 0 && (text[cursor] in '0'..'9' || text[cursor] == '°')
    }

    private fun literal(value: Double, unit: String?): String {
        val number = NumberText.plain(value)
        if (unit.isNullOrEmpty()) return if (value < 0) "($number)" else number
        val text = if (unit in CURRENCY_SYMBOLS) "$number$unit" else "$number ${Converter.displayUnit(unit)}"
        return if (value < 0) "($text)" else text
    }

    private fun expandRelativePercentVariables(expression: String, percentVariables: Set<String>): String {
        if (percentVariables.isEmpty()) return expression
        val (terms, operators) = splitTopLevelAddSub(expression)
        if (operators.isEmpty()) return expression
        var result = terms[0]
        operators.forEachIndexed { index, op ->
            val rhs = terms[index + 1]
            result = if (isPercentVariableTerm(rhs, percentVariables)) "($result $op ($result * $rhs))" else "($result $op $rhs)"
        }
        return result
    }

    private fun splitTopLevelAddSub(expression: String): Pair<List<String>, List<String>> {
        val terms = mutableListOf<String>()
        val operators = mutableListOf<String>()
        var depth = 0
        val current = StringBuilder()
        var previousNonSpace: Char? = null
        for ((index, char) in expression.withIndex()) {
            if (char == '(') { depth++; current.append(char); previousNonSpace = char; continue }
            if (char == ')') { depth = maxOf(0, depth - 1); current.append(char); previousNonSpace = char; continue }
            if (depth == 0 && (char == '+' || char == '-')) {
                val isUnary = previousNonSpace == null || "(+-*/^".contains(previousNonSpace!!)
                if (!isUnary && !isExponentSign(expression, index)) {
                    terms.add(current.toString().trim()); operators.add(char.toString())
                    current.setLength(0); previousNonSpace = null; continue
                }
            }
            current.append(char)
            if (!char.isWhitespace()) previousNonSpace = char
        }
        terms.add(current.toString().trim())
        return terms to operators
    }

    /** Le signe d'un exposant (« 1e-5 », « 2.5E+3 ») : collé à un « e » qui suit un chiffre, et suivi d'un chiffre. */
    private fun isExponentSign(text: String, index: Int): Boolean {
        fun isDigit(position: Int) = position in text.indices && text[position] in '0'..'9'
        return index >= 2 && (text[index - 1] == 'e' || text[index - 1] == 'E') && isDigit(index - 2) && isDigit(index + 1)
    }

    private fun isPercentVariableTerm(term: String, percentVariables: Set<String>): Boolean {
        var candidate = term.trim()
        while (candidate.startsWith("(") && candidate.endsWith(")") && candidate.length >= 2) {
            candidate = candidate.substring(1, candidate.length - 1).trim()
        }
        // Un nom peut contenir des espaces (« taux tva »).
        if (!VARIABLE_NAME_REGEX.matches(candidate)) return false
        return percentVariables.contains(candidate.lowercase())
    }

    private fun sanitize(expression: String): String = expression
        .replace("€", "").replace("$", "").replace("£", "").replace("¥", "").replace("￥", "")
        .replace(WHITESPACE_RUN, " ").trim()

    // ---- Unités ----

    /** Un nombre suivi d'un mot à exposant (« 50 dm² ») que le catalogue ne connaît pas. « 3² » et « 5 m² » ne comptent pas. */
    private fun hasUnknownPoweredUnit(expression: String): Boolean = UNIT_LITERAL_REGEX.findAll(expression).any { match ->
        val token = match.groupValues[2]
        (token.contains('²') || token.contains('³')) && token.any { it.isLetter() } && Converter.canonicalUnitToken(token) == null
    }

    private fun detectExplicitUnitHints(expression: String): List<String> {
        val hints = mutableListOf<String>()
        for (match in UNIT_LITERAL_REGEX.findAll(expression)) {
            val canonical = Converter.canonicalUnitToken(match.groupValues[2]) ?: continue
            if (canonical !in hints) hints.add(canonical)
        }
        return hints
    }

    private fun variableRegex(name: String): Regex? {
        val trimmed = name.trim()
        if (trimmed.isEmpty()) return null
        return runCatching { Regex("(?<![\\p{L}\\p{Nd}_])${Regex.escape(trimmed)}(?![\\p{L}\\p{Nd}_])", RegexOption.IGNORE_CASE) }.getOrNull()
    }

    private fun shouldTreatAsUnitlessRatio(expression: String, variableUnits: Map<String, String>): Boolean {
        if (!expression.contains("/")) return false
        val matched = mutableListOf<String>()
        for (name in variableUnits.keys.sorted()) {
            val unit = variableUnits[name] ?: continue
            val regex = variableRegex(name) ?: continue
            if (Converter.unitFamily(unit) == "unknown") continue
            repeat(regex.findAll(expression).count()) { matched.add(unit) }
        }
        if (matched.size < 2) return false
        return matched.map { Converter.unitFamily(it) }.toSet().size == 1
    }

    /**
     * Réécrit chaque « nombre unité » dans l'unité cible, en pleine précision (jamais
     * arrondi à 4 décimales avant le calcul). Un « + » collé au nombre (« 100€+50€ »)
     * est l'opérateur : il reste.
     */
    private fun normalizeUnitLiterals(expression: String, targetUnit: String?): String {
        val target = targetUnit ?: return expression
        val targetFamily = Converter.unitFamily(target)
        if (targetFamily == "unknown") return expression
        var result = expression
        for (match in UNIT_LITERAL_REGEX.findAll(expression).toList().asReversed()) {
            val numberText = match.groupValues[1]
            val value = numberText.replace(",", ".").toDoubleOrNull() ?: continue
            val source = Converter.canonicalUnitToken(match.groupValues[2]) ?: continue
            if (Converter.unitFamily(source) != targetFamily) continue
            val converted = if (targetFamily == "currency") {
                if (Converter.currencyCode(source) != Converter.currencyCode(target)) continue
                value
            } else {
                Converter.convertCanonical(value, source, target) ?: continue
            }
            val sign = if (numberText.startsWith("+")) "+" else ""
            result = result.replaceRange(match.range, sign + NumberText.plain(converted))
        }
        return result
    }

    // ---- Format ----

    private fun formatWithUnit(value: Double, unitHint: String?, style: NumberStyle): String {
        val number = NumberText.format(value, style)
        if (unitHint.isNullOrEmpty()) return number
        if (unitHint in CURRENCY_SYMBOLS) return "$number$unitHint"
        return "$number ${Converter.displayUnit(unitHint)}"
    }

    companion object {
        /** Lettres, chiffres décimaux, espaces, _ : « côté² » est le carré de « côté », jamais un nom. */
        private val VARIABLE_NAME_REGEX = Regex("^[\\p{L}_][\\p{L}\\p{Nd}_ ]*$")
        private val CURRENCY_SYMBOLS = setOf("€", "$", "£", "¥")

        /** Les blancs comme les lit Swift (`\s` d'ICU) : l'insécable en fait partie, pas en Java. */
        private val WHITESPACE_RUN = Regex("[\\t\\n\\f\\r\\p{Z}]+")

        /** Un nombre suivi de son unité : « 12,5 km », « 100€ », « 20 °C ». */
        private val UNIT_LITERAL_REGEX = Regex(
            "([-+]?${NumberText.NUMBER_PATTERN})[\\t\\n\\f\\r\\p{Z}]*(€|\\$|£|¥|￥|[A-Za-z°²³µμ]+)"
        )
        private val RESULT_LOOK_REGEX = Regex(
            "^[-+]?[0-9]+(?:[.,][0-9]+)?(?:[eE][-+]?[0-9]+)?[\\t\\n\\f\\r\\p{Z}]*(?:%|[€$£¥]|[A-Za-z°²³µμ\"']{1,12})?$"
        )
        /** « 1 h 23 min 20 s », « 01:32:15:00 », « jeudi 4 février 2027 », « 27,5 Mo/s » (QuantityCalculator). */
        private val DURATION_RESULT_REGEX = Regex("^-?[0-9]+(?:[.,][0-9]+)? (?:j|h|min|s)(?: [0-9]+(?:[.,][0-9]+)? (?:h|min|s))+$")
        private val RATE_RESULT_REGEX = Regex("^[-+]?[0-9]+(?:[.,][0-9]+)?[\\t\\n\\f\\r\\p{Z}]*[A-Za-z]{1,6}/s$")
        /** Un chiffre, un opérateur ou un mot des calculs de grandeurs dans la partie avant « = ». */
        private val LHS_OPERATOR = Regex("[0-9+\\-*/×÷()]")
        private val LHS_KEYWORD = Regex("(?<![a-z])(?:en|in|to|a|fps|ips|timecode|tc|jusqu|dans|entre|between|until|ago|il y a)(?![a-z])")
        private val DIGIT_COMMA_DIGIT = Regex("(?<=[0-9]),(?=[0-9])")
        private val VAT_WORDS = setOf("tva", "ht", "ttc", "htva", "tvac", "tvai", "vat")
        private val TIMECODE_RESULT_REGEX = Regex("^-?[0-9]{2,}:[0-9]{2}:[0-9]{2}:[0-9]{2}$")
        private val DATE_RESULT_REGEX = Regex("^(?:lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche) [0-9]{1,2}(?:er)? \\p{L}+ [0-9]{4}$")
        private val TIME_AFTER_COLON = Regex("^[0-9]{2}:[0-9]{2}")
        private val PERCENT_DEFINITION_REGEX = Regex("^[-+]?[0-9]+(?:[.,][0-9]+)?[\\t\\n\\f\\r\\p{Z}]*%$")

        /** Les lignes de la note, coupées à chaque `\n`, `\r`, U+2028… (« \r\n » compte pour deux coupures). */
        private val LINE_BREAK = Regex("[\\u000A-\\u000D\\u0085\\u2028\\u2029]")

        /**
         * Les lignes de la note, coupées comme le fait Swift (`CharacterSet.newlines`) :
         * `MathInlineApplier` repère les lignes dans le texte avec cette même coupure,
         * jamais avec une autre.
         */
        fun lines(content: String): List<String> = content.split(LINE_BREAK)

        fun isMathHeader(line: String): Boolean {
            val lower = line.lowercase()
            return lower == "math" || lower.startsWith("math:")
        }

        fun isModeKeyword(name: String): Boolean = Note.knownKeywords.contains(name.trim().lowercase())

        /** Un nom de variable est un mot (lettres, chiffres, espaces, _), pas une expression. */
        fun isVariableName(name: String): Boolean = name.isNotEmpty() && !isModeKeyword(name) && VARIABLE_NAME_REGEX.matches(name)

        /**
         * Vrai si le texte après « = » ressemble à un résultat écrit par la note (nombre avec
         * unité, devise ou %, « … », « ⚠︎ … »), donc à vider quand l'expression ne s'évalue
         * plus ; faux pour du texte tapé à la main.
         */
        fun looksLikeResult(tail: String, lhs: String? = null): Boolean {
            val text = NumberText.normalizeGrouping(tail.trim())
            if (text.isEmpty()) return false
            if (text == "…" || text.startsWith("⚠︎")) return true
            if (RESULT_LOOK_REGEX.matches(text)) return true
            // « Livraison = jeudi 4 février 2027 », « Pause = 12:30:00:00 » : du texte.
            if (lhs != null && !lhsComputes(lhs)) return false
            return DURATION_RESULT_REGEX.matches(text) || TIMECODE_RESULT_REGEX.matches(text) ||
                DATE_RESULT_REGEX.matches(text) || RATE_RESULT_REGEX.matches(text)
        }

        private fun lhsComputes(lhs: String): Boolean =
            LHS_OPERATOR.containsMatchIn(lhs) || LHS_KEYWORD.containsMatchIn(QuantityCalculator.fold(lhs))

        /**
         * Vrai si le texte après « = » est déjà ce résultat, dans l'une ou l'autre écriture
         * des nombres (« 148.5 Go » et « 148,5 Go », « 132840 images » et « 132 840 images ») :
         * la ligne n'est pas réécrite. Sans cette règle, deux appareils de langues
         * différentes se renverraient la note sans fin.
         */
        fun sameResult(tail: String, display: String?): Boolean {
            if (display == null) return false
            val written = tail.trim()
            if (written == display) return true
            return canonicalNumbers(written) == canonicalNumbers(display)
        }

        /** Les nombres d'un texte en écriture à point, sans séparateur de milliers. */
        fun canonicalNumbers(text: String): String = DIGIT_COMMA_DIGIT.replace(NumberText.normalizeGrouping(text), ".")

        /** « 15% » seul, ou le nom d'un pourcentage déjà défini. */
        fun isPercentDefinition(expression: String, percentVariables: Set<String>): Boolean {
            val text = expression.trim()
            if (PERCENT_DEFINITION_REGEX.matches(text)) return true
            return percentVariables.contains(text.lowercase())
        }

        fun parseVariableAssignment(line: String): Assignment? {
            val colonIndex = line.indexOf(':')
            if (colonIndex < 0) return null
            val name = line.substring(0, colonIndex).trim()
            if (!isVariableName(name)) return null
            // « durée entre 01:00:00:00 et … » : le deux-points est celui d'un timecode ou d'une heure.
            if (name.last().isDigit() && TIME_AFTER_COLON.containsMatchIn(line.substring(colonIndex + 1))) return null
            var expression = line.substring(colonIndex + 1).trim()
            var showsResult = false
            val equalIndex = expression.indexOf('=')
            if (equalIndex >= 0) { expression = expression.substring(0, equalIndex).trim(); showsResult = true }
            if (expression.isEmpty()) return null
            return Assignment(name, expression, showsResult)
        }

        /** L'écriture à point (les cas de docs/vectors/math-notes.json « format »). */
        fun format(value: Double): String = NumberText.format(value)
    }
}

/**
 * Applique les résultats math au texte de l'éditeur sans réécrire la note :
 * seule la queue après le premier « = » des lignes changées est remplacée.
 * Port de MathInlineApplier.swift (macOS, iOS) : mêmes règles, mêmes cas
 * (docs/vectors/math-notes.json).
 */
object MathInlineApplier {
    data class Outcome(val text: String, val cursor: Int, val changed: Boolean)

    /**
     * [respectCaret] : une ligne dont le résultat contient le curseur est laissée telle
     * quelle (l'utilisateur y écrit, on attend qu'il en sorte).
     *
     * [typed] : le changement qui a déclenché le calcul est une saisie (pas une
     * suppression, pas un annuler). Un résultat inséré pile au curseur — la frappe de
     * « = » en fin de ligne — le pousse après lui, sans quoi Entrée couperait la ligne
     * devant le résultat. À la suppression le curseur reste avant : sinon « = » ne
     * pourrait plus s'effacer en fin de ligne.
     *
     * [received] : le texte vient d'ailleurs (autre appareil, ouverture de la note) ; il est
     * montré tel qu'il est arrivé, sans aucun remplacement, même avec un résultat faux ou
     * calculé avec d'autres taux. Les résultats ne sont écrits qu'après une modification faite
     * ici (frappe, collage, ⌘K, passage en math) ou l'arrivée des taux : sans cela, deux
     * appareils qui calculent un peu autrement (taux, version de l'app) se réécriraient l'un
     * l'autre sans fin.
     */
    fun apply(
        text: String,
        cursor: Int,
        evaluator: MathDocumentEvaluator,
        respectCaret: Boolean,
        typed: Boolean = false,
        received: Boolean = false
    ): Outcome {
        if (received) return Outcome(text, cursor, false)
        val outcomes = evaluator.evaluate(text).filter { it.changed }
        if (outcomes.isEmpty()) return Outcome(text, cursor, false)

        // Les débuts de ligne suivent la coupure de l'évaluateur (« \r\n » = deux coupures) :
        // un décalage d'un seul rang écrit le résultat sur une autre ligne.
        val lineStarts = mutableListOf<Int>()
        var offset = 0
        for (line in MathDocumentEvaluator.lines(text)) {
            lineStarts.add(offset)
            offset += line.length + 1
        }

        var result = text
        var newCursor = cursor
        var changed = false
        for (outcome in outcomes.asReversed()) {
            if (outcome.index >= lineStarts.size) continue
            val lineStart = lineStarts[outcome.index]
            val equalIndex = outcome.original.indexOf('=')
            if (equalIndex < 0) continue
            val tailStart = lineStart + equalIndex + 1
            val tailEnd = lineStart + outcome.original.length
            if (tailEnd > result.length) continue
            val transformedEqual = outcome.transformed.indexOf('=')
            if (transformedEqual < 0) continue
            val newTail = outcome.transformed.substring(transformedEqual + 1)

            if (respectCaret && tailEnd > tailStart && cursor > tailStart && cursor <= tailEnd) continue

            result = result.replaceRange(tailStart, tailEnd, newTail)
            val delta = newTail.length - (tailEnd - tailStart)
            if (tailStart < cursor) newCursor += delta
            else if (typed && tailStart == tailEnd && tailStart == cursor) newCursor += delta
            changed = true
        }
        return Outcome(result, newCursor.coerceIn(0, result.length), changed)
    }

    /**
     * Le texte avec tous ses résultats, pour une écriture faite ici hors de l'éditeur (demande ⌘K,
     * passage en mode math) : l'éditeur montre ensuite cette version sans la recalculer.
     */
    fun withResults(text: String, evaluator: MathDocumentEvaluator): String =
        apply(text, text.length, evaluator, respectCaret = false).text

    /**
     * Vrai si passer de [before] à [after] ajoute du texte (frappe, collage), faux pour une
     * simple suppression : le champ de texte ne dit pas ce qui a été tapé, on le déduit en
     * retirant le début et la fin communs.
     */
    fun isInsertion(before: String, after: String): Boolean {
        val shortest = minOf(before.length, after.length)
        var prefix = 0
        while (prefix < shortest && before[prefix] == after[prefix]) prefix++
        var suffix = 0
        while (suffix < shortest - prefix && before[before.length - 1 - suffix] == after[after.length - 1 - suffix]) suffix++
        return after.length - prefix - suffix > 0
    }
}
