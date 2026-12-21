package be.cobaltfilms.alphanote.domain

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ConverterTest {
    private val rates = CurrencyRateService(persists = false).also { it.fetcher = { null } } // jamais de réseau
    private val converter = Converter(rates)

    @Test fun lengthConversion() = assertEquals("1000 m", converter.convert("1 km to m"))
    @Test fun temperatureUsesOffset() = assertEquals("86 °F", converter.convert("30 c to f"))
    @Test fun fahrenheitToCelsius() {
        val result = converter.convert("100 f to c")
        assertTrue(result?.startsWith("37.7778") == true)
        assertTrue(result?.endsWith("°C") == true)
    }
    @Test fun durationConversion() = assertEquals("120 min", converter.convert("2 h to min"))
    @Test fun invalidExpression() = assertNull(converter.convert("bonjour le monde"))
    @Test fun currencyUsesCachedRatesOnly() {
        assertNull(converter.convert("100 usd to eur"))
        rates.seed("USD", mapOf("EUR" to 0.92))
        assertEquals("92 EUR", converter.convert("100 usd to eur"))
        assertEquals("92 EUR", converter.convert("$100 to EUR"))
    }
    @Test fun currencyProviderParsing() {
        val frankfurter = CurrencyRateService.PROVIDERS[0].parse("""{"base":"EUR","rates":{"USD":1.08}}""")
        assertEquals(1.08, frankfurter!!["USD"]!!, 1e-9)
        val erapi = CurrencyRateService.PROVIDERS[1].parse("""{"result":"success","rates":{"USD":1.08}}""")
        assertEquals(1.08, erapi!!["USD"]!!, 1e-9)
        assertNull(CurrencyRateService.PROVIDERS[1].parse("""{"result":"error"}"""))
    }

    // ---- Fournisseurs réunis, taux indisponible, essais espacés (miroir de EvaluationTests.swift) ----

    private fun service(frankfurter: String?, erapi: String?, calls: MutableList<String> = mutableListOf()) =
        CurrencyRateService(persists = false).also {
            it.fetcher = { url ->
                calls.add(url)
                if (url.contains("frankfurter")) frankfurter else erapi
            }
        }

    /** MAD, XOF, TND, AED… ne sont pas chez Frankfurter : « 100 EUR to MAD » restait sur « … » pour toujours. */
    @Test fun providersAreMergedSoCurrenciesMissingFromFrankfurterConvert() {
        val service = service(
            """{"base":"EUR","rates":{"USD":1.1}}""",
            """{"result":"success","rates":{"USD":1.2,"MAD":10.8}}"""
        )
        val snapshot = service.refresh("EUR")
        assertEquals(1.1, snapshot!!.rates["USD"]!!, 1e-12) // Frankfurter d'abord
        assertEquals(10.8, snapshot.rates["MAD"]!!, 1e-12)
        assertFalse(snapshot.partial)
        val converter = Converter(service)
        assertEquals("1080 MAD", converter.convert("100 EUR to MAD"))
        // Les deux ont répondu : une devise qu'aucun ne cote n'attend plus un taux.
        assertTrue(service.isUnavailable("EUR", "NOK"))
        assertFalse(service.isUnavailable("EUR", "MAD"))
        assertEquals("10 EUR to NOK = ⚠︎ taux indisponible", MathDocumentEvaluator(converter).transformed("10 EUR to NOK ="))
    }

    @Test fun aMissingQuoteIsNotUnavailableWhileAProviderIsDown() {
        val service = service("""{"base":"EUR","rates":{"USD":1.1}}""", null)
        assertTrue(service.refresh("EUR")!!.partial)
        assertNull(service.rate("EUR", "MAD"))
        assertFalse(service.isUnavailable("EUR", "MAD"))
        assertEquals(1.1, service.rate("EUR", "USD")!!, 1e-12)
    }

    @Test fun refreshAttemptsAreSpacedAndLimitedToKnownCurrencies() {
        val calls = mutableListOf<String>()
        val service = service(null, null, calls)
        // « abc » n'est pas une devise : jamais de requête.
        service.requestRefresh("ABC")
        Thread.sleep(200)
        assertEquals(0, calls.size)
        // Un essai échoué (2 fournisseurs) puis une demande immédiate : pas de nouvelle requête.
        service.refresh("CHF")
        assertEquals(2, calls.size)
        service.requestRefresh("CHF")
        Thread.sleep(200)
        assertEquals("une minute entre deux essais pour une même devise", 2, calls.size)
    }

    // ---- Conversions : plus de plantage, unités communes ----

    @Test fun hugeConversionsAreWrittenInFullAndInfinityIsRejected() {
        // 15 chiffres significatifs, puis des zéros : pas les chiffres du binaire (w2-m2).
        assertEquals("100000000000000000000000000 mm", converter.convert("100000000000000000000 km to mm"))
        assertNull(converter.convert("1e308 km to mm"))
        assertEquals("-100000000000000000000", MathDocumentEvaluator.format(-1e20))
    }

    @Test fun bothPlatformsShareOneUnitTable() {
        assertEquals("120 min", converter.convert("2 h to min"))
        assertEquals("1000 kg", converter.convert("1 t to kg"))
        assertEquals("10 ml", converter.convert("1 cl to ml"))
        assertEquals("3 tsp", converter.convert("1 tbsp to tsp"))
        assertEquals("6.3503 kg", converter.convert("1 st to kg"))
        assertEquals("1000 l", converter.convert("1 m³ to l"))
        assertEquals("236.5882 ml", converter.convert("1 cup to ml")) // tasse américaine, comme Mac
        assertEquals("0.4536 kg", converter.convert("1 lb to kg"))
    }

    @Test fun ambiguousInIsReadAsInchesBeforeTo() {
        assertEquals("25.4 cm", converter.convert("10 in to cm"))
        assertEquals("3.937 in", converter.convert("10 cm in in"))
        assertNull(converter.convert("10 km + 5 km to mi")) // le calcul se fait au niveau du document
        assertEquals("10 km + 5 km to mi = 9.3206 mi", MathDocumentEvaluator(converter).transformed("10 km + 5 km to mi ="))
    }

    /**
     * Un cache sans le champ « partial » (écrit avant lui, ou par une version qui ne l'écrivait
     * que vrai) ne dit pas si les deux fournisseurs ont répondu : il est lu comme partiel. Une
     * devise absente est redemandée, au lieu d'être « indisponible » pendant une heure (w2-m6).
     * Le champ est désormais toujours écrit. Même scénario que
     * EvaluationTests.testCacheWithoutPartialFieldIsReadAsPartial.
     */
    @Test fun cacheWithoutPartialFieldIsReadAsPartial() {
        val calls = java.util.Collections.synchronizedList(mutableListOf<String>())
        val service = CurrencyRateService(persists = false).apply { fetcher = { url -> calls += url; null } }
        service.load("""{"USD":{"fetchedAt":${System.currentTimeMillis()},"rates":{"EUR":0.9}}}""")
        assertEquals(0.9, service.rate("USD", "EUR")!!, 1e-9)
        assertEquals("taux présent et frais : pas de requête", 0, calls.size)
        assertFalse("elle peut venir au prochain essai", service.isUnavailable("USD", "MAD"))
        assertNull(service.rate("USD", "MAD"))
        val deadline = System.currentTimeMillis() + 2_000
        while (calls.size < 2 && System.currentTimeMillis() < deadline) Thread.sleep(20)
        assertEquals("la devise absente est redemandée aux deux fournisseurs", 2, calls.size)

        val complete = CurrencyRateService(persists = false).apply { seed("USD", mapOf("EUR" to 0.9)) }
        assertTrue("instantané complet : pas cotée", complete.isUnavailable("USD", "MAD"))
        val written = service.encode(mapOf("USD" to CurrencyRateService.Snapshot("USD", 1L, mapOf("EUR" to 0.9))))
        assertTrue(written.contains("\"partial\":false"))
        val partial = service.encode(mapOf("USD" to CurrencyRateService.Snapshot("USD", 1L, mapOf("EUR" to 0.9), partial = true)))
        assertTrue(service.decode(partial).getValue("USD").partial)
    }
}
