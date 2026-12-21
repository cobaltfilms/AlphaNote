package be.cobaltfilms.alphanote.ai

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class FormulaDraftFeatureTest {
    private val config = JEVConfig("http://test", 1000)

    /** Demande annulée pendant la rédaction : l'annulation remonte, rien n'est écrit (ai-10). */
    @Test
    fun cancelledDraftIsNotAServerFailure() {
        assertThrows(CancellationException::class.java) {
            runBlocking {
                FormulaDraftFeature.draft("aire d'un carré de côté 2", config, JEVTransport { _, _, _, _ -> throw CancellationException("annulée") })
            }
        }
    }

    private fun chatCompletion(content: String) = JSONObject()
        .put("model", "/models/Qwen3-8B-Q4_K_M.gguf")
        .put("choices", JSONArray().put(JSONObject().put("message", JSONObject().put("role", "assistant").put("content", content))))
        .toString()

    @Test
    fun parseLinesStripsThinkAndFences() {
        val outcome = FormulaDraftFeature.parseLines("<think>\n</think>\n```json\n{\"lignes\": [\"pi * 3^2 =\"]}\n```")
        assertEquals(JEVOutcome.Ok(listOf("pi * 3^2 =")), outcome)
    }

    @Test
    fun validFormulaWithVariablesIsAccepted() {
        assertNull(FormulaDraftFeature.validate(listOf("taux: 0.03 / 12", "mois: 20 * 12", "200000 * taux / (1 - (1 + taux)^(-mois)) =")))
    }

    @Test
    fun namedResultLineIsAccepted() {
        assertNull(FormulaDraftFeature.validate(listOf("rayon: 3", "aire: pi * rayon^2 =")))
    }

    @Test
    fun unknownWordIsRejected() {
        // L'évaluateur ignorerait « rayon » et rendrait 9 : on refuse.
        assertNotNull(FormulaDraftFeature.validate(listOf("pi * rayon^2 =")))
    }

    @Test
    fun missingResultLineAndReservedNameAreRejected() {
        assertNotNull(FormulaDraftFeature.validate(listOf("r: 3")))
        assertNotNull(FormulaDraftFeature.validate(listOf("sqrt: 3", "sqrt * 2 =")))
    }

    @Test
    fun draftHappyPathKeepsModelName() = runBlocking {
        val transport = JEVTransport { _, _, _, _ -> chatCompletion("""{"lignes": ["pi * 3^2 ="]}""") }
        val outcome = FormulaDraftFeature.draft("aire d'un cercle de rayon 3", config, transport)
        assertEquals(JEVOutcome.Ok(FormulaDraftFeature.Draft(listOf("pi * 3^2 ="), "Qwen3-8B-Q4_K_M.gguf")), outcome)
    }

    @Test
    fun draftWithUnknownWordIsAFrankError() = runBlocking {
        val transport = JEVTransport { _, _, _, _ -> chatCompletion("""{"lignes": ["pi * rayon^2 ="]}""") }
        val outcome = FormulaDraftFeature.draft("aire d'un cercle de rayon 3", config, transport)
        assertTrue(outcome is JEVOutcome.Erreur && outcome.message.contains("rayon"))
    }

    // ---- Rien d'inventé ----

    private val debtQuestion = "combien de temps pour rembourser lea et Matthieu à qui je dois 5000€ chacun"
    private val inventedPayment = listOf("total_debt: 5000 * 2", "monthly_payment: 150 + 150", "time: total_debt / monthly_payment =")

    /**
     * Le cas signalé par Paul : la mensualité (150 + 150) n'était nulle part
     * dans la demande, la formule se calculait quand même (33.3333).
     */
    @Test
    fun inventedMonthlyPaymentIsRejected() {
        assertNull("sans la demande, seule la forme est contrôlée", FormulaDraftFeature.validate(inventedPayment))
        assertEquals("valeur absente de la demande « 150 »", FormulaDraftFeature.validate(inventedPayment, debtQuestion))
    }

    @Test
    fun inventedRateIsRejected() {
        val lines = listOf("taux: 0.03 / 12", "mois: 5000 * 2 * taux =")
        assertEquals("valeur absente de la demande « 0.03 »", FormulaDraftFeature.validate(lines, debtQuestion))
    }

    @Test
    fun numbersFromTheQuestionAreAccepted() {
        val cases = listOf(
            "$debtQuestion si je donne 200 € par mois à chacun" to listOf("total: 5000 + 5000", "mensuel: 200 + 200", "mois: total / mensuel ="),
            "mensualité d'un prêt de 200 000 € à 3 % sur 20 ans" to listOf("taux: 0.03 / 12", "mois: 20 * 12", "200000 * taux / (1 - (1 + taux)^(-mois)) ="),
            "prix de 3 pizzas à 12,50 € avec 15 % de pourboire" to listOf("prix: 3 * 12.50", "total: prix * 1.15 ="),
            "prix TTC de 250 € hors taxe avec 21 % de TVA" to listOf("ttc: 250 * (1 + 0.21) ="),
            "prix après 20 % de remise sur 80 €" to listOf("80 * 0.8 ="),
            "distance parcourue en 1 h 30 à 90 km/h" to listOf("1.5 * 90 ="),
            "volume en litres d'une cuve de 2 m sur 3 m sur 1,5 m" to listOf("volume_m3: 2 * 3 * 1.5", "litres: volume_m3 * 1000 ="),
        )
        for ((question, lines) in cases) assertNull(question, FormulaDraftFeature.validate(lines, question))
    }

    @Test
    fun universalConstantsAreAccepted() {
        assertNull(FormulaDraftFeature.validate(listOf("7 * 24 * 60 * 60 ="), "combien de secondes dans une semaine"))
        assertNull(FormulaDraftFeature.validate(listOf("sqrt(2 * 10 / 9.81) ="), "temps de chute d'un objet lâché de 10 m"))
        assertNull(FormulaDraftFeature.validate(listOf("rayon: 3", "aire: pi * rayon^2 ="), "aire d'un cercle de rayon 3"))
    }

    /** Un nombre écrit en lettres ne se relit pas : la demande n'est pas contrôlée. */
    @Test
    fun spelledOutNumbersAreNotChecked() {
        assertNull(FormulaDraftFeature.validate(listOf("250 * 4 ="), "prix de quatre billets à deux cent cinquante euros"))
    }

    @Test
    fun missingDataAnswerIsAFrankError() {
        assertEquals(
            JEVOutcome.Erreur("Il manque une donnée pour calculer : le montant remboursé chaque mois."),
            FormulaDraftFeature.parseLines("""{"manque": "le montant remboursé chaque mois"}"""),
        )
        // Une formule accompagnée d'un « manque » vide reste une formule.
        assertEquals(JEVOutcome.Ok(listOf("pi * 3^2 =")), FormulaDraftFeature.parseLines("""{"manque": "", "lignes": ["pi * 3^2 ="]}"""))
    }

    @Test
    fun draftWithInventedValueIsAFrankError() = runBlocking {
        val answer = JSONObject().put("lignes", JSONArray(inventedPayment)).toString()
        val outcome = FormulaDraftFeature.draft(debtQuestion, config, JEVTransport { _, _, _, _ -> chatCompletion(answer) })
        assertTrue(outcome is JEVOutcome.Erreur && outcome.message.contains("150"))
    }

    @Test
    fun promptForbidsInventingData() {
        assertTrue(FormulaDraftFeature.systemPrompt.contains("N'invente jamais une donnée"))
        assertTrue(FormulaDraftFeature.systemPrompt.contains("""{"manque":"""))
    }
}
