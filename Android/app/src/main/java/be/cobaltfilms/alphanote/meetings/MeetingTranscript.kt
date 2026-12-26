package be.cobaltfilms.alphanote.meetings

import be.cobaltfilms.alphanote.ai.KeywordIntentRouter
import be.cobaltfilms.alphanote.domain.ExternalText
import be.cobaltfilms.alphanote.domain.NoteAttachments
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import java.io.File
import java.time.Instant
import java.time.OffsetDateTime
import java.time.temporal.ChronoUnit

/**
 * La transcription d'une réunion (0.11.0, docs/REUNIONS.md) : des passages
 * horodatés, avec qui parle quand deux pistes ont été enregistrées (sur Mac ;
 * ici, une seule). Elle vit dans un fichier joint à la note
 * (`<uuid>.transcript.json`), pas dans son texte. Même format qu'Apple
 * (Meetings/MeetingTranscript.swift) ; cas partagés : docs/vectors/meetings-v1.json.
 */
data class MeetingTranscript(
    /** Le fichier audio de la même note (son nom de pièce jointe). */
    val audio: String,
    val startedAt: Instant,
    val duration: Double,
    /** Langue transcrite (« fr-BE »). */
    val locale: String,
    val segments: List<Segment>,
    /** Les noms donnés aux voix par l'utilisateur (« 2 » : « Karim »). */
    val voices: Map<String, String> = emptyMap()
) {
    enum class Speaker(val key: String, val label: String) {
        /** Le micro de l'appareil. */
        ME("me", "Moi"),
        /** Le son du Mac : les participants à distance. */
        OTHERS("others", "Les autres")
    }

    data class Segment(
        /** Secondes depuis le début de l'enregistrement. */
        val start: Double,
        val end: Double,
        /** Null : une seule piste, on ne sait pas qui parle. */
        val who: Speaker?,
        val text: String,
        /** Une voix parmi plusieurs de la même piste, à partir de 1 (distinguées sur Mac et iPhone) ; null : une seule. */
        val voice: Int? = null
    )

    // ---- Qui parle ----

    /** « Karim », « Voix 2 », « Moi », « Les autres » ; null : on ne sait pas. */
    fun label(segment: Segment): String? =
        segment.voice?.let { voices[it.toString()] ?: "Voix $it" } ?: segment.who?.label

    /** Le même texte, une voix renommée ; un nom vide revient à « Voix 2 ». */
    fun naming(voice: Int, name: String): MeetingTranscript {
        val clean = cleanName(name)
        return copy(voices = if (clean.isEmpty()) voices - voice.toString() else voices + (voice.toString() to clean))
    }

    fun line(paragraph: Segment): String =
        "[${clock(paragraph.start)}] " + label(paragraph)?.let { "$it : " }.orEmpty() + paragraph.text

    // ---- Fichier ----

    fun encoded(): String = JsonObject(sortedMapOf<String, JsonElement>(
        "audio" to JsonPrimitive(audio),
        "duration" to number(duration),
        "locale" to JsonPrimitive(locale),
        "segments" to JsonArray(segments.map(::encode)),
        // Sans fraction de seconde : le Mac et l'iPhone la refusent.
        "startedAt" to JsonPrimitive(startedAt.truncatedTo(ChronoUnit.SECONDS).toString()),
        "version" to JsonPrimitive(VERSION)
    ).apply {
        if (voices.isNotEmpty()) put("voices", JsonObject(voices.toSortedMap().mapValues { JsonPrimitive(it.value) }))
    }).toString()

    // ---- Texte ----

    /**
     * Les passages, nettoyés, mis dans l'ordre et regroupés : deux passages qui
     * se suivent, de la même personne, forment un paragraphe d'une minute au plus.
     */
    val paragraphs: List<Segment> by lazy {
        val result = mutableListOf<Segment>()
        for (segment in segments.sortedBy { it.start }) {
            val text = ExternalText.cleanedLines(segment.text).joinToString(" ")
            if (text.isEmpty()) continue
            val last = result.lastOrNull()
            if (last != null && last.who == segment.who && last.voice == segment.voice && segment.start - last.end < 3 && segment.end - last.start <= 60) {
                result[result.lastIndex] = last.copy(text = last.text + " " + text, end = maxOf(last.end, segment.end))
            } else {
                result += segment.copy(text = text)
            }
        }
        result
    }

    /** Le texte montré, copié et donné au moteur du compte rendu. */
    val plainText: String get() = paragraphs.joinToString("\n", transform = ::line)

    companion object {
        const val VERSION = 1

        /** Null : illisible, ou d'une version inconnue. */
        fun decode(raw: String): MeetingTranscript? = runCatching {
            val json = Json.parseToJsonElement(raw) as JsonObject
            if ((json.getValue("version") as JsonPrimitive).intOrNull != VERSION) return null
            MeetingTranscript(
                audio = string(json["audio"]),
                startedAt = OffsetDateTime.parse(string(json["startedAt"])).toInstant(),
                duration = double(json["duration"]),
                locale = string(json["locale"]),
                segments = (json["segments"] as JsonArray).map { decodeSegment(it as JsonObject) },
                voices = json["voices"]?.takeIf { it != JsonNull }?.let { names -> (names as JsonObject).mapValues { string(it.value) } }.orEmpty()
            )
        }.getOrNull()

        /** La transcription jointe à une note ; null : absente (pas encore synchronisée) ou illisible. */
        fun load(root: File, noteUuid: String, name: String): MeetingTranscript? =
            NoteAttachments.fileIn(root, noteUuid, name)?.let { file -> runCatching { file.readText() }.getOrNull() }?.let(::decode)

        internal fun encode(segment: Segment): JsonObject = JsonObject(buildMap {
            put("end", number(segment.end))
            put("start", number(segment.start))
            put("text", JsonPrimitive(segment.text))
            segment.voice?.let { put("voice", JsonPrimitive(it)) }
            segment.who?.let { put("who", JsonPrimitive(it.key)) }
        })

        internal fun decodeSegment(json: JsonObject) = Segment(
            start = double(json["start"]), end = double(json["end"]),
            who = json["who"]?.takeIf { it != JsonNull }?.let { who -> Speaker.entries.first { it.key == string(who) } },
            text = string(json["text"]),
            voice = json["voice"]?.takeIf { it != JsonNull }?.let { requireNotNull((it as JsonPrimitive).takeIf { !it.isString }?.intOrNull) }
        )

        /** « 4 » plutôt que « 4.0 », comme sur Apple. */
        private fun number(value: Double): JsonPrimitive =
            if (value % 1.0 == 0.0) JsonPrimitive(value.toLong()) else JsonPrimitive(value)

        private fun string(value: JsonElement?): String = (value as JsonPrimitive).also { require(it.isString) }.content

        private fun double(value: JsonElement?): Double = requireNotNull((value as JsonPrimitive).takeIf { !it.isString }?.doubleOrNull)

        /** « 1:02:03 » au-delà d'une heure, « 2:03 » sinon. */
        fun clock(seconds: Double): String {
            val total = seconds.toInt().coerceAtLeast(0)
            fun two(value: Int) = value.toString().padStart(2, '0')
            val rest = two(total % 60)
            return if (total >= 3600) "${total / 3600}:${two(total / 60 % 60)}:$rest" else "${total / 60}:$rest"
        }

        /** Un nom sur une ligne, 40 signes au plus, sans « : » qui couperait « Nom : texte ». */
        fun cleanName(name: String): String {
            val line = ExternalText.cleanedLines(name).joinToString(" ").split(':', ' ').filter { it.isNotEmpty() }.joinToString(" ")
            return line.substring(0, line.offsetByCodePoints(0, minOf(40, codePoints(line)))).trim()
        }

        /**
         * Sans casque, le micro d'un Mac réentend les participants : un passage
         * du micro dont presque tous les mots sont dits au même moment par le
         * son du Mac est retiré. Règle partagée ; Android, qui n'a qu'une piste,
         * ne l'applique jamais.
         */
        fun withoutEcho(segments: List<Segment>): List<Segment> {
            val others = segments.filter { it.who == Speaker.OTHERS }.map { it to words(it.text) }
            return segments.filter { segment ->
                val spoken = words(segment.text)
                if (segment.who != Speaker.ME || spoken.size < 4) return@filter true
                val heard = others.filter { (other, _) -> other.start < segment.end + 2 && other.end > segment.start - 2 }
                    .flatMap { it.second }.toMutableList()
                spoken.count { heard.remove(it) }.toDouble() / spoken.size < 0.8
            }
        }

        /** Les mots, sans accents ni majuscules : lettres et chiffres seulement. */
        fun words(text: String): List<String> {
            val folded = KeywordIntentRouter.normalized(text.replace('’', '\''))
            val out = mutableListOf<String>()
            val word = StringBuilder()
            folded.codePoints().forEach { cp ->
                if (Character.isLetterOrDigit(cp)) word.appendCodePoint(cp)
                else if (word.isNotEmpty()) { out += word.toString(); word.setLength(0) }
            }
            if (word.isNotEmpty()) out += word.toString()
            return out
        }
    }
}

internal fun codePoints(text: String): Int = text.codePointCount(0, text.length)
