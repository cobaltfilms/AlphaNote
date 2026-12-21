package be.cobaltfilms.alphanote.ai

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Ce que fait Entrée dans la barre : les règles du code, mêmes cas que
 * CommandRuleVectorTests.swift (docs/vectors/command-bar-v1.json). Tous les écarts sont listés d'un coup.
 */
class CommandRulesVectorTest {
    private fun vectors(name: String): JSONObject {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/$name")
            if (file.isFile) return JSONObject(file.readText())
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/$name introuvable depuis ${System.getProperty("user.dir")}")
    }

    @Test
    fun commandBarRules() {
        val cases = vectors("command-bar-v1.json").getJSONArray("cases")
        assertTrue(cases.length() > 40)
        val failures = mutableListOf<String>()
        for (index in 0 until cases.length()) {
            val item = cases.getJSONObject(index)
            val question = item.getString("question")
            val expected = item.getString("rule")
            val got = CommandRule.match(question)?.raw ?: "inbox"
            if (got != expected) failures += "« $question » : attendu $expected, obtenu $got"
        }
        assertEquals(emptyList<String>(), failures)
    }

    /** Les mots d'appel sont des mots entiers : avant, « journaliste » appelait une liste et « réveillon » un minuteur. */
    @Test
    fun markersAreWholeWords() {
        assertFalse(KeywordIntentRouter.isListRequest("le journaliste a rappelé", null))
        assertFalse(KeywordIntentRouter.isTimerRequest("réveillon chez Anne", null))
        assertFalse(KeywordIntentRouter.isMathRequest("Mathilde arrive vendredi", null))
        assertTrue(KeywordIntentRouter.isListRequest("ma liste de courses", null))
        assertTrue(KeywordIntentRouter.isTimerRequest("réveille-moi tôt", null))
        assertTrue(KeywordIntentRouter.isMathRequest("calcule 2 fois 3", null))
    }

    /** « dans 20 minutes » était lu comme la conversion « 20 m in utes », et « 3 x 12 » n'était pas un calcul. */
    @Test
    fun pluralMinutesAndTimesSign() {
        assertTrue(KeywordIntentRouter.isTimerRequest("dans 20 minutes sortir le linge", null))
        assertTrue(KeywordIntentRouter.isMathRequest("3 x 12", null))
    }

    /**
     * Une règle : un mot d'appel, ou la phrase entière sous une forme stricte.
     * Les motifs lâches (une heure, un « 12-14 », trois virgules dans une phrase) ne décident plus.
     */
    @Test
    fun strictFormsOnly() {
        for (question in listOf("à 20h", "25 min", "7:30", "midi", "dans 10 minutes", "1h30", "wake me in 20 minutes")) {
            assertEquals(question, CommandRule.TIMER, CommandRule.match(question))
        }
        for (question in listOf("1920x1080", "24/12 =", "3 x 12", "(2 + 3) * 4", "12 km to mi", "10 kg en lb =")) {
            assertEquals(question, CommandRule.MATH, CommandRule.match(question))
        }
        assertEquals(CommandRule.LIST, CommandRule.match("pain, lait, beurre"))
        // Lot B : la durée en tête de phrase est un rappel avec les mots.
        assertEquals(CommandRule.REMINDER, CommandRule.match("dans 20 minutes sortir le linge"))
        for (question in listOf("dîner chez Anne à 20h", "sortir le linge dans 20 minutes", "Anne arrive le 24/12", "rdv 12-14 mars",
            "écran 1920x1080", "Anne, Marc, Léa viennent samedi", "pommes, une grosse pastèque bien mûre, poires", "marmiton.org/recettes/crepes", "notes.md")) {
            assertEquals(question, null, CommandRule.match(question))
        }
        assertTrue(CommandRule.isItemsOnly("Pain, lait, beurre"))
        assertFalse(CommandRule.isItemsOnly("pain, Lait, beurre"))
    }
}
