package be.cobaltfilms.alphanote.domain

import be.cobaltfilms.alphanote.ai.KeywordIntentRouter
import be.cobaltfilms.alphanote.ai.LocalModeClassifier
import be.cobaltfilms.alphanote.ai.ModeRoutingFeature
import be.cobaltfilms.alphanote.ai.NoteMode
import be.cobaltfilms.alphanote.ai.RouteSource
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class RecipeIngredientExtractorTest {

    @Test
    fun jsonLdRecipeIsRead() {
        val html = """
            <html><head><script type="application/ld+json">
            {"@context":"https://schema.org","@type":"Recipe","name":"Crêpes",
             "recipeIngredient":["250 g de farine","4 œufs","50 cl de lait"]}
            </script></head></html>
        """
        val recipe = RecipeIngredientExtractor.extract(html)
        assertEquals("Crêpes", recipe?.title)
        assertEquals(listOf("250 g de farine", "4 œufs", "50 cl de lait"), recipe?.ingredients)
    }

    @Test
    fun recipeInsideGraphWithTypeArrayAndEntities() {
        val html = """
            <script type='application/ld+json'>
            {"@graph":[{"@type":"WebPage","name":"Site"},
                       {"@type":["Recipe","NewsArticle"],"name":"Tarte &amp; pommes",
                        "recipeIngredient":["1 p&acirc;te bris&eacute;e","4 pommes","4 pommes"," "]}]}
            </script>
        """
        val recipe = RecipeIngredientExtractor.extract(html)
        assertEquals("Tarte & pommes", recipe?.title)
        assertEquals(listOf("1 pâte brisée", "4 pommes"), recipe?.ingredients)
    }

    @Test
    fun invalidJsonLdFallsBackToMicrodata() {
        val html = """
            <script type="application/ld+json">{ cassé </script>
            <ul><li itemprop="recipeIngredient"><span>200 g</span> de sucre</li>
            <li itemprop="recipeIngredient">1 pincée de sel</li></ul>
        """
        assertEquals(listOf("200 g de sucre", "1 pincée de sel"), RecipeIngredientExtractor.extract(html)?.ingredients)
    }

    @Test
    fun namesOnlyRecipeTakesQuantitiesFromVisibleList() {
        // Cas papillesetpupilles.fr : JSON-LD sans quantités, liste visible complète.
        val html = """
            <script type="application/ld+json">{"@type":"Recipe","name":"Poulet mafé",
             "recipeIngredient":["Ail","Carottes","Huile d'olive","Oignons","Patates douces","Poulet entier"]}</script>
            <nav><ul><li>Accueil</li><li>Recettes</li></ul></nav>
            <h2>Ingrédients</h2>
            <p>Il vous faut pour 8/10 personnes :</p>
            <ul><li>1 <a href="#"><strong>poulet</strong></a> fermier</li>
            <li>12 gousses d&rsquo;<a href="#">ail</a></li>
            <li>3 cuillères à soupe d&rsquo;huile d&rsquo;olive</li>
            <li>1 oignon</li><li>4 carottes (225 g)</li><li>1 patate douce</li>
            <li>Pour terminer :</li><li>1 pincée de sel</li></ul>
            <h2>Préparation</h2><ul><li>Coupez le poulet en morceaux.</li></ul>
        """
        val recipe = RecipeIngredientExtractor.extract(html)
        assertEquals("Poulet mafé", recipe?.title)
        assertEquals(listOf(
            "1 poulet fermier", "12 gousses d’ail", "3 cuillères à soupe d’huile d’olive",
            "1 oignon", "4 carottes (225 g)", "1 patate douce", "1 pincée de sel"
        ), recipe?.ingredients)
    }

    @Test
    fun namesOnlyRecipeWithoutMatchingListKeepsNames() {
        val html = """
            <script type="application/ld+json">{"@type":"Recipe","recipeIngredient":["Ail","Carottes","Poulet"]}</script>
            <h2>Ingrédients</h2><ul><li>Accueil</li><li>Contact</li></ul>
        """
        assertEquals(listOf("Ail", "Carottes", "Poulet"), RecipeIngredientExtractor.extract(html)?.ingredients)
    }

    @Test
    fun pageWithoutRecipeIsNull() {
        assertNull(RecipeIngredientExtractor.extract("""<script type="application/ld+json">{"@type":"Article","name":"x"}</script>"""))
    }

    private fun sharedVectors(): JSONObject {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        var file: File? = null
        while (folder != null && file == null) {
            file = File(folder, "docs/vectors/recipe-pages.json").takeIf { it.isFile }
            folder = folder.parentFile
        }
        return JSONObject((file ?: throw AssertionError("docs/vectors/recipe-pages.json introuvable")).readText())
    }

    /**
     * Pages inventées partagées avec Swift (docs/vectors/recipe-pages.json, lues
     * aussi par RecipeAndFormulaTests.swift) : JSON-LD à retours à la ligne bruts
     * ou sous enveloppe CDATA, ingrédients en une chaîne, microdonnées imbriquées,
     * apostrophes, `itemprop="ingredients"`, scripts et commentaires en ligne
     * avant la liste.
     */
    @Test
    fun sharedRecipePages() {
        val cases = sharedVectors().getJSONArray("cases")
        assertTrue(cases.length() > 10)
        for (i in 0 until cases.length()) {
            val page = cases.getJSONObject(i)
            val name = page.getString("name")
            val recipe = RecipeIngredientExtractor.extract(page.getString("html"))
            val expected = page.optJSONArray("ingredients")
            if (expected == null) {
                assertNull(name, recipe)
                continue
            }
            assertEquals(name, (0 until expected.length()).map { expected.getString(it) }, recipe?.ingredients)
            assertEquals(name, if (page.isNull("title")) null else page.getString("title"), recipe?.title)
        }
    }

    /**
     * Octets de pages partagés avec Swift (même fichier, section `decoding`) :
     * charset de l'en-tête, balise meta, UTF-8 sans déclaration, Latin-1 et
     * windows-1252 anciens, octet isolé, BOM. Les deux plateformes rendent le même texte.
     */
    @Test
    fun sharedPageDecoding() {
        val samples = sharedVectors().getJSONArray("decoding")
        assertTrue(samples.length() > 10)
        for (i in 0 until samples.length()) {
            val sample = samples.getJSONObject(i)
            val bytes = sample.getString("hex").split(" ").map { it.toInt(16).toByte() }.toByteArray()
            val declared = if (sample.isNull("declared")) null else sample.getString("declared")
            assertEquals(sample.getString("name"), sample.getString("text"), RecipeIngredientExtractor.decodeHtml(bytes, declared))
        }
    }

    /** Le charset de l'en-tête Content-Type, guillemets et paramètres compris. */
    @Test
    fun charsetOfAContentTypeHeader() {
        assertEquals("ISO-8859-15", RecipeIngredientExtractor.charsetOf("text/html; charset=ISO-8859-15"))
        assertEquals("windows-1252", RecipeIngredientExtractor.charsetOf("text/html;charset=\"windows-1252\"; q=1"))
        assertNull(RecipeIngredientExtractor.charsetOf("text/html"))
        assertNull(RecipeIngredientExtractor.charsetOf(null))
    }

    /**
     * Un lien de recette qui ne se lit pas dit pourquoi, en français (mêmes
     * messages que RecipeAndFormulaTests.testRecipeFetchFailuresSayWhy) ;
     * avant : « page illisible » pour tout.
     */
    @Test
    fun recipeFetchFailuresSayWhy() {
        val f = RecipeIngredientExtractor
        assertEquals(RecipeIngredientExtractor.Failure.TimedOut, f.failureOf(java.net.SocketTimeoutException("read timed out")))
        assertEquals(RecipeIngredientExtractor.Failure.TimedOut, f.failureOf(java.io.InterruptedIOException("timeout")))
        assertEquals(RecipeIngredientExtractor.Failure.Offline, f.failureOf(java.net.NoRouteToHostException()))
        assertEquals(RecipeIngredientExtractor.Failure.Unreachable, f.failureOf(java.net.UnknownHostException("exemple.invalid")))
        assertEquals(RecipeIngredientExtractor.Failure.Unreachable, f.failureOf(java.net.ConnectException("refused")))
        assertEquals(RecipeIngredientExtractor.Failure.Unreadable, f.failureOf(java.io.IOException("boom")))

        assertEquals("pas de connexion à Internet", RecipeIngredientExtractor.Failure.Offline.message)
        assertEquals("le site n'a pas répondu à temps, réessaie plus tard", RecipeIngredientExtractor.Failure.TimedOut.message)
        assertEquals("site injoignable, vérifie le lien et la connexion", RecipeIngredientExtractor.Failure.Unreachable.message)
        assertEquals("le site refuse de donner la page à l'app (HTTP 403)", RecipeIngredientExtractor.Failure.Http(403).message)
        assertEquals("le site refuse de donner la page à l'app (HTTP 401)", RecipeIngredientExtractor.Failure.Http(401).message)
        assertEquals("page introuvable, vérifie le lien (HTTP 404)", RecipeIngredientExtractor.Failure.Http(404).message)
        assertEquals("page introuvable, vérifie le lien (HTTP 410)", RecipeIngredientExtractor.Failure.Http(410).message)
        assertEquals("le site est en panne, réessaie plus tard (HTTP 503)", RecipeIngredientExtractor.Failure.Http(503).message)
        assertEquals("la page répond HTTP 418", RecipeIngredientExtractor.Failure.Http(418).message)
    }

    /** Une page sans charset lue en Latin-1 garde ses accents ; une page UTF-8 reste lue en UTF-8. */
    @Test
    fun htmlDecodingFallsBackToLatin1() {
        val text = "<p>pâte brisée</p>"
        assertEquals(text, RecipeIngredientExtractor.decodeHtml(text.toByteArray(Charsets.ISO_8859_1)))
        assertEquals(text, RecipeIngredientExtractor.decodeHtml(text.toByteArray(Charsets.UTF_8)))
    }

    @Test
    fun firstUrlIsFoundAndCompleted() {
        assertEquals("https://www.marmiton.org/r.aspx", RecipeIngredientExtractor.firstUrl("liste depuis www.marmiton.org/r.aspx."))
        assertNull(RecipeIngredientExtractor.firstUrl("courses : tomates, pâtes"))
    }

    /**
     * Le modèle local envoie un lien aux chemins pleins de chiffres vers « math » :
     * un simple lien reste une recette, une phrase qui contient un lien est
     * toujours classée par le modèle (même cas que RecipeAndFormulaTests.swift).
     */
    @Test
    fun bareLinkSkipsTheLocalModel() = runBlocking {
        val model: (String) -> LocalModeClassifier.Decision? = { LocalModeClassifier.Decision(NoteMode.MATH, 0.9f) }
        val link = "https://exemple.test/2026/12/01/tarte-aux-pommes-12345"
        val bare = ModeRoutingFeature.route(" $link ", null, null, local = model)
        assertEquals(NoteMode.LIST, bare.mode)
        assertEquals(RouteSource.MOTS_CLES, bare.source)
        val sentence = ModeRoutingFeature.route("calcule 12 * 8 sur $link", null, null, local = model)
        assertEquals(NoteMode.MATH, sentence.mode)
        assertEquals(RouteSource.LOCAL, sentence.source)
        assertTrue(KeywordIntentRouter.isBareLink("www.exemple.test/recette"))
        assertFalse(KeywordIntentRouter.isBareLink("ingrédients $link"))
        assertFalse(KeywordIntentRouter.isBareLink("courses : pain, lait"))
    }

    @Test
    fun urlRoutesToListBeforeMath() {
        assertEquals(NoteMode.LIST, KeywordIntentRouter.classify("https://www.marmiton.org/recettes/recette_crepes-1234.aspx", null))
    }
}
