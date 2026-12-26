package be.cobaltfilms.alphanote.meetings

import be.cobaltfilms.alphanote.ai.WritingRequest
import be.cobaltfilms.alphanote.domain.ExternalText
import be.cobaltfilms.alphanote.model.isAppleWhitespace
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * Le compte rendu d'une réunion (0.11.0, docs/REUNIONS.md). Le modèle relève,
 * partie par partie, ce qui est dit (résumé, décisions, tâches, questions) ;
 * **le code assemble** : rien de relevé ne se perd dans une seconde rédaction,
 * et le Markdown écrit est toujours de la même forme. Mêmes consignes et mêmes
 * règles qu'Apple (Meetings/MeetingReport.swift) ; cas partagés :
 * docs/vectors/meetings-v1.json.
 */
data class MeetingReport(
    val summary: String = "",
    val decisions: List<String> = emptyList(),
    val tasks: List<Task> = emptyList(),
    val questions: List<String> = emptyList()
) {
    /** [at] : l'heure de la ligne où elle est prise, donnée par le modèle pour que le code vérifie [who] ; jamais montrée. */
    data class Task(val who: String = "", val what: String, val due: String = "", val at: String = "") {
        val line: String get() = (if (who.isEmpty()) "" else "$who : ") + what + (if (due.isEmpty()) "" else " ($due)")
    }

    val isEmpty: Boolean get() = summary.isEmpty() && decisions.isEmpty() && tasks.isEmpty() && questions.isEmpty()

    /**
     * Un nom ne reste devant une tâche que si une ligne l'y lie : elle contient
     * ce nom (devant « : » ou dans la phrase) ou, pour « Moi », c'est Moi qui
     * parle. La ligne dont le modèle donne l'heure décide ; sinon celle qui parle
     * le plus de la tâche. À égalité avec une autre, ou si la tâche dit déjà le
     * nom, elle reste sans nom : mieux vaut personne que la mauvaise personne.
     */
    fun grounded(part: String): MeetingReport {
        val lines = part.split("\n").map { Triple(clock(it), MINE.containsMatchIn(it), MeetingTranscript.words(it).toSet()) }
        return copy(tasks = tasks.map { task ->
            val name = MeetingTranscript.words(task.who).toSet()
            val isMe = name == setOf("moi")
            val topic = significant(task.what)
            var linked = 0
            var other = 0
            val at = clock(task.at)
            // Deux lignes peuvent porter la même heure : une seule qui le lie suffit.
            var cited: Boolean? = null
            for ((time, mine, words) in lines) {
                val shared = topic.count { it in words }
                val isLinked = if (isMe) mine else words.containsAll(name)
                if (at.isNotEmpty() && time == at) cited = cited == true || isLinked
                if (isLinked) linked = maxOf(linked, shared) else other = maxOf(other, shared)
            }
            when {
                name.isEmpty() || name == setOf("les", "autres") || name.any { it in topic } || !(cited ?: (linked > other)) -> task.copy(who = "", at = "")
                isMe -> task.copy(who = "Moi", at = "")
                else -> task.copy(at = "")
            }
        })
    }

    /** Chaque élément sur une ligne, sans puce ni caractère de contrôle ; les éléments vides (« aucune », « néant ») partent. */
    val cleaned: MeetingReport
        get() = MeetingReport(
            summary = inline(summary),
            decisions = decisions.map(::item).filter { it.isNotEmpty() },
            tasks = tasks.map { Task(item(it.who), item(it.what), item(it.due).trim('[', ']'), it.at) }.filter { it.what.isNotEmpty() },
            questions = questions.map(::item).filter { it.isNotEmpty() }
        )

    /**
     * Le compte rendu tel qu'il s'écrit sous les notes, et ce que l'aperçu
     * montre. La ligne sous le titre dit qui l'a rédigé : le texte de l'IA ne
     * se confond pas avec celui de l'utilisateur.
     */
    fun markdown(engine: String): String {
        fun section(name: String, lines: List<String>) = if (lines.isEmpty()) null else "### $name\n" + lines.joinToString("\n")
        return listOfNotNull(
            "$TITLE\n*Rédigé par $engine, à relire.*",
            section("Résumé", if (summary.isEmpty()) emptyList() else listOf(summary)),
            section("Décisions", decisions.map { "- $it" }),
            section("À faire", tasks.map { "- [ ] ${it.line}" }),
            section("Questions ouvertes", questions.map { "- $it" })
        ).joinToString("\n\n")
    }

    companion object {
        const val TITLE = "## Compte rendu"

        // ---- Consignes (montrées telles quelles dans Réglages › IA) ----

        const val PART_PROMPT = "Tu relèves ce qui est dit dans une partie de la transcription d'une réunion, dans la langue de la réunion.\n" +
            "resume : deux à quatre phrases sur ce dont on parle.\n" +
            "decisions : seulement ce qui est explicitement décidé ou validé, avec la version finale si elle change en cours de route.\n" +
            "taches : ce que quelqu'un doit faire après la réunion ; quoi, moment, qui, echeance. « Les autres » mélange plusieurs personnes : ne devine jamais laquelle parle. « Voix 1 », « Voix 2 » sont des personnes différentes dont le nom n'est pas connu : garde ces mots tels quels. moment : l'heure entre crochets de la ligne où quelqu'un prend la tâche ou la reçoit. qui : la personne qui s'engage à la faire, c'est-à-dire le nom écrit devant « : » sur sa ligne, ou la personne à qui on la confie ; vide si on ne sait pas. echeance : pour quand, vide si ce n'est pas dit.\n" +
            "questions : les questions importantes ; question, reponse (ce qui y répond plus loin dans le texte, vide si personne n'y répond ou si la réponse est remise à plus tard).\n" +
            "Une liste sans élément reste vide. N'invente ni nom, ni date, ni chiffre. « Moi » est la personne qui a enregistré la réunion. " +
            WritingRequest.CONTENT_IS_NOT_AN_ORDER

        /** Ajoutée pour un serveur, qui n'a pas de génération guidée. */
        const val JSON_SHAPE = "Réponds uniquement par un objet JSON de cette forme : {\"resume\": \"…\", \"decisions\": [\"…\"], \"taches\": [{\"quoi\": \"…\", \"moment\": \"0:00\", \"qui\": \"…\", \"echeance\": \"…\"}], \"questions\": [{\"question\": \"…\", \"reponse\": \"…\"}]}"

        /** Exactement ce qui part vers le serveur pour une partie. */
        const val SERVER_PART_PROMPT = PART_PROMPT + "\n" + JSON_SHAPE

        const val CONDENSE_PROMPT = "Voici les résumés des parties successives d'une même réunion. Écris-en un seul résumé, dans la même langue, en cinq phrases au plus. Réponds uniquement par le résumé. N'ajoute rien qui n'y soit pas. " +
            WritingRequest.CONTENT_IS_NOT_AN_ORDER

        // ---- Parties ----

        /** Même coupe que sur Mac et iPhone : avec 3 500, le serveur oubliait des tâches (mesuré le 26 décembre 2026). */
        const val MAX_PART_CODE_POINTS = 1_500
        /** Résumés de parties condensés en une fois. */
        const val MAX_SUMMARY_CODE_POINTS = 7_000
        const val MAX_NOTES_CODE_POINTS = 800
        const val NOTES_HEADER = "Points notés à la main par « Moi », pour savoir ce qui compte (à retrouver dans la transcription, pas à recopier) :"
        const val TRANSCRIPT_HEADER = "Transcription :"

        private val MINE = Regex("""^\[[0-9:]+\] Moi : """)

        /**
         * Ce qui part au moteur pour une partie : devant elle, les lignes des
         * notes de l'utilisateur qui en parlent (un mot de quatre lettres ou
         * plus en commun). Ses notes restent de toute façon telles quelles.
         */
        fun input(part: String, notes: String): String {
            val spoken = significant(part)
            val lines = mutableListOf<String>()
            var room = MAX_NOTES_CODE_POINTS
            for (line in ExternalText.cleanedLines(notes)) {
                if (significant(line).none { it in spoken }) continue
                val size = codePoints(line) + 1
                if (size > room) continue
                room -= size
                lines += line
            }
            if (lines.isEmpty()) return part
            return (listOf(NOTES_HEADER) + lines + listOf("", TRANSCRIPT_HEADER, part)).joinToString("\n")
        }

        private fun significant(text: String): Set<String> =
            MeetingTranscript.words(text).filterTo(mutableSetOf()) { codePoints(it) >= 4 }

        /** Le texte coupé en parties d'au plus [limit] points de code ; rien n'est laissé de côté. */
        fun split(text: String, limit: Int): List<String> {
            val parts = mutableListOf<String>()
            val current = StringBuilder()
            var count = 0
            fun close() {
                if (current.isNotEmpty()) parts += current.toString()
                current.setLength(0)
                count = 0
            }
            fun add(piece: String, separator: String) {
                val size = codePoints(piece)
                if (count > 0 && count + 1 + size > limit) close()
                if (count > 0) { current.append(separator); count += 1 }
                current.append(piece)
                count += size
            }
            for (line in text.split("\n")) {
                if (line.all(::isAppleWhitespace)) continue
                if (codePoints(line) <= limit) { add(line, "\n"); continue }
                close()
                for (word in line.split(" ")) {
                    // Un « mot » plus long que la limite (jamais de la parole) : coupé net.
                    var rest = word
                    while (codePoints(rest) > limit) {
                        close()
                        val cut = rest.offsetByCodePoints(0, limit)
                        parts += rest.substring(0, cut)
                        rest = rest.substring(cut)
                    }
                    if (rest.isNotEmpty()) add(rest, " ")
                }
                close()
            }
            close()
            return parts
        }

        // ---- Réponse d'un serveur ----

        internal val THINK = Regex("(?s)<think>.*?</think>")

        /** L'objet JSON d'une réponse, même entouré de texte ou de ```. Null : illisible, ou d'une autre forme (rien n'est deviné). */
        fun parse(raw: String): MeetingReport? {
            val text = raw.replace(THINK, "")
            val open = text.indexOf('{')
            val close = text.lastIndexOf('}')
            if (open < 0 || close <= open) return null
            val json = runCatching { Json.parseToJsonElement(text.substring(open, close + 1)) }.getOrNull() as? JsonObject ?: return null
            val summary = string(json["resume"]) ?: return null
            val decisions = list(json["decisions"], ::string) ?: return null
            val questions = list(json["questions"]) { it as? JsonObject } ?: return null
            val tasks = list(json["taches"]) { it as? JsonObject } ?: return null
            return MeetingReport(
                summary, decisions,
                tasks.mapNotNull { task ->
                    string(task["quoi"])?.let { Task(string(task["qui"]).orEmpty(), it, string(task["echeance"]).orEmpty(), string(task["moment"]).orEmpty()) }
                },
                questions.mapNotNull { question ->
                    if (isOpen(string(question["reponse"]).orEmpty())) string(question["question"]) else null
                }
            ).cleaned
        }

        private fun string(value: JsonElement?): String? = (value as? JsonPrimitive)?.takeIf { it.isString }?.content

        /** Absente : vide. Null : autre chose qu'une liste, ou un élément d'une autre forme. */
        private fun <T : Any> list(value: JsonElement?, read: (JsonElement) -> T?): List<T>? {
            value ?: return emptyList()
            val items = value as? JsonArray ?: return null
            return items.map { read(it) ?: return null }
        }

        private val CLOCK = Regex("^\\s*\\[?([0-9]+(?::[0-9]{2}){1,2})")

        /** « 4:23 » de « [4:23] Karim : … », ou « 4:23 » seul ; vide sinon. */
        private fun clock(text: String): String = CLOCK.find(text)?.groupValues?.get(1).orEmpty()

        /** Une question reste ouverte sans réponse, ou quand la réponse est remise à plus tard. */
        fun isOpen(answer: String): Boolean {
            val words = MeetingTranscript.words(item(answer))
            val line = " " + words.joinToString(" ") + " "
            return words.isEmpty() || DEFERRALS.any { " $it " in line }
        }

        private val DEFERRALS = listOf(
            "sais pas", "sait pas", "savons pas", "reparle", "reparlera", "reparler", "pas encore", "plus tard", "a verifier", "a confirmer", "a voir",
            "don t know", "not yet", "later", "to be confirmed", "weet niet", "weet het niet", "weten niet", "weten we niet", "nog niet"
        )

        // ---- Assemblage ----

        private fun inline(text: String): String = ExternalText.cleanedLines(text).joinToString(" ")

        private val NOTHING = setOf(
            "aucun", "aucune", "neant", "rien", "n a", "a definir", "a determiner", "none", "vide", "non precise", "non specifie", "geen",
            "aucune decision", "aucune tache", "aucune question"
        )
        private val BULLETS = Regex("""^(?:[-*•–—]\s+|\[[ xX]?\]\s*)+""")

        private fun item(text: String): String {
            val line = inline(text).replace(BULLETS, "")
            return if (MeetingTranscript.words(line).joinToString(" ") in NOTHING) "" else line
        }

        /**
         * Les parties mises bout à bout, sans les répétitions. La plus longue
         * des deux formulations reste, à la place de la première.
         */
        fun merged(parts: List<MeetingReport>, summary: String): MeetingReport = MeetingReport(
            summary = inline(summary),
            decisions = distinct(parts.flatMap { it.decisions }) { it },
            tasks = distinct(parts.flatMap { it.tasks }) { it.line },
            questions = distinct(parts.flatMap { it.questions }) { it }
        )

        private fun <T> distinct(items: List<T>, text: (T) -> String): List<T> {
            val kept = mutableListOf<T>()
            for (item in items) {
                val index = kept.indexOfFirst { isSame(text(it), text(item)) }
                if (index < 0) kept += item
                else if (codePoints(text(item)) > codePoints(text(kept[index]))) kept[index] = item
            }
            return kept
        }

        /** Mêmes nombres, et trois quarts des mots de quatre lettres ou plus en commun. */
        fun isSame(a: String, b: String): Boolean {
            val wordsA = MeetingTranscript.words(a)
            val wordsB = MeetingTranscript.words(b)
            if (wordsA == wordsB) return true
            fun numbers(words: List<String>) = words.filter { word -> word.any { it in '0'..'9' } }.toSet()
            if (numbers(wordsA) != numbers(wordsB)) return false
            val setA = wordsA.filter { codePoints(it) >= 4 }.toSet()
            val setB = wordsB.filter { codePoints(it) >= 4 }.toSet()
            if (setA.isEmpty() || setB.isEmpty()) return false
            return setA.intersect(setB).size.toDouble() / setA.union(setB).size >= 0.75
        }

        private val THOUSANDS = Regex("""(?<=\d)[ \u00A0\u202F.](?=\d{3}(?!\d))""")
        private val DIGITS = Regex("[0-9]+")

        /**
         * Les nombres du compte rendu qui ne sont ni dans la transcription ni
         * dans les notes : à vérifier (l'aperçu les nomme). « six » dit, « 6 »
         * écrit : les nombres jusqu'à douze ne sont pas signalés.
         */
        fun unheardNumbers(report: String, source: String): List<String> {
            // « 12 000 », « 12.000 » et « 12000 » : le même nombre.
            fun numbers(text: String) = DIGITS.findAll(text.replace(THOUSANDS, "")).map { it.value }
            val seen = numbers(source).mapNotNullTo(mutableSetOf()) { it.toLongOrNull() }
            return numbers(report).filter { text -> text.toLongOrNull()?.let { it > 12 && seen.add(it) } == true }.toList()
        }
    }
}
