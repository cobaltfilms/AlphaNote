package be.cobaltfilms.alphanote.domain

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MathEvaluatorTest {
    private val evaluator = MathEvaluator()

    private fun eval(expression: String): Double {
        val result = evaluator.evaluate(expression)
        assertNotNull("« $expression » devrait s'évaluer", result)
        return result!!
    }

    @Test fun basicExpression() = assertEquals(4.0, eval("2+2"), 1e-9)
    @Test fun parenthesesRespectPrecedence() = assertEquals(14.0, eval("(3+4)*2"), 1e-9)
    @Test fun percentageOf() = assertEquals(100.0, eval("50% of 200"), 1e-9)
    @Test fun percentageSubtraction() = assertEquals(80.0, eval("100 - 20%"), 1e-9)
    @Test fun functionsAndConstants() {
        assertEquals(4.0, eval("sqrt(16)"), 1e-9)
        assertEquals(3.0, eval("max(1, 3, 2)"), 1e-9)
        assertEquals(2.0, eval("log(100)"), 1e-9)
        assertEquals(Math.PI * 2, eval("2 pi"), 1e-9)
    }
    @Test fun factorialAndPower() {
        assertEquals(120.0, eval("5!"), 1e-9)
        assertEquals(512.0, eval("2^3^2"), 1e-9)
    }
    @Test fun implicitMultiplication() = assertEquals(14.0, eval("2(3+4)"), 1e-9)
    @Test fun decimalComma() = assertEquals(3.0, eval("1,5 * 2"), 1e-9)
    @Test fun unknownWordsAreIgnored() = assertEquals(8.0, eval("5 pommes + 3"), 1e-9)
    @Test fun unknownFunctionFails() = assertNull(evaluator.evaluate("foo(3)"))
    @Test fun divisionByZeroFails() = assertNull(evaluator.evaluate("1/0"))

    /** Imbrication bornée à 64 : 20 000 « ( » faisaient planter l'app (StackOverflowError). */
    @Test fun nestingDepthIsBoundedInsteadOfCrashing() {
        fun nested(n: Int, open: String = "(") = open.repeat(n) + "1" + ")".repeat(n)
        val max = MathEvaluator.MAX_DEPTH
        assertEquals(1.0, eval(nested(max)), 1e-9)
        assertNull(evaluator.evaluate(nested(max + 1)))
        assertNull(evaluator.evaluate(nested(20_000)))
        assertNull(evaluator.evaluate(nested(20_000, "sqrt(")))
        assertEquals(1.0, eval("-".repeat(max) + "1"), 1e-9)
        assertNull(evaluator.evaluate("-".repeat(20_000) + "1"))
        assertNull(evaluator.evaluate("1^".repeat(20_000) + "1"))
        assertEquals(1.0, eval("1^".repeat(max) + "1"), 1e-9)
        // Long mais plat : pas concerné par la borne.
        assertEquals(500.0, eval(List(500) { "(1)" }.joinToString("+")), 1e-9)
    }

    /**
     * Le tri des virgules de « max(3,5) » lit le texte une seule fois : 16 000 « max( » de suite
     * (64 000 caractères) prenaient plus d'une seconde, 64 000 près de vingt.
     */
    @Test fun minMaxArgumentPrePassIsLinear() {
        val start = System.nanoTime()
        assertNull(evaluator.evaluate("max(".repeat(64_000) + "1"))
        assertNull(evaluator.evaluate("max(1,2".repeat(8_000)))
        assertNull(evaluator.evaluate("max(1" + ",1".repeat(20_000)))
        assertTrue("trop lent : ${(System.nanoTime() - start) / 1_000_000} ms", System.nanoTime() - start < 3_000_000_000L)
        // Même résultat qu'avant sur les appels imbriqués.
        assertEquals(4.0, eval("max(1,2, max(3,4))"), 1e-9)
        assertEquals(2.0, eval("min(max(1,2),max(3,4),5,6)"), 1e-9)
        assertEquals(3.0, eval("max(max(1,2),3)"), 1e-9)
        assertEquals(5.0, eval("max(3,5)"), 1e-9)
        assertEquals(2.0, eval("max(1,5; 2)"), 1e-9)
    }

    /**
     * La note entière, pas seulement l'évaluateur : une longue ligne de « min( » imbriqués,
     * jamais fermés ou aux arguments sans fin se calcule vite (w2-m4). Mêmes lignes que
     * EvaluationTests.testLongLineOfMinCallsIsQuickInANote.
     */
    @Test fun longLineOfMinCallsIsQuickInANote() {
        val document = MathDocumentEvaluator(Converter(CurrencyRateService(persists = false)))
        val lines = listOf(
            "min(".repeat(16_000) + "1 =",
            "min(".repeat(4_000) + "1" + ")".repeat(4_000) + " =",
            "min(1,".repeat(8_000) + "2 =",
            "min(1" + ",1".repeat(20_000) + ") ="
        )
        val start = System.nanoTime()
        for (line in lines) document.evaluate("math\n$line")
        assertTrue("trop lent : ${(System.nanoTime() - start) / 1_000_000} ms", System.nanoTime() - start < 3_000_000_000L)
        assertEquals("min(max(1,2),max(3,4),5,6) = 2", document.evaluate("math\nmin(max(1,2),max(3,4),5,6) =").last().transformed)
    }
}
