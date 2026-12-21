package be.cobaltfilms.alphanote.ui.screens

import be.cobaltfilms.alphanote.ai.KeywordIntentRouter
import be.cobaltfilms.alphanote.ai.ModeDecision
import be.cobaltfilms.alphanote.ai.NoteMode
import be.cobaltfilms.alphanote.ai.RouteSource
import be.cobaltfilms.alphanote.domain.MathDocumentEvaluator
import be.cobaltfilms.alphanote.domain.MathInlineApplier
import be.cobaltfilms.alphanote.domain.NumberStyle
import be.cobaltfilms.alphanote.domain.MathEvaluator
import be.cobaltfilms.alphanote.domain.ReminderRequest
import be.cobaltfilms.alphanote.ui.screens.NoteViewModel.NoteEdit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDateTime

/** Demandes de la barre, appliquées sans IA : mêmes cas que CommandRequestTests.swift (macOS). */
class CommandRequestTest {
    private val evaluator = MathEvaluator()

    /** « 15 x 4 » : x entre deux nombres est le signe de multiplication (ai-12). */
    @Test
    fun timesWithAnXIsAnExpression() {
        assertEquals("15 x 4", NoteViewModel.strictExpression("combien font 15 x 4", evaluator))
        // Le bloc est écrit avec son résultat : l'éditeur montre la note sans la recalculer (w2-m1).
        assertEquals("math: Calcul\n15 x 4 = 60", NoteViewModel.mathContent("15 x 4 =", "", "", MathDocumentEvaluator()))
        assertEquals("3 x 12", NoteViewModel.numericFragment("3 x 12 stp", evaluator))
        // Un mot inconnu reste refusé : l'évaluateur l'ignorerait en silence.
        assertNull(NoteViewModel.strictExpression("aire d'un cercle de rayon 3", evaluator))
    }

    /** Calculs du métier (lot C) : la phrase est notée telle quelle, la note la calcule, sans IA. */
    @Test
    fun workCalculationsAreWrittenAsMathLines() {
        assertEquals("2 To à 400 Mo/s =", NoteViewModel.workCalculationLine("2 To à 400 Mo/s ?"))
        assertEquals("100 € HT en TTC =", NoteViewModel.workCalculationLine("100 € HT en TTC"))
        assertNull(NoteViewModel.workCalculationLine("copier les rushes à 400 Mo/s"))
        assertNull(NoteViewModel.workCalculationLine("2 To"))
        val evaluator = MathDocumentEvaluator(numberStyle = NumberStyle.DOT)
        assertEquals("math: Calcul\n2 To à 400 Mo/s = 1 h 23 min 20 s",
            NoteViewModel.mathContent("2 To à 400 Mo/s =", "", "", evaluator))
        assertEquals("math: Calcul\n01:00:00:00 + 00:00:10:12 à 25 fps = 01:00:10:12",
            NoteViewModel.mathContent(NoteViewModel.workCalculationLine("01:00:00:00 + 00:00:10:12 à 25 fps")!!, "", "", evaluator))
    }

    /**
     * Les mots d'appel ne sont pas écrits (revue S1), et le taux du réglage est écrit dans
     * une ligne de TVA quand il n'est pas 21 % (revue S3) ; la ligne garde ensuite son résultat.
     */
    @Test
    fun callWordsAreDroppedAndTheVatRateIsWritten() {
        assertEquals("100 HT en TTC (6 %) =", NoteViewModel.workCalculationLine("calcule 100 HT en TTC", vatRate = 6.0, style = NumberStyle.DOT))
        assertEquals("100 HT en TTC =", NoteViewModel.workCalculationLine("calcule 100 HT en TTC", vatRate = 21.0))
        assertEquals("1 Go en Mo =", NoteViewModel.workCalculationLine("convertis 1 Go en Mo", vatRate = 6.0))
        assertEquals("100 HT en TTC à 12 % =", NoteViewModel.workCalculationLine("calcule 100 HT en TTC à 12 %", vatRate = 6.0))
        assertNull(NoteViewModel.workCalculationLine("de 14h30 à 16h"))
        val evaluator = MathDocumentEvaluator(numberStyle = NumberStyle.DOT)
        val written = NoteViewModel.mathContent("100 HT en TTC (6 %) =", "", "", evaluator)
        assertEquals("math: Calcul\n100 HT en TTC (6 %) = 106", written)
        assertEquals(written, MathInlineApplier.withResults(written, evaluator))
    }

    /** Passer une note en math est une modification faite ici : ses résultats sont écrits tout de suite (w2-m1). */
    @Test
    fun switchingToMathWritesTheResults() {
        assertEquals(
            "math\nBudget\nloyer: 900\nloyer * 12 = 10800\n2 + 2 = 4",
            NoteViewModel.contentInMode("Budget\nloyer: 900\nloyer * 12 =\n2 + 2 = 5", NoteMode.MATH, MathDocumentEvaluator())
        )
    }

    /** Un rappel daté devient une ligne de rappel ordinaire sous le texte de la tâche (ai-3). */
    @Test
    fun datedReminderIsAnOrdinaryReminderLine() {
        val now = LocalDateTime.of(2026, 12, 20, 8, 0)
        val reminder = ReminderRequest.parse("rappel le 24 décembre 2030 à 18h : acheter du pain", now) as ReminderRequest.Reminder
        assertEquals("Acheter du pain\nrappel 2030-12-24 18:00 : notification, sonnerie, vibration", NoteViewModel.reminderContent(reminder))
        val bare = ReminderRequest.parse("réveille-moi mardi à 6h45", now) as ReminderRequest.Reminder
        assertEquals("Rappel\nrappel 2026-12-22 06:45 : notification, sonnerie, vibration", NoteViewModel.reminderContent(bare))
    }

    /**
     * Classée minuteur, une alarme sans jour, avec verbe et article, est armée
     * comme avant (branche TIMER de NoteViewModel.apply : pas de rappel, donc
     * parseTimerRequest) ; avec un jour, un rappel sans « Mets une » pour titre.
     * Mêmes cas que CommandRequestTests.testAlarmWithAVerbStaysAnAlarm (macOS).
     */
    @Test
    fun alarmWithAVerbStaysAnAlarm() {
        val now = LocalDateTime.of(2030, 12, 20, 8, 0)
        val cases = mapOf(
            "mets une alarme à 7h" to 7 * 3600, "règle un réveil à 6h30" to 6 * 3600 + 30 * 60,
            "programme une alarme à 6h45" to 6 * 3600 + 45 * 60, "mets-moi une alarme à 7h" to 7 * 3600
        )
        for ((question, seconds) in cases) {
            assertNull(question, ReminderRequest.parse(question, now))
            assertEquals(question, KeywordIntentRouter.TimerType.ALARM to seconds, KeywordIntentRouter.parseTimerRequest(question))
        }
        val dated = ReminderRequest.parse("mets une alarme demain à 7h", now) as ReminderRequest.Reminder
        assertEquals("Rappel\nrappel 2030-12-21 07:00 : notification, sonnerie, vibration", NoteViewModel.reminderContent(dated))
        val evening = ReminderRequest.parse("rappel demain à 9h : préparer le dîner de ce soir", now) as ReminderRequest.Reminder
        assertEquals("Préparer le dîner de ce soir\nrappel 2030-12-21 09:00 : notification, sonnerie, vibration", NoteViewModel.reminderContent(evening))
    }

    /** AlphaNote n'écrit pas de code : une demande d'écrire du code laisse une note de texte intacte (ai-19). */
    @Test
    fun writeCodeRequestLeavesATextNoteAlone() {
        assertTrue(NoteViewModel.codeEdit("écris une fonction python qui trie une liste", "Idées", "") is NoteEdit.Unchanged)
        assertEquals(NoteEdit.Update("code\nIdées"), NoteViewModel.codeEdit("passe cette note en code", "Idées", ""))
        assertEquals(NoteEdit.Update("code"), NoteViewModel.codeEdit("écris une fonction", "  ", ""))
        assertEquals(NoteEdit.Unchanged("La note est déjà en code."), NoteViewModel.codeEdit("en code", "code\nx", "code"))
    }

    /** L'échec du serveur est dit, quelle que soit la source qui a répondu à sa place (ai-6). */
    @Test
    fun serverFailureIsShownWhateverTheSource() {
        val local = ModeDecision(NoteMode.LIST, RouteSource.LOCAL, "Le serveur de décision n'a pas répondu.")
        assertEquals("Mode LISTE via modèle local — Liste écrite. (JEV : Le serveur de décision n'a pas répondu.)",
            NoteViewModel.routeMessage(local, "Liste écrite."))
        assertEquals("Mode LISTE via JEV — Liste écrite.", NoteViewModel.routeMessage(ModeDecision(NoteMode.LIST, RouteSource.JEV), "Liste écrite."))
    }
}
