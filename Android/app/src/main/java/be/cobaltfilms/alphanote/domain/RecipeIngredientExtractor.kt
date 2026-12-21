package be.cobaltfilms.alphanote.domain

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.Charset
import java.nio.charset.CodingErrorAction
import java.util.concurrent.TimeUnit

/**
 * Lit la liste d'ingrédients d'une page de recette, sans IA — port de
 * Services/RecipeIngredientExtractor.swift. La plupart des sites publient la
 * recette en données structurées schema.org (`recipeIngredient`, JSON-LD ou
 * microdonnées) ; une page qui n'en publie pas est un échec franc.
 */
object RecipeIngredientExtractor {

    data class Recipe(val title: String?, val ingredients: List<String>)

    sealed class Failure(val message: String) {
        class Http(status: Int) : Failure(httpMessage(status))
        object Offline : Failure("pas de connexion à Internet")
        object TimedOut : Failure("le site n'a pas répondu à temps, réessaie plus tard")
        object Unreachable : Failure("site injoignable, vérifie le lien et la connexion")
        object Unreadable : Failure("page illisible")
        object NoStructuredRecipe : Failure("aucune liste d'ingrédients structurée sur la page")
    }

    private fun httpMessage(status: Int): String = when (status) {
        401, 403, 451 -> "le site refuse de donner la page à l'app (HTTP $status)"
        404, 410 -> "page introuvable, vérifie le lien (HTTP $status)"
        in 500..599 -> "le site est en panne, réessaie plus tard (HTTP $status)"
        else -> "la page répond HTTP $status"
    }

    /**
     * L'erreur réseau dite en clair (mêmes messages que Swift). Hors ligne,
     * Android échoue souvent dès la résolution du nom (UnknownHostException) :
     * « site injoignable » dit alors de vérifier aussi la connexion.
     */
    fun failureOf(error: Throwable): Failure = when (error) {
        is java.io.InterruptedIOException -> Failure.TimedOut
        is java.net.NoRouteToHostException -> Failure.Offline
        is java.net.UnknownHostException, is java.net.ConnectException -> Failure.Unreachable
        else -> Failure.Unreadable
    }

    sealed class Outcome {
        data class Ok(val recipe: Recipe) : Outcome()
        data class Ko(val failure: Failure) : Outcome()
    }

    const val MAX_INGREDIENTS = 60

    private val URL_PATTERN = Regex("""(?i)\bhttps?://[^\s<>()"]+|\bwww\.[^\s<>()"]+""")

    /** Premier lien http(s) de la demande (« www. » complété en https). */
    fun firstUrl(text: String): String? {
        val raw = URL_PATTERN.find(text)?.value?.trimEnd('.', ',', ';', ':', '!', '?', ')', ']', '}', '"') ?: return null
        return if (raw.lowercase().startsWith("www.")) "https://$raw" else raw
    }

    // ---- Réseau ----

    suspend fun fetch(url: String, timeoutMs: Long = 15_000): Outcome = withContext(Dispatchers.IO) {
        val client = OkHttpClient.Builder()
            .connectTimeout(timeoutMs, TimeUnit.MILLISECONDS)
            .readTimeout(timeoutMs, TimeUnit.MILLISECONDS)
            .build()
        val request = try {
            Request.Builder().url(url)
                // Certains sites refusent les clients sans User-Agent de navigateur.
                .header("User-Agent", "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36")
                .header("Accept", "text/html,application/xhtml+xml")
                .header("Accept-Language", "fr,en;q=0.8")
                .build()
        } catch (_: IllegalArgumentException) {
            return@withContext Outcome.Ko(Failure.Unreadable)
        }
        try {
            client.newCall(request).execute().use { response ->
                if (!response.isSuccessful) return@withContext Outcome.Ko(Failure.Http(response.code))
                val bytes = response.body?.bytes() ?: return@withContext Outcome.Ko(Failure.Unreadable)
                val html = decodeHtml(bytes, charsetOf(response.header("Content-Type")))
                val recipe = extract(html) ?: return@withContext Outcome.Ko(Failure.NoStructuredRecipe)
                Outcome.Ok(recipe)
            }
        } catch (error: Exception) {
            Outcome.Ko(failureOf(error))
        }
    }

    private val CHARSET_PARAMETER = Regex("""(?i)\bcharset\s*=\s*["']?([^\s;"']+)""")

    /** Le charset d'un en-tête `Content-Type` (« text/html; charset=ISO-8859-15 »), s'il en déclare un. */
    fun charsetOf(contentType: String?): String? = contentType?.let { CHARSET_PARAMETER.find(it)?.groupValues?.get(1) }

    private val WINDOWS_1252 = Charset.forName("windows-1252")
    private val LATIN1_LABELS = setOf(
        "iso-8859-1", "iso8859-1", "iso_8859-1", "latin1", "l1", "us-ascii", "ascii",
        "windows-1252", "cp1252", "x-cp1252"
    )
    private val META_CHARSET = Regex("""(?i)<meta\b[^>]*?\bcharset\s*=\s*["']?\s*([A-Za-z0-9_.:\-]+)""")

    /**
     * Le texte d'une page, dans l'ordre des navigateurs : une marque d'ordre des
     * octets (BOM), puis le charset de l'en-tête HTTP ([declaredCharset]), puis
     * celui d'une balise `<meta>` des premiers octets, enfin, sans déclaration,
     * UTF-8 si les octets le sont, sinon windows-1252 (ce que lisent les
     * navigateurs pour une page ancienne). Un charset déclaré mais inconnu est
     * ignoré. Même règle que Swift (docs/vectors/recipe-pages.json, `decoding`) ;
     * OkHttp `body.string()` lisait l'en-tête seul, jamais la balise meta.
     */
    fun decodeHtml(bytes: ByteArray, declaredCharset: String? = null): String {
        fun startsWith(vararg head: Int) = bytes.size >= head.size && head.indices.all { bytes[it] == head[it].toByte() }
        if (startsWith(0xEF, 0xBB, 0xBF)) return String(bytes, 3, bytes.size - 3, Charsets.UTF_8)
        if (startsWith(0xFF, 0xFE)) return String(bytes, 2, bytes.size - 2, Charsets.UTF_16LE)
        if (startsWith(0xFE, 0xFF)) return String(bytes, 2, bytes.size - 2, Charsets.UTF_16BE)
        val head = String(bytes, 0, minOf(bytes.size, 2048), Charsets.ISO_8859_1)
        for (label in listOf(declaredCharset, META_CHARSET.find(head)?.groupValues?.get(1))) {
            decodeWith(bytes, label ?: continue)?.let { return it }
        }
        try {
            return Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(bytes)).toString()
        } catch (_: CharacterCodingException) {
            // Pas du UTF-8 strict : une page UTF-8 avec un octet isolé garde ses
            // accents si les séquences valides l'emportent sur les octets cassés.
            val lenient = String(bytes, Charsets.UTF_8)
            val broken = lenient.count { it == '\uFFFD' }
            val multibyte = lenient.count { it > '\u007F' && it != '\uFFFD' }
            return if (multibyte > broken) lenient else String(bytes, WINDOWS_1252)
        }
    }

    /** Lit [bytes] avec le charset nommé, ou null si le nom est inconnu. Les noms Latin-1 se lisent en windows-1252, comme dans les navigateurs. */
    private fun decodeWith(bytes: ByteArray, label: String): String? {
        val name = label.trim().trim('"', '\'').lowercase()
        return when {
            name == "utf-8" || name == "utf8" -> String(bytes, Charsets.UTF_8)
            name in LATIN1_LABELS -> String(bytes, WINDOWS_1252)
            else -> try {
                String(bytes, Charset.forName(name))
            } catch (_: IllegalArgumentException) {
                null
            }
        }
    }

    // ---- Analyse (pure) ----

    fun extract(html: String): Recipe? {
        val recipe = extractFromJsonLd(html) ?: extractFromMicrodata(html) ?: return null
        // Certains sites (WordPress) ne publient que les noms, sans quantités
        // (« Ail », « Carottes »…) : on reprend alors la liste visible sous le
        // titre « Ingrédients », si elle recouvre bien ces noms.
        if (lacksQuantities(recipe.ingredients)) {
            visibleIngredientList(html, recipe.ingredients)?.let { return Recipe(recipe.title, it) }
        }
        return recipe
    }

    // ---- Liste visible (quantités absentes des données structurées) ----

    fun lacksQuantities(items: List<String>): Boolean =
        items.count { item -> item.any(Char::isDigit) } < items.size * 0.3

    private val SCRIPT_OR_STYLE = Regex("(?is)<(script|style)\\b.*?</\\1>")
    private val INGREDIENTS_ANCHOR = Regex("(?i)ingr[ée]dients?")
    private val LIST_ITEM = Regex("(?is)<li\\b[^>]*>(.*?)</li>")
    private val STOP_HEADING = Regex("(?i)<h[1-6][^>]*>(?:\\s|<[^>]+>)*(pr[ée]paration|instructions?|[ée]tapes|d[ée]roul[ée]|method|directions|steps)")

    /**
     * Les `<li>` qui suivent un titre « Ingrédients », jusqu'au titre de la
     * préparation. Gardés seulement s'ils recouvrent au moins 60 % des noms
     * structurés : un menu ou une autre liste de la page ne passe pas.
     */
    fun visibleIngredientList(html: String, names: List<String>): List<String>? {
        val page = SCRIPT_OR_STYLE.replace(html, "")
        val keys = names.mapNotNull(::matchKey)
        if (keys.isEmpty()) return null
        for (anchor in INGREDIENTS_ANCHOR.findAll(page)) {
            val start = anchor.range.last + 1
            var end = minOf(page.length, start + 20_000)
            STOP_HEADING.find(page.substring(start, end))?.let { end = start + it.range.first }
            val lines = clean(LIST_ITEM.findAll(page.substring(start, end)).map { it.groupValues[1] }.toList())
                .filter { it.length <= 200 && !it.endsWith(":") }
            if (lines.size < (names.size + 1) / 2) continue
            val folded = lines.map(::fold)
            val covered = keys.count { key -> folded.any { it.contains(key) } }
            if (covered >= keys.size * 0.6) return lines
        }
        return null
    }

    /** « Patates douces » → « patate » : premier mot, sans accent ni pluriel. */
    private fun matchKey(name: String): String? {
        var word = fold(name).split(Regex("[^\\p{L}]+")).firstOrNull { it.isNotEmpty() } ?: return null
        if (word.length > 4 && (word.endsWith("s") || word.endsWith("x"))) word = word.dropLast(1)
        return word.takeIf { it.length >= 3 }
    }

    private fun fold(text: String): String =
        java.text.Normalizer.normalize(text.lowercase(), java.text.Normalizer.Form.NFD)
            .replace(Regex("\\p{Mn}+"), "")
            .replace('’', '\'')

    private val JSON_LD = Regex(
        """<script[^>]*type\s*=\s*["']?application/ld\+json["']?[^>]*>(.*?)</script>""",
        setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL)
    )

    private fun extractFromJsonLd(html: String): Recipe? {
        for (match in JSON_LD.findAll(html)) {
            val parsed = try {
                JSONTokener(lenientJson(match.groupValues[1])).nextValue()
            } catch (_: Exception) {
                continue
            }
            findRecipe(parsed)?.let { return it }
        }
        return null
    }

    private val LEADING_WRAPPERS = listOf(
        Regex("^<!--"), Regex("^<!\\[CDATA\\["), Regex("^/\\*.*?\\*/", RegexOption.DOT_MATCHES_ALL), Regex("^//[^\\r\\n]*")
    )
    private val TRAILING_WRAPPERS = listOf(
        Regex("-->$"), Regex("\\]\\]>$"), Regex("/\\*(?:(?!\\*/).)*\\*/$", RegexOption.DOT_MATCHES_ALL),
        Regex("(?:\\r\\n|\\n|\\r)[ \\t]*//[^\\r\\n]*$")
    )

    /**
     * Le JSON-LD tel que les sites l'écrivent n'est pas toujours du JSON strict :
     * enveloppe CDATA ou commentaire en tête et en queue, retours à la ligne ou
     * tabulations bruts dans une chaîne (fréquents dans `recipeInstructions`).
     * Seuls les bords du bloc sont lus comme enveloppe : un commentaire écrit dans une
     * chaîne reste du texte. Même nettoyage que Swift ; org.json de la JVM de
     * test est plus strict que celui de l'appareil, les deux voient donc la même chose.
     */
    fun lenientJson(raw: String): String {
        var text = raw.trim()
        var changed = true
        while (changed) {
            changed = false
            for (pattern in LEADING_WRAPPERS + TRAILING_WRAPPERS) {
                val found = pattern.find(text) ?: continue
                text = text.removeRange(found.range).trim()
                changed = true
            }
        }
        return escapingRawControlCharacters(text)
    }

    /** Dans une chaîne JSON, un caractère de contrôle brut devient son échappement : le texte est gardé, le JSON valide. */
    private fun escapingRawControlCharacters(text: String): String {
        val out = StringBuilder(text.length + 16)
        var inString = false
        var escaped = false
        for (c in text) {
            when {
                !inString -> { if (c == '"') inString = true; out.append(c) }
                escaped -> { escaped = false; out.append(c) }
                c == '\\' -> { escaped = true; out.append(c) }
                c == '"' -> { inString = false; out.append(c) }
                c == '\n' -> out.append("\\n")
                c == '\r' -> out.append("\\r")
                c == '\t' -> out.append("\\t")
                c < ' ' -> out.append("\\u%04x".format(c.code))
                else -> out.append(c)
            }
        }
        return out.toString()
    }

    /** Une liste de textes, ou un seul texte : un ingrédient par ligne (jamais coupé aux virgules). */
    private fun ingredientStrings(value: Any?): List<String> = when (value) {
        is JSONArray -> (0 until value.length()).mapNotNull { value.opt(it) as? String }
        is String -> value.split(Regex("[\\n\\r\\u000B\\u000C\\u0085\\u2028\\u2029]"))
        else -> emptyList()
    }

    /** Parcourt le JSON-LD (objets, tableaux, `@graph`) jusqu'au premier `Recipe` qui porte des ingrédients. */
    private fun findRecipe(value: Any?): Recipe? {
        when (value) {
            is JSONArray -> {
                for (i in 0 until value.length()) findRecipe(value.opt(i))?.let { return it }
                return null
            }
            is JSONObject -> {
                if (isRecipeType(value.opt("@type"))) {
                    val items = clean(ingredientStrings(value.opt("recipeIngredient") ?: value.opt("ingredients")))
                    if (items.isNotEmpty()) {
                        val title = (value.opt("name") as? String)?.let(::cleanText)?.takeIf { it.isNotEmpty() }
                        return Recipe(title, items)
                    }
                }
                for (key in value.keys()) findRecipe(value.opt(key))?.let { return it }
                return null
            }
            else -> return null
        }
    }

    private fun isRecipeType(value: Any?): Boolean = when (value) {
        is String -> value.lowercase().endsWith("recipe")
        is JSONArray -> (0 until value.length()).any { (value.opt(it) as? String)?.lowercase()?.endsWith("recipe") == true }
        else -> false
    }

    // Les attributs d'une balise, lus comme un navigateur : un guillemet n'ouvre une valeur
    // qu'après `=`, une valeur sans guillemets (`alt=Grand'mère`) court jusqu'à l'espace, et
    // une apostrophe égarée ne mange pas la page. Quantificateurs possessifs : une balise très
    // longue ne fait pas déborder la pile de la JVM.
    private const val ATTRIBUTES = """(?:[^>"'=]++|=\s*+(?:"[^"]*+"|'[^']*+'|[^\s>]*+)|["'])*+"""
    private val TAG = Regex("""<([A-Za-z][A-Za-z0-9]*+)(?=[\s/>])($ATTRIBUTES)>""", RegexOption.IGNORE_CASE)

    /**
     * Hors contenu : scripts, styles et commentaires (un `i<n` ou une apostrophe de
     * JavaScript n'y est pas une balise). Le JSON-LD est lu avant, sur la page entière.
     */
    private val NON_CONTENT = Regex("(?is)<!--.*?-->|<script\\b.*?</script\\s*>|<style\\b.*?</style\\s*>")
    private val ITEMPROP = Regex("""\bitemprop\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))""", RegexOption.IGNORE_CASE)
    private val CONTENT_ATTRIBUTE = Regex("""\bcontent\s*=\s*(?:"([^"]*)"|'([^']*)')""", setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL))

    /**
     * Fin d'un ingrédient dont la balise n'est jamais fermée : le prochain
     * ingrédient, ou la fermeture d'un conteneur (pas celle d'une balise en ligne).
     */
    private val UNCLOSED_END = Regex(
        """</(?!(?:a|strong|em|b|i|u|span|small|sup|sub|mark)\b)\w|<[A-Za-z][A-Za-z0-9]*+[^>]*?\bitemprop\s*=\s*["']?(?:recipeIngredient|ingredients)\b""",
        RegexOption.IGNORE_CASE
    )

    private fun isIngredientProperty(attributes: String): Boolean {
        val match = ITEMPROP.find(attributes) ?: return false
        val value = match.groupValues.drop(1).firstOrNull { it.isNotEmpty() } ?: return false
        val tokens = value.lowercase().split(Regex("\\s+"))
        return "recipeingredient" in tokens || "ingredients" in tokens
    }

    private fun attributeContent(attributes: String): String? =
        CONTENT_ATTRIBUTE.find(attributes)?.groupValues?.drop(1)?.firstOrNull { it.isNotEmpty() }

    /**
     * Texte entre la balise ouvrante qui finit avant [start] et sa fermeture, en
     * comptant les balises de même nom imbriquées (`<span><span>200 g</span> de
     * farine</span>`). Balise jamais fermée : jusqu'à [UNCLOSED_END].
     */
    private fun elementText(name: String, html: String, start: Int): String {
        val tags = Regex("</?${Regex.escape(name)}(?=[\\s/>])$ATTRIBUTES>", RegexOption.IGNORE_CASE)
        // Un ingrédient tient en quelques lignes : fenêtre bornée, pour qu'une page de
        // milliers de <li> jamais fermés ne soit pas relue en entier à chaque ingrédient.
        val window = html.substring(start, minOf(html.length, start + 20_000))
        var depth = 1
        for (tag in tags.findAll(window)) {
            if (tag.value.startsWith("</")) {
                depth--
                if (depth == 0) return window.substring(0, tag.range.first)
            } else if (!tag.value.endsWith("/>")) {
                depth++
            }
        }
        val limit = minOf(html.length, start + 600)
        val end = UNCLOSED_END.find(html.substring(start, limit))?.let { start + it.range.first } ?: limit
        return html.substring(start, end)
    }

    private fun extractFromMicrodata(html: String): Recipe? {
        // <meta itemprop="recipeIngredient" content="…"> (dans un sens ou dans l'autre,
        // guillemets doubles ou simples) ou <li itemprop="recipeIngredient">…</li>
        // (balises internes possibles). `itemprop="ingredients"`, l'ancien nom, aussi.
        if (!html.contains("itemprop", ignoreCase = true)) return null
        val page = NON_CONTENT.replace(html, "")
        val items = mutableListOf<String>()
        for (match in TAG.findAll(page)) {
            val attributes = match.groupValues[2]
            if (!isIngredientProperty(attributes)) continue
            val name = match.groupValues[1]
            if (name.equals("meta", ignoreCase = true)) {
                attributeContent(attributes)?.let { items += it }
            } else if (!attributes.endsWith("/")) {
                items += elementText(name, page, match.range.last + 1)
            }
        }
        val cleaned = clean(items)
        return if (cleaned.isEmpty()) null else Recipe(null, cleaned)
    }

    // ---- Nettoyage ----

    private fun clean(items: List<String>): List<String> {
        val seen = HashSet<String>()
        val result = mutableListOf<String>()
        for (item in items) {
            val text = cleanText(item)
            if (text.isEmpty() || !seen.add(text.lowercase())) continue
            result += text
            if (result.size == MAX_INGREDIENTS) break
        }
        return result
    }

    // Balises en ligne retirées sans espace (« d’<a>ail</a> » → « d’ail »),
    // les autres séparent des mots.
    private val INLINE_TAG = Regex("(?i)</?(a|strong|em|b|i|u|span|small|sup|sub|mark)\\b[^>]*>")

    fun cleanText(raw: String): String =
        decodeEntities(raw.replace(INLINE_TAG, "").replace(Regex("<[^>]+>"), " "))
            .replace(Regex("\\s+"), " ")
            .trim()

    private val NAMED_ENTITIES = mapOf(
        "amp" to "&", "lt" to "<", "gt" to ">", "quot" to "\"", "apos" to "'", "nbsp" to " ",
        "eacute" to "é", "egrave" to "è", "ecirc" to "ê", "euml" to "ë", "agrave" to "à",
        "acirc" to "â", "ccedil" to "ç", "icirc" to "î", "iuml" to "ï", "ocirc" to "ô",
        "ucirc" to "û", "ugrave" to "ù", "oelig" to "œ", "deg" to "°", "frac12" to "½",
        "frac14" to "¼", "frac34" to "¾", "rsquo" to "’", "lsquo" to "‘", "hellip" to "…",
        "times" to "×"
    )
    private val ENTITY = Regex("&(#[xX][0-9a-fA-F]+|#[0-9]+|[a-zA-Z0-9]+);")

    fun decodeEntities(text: String): String {
        if (!text.contains('&')) return text
        return ENTITY.replace(text) { match ->
            val entity = match.groupValues[1]
            val code = when {
                entity.startsWith("#x") || entity.startsWith("#X") -> entity.drop(2).toIntOrNull(16)
                entity.startsWith("#") -> entity.drop(1).toIntOrNull()
                else -> null
            }
            when {
                code != null && Character.isValidCodePoint(code) -> String(Character.toChars(code))
                code != null -> match.value
                else -> NAMED_ENTITIES[entity.lowercase()] ?: match.value
            }
        }
    }
}
