package be.cobaltfilms.alphanote.sync

import be.cobaltfilms.alphanote.model.Note
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assume.assumeTrue
import org.junit.Test

/**
 * Interopérabilité réelle avec le serveur du Mac (scripts/interop-lan.sh) : le
 * vrai client de l'app (OkHttp, [LanSyncClient], [LanSyncEngine]) contre le
 * vrai `LANSyncServer` Swift, sur 127.0.0.1. Ignoré sans les variables
 * d'environnement posées par le script.
 */
class LanInteropLiveTest {
    @Test fun pairAndSyncWithTheRealMacServer() = runBlocking {
        val port = System.getenv("ALPHANOTE_LAN_INTEROP_PORT")?.toIntOrNull()
        val typedCode = System.getenv("ALPHANOTE_LAN_INTEROP_CODE")
        assumeTrue("pas de serveur Mac de test (voir scripts/interop-lan.sh)", port != null && typedCode != null)

        val peer = LanPeer("Mac de test", "127.0.0.1", port!!)
        val deviceId = "android-interop-0b6e1d3c"
        val client = LanSyncClient() // transport OkHttp réel

        // Un mauvais code est refusé par le Mac (et lui coûte un essai).
        val wrong = assertThrows(LanSyncException::class.java) { runBlocking { client.pair(peer, "0000000000000000", deviceId, "Client JVM") } }
        assertEquals(403, wrong.status)

        // Saisi comme un humain : minuscules et tirets.
        val code = LanPairingCode.normalize(LanPairingCode.display(typedCode!!).lowercase())!!
        val mac = client.pair(peer, code, deviceId, "Client JVM")
        assertEquals("Mac de test", mac.serverName)

        val local = FakeNotes(listOf(Note(
            id = 1, uuid = "phone-1", content = "note du téléphone ✓", lastModifiedByDeviceId = deviceId,
            createdAt = 1_800_000_000_000, updatedAt = 1_800_000_000_123
        )))
        val report = LanSyncEngine(local).sync(client.channel(peer, deviceId, mac.pairKey))
        assertEquals(LanSyncEngine.Report(applied = 1, pushed = 1, refused = 0), report)
        assertEquals("note du Mac ☕", local.notes.single { it.uuid == "mac-1" }.content)

        // Seconde passe, nouvelle session : plus rien à échanger (dates à la milliseconde conservées).
        val again = LanSyncEngine(local).sync(client.channel(peer, deviceId, mac.pairKey))
        assertEquals(LanSyncEngine.Report(applied = 0, pushed = 0, refused = 0), again)

        // Sans la clé d'appairage : refusé.
        val stranger = assertThrows(LanSyncException::class.java) {
            runBlocking { client.channel(peer, deviceId, ByteArray(32) { 1 }).fetchNotes() }
        }
        assertEquals(401, stranger.status)
    }
}
