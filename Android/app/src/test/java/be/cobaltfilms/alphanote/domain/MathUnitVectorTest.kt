package be.cobaltfilms.alphanote.domain

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Calculs du métier (TVA, dates, tailles, débits, images, timecode), mêmes cas
 * que Mac et iOS (MathUnitVectorTests.swift) : docs/vectors/math-units.json.
 */
class MathUnitVectorTest {
    private fun vectors(): JSONObject {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/math-units.json")
            if (file.isFile) return JSONObject(file.readText())
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/math-units.json introuvable depuis ${System.getProperty("user.dir")}")
    }

    private fun today(vectors: JSONObject): QuantityCalculator.Day {
        val parts = vectors.getString("today").split("-").map { it.toInt() }
        return QuantityCalculator.Day(parts[0], parts[1], parts[2])
    }

    /** Sans réseau : aucun cas n'a besoin d'un taux de change. */
    private fun converter(): Converter {
        val service = CurrencyRateService(persists = false)
        service.fetcher = { null }
        return Converter(service)
    }

    /** « fr » : virgule et espace fine ; « en » : point, sans séparateur (le défaut du fichier). */
    private fun style(item: JSONObject, vectors: JSONObject): NumberStyle =
        if (item.optString("locale", vectors.optString("locale", "en")) == "fr") NumberStyle.COMMA else NumberStyle.DOT

    @Test
    fun expressions() {
        val vectors = vectors()
        val day = today(vectors)
        val items = vectors.getJSONArray("expressions")
        assertTrue(items.length() > 130)
        val converter = converter()
        val failures = mutableListOf<String>()
        val seen = mutableSetOf<String>()
        for (position in 0 until items.length()) {
            val item = items.getJSONObject(position)
            val input = item.getString("in")
            assertTrue("cas en double : $input", seen.add(input + "|" + item.optString("locale")))
            val expected = if (item.isNull("out")) null else item.getString("out")
            val actual = MathDocumentEvaluator(converter, day, style(item, vectors)).evaluateExpression(input)?.display
            if (actual != expected) failures += "« $input » : attendu $expected, obtenu $actual"
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    @Test
    fun documents() {
        val vectors = vectors()
        val items = vectors.getJSONArray("documents")
        for (position in 0 until items.length()) {
            val item = items.getJSONObject(position)
            val evaluator = MathDocumentEvaluator(converter(), today(vectors), style(item, vectors))
            val output = item.getString("out")
            assertEquals(item.getString("in"), output, MathInlineApplier.withResults(item.getString("in"), evaluator))
            // Une note calculée est un point fixe, recalculée ou reçue.
            assertEquals("stable : $output", output, MathInlineApplier.withResults(output, evaluator))
        }
    }

    /**
     * Une note reçue d'un appareil de l'autre langue : un résultat de même valeur et de même
     * unité garde son écriture, dans les deux sens ; un résultat faux est réécrit ici.
     */
    @Test
    fun otherLanguageResultsAreKept() {
        val vectors = vectors()
        val items = vectors.getJSONArray("pingPong")
        val locales = (0 until items.length()).map { items.getJSONObject(it).getString("locale") }.toSet()
        assertEquals(setOf("fr", "en"), locales)
        for (position in 0 until items.length()) {
            val item = items.getJSONObject(position)
            val style = style(item, vectors)
            val evaluator = MathDocumentEvaluator(converter(), today(vectors), style)
            val output = item.getString("out")
            assertEquals(item.getString("in"), output, MathInlineApplier.withResults(item.getString("in"), evaluator))
            assertEquals("stable : $output", output, MathInlineApplier.withResults(output, evaluator))
            // L'autre appareil relit la note : rien ne change non plus.
            val other = MathDocumentEvaluator(converter(), today(vectors), if (style == NumberStyle.COMMA) NumberStyle.DOT else NumberStyle.COMMA)
            assertEquals("autre langue : $output", output, MathInlineApplier.withResults(output, other))
        }
    }

    @Test
    fun numberStyles() {
        assertEquals("148,5", NumberText.format(148.5, NumberStyle.COMMA))
        assertEquals("132\u202F840", NumberText.format(132_840.0, NumberStyle.COMMA))
        assertEquals("-1\u202F234\u202F567,25", NumberText.format(-1_234_567.25, NumberStyle.COMMA))
        assertEquals("999", NumberText.format(999.0, NumberStyle.COMMA))
        assertEquals("132840", NumberText.format(132_840.0, NumberStyle.DOT))
        assertEquals("100\u202F000\u202F000\u202F000\u202F000\u202F000\u202F000", NumberText.format(1e20, NumberStyle.COMMA))
        assertTrue(MathDocumentEvaluator.sameResult(" 148,5 Go", "148.5 Go"))
        assertTrue(MathDocumentEvaluator.sameResult("132840 images", "132\u202F840 images"))
        assertFalse(MathDocumentEvaluator.sameResult("148,4 Go", "148.5 Go"))
        assertFalse(MathDocumentEvaluator.sameResult("148,5 Mo", "148.5 Go"))
    }

    /**
     * Le réglage : 21 % par défaut, une valeur hors de 0–100 % revient à 21 %. Il ne change
     * plus le calcul d'une ligne, seulement la ligne que la barre écrit.
     */
    @Test
    fun vatSetting() {
        val saved = MathSettings.vatRate
        try {
            MathSettings.vatRate = 6.0
            // Une ligne sans taux reste à 21 %, quel que soit le réglage de l'appareil.
            assertEquals("121", MathDocumentEvaluator(converter(), numberStyle = NumberStyle.DOT).evaluateExpression("100 HT en TTC")?.display)
            MathSettings.vatRate = 150.0
            assertEquals(21.0, MathSettings.vatRate, 0.0)
        } finally {
            MathSettings.vatRate = saved
        }
    }

    /** Ce que tape le champ des réglages (NoteViewModel.setVatRate) : un texte refusé ne change rien. */
    @Test
    fun vatRateInputs() {
        val saved = MathSettings.vatRate
        try {
            assertEquals(6.5, MathSettings.parse("6,5")!!, 0.0)
            assertEquals(6.0, MathSettings.parse("6 %")!!, 0.0)
            assertEquals(5.5, MathSettings.parse(" 5.5% ")!!, 0.0)
            assertEquals(0.0, MathSettings.parse("0")!!, 0.0)
            MathSettings.vatRate = 6.0
            for (refused in listOf("", "101", "abc", "-1", "NaN", "Infinity")) {
                assertNull(refused, MathSettings.parse(refused))
                // setVatRate n'écrit rien quand parse refuse : le taux reste.
                MathSettings.parse(refused)?.let { MathSettings.vatRate = it }
                assertEquals(refused, 6.0, MathSettings.vatRate, 0.0)
            }
        } finally {
            MathSettings.vatRate = saved
        }
    }

    /** La barre écrit le taux du réglage dans la ligne quand il n'est pas 21 %. */
    @Test
    fun commandLineWritesTheRate() {
        assertEquals("100 HT en TTC", QuantityCalculator.commandLine("100 HT en TTC", 21.0, NumberStyle.DOT))
        assertEquals("100 HT en TTC (6 %)", QuantityCalculator.commandLine("100 HT en TTC", 6.0, NumberStyle.DOT))
        assertEquals("100 HT en TTC (5,5 %)", QuantityCalculator.commandLine("100 HT en TTC", 5.5, NumberStyle.COMMA))
        assertEquals("TVA sur 250 (6 %)", QuantityCalculator.commandLine("TVA sur 250", 6.0, NumberStyle.DOT))
        assertEquals("100 HT en TTC à 12 %", QuantityCalculator.commandLine("100 HT en TTC à 12 %", 6.0, NumberStyle.DOT))
        assertEquals("2 To à 400 Mo/s", QuantityCalculator.commandLine("2 To à 400 Mo/s", 6.0, NumberStyle.DOT))
        // Mots d'appel retirés avant de reconnaître la phrase.
        assertEquals("100 HT en TTC", QuantityCalculator.cleanedQuestion("calcule 100 HT en TTC"))
        assertEquals("1 Go en Mo", QuantityCalculator.cleanedQuestion("Convertis 1 Go en Mo ?"))
        assertEquals("2 To à 400 Mo/s", QuantityCalculator.cleanedQuestion("calcule-moi : 2 To à 400 Mo/s ="))
        assertEquals("combien de Go pour 90 min à 220 Mb/s", QuantityCalculator.cleanedQuestion("combien de Go pour 90 min à 220 Mb/s"))
    }

    /** Une longue note de calculs du métier reste rapide à recalculer à chaque frappe. */
    @Test
    fun longNoteWithUnitLinesIsFast() {
        val lines = mutableListOf("math")
        for (index in 0 until 50) {
            lines += "${index + 1} Go à 400 Mo/s ="
            lines += "01:00:${"%02d".format(index % 60)}:00 + 00:00:10:12 à 25 fps ="
            lines += "$index HT en TTC ="
            lines += "poste $index + $index * 3 ="
            lines += "d$index: 1h${"%02d".format(index % 60)} * 2 ="
            lines += "d$index * 5 en min ="
            lines += "${index + 10} km en m ="
            lines += "dans $index jours ="
        }
        assertEquals(401, lines.size)
        val evaluator = MathDocumentEvaluator(converter(), QuantityCalculator.Day(2026, 12, 21), NumberStyle.COMMA)
        evaluator.evaluate(lines.joinToString("\n")) // chauffe du JIT
        val start = System.nanoTime()
        evaluator.evaluate(lines.joinToString("\n"))
        val elapsed = System.nanoTime() - start
        assertTrue("400 lignes : ${elapsed / 1_000_000} ms", elapsed < 500_000_000L)
    }
}
