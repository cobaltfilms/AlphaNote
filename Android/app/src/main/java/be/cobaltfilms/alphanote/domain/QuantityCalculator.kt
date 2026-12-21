package be.cobaltfilms.alphanote.domain

import java.text.Normalizer
import java.time.LocalDate
import java.util.Locale
import kotlin.math.abs
import kotlin.math.floor

/**
 * Calculs du métier et du quotidien, lus sans IA par une note math (ligne
 * `expr =`) et par la barre de commande : TVA, jours jusqu'à une date, tailles
 * de fichiers, débits, durées, images et timecode non-drop.
 *
 * Modèle de dimensions : une grandeur est une valeur dans l'unité de base
 * (octet, seconde, image) et trois exposants (octets, secondes, images) :
 * taille (1,0,0), durée (0,1,0), débit (1,-1,0), images (0,0,1), fps (0,-1,1),
 * nombre (0,0,0). Multiplier additionne les exposants, diviser les soustrait,
 * additionner exige les mêmes. Un résultat hors de cette liste est « unités
 * incompatibles ». « à », « pour », « en » entre deux grandeurs choisissent le
 * produit ou le quotient qui a un sens (90 min à 220 Mb/s : une taille ;
 * 2 To à 400 Mo/s : une durée ; 148,5 Go en 90 min : un débit).
 *
 * Un mot inconnu, une forme mal construite : null, la ligne suit le chemin
 * habituel des calculs. Une forme reconnue mais fausse : un message « ⚠︎ ».
 * Port de Evaluation/QuantityCalculator.swift : mêmes textes ; cas communs :
 * docs/vectors/math-units.json.
 */
class QuantityCalculator(
    val today: Day = Day.current(),
    /** Écriture des nombres des résultats (la langue du système dans l'app). */
    val style: NumberStyle = NumberStyle.DOT
) {
    /** Une date civile, sans fuseau. */
    data class Day(val year: Int, val month: Int, val day: Int) {
        companion object {
            /** Le jour civil dans le fuseau de l'appareil, en calendrier grégorien (ISO, celui de java.time). */
            fun current(date: LocalDate = LocalDate.now()): Day = Day(date.year, date.monthValue, date.dayOfMonth)
        }
    }

    /** Résultat de la ligne, ou null si ce n'est pas un calcul de ce moteur. */
    fun evaluate(expression: String): MathDocumentEvaluator.Result? = run(expression)?.first

    /**
     * La barre de commande : la phrase entière est un calcul de ce moteur, avec une
     * opération ou une conversion (« 2 To » seul ou « 1h30 » seul n'en sont pas).
     */
    fun recognises(question: String): Boolean {
        val outcome = run(cleanedQuestion(question)) ?: return false
        // Un résultat « ⚠︎ » ne compte pas : « de 14h30 à 16h » est une plage horaire.
        return !outcome.second && !outcome.first.isError
    }

    private class Failure(override val message: String) : Exception(message) {
        override fun fillInStackTrace(): Throwable = this
    }

    /** Forme non reconnue : la ligne n'est pas pour ce moteur. */
    private class NotOurs : Exception() {
        override fun fillInStackTrace(): Throwable = this
    }

    private fun run(expression: String): Pair<MathDocumentEvaluator.Result, Boolean>? {
        val nfc = Normalizer.normalize(expression.replace('’', '\''), Normalizer.Form.NFC)
        val text = trimmedLine(NumberText.normalizeGrouping(nfc))
        if (text.isEmpty() || text.none { it.isLetter() || it == ':' }) return null
        val folded = fold(text)
        dates(folded)?.let { return it to false }
        vat(folded)?.let { return it to false }
        return try {
            quantities(text)
        } catch (failure: Failure) {
            MathDocumentEvaluator.Result(failure.message, null, null, isError = true) to false
        } catch (_: NotOurs) {
            null
        }
    }

    // ---- Dates ----

    private fun dates(folded: String): MathDocumentEvaluator.Result? {
        UNTIL.matchEntire(folded)?.let { match ->
            val raw = match.groupValues[1]
            val target = parseDate(raw)
                ?: return if (looksLikeDate(raw)) MathDocumentEvaluator.Result(INVALID_DATE, null, null, isError = true) else null
            val count = epochDay(target) - epochDay(today)
            return MathDocumentEvaluator.Result(
                "${NumberText.format(count.toDouble(), style)} ${if (abs(count) > 1) "jours" else "jour"}", count.toDouble(), "j"
            )
        }
        val forward = IN.matchEntire(folded)
        val backward = if (forward == null) AGO.matchEntire(folded) else null
        val match = forward ?: backward ?: return null
        val amount = match.groupValues[1].toIntOrNull() ?: return null
        val sign = if (forward != null) 1 else -1
        val unit = match.groupValues[2]
        val day = if (unit.startsWith("mois") || unit.startsWith("month")) {
            addMonths(today, sign * amount)
        } else {
            val days = if (unit.startsWith("j") || unit.startsWith("day")) amount else amount * 7
            civil(epochDay(today) + sign * days)
        }
        return MathDocumentEvaluator.Result(dateText(day), null, null)
    }

    private fun looksLikeDate(text: String): Boolean = NUMERIC_DATE.matches(text) || TEXT_DATE.matches(text)

    /**
     * « 15 mars », « 1er janvier 2027 », « 15/03 », « 15/03/2027 », « 15.3.27 ».
     * Sans année : cette année, ou l'an prochain si la date est passée.
     */
    private fun parseDate(raw: String): Day? {
        val text = raw.removePrefix("le ")
        val day: Int
        val month: Int
        var year: Int? = null
        val textual = TEXT_DATE.matchEntire(text)
        val numeric = if (textual == null) NUMERIC_DATE.matchEntire(text) else null
        if (textual != null) {
            val name = textual.groupValues[2]
            var index = MONTHS.indexOfFirst { it == name || (name.length >= 3 && it.startsWith(name)) }
            if (index < 0) index = ENGLISH_MONTHS.indexOf(name)
            if (index < 0) return null
            day = textual.groupValues[1].toIntOrNull() ?: 0
            month = index + 1
            year = textual.groupValues[3].ifEmpty { null }?.toIntOrNull()
        } else if (numeric != null) {
            day = numeric.groupValues[1].toIntOrNull() ?: 0
            month = numeric.groupValues[2].toIntOrNull() ?: 0
            val typed = numeric.groupValues[3]
            if (typed.isNotEmpty()) year = typed.toIntOrNull()?.let { if (typed.length == 2) 2000 + it else it }
        } else {
            return null
        }
        if (month < 1 || month > 12 || day < 1) return null
        if (year != null) {
            if (day > daysIn(month, year)) return null
            return Day(year, month, day)
        }
        // 29 février sans année : la prochaine année qui l'a.
        var candidate = today.year
        repeat(8) {
            if (day <= daysIn(month, candidate)) {
                val date = Day(candidate, month, day)
                if (epochDay(date) >= epochDay(today)) return date
            }
            candidate += 1
        }
        return null
    }

    // ---- TVA ----

    /**
     * Calcul en décimal (jamais en binaire), arrondi au cent, demi vers le haut en
     * valeur absolue (HALF_UP) : 19,99 HT = 24,19 TTC, 1 250,50 HT = 1 513,11 TTC.
     * Même arrondi sur Mac et iOS (Decimal, `.plain`).
     */
    private fun vat(folded: String): MathDocumentEvaluator.Result? {
        val hundred = java.math.BigDecimal(100)
        val kinds: List<Pair<Regex, (java.math.BigDecimal, java.math.BigDecimal) -> java.math.BigDecimal>> = listOf(
            ADD_VAT to { amount, rate -> amount.multiply(hundred.add(rate)).divide(hundred, 30, java.math.RoundingMode.HALF_UP) },
            REMOVE_VAT to { amount, rate -> amount.multiply(hundred).divide(hundred.add(rate), 30, java.math.RoundingMode.HALF_UP) },
            VAT_ON to { amount, rate -> amount.multiply(rate).divide(hundred, 30, java.math.RoundingMode.HALF_UP) }
        )
        for ((regex, compute) in kinds) {
            val groups = regex.matchEntire(folded)?.groupValues ?: continue
            val amount = groups[2].replace(',', '.').toBigDecimalOrNull() ?: continue
            var rate = java.math.BigDecimal(LINE_VAT_RATE)
            val typedRate = groups[4].ifEmpty { groups[5] }
            if (typedRate.isNotEmpty()) rate = typedRate.replace(',', '.').toBigDecimalOrNull() ?: return null
            if (rate.signum() < 0 || rate > hundred) {
                return MathDocumentEvaluator.Result(INVALID_VAT, null, null, isError = true)
            }
            val value = compute(amount, rate).setScale(2, java.math.RoundingMode.HALF_UP).toDouble()
            if (!value.isFinite()) return null
            val currency = groups[1].ifEmpty { groups[3] }
            val number = NumberText.format(value, style)
            return when (currency) {
                "" -> MathDocumentEvaluator.Result(number, value, null)
                "€", "euro", "euros" -> MathDocumentEvaluator.Result("$number€", value, "€")
                "$", "£", "¥" -> MathDocumentEvaluator.Result("$number$currency", value, currency)
                // Les codes comme le convertisseur : « 121 EUR ».
                else -> MathDocumentEvaluator.Result("$number ${currency.uppercase()}", value, Converter.canonicalUnitToken(currency))
            }
        }
        return null
    }

    // ---- Dimensions ----

    data class Dim(val bytes: Int = 0, val seconds: Int = 0, val frames: Int = 0) {
        operator fun times(other: Dim) = Dim(bytes + other.bytes, seconds + other.seconds, frames + other.frames)
        operator fun div(other: Dim) = Dim(bytes - other.bytes, seconds - other.seconds, frames - other.frames)
        val isKnown: Boolean get() = this in listOf(NONE, SIZE, DURATION, RATE, FRAME_COUNT, FPS)

        companion object {
            val NONE = Dim()
            val SIZE = Dim(bytes = 1)
            val DURATION = Dim(seconds = 1)
            val RATE = Dim(bytes = 1, seconds = -1)
            val FRAME_COUNT = Dim(frames = 1)
            val FPS = Dim(seconds = -1, frames = 1)
        }
    }

    enum class Style { NONE, OCTET, BYTE, BIT }

    /** Une unité écrite : son écriture dans un résultat, sa dimension et son facteur vers la base. */
    data class UnitDef(val display: String, val dim: Dim, val factor: Double, val style: Style = Style.NONE, val binary: Boolean = false)

    private data class Timecode(val hours: Int, val minutes: Int, val seconds: Int, val frames: Int, val drop: Boolean)

    private data class Quantity(
        var value: Double,
        var dim: Dim,
        val unit: UnitDef? = null,
        val compound: Boolean = false,
        /** Valeur écrite devant « fps » (23,976 reste lisible ici ; `value` vaut 24). */
        val typedFps: Double? = null,
        val timecode: Timecode? = null,
        /** Des jours ou des semaines écrits : le résultat peut compter en jours. */
        val days: Boolean = false
    ) {
        val isTimecode: Boolean get() = timecode != null
    }

    private sealed class Target {
        data class OfUnit(val def: UnitDef) : Target()
        data object Duration : Target()
        data object Timecode : Target()
        data class Frames(val label: String) : Target()
        data object Size : Target()
        data object Rate : Target()

        val dim: Dim
            get() = when (this) {
                is OfUnit -> def.dim
                Duration -> Dim.DURATION
                Timecode, is Frames -> Dim.FRAME_COUNT
                Size -> Dim.SIZE
                Rate -> Dim.RATE
            }
    }

    private sealed class Token {
        data class Q(val quantity: Quantity) : Token()
        data class Op(val op: Char) : Token()
        data object Open : Token()
        data object Close : Token()
        data object Connector : Token()
        data object Between : Token()
        data object And : Token()
    }

    private data class Value(val value: Double, val dim: Dim, val timecode: Boolean = false)

    private fun quantities(text: String): Pair<MathDocumentEvaluator.Result, Boolean>? {
        val chars = text
        var tokens = mutableListOf<Token>()
        var target: Target? = null
        /**
         * « poids », « durée », « débit » en tête : une cible seulement si la ligne a une
         * taille, un débit, des images, des fps ou un timecode (« poids 70 + 5 » = 75).
         */
        var softTarget: Target? = null
        val typed = mutableListOf<UnitDef>()

        fun setTarget(value: Target) {
            if (target != null) throw NotOurs()
            if (value is Target.OfUnit && (value.def.dim == Dim.SIZE || value.def.dim == Dim.RATE)) typed.add(value.def)
            target = value
        }

        fun readWord(start: Int): Pair<String, Int> {
            var end = start
            while (end < chars.length && chars[end].isLetter()) end++
            // « Mb/s », « i/s », « images/s »
            if (end > start && end + 1 < chars.length && chars[end] == '/' && chars[end + 1].isLetter()) {
                var next = end + 1
                while (next < chars.length && chars[next].isLetter()) next++
                end = next
            }
            return chars.substring(start, end) to end
        }

        fun skipSpaces(start: Int): Int {
            var index = start
            while (index < chars.length && chars[index].isWhitespace()) index++
            return index
        }

        fun classifyTarget(word: String): Target? {
            val folded = fold(word)
            if (folded in FPS_NAMES) return Target.OfUnit(FPS_UNIT)
            if (folded in FRAME_NAMES) return Target.Frames(if (folded.startsWith("frame")) "frames" else "images")
            if (folded == "timecode" || folded == "tc") return Target.Timecode
            if (folded in listOf("duree", "duration", "temps", "hms")) return Target.Duration
            if (folded in listOf("taille", "size", "poids")) return Target.Size
            if (folded in listOf("debit", "bitrate")) return Target.Rate
            DURATION_UNITS[folded]?.let { return Target.OfUnit(it.first) }
            dataUnit(word)?.let { return Target.OfUnit(it) }
            return null
        }

        var index = 0
        while (index < chars.length) {
            val ch = chars[index]
            if (ch.isWhitespace() || ch == '?' || ch == '\'') { index++; continue }
            if (isDigit(ch)) {
                val (quantity, end) = scanQuantity(chars, index) ?: throw NotOurs()
                val unit = quantity.unit
                if (unit != null && (unit.dim == Dim.SIZE || unit.dim == Dim.RATE)) typed.add(unit)
                tokens.add(Token.Q(quantity))
                index = end
                continue
            }
            when (ch) {
                '+' -> { tokens.add(Token.Op('+')); index++; continue }
                '-' -> {
                    if (index + 1 < chars.length && chars[index + 1] == '>') {
                        val (word, end) = readWord(skipSpaces(index + 2))
                        setTarget(classifyTarget(word) ?: throw NotOurs())
                        index = end
                    } else {
                        tokens.add(Token.Op('-')); index++
                    }
                    continue
                }
                '→' -> {
                    val (word, end) = readWord(skipSpaces(index + 1))
                    setTarget(classifyTarget(word) ?: throw NotOurs())
                    index = end
                    continue
                }
                '*', '×' -> { tokens.add(Token.Op('*')); index++; continue }
                '/', '÷' -> { tokens.add(Token.Op('/')); index++; continue }
                '(' -> { tokens.add(Token.Open); index++; continue }
                ')' -> { tokens.add(Token.Close); index++; continue }
                '@' -> { tokens.add(Token.Connector); index++; continue }
            }
            if (!ch.isLetter()) throw NotOurs()
            val (word, end) = readWord(index)
            val folded = fold(word)
            index = end
            if (folded == "en" || folded == "in" || folded == "to") {
                val next = skipSpaces(index)
                if (next < chars.length && (isDigit(chars[next]) || chars[next] == '(')) {
                    if (folded == "to") throw NotOurs()
                    tokens.add(Token.Connector)
                } else {
                    val (targetWord, targetEnd) = readWord(next)
                    setTarget(classifyTarget(targetWord) ?: throw NotOurs())
                    index = targetEnd
                }
                continue
            }
            if (folded == "combien") {
                var next = skipSpaces(index)
                val (de, deEnd) = readWord(next)
                if (fold(de) == "de" || fold(de) == "d") {
                    next = skipSpaces(deEnd)
                    if (next < chars.length && chars[next] == '\'') next = skipSpaces(next + 1)
                    val (targetWord, targetEnd) = readWord(next)
                    val found = classifyTarget(targetWord)
                    if (found != null) {
                        setTarget(found)
                        index = targetEnd
                    } else {
                        index = deEnd
                    }
                }
                continue
            }
            val leading = LEADING_TARGETS[folded]
            if (tokens.isEmpty() && target == null && softTarget == null && leading != null) { softTarget = leading; continue }
            if (folded in CONNECTORS) { tokens.add(Token.Connector); continue }
            if (folded == "entre" || folded == "between") { tokens.add(Token.Between); continue }
            if (folded == "et" || folded == "and") { tokens.add(Token.And); continue }
            if (folded == "x" || folded == "fois" || folded == "times") { tokens.add(Token.Op('*')); continue }
            if (folded in FILLERS) continue
            throw NotOurs()
        }

        val quantities = tokens.mapNotNull { (it as? Token.Q)?.quantity }
        if (quantities.isEmpty()) return null
        val workDims = listOf(Dim.SIZE, Dim.RATE, Dim.FRAME_COUNT, Dim.FPS)
        if (target == null && softTarget != null && quantities.any { it.isTimecode || it.dim in workDims }) target = softTarget
        var isWork = quantities.any { it.isTimecode || it.compound || it.dim in workDims }
        when (val chosen = target) {
            null -> Unit
            is Target.OfUnit -> if (chosen.def.dim in workDims) isWork = true
            else -> isWork = true
        }
        if (!isWork) return null

        // Timecode : les fps sont le contexte, pas un facteur. Tout devient des images.
        var nominal: Double? = null
        if (quantities.any { it.isTimecode } || target == Target.Timecode) {
            val fpsIndices = tokens.indices.filter { (tokens[it] as? Token.Q)?.quantity?.dim == Dim.FPS }
            if (fpsIndices.size > 1) throw NotOurs()
            val fpsIndex = fpsIndices.firstOrNull() ?: throw Failure(MISSING_FPS)
            val fps = (tokens[fpsIndex] as Token.Q).quantity
            nominal = timecodeRate(fps.typedFps ?: fps.value) ?: throw Failure(TIMECODE_FPS)
            tokens.removeAt(fpsIndex)
            if (fpsIndex > 0 && tokens[fpsIndex - 1] == Token.Connector) tokens.removeAt(fpsIndex - 1)
        }

        val context = nominal != null
        if (nominal != null) {
            val rate: Double = nominal
            for (position in tokens.indices) {
                val quantity = (tokens[position] as? Token.Q)?.quantity ?: continue
                val tc = quantity.timecode
                if (tc != null) {
                    if (tc.drop) throw Failure(DROP_FRAME)
                    if (!(tc.minutes < 60 && tc.seconds < 60 && tc.frames.toDouble() < rate)) throw Failure(INVALID_TIMECODE)
                    tokens[position] = Token.Q(quantity.copy(
                        value = ((tc.hours * 60 + tc.minutes) * 60 + tc.seconds).toDouble() * rate + tc.frames.toDouble(),
                        dim = Dim.FRAME_COUNT
                    ))
                } else if (quantity.dim == Dim.DURATION) {
                    tokens[position] = Token.Q(quantity.copy(value = quantity.value * rate, dim = Dim.FRAME_COUNT))
                }
            }
        }

        // « entre A et B » : B − A.
        if (tokens.firstOrNull() == Token.Between) {
            val andIndex = tokens.indexOf(Token.And)
            if (andIndex <= 1 || andIndex >= tokens.size - 1) throw NotOurs()
            val first = tokens.subList(1, andIndex).toList()
            val second = tokens.subList(andIndex + 1, tokens.size).toList()
            tokens = (listOf(Token.Open) + second + listOf(Token.Close, Token.Op('-'), Token.Open) + first + listOf(Token.Close)).toMutableList()
        }
        while (tokens.firstOrNull() == Token.Connector) tokens.removeAt(0)
        if (tokens.any { it == Token.Between || it == Token.And }) throw NotOurs()
        if (tokens.isEmpty()) throw NotOurs()

        val lone = tokens.size == 1 && target == null && !context
        val value = Parser(tokens, target?.dim).parse()
        val loneUnit = if (lone) (tokens[0] as? Token.Q)?.quantity?.unit else null
        val result = render(value, target, nominal, typed, loneUnit, single = tokens.size == 1, days = quantities.any { it.days })
        return result to lone
    }

    /**
     * Une grandeur à `start` : timecode « 01:02:03:04 », durée « 01:02:03 », durée
     * composée « 1h32m15s », « 1 h 23 min 20 s », « 1h30 », ou un nombre suivi
     * d'une unité. null : unité inconnue (la ligne n'est pas pour ce moteur).
     */
    private fun scanQuantity(chars: String, start: Int): Pair<Quantity, Int>? {
        var end = start
        while (end < chars.length && isDigit(chars[end])) end++
        if (end < chars.length && chars[end] == ':' && end - start <= 3) {
            val hours = chars.substring(start, end).toIntOrNull()
            val minutes = twoDigits(chars, end + 1)
            val seconds = if (end + 3 < chars.length && chars[end + 3] == ':') twoDigits(chars, end + 4) else null
            if (hours != null && minutes != null && seconds != null) {
                val afterSeconds = end + 6
                if (afterSeconds < chars.length && chars[afterSeconds] in ":;.") {
                    val frames = twoDigits(chars, afterSeconds + 1)
                    if (frames != null) {
                        val timecode = Timecode(hours, minutes, seconds, frames, chars[afterSeconds] != ':')
                        return Quantity(0.0, Dim.FRAME_COUNT, timecode = timecode) to afterSeconds + 3
                    }
                }
                if (afterSeconds < chars.length && (chars[afterSeconds] == ':' || chars[afterSeconds] == ';')) return null
                if (minutes >= 60 || seconds >= 60) throw Failure(INVALID_TIMECODE)
                return Quantity(((hours * 60 + minutes) * 60 + seconds).toDouble(), Dim.DURATION, compound = true) to afterSeconds
            }
        }

        val (value, numberEnd) = number(chars, start) ?: return null
        var cursor = numberEnd
        while (cursor < chars.length && chars[cursor].isWhitespace()) cursor++
        var wordEnd = cursor
        while (wordEnd < chars.length && chars[wordEnd].isLetter()) wordEnd++
        if (wordEnd > cursor && wordEnd + 1 < chars.length && chars[wordEnd] == '/' && chars[wordEnd + 1].isLetter()) {
            wordEnd++
            while (wordEnd < chars.length && chars[wordEnd].isLetter()) wordEnd++
        }
        val word = chars.substring(cursor, wordEnd)
        if (word.isEmpty()) return Quantity(value, Dim.NONE) to numberEnd
        val folded = fold(word)
        // Une variable qui tient une durée composée (« d: 1h30 ») revient en
        // secondes marquées « hms » (« jhms » si elle compte des jours).
        if (word == "hms" || word == "jhms") {
            return Quantity(value, Dim.DURATION, compound = true, days = word == "jhms") to wordEnd
        }

        val duration = DURATION_UNITS[folded] ?: if (word == "m") DURATION_UNITS["min"] else null
        if (duration != null) {
            var total = value * duration.first.factor
            var rank = duration.second
            var days = duration.second >= 4
            var parts = 1
            var position = wordEnd
            // « 1h30 » : les minutes collées aux heures.
            if (duration.first.display == "h" && (word == "h" || word == "H") && position < chars.length && isDigit(chars[position])) {
                var digitsEnd = position
                while (digitsEnd < chars.length && isDigit(chars[digitsEnd])) digitsEnd++
                val isMinutes = digitsEnd - position <= 2 &&
                    (digitsEnd == chars.length || !(chars[digitsEnd].isLetter() || chars[digitsEnd] == ':'))
                val minutes = chars.substring(position, digitsEnd).toDoubleOrNull()
                if (isMinutes && minutes != null) {
                    total += minutes * 60
                    parts++
                    position = digitsEnd
                    rank = 2
                }
            }
            while (true) {
                var next = position
                while (next < chars.length && chars[next].isWhitespace()) next++
                if (next >= chars.length || !isDigit(chars[next])) break
                val (partValue, partEnd) = number(chars, next) ?: break
                var unitStart = partEnd
                while (unitStart < chars.length && chars[unitStart].isWhitespace()) unitStart++
                var unitEnd = unitStart
                while (unitEnd < chars.length && chars[unitEnd].isLetter()) unitEnd++
                val partWord = chars.substring(unitStart, unitEnd)
                val part = DURATION_UNITS[fold(partWord)] ?: if (partWord == "m") DURATION_UNITS["min"] else null
                if (part == null || part.second >= rank || (unitEnd < chars.length && chars[unitEnd] == '/')) break
                total += partValue * part.first.factor
                rank = part.second
                if (part.second >= 4) days = true
                parts++
                position = unitEnd
            }
            // « m » seul est un mètre : une minute seulement dans une durée composée.
            if (word == "m" && parts == 1) return null
            return Quantity(total, Dim.DURATION, unit = if (parts == 1) duration.first else null, compound = parts > 1, days = days) to position
        }
        if (folded in FPS_NAMES) {
            if (value <= 0) throw Failure(INVALID_FPS)
            return Quantity(nominalFps(value), Dim.FPS, unit = FPS_UNIT, typedFps = value) to wordEnd
        }
        if (folded in FRAME_NAMES) {
            val label = if (folded.startsWith("frame")) "frames" else "images"
            return Quantity(value, Dim.FRAME_COUNT, unit = UnitDef(label, Dim.FRAME_COUNT, 1.0)) to wordEnd
        }
        dataUnit(word)?.let { return Quantity(value * it.factor, it.dim, unit = it) to wordEnd }
        // Un mot de liaison (« à », « en », « x ») : le nombre est seul, le mot sera lu ensuite.
        if (folded in CONNECTORS || folded in LINK_WORDS || folded in FILLERS) return Quantity(value, Dim.NONE) to numberEnd
        return null
    }

    // ---- Analyse ----

    private inner class Parser(private val tokens: List<Token>, private val targetDim: Dim?) {
        private var position = 0

        fun parse(): Value {
            val value = connected(0)
            if (position != tokens.size) throw NotOurs()
            return value
        }

        /** « A à B », « A pour B », « A en B » : le plus bas des niveaux. */
        private fun connected(depth: Int): Value {
            if (depth >= 32) throw NotOurs()
            var left = sum(depth)
            while (position < tokens.size && tokens[position] == Token.Connector) {
                position++
                val right = sum(depth)
                left = connect(left, right, targetDim)
            }
            return left
        }

        private fun sum(depth: Int): Value {
            var left = product(depth)
            while (position < tokens.size) {
                val op = (tokens[position] as? Token.Op)?.op ?: break
                if (op != '+' && op != '-') break
                position++
                val right = product(depth)
                if (left.dim != right.dim) throw Failure(INCOMPATIBLE)
                left = Value(if (op == '+') left.value + right.value else left.value - right.value,
                    left.dim, left.timecode || right.timecode)
            }
            return left
        }

        private fun product(depth: Int): Value {
            var left = unary(depth)
            while (position < tokens.size) {
                val op = (tokens[position] as? Token.Op)?.op ?: break
                if (op != '*' && op != '/') break
                position++
                val right = unary(depth)
                left = if (op == '*') {
                    Value(left.value * right.value, left.dim * right.dim,
                        (left.timecode && right.dim == Dim.NONE) || (right.timecode && left.dim == Dim.NONE))
                } else {
                    checkDivisor(right)
                    Value(left.value / right.value, left.dim / right.dim, left.timecode && right.dim == Dim.NONE)
                }
            }
            return left
        }

        private fun unary(depth: Int): Value {
            if (depth >= 32) throw NotOurs()
            if (position >= tokens.size) throw NotOurs()
            val op = (tokens[position] as? Token.Op)?.op
            if (op == '-' || op == '+') {
                position++
                val value = unary(depth + 1)
                return if (op == '-') value.copy(value = -value.value) else value
            }
            return primary(depth)
        }

        private fun primary(depth: Int): Value {
            if (position >= tokens.size) throw NotOurs()
            return when (val token = tokens[position]) {
                is Token.Q -> {
                    position++
                    Value(token.quantity.value, token.quantity.dim, token.quantity.isTimecode)
                }
                Token.Open -> {
                    position++
                    val value = connected(depth + 1)
                    if (position >= tokens.size || tokens[position] != Token.Close) throw NotOurs()
                    position++
                    value
                }
                else -> throw NotOurs()
            }
        }
    }

    private fun checkDivisor(divisor: Value) {
        if (divisor.value != 0.0) return
        throw Failure(if (divisor.dim == Dim.RATE) ZERO_RATE else if (divisor.dim == Dim.FPS) INVALID_FPS else ZERO_DIVISION)
    }

    /**
     * Le produit ou le quotient qui donne une grandeur connue (la cible d'abord).
     * Un nombre seul de part ou d'autre (« 2 To à 5 », « 90 min en 3 ») : unités
     * incompatibles, quel que soit le genre. Le nombre seul se multiplie avec « x » ou « * ».
     */
    private fun connect(a: Value, b: Value, targetDim: Dim?): Value {
        if (a.dim == Dim.NONE || b.dim == Dim.NONE) throw Failure(INCOMPATIBLE)
        val productDims = listOf(Dim.SIZE, Dim.FRAME_COUNT)
        val quotientDims = listOf(Dim.DURATION, Dim.RATE, Dim.FPS)
        val candidates = mutableListOf<Pair<Dim, Int>>()
        if (a.dim * b.dim in productDims) candidates.add(a.dim * b.dim to 0)
        if (a.dim / b.dim in quotientDims) candidates.add(a.dim / b.dim to 1)
        if (b.dim / a.dim in quotientDims) candidates.add(b.dim / a.dim to 2)
        val chosen = candidates.firstOrNull { it.first == targetDim } ?: candidates.firstOrNull() ?: throw Failure(INCOMPATIBLE)
        return when (chosen.second) {
            0 -> Value(a.value * b.value, chosen.first)
            1 -> { checkDivisor(b); Value(a.value / b.value, chosen.first) }
            else -> { checkDivisor(a); Value(b.value / a.value, chosen.first) }
        }
    }

    // ---- Écriture ----

    private fun scale(style: Style, binary: Boolean): List<Pair<String, Double>> = when (style) {
        Style.BIT -> BIT_SCALE
        Style.BYTE -> if (binary) BYTE_BINARY_SCALE else BYTE_SCALE
        else -> if (binary) OCTET_BINARY_SCALE else OCTET_SCALE
    }

    /** La plus grande unité où la valeur vaut au moins 1. */
    private fun scaled(value: Double, scale: List<Pair<String, Double>>): Pair<Double, String> {
        var chosen = scale[0]
        for (entry in scale) if (abs(value) >= entry.second) chosen = entry
        return value / chosen.second to chosen.first
    }

    /**
     * `single` : un seul terme (« 01:00:00:00 à 25 fps » s'écrit en images, une somme de timecodes en timecode).
     * `days` : des jours écrits dans la ligne ; sinon une durée reste en heures (« 42 h 30 min »).
     */
    private fun render(
        value: Value,
        target: Target?,
        nominal: Double?,
        typed: List<UnitDef>,
        loneUnit: UnitDef?,
        single: Boolean,
        days: Boolean
    ): MathDocumentEvaluator.Result {
        fun durationResult(seconds: Double) =
            MathDocumentEvaluator.Result(durationText(seconds, days, style), seconds, if (days) "jhms" else "hms")

        if (!value.value.isFinite()) throw Failure(TOO_LARGE)
        var amount = value.value
        var dim = value.dim
        // Avec des fps de timecode, images et durées se convertissent pour la cible.
        if (nominal != null && target != null && target.dim == Dim.DURATION && dim == Dim.FRAME_COUNT) {
            amount /= nominal
            dim = Dim.DURATION
        }
        if (!dim.isKnown) throw Failure(INCOMPATIBLE)

        val sizeStyle = when {
            typed.any { it.style == Style.OCTET } -> Style.OCTET
            typed.any { it.style == Style.BYTE } -> Style.BYTE
            else -> Style.OCTET
        }
        val binary = typed.any { it.binary }
        val rateStyle = typed.firstOrNull { it.dim == Dim.RATE }?.style ?: sizeStyle

        fun unitResult(number: Double, display: String) =
            MathDocumentEvaluator.Result("${NumberText.format(number, style)} $display", number, display)

        if (target != null) {
            if (target.dim != dim) throw Failure(INCOMPATIBLE)
            return when (target) {
                is Target.OfUnit -> unitResult(amount / target.def.factor, target.def.display)
                Target.Duration -> durationResult(amount)
                Target.Timecode -> MathDocumentEvaluator.Result(
                    timecodeText(amount, nominal ?: throw Failure(MISSING_FPS)), amount, "images")
                is Target.Frames -> unitResult(amount, target.label)
                Target.Size -> scaled(amount, scale(sizeStyle, binary)).let { unitResult(it.first, it.second) }
                Target.Rate -> scaled(amount, scale(rateStyle, binary)).let { unitResult(it.first, it.second + "/s") }
            }
        }

        if (loneUnit != null && loneUnit.dim == dim) return unitResult(amount / loneUnit.factor, loneUnit.display)
        return when (dim) {
            Dim.FRAME_COUNT ->
                if (value.timecode && !single && nominal != null) {
                    MathDocumentEvaluator.Result(timecodeText(amount, nominal), amount, "images")
                } else {
                    unitResult(amount, "images")
                }
            Dim.DURATION -> durationResult(amount)
            Dim.SIZE -> scaled(amount, scale(sizeStyle, binary)).let { unitResult(it.first, it.second) }
            Dim.RATE -> scaled(amount, scale(rateStyle, binary)).let { unitResult(it.first, it.second + "/s") }
            Dim.FPS -> unitResult(amount, "fps")
            else -> MathDocumentEvaluator.Result(NumberText.format(amount, style), amount, null)
        }
    }

    companion object {
        const val INCOMPATIBLE = "⚠︎ unités incompatibles"
        const val MISSING_FPS = "⚠︎ fps manquants (« à 25 fps »)"
        const val INVALID_FPS = "⚠︎ fps invalide"
        const val TIMECODE_FPS = "⚠︎ fps non pris en charge en timecode"
        const val INVALID_TIMECODE = "⚠︎ timecode invalide"
        const val DROP_FRAME = "⚠︎ drop-frame non pris en charge"
        const val ZERO_RATE = "⚠︎ débit nul"
        const val ZERO_DIVISION = "⚠︎ division par zéro"
        const val NOT_WHOLE_FRAMES = "⚠︎ nombre d'images non entier"
        const val TOO_LARGE = "⚠︎ nombre trop grand"
        const val INVALID_DATE = "⚠︎ date invalide"
        const val INVALID_VAT = "⚠︎ taux de TVA invalide"

        /**
         * Une TVA sans taux écrit se calcule toujours à 21 % : la même ligne donne le
         * même résultat sur tous les appareils, quel que soit leur réglage. Le réglage
         * ne sert qu'à la barre, qui écrit son taux dans la ligne ([commandLine]).
         */
        const val LINE_VAT_RATE = MathSettings.DEFAULT_VAT_RATE

        /**
         * Les mots d'appel de la barre, retirés avant de reconnaître la phrase :
         * « calcule 100 HT en TTC », « convertis 1 Go en Mo ». « combien » reste : il
         * fait partie de la question. Même motif sur Mac et iOS.
         */
        private val CALL_WORDS = Regex(
            "^(?:calcule[sz]?|calculer|calcul|convertis(?:sez)?|convertir|converti|conversion(?:\\s+de)?)(?:[- ]moi)?\\s*:?\\s+",
            RegexOption.IGNORE_CASE
        )

        /** La demande telle qu'elle est écrite dans la note : sans mot d'appel, sans « = » ni « ? » final. */
        fun cleanedQuestion(question: String): String = CALL_WORDS.replaceFirst(trimmedLine(question), "")

        /** Sans « = » ni « ? » final. */
        fun trimmedLine(line: String): String = line.trim().trimEnd { it == '=' || it == '?' || it.isWhitespace() }

        private fun foldedLine(text: String): String =
            fold(trimmedLine(NumberText.normalizeGrouping(Normalizer.normalize(text.replace('’', '\''), Normalizer.Form.NFC))))

        /**
         * La ligne que la barre écrit : une TVA sans taux reçoit le taux du réglage quand
         * il n'est pas 21 % (« 100 HT en TTC (6 %) »). La ligne garde ainsi son résultat
         * sur un appareil réglé autrement.
         */
        fun commandLine(phrase: String, vatRate: Double, style: NumberStyle): String {
            val rate = MathSettings.sanitized(vatRate)
            if (rate == LINE_VAT_RATE) return phrase
            val folded = foldedLine(phrase)
            for (regex in listOf(ADD_VAT, REMOVE_VAT, VAT_ON)) {
                val groups = regex.matchEntire(folded)?.groupValues ?: continue
                if (groups[4].isNotEmpty() || groups[5].isNotEmpty()) return phrase
                return "$phrase (${NumberText.format(rate, style)} %)"
            }
            return phrase
        }

        enum class VatPhrase { CONVERT, ON }

        /** Une phrase de TVA : CONVERT (« 100 HT en TTC » : ht, ttc, tva y sont des mots) ou ON (« TVA sur 250 »). */
        fun vatPhrase(text: String): VatPhrase? {
            val folded = foldedLine(text)
            if (ADD_VAT.matches(folded) || REMOVE_VAT.matches(folded)) return VatPhrase.CONVERT
            return if (VAT_ON.matches(folded)) VatPhrase.ON else null
        }

        private val SPACES = Regex("[\\s\\u00A0\\u2009\\u202F]+")
        private val MARKS = Regex("\\p{Mn}+")

        /** Minuscules sans accents, blancs réduits à une espace. */
        fun fold(text: String): String {
            val stripped = MARKS.replace(Normalizer.normalize(text, Normalizer.Form.NFD), "")
            return SPACES.replace(stripped.lowercase(Locale.ROOT), " ").trim()
        }

        private val MONTHS = listOf("janvier", "fevrier", "mars", "avril", "mai", "juin", "juillet", "aout",
            "septembre", "octobre", "novembre", "decembre")
        private val ENGLISH_MONTHS = listOf("january", "february", "march", "april", "may", "june", "july", "august",
            "september", "october", "november", "december")
        private val MONTH_NAMES = listOf("janvier", "février", "mars", "avril", "mai", "juin", "juillet", "août",
            "septembre", "octobre", "novembre", "décembre")
        private val WEEKDAY_NAMES = listOf("dimanche", "lundi", "mardi", "mercredi", "jeudi", "vendredi", "samedi")

        private val UNTIL = Regex("^(?:combien de |nombre de )?(?:jours|days) (?:jusqu'(?:au|a la|a) |avant (?:le )?|until (?:the )?|till |to )(?:le )?(.+)$")
        private val IN = Regex("^(?:quelle date |date |le jour )?(?:dans|in) ([0-9]{1,5}) (jours?|j|semaines?|sem|mois|days?|weeks?|months?)$")
        private val AGO = Regex("^(?:quelle date |date |le jour )?il y a ([0-9]{1,5}) (jours?|j|semaines?|sem|mois)$")
        private val TEXT_DATE = Regex("^([0-9]{1,2})(?:er)? ([a-z]+)\\.?(?: ([0-9]{4}))?$")
        private val NUMERIC_DATE = Regex("^([0-9]{1,2})[/.-]([0-9]{1,2})(?:[/.-]([0-9]{4}|[0-9]{2}))?$")

        fun dateText(day: Day): String {
            val weekday = WEEKDAY_NAMES[((epochDay(day) % 7) + 11) % 7]
            val number = if (day.day == 1) "1er" else "${day.day}"
            return "$weekday $number ${MONTH_NAMES[day.month - 1]} ${day.year}"
        }

        private fun isLeap(year: Int) = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0

        private fun daysIn(month: Int, year: Int) = when (month) {
            2 -> if (isLeap(year)) 29 else 28
            4, 6, 9, 11 -> 30
            else -> 31
        }

        private fun addMonths(day: Day, count: Int): Day {
            val index = day.year * 12 + (day.month - 1) + count
            val year = Math.floorDiv(index, 12)
            val month = index - year * 12 + 1
            return Day(year, month, minOf(day.day, daysIn(month, year)))
        }

        /** Jours depuis le 1er janvier 1970 (calendrier grégorien proleptique). */
        fun epochDay(day: Day): Int {
            val y = if (day.month <= 2) day.year - 1 else day.year
            val era = (if (y >= 0) y else y - 399) / 400
            val yoe = y - era * 400
            val mp = (day.month + 9) % 12
            val doy = (153 * mp + 2) / 5 + day.day - 1
            val doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
            return era * 146_097 + doe - 719_468
        }

        fun civil(days: Int): Day {
            val z = days + 719_468
            val era = (if (z >= 0) z else z - 146_096) / 146_097
            val doe = z - era * 146_097
            val yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
            val doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
            val mp = (5 * doy + 2) / 153
            val d = doy - (153 * mp + 2) / 5 + 1
            val m = if (mp < 10) mp + 3 else mp - 9
            return Day(yoe + era * 400 + (if (m <= 2) 1 else 0), m, d)
        }

        private const val NUMBER_TEXT = "[-+]?[0-9]+(?:[.,][0-9]+)?"
        private const val CURRENCY_TEXT = "(?:€|\\$|£|¥|eur|euros?|usd|gbp|chf|cad|jpy)"
        private const val AMOUNT_TEXT = "($CURRENCY_TEXT)?\\s*($NUMBER_TEXT)\\s*($CURRENCY_TEXT)?"
        private const val EXCLUSIVE_TEXT = "(?:htva|ht|hors tva|hors taxes?|excl\\.? tva|excl\\.? vat|ex vat)"
        private const val INCLUSIVE_TEXT = "(?:ttc|tvac|tvai|tva comprise|tva incluse|toutes taxes comprises|incl\\.? tva|incl\\.? vat)"
        private const val TOWARDS_TEXT = "(?:\\s+(?:en|to|in|vers)\\s+|\\s*(?:->|→)\\s*)"
        /** Taux écrit : « à 6 % » (groupe 4) ou « (6 %) » (groupe 5, l'écriture de la barre). */
        private const val RATE_TEXT = "(?:\\s*(?:a|@|avec|at|with|de)\\s*($NUMBER_TEXT)\\s*%(?:\\s*(?:de )?tva)?|\\s*\\(\\s*($NUMBER_TEXT)\\s*%\\s*\\))?"
        private val ADD_VAT = Regex("^$AMOUNT_TEXT\\s*$EXCLUSIVE_TEXT$TOWARDS_TEXT$INCLUSIVE_TEXT$RATE_TEXT$")
        private val REMOVE_VAT = Regex("^$AMOUNT_TEXT\\s*$INCLUSIVE_TEXT$TOWARDS_TEXT$EXCLUSIVE_TEXT$RATE_TEXT$")
        private val VAT_ON = Regex("^(?:la )?(?:tva|vat)\\s+(?:sur|de|on|of|pour)\\s+$AMOUNT_TEXT(?:\\s*$EXCLUSIVE_TEXT)?$RATE_TEXT$")

        private val DATA_UNITS: Map<String, UnitDef> = buildMap {
            fun add(names: List<String>, display: String, factor: Double, style: Style, binary: Boolean = false) {
                for (name in names) put(name, UnitDef(display, Dim.SIZE, factor, style, binary))
            }
            add(listOf("b", "bit", "bits"), "bit", 0.125, Style.BIT)
            add(listOf("kb", "Kb", "kbit", "Kbit", "kbits", "Kbits"), "kb", 125.0, Style.BIT)
            add(listOf("Mb", "mb", "Mbit", "mbit", "Mbits"), "Mb", 125_000.0, Style.BIT)
            add(listOf("Gb", "gb", "Gbit", "gbit", "Gbits"), "Gb", 125_000_000.0, Style.BIT)
            add(listOf("Tb", "tb", "Tbit", "tbit", "Tbits"), "Tb", 125_000_000_000.0, Style.BIT)
            add(listOf("o", "octet", "octets"), "o", 1.0, Style.OCTET)
            add(listOf("Ko", "ko", "KO"), "Ko", 1e3, Style.OCTET)
            add(listOf("Mo", "mo", "MO"), "Mo", 1e6, Style.OCTET)
            add(listOf("Go", "go", "GO"), "Go", 1e9, Style.OCTET)
            add(listOf("To", "TO"), "To", 1e12, Style.OCTET)
            add(listOf("Po", "po", "PO"), "Po", 1e15, Style.OCTET)
            add(listOf("Kio", "kio"), "Kio", 1024.0, Style.OCTET, binary = true)
            add(listOf("Mio", "mio"), "Mio", 1_048_576.0, Style.OCTET, binary = true)
            add(listOf("Gio", "gio"), "Gio", 1_073_741_824.0, Style.OCTET, binary = true)
            add(listOf("Tio", "tio"), "Tio", 1_099_511_627_776.0, Style.OCTET, binary = true)
            add(listOf("B", "byte", "bytes"), "B", 1.0, Style.BYTE)
            add(listOf("kB", "KB"), "kB", 1e3, Style.BYTE)
            add(listOf("MB"), "MB", 1e6, Style.BYTE)
            add(listOf("GB"), "GB", 1e9, Style.BYTE)
            add(listOf("TB"), "TB", 1e12, Style.BYTE)
            add(listOf("PB"), "PB", 1e15, Style.BYTE)
            add(listOf("KiB", "kiB"), "KiB", 1024.0, Style.BYTE, binary = true)
            add(listOf("MiB"), "MiB", 1_048_576.0, Style.BYTE, binary = true)
            add(listOf("GiB"), "GiB", 1_073_741_824.0, Style.BYTE, binary = true)
            add(listOf("TiB"), "TiB", 1_099_511_627_776.0, Style.BYTE, binary = true)
        }

        private val FPS_NAMES = setOf("fps", "ips", "i/s", "img/s", "im/s", "image/s", "images/s", "frame/s", "frames/s")
        private val FRAME_NAMES = setOf("image", "images", "img", "frame", "frames")
        val FPS_UNIT = UnitDef("fps", Dim.FPS, 1.0)

        private val DURATION_UNITS: Map<String, Pair<UnitDef, Int>> = buildMap {
            fun add(names: List<String>, display: String, factor: Double, rank: Int) {
                for (name in names) put(name, UnitDef(display, Dim.DURATION, factor) to rank)
            }
            add(listOf("s", "sec", "secs", "seconde", "secondes", "second", "seconds"), "s", 1.0, 1)
            add(listOf("min", "mins", "mn", "minute", "minutes"), "min", 60.0, 2)
            add(listOf("h", "hr", "hrs", "heure", "heures", "hour", "hours"), "h", 3600.0, 3)
            add(listOf("j", "jour", "jours", "day", "days"), "j", 86400.0, 4)
            add(listOf("sem", "semaine", "semaines", "week", "weeks"), "sem", 604_800.0, 5)
        }

        private val CONNECTORS = setOf("a", "at", "pour", "for", "sur")
        private val LINK_WORDS = setOf("en", "in", "to", "et", "and", "x", "fois", "times")
        private val FILLERS = setOf(
            "de", "d", "du", "des", "il", "y", "faut", "fait", "font", "est", "quel", "quelle", "quels", "quelles",
            "le", "la", "les", "l", "un", "une", "of", "how", "much", "many", "is", "what", "the", "ca", "cela",
            "copier", "copie", "transferer", "transfert", "envoyer", "telecharger", "enregistrer", "filmer", "tourner",
            "stocker", "faudra", "aura", "prend", "prendra", "mettre", "met", "duree", "temps", "taille", "poids", "debit"
        )
        private val LEADING_TARGETS: Map<String, Target> = mapOf(
            "duree" to Target.Duration, "duration" to Target.Duration, "temps" to Target.Duration,
            "taille" to Target.Size, "poids" to Target.Size, "size" to Target.Size,
            "debit" to Target.Rate, "bitrate" to Target.Rate
        )

        private val OCTET_SCALE = listOf("o" to 1.0, "Ko" to 1e3, "Mo" to 1e6, "Go" to 1e9, "To" to 1e12, "Po" to 1e15)
        private val OCTET_BINARY_SCALE = listOf("o" to 1.0, "Kio" to 1024.0, "Mio" to 1_048_576.0, "Gio" to 1_073_741_824.0, "Tio" to 1_099_511_627_776.0)
        private val BYTE_SCALE = listOf("B" to 1.0, "kB" to 1e3, "MB" to 1e6, "GB" to 1e9, "TB" to 1e12, "PB" to 1e15)
        private val BYTE_BINARY_SCALE = listOf("B" to 1.0, "KiB" to 1024.0, "MiB" to 1_048_576.0, "GiB" to 1_073_741_824.0, "TiB" to 1_099_511_627_776.0)
        private val BIT_SCALE = listOf("bit" to 0.125, "kb" to 125.0, "Mb" to 125_000.0, "Gb" to 125_000_000.0, "Tb" to 125_000_000_000.0)

        private fun isDigit(ch: Char) = ch in '0'..'9'

        /** Taille ou débit écrit (« Go », « Mb/s », « Mbps »), casse comprise : « Mb » est un mégabit, « MB » un mégaoctet. */
        fun dataUnit(word: String): UnitDef? {
            DATA_UNITS[word]?.let { return it }
            val base = when {
                word.endsWith("/s") && word.length > 2 -> word.dropLast(2)
                word.endsWith("ps") && word.length > 2 -> word.dropLast(2)
                else -> return null
            }
            val size = DATA_UNITS[base] ?: return null
            return UnitDef(size.display + "/s", Dim.RATE, size.factor, size.style, size.binary)
        }

        /** Fps acceptés pour un timecode ; 23,976, 29,97 et 59,94 comptent comme 24, 30 et 60 (non-drop). */
        fun timecodeRate(typed: Double): Double? {
            val rates = listOf(23.976 to 24.0, 23.98 to 24.0, 24.0 to 24.0, 25.0 to 25.0, 29.97 to 30.0, 30.0 to 30.0,
                48.0 to 48.0, 50.0 to 50.0, 59.94 to 60.0, 60.0 to 60.0)
            return rates.firstOrNull { abs(typed - it.first) < 1e-9 }?.second
        }

        /** Fps comme facteur : 23,976, 29,97 et 59,94 comptent comme 24, 30 et 60 images par seconde de timecode. */
        fun nominalFps(typed: Double): Double = when {
            abs(typed - 23.976) < 1e-9 || abs(typed - 23.98) < 1e-9 -> 24.0
            abs(typed - 29.97) < 1e-9 -> 30.0
            abs(typed - 59.94) < 1e-9 -> 60.0
            else -> typed
        }

        private fun number(chars: String, start: Int): Pair<Double, Int>? {
            var end = start
            while (end < chars.length && isDigit(chars[end])) end++
            if (end + 1 < chars.length && (chars[end] == '.' || chars[end] == ',') && isDigit(chars[end + 1])) {
                end++
                while (end < chars.length && isDigit(chars[end])) end++
            }
            if (end <= start) return null
            val value = chars.substring(start, end).replace(',', '.').toDoubleOrNull() ?: return null
            return value to end
        }

        /** Deux chiffres exactement à `start`. */
        private fun twoDigits(chars: String, start: Int): Int? {
            if (start + 1 >= chars.length || !isDigit(chars[start]) || !isDigit(chars[start + 1])) return null
            if (start + 2 < chars.length && isDigit(chars[start + 2])) return null
            return chars.substring(start, start + 2).toInt()
        }

        /**
         * « 1 h 23 min 20 s », « 42 h 30 min », « 41.6667 s » ; « 2 j 3 h » seulement avec
         * [allowDays] (des jours ou des semaines écrits dans la ligne).
         */
        fun durationText(seconds: Double, allowDays: Boolean = false, style: NumberStyle = NumberStyle.DOT): String {
            if (!seconds.isFinite()) throw Failure(TOO_LARGE)
            if (abs(seconds) >= 1e15) return "${NumberText.format(seconds, style)} s"
            val rounded = floor(abs(seconds) * 10000 + 0.5) / 10000
            if (rounded == 0.0) return "0 s"
            var whole = floor(rounded).toLong()
            val fraction = rounded - whole.toDouble()
            val days = if (allowDays) whole / 86400 else 0L
            if (allowDays) whole %= 86400
            val hours = whole / 3600; whole %= 3600
            val minutes = whole / 60
            val secs = (whole % 60).toDouble() + fraction
            val parts = mutableListOf<String>()
            if (days > 0) parts.add("${NumberText.format(days.toDouble(), style)} j")
            if (hours > 0) parts.add("${NumberText.format(hours.toDouble(), style)} h")
            if (minutes > 0) parts.add("$minutes min")
            if (secs > 0) parts.add("${NumberText.format(secs, style)} s")
            return (if (seconds < 0) "-" else "") + parts.joinToString(" ")
        }

        /** « 01:32:15:00 » : images entières à `rate` images par seconde de timecode. */
        fun timecodeText(frames: Double, rate: Double): String {
            if (!frames.isFinite() || abs(frames) >= 1e15) throw Failure(TOO_LARGE)
            val whole = floor(abs(frames) + 0.5)
            if (abs(abs(frames) - whole) >= 1e-6) throw Failure(NOT_WHOLE_FRAMES)
            val perSecond = rate.toLong()
            var total = whole.toLong()
            val ff = total % perSecond; total /= perSecond
            val ss = total % 60; total /= 60
            val mm = total % 60
            val hh = total / 60
            fun two(value: Long) = if (value < 10) "0$value" else "$value"
            return (if (frames < 0 && whole > 0) "-" else "") + "${two(hh)}:${two(mm)}:${two(ss)}:${two(ff)}"
        }
    }
}

/**
 * Réglages des calculs : le taux de TVA (21 % par défaut, décision 12 du
 * 21 décembre 2026). Lu par les notes math et la barre ; tenu à jour depuis
 * AppSettings.vatRate (même rôle que la clé « mathVATRate » sur Mac et iOS).
 */
object MathSettings {
    const val DEFAULT_VAT_RATE = 21.0

    /** Le taux que la barre écrit dans une nouvelle ligne de TVA (jamais celui d'une ligne déjà écrite). */
    @Volatile var vatRate: Double = DEFAULT_VAT_RATE
        set(value) { field = sanitized(value) }

    /** Une valeur hors de 0–100 % revient à 21 %. */
    fun sanitized(rate: Double): Double = if (rate.isFinite() && rate >= 0 && rate <= 100) rate else DEFAULT_VAT_RATE

    /** Un taux tapé dans les réglages (« 21 », « 5,5 », « 6 % ») ; null hors de 0–100 % ou illisible. */
    fun parse(text: String): Double? {
        val cleaned = text.trim().removeSuffix("%").trim().replace(',', '.')
        if (cleaned.isEmpty() || cleaned.any { !(it in '0'..'9' || it in ".-+eE") }) return null
        val rate = cleaned.toDoubleOrNull() ?: return null
        return if (rate.isFinite() && rate >= 0 && rate <= 100) rate else null
    }

    /** Le taux dans l'écriture du système (« 5,5 » en français). */
    fun text(rate: Double): String = NumberText.format(sanitized(rate), NumberStyle.system())

    /** Texte d'aide des réglages, le même sur Mac et iOS (MathSettings.help). */
    const val HELP = "Le taux que la barre ⌘K écrit dans une nouvelle ligne de TVA : « 100 HT en TTC (6 %) ». Une ligne sans taux écrit se calcule toujours à 21 %, sur tous les appareils ; changer ce réglage ne modifie pas les lignes déjà écrites. De 0 à 100 %. Les nombres des résultats suivent la langue du système : « 148,5 Go » en français, « 148.5 Go » en anglais."
}
