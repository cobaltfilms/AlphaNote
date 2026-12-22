package be.cobaltfilms.alphanote.sync

import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.security.KeyPair

/**
 * Vecteurs d'interopérabilité du protocole Wi-Fi v2, partagés avec le Mac :
 * `docs/vectors/lan-sync-v2.json` est lu ici et par `LANSyncVectorTests.swift`.
 * Chaque plateforme recalcule tout à partir des entrées du fichier (code, clés
 * privées, nonces) et doit retomber, à l'octet près, sur les mêmes étiquettes,
 * les mêmes clés et les mêmes messages chiffrés. Le fichier est produit par le
 * vrai serveur du Mac : passer ce test, c'est parler le même protocole que lui.
 *
 * Les clés du fichier sont des valeurs de test publiques : elles ne protègent rien.
 */
class LanSyncVectorTest {

    private val vectors: JSONObject by lazy {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/lan-sync-v2.json")
            if (file.isFile) return@lazy JSONObject(file.readText(Charsets.UTF_8))
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/lan-sync-v2.json introuvable depuis ${System.getProperty("user.dir")}")
    }

    private fun hex(obj: JSONObject, key: String): ByteArray = LanCrypto.fromHex(obj.getString(key))!!
    private fun b64(obj: JSONObject, key: String): ByteArray = java.util.Base64.getDecoder().decode(obj.getString(key))

    private fun keyPair(obj: JSONObject, privateField: String, publicField: String): KeyPair =
        KeyPair(LanCrypto.decodePublicKey(b64(obj, publicField)), LanCrypto.privateKey(hex(obj, privateField)))

    @Test fun protocolName() {
        assertEquals(LanProtocol.NAME, vectors.getString("protocol"))
    }

    @Test fun pairing() {
        val pairing = vectors.getJSONObject("pairing")
        val expected = pairing.getJSONObject("expected")

        val code = LanPairingCode.normalize(pairing.getString("codeAsTyped"))
        assertEquals(pairing.getString("code"), code)
        assertArrayEquals(hex(expected, "codeKey"), LanCrypto.codeKey(code!!))

        // La clé publique relue puis réécrite est identique : même format X9.63 que CryptoKit.
        val client = keyPair(pairing, "clientPrivateKey", "clientKey")
        assertArrayEquals(b64(pairing, "clientKey"), LanCrypto.encodePublicKey(client.public))

        // Les deux côtés de l'échange ECDH donnent le secret du fichier.
        val secret = LanCrypto.sharedSecret(client.private, b64(pairing, "serverKey"))
        assertArrayEquals(hex(expected, "sharedSecret"), secret)
        assertArrayEquals(secret, LanCrypto.sharedSecret(LanCrypto.privateKey(hex(pairing, "serverPrivateKey")), b64(pairing, "clientKey")))

        // La demande que ce téléphone enverrait porte l'étiquette attendue…
        val request = LanHandshake.pairRequest(code, pairing.getString("deviceId"), pairing.getString("deviceName"), client, b64(pairing, "clientNonce"))
        val sent = JSONObject(request.body)
        assertEquals(2, sent.getInt("v"))
        assertEquals(pairing.getString("clientKey"), sent.getString("clientKey"))
        assertEquals(expected.getString("requestTag"), sent.getString("tag"))

        // … et la réponse du Mac est acceptée, avec la même clé d'appairage que lui.
        val response = JSONObject()
            .put("serverKey", pairing.getString("serverKey"))
            .put("serverNonce", pairing.getString("serverNonce"))
            .put("serverId", pairing.getString("serverId"))
            .put("serverName", pairing.getString("serverName"))
            .put("tag", expected.getString("responseTag"))
        val mac = LanHandshake.completePairing(request, response.toString())
        assertArrayEquals(hex(expected, "pairKey"), mac.pairKey)
        assertEquals(pairing.getString("serverId"), mac.serverId)
        assertEquals(pairing.getString("serverName"), mac.serverName)
    }

    @Test fun sessionAndCalls() {
        val pairing = vectors.getJSONObject("pairing")
        val pairKey = hex(pairing.getJSONObject("expected"), "pairKey")
        val deviceId = pairing.getString("deviceId")
        val session = vectors.getJSONObject("session")
        val expected = session.getJSONObject("expected")

        val client = keyPair(session, "clientPrivateKey", "clientKey")
        val request = LanHandshake.sessionRequest(deviceId, pairKey, client, b64(session, "clientNonce"))
        assertEquals(expected.getString("helloTag"), JSONObject(request.body).getString("tag"))

        val secret = LanCrypto.sharedSecret(client.private, b64(session, "serverKey"))
        assertArrayEquals(hex(expected, "sharedSecret"), secret)
        val sessionId = hex(session, "sessionId")
        val hello = LanCrypto.sessionTranscript(deviceId, b64(session, "clientKey"), b64(session, "clientNonce"))
        val accept = LanCrypto.sessionAcceptTranscript(hello, b64(session, "serverKey"), sessionId)
        val keys = LanCrypto.sessionKeys(secret, pairKey, accept)
        assertArrayEquals(hex(expected, "clientToServerKey"), keys.clientToServer)
        assertArrayEquals(hex(expected, "serverToClientKey"), keys.serverToClient)
        assertEquals(expected.getString("responseTag"), LanCrypto.base64(LanCrypto.hmac(keys.confirm, accept)))

        // La réponse du Mac ouvre une session ; ses requêtes sont celles du fichier, à l'octet près.
        val response = JSONObject()
            .put("serverKey", session.getString("serverKey"))
            .put("sessionId", session.getString("sessionId"))
            .put("tag", expected.getString("responseTag"))
        val opened = LanHandshake.completeSession(request, pairKey, response.toString())
        assertArrayEquals(sessionId, opened.id)

        val calls = vectors.getJSONArray("calls")
        assertTrue(calls.length() >= 3)
        for (index in 0 until calls.length()) {
            val call = calls.getJSONObject(index)
            val counter = call.getLong("counter")
            val body = call.getString("body").toByteArray(Charsets.UTF_8)
            val sealedRequest = LanCrypto.seal(
                LanCrypto.encodeRequest(call.getString("method"), call.getString("path"), body),
                keys.clientToServer, counter, LanCrypto.requestAad(sessionId, counter)
            )
            assertEquals("requête $counter", call.getString("sealedRequest"), LanCrypto.base64(sealedRequest))

            val plain = LanCrypto.open(b64(call, "sealedResponse"), keys.serverToClient, counter, LanCrypto.responseAad(sessionId, counter))
            val (status, responseBody) = LanCrypto.decodeResponse(plain)!!
            assertEquals(call.getInt("status"), status)
            assertEquals(call.getString("responseBody"), String(responseBody, Charsets.UTF_8))

            // Les deux premières requêtes du fichier portent les compteurs 1 et 2 : la session les produit telles quelles.
            if (counter <= 2) {
                val (sentCounter, sent) = opened.seal(call.getString("method"), call.getString("path"), body)
                assertEquals(counter, sentCounter)
                assertEquals(call.getString("sealedRequest"), LanCrypto.base64(sent))
                val reply = opened.open(sentCounter, b64(call, "sealedResponse"))
                assertEquals(call.getInt("status"), reply.status)
                assertEquals(call.getString("responseBody"), String(reply.body, Charsets.UTF_8))
            }
        }

        // La note envoyée et la liste reçue se lisent avec le décodeur des notes.
        val listed = CloudJsonCoder.decodeNotes(calls.getJSONObject(1).getString("responseBody"))
        assertEquals(listOf("0b6e1d3c-aaaa-4bbb-8ccc-444455556666"), listed.map { it.uuid })
        assertEquals("Courses : pain, café ☕", listed.single().content)
        assertEquals(CloudJsonCoder.parseInstant("2026-12-01T10:05:30.250Z"), listed.single().updatedAt)
        // Note au format des étagères : le thème voyage hors du texte (shelves-v1.json).
        val shelf = be.cobaltfilms.alphanote.domain.ShelfState("Maison", CloudJsonCoder.parseInstant("2026-12-01T10:06:00.000Z"))
        assertEquals(shelf, listed.single().shelf)
        val sent = CloudJsonCoder.decodeNote(calls.getJSONObject(0).getString("body"))
        assertEquals(shelf, sent.shelf)
        // Réécrite par ce téléphone, elle porte les mêmes clés (l'ordre des clés n'importe pas).
        val rewritten = JSONObject(CloudJsonCoder.encodeNote(sent))
        assertEquals("Maison", rewritten.getString("shelf"))
        assertEquals(CloudJsonCoder.parseInstant("2026-12-01T10:06:00.000Z"), CloudJsonCoder.parseInstant(rewritten.getString("shelfUpdatedAt")))
        assertEquals(sent, CloudJsonCoder.decodeNote(rewritten.toString()))
    }
}
