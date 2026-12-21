package be.cobaltfilms.alphanote.update

import java.io.File
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

/**
 * Faux canal de mises à jour sur 127.0.0.1 (jamais GitHub) : `/appcast.json`,
 * `/app.apk` (la seconde moitié attend [release]) et `/cut.apk` (coupé net).
 */
class FakeUpdateChannel : AutoCloseable {
    val apk = ByteArray(200_000) { (it % 251).toByte() }
    var appcast = ""
    val appcastHits = AtomicInteger()
    val apkHits = AtomicInteger()
    /** Retient la seconde moitié de l'APK tant qu'un test ne la libère pas. */
    val release = CountDownLatch(1)

    private val server = ServerSocket(0, 50, InetAddress.getLoopbackAddress())
    val base get() = "http://127.0.0.1:${server.localPort}"
    val appcastUrl get() = "$base/appcast.json"
    val cache: File = Files.createTempDirectory("alphanote-update-test").toFile()

    init {
        thread(isDaemon = true) {
            while (!server.isClosed) {
                val connection = try { server.accept() } catch (e: Exception) { break }
                thread(isDaemon = true) { runCatching { connection.use { serve(it) } } }
            }
        }
    }

    private fun serve(socket: Socket) {
        val input = socket.getInputStream().bufferedReader()
        val path = input.readLine()?.split(" ")?.getOrNull(1) ?: return
        while (input.readLine().let { it != null && it.isNotEmpty() }) { /* en-têtes ignorés */ }
        val out = socket.getOutputStream()
        when (path) {
            "/appcast.json" -> {
                appcastHits.incrementAndGet()
                respond(out, appcast.toByteArray(), appcast.toByteArray().size)
            }
            "/app.apk" -> {
                apkHits.incrementAndGet()
                head(out, apk.size)
                out.write(apk, 0, apk.size / 2)
                out.flush()
                release.await(10, TimeUnit.SECONDS)
                out.write(apk, apk.size / 2, apk.size - apk.size / 2)
                out.flush()
            }
            "/cut.apk" -> {
                head(out, apk.size)
                out.write(apk, 0, 1_000)
                out.flush()
            }
            else -> out.write("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".toByteArray())
        }
    }

    private fun head(out: OutputStream, length: Int) {
        out.write("HTTP/1.1 200 OK\r\nContent-Length: $length\r\nConnection: close\r\n\r\n".toByteArray())
    }

    private fun respond(out: OutputStream, body: ByteArray, length: Int) {
        head(out, length)
        out.write(body)
        out.flush()
    }

    fun appcastFor(code: Int = 700) = """{"version":"0.7.0","versionCode":$code,"notes":"n","url":"$base/app.apk"}"""
    val info get() = AppUpdateInfo("0.7.0", 700, "n", "$base/app.apk")

    fun manager(currentCode: Int = 600) =
        UpdateManager(appContext = null, cacheDir = cache, client = UpdateManager.defaultClient(), currentVersionCode = currentCode)

    /** Une adresse locale où personne n'écoute : la connexion est refusée tout de suite. */
    fun closedPortUrl(): String {
        val port = ServerSocket(0, 1, InetAddress.getLoopbackAddress()).use { it.localPort }
        return "http://127.0.0.1:$port/appcast.json"
    }

    override fun close() {
        release.countDown()
        server.close()
        cache.deleteRecursively()
    }
}
