package be.cobaltfilms.alphanote.sync

import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import kotlin.concurrent.thread

/**
 * Le transport réel (OkHttp) face à un serveur de test sur 127.0.0.1 : ce que
 * le téléphone accepte de lire d'un appareil qu'il n'a pas encore authentifié.
 */
class OkHttpLanTransportTest {
    private val server = ServerSocket(0, 8, InetAddress.getLoopbackAddress())
    private val peer = LanPeer("Mac de test", "127.0.0.1", server.localPort)
    private val requests = mutableListOf<String>()

    @After fun tearDown() {
        server.close()
    }

    /** Sert une réponse brute à chaque connexion, après avoir lu la requête entière. */
    private fun serve(response: ByteArray, connections: Int = 1) =
        serveWith(connections) { socket -> socket.getOutputStream().apply { write(response); flush() } }

    /** Lit la requête entière, puis laisse [answer] répondre comme il veut. */
    private fun serveWith(connections: Int = 1, answer: (Socket) -> Unit) {
        thread(isDaemon = true) {
            repeat(connections) {
                runCatching {
                    server.accept().use { socket ->
                        val input = socket.getInputStream()
                        val head = StringBuilder()
                        while (!head.endsWith("\r\n\r\n")) {
                            val byte = input.read()
                            if (byte < 0) break
                            head.append(byte.toChar())
                        }
                        val length = Regex("(?i)content-length: (\\d+)").find(head)?.groupValues?.get(1)?.toInt() ?: 0
                        val body = ByteArray(length)
                        var read = 0
                        while (read < length) {
                            val count = input.read(body, read, length - read)
                            if (count < 0) break
                            read += count
                        }
                        synchronized(requests) { requests += head.toString() + String(body) }
                        answer(socket)
                    }
                }
            }
        }
    }

    private fun http(status: String, body: ByteArray, extraHeaders: String = ""): ByteArray =
        "HTTP/1.1 $status\r\nContent-Type: application/json\r\nContent-Length: ${body.size}\r\n${extraHeaders}Connection: close\r\n\r\n".toByteArray() + body

    @Test fun postsTheBodyWithItsLengthAndReadsTheAnswer() = runBlocking {
        serve(http("200 OK", """{"ok":true}""".toByteArray()))
        val response = OkHttpLanTransport().post(peer, "/v2/session", "bonjour".toByteArray(), LanSyncClient.JSON, 1024)
        assertEquals(200, response.status)
        assertEquals("""{"ok":true}""", String(response.body))
        val sent = requests.single()
        assertTrue(sent, sent.startsWith("POST /v2/session HTTP/1.1\r\n"))
        // Le serveur du Mac n'accepte qu'un corps délimité par Content-Length.
        assertTrue(sent, sent.contains("Content-Length: 7\r\n"))
        assertTrue(sent, !sent.lowercase().contains("transfer-encoding"))
        assertTrue(sent, sent.endsWith("bonjour"))
    }

    @Test fun errorStatusAndCodeComeBackAsIs() = runBlocking {
        serve(http("401 Unauthorized", """{"error":"unpaired"}""".toByteArray()))
        val response = OkHttpLanTransport().post(peer, "/v2/session", ByteArray(0), LanSyncClient.JSON, 1024)
        assertEquals(401, response.status)
        assertEquals("unpaired", LanSyncClient.errorCode(response))
    }

    /** Un appareil inconnu ne peut pas faire lire au téléphone une réponse sans fin. */
    @Test fun oversizedAnswerIsRefused() {
        serve(http("200 OK", ByteArray(64 * 1024) { 'a'.code.toByte() }))
        assertThrows(IOException::class.java) {
            runBlocking { OkHttpLanTransport().post(peer, "/v2/pair", ByteArray(0), LanSyncClient.JSON, LanSyncClient.MAX_HANDSHAKE_RESPONSE) }
        }
    }

    /** Même sans longueur annoncée, la lecture s'arrête à la borne. */
    @Test fun oversizedAnswerWithoutLengthIsRefused() {
        serve("HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n".toByteArray() + ByteArray(64 * 1024) { 'a'.code.toByte() })
        assertThrows(LanResponseTooLargeException::class.java) {
            runBlocking { OkHttpLanTransport().post(peer, "/v2/pair", ByteArray(0), LanSyncClient.JSON, LanSyncClient.MAX_HANDSHAKE_RESPONSE) }
        }
    }

    /**
     * Un appareil qui répond octet par octet ne retient pas la synchro : la
     * durée totale de l'échange est bornée (le délai de lecture, lui, repart à
     * chaque octet).
     */
    @Test fun trickledAnswerIsCutOffByTheTotalTimeout() {
        serveWith { socket ->
            val out = socket.getOutputStream()
            out.write("HTTP/1.1 200 OK\r\nContent-Length: 10000\r\n\r\n".toByteArray()); out.flush()
            repeat(200) { out.write('a'.code); out.flush(); Thread.sleep(50) }
        }
        val started = System.nanoTime()
        assertThrows(IOException::class.java) {
            runBlocking { OkHttpLanTransport(handshakeTimeoutMs = 500).post(peer, "/v2/session", ByteArray(0), LanSyncClient.JSON, LanSyncClient.MAX_HANDSHAKE_RESPONSE) }
        }
        val elapsedMs = (System.nanoTime() - started) / 1_000_000
        assertTrue("coupé après $elapsedMs ms", elapsedMs < 4_000)
    }

    /** La passe est annulée (délai de recherche écoulé) : l'échange en cours s'arrête aussitôt. */
    @Test fun cancellingThePassStopsTheExchange() = runBlocking {
        serveWith { Thread.sleep(10_000) } // ne répond jamais à temps
        val started = System.nanoTime()
        val result = withTimeoutOrNull(300) {
            OkHttpLanTransport().post(peer, "/v2/session", ByteArray(0), LanSyncClient.JSON, LanSyncClient.MAX_HANDSHAKE_RESPONSE)
        }
        val elapsedMs = (System.nanoTime() - started) / 1_000_000
        assertEquals(null, result)
        assertTrue("rendu après $elapsedMs ms", elapsedMs < 3_000)
    }

    /** Une redirection n'est pas suivie : la requête ne va que là où le téléphone l'a adressée. */
    @Test fun redirectsAreNotFollowed() = runBlocking {
        serve(http("307 Temporary Redirect", ByteArray(0), "Location: http://192.0.2.1:9/v2/pair\r\n"), connections = 2)
        val response = OkHttpLanTransport().post(peer, "/v2/pair", "secret".toByteArray(), LanSyncClient.JSON, 1024)
        assertEquals(307, response.status)
        assertEquals(1, requests.size)
    }
}
