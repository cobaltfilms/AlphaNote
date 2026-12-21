package be.cobaltfilms.alphanote.domain

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter

/**
 * Lecture des demandes de rappel daté (« rappelle-moi … demain à 9h »).
 * Mêmes cas que ReminderRequestTests.swift : docs/vectors/reminder-requests.json.
 */
class ReminderRequestTest {
    private val stamp = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm")

    private fun vectors(): JSONObject {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/reminder-requests.json")
            if (file.isFile) return JSONObject(file.readText())
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/reminder-requests.json introuvable depuis ${System.getProperty("user.dir")}")
    }

    @Test
    fun sharedVectors() {
        val vectors = vectors()
        val now = LocalDateTime.parse(vectors.getString("now"), stamp)
        val cases = vectors.getJSONArray("cases")
        assertTrue(cases.length() > 20)
        // Tous les écarts d'un coup, comme côté Swift, pour comparer les deux lectures.
        val failures = mutableListOf<String>()
        for (index in 0 until cases.length()) {
            val item = cases.getJSONObject(index)
            val question = item.getString("question")
            val result = ReminderRequest.parse(question, now)
            when {
                item.optBoolean("none") ->
                    if (result != null) failures += "$question : attendu rien, obtenu $result"
                item.optBoolean("unreadable") -> when {
                    result !is ReminderRequest.Unreadable -> failures += "$question : attendu illisible, obtenu $result"
                    // Ce que le message de refus doit contenir.
                    !result.reason.contains(item.optString("says")) ->
                        failures += "$question : « ${result.reason} » ne contient pas ${item.optString("says")}"
                }
                result !is ReminderRequest.Reminder -> failures += "$question : attendu un rappel, obtenu $result"
                result.at.format(stamp) != item.getString("at") || result.text != item.getString("text") ->
                    failures += "$question : attendu ${item.getString("at")} « ${item.getString("text")} », " +
                        "obtenu ${result.at.format(stamp)} « ${result.text} »"
            }
        }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    /** Sans « rappel » explicite, une phrase classée texte n'est pas lue comme un rappel. */
    @Test
    fun markerCanBeRequired() {
        val now = LocalDateTime.parse("2026-12-20 08:00", stamp)
        assertNull(ReminderRequest.parse("demain à 9h réunion", now, requireMarker = true))
        assertNotNull(ReminderRequest.parse("rappel demain à 9h : réunion", now, requireMarker = true))
    }

    @Test
    fun describeNamesTheDayInFrench() {
        assertEquals("lundi 21 décembre à 09:00", ReminderRequest.describe(LocalDateTime.parse("2026-12-21 09:00", stamp)))
    }
}
