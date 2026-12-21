package be.cobaltfilms.alphanote.domain

import java.math.BigDecimal
import java.math.MathContext
import java.math.RoundingMode
import kotlin.math.abs
import kotlin.math.floor

/**
 * Écriture et lecture des nombres du mode math, identiques sur Android, Mac
 * et iOS (Evaluation/NumberText.swift ; cas communs : docs/vectors/math-notes.json).
 * Les résultats sont écrits dans la note synchronisée : deux appareils qui
 * formatent autrement le même résultat se réécriraient l'un l'autre.
 */
object NumberText {
    /** Un nombre : entier ou décimal (point ou virgule), exposant facultatif. */
    const val NUMBER_PATTERN = "[0-9]+(?:[.,][0-9]+)?(?:[eE][-+]?[0-9]+)?"

    // ---- Lecture ----

    private val GROUPED_NUMBER = Regex("(?<![0-9.,])[0-9]{1,3}(?:[ \\u00A0\\u2009\\u202F][0-9]{3}(?![0-9]))+(?:,[0-9]+|\\.[0-9]+)?")
    private val DOTTED_THOUSANDS = Regex("(?<![0-9.,])[0-9]{1,3}(?:\\.[0-9]{3})+(?=,[0-9])")

    /**
     * Milliers à la française : « 1 500 », « 1 000,5 » (espaces, insécable, fine
     * insécable) et « 1.000,50 » deviennent « 1500 », « 1000,5 », « 1000,50 ».
     * « 1.000 » seul reste un décimal.
     */
    fun normalizeGrouping(text: String): String {
        var result = text
        result = GROUPED_NUMBER.replace(result) { match ->
            match.value.filter { it != ' ' && it != '\u00A0' && it != '\u2009' && it != '\u202F' }
        }
        result = DOTTED_THOUSANDS.replace(result) { match -> match.value.replace(".", "") }
        return result
    }

    // ---- Écriture ----

    /** Seuils sous lesquels on écrit plus de décimales (4 chiffres significatifs). */
    private val SMALL_THRESHOLDS = doubleArrayOf(1e-5, 1e-6, 1e-7, 1e-8, 1e-9, 1e-10, 1e-11)

    /**
     * Texte d'un résultat : entier sans décimales, sinon 4 décimales (la valeur
     * binaire exacte arrondie, égalité au pair, comme `%.4f` en Swift) sans zéros
     * inutiles ; sous 0,0001, 4 chiffres significatifs (« 1 mg en kg » = 0.000001,
     * jamais 0 ni -0). À partir de 1e15 : 15 chiffres significatifs au plus (même
     * arrondi, comme `%.14e` en Swift), puis des zéros (« 1e20 km en mm » =
     * 100000000000000000000000000, pas les chiffres du binaire).
     */
    fun format(value: Double): String {
        if (!value.isFinite()) return value.toString()
        if (value == floor(value) && abs(value) < 1e15) return value.toLong().toString()
        if (abs(value) >= 1e15) return BigDecimal(value).round(MathContext(15, RoundingMode.HALF_EVEN)).toPlainString()
        val magnitude = abs(value)
        var decimals = 4
        if (magnitude < 1e-4) decimals = 8 + SMALL_THRESHOLDS.count { magnitude < it }
        var formatted = BigDecimal(value).setScale(decimals, RoundingMode.HALF_EVEN).toPlainString()
        while (formatted.endsWith('0')) formatted = formatted.dropLast(1)
        if (formatted.endsWith('.')) formatted = formatted.dropLast(1)
        return if (formatted == "-0") "0" else formatted
    }

    /**
     * Nombre en pleine précision, décimal sans exposant (« 0.00001 », jamais
     * « 1.0E-5 ») : c'est ce texte qui revient dans une expression.
     */
    fun plain(value: Double): String {
        if (value == 0.0) return "0"
        if (!value.isFinite()) return value.toString()
        return BigDecimal(value.toString()).stripTrailingZeros().toPlainString()
    }
}
