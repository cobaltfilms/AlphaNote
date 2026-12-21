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
        val fileNow = LocalDateTime.parse(vectors.getString("now"), stamp)
        val cases = vectors.getJSONArray("cases")
        assertTrue(cases.length() > 20)
        // Tous les écarts d'un coup, comme côté Swift, pour comparer les deux lectures.
        val failures = mutableListOf<String>()
        for (index in 0 until cases.length()) {
            val item = cases.getJSONObject(index)
            val question = item.getString("question")
            // Un cas peut porter sa propre heure de demande.
            val now = if (item.has("now")) LocalDateTime.parse(item.getString("now"), stamp) else fileNow
            // Et son fuseau : « now » est lu dans ce fuseau (heure sautée de mars : 02:30 reste écrit 02:30).
            val result = if (item.has("zone")) ReminderRequest.parse(question, now, zone = java.time.ZoneId.of(item.getString("zone")))
                else ReminderRequest.parse(question, now)
            val asks = item.optJSONObject("asks")
            when {
                asks != null -> {
                    if (result !is ReminderRequest.Ask) { failures += "$question : attendu une question, obtenu $result"; continue }
                    val q = result.question
                    val labels = (0 until asks.getJSONArray("labels").length()).map { asks.getJSONArray("labels").getString(it) }
                    val options = (0 until asks.getJSONArray("options").length()).map { asks.getJSONArray("options").getString(it) }
                    val other = if (asks.isNull("other")) null else asks.getString("other")
                    val got = listOf(q.kind.name.lowercase(), q.options.map { it.format(stamp) }, q.other?.format(stamp), q.text,
                        q.prompt(now), q.options.map { q.label(it, now) })
                    val expected = listOf(asks.getString("kind"), options, other, item.getString("text"), asks.getString("prompt"), labels)
                    if (got != expected) failures += "$question : attendu $expected, obtenu $got"
                    // Rappel répété sans heure : la répétition est gardée.
                    val repeat = if (asks.has("repeat")) asks.getString("repeat") else null
                    if (q.repeating?.text != repeat) failures += "$question : répétition attendue $repeat, obtenue ${q.repeating?.text}"
                }
                item.optBoolean("none") ->
                    if (result != null) failures += "$question : attendu rien, obtenu $result"
                item.optBoolean("unreadable") -> when {
                    result !is ReminderRequest.Unreadable -> failures += "$question : attendu illisible, obtenu $result"
                    // Ce que le message de refus doit contenir.
                    !result.reason.contains(item.optString("says")) ->
                        failures += "$question : « ${result.reason} » ne contient pas ${item.optString("says")}"
                }
                item.has("alarm") -> {
                    // Alarme répétée (note minuteur) : l'heure, et les jours sous leur forme écrite.
                    if (result !is ReminderRequest.Alarm) { failures += "$question : attendu une alarme répétée, obtenu $result"; continue }
                    val rule = if (result.days.size == 7) ReminderRepeat(ReminderRepeat.Rule.Days(1)) else ReminderRepeat(ReminderRepeat.Rule.Weekly(result.days))
                    val got = "%02d:%02d".format(result.clock / 3600, result.clock % 3600 / 60) + " " + rule.text
                    val expected = item.getString("alarm") + " " + item.getString("repeat")
                    if (got != expected) failures += "$question : attendu $expected, obtenu $got"
                }
                result !is ReminderRequest.Reminder -> failures += "$question : attendu un rappel, obtenu $result"
                result.at.format(stamp) != item.getString("at") || result.text != item.getString("text") ->
                    failures += "$question : attendu ${item.getString("at")} « ${item.getString("text")} », " +
                        "obtenu ${result.at.format(stamp)} « ${result.text} »"
                else -> {
                    // Rappel répété : la répétition et la date de fin, sous leur forme écrite ; un rappel simple n'en a pas.
                    val repeat = if (item.has("repeat")) item.getString("repeat") else null
                    val until = if (item.has("until")) "jusqu'au " + item.getString("until") else null
                    if (result.repeating?.text != repeat || result.repeating?.untilText != until) {
                        failures += "$question : attendu ${repeat ?: "sans répétition"} ${until.orEmpty()}, obtenu ${result.repeating?.pieces}"
                    }
                }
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

    /** « dans 20 minutes » à 08:00:30 : 08:21, jamais avant l'heure dite. */
    @Test
    fun durationRoundsUpToTheNextMinute() {
        val now = LocalDateTime.parse("2026-12-20 08:00", stamp).plusSeconds(30)
        val result = ReminderRequest.parse("dans 20 minutes sortir le linge", now)
        assertTrue("$result", result is ReminderRequest.Reminder)
        result as ReminderRequest.Reminder
        assertEquals("2026-12-20 08:21", result.at.format(stamp))
        assertEquals("Sortir le linge", result.text)
    }

    /** Sans mot d'appel, seule la durée en tête de phrase fait un rappel ; les questions passent aussi la règle de la barre. */
    @Test
    fun durationFormAndQuestionsPassTheMarkerRule() {
        val now = LocalDateTime.parse("2026-12-20 08:00", stamp)
        assertNotNull(ReminderRequest.parse("dans 20 minutes sortir le linge", now, requireMarker = true))
        assertNotNull(ReminderRequest.parse("rappelle-moi d'appeler Marc", now, requireMarker = true))
        assertNull(ReminderRequest.parse("appeler Marc demain", now, requireMarker = true))
    }

    /**
     * « dans 1 heure » la nuit du passage à l'heure d'été (Bruxelles) : une
     * vraie heure plus tard, 01:30 → 03:30 ; même règle que Mac.
     */
    @Test
    fun durationCountsRealElapsedTimeAcrossDST() {
        val zone = java.time.ZoneId.of("Europe/Brussels")
        val now = LocalDateTime.parse("2027-03-28 01:30", stamp)
        val result = ReminderRequest.parse("dans 1 heure sortir le chien", now, zone = zone)
        assertTrue("$result", result is ReminderRequest.Reminder)
        result as ReminderRequest.Reminder
        assertEquals("2027-03-28 03:30", result.at.format(stamp))
        assertEquals(3600L, java.time.Duration.between(now.atZone(zone), result.at.atZone(zone)).seconds)
    }

    /** Décision 8 : sonnerie, vibration et notification. */
    @Test
    fun defaultKindsRingVibrateAndNotify() {
        assertEquals(setOf(ReminderKind.NOTIFICATION, ReminderKind.SONNERIE, ReminderKind.VIBRATION), ReminderRequest.DEFAULT_KINDS)
    }

    @Test
    fun describeNamesTheDayInFrench() {
        assertEquals("lundi 21 décembre à 09:00", ReminderRequest.describe(LocalDateTime.parse("2026-12-21 09:00", stamp)))
    }
}
