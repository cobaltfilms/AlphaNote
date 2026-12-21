package be.cobaltfilms.alphanote.reminders

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter

/**
 * Texte d'une notification de rappel, écran verrouillé compris (décision 7).
 * Mêmes cas que ReminderBarTests.swift : docs/vectors/reminder-notifications.json.
 */
class ReminderNotificationTextTest {
    private val stamp = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm")

    private fun vectors(): JSONObject {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/reminder-notifications.json")
            if (file.isFile) return JSONObject(file.readText())
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/reminder-notifications.json introuvable")
    }

    @Test
    fun sharedVectors() {
        val cases = vectors().getJSONArray("cases")
        assertTrue(cases.length() >= 5)
        for (index in 0 until cases.length()) {
            val item = cases.getJSONObject(index)
            val text = ReminderNotificationText.build(
                item.getString("words"), LocalDateTime.parse(item.getString("at"), stamp), item.getBoolean("showWords")
            )
            val case = item.toString()
            assertEquals(case, item.getString("title"), text.title)
            assertEquals(case, item.getString("body"), text.body)
            assertEquals(case, item.getBoolean("showWords"), text.publicVisibility)
        }
    }

    /** Un rappel manqué garde son texte ; réglage désactivé, ses mots ne sont nulle part dans la notification. */
    @Test
    fun missedReminderHidesTheWordsToo() {
        val missed = ReminderScheduler.missedText(LocalDateTime.parse("2026-12-21 09:00", stamp), java.time.LocalDate.of(2026, 12, 21))
        val text = ReminderNotificationText.build("Dentiste", missed, showWords = false)
        assertEquals(ReminderNotificationText.GENERIC_TITLE, text.title)
        assertFalse(text.body.contains("Dentiste"))
        assertEquals(androidx.core.app.NotificationCompat.VISIBILITY_PRIVATE, ReminderScheduler.visibility(text))
        val shown = ReminderNotificationText.build("Dentiste", missed, showWords = true)
        assertEquals("Dentiste", shown.title)
        assertEquals(missed, shown.body)
        assertEquals(androidx.core.app.NotificationCompat.VISIBILITY_PUBLIC, ReminderScheduler.visibility(shown))
    }

    /** Minuteurs et alarmes : le titre de la note seulement si le réglage le permet. */
    @Test
    fun timerNotificationsFollowTheSetting() {
        assertEquals("AlphaNote", TimerNotificationText.ringing("Œufs", showWords = false))
        assertEquals("Œufs", TimerNotificationText.ringing("Œufs", showWords = true))
        assertEquals("AlphaNote", TimerNotificationText.ringing("  ", showWords = true))
        assertEquals("AlphaNote", TimerNotificationText.ringing(null, showWords = true))
        assertEquals("le téléphone était éteint", TimerNotificationText.missed("Réveil", showWords = false))
        assertEquals("Réveil — le téléphone était éteint", TimerNotificationText.missed("Réveil", showWords = true))
    }
}
