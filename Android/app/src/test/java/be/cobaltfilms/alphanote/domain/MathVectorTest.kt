package be.cobaltfilms.alphanote.domain

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import kotlin.math.abs
import kotlin.math.max

/**
 * Calculs des notes math, mêmes cas que Mac et iOS (MathVectorTests.swift) :
 * docs/vectors/math-notes.json. Les résultats sont écrits dans la note
 * synchronisée : si les deux plateformes écrivaient autrement, chaque appareil
 * réécrirait la ligne de l'autre sans fin.
 */
class MathVectorTest {
    private fun vectors(): JSONObject {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/math-notes.json")
            if (file.isFile) return JSONObject(file.readText())
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/math-notes.json introuvable depuis ${System.getProperty("user.dir")}")
    }

    private fun cases(name: String): List<JSONObject> {
        val array: JSONArray = vectors().getJSONArray(name)
        return List(array.length()) { array.getJSONObject(it) }
    }

    /** Taux injectés, jamais de réseau. */
    private fun converter(): Converter {
        val service = CurrencyRateService(persists = false)
        service.fetcher = { null }
        for (entry in cases("rates")) {
            val rates = entry.getJSONObject("rates")
            service.seed(entry.getString("base"), rates.keys().asSequence().associateWith { rates.getDouble(it) })
        }
        return Converter(service)
    }

    private fun expected(item: JSONObject): String? = if (item.isNull("out")) null else item.getString("out")

    @Test
    fun evaluate() {
        val evaluator = MathEvaluator()
        val items = cases("evaluate")
        assertTrue(items.size > 100)
        val failures = mutableListOf<String>()
        for (item in items) {
            val input = item.getString("in")
            val result = evaluator.evaluate(input)
            if (item.isNull("out")) {
                if (result != null) failures += "« $input » : attendu rien, obtenu $result"
            } else {
                val want = item.getDouble("out")
                if (result == null) failures += "« $input » : attendu $want, obtenu rien"
                else if (abs(result - want) > max(1e-9, abs(want) * 1e-12)) failures += "« $input » : attendu $want, obtenu $result"
            }
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    @Test
    fun format() {
        val items = cases("format")
        assertTrue(items.size > 30)
        for (item in items) {
            assertEquals("${item.getDouble("in")}", item.getString("out"), MathDocumentEvaluator.format(item.getDouble("in")))
        }
    }

    @Test
    fun convert() {
        val converter = converter()
        val items = cases("convert")
        assertTrue(items.size > 70)
        val failures = mutableListOf<String>()
        for (item in items) {
            val input = item.getString("in")
            val got = converter.convert(input)
            if (got != expected(item)) failures += "« $input » : attendu ${expected(item)}, obtenu $got"
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    /** Texte et curseur après le calcul, comme l'éditeur les applique. */
    private fun apply(
        text: String, caret: Int = text.length, typed: Boolean = false, received: Boolean = false, converter: Converter
    ) = MathInlineApplier.apply(text, caret, MathDocumentEvaluator(converter, numberStyle = NumberStyle.DOT), respectCaret = false, typed = typed, received = received)

    @Test
    fun documents() {
        val converter = converter()
        val items = cases("documents")
        assertTrue(items.size > 90)
        val failures = mutableListOf<String>()
        for (item in items) {
            val input = item.getString("in")
            val got = apply(input, converter = converter).text
            if (got != expected(item)) failures += "« $input » : attendu « ${expected(item)} », obtenu « $got »"
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    /**
     * Une note calculée est un point fixe : la recalculer (sur place, ou reçue d'un autre appareil)
     * ne change plus rien. Sans cela, une valeur arrondie reprise comme définition
     * (« tiers = 0.3333 » après « tiers = 1/3 ») dériverait à chaque passage.
     */
    @Test
    fun calculatedNotesAreStable() {
        val converter = converter()
        val failures = mutableListOf<String>()
        for (item in cases("documents")) {
            val output = item.getString("out")
            if (apply(output, converter = converter).text != output) failures += "sur place : « $output »"
            if (apply(output, received = true, converter = converter).text != output) failures += "reçue : « $output »"
        }
        for (item in cases("received")) {
            val output = item.getString("out")
            if (apply(output, received = true, converter = converter).text != output) failures += "reçue : « $output »"
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    /**
     * Une version reçue (autre appareil, ouverture de la note) est montrée telle qu'elle est
     * arrivée, même avec un résultat faux ou calculé avec d'autres taux : seule la prochaine
     * modification faite ici (`local`) écrit les résultats.
     */
    @Test
    fun receivedVersionsAreShownAsTheyArrived() {
        val converter = converter()
        val items = cases("received")
        assertTrue(items.size > 10)
        val failures = mutableListOf<String>()
        for (item in items) {
            val input = item.getString("in")
            if (expected(item) != input) failures += "« $input » : une version reçue n'est jamais réécrite"
            val got = apply(input, received = true, converter = converter).text
            if (got != input) failures += "« $input » : reçue, obtenu « $got »"
            val local = apply(input, converter = converter).text
            if (local != item.getString("local")) failures += "« $input » : modification locale, attendu « ${item.getString("local")} », obtenu « $local »"
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    /**
     * Deux appareils aux taux différents : chacun écrit les siens quand on modifie la note chez
     * lui, et montre la version de l'autre telle quelle. Avant, chaque réception réécrivait le
     * résultat de l'autre, qui le réécrivait à son tour, sans fin.
     */
    @Test
    fun twoDevicesWithOtherRatesDoNotRewriteEachOther() {
        val deviceA = converter() // 1 USD = 0,5 EUR
        val otherRates = CurrencyRateService(persists = false)
        otherRates.fetcher = { null }
        otherRates.seed("USD", mapOf("EUR" to 0.6))
        val deviceB = Converter(otherRates)

        val writtenOnA = apply("math\n100 USD to EUR =", converter = deviceA).text
        assertEquals("math\n100 USD to EUR = 50 EUR", writtenOnA)
        assertEquals("B montre la version de A", writtenOnA, apply(writtenOnA, received = true, converter = deviceB).text)
        val editedOnB = apply(writtenOnA + "\n2 + 2 =", converter = deviceB).text
        assertEquals("une frappe chez B écrit les taux de B", "math\n100 USD to EUR = 60 EUR\n2 + 2 = 4", editedOnB)
        assertEquals("A montre la version de B", editedOnB, apply(editedOnB, received = true, converter = deviceA).text)
    }

    /**
     * Une version reçue qui ne diffère que par l'écriture n'est pas réécrite : sinon
     * deux appareils qui écrivent autrement se réécriraient l'un l'autre sans fin.
     */
    @Test
    fun formattingDifferencesDoNotMakeTwoDevicesRewriteEachOther() {
        val converter = converter()
        // Ce qu'écrivait un appareil plus ancien (arrondi à la moitié paire, unités en minuscules).
        val older = "math\n1/32 = 0.0313\n30 c to f = 86 f\n5 m² + 3 m² = 8 m2\nround(2.5) = 3"
        assertEquals(older, apply(older, received = true, converter = converter).text)
        // Même version, calculée sur place (pas reçue) : elle est mise au format courant.
        val local = apply(older, converter = converter).text
        assertEquals("math\n1/32 = 0.0312\n30 c to f = 86 °F\n5 m² + 3 m² = 8 m²\nround(2.5) = 3", local)
        // Et la version courante est stable, reçue ou non.
        assertEquals(local, apply(local, received = true, converter = converter).text)
        assertEquals(local, apply(local, converter = converter).text)
        // Écriture locale d'un coup (⌘K, passage en math) : tous les résultats.
        assertEquals(local, MathInlineApplier.withResults(older, MathDocumentEvaluator(converter, numberStyle = NumberStyle.DOT)))
    }

    @Test
    fun caret() {
        val converter = converter()
        val items = cases("caret")
        assertTrue(items.size > 8)
        for (item in items) {
            val input = item.getString("in")
            val outcome = MathInlineApplier.apply(
                input, item.getInt("caret"), MathDocumentEvaluator(converter, numberStyle = NumberStyle.DOT),
                respectCaret = true, typed = item.getBoolean("typed")
            )
            assertEquals(input, item.getString("out"), outcome.text)
            assertEquals(input, item.getInt("outCaret"), outcome.cursor)
        }
    }

    @Test
    fun insertionsAreToldFromDeletions() {
        assertTrue(MathInlineApplier.isInsertion("1+1", "1+1="))
        assertTrue(MathInlineApplier.isInsertion("1+1=", "1+1=\n"))
        assertTrue(MathInlineApplier.isInsertion("abc", "aXc")) // sélection remplacée
        assertTrue(MathInlineApplier.isInsertion("", "="))
        assertTrue(!MathInlineApplier.isInsertion("1+1=", "1+1"))
        assertTrue(!MathInlineApplier.isInsertion("1+1=2", "1+12"))
        assertTrue(!MathInlineApplier.isInsertion("aa", "a")) // doublon supprimé
        assertTrue(!MathInlineApplier.isInsertion("abc", "abc"))
    }

    /** ⌘K / IA : une conversion de devises est notée même sans taux en cache. */
    @Test
    fun currencyQuestionsAreRecognisedWithoutCachedRates() {
        val items = cases("currencyLike")
        assertTrue(items.size > 10)
        for (item in items) {
            assertEquals(item.getString("in"), item.getBoolean("out"), Converter.looksLikeCurrencyConversion(item.getString("in")))
        }
    }
}
