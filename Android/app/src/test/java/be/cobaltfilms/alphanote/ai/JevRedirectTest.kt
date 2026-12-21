package be.cobaltfilms.alphanote.ai

import kotlinx.coroutines.runBlocking
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import java.net.InetAddress
import java.net.ServerSocket
import java.util.Collections
import kotlin.concurrent.thread

/**
 * Une redirection ne remet jamais le jeton Cloudflare Access ni la demande
 * (extraits de notes compris) à un autre hôte ou en clair hors du réseau
 * local (w5-s1). Mêmes cas que JEVRedirectTests (CleartextPolicyTests.swift).
 * Faux serveur sur la boucle locale (127.0.0.1) ; « localhost » y joue
 * l'autre hôte. Aucune autre adresse n'est contactée : un refus a lieu avant
 * toute connexion.
 */
class JevRedirectTest {
    private lateinit var server: ServerSocket
    private val log: MutableList<String> = Collections.synchronizedList(mutableListOf())
    @Volatile private var redirects: Map<String, String> = emptyMap()
    private val token = mapOf("CF-Access-Client-Id" to "id-de-test", "CF-Access-Client-Secret" to "secret-de-test")
    private val port get() = server.localPort
    private val origin get() = "http://127.0.0.1:$port"

    /** Serveur HTTP minimal : une requête par connexion, notée « MÉTHODE hôte+chemin [jeton] corps ». */
    @Before fun start() {
        server = ServerSocket(0, 8, InetAddress.getByName("127.0.0.1"))
        thread(isDaemon = true) {
            while (!server.isClosed) {
                val socket = runCatching { server.accept() }.getOrNull() ?: break
                socket.use { connection ->
                    val input = connection.getInputStream()
                    fun line(): String = buildString {
                        while (true) {
                            val byte = input.read()
                            if (byte < 0 || byte == '\n'.code) break
                            if (byte != '\r'.code) append(byte.toChar())
                        }
                    }
                    val (method, path) = line().split(" ").let { it[0] to it[1] }
                    val headers = generateSequence { line().takeIf { it.isNotEmpty() } }
                        .associate { it.substringBefore(":").trim().lowercase() to it.substringAfter(":").trim() }
                    val length = headers["content-length"]?.toInt() ?: 0
                    val raw = ByteArray(length).also { var read = 0; while (read < length) read += input.read(it, read, length - read) }
                    val body = if (length > 40) "(${length} octets)" else raw.toString(Charsets.UTF_8)
                    log += "$method ${headers["host"]}$path" + (if (headers.containsKey("cf-access-client-secret")) " [jeton]" else "") + " $body"
                    val target = redirects[path]
                    val answer = if (target != null) {
                        "HTTP/1.1 307 Temporary Redirect\r\nLocation: ${target.replace("PORT", "$port")}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    } else {
                        val text = """{"results":[{"decision":{"mode":"timer"}}]}"""
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: ${text.toByteArray().size}\r\nConnection: close\r\n\r\n$text"
                    }
                    connection.getOutputStream().apply { write(answer.toByteArray(Charsets.UTF_8)); flush() }
                }
            }
        }
    }

    @After fun stop() {
        server.close()
        JevReachability.forget()
    }

    private fun post(path: String): Throwable? = try {
        runBlocking { OkHttpJEVTransport.post("$origin$path", "{}", 5_000, token) }
        null
    } catch (error: Throwable) {
        error
    }

    @Test
    fun redirectToCleartextIsRefusedBeforeSending() {
        redirects = mapOf("/v1/decision" to "http://jev.example.org/v1/decision")
        // Depuis https:// en réalité ; ici depuis la boucle locale, la cible publique en http:// suffit.
        val error = post("/v1/decision")
        assertTrue("$error", error is JEVRequestRefused)
        assertEquals(JevRedirectPolicy.CLEARTEXT_REFUSED, error?.message)
        assertEquals(listOf("POST 127.0.0.1:$port/v1/decision [jeton] {}"), log.toList())
    }

    @Test
    fun redirectToAnotherHostIsRefusedBeforeSending() {
        redirects = mapOf("/v1/decision" to "http://localhost:PORT/v1/decision")
        val error = post("/v1/decision")
        assertTrue("$error", error is JEVRequestRefused)
        assertEquals(JevRedirectPolicy.otherHostRefused("localhost"), error?.message)
        assertEquals("rien ne part vers l'autre hôte", listOf("POST 127.0.0.1:$port/v1/decision [jeton] {}"), log.toList())
    }

    /** La page de connexion de Cloudflare Access reste « accès refusé », sans lui envoyer le jeton. */
    @Test
    fun cloudflareAccessLoginIsAnAccessRefusal() {
        redirects = mapOf("/v1/decision" to "https://equipe.cloudflareaccess.com/cdn-cgi/access/login")
        val error = post("/v1/decision")
        assertTrue("$error", error is JEVHttpError && error.status == 403)
        assertEquals(1, log.size)
    }

    /** Même hôte : suivi, comme avant (307 garde la méthode et le corps). */
    @Test
    fun redirectOnTheSameHostIsFollowed() {
        redirects = mapOf("/v1/decision" to "/v2/decision")
        val raw = runBlocking { OkHttpJEVTransport.post("$origin/v1/decision", "{}", 5_000, token) }
        assertTrue(raw, raw.contains("timer"))
        assertEquals(listOf("POST 127.0.0.1:$port/v1/decision [jeton] {}", "POST 127.0.0.1:$port/v2/decision [jeton] {}"), log.toList())
    }

    @Test
    fun policyCases() {
        fun refusal(from: String, to: String) = JevRedirectPolicy.refusal(from.toUrl(), to.toUrl())
        assertEquals(JevRedirectPolicy.CLEARTEXT_REFUSED, refusal("https://jev.example.org/v1/decision", "http://jev.example.org/v1/decision")?.message)
        assertEquals(JevRedirectPolicy.otherHostRefused("autre.example.net"), refusal("https://jev.example.org/v1/decision", "https://autre.example.net/v1/decision")?.message)
        assertEquals(403, (refusal("https://jev.example.org/v1/decision", "https://equipe.cloudflareaccess.com/login") as? JEVHttpError)?.status)
        assertEquals(null, refusal("http://192.168.1.20:8096/v1/decision", "https://192.168.1.20:8443/v1/decision"))
        assertEquals(null, refusal("https://JEV.example.org/v1/decision", "https://jev.example.org./v2/decision"))
    }

    /** Le refus est dit par la même voie que les autres échecs de JEV, et n'est pas une panne. */
    @Test
    fun theRefusalIsShownToTheUser() = runBlocking {
        redirects = mapOf("/v1/decision" to "http://localhost:PORT/v1/decision", "/v1/chat/completions" to "http://jev.example.org/v1/chat/completions")
        val config = JEVConfig(origin, 5_000, token)
        when (val outcome = JEVClient.decider(config, ModeRoutingFeature.instructions, ModeRoutingFeature.schema, listOf("minuteur 5 minutes"))) {
            is JEVOutcome.Erreur -> assertEquals(JevRedirectPolicy.otherHostRefused("localhost"), outcome.message)
            is JEVOutcome.Ok -> fail("attendu : refus")
        }
        when (val formula = FormulaDraftFeature.draft("aire d'un carré de côté 2", config, OkHttpJEVTransport)) {
            is JEVOutcome.Erreur -> assertEquals(JevRedirectPolicy.CLEARTEXT_REFUSED, formula.message)
            is JEVOutcome.Ok -> fail("attendu : refus")
        }
        assertEquals(null, JevReachability.recentFailure(config.url, "le serveur"))
    }

    private fun String.toUrl() = toHttpUrl()
}
