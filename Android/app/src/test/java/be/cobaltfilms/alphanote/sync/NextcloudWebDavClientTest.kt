package be.cobaltfilms.alphanote.sync

import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetAddress
import java.net.ServerSocket
import kotlin.concurrent.thread

/** Le client WebDAV face à un faux serveur sur 127.0.0.1 (jamais un vrai Nextcloud). */
class NextcloudWebDavClientTest {
    private val server = ServerSocket(0, 8, InetAddress.getLoopbackAddress())
    private val requests = mutableListOf<String>()

    @After fun tearDown() {
        server.close()
    }

    /** Répond à chaque connexion par le statut que [status] choisit selon la ligne de requête. */
    private fun serve(connections: Int, status: (String) -> String) {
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
                        input.readNBytes(length)
                        val line = head.lineSequence().first()
                        synchronized(requests) { requests += line }
                        socket.getOutputStream().apply {
                            write("HTTP/1.1 ${status(line)}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".toByteArray())
                            flush()
                        }
                    }
                }
            }
        }
    }

    /** Finding nextcloud-sync-15 : jusqu'à 60 s de silence, comme macOS, au lieu de 15 s. */
    @Test fun waitsUpToAMinuteForTheServer() {
        val client = NextcloudWebDavClient.httpClient()
        assertEquals(15_000, client.connectTimeoutMillis)
        assertEquals(60_000, client.readTimeoutMillis)
        assertEquals(60_000, client.writeTimeoutMillis)
    }

    /** Finding nextcloud-sync-14 : les dossiers ne sont créés (MKCOL) que si la liste répond 404. */
    @Test fun createsTheFoldersOnlyWhenTheNotesFolderIsMissing() = runBlocking {
        serve(connections = 3) { line -> if (line.startsWith("PROPFIND")) "404 Not Found" else "201 Created" }
        val client = NextcloudWebDavClient("http://127.0.0.1:${server.localPort}", "test", "secret-de-test")
        assertTrue(client.listNotes().isEmpty())
        assertEquals(
            listOf(
                "PROPFIND /remote.php/dav/files/test/AlphaNote/notes HTTP/1.1",
                "MKCOL /remote.php/dav/files/test/AlphaNote HTTP/1.1",
                "MKCOL /remote.php/dav/files/test/AlphaNote/notes HTTP/1.1"
            ),
            synchronized(requests) { requests.toList() }
        )
    }
}
