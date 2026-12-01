package be.cobaltfilms.alphanote.sync

import be.cobaltfilms.alphanote.model.Note
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Le Mac, réécrit pour les tests à partir des primitives de [LanCrypto] : ce
 * que fait `Sync/LANSync.swift`. Il sert de transport au client, sans réseau,
 * et garde tout ce qui « passe sur le Wi-Fi » dans [wire].
 */
private class FakeMac(
    val serverName: String = "Mac de test",
    val serverId: String = "00112233445566778899aabbccddeeff"
) : LanTransport {
    var activeCode: String? = null
    val pairKeys = mutableMapOf<String, ByteArray>()
    val notes = linkedMapOf<String, CloudNoteDto>()
    val wire = mutableListOf<ByteArray>()
    val paths = mutableListOf<String>()
    var sessionsOpened = 0
    /** Notes que ce Mac refuse (réponse 400 dans le canal chiffré). */
    val refusedUuids = mutableSetOf<String>()
    /** Texte brut à servir à la place de la liste des notes. */
    var rawNoteList: String? = null

    private class ServerSession(val deviceId: String, val keys: LanSessionKeys, var lastCounter: Long = 0)
    private val sessions = mutableMapOf<String, ServerSession>()

    fun dropSessions() = sessions.clear()

    override suspend fun post(peer: LanPeer, path: String, body: ByteArray, contentType: String, maxResponseBytes: Int): LanHttpResponse {
        paths += path
        wire += path.toByteArray()
        wire += body
        val response = handle(path, body)
        wire += response.body
        return response
    }

    private fun error(status: Int, code: String) = LanHttpResponse(status, JSONObject().put("error", code).toString().toByteArray())

    fun handle(path: String, body: ByteArray): LanHttpResponse = when {
        path == "/v2/pair" -> pair(JSONObject(String(body)))
        path == "/v2/session" -> openSession(JSONObject(String(body)))
        path.startsWith("/v2/call/") -> call(path, body)
        else -> error(404, "not-found")
    }

    private fun pair(json: JSONObject): LanHttpResponse {
        val code = activeCode ?: return error(403, "code")
        val deviceId = json.getString("deviceId")
        val deviceName = json.getString("deviceName")
        val clientKey = LanCrypto.fromBase64(json.getString("clientKey"), 65)!!
        val clientNonce = LanCrypto.fromBase64(json.getString("clientNonce"), 16)!!
        val codeKey = LanCrypto.codeKey(code)
        val transcript = LanCrypto.pairTranscript(deviceId, deviceName, clientKey, clientNonce)
        if (!LanCrypto.isValidTag(LanCrypto.fromBase64(json.getString("tag"), 32)!!, LanCrypto.pairRequestTagKey(codeKey), transcript)) {
            return error(403, "code")
        }
        activeCode = null
        val server = LanCrypto.generateKeyPair()
        val serverKey = LanCrypto.encodePublicKey(server.public)
        val serverNonce = LanCrypto.randomBytes(16)
        val accept = LanCrypto.pairAcceptTranscript(transcript, serverKey, serverNonce, serverId, serverName)
        val (pairKey, confirmKey) = LanCrypto.pairKeys(LanCrypto.sharedSecret(server.private, clientKey), codeKey, accept)
        pairKeys[deviceId] = pairKey
        return LanHttpResponse(
            200,
            JSONObject()
                .put("serverKey", LanCrypto.base64(serverKey)).put("serverNonce", LanCrypto.base64(serverNonce))
                .put("serverId", serverId).put("serverName", serverName)
                .put("tag", LanCrypto.base64(LanCrypto.hmac(confirmKey, accept)))
                .toString().toByteArray()
        )
    }

    private fun openSession(json: JSONObject): LanHttpResponse {
        val deviceId = json.getString("deviceId")
        val pairKey = pairKeys[deviceId] ?: return error(401, "unpaired")
        val clientKey = LanCrypto.fromBase64(json.getString("clientKey"), 65)!!
        val hello = LanCrypto.sessionTranscript(deviceId, clientKey, LanCrypto.fromBase64(json.getString("clientNonce"), 16)!!)
        if (!LanCrypto.isValidTag(LanCrypto.fromBase64(json.getString("tag"), 32)!!, LanCrypto.sessionHelloTagKey(pairKey), hello)) {
            return error(401, "unpaired")
        }
        val server = LanCrypto.generateKeyPair()
        val serverKey = LanCrypto.encodePublicKey(server.public)
        val sessionId = LanCrypto.randomBytes(16)
        val accept = LanCrypto.sessionAcceptTranscript(hello, serverKey, sessionId)
        val keys = LanCrypto.sessionKeys(LanCrypto.sharedSecret(server.private, clientKey), pairKey, accept)
        sessions[LanCrypto.hex(sessionId)] = ServerSession(deviceId, keys)
        sessionsOpened += 1
        return LanHttpResponse(
            200,
            JSONObject()
                .put("serverKey", LanCrypto.base64(serverKey)).put("sessionId", LanCrypto.hex(sessionId))
                .put("tag", LanCrypto.base64(LanCrypto.hmac(keys.confirm, accept)))
                .toString().toByteArray()
        )
    }

    private fun call(path: String, sealed: ByteArray): LanHttpResponse {
        val parts = path.removePrefix("/v2/call/").split("/")
        val session = sessions[parts[0]] ?: return error(401, "session")
        val sessionId = LanCrypto.fromHex(parts[0])!!
        val counter = parts[1].toLong()
        if (counter <= session.lastCounter) return error(401, "session")
        val plain = try {
            LanCrypto.open(sealed, session.keys.clientToServer, counter, LanCrypto.requestAad(sessionId, counter))
        } catch (error: LanAuthenticationException) {
            return error(401, "session")
        }
        session.lastCounter = counter

        val newline = plain.indexOf('\n'.code.toByte())
        val (method, route) = String(plain, 0, newline).split(" ")
        val body = plain.copyOfRange(newline + 1, plain.size)
        val (status, answer) = inner(method, route, String(body))
        val response = LanCrypto.seal("$status\n$answer".toByteArray(), session.keys.serverToClient, counter, LanCrypto.responseAad(sessionId, counter))
        return LanHttpResponse(200, response)
    }

    private fun inner(method: String, route: String, body: String): Pair<Int, String> = when {
        method == "GET" && route == "/notes" ->
            200 to (rawNoteList ?: JSONArray(notes.values.map { JSONObject(CloudJsonCoder.encodeNote(it)) }).toString())
        method == "PUT" && route.startsWith("/notes/") -> {
            val uuid = route.removePrefix("/notes/")
            val incoming = runCatching { CloudJsonCoder.decodeNote(body, expectedUuid = uuid) }.getOrNull()
            if (incoming == null || uuid in refusedUuids) {
                400 to """{"error":"note invalide"}"""
            } else {
                val winner = notes[uuid]?.let { SyncMergePolicy.resolveConflict(it, incoming) } ?: incoming
                notes[uuid] = winner
                200 to CloudJsonCoder.encodeNote(winner)
            }
        }
        else -> 404 to """{"error":"introuvable"}"""
    }
}

/** Modifie les réponses en route, comme quelqu'un placé entre le téléphone et le Mac. */
private class Tampering(private val inner: LanTransport, private val change: (path: String, response: LanHttpResponse) -> LanHttpResponse) : LanTransport {
    override suspend fun post(peer: LanPeer, path: String, body: ByteArray, contentType: String, maxResponseBytes: Int): LanHttpResponse =
        change(path, inner.post(peer, path, body, contentType, maxResponseBytes))
}

/** Base de notes en mémoire (aussi utilisée par LanInteropLiveTest). */
internal class FakeNotes(initial: List<Note> = emptyList()) : LanNoteSource {
    val notes = initial.toMutableList()
    private var nextId = (initial.maxOfOrNull { it.id } ?: 0L) + 1

    override suspend fun getAllIncludingDeleted(): List<Note> = notes.toList()

    override suspend fun saveFromSync(note: Note) {
        val index = notes.indexOfFirst { it.uuid == note.uuid }
        if (index >= 0) notes[index] = note.copy(id = notes[index].id) else notes += note.copy(id = nextId++)
    }

    override suspend fun markLastSynced(uuid: String, timestamp: Long) {
        val index = notes.indexOfFirst { it.uuid == uuid }
        if (index >= 0) notes[index] = notes[index].copy(lastSyncedAt = timestamp)
    }
}

class LanSyncClientTest {
    private val peer = LanPeer("Mac de test", "192.0.2.10", 51000)
    private val deviceId = "android-0b6e1d3c-1111-4222-8333-444455556666"
    private val code = "7KQ2M9XD4RTAVB6N"

    private fun cloudNote(uuid: String, content: String, updatedAt: Long = 1_800_000_000_000, device: String = "mac") = CloudNoteDto(
        uuid = uuid, content = content, keyword = "", title = "", position = 0, isPinned = false, archived = false,
        isDeleted = false, deletedAt = null, createdAt = 1_800_000_000_000, updatedAt = updatedAt, lastModifiedByDeviceId = device
    )

    private fun localNote(id: Long, uuid: String, content: String, updatedAt: Long = 1_800_000_000_000, lastSyncedAt: Long? = null) = Note(
        id = id, uuid = uuid, content = content, lastModifiedByDeviceId = deviceId,
        createdAt = 1_800_000_000_000, updatedAt = updatedAt, lastSyncedAt = lastSyncedAt
    )

    private fun pairedMac(mac: FakeMac = FakeMac()): Pair<FakeMac, LanPairedMac> = runBlocking {
        mac.activeCode = code
        mac to LanSyncClient(mac).pair(peer, code, deviceId, "Pixel")
    }

    private fun contains(haystack: ByteArray, needle: ByteArray): Boolean =
        (0..haystack.size - needle.size).any { start -> needle.indices.all { haystack[start + it] == needle[it] } }

    private fun flip(bytes: ByteArray, index: Int): ByteArray = bytes.copyOf().also { it[index] = (it[index].toInt() xor 1).toByte() }

    // ---- Appairage ----

    @Test fun pairingGivesBothSidesTheSameKey() {
        val (mac, paired) = pairedMac()
        assertEquals(32, paired.pairKey.size)
        assertArrayEquals(mac.pairKeys[deviceId], paired.pairKey)
        assertEquals(mac.serverId, paired.serverId)
        assertEquals("Mac de test", paired.serverName)
        assertNull("code à usage unique", mac.activeCode)
    }

    /** Ni le code, ni rien qui permette de le rejouer, ne quitte le téléphone. */
    @Test fun pairingRequestDoesNotCarryTheCode() {
        val request = LanHandshake.pairRequest(code, deviceId, "Pixel")
        val codeKey = LanCrypto.codeKey(code)
        for (secret in listOf(code, code.lowercase(), LanPairingCode.display(code), LanCrypto.hex(codeKey), LanCrypto.base64(codeKey))) {
            assertFalse(secret.take(4), request.body.contains(secret))
        }
        val other = LanHandshake.pairRequest(code, deviceId, "Pixel")
        assertFalse("clé éphémère et étiquette différentes à chaque demande", request.body == other.body)
    }

    @Test fun pairingWithWrongCodeIsRefused() = runBlocking {
        val mac = FakeMac().apply { activeCode = "0000000000000000" }
        val error = assertThrows(LanSyncException::class.java) { runBlocking { LanSyncClient(mac).pair(peer, code, deviceId, "Pixel") } }
        assertEquals(403, error.status)
        assertEquals("code", error.code)
        assertTrue(mac.pairKeys.isEmpty())
    }

    /**
     * Un appareil qui annonce le service du Mac et « accepte » l'appairage sans
     * connaître le code : sa réponse ne prouve rien, le téléphone n'enregistre rien.
     */
    @Test fun pairingRefusesAMacThatDoesNotKnowTheCode() {
        val impostor = object : LanTransport {
            override suspend fun post(peer: LanPeer, path: String, body: ByteArray, contentType: String, maxResponseBytes: Int): LanHttpResponse {
                // Il rejoue l'échange avec son propre code : il ne peut pas faire mieux.
                val json = JSONObject(String(body))
                val server = LanCrypto.generateKeyPair()
                val serverKey = LanCrypto.encodePublicKey(server.public)
                val serverNonce = LanCrypto.randomBytes(16)
                val clientKey = LanCrypto.fromBase64(json.getString("clientKey"), 65)!!
                val transcript = LanCrypto.pairTranscript(json.getString("deviceId"), json.getString("deviceName"), clientKey, LanCrypto.fromBase64(json.getString("clientNonce"), 16)!!)
                val accept = LanCrypto.pairAcceptTranscript(transcript, serverKey, serverNonce, "ffffffffffffffffffffffffffffffff", "Mac de test")
                val (_, confirmKey) = LanCrypto.pairKeys(LanCrypto.sharedSecret(server.private, clientKey), LanCrypto.codeKey("0000000000000000"), accept)
                return LanHttpResponse(
                    200,
                    JSONObject().put("serverKey", LanCrypto.base64(serverKey)).put("serverNonce", LanCrypto.base64(serverNonce))
                        .put("serverId", "ffffffffffffffffffffffffffffffff").put("serverName", "Mac de test")
                        .put("tag", LanCrypto.base64(LanCrypto.hmac(confirmKey, accept))).toString().toByteArray()
                )
            }
        }
        assertThrows(LanAuthenticationException::class.java) { runBlocking { LanSyncClient(impostor).pair(peer, code, deviceId, "Pixel") } }
    }

    /** Quelqu'un entre les deux remplace la clé du Mac, son nom ou son identifiant. */
    @Test fun pairingRejectsAResponseChangedOnTheWay() {
        val edits: List<(JSONObject) -> Unit> = listOf(
            { it.put("serverKey", LanCrypto.base64(LanCrypto.encodePublicKey(LanCrypto.generateKeyPair().public))) },
            { it.put("serverName", "Mac de quelqu'un d'autre") },
            { it.put("serverId", "ffffffffffffffffffffffffffffffff") },
            { it.put("serverNonce", LanCrypto.base64(ByteArray(16))) },
            { it.put("tag", LanCrypto.base64(ByteArray(32))) },
            { it.remove("tag") },
            { it.put("serverKey", "AAAA") }
        )
        for (edit in edits) {
            val mac = FakeMac().apply { activeCode = code }
            val transport = Tampering(mac) { _, response -> LanHttpResponse(response.status, JSONObject(String(response.body)).also(edit).toString().toByteArray()) }
            assertThrows(LanAuthenticationException::class.java) { runBlocking { LanSyncClient(transport).pair(peer, code, deviceId, "Pixel") } }
        }
        val garbage = Tampering(FakeMac().apply { activeCode = code }) { _, response -> LanHttpResponse(response.status, "pas du json".toByteArray()) }
        assertThrows(LanAuthenticationException::class.java) { runBlocking { LanSyncClient(garbage).pair(peer, code, deviceId, "Pixel") } }
    }

    /**
     * Les réponses viennent d'un appareil non authentifié : quoi qu'il envoie,
     * le téléphone les refuse proprement (jamais une autre exception, jamais
     * un appairage ou une session acceptés).
     */
    @Test fun garbageAnswersAreRefusedCleanly() {
        val mac = FakeMac().apply { activeCode = code }
        var pairAnswer = ByteArray(0)
        var sessionAnswer = ByteArray(0)
        val recorder = Tampering(mac) { path, response ->
            if (path == "/v2/pair") pairAnswer = response.body
            if (path == "/v2/session") sessionAnswer = response.body
            response
        }
        val paired = runBlocking {
            LanSyncClient(recorder).pair(peer, code, deviceId, "Pixel").also { LanSyncClient(recorder).channel(peer, deviceId, it.pairKey).open() }
        }
        val random = java.util.Random(20261201) // mêmes cas à chaque exécution
        fun mutate(seed: ByteArray): ByteArray = when (random.nextInt(5)) {
            0 -> flip(seed, random.nextInt(seed.size))
            1 -> seed.copyOf(random.nextInt(seed.size + 1))
            2 -> ByteArray(random.nextInt(200)).also(random::nextBytes)
            3 -> seed + seed
            else -> String(seed).replace(Regex("[A-Za-z0-9+/]{8}"), "AAAAAAAA").toByteArray()
        }
        // Une demande neuve : même la vraie réponse d'avant, intacte, ne lui répond pas.
        // (Une seule demande d'appairage pour tout le test : l'étirement du code est lent.)
        val pairRequest = LanHandshake.pairRequest(code, deviceId, "Pixel")
        val sessionRequest = LanHandshake.sessionRequest(deviceId, paired.pairKey)
        assertThrows(LanAuthenticationException::class.java) { LanHandshake.completePairing(pairRequest, String(pairAnswer)) }
        assertThrows(LanAuthenticationException::class.java) { LanHandshake.completeSession(sessionRequest, paired.pairKey, String(sessionAnswer)) }
        repeat(600) {
            assertThrows(LanAuthenticationException::class.java) { LanHandshake.completePairing(pairRequest, String(mutate(pairAnswer))) }
            assertThrows(LanAuthenticationException::class.java) { LanHandshake.completeSession(sessionRequest, paired.pairKey, String(mutate(sessionAnswer))) }
        }
        val session = LanSession(ByteArray(16) { 7 }, LanSessionKeys(ByteArray(32) { 1 }, ByteArray(32) { 2 }, ByteArray(32) { 3 }))
        val (counter, _) = session.seal("GET", "/notes", ByteArray(0))
        repeat(600) {
            assertThrows(LanAuthenticationException::class.java) { session.open(counter, ByteArray(random.nextInt(120)).also(random::nextBytes)) }
        }
    }

    @Test fun deviceNameIsMadeAcceptable() {
        assertEquals("Pixel 9", LanHandshake.deviceName("  Pixel\u0007 9\n"))
        assertEquals("Téléphone", LanHandshake.deviceName(null))
        assertEquals("Téléphone", LanHandshake.deviceName("\u0001\u0002"))
        assertEquals(100, LanHandshake.deviceName("a".repeat(300)).length)
    }

    // ---- Session : seul le Mac appairé est accepté ----

    /**
     * Le scénario de la faille N2 : un appareil annonce le nom du Mac sur le
     * Wi-Fi. Avant, le téléphone lui envoyait son jeton puis toutes ses notes.
     */
    @Test fun aDeviceThatOnlyAnnouncesTheMacNameGetsNothing() {
        val (_, paired) = pairedMac()
        val impostor = FakeMac() // même nom, même port, mais pas la clé d'appairage
        val channel = LanSyncClient(impostor).channel(peer, deviceId, paired.pairKey)

        val error = assertThrows(LanSyncException::class.java) { runBlocking { channel.open() } }
        assertEquals(401, error.status)
        assertThrows(LanSyncException::class.java) { runBlocking { channel.fetchNotes() } }
        assertThrows(LanSyncException::class.java) { runBlocking { channel.pushNote(cloudNote("note-1", "secret")) } }
        assertEquals("aucune requête de notes n'est partie", listOf("/v2/session", "/v2/session", "/v2/session"), impostor.paths)
        // Ce qu'il a vu ne contient ni la clé d'appairage ni une note.
        val seen = impostor.wire.fold(ByteArray(0)) { all, part -> all + part }
        assertFalse(contains(seen, paired.pairKey))
        assertFalse(contains(seen, LanCrypto.base64(paired.pairKey).toByteArray()))
        assertFalse(contains(seen, "secret".toByteArray()))
    }

    /** L'imposteur « accepte » la session avec une clé à lui : sa preuve est fausse. */
    @Test fun aForgedSessionAnswerIsRefusedBeforeAnyNoteLeaves() {
        val (_, paired) = pairedMac()
        val impostor = FakeMac().apply { pairKeys[deviceId] = ByteArray(32) { 9 } }
        var sessionAttempts = 0
        // Il ne vérifie pas l'étiquette du téléphone (il ne le peut pas) et répond quand même.
        val transport = object : LanTransport {
            override suspend fun post(peer: LanPeer, path: String, body: ByteArray, contentType: String, maxResponseBytes: Int): LanHttpResponse {
                if (path != "/v2/session") throw AssertionError("requête partie vers un Mac non authentifié : $path")
                sessionAttempts += 1
                val json = JSONObject(String(body))
                val server = LanCrypto.generateKeyPair()
                val serverKey = LanCrypto.encodePublicKey(server.public)
                val sessionId = LanCrypto.randomBytes(16)
                val clientKey = LanCrypto.fromBase64(json.getString("clientKey"), 65)!!
                val hello = LanCrypto.sessionTranscript(json.getString("deviceId"), clientKey, LanCrypto.fromBase64(json.getString("clientNonce"), 16)!!)
                val accept = LanCrypto.sessionAcceptTranscript(hello, serverKey, sessionId)
                val keys = LanCrypto.sessionKeys(LanCrypto.sharedSecret(server.private, clientKey), impostor.pairKeys.getValue(deviceId), accept)
                return LanHttpResponse(
                    200,
                    JSONObject().put("serverKey", LanCrypto.base64(serverKey)).put("sessionId", LanCrypto.hex(sessionId))
                        .put("tag", LanCrypto.base64(LanCrypto.hmac(keys.confirm, accept))).toString().toByteArray()
                )
            }
        }
        val channel = LanSyncClient(transport).channel(peer, deviceId, paired.pairKey)
        assertThrows(LanAuthenticationException::class.java) { runBlocking { channel.open() } }
        assertThrows(LanAuthenticationException::class.java) { runBlocking { channel.pushNote(cloudNote("note-1", "secret")) } }
        assertEquals(2, sessionAttempts)
    }

    /** Une ancienne réponse d'ouverture, enregistrée puis resservie : refusée (elle ne lie pas la nouvelle demande). */
    @Test fun aReplayedSessionAnswerIsRefused() {
        val (mac, paired) = pairedMac()
        var recorded: LanHttpResponse? = null
        val recorder = Tampering(mac) { path, response -> if (path == "/v2/session") recorded = response; response }
        runBlocking { LanSyncClient(recorder).channel(peer, deviceId, paired.pairKey).open() }
        assertNotNull(recorded)

        val replayer = object : LanTransport {
            override suspend fun post(peer: LanPeer, path: String, body: ByteArray, contentType: String, maxResponseBytes: Int): LanHttpResponse = recorded!!
        }
        assertThrows(LanAuthenticationException::class.java) {
            runBlocking { LanSyncClient(replayer).channel(peer, deviceId, paired.pairKey).open() }
        }
    }

    @Test fun sessionAnswerChangedOnTheWayIsRefused() {
        val (mac, paired) = pairedMac()
        val edits: List<(JSONObject) -> Unit> = listOf(
            { it.put("serverKey", LanCrypto.base64(LanCrypto.encodePublicKey(LanCrypto.generateKeyPair().public))) },
            { it.put("sessionId", "00112233445566778899aabbccddeeff") },
            { it.put("tag", LanCrypto.base64(ByteArray(32))) },
            { it.put("sessionId", "zz") }
        )
        for (edit in edits) {
            val transport = Tampering(mac) { _, response -> LanHttpResponse(response.status, JSONObject(String(response.body)).also(edit).toString().toByteArray()) }
            assertThrows(LanAuthenticationException::class.java) {
                runBlocking { LanSyncClient(transport).channel(peer, deviceId, paired.pairKey).open() }
            }
        }
    }

    // ---- Requêtes chiffrées ----

    @Test fun notesTravelBothWaysThroughTheChannel() = runBlocking {
        val (mac, paired) = pairedMac()
        mac.notes["mac-1"] = cloudNote("mac-1", "note du Mac")
        val channel = LanSyncClient(mac).channel(peer, deviceId, paired.pairKey)

        assertEquals(listOf("mac-1"), channel.fetchNotes().map { it.uuid })
        val pushed = cloudNote("phone-1", "note du téléphone", device = deviceId)
        assertEquals(pushed, channel.pushNote(pushed))
        assertEquals("note du téléphone", mac.notes["phone-1"]?.content)
        assertEquals("une seule session pour la passe", 1, mac.sessionsOpened)
    }

    /** Sur le Wi-Fi : ni le texte, ni l'UUID, ni la route, ni la clé. */
    @Test fun nothingReadableOnTheWire() = runBlocking {
        val (mac, paired) = pairedMac()
        mac.notes["mac-secret"] = cloudNote("mac-secret", "le-code-du-coffre-est-4812")
        mac.wire.clear()
        val channel = LanSyncClient(mac).channel(peer, deviceId, paired.pairKey)
        channel.fetchNotes()
        channel.pushNote(cloudNote("phone-secret", "rendez-vous-confidentiel", device = deviceId))

        val seen = mac.wire.fold(ByteArray(0)) { all, part -> all + part }
        for (needle in listOf("le-code-du-coffre-est-4812", "rendez-vous-confidentiel", "mac-secret", "phone-secret", "/notes", "content")) {
            assertFalse(needle, contains(seen, needle.toByteArray()))
        }
        assertFalse(contains(seen, paired.pairKey))
        assertFalse(contains(seen, LanCrypto.base64(paired.pairKey).toByteArray()))
        assertFalse(contains(seen, LanCrypto.hex(paired.pairKey).toByteArray()))
    }

    @Test fun aResponseChangedOnTheWayIsRefused() {
        val (mac, paired) = pairedMac()
        mac.notes["mac-1"] = cloudNote("mac-1", "note du Mac")
        for (index in listOf(0, 5, -1)) {
            val transport = Tampering(mac) { path, response ->
                if (path.startsWith("/v2/call/")) LanHttpResponse(200, flip(response.body, if (index < 0) response.body.size - 1 else index)) else response
            }
            val channel = LanSyncClient(transport).channel(peer, deviceId, paired.pairKey)
            assertThrows(LanAuthenticationException::class.java) { runBlocking { channel.fetchNotes() } }
        }
        val truncating = Tampering(mac) { path, response -> if (path.startsWith("/v2/call/")) LanHttpResponse(200, response.body.copyOf(8)) else response }
        assertThrows(LanAuthenticationException::class.java) {
            runBlocking { LanSyncClient(truncating).channel(peer, deviceId, paired.pairKey).fetchNotes() }
        }
    }

    /** La réponse d'une requête resservie pour la suivante : refusée (elle porte le compteur de la première). */
    @Test fun aResponseToAnotherRequestIsRefused() {
        val (mac, paired) = pairedMac()
        mac.notes["mac-1"] = cloudNote("mac-1", "note du Mac")
        var first: LanHttpResponse? = null
        val transport = Tampering(mac) { path, response ->
            if (!path.startsWith("/v2/call/")) response
            else first?.let { it } ?: response.also { first = it }
        }
        val channel = LanSyncClient(transport).channel(peer, deviceId, paired.pairKey)
        runBlocking { assertEquals(1, channel.fetchNotes().size) }
        assertThrows(LanAuthenticationException::class.java) { runBlocking { channel.fetchNotes() } }
    }

    @Test fun sessionSealsRequestsWithGrowingCounters() {
        val keys = LanSessionKeys(ByteArray(32) { 1 }, ByteArray(32) { 2 }, ByteArray(32) { 3 })
        val session = LanSession(ByteArray(16) { 7 }, keys)
        val (first, sealedFirst) = session.seal("GET", "/notes", ByteArray(0))
        val (second, sealedSecond) = session.seal("GET", "/notes", ByteArray(0))
        assertEquals(1L, first)
        assertEquals(2L, second)
        assertFalse("même requête, chiffrés différents", sealedFirst.contentEquals(sealedSecond))
        // Une réponse chiffrée avec la clé du sens téléphone → Mac n'est pas acceptée comme réponse.
        assertThrows(LanAuthenticationException::class.java) { session.open(first, sealedFirst) }
    }

    @Test fun channelOpensANewSessionOnceWhenTheMacForgotIt() = runBlocking {
        val (mac, paired) = pairedMac()
        mac.notes["mac-1"] = cloudNote("mac-1", "note du Mac")
        val channel = LanSyncClient(mac).channel(peer, deviceId, paired.pairKey)
        channel.fetchNotes()
        mac.dropSessions() // le Mac a été relancé
        assertEquals(1, channel.fetchNotes().size)
        assertEquals(2, mac.sessionsOpened)

        // Un Mac qui refuse toujours : deux essais, pas plus.
        val refusing = Tampering(mac) { path, response -> if (path.startsWith("/v2/call/")) LanHttpResponse(401, """{"error":"session"}""".toByteArray()) else response }
        val before = mac.sessionsOpened
        val error = assertThrows(LanSyncException::class.java) {
            runBlocking { LanSyncClient(refusing).channel(peer, deviceId, paired.pairKey).fetchNotes() }
        }
        assertEquals(401, error.status)
        assertEquals(before + 2, mac.sessionsOpened)
    }

    @Test fun unpairedPhoneIsToldSo() {
        val (mac, paired) = pairedMac()
        mac.pairKeys.clear() // « Retirer » dans les réglages du Mac
        val error = assertThrows(LanSyncException::class.java) {
            runBlocking { LanSyncClient(mac).channel(peer, deviceId, paired.pairKey).fetchNotes() }
        }
        assertEquals(401, error.status)
        assertEquals("unpaired", error.code)
    }

    // ---- Une passe complète ----

    @Test fun aSyncPassMergesBothSides() = runBlocking {
        val (mac, paired) = pairedMac()
        mac.notes["mac-1"] = cloudNote("mac-1", "note du Mac")
        mac.notes["both"] = cloudNote("both", "ancienne version", updatedAt = 1_800_000_000_000)
        val local = FakeNotes(listOf(
            localNote(1, "phone-1", "note du téléphone"),
            localNote(2, "both", "version récente", updatedAt = 1_800_000_060_000)
        ))

        val report = LanSyncEngine(local) { 1_800_000_100_000 }.sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey))

        assertEquals(LanSyncEngine.Report(applied = 1, pushed = 2, refused = 0), report)
        assertEquals(setOf("phone-1", "both", "mac-1"), local.notes.map { it.uuid }.toSet())
        assertEquals("note du Mac", local.notes.single { it.uuid == "mac-1" }.content)
        assertEquals("version récente", mac.notes["both"]?.content)
        assertEquals("note du téléphone", mac.notes["phone-1"]?.content)
        assertEquals(1, mac.sessionsOpened)

        // Seconde passe : plus rien à échanger.
        val again = LanSyncEngine(local) { 1_800_000_200_000 }.sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey))
        assertEquals(LanSyncEngine.Report(applied = 0, pushed = 0, refused = 0), again)
    }

    /** Faille N1 par le Wi-Fi : une note dont l'UUID est un chemin n'entre pas. */
    @Test fun aNoteWithAPathAsUuidNeverReachesTheDatabase() = runBlocking {
        val (mac, paired) = pairedMac()
        mac.rawNoteList = JSONArray()
            .put(JSONObject(CloudJsonCoder.encodeNote(cloudNote("../../databases", "piège"))))
            .put(JSONObject(CloudJsonCoder.encodeNote(cloudNote("mac-1", "note du Mac"))))
            .toString()
        val local = FakeNotes()
        val report = LanSyncEngine(local).sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey))
        assertEquals(1, report.applied)
        assertEquals(listOf("mac-1"), local.notes.map { it.uuid })
    }

    @Test fun aNoteTheMacRefusesDoesNotBlockTheOthers() = runBlocking {
        val (mac, paired) = pairedMac()
        mac.refusedUuids += "refusee"
        val local = FakeNotes(listOf(localNote(1, "refusee", "trop lourde"), localNote(2, "phone-1", "ok")))
        val report = LanSyncEngine(local).sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey))
        assertEquals(1, report.pushed)
        assertEquals(1, report.refused)
        assertEquals(setOf("phone-1"), mac.notes.keys)
        assertNull("jamais marquée synchronisée", local.notes.single { it.uuid == "refusee" }.lastSyncedAt)
    }

    @Test fun unreadableNoteListStopsThePass() {
        val (mac, paired) = pairedMac()
        mac.rawNoteList = "pas une liste"
        assertThrows(LanSyncException::class.java) {
            runBlocking { LanSyncEngine(FakeNotes()).sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey)) }
        }
    }
}
