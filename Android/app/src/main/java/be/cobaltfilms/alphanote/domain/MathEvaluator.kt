package be.cobaltfilms.alphanote.domain

import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.log10
import kotlin.math.log2
import kotlin.math.pow
import kotlin.math.sign
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan
import kotlin.math.truncate

/**
 * Évaluateur arithmétique sûr (descente récursive). Port fidèle de
 * Evaluation/MathEvaluator.swift (macOS).
 *
 * Supporte : + - * / ^, parenthèses, pourcentage familier (« 50% of 200 »,
 * « 100 - 20% »), factorielle `5!`, fonctions usuelles, la constante `pi`/`π`,
 * la multiplication implicite (`2(3+4)`, `3 pi`), la virgule décimale, les
 * milliers « 1 500 » et « 1.000,50 », la notation scientifique (`1e-3`) et les
 * exposants `²` `³`. Le signe moins porte sur la puissance : `-2^2` vaut -4.
 * Les mots inconnus (« 5 pommes + 3 ») sont ignorés ; un mot inconnu suivi
 * d'une parenthèse est une fonction inconnue → l'expression est rejetée.
 * Mêmes règles que Swift : cas communs dans docs/vectors/math-notes.json.
 */
class MathEvaluator {

    fun evaluate(expression: String): Double? {
        val tokens = tokenize(normalize(expression))
        if (tokens.isNullOrEmpty()) return null
        val pos = IntRef(0)
        return try {
            val result = parseExpression(tokens, pos)
            if (pos.value == tokens.size && result.isFinite()) result else null
        } catch (_: Exception) {
            null
        }
    }

    // ---- Jetons ----

    private sealed class Token {
        data class Number(val value: Double, val percent: Boolean = false) : Token()
        data object Percent : Token()
        data object Factorial : Token()
        data class Operator(val op: String) : Token()
        data object LParen : Token()
        data object RParen : Token()
        data object Comma : Token()
        data class Identifier(val name: String) : Token()
    }

    private class IntRef(var value: Int)

    private class ParseException : Exception()

    private fun normalize(input: String): String {
        var expression = input
            .replace("÷", "/")
            .replace("×", "*")
            .replace("**", "^")
            .replace("−", "-")
        expression = NumberText.normalizeGrouping(expression)
        // « 3² », « (1+1)³ » : exposants en chiffres supérieurs.
        expression = SQUARED.replace(expression, "^2")
        expression = CUBED.replace(expression, "^3")
        expression = separateFunctionArguments(expression)
        expression = DECIMAL_COMMA.replace(expression, ".")
        expression = IMPLICIT_X.replace(expression, "*")
        return expression
    }

    /**
     * « max(3,5) » : une virgule entre deux chiffres est ici un séparateur
     * d'arguments quand tous les séparateurs de l'appel sont de cette forme
     * (sinon « max(3,5) » se lirait max(3.5) = 3.5, et « max(1,7,3) » rien).
     * « max(1,5; 2) » et « max(1,5, 2) » gardent la virgule décimale.
     * Même règle que Swift (docs/vectors/math-notes.json).
     */
    fun separateFunctionArguments(text: String): String {
        val chars = text.toCharArray()
        // Une seule passe : chaque parenthèse ouverte garde ses virgules et son « ; », et l'appel
        // est décidé à sa parenthèse fermante (jamais relu en entier).
        class Frame(val isCall: Boolean) {
            val commas = mutableListOf<Int>()
            var hasSemicolon = false
        }
        val stack = ArrayList<Frame>()
        for (index in chars.indices) {
            val ch = chars[index]
            if (ch == '(') {
                var isCall = false
                if (index >= 3) {
                    val name = String(chars, index - 3, 3).lowercase()
                    val boundary = index == 3 || !(chars[index - 4].isLetter() || chars[index - 4] == '_')
                    isCall = (name == "min" || name == "max") && boundary
                }
                stack.add(Frame(isCall))
            } else if (ch == ')') {
                if (stack.isEmpty()) continue
                val frame = stack.removeAt(stack.lastIndex)
                if (!frame.isCall || frame.hasSemicolon || frame.commas.isEmpty()) continue
                val allBetweenDigits = frame.commas.all { position ->
                    position > 0 && position + 1 < chars.size && isAsciiDigit(chars[position - 1]) && isAsciiDigit(chars[position + 1])
                }
                if (allBetweenDigits) frame.commas.forEach { chars[it] = ';' }
            } else if (ch == ';' && stack.isNotEmpty()) {
                stack[stack.lastIndex].hasSemicolon = true
            } else if (ch == ',' && stack.isNotEmpty()) {
                stack[stack.lastIndex].commas.add(index)
            }
        }
        return String(chars)
    }

    private fun isAsciiDigit(ch: Char) = ch in '0'..'9'

    /** Null quand un nombre n'est pas lisible (« 1.7.3 ») : l'expression est rejetée. */
    private fun tokenize(input: String): List<Token>? {
        val raw = mutableListOf<Token>()
        val count = input.length
        var index = 0

        while (index < count) {
            val ch = input[index]

            if (isAsciiDigit(ch) || ch == '.') {
                // Nombre : chiffres et points, puis exposant (« 1e-3 », « 2.5E3 »).
                val start = index
                while (index < count && (isAsciiDigit(input[index]) || input[index] == '.')) index++
                if (index < count && (input[index] == 'e' || input[index] == 'E')) {
                    var cursor = index + 1
                    if (cursor < count && (input[cursor] == '+' || input[cursor] == '-')) cursor++
                    if (cursor < count && isAsciiDigit(input[cursor])) {
                        while (cursor < count && isAsciiDigit(input[cursor])) cursor++
                        index = cursor
                    }
                }
                val number = input.substring(start, index)
                val value = number.toDoubleOrNull()
                if (value != null) raw.add(Token.Number(value))
                else if (number.any(::isAsciiDigit)) return null
                // un point seul (fin de phrase) est ignoré
                continue
            }

            if (ch.isLetter() || ch == '_' || ch == 'π') {
                val start = index
                while (index < count && (input[index].isLetter() || input[index] == '_' || input[index] == 'π')) index++
                var word = input.substring(start, index)
                // « log2 » : les chiffres font partie du nom d'une fonction connue.
                var cursor = index
                while (cursor < count && isAsciiDigit(input[cursor])) cursor++
                if (cursor > index && FUNCTIONS.containsKey((word + input.substring(index, cursor)).lowercase())) {
                    word += input.substring(index, cursor)
                    index = cursor
                }
                raw.add(Token.Identifier(word.lowercase()))
                continue
            }

            when (ch) {
                '%' -> raw.add(Token.Percent)
                '!' -> raw.add(Token.Factorial)
                '+', '*', '/', '^' -> raw.add(Token.Operator(ch.toString()))
                '-' -> raw.add(Token.Operator("-"))
                '(' -> raw.add(Token.LParen)
                ')' -> raw.add(Token.RParen)
                ',', ';' -> raw.add(Token.Comma)
                else -> Unit // espaces, symboles monétaires, etc.
            }
            index++
        }

        val cleaned = mutableListOf<Token>()
        raw.forEachIndexed { position, token ->
            if (token !is Token.Identifier) { cleaned.add(token); return@forEachIndexed }
            val name = token.name
            when {
                name == "of" -> cleaned.add(Token.Operator("*"))
                FUNCTIONS.containsKey(name) || CONSTANTS.containsKey(name) -> cleaned.add(token)
                position + 1 < raw.size && raw[position + 1] == Token.LParen -> cleaned.add(token) // fonction inconnue → échec
                else -> Unit // mot ignoré
            }
        }

        // « 50% » → 0.5, « 50% 200 » → 0.5 * 200 ; « (10+5)% » reste un pourcentage
        // postfixe, lu à l'analyse. Ailleurs un « % » est ignoré.
        val final = mutableListOf<Token>()
        var position = 0
        while (position < cleaned.size) {
            val token = cleaned[position]
            if (token is Token.Percent) {
                var applied = false
                val last = final.lastOrNull()
                // Un « % » de plus après « 50% » est ignoré (« 50%% » = 0.5), comme sur Mac et iOS.
                if (last is Token.Number && !last.percent) {
                    final[final.lastIndex] = Token.Number(last.value / 100, percent = true)
                    applied = true
                } else if (last == Token.RParen) {
                    final.add(Token.Percent)
                    applied = true
                }
                if (applied && position + 1 < cleaned.size) {
                    when (cleaned[position + 1]) {
                        is Token.Number, Token.LParen -> final.add(Token.Operator("*"))
                        else -> Unit
                    }
                }
            } else {
                final.add(token)
            }
            position++
        }
        return final
    }

    // ---- Analyse ----

    private fun parseExpression(tokens: List<Token>, pos: IntRef, depth: Int = 0): Double {
        if (depth > MAX_DEPTH) throw ParseException()
        var result = parseTerm(tokens, pos, depth)
        while (pos.value < tokens.size) {
            val t = tokens[pos.value]
            if (t is Token.Operator && (t.op == "+" || t.op == "-")) {
                pos.value++
                val rhsStart = pos.value
                val rhs = parseTerm(tokens, pos, depth)
                // « 100 - 20% » : un pourcentage seul à droite de + / - est relatif.
                // Aussi « 200 - (10+5)% » : un pourcentage entre parenthèses, seul à droite.
                val relative = (pos.value == rhsStart + 1 && (tokens[rhsStart] as? Token.Number)?.percent == true) ||
                    (pos.value - rhsStart >= 4 && tokens[rhsStart] == Token.LParen && tokens[pos.value - 1] == Token.Percent &&
                        closingParen(rhsStart, tokens) == pos.value - 2)
                val delta = if (relative) result * rhs else rhs
                result = if (t.op == "+") result + delta else result - delta
            } else break
        }
        return result
    }

    private fun parseTerm(tokens: List<Token>, pos: IntRef, depth: Int): Double {
        var result = parseUnary(tokens, pos, depth)
        while (pos.value < tokens.size) {
            val t = tokens[pos.value]
            if (t is Token.Operator && (t.op == "*" || t.op == "/")) {
                pos.value++
                val rhs = parseUnary(tokens, pos, depth)
                result = if (t.op == "*") result * rhs else result / rhs
            } else if (t == Token.LParen || t is Token.Identifier) {
                result *= parsePower(tokens, pos, depth) // multiplication implicite
            } else break
        }
        return result
    }

    /** Le signe moins porte sur la puissance entière : -2^2 = -(2^2). */
    private fun parseUnary(tokens: List<Token>, pos: IntRef, depth: Int): Double {
        if (depth > MAX_DEPTH) throw ParseException()
        if (pos.value < tokens.size) {
            val t = tokens[pos.value]
            if (t is Token.Operator && t.op == "-") { pos.value++; return -parseUnary(tokens, pos, depth + 1) }
            if (t is Token.Operator && t.op == "+") { pos.value++; return parseUnary(tokens, pos, depth + 1) }
        }
        return parsePower(tokens, pos, depth)
    }

    private fun parsePower(tokens: List<Token>, pos: IntRef, depth: Int): Double {
        if (depth > MAX_DEPTH) throw ParseException()
        val base = parsePostfix(tokens, pos, depth)
        if (pos.value < tokens.size) {
            val t = tokens[pos.value]
            if (t is Token.Operator && t.op == "^") {
                pos.value++
                // L'exposant peut porter un signe (2^-1) ; associatif à droite.
                return power(base, parseUnary(tokens, pos, depth + 1))
            }
        }
        return base
    }

    private fun parsePostfix(tokens: List<Token>, pos: IntRef, depth: Int): Double {
        var value = parsePrimary(tokens, pos, depth)
        while (pos.value < tokens.size) {
            val t = tokens[pos.value]
            if (t == Token.Factorial) { pos.value++; value = factorial(value) }
            else if (t == Token.Percent) { pos.value++; value /= 100 }
            else break
        }
        return value
    }

    private fun parsePrimary(tokens: List<Token>, pos: IntRef, depth: Int): Double {
        if (pos.value >= tokens.size) throw ParseException()
        return when (val t = tokens[pos.value]) {
            is Token.Number -> { pos.value++; t.value }
            Token.LParen -> {
                pos.value++
                val result = parseExpression(tokens, pos, depth + 1)
                if (pos.value >= tokens.size || tokens[pos.value] != Token.RParen) throw ParseException()
                pos.value++
                result
            }
            is Token.Identifier -> {
                pos.value++
                CONSTANTS[t.name]?.let { return it }
                if (pos.value >= tokens.size || tokens[pos.value] != Token.LParen) throw ParseException()
                pos.value++
                val arguments = mutableListOf<Double>()
                if (pos.value < tokens.size && tokens[pos.value] == Token.RParen) {
                    pos.value++
                } else {
                    while (true) {
                        arguments.add(parseExpression(tokens, pos, depth + 1))
                        if (pos.value >= tokens.size) throw ParseException()
                        if (tokens[pos.value] == Token.Comma) { pos.value++; continue }
                        if (tokens[pos.value] == Token.RParen) { pos.value++; break }
                        throw ParseException()
                    }
                }
                val function = FUNCTIONS[t.name] ?: throw ParseException()
                function(arguments) ?: throw ParseException()
            }
            else -> throw ParseException()
        }
    }

    /** Position de la parenthèse fermante qui répond à l'ouvrante de [start]. */
    private fun closingParen(start: Int, tokens: List<Token>): Int? {
        var depth = 0
        for (position in start until tokens.size) {
            if (tokens[position] == Token.LParen) depth++
            else if (tokens[position] == Token.RParen) {
                depth--
                if (depth == 0) return position
            }
        }
        return null
    }

    private fun factorial(value: Double): Double {
        if (value < 0 || value != floor(value) || value > 170) throw ParseException()
        var result = 1.0
        var n = 2.0
        while (n <= value) { result *= n; n += 1 }
        return result
    }

    companion object {
        /**
         * Imbrication maximale (parenthèses, arguments, signes unaires, puissances
         * en chaîne) : l'analyse est récursive, et 20 000 « ( » faisaient
         * déborder la pile (StackOverflowError, app fermée). Comme MathEvaluator.swift.
         */
        const val MAX_DEPTH = 64

        /** Nom de fonction ou de constante que l'évaluateur connaît. */
        fun isKnownName(name: String): Boolean =
            name.lowercase().let { FUNCTIONS.containsKey(it) || CONSTANTS.containsKey(it) }

        private val SQUARED = Regex("(?<=[0-9)])²")
        private val CUBED = Regex("(?<=[0-9)])³")
        private val DECIMAL_COMMA = Regex("(?<=[0-9]),(?=[0-9])")
        private val IMPLICIT_X = Regex("(?<=[0-9]|\\)|%)[\\t\\n\\f\\r\\p{Z}]*[xX][\\t\\n\\f\\r\\p{Z}]*(?=[0-9]|\\(|[A-Za-z_π])")

        /** `pow` de la bibliothèque C (Swift) : 1^∞ = 1 et (-1)^±∞ = 1, là où Java rend NaN. */
        private fun power(base: Double, exponent: Double): Double =
            if (base == 1.0 || (base == -1.0 && exponent.isInfinite())) 1.0 else base.pow(exponent)

        /** Égalité à l'écart de zéro (Swift : `.rounded()`), pas à la moitié paire de `kotlin.math.round`. */
        private fun roundHalfAwayFromZero(x: Double): Double {
            val t = truncate(x)
            return if (abs(x - t) >= 0.5) t + sign(x) else t
        }

        private val FUNCTIONS: Map<String, (List<Double>) -> Double?> = mapOf(
            "sqrt" to { a -> if (a.size == 1 && a[0] >= 0) sqrt(a[0]) else null },
            "abs" to { a -> if (a.size == 1) abs(a[0]) else null },
            "round" to { a -> if (a.size == 1) roundHalfAwayFromZero(a[0]) else null },
            "floor" to { a -> if (a.size == 1) floor(a[0]) else null },
            "ceil" to { a -> if (a.size == 1) ceil(a[0]) else null },
            "ln" to { a -> if (a.size == 1 && a[0] > 0) ln(a[0]) else null },
            "log" to { a -> if (a.size == 1 && a[0] > 0) log10(a[0]) else null },
            "log2" to { a -> if (a.size == 1 && a[0] > 0) log2(a[0]) else null },
            "exp" to { a -> if (a.size == 1) exp(a[0]) else null },
            "sin" to { a -> if (a.size == 1) sin(a[0]) else null },
            "cos" to { a -> if (a.size == 1) cos(a[0]) else null },
            "tan" to { a -> if (a.size == 1) tan(a[0]) else null },
            "min" to { a -> a.minOrNull() },
            "max" to { a -> a.maxOrNull() }
        )

        private val CONSTANTS: Map<String, Double> = mapOf("pi" to Math.PI, "π" to Math.PI)

        /** « pi », « π » : un nom que l'évaluateur connaît sans définition. */
        fun isConstant(name: String): Boolean = CONSTANTS.containsKey(name.lowercase())
    }
}
