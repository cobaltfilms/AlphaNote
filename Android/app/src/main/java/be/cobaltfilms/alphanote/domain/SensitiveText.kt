package be.cobaltfilms.alphanote.domain

/**
 * Données sensibles écrites en clair dans une note : mot de passe, code
 * d'accès, clé, numéro de carte, de compte ou de pièce d'identité.
 *
 * Reconnues **sur l'appareil**, par des règles, sans réseau : une telle note
 * est proposée au rayon « À sécuriser » ([ThemeSorter]) et ne part jamais au
 * serveur JEV (`ThemeClassificationFeature.candidates`). Au doute, la note est
 * gardée ici : se tromper dans ce sens ne coûte qu'un rayon proposé.
 *
 * Mêmes règles que côté Apple (`Models/SensitiveText.swift`), vérifiées par
 * docs/vectors/sensitive-notes.json.
 */
object SensitiveText {
    /** Rayon proposé à ces notes. */
    const val SHELF = "À sécuriser"

    fun isSensitive(title: String, content: String): Boolean {
        val text = UnicodeSpaces.normalized(title + "\n" + content).replace('\u2019', '\'')
        return hasKey(text) || hasNumber(text) || hasLabelledSecret(text)
    }

    // ---- Clés et jetons ----

    private val keys = listOf(
        """-----BEGIN [A-Z ]*PRIVATE KEY-----""",
        """\bsk[-_][A-Za-z0-9_-]{20,}""",
        """\bgh[pousr]_[A-Za-z0-9]{30,}""",
        """\bgithub_pat_[A-Za-z0-9_]{30,}""",
        """\bglpat-[A-Za-z0-9_-]{20,}""",
        """\bAKIA[0-9A-Z]{16}\b""",
        """\bxox[abprs]-[A-Za-z0-9-]{10,}""",
        """\bAIza[A-Za-z0-9_-]{35}""",
        """\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}""",
        // Adresse qui porte un mot de passe : « rtsp://nom:secret@… ».
        """://[^/\s:@]+:[^/\s@]+@""",
    ).map(::Regex)

    private fun hasKey(text: String): Boolean = keys.any { it.containsMatchIn(text) }

    // ---- Numéros vérifiables ----

    private val card = Regex("""(?<![0-9-])(?:(?:[0-9]{4}[ -]?){3}[0-9]{4}|3[47][0-9]{2}[ -]?[0-9]{6}[ -]?[0-9]{5})(?![0-9])""")
    private val cardBrand = Regex("""^(?:4[0-9]{15}|5[1-5][0-9]{14}|2[2-7][0-9]{14}|6(?:011|4[4-9][0-9]|5[0-9]{2})[0-9]{12}|3[47][0-9]{13})$""")
    private val iban = Regex("""(?<![A-Z0-9])([A-Z]{2})[0-9]{2}(?: ?[A-Z0-9]){11,30}""")
    private val ibanLengths = mapOf(
        "AT" to 20, "BE" to 16, "CH" to 21, "DE" to 22, "DK" to 18, "ES" to 24, "FI" to 18, "FR" to 27, "GB" to 22,
        "IE" to 22, "IT" to 27, "LU" to 20, "MC" to 27, "NL" to 18, "NO" to 15, "PL" to 28, "PT" to 25, "SE" to 24,
    )
    /** Registre national belge : « 85.01.01-001.12 ». */
    private val belgianId = Regex("""(?<![0-9])([0-9]{2})[. ]?([0-9]{2})[. ]?([0-9]{2})[-. ]([0-9]{3})[. ]([0-9]{2})(?![0-9])""")
    /** Sécurité sociale française : 13 chiffres et une clé. */
    private val frenchId = Regex("""(?<![0-9])([12]) ?([0-9]{2}) ?([0-9]{2}) ?([0-9]{2}) ?([0-9]{3}) ?([0-9]{3}) ?([0-9]{2})(?![0-9])""")

    private fun hasNumber(text: String): Boolean {
        for (match in card.findAll(text)) {
            val digits = match.value.filter { it != ' ' && it != '-' }
            if (cardBrand.containsMatchIn(digits) && passesLuhn(digits)) return true
        }
        for (match in iban.findAll(text.uppercase())) {
            val compact = match.value.replace(" ", "")
            val length = ibanLengths[compact.take(2)] ?: continue
            if (compact.length < length) continue
            val account = compact.take(length)
            if (mod97(account.drop(4) + account.take(4)) == 1) return true
        }
        for (match in belgianId.findAll(text)) {
            val digits = match.value.filter(::isDigit)
            val number = digits.dropLast(2)
            val check = digits.takeLast(2).toInt()
            // Né en 2000 ou après : un 2 devant le numéro.
            if (97 - mod97(number) == check || 97 - mod97("2$number") == check) return true
        }
        for (match in frenchId.findAll(text)) {
            val digits = match.value.filter(::isDigit)
            if (97 - mod97(digits.dropLast(2)) == digits.takeLast(2).toInt()) return true
        }
        return false
    }

    private fun passesLuhn(digits: String): Boolean {
        var sum = 0
        digits.reversed().forEachIndexed { index, character ->
            val digit = character - '0'
            val doubled = if (index % 2 == 1) digit * 2 else digit
            sum += if (doubled > 9) doubled - 9 else doubled
        }
        return sum % 10 == 0
    }

    /** Reste modulo 97, lettres comprises (A = 10 … Z = 35, règle des IBAN). */
    private fun mod97(text: String): Int {
        var rest = 0
        for (character in text) rest = when (character) {
            in '0'..'9' -> (rest * 10 + (character - '0')) % 97
            in 'A'..'Z' -> (rest * 100 + (character - 'A') + 10) % 97
            else -> return -1
        }
        return rest
    }

    // ---- « Mot de passe : … » ----

    private const val WORDS = "(?: [a-z][a-z'-]*)"
    private const val LABEL = "(?:mots? de passe|mdp|password|passwd|passphrase|pwd|digicode" +
        "|cle (?:wi-?fi|wep|wpa2?|api|d'acces|secrete)|api[ _-]?key|secret[ _-]?key" +
        "|code (?:pin|puk|secret|d'acces|d'entree|de securite|(?:de l'|d')?alarme|(?:de la |du |de l')?(?:porte|portail|coffre|immeuble|garage|carte|wi-?fi)))"
    /** « mot de passe du routeur : valeur ». */
    private val labelled = Regex("(?<![a-z0-9])$LABEL$WORDS{0,4} ?[:=] ?(\\S.*)$")
    /** « code pin 4821 », « le mot de passe est Xy12 ». */
    private val adjacent = Regex("(?<![a-z0-9])$LABEL$WORDS{0,2} ([^ ]*[0-9][^ ]*)")
    /** Un libellé seul sur sa ligne : la valeur est à la ligne suivante. */
    private val alone = Regex("^(?:[a-z'-]+ ){0,3}$LABEL$WORDS{0,4} ?:?$")
    private val shortCode = Regex("(?<![a-z0-9])(?:pin|puk|cvv|cvc)(?: code)? ?[:=]? ?[0-9]{3,8}(?![0-9])")
    /** Libellés plus vagues : la valeur doit avoir l'allure d'une clé. */
    private val vague = Regex("(?<![a-z0-9])(?:wi-?fi|token|jeton|secret)$WORDS{0,4} ?[:=] ?(\\S+)")
    private val vagueAlone = Regex("^(?:[a-z'-]+ ){0,3}wi-?fi$WORDS{0,4} ?:?$")
    private val identity = Regex("""(?:(?:numero|n°|no) ?(?:de la |de |du |d')?(?:passeport|carte d'identite|registre national|securite sociale|permis)|registre national|(?<![a-z])niss(?![a-z])|(?:passeport|carte d'identite) ?(?:n°|numero))(.*)$""")

    private val bullet = Regex("""^(?:[-*•] ?|\[[ x]?\] ?)+""")
    private val dateOrTime = Regex("""^(?:(?:19|20)[0-9]{2}|[0-9]{1,2}[/.:h][0-9]{0,2}(?:[/.:][0-9]{2,4})?|[0-9]{4}-[0-9]{2}-[0-9]{2})$""")
    private val notAValue = Regex("""^(?:\$\{?[a-z_][a-z0-9_]*\}?|<[^>]*>|[a-z_.]+\(.*\)?|[a-z]+://.*|\.{2,}|…|\?+|-+|_+|\*+)$""")
    private val spacedDigits = Regex("""^[0-9][0-9 -]{3,}$""")
    /** Mots qui parlent d'un mot de passe sans l'écrire. */
    private val plainWords = setOf(
        "oublie", "oubliee", "perdu", "perdue", "inconnu", "changer", "change", "changee", "modifie", "aucun", "vide",
        "demander", "voir", "idem", "pareil", "forgotten", "unknown", "reset", "todo", "expired", "expire",
        "string", "text", "varchar", "null", "none", "true", "false", "bool", "optional", "required", "input",
    )

    private fun hasLabelledSecret(text: String): Boolean {
        val lines = text.split("\n").mapNotNull { raw ->
            val folded = NoteThemes.trimSpaces(NoteThemes.fold(raw))
            NoteThemes.trimSpaces(folded.replace(bullet, "")).takeIf { it.isNotEmpty() }
        }
        lines.forEachIndexed { index, line ->
            if (shortCode.containsMatchIn(line)) return true
            capture(labelled, line)?.let { if (isSecret(it)) return true }
            capture(adjacent, line)?.let { raw ->
                val token = trimmed(raw)
                if (!notAValue.containsMatchIn(raw) && token.length >= 4 && !isDateOrTime(token)) return true
            }
            capture(vague, line)?.let { if (looksLikeKey(it)) return true }
            capture(identity, line)?.let { rest ->
                if (rest.split(' ').map(::trimmed).any { token -> token.count(::isDigit) >= 5 && !isDateOrTime(token) }) return true
            }
            val next = lines.getOrNull(index + 1)?.takeIf { ' ' !in it } ?: return@forEachIndexed
            if (alone.containsMatchIn(line) && next.length >= 4 && next.any { !it.isLetter() } &&
                !isDateOrTime(next) && !notAValue.containsMatchIn(next)) return true
            if (vagueAlone.containsMatchIn(line) && looksLikeKey(next)) return true
        }
        return false
    }

    /** La valeur d'un « mot de passe : … » : un code, ou un mot seul qui ne dit pas autre chose. */
    private fun isSecret(value: String): Boolean {
        if (spacedDigits.containsMatchIn(value)) return true
        val words = value.split(' ').filter { it.isNotEmpty() }
        // Lu tel quel : « getpass.getpass() » sans ses parenthèses aurait l'air d'un mot.
        val raw = words.firstOrNull() ?: return false
        if (notAValue.containsMatchIn(raw)) return false
        val tokens = words.map(::trimmed)
        val token = tokens[0]
        if (token.length >= 4 && token.any(::isDigit) && !isDateOrTime(token)) return true
        if (tokens.size == 1) return token.length >= 4 && !isDateOrTime(token) && token !in plainWords
        return tokens.any { it.length >= 6 && it.any(::isDigit) && it.any(::isLatin) }
    }

    /** Huit caractères au moins, avec des lettres et des chiffres. */
    private fun looksLikeKey(raw: String): Boolean {
        val token = trimmed(raw)
        return token.length >= 8 && token.any(::isDigit) && token.any(::isLatin) && !notAValue.containsMatchIn(raw)
    }

    // ---- Outils ----

    private fun isDigit(character: Char): Boolean = character in '0'..'9'
    private fun isLatin(character: Char): Boolean = character in 'a'..'z'
    private fun isDateOrTime(token: String): Boolean = dateOrTime.containsMatchIn(token)
    private fun trimmed(token: String): String = token.trim { it in ",;.()\"'«»" }
    private fun capture(regex: Regex, text: String): String? = regex.find(text)?.groupValues?.get(1)
}
