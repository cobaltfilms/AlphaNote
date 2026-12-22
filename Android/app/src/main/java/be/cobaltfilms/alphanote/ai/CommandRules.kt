package be.cobaltfilms.alphanote.ai

import be.cobaltfilms.alphanote.domain.Converter
import be.cobaltfilms.alphanote.domain.QuantityCalculator
import be.cobaltfilms.alphanote.domain.ReminderRequest
import java.time.LocalDateTime

/**
 * Ce que fait Entrée dans la barre de commande, décidé par le code seul
 * (décision 1 du 21 décembre 2026) : des règles déterministes, essayées dans
 * cet ordre, sans aucun modèle. Une demande qu'aucune règle ne reconnaît va
 * dans la note « Boîte de réception » (décision 4) ; les modèles ne font
 * ensuite que suggérer un mode, jamais appliqué sans confirmation.
 *
 * Les règles ignorent la note ouverte : la même phrase fait la même chose
 * partout. Port de AI/CommandRules.swift, mêmes cas : docs/vectors/command-bar-v1.json.
 */
enum class CommandRule(val raw: String) {
    /** Un lien seul : la recette de la page, en liste (décision 15 : sans JEV). */
    BARE_LINK("bare-link"),
    /**
     * Un rappel daté demandé comme tel (« rappel », « rappelle-moi », « alarme … demain »),
     * « dans 20 minutes sortir le linge » (durée en tête de phrase), ou un rappel
     * dont l'heure manque : la barre la demande avant d'écrire (décision 8).
     */
    REMINDER("reminder"),
    TIMER("timer"),
    MATH("math"),
    LIST("list"),
    /** « passe cette note en code », ou une demande d'écrire du code (refusée). */
    CODE("code"),
    /**
     * « traduis en anglais », « résume cette note », « réécris plus court »,
     * « corrige les fautes » (décision 11) : la note de la demande est rédigée
     * par le serveur, montrée dans un aperçu, jamais écrite d'office.
     */
    WRITING("writing");

    /** Le mode appliqué, comme avant, pour la règle. */
    val mode: NoteMode
        get() = when (this) {
            BARE_LINK, LIST -> NoteMode.LIST
            REMINDER, TIMER -> NoteMode.TIMER
            MATH -> NoteMode.MATH
            CODE -> NoteMode.CODE
            WRITING -> NoteMode.PLAIN
        }

    companion object {
        /**
         * La pastille de la barre : ce que fera Entrée. null → la Boîte de
         * réception ; une rédaction n'est pas un mode, elle a sa pastille.
         */
        fun pillText(rule: CommandRule?): String = when (rule) {
            null -> "BOÎTE ?"
            WRITING -> "RÉDIGER ?"
            else -> "${rule.mode.label} ?"
        }

        /** null : aucune règle, la demande va dans la Boîte de réception. */
        fun match(question: String, now: LocalDateTime = LocalDateTime.now()): CommandRule? {
            // Une espace insécable compte comme une espace, comme \s (ICU) sur Mac.
            val text = be.cobaltfilms.alphanote.domain.UnicodeSpaces.normalized(question).trim()
            if (text.isEmpty()) return null
            if (KeywordIntentRouter.isBareLink(text)) return BARE_LINK
            // La phrase entière est une demande de rédaction (« résumé en 3 points »
            // n'est pas un calcul) ; « je dois traduire le contrat » n'en est pas une.
            if (WritingRequest.parse(text) != null) return WRITING
            // Avant les rappels : « dans 45 jours » est une date, « 2 To à 400 Mo/s »
            // une durée. Seule une phrase entière faite de nombres, d'unités et de
            // mots de calcul compte (« Anne arrive le 24/12 » n'en est pas une).
            if (QuantityCalculator(today = QuantityCalculator.Day.current(now.toLocalDate())).recognises(text)) return MATH
            if (ReminderRequest.parse(text, now, requireMarker = true) != null) return REMINDER
            // Avant les listes et les calculs : « écris une fonction qui trie une
            // liste » n'est pas une liste, c'est du code qu'AlphaNote n'écrit pas.
            if (isCodeRequest(text)) return CODE
            // Chaque règle : un mot d'appel, ou la phrase entière sous une forme
            // stricte. Les motifs lâches d'avant (« à 20h », « 12-14 », trois
            // virgules au milieu d'une phrase) ne décident plus seuls.
            val folded = fold(text)
            if (KeywordIntentRouter.TIMER_MARKERS.containsMatchIn(folded) || isStrictTimer(folded)) return TIMER
            if (KeywordIntentRouter.MATH_MARKERS.containsMatchIn(folded) || Converter.looksLikeCurrencyConversion(text) ||
                isStrictConversion(folded) || isStrictArithmetic(folded)) return MATH
            if (KeywordIntentRouter.LIST_MARKERS.containsMatchIn(folded) || isItemsOnly(text)) return LIST
            return null
        }

        /** Minuscules, sans accents, apostrophe droite. */
        private fun fold(text: String): String = KeywordIntentRouter.normalized(text.replace('’', '\'')).trim()

        private val STRICT_TIMER = Regex("""^(?:(?:a|vers|pour|at|dans|pendant|in)\s+)?(?:\d{1,2}\s*(?:h|:)\s*\d{0,2}|\d{1,2}\s*(?:am|pm)|midi|minuit|\d+\s*(?:heures?|hours?|h|minutes?|mins?|mn|secondes?|seconds?|secs?)(?:\s*\d{1,2}\s*(?:minutes?|mins?|mn|m|secondes?|seconds?|secs?|s)?)?)\s*$""")
        private val STRICT_CONVERSION = Regex("""^[-+]?\d+(?:[.,]\d+)?\s*[a-z°"'²³$€£¥]+\s+(?:to|in|en)\s+[a-z°"'²³$€£¥]+\s*=?\s*\??$""")
        private val ARITHMETIC_CHARS = Regex("""^[0-9\s.,()+\-*/^x×÷%=?€${'$'}£¥]+$""")
        private val ARITHMETIC_OPERATION = Regex("""\d\s*[€${'$'}£¥]?\s*[+\-*/^x×÷]\s*[€${'$'}£¥]?\s*[\d(]""")
        private val WORD_SPLIT = Regex("""\s+""")

        /** La phrase entière est une heure ou une durée : « à 20h », « 25 min », « 7:30 », « midi ». */
        fun isStrictTimer(folded: String): Boolean = STRICT_TIMER.matches(folded)

        /** La phrase entière est une conversion : « 12 km to mi », « 100 usd en eur = ». */
        fun isStrictConversion(folded: String): Boolean = STRICT_CONVERSION.matches(folded)

        /** La phrase entière est un calcul : « 3 x 12 », « 1920x1080 », « 24/12 = », « 3 × 12 € », « 1 250,50 € + 300 € ». */
        fun isStrictArithmetic(folded: String): Boolean =
            ARITHMETIC_CHARS.matches(folded) && ARITHMETIC_OPERATION.containsMatchIn(folded)

        /**
         * Rien que des éléments : au moins trois, séparés par des virgules, de trois
         * mots au plus, sans majuscule sauf au premier (« Anne, Marc, Léa
         * viennent samedi » est une phrase). Lu sur le texte tel que tapé.
         */
        fun isItemsOnly(text: String): Boolean {
            val parts = text.split(",").map { it.trim() }.filter { it.isNotEmpty() }
            if (parts.size < 3) return false
            if (parts.any { part -> part.split(WORD_SPLIT).size > 3 }) return false
            return parts.drop(1).none { it.first().isUpperCase() }
        }

        private val AS_CODE = Regex("""(?<![\p{L}])(?:en|mode)\s+code(?![\p{L}])""")
        private val WRITE_CODE = Regex("""^\s*(?:ecris|ecrire|ecrit|genere|generer|code|coder|programme|programmer|fais|faire|cree|creer|write|generate)(?:[- ]?moi)?\s+(?:une?\s+|du\s+|des\s+|a\s+|an\s+|some\s+)?(?:fonction|function|script|code|programme|program|classe|class|methode|method|requete\s+sql|sql\s+query|regex|expression\s+reguliere)(?![\p{L}])""")

        /**
         * « passe cette note en code », « mode code », « écris une fonction
         * python », « génère un script » : une commande explicite, pas un mot
         * « code » perdu dans une phrase.
         */
        fun isCodeRequest(question: String): Boolean {
            val text = KeywordIntentRouter.normalized(question.replace('’', '\''))
            return AS_CODE.containsMatchIn(text) || WRITE_CODE.containsMatchIn(text)
        }
    }
}
