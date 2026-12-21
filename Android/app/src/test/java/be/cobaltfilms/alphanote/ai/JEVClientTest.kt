package be.cobaltfilms.alphanote.ai

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.ConnectException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import kotlin.concurrent.thread

class JEVClientTest {
    private val config = JEVConfig("http://jev.local", 5000)

    @After fun tearDown() {
        JevReachability.forget()
        JevReachability.now = { System.currentTimeMillis() }
    }

    private fun chat(content: String) = JSONObject()
        .put("model", "/models/test-model.gguf")
        .put("choices", JSONArray().put(JSONObject().put("message", JSONObject().put("role", "assistant").put("content", content))))
        .toString()

    /** Annuler une demande (✕) n'est pas une panne du serveur : l'annulation remonte, aucun message trompeur (ai-10). */
    @Test
    fun cancellationIsNotAServerFailure() {
        val transport = JEVTransport { _, _, _, _ -> throw CancellationException("annulée") }
        assertThrows(CancellationException::class.java) {
            runBlocking { JEVClient.decider(JEVConfig("http://jev-annule.local", 5000), "x", ModeRoutingFeature.schema, listOf("minuteur"), transport) }
        }
    }

    /** ✕ pendant l'attente coupe l'appel réseau tout de suite, sans attendre le délai (ai-10). */
    @Test
    fun cancellingStopsTheCallAtOnce() = runBlocking {
        val server = ServerSocket(0, 4, InetAddress.getLoopbackAddress())
        val held = java.util.Collections.synchronizedList(mutableListOf<Socket>())
        // Accepte la connexion et ne répond jamais.
        thread(isDaemon = true) { runCatching { while (true) held += server.accept() } }
        try {
            val call = launch(Dispatchers.IO) {
                runCatching { OkHttpJEVTransport.post("http://127.0.0.1:${server.localPort}/v1/decision", "{}", 20_000, emptyMap()) }
            }
            delay(300)
            val started = System.nanoTime()
            withTimeout(5_000) { call.cancelAndJoin() }
            val elapsedMs = (System.nanoTime() - started) / 1_000_000
            assertTrue("annulation en $elapsedMs ms", elapsedMs < 2_000)
        } finally {
            server.close()
            held.forEach { runCatching { it.close() } }
        }
    }

    /** Serveur injoignable : la demande suivante ne l'attend pas à nouveau tout le délai (ai-10). */
    @Test
    fun unreachableServerIsNotWaitedForAgain() = runBlocking {
        var clock = 1_000_000L
        JevReachability.now = { clock }
        var calls = 0
        val transport = JEVTransport { _, _, _, _ -> calls++; throw ConnectException("refusée") }
        val unreachable = JEVConfig("http://jev-injoignable.local", 5000)
        val first = ModeRoutingFeature.route("minuteur 10 min", null, unreachable, transport)
        assertEquals("Le serveur de décision n'a pas répondu.", first.echec)
        val second = ModeRoutingFeature.route("minuteur 10 min", null, unreachable, transport)
        assertEquals(1, calls)
        assertEquals(NoteMode.TIMER, second.mode)
        assertTrue(second.echec.orEmpty(), second.echec.orEmpty().contains("injoignable"))
        clock += JevReachability.MEMORY_MS + 1_000
        ModeRoutingFeature.route("minuteur 10 min", null, unreachable, transport)
        assertEquals(2, calls)
    }

    /** Un refus HTTP répond vite : rien à épargner, la demande suivante réessaie. */
    @Test
    fun httpRefusalIsNotRemembered() = runBlocking {
        var calls = 0
        val transport = JEVTransport { _, _, _, _ -> calls++; throw JEVHttpError(503) }
        val refusing = JEVConfig("http://jev-refus.local", 5000)
        ModeRoutingFeature.route("minuteur", null, refusing, transport)
        ModeRoutingFeature.route("minuteur", null, refusing, transport)
        assertEquals(2, calls)
    }

    /** « Tester » vérifie la décision rendue, pas seulement que le serveur répond (ai-18). */
    @Test
    fun serverProbeChecksTheMode() = runBlocking {
        val probe = JEVConfig("http://jev-test.local", 5000)
        val plain = JevServerProbe.decision(probe) { _, _, _, _ -> """{"results":[{"decision":{"mode":"plain"}}]}""" }
        assertFalse(plain.ok)
        assertTrue(plain.message, plain.message.contains("classe mal"))
        val timer = JevServerProbe.decision(probe) { _, _, _, _ -> """{"results":[{"decision":{"mode":"timer"}}]}""" }
        assertTrue(timer.message, timer.ok)
    }

    /** « Tester une formule » passe par la route des formules (chat/completions), à part (ai-18). */
    @Test
    fun formulaProbeUsesTheChatRoute() = runBlocking {
        val probe = JEVConfig("http://jev-test.local", 5000)
        val missing = JevServerProbe.formula(probe, JEVTransport { url, _, _, _ ->
            assertTrue(url, url.endsWith("/v1/chat/completions"))
            throw JEVHttpError(404)
        })
        assertFalse(missing.ok)
        assertEquals("Le serveur IA a répondu 404.", missing.message)
        var now = 0L
        val drafted = JevServerProbe.formula(probe, JEVTransport { _, _, _, _ ->
            now += 8_000
            chat("""{"lignes": ["cote: 2", "aire: cote^2 ="]}""")
        }, clock = { now })
        assertTrue(drafted.message, drafted.ok)
        assertTrue(drafted.message, drafted.message.contains("(8 s, test-model.gguf)"))
    }

    @Test
    fun readsValidDecisionsAndIgnoresInvalidValues() {
        val brut = JSONObject("""{"results":[{"decision":{"mode":"math"}},{"decision":{"mode":"chanson"}}]}""")
        val decisions = JEVClient.lireReponse(brut, ModeRoutingFeature.schema, attendus = 2)
        assertEquals(JEVValue.Str("math"), decisions[0]["mode"])
        assertNull(decisions[1]["mode"])
    }

    @Test
    fun incompleteAnswerIsAnError() = runBlocking {
        val transport = JEVTransport { _, _, _, _ -> """{"results":[]}""" }
        val outcome = JEVClient.decider(config, "x", ModeRoutingFeature.schema, listOf("minuteur"), transport)
        assertTrue(outcome is JEVOutcome.Erreur)
    }

    @Test
    fun routingFallsBackToKeywordsWithReason() = runBlocking {
        val transport = JEVTransport { _, _, _, _ -> throw JEVHttpError(503) }
        val decision = ModeRoutingFeature.route("minuteur 10 min", null, config, transport)
        assertEquals(NoteMode.TIMER, decision.mode)
        assertEquals(RouteSource.MOTS_CLES, decision.source)
        assertEquals("Le serveur de décision a répondu 503.", decision.echec)
    }

    @Test
    fun routingUsesServerDecision() = runBlocking {
        val transport = JEVTransport { _, body, _, _ ->
            assertTrue(body.contains("\"contexts\":[\"courses : pain\"]"))
            """{"results":[{"decision":{"mode":"list"}}]}"""
        }
        val decision = ModeRoutingFeature.route("courses : pain", null, config, transport)
        assertEquals(ModeDecision(NoteMode.LIST, RouteSource.JEV), decision)
    }

    @Test
    fun schemaWithoutDescriptionIsRefused() {
        assertEquals("Le champ « x » n'a pas de description.", JEVClient.verifierSchema(mapOf("x" to JEVField.Bool(""))))
        assertNull(JEVClient.verifierSchema(ModeRoutingFeature.schema))
    }

    @Test
    fun accessTokenIsSentAsCloudflareHeaders() = runBlocking {
        var sent: Map<String, String> = emptyMap()
        val transport = JEVTransport { _, _, _, headers -> sent = headers; """{"results":[{"decision":{"mode":"math"}}]}""" }
        val settings = AISettings(enabled = true, jevUrl = "https://jev.test", accessClientId = "abc.access", accessClientSecret = "s3cret")
        ModeRoutingFeature.route("12 * 8", null, settings.config, transport)
        assertEquals(mapOf("CF-Access-Client-Id" to "abc.access", "CF-Access-Client-Secret" to "s3cret"), sent)
    }

    @Test
    fun forbiddenPointsToAccessToken() = runBlocking {
        val transport = JEVTransport { _, _, _, _ -> throw JEVHttpError(403) }
        val decision = ModeRoutingFeature.route("12 * 8", null, config, transport)
        assertTrue(decision.echec.orEmpty().contains("jeton d'accès"))
    }
}
