package be.cobaltfilms.alphanote.sync

import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.ui.screens.OpenNoteRefresh
import kotlinx.coroutines.async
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
    /** Notes que ce Mac n'arrive pas à enregistrer (réponse 503 : disque plein, base verrouillée). */
    val unstorableUuids = mutableSetOf<String>()
    /** Texte brut à servir à la place de la liste des notes. */
    var rawNoteList: String? = null
    /** Appelé quand cette note arrive, avant la fusion (quelqu'un la modifie sur le Mac entre-temps). */
    val beforePut = mutableMapOf<String, () -> Unit>()
    /** Mac resté en 0.7.0 : il ignore les clés d'étagère, ne les garde pas et ne les écrit pas. */
    var legacy070 = false
    /** Notes reçues par PUT. */
    var putCount = 0

    private fun encode(dto: CloudNoteDto): JSONObject = JSONObject(CloudJsonCoder.encodeNote(dto)).also {
        if (legacy070) { it.remove("shelf"); it.remove("shelfUpdatedAt") }
    }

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
            200 to (rawNoteList ?: JSONArray(notes.values.map { encode(it) }).toString())
        method == "PUT" && route.startsWith("/notes/") -> {
            val uuid = route.removePrefix("/notes/")
            val incoming = runCatching { CloudJsonCoder.decodeNote(body, expectedUuid = uuid) }.getOrNull()
            if (incoming == null || uuid in refusedUuids) {
                400 to """{"error":"note invalide"}"""
            } else if (uuid in unstorableUuids) {
                503 to """{"error":"enregistrement impossible"}"""
            } else {
                beforePut.remove(uuid)?.invoke()
                putCount++
                val received = if (legacy070) incoming.copy(shelf = null) else incoming
                // Un Mac à jour fusionne l'étagère à part (NoteShelves.mergedVersion) ; une 0.7.0, le texte seul.
                val winner = if (legacy070) notes[uuid]?.let { SyncMergePolicy.resolveConflict(it, received) } ?: received
                    else be.cobaltfilms.alphanote.domain.NoteShelves.mergedVersion(notes[uuid], received)
                notes[uuid] = winner
                200 to encode(winner).toString()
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
internal class FakeNotes(initial: List<Note> = emptyList()) : SyncNoteSource {
    val notes = initial.toMutableList()
    /** Notes dont les pièces jointes ont été effacées. */
    val removedAttachments = mutableListOf<String>()
    private var nextId = (initial.maxOfOrNull { it.id } ?: 0L) + 1

    override suspend fun getAllIncludingDeleted(): List<Note> = notes.toList()

    /** Même règle que NoteRepository.mergeFromSync (sans Room). */
    override suspend fun mergeFromSync(incoming: CloudNoteDto, lastSyncedAt: Long): SyncMergeResult? {
        if (!be.cobaltfilms.alphanote.domain.NoteIdentifier.isValidUuid(incoming.uuid)) return null
        val index = notes.indexOfFirst { it.uuid == incoming.uuid }
        val existing = notes.getOrNull(index)
        val current = existing?.let(CloudNoteDto::fromNote)
        val write = SyncMergePolicy.versionToWrite(current, incoming)
            ?: return SyncMergeResult(checkNotNull(current), written = false, deletedHere = false)
        if (existing != null) {
            notes[index] = write.toNote(existing.id, lastSyncedAt)
        } else {
            notes += write.toNote(nextId++, lastSyncedAt)
        }
        return SyncMergeResult(write, written = true, deletedHere = write.isDeleted && existing?.isDeleted == false)
    }

    override suspend fun markLastSynced(uuid: String, timestamp: Long) {
        val index = notes.indexOfFirst { it.uuid == uuid }
        if (index >= 0) notes[index] = notes[index].copy(lastSyncedAt = timestamp)
    }

    override suspend fun purgeDeleted(cutoff: Long, keep: Set<String>) {
        notes.removeAll { note -> note.isDeleted && (note.deletedAt ?: Long.MAX_VALUE) < cutoff && note.uuid !in keep }
    }

    override suspend fun removeAttachments(uuid: String) {
        removedAttachments += uuid
    }

    /** Modification faite ici (NoteRepository.updateNote) : lastSyncedAt n'est pas touché. */
    fun edit(uuid: String, at: Long, device: String = "android-test", change: (Note) -> Note) {
        val index = notes.indexOfFirst { it.uuid == uuid }
        notes[index] = change(notes[index]).copy(updatedAt = at, lastModifiedByDeviceId = device)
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
        // Le Mac rend la note telle qu'écrite : ce téléphone écrit toujours les clés d'étagère (null compris).
        assertEquals(pushed.copy(shelf = be.cobaltfilms.alphanote.domain.ShelfState.NEVER), channel.pushNote(pushed))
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

    /**
     * La note ouverte sur le téléphone, complétée sur le Mac : après la passe,
     * l'écran montre la version du Mac (avant : l'ancienne copie restait, et la
     * frappe suivante effaçait les ajouts du Mac des deux côtés).
     */
    @Test fun theOpenNoteShowsWhatAPassBroughtFromTheMac() = runBlocking {
        val (mac, paired) = pairedMac()
        val open = localNote(1, "courses", "courses\npain", lastSyncedAt = 1_800_000_000_000)
        mac.notes["courses"] = cloudNote("courses", "courses\npain\nlait\nœufs", updatedAt = 1_800_000_060_000)
        val local = FakeNotes(listOf(open))

        LanSyncEngine(local) { 1_800_000_100_000 }.sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey))

        val stored = local.notes.single()
        assertEquals("courses\npain\nlait\nœufs", stored.content)
        assertEquals(OpenNoteRefresh.Action.Show(stored), OpenNoteRefresh.decide(open, stored, editing = false, deviceId = deviceId))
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

    /** Le Mac n'a pas pu enregistrer la note (503) : comptée refusée, les autres passent (finding lan-sync-A1). */
    @Test fun aNoteTheMacCouldNotStoreCountsAsRefused() = runBlocking {
        val (mac, paired) = pairedMac()
        mac.unstorableUuids += "pas-enregistree"
        val local = FakeNotes(listOf(localNote(1, "pas-enregistree", "disque plein"), localNote(2, "phone-1", "ok")))
        val report = LanSyncEngine(local).sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey))
        assertEquals(LanSyncEngine.Report(applied = 0, pushed = 1, refused = 1), report)
        assertEquals(setOf("phone-1"), mac.notes.keys)
        assertNull(local.notes.single { it.uuid == "pas-enregistree" }.lastSyncedAt)
    }

    /**
     * Suppressions de plus de 30 jours : ni envoyées à un Mac qui ne les a plus,
     * ni recréées ici (finding lan-sync-9). Une suppression récente passe
     * toujours. Comme sur le Mac, la passe Wi-Fi ne les purge pas (w1-s3) :
     * seule la synchro Nextcloud le fait, après avoir retiré leur fichier du
     * serveur ; purgée ici d'abord, la note revenait de Nextcloud.
     */
    @Test fun expiredTombstonesAreNeitherSentNorRecreated() = runBlocking {
        val (mac, paired) = pairedMac()
        val now = 1_900_000_000_000
        val day = 86_400_000L
        fun tombstone(uuid: String, deletedAt: Long) = cloudNote(uuid, "supprimée", updatedAt = deletedAt).copy(isDeleted = true, deletedAt = deletedAt)
        mac.notes["vieille-du-mac"] = tombstone("vieille-du-mac", now - 40 * day)
        val local = FakeNotes(listOf(
            tombstone("vieille-ici", now - 40 * day).toNote(1, lastSyncedAt = null),
            tombstone("recente-ici", now - 5 * day).toNote(2, lastSyncedAt = null)
        ))

        val report = LanSyncEngine(local) { now }.sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey))
        assertEquals(LanSyncEngine.Report(applied = 0, pushed = 1, refused = 0), report)
        assertEquals(setOf("vieille-du-mac", "recente-ici"), mac.notes.keys)
        assertEquals(listOf("vieille-ici", "recente-ici"), local.notes.map { it.uuid })
        assertTrue(local.removedAttachments.isEmpty())
    }

    /** w1-s1 : une note sécurisée dont le texte n'est pas chiffré ne part jamais au Mac. */
    @Test fun unsealedVaultTextNeverLeavesForTheMac() = runBlocking {
        val (mac, paired) = pairedMac()
        val local = FakeNotes(listOf(
            localNote(1, "coffre-clair", "vault: Banque\ncode 1234"),
            localNote(2, "coffre-titre", "vault: Idées"),
            localNote(3, "normale", "courses")
        ))
        val report = LanSyncEngine(local) { 1_800_000_100_000 }.sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey))
        assertEquals(1, report.withheld)
        assertEquals(2, report.pushed)
        assertEquals(setOf("coffre-titre", "normale"), mac.notes.keys)
        assertFalse(mac.paths.any { it.contains("coffre-clair") })
    }

    // ---- Messages et appairage (lan-sync-7, 11, 12, 13) ----

    /** lan-sync-11 : le trousseau du Mac refuse les clés (503 storage) : le message le dit, pas « injoignable ». */
    @Test fun aMacWhoseKeychainRefusesTheKeysIsNamed() = runBlocking {
        val (mac, paired) = pairedMac()
        val refusing = Tampering(mac) { path, response ->
            if (path == "/v2/session") LanHttpResponse(503, JSONObject().put("error", "storage").toString().toByteArray()) else response
        }
        val seen = LanSearchReport().apply { found = true }
        val error = assertThrows(LanSyncException::class.java) {
            runBlocking { LanSyncClient(refusing).channel(peer, deviceId, paired.pairKey).open() }
        }
        seen.record(error)
        assertEquals(LanSyncCoordinator.State.Failed(LanSyncCoordinator.MAC_KEYCHAIN_LOCKED), seen.failure())
        assertTrue(LanSyncCoordinator.MAC_KEYCHAIN_LOCKED.contains("trousseau"))
    }

    /** lan-sync-11 : seul un autre Mac AlphaNote est annoncé : on le dit, au lieu de « introuvable ». */
    @Test fun anotherMacOnTheWiFiIsNamed() {
        val seen = LanSearchReport().apply { otherMac = true }
        assertEquals(LanSyncCoordinator.State.Failed(LanSyncCoordinator.OTHER_MAC), seen.failure())
        assertEquals(LanSyncCoordinator.State.NotFound, LanSearchReport().failure())
        val unreachable = LanSearchReport().apply { found = true; record(java.io.IOException("refusé")) }
        assertEquals(LanSyncCoordinator.State.Failed("Mac injoignable sur le réseau."), unreachable.failure())
    }

    /** lan-sync-12 : la demande d'appairage est partie et le Mac n'a pas répondu à temps (dialogue du trousseau). */
    @Test fun aPairingAnsweredTooLateSaysSo() {
        val mac = FakeMac().apply { activeCode = code }
        val slow = object : LanTransport {
            override suspend fun post(peer: LanPeer, path: String, body: ByteArray, contentType: String, maxResponseBytes: Int): LanHttpResponse {
                mac.post(peer, path, body, contentType, maxResponseBytes) // le Mac l'a reçue…
                throw java.io.InterruptedIOException("timeout")           // … la réponse n'arrive pas à temps
            }
        }
        val attempts = LanPairingReport().apply { found = true }
        val error = assertThrows(java.io.InterruptedIOException::class.java) {
            runBlocking { LanSyncClient(slow).pair(peer, code, deviceId, "Pixel") }
        }
        attempts.record(error)
        assertEquals(LanSyncCoordinator.MAC_TOO_SLOW, attempts.failureMessage())
        // La recherche s'est arrêtée pendant l'attente : même message.
        assertEquals(LanSyncCoordinator.MAC_TOO_SLOW, LanPairingReport().apply { found = true; waiting = true }.failureMessage())
        // Le Mac ne répond pas du tout (connexion impossible) : message réseau.
        val unreachable = LanPairingReport().apply { found = true; record(java.net.SocketTimeoutException("failed to connect to /192.0.2.10")) }
        assertEquals("Mac injoignable sur le réseau.", unreachable.failureMessage())
    }

    /**
     * lan-sync-7 : un second toucher pendant l'appairage n'envoie pas le code
     * une seconde fois (le Mac le refusait : « Code refusé » s'affichait sous
     * « Appairé avec… ») ; une fois appairé, plus de demande du tout.
     */
    @Test fun aSecondTapDuringPairingSendsNothing() = runBlocking {
        val mac = FakeMac().apply { activeCode = code }
        val gate = LanPairingGate()
        var paired = false
        val started = kotlinx.coroutines.CompletableDeferred<Unit>()
        val release = kotlinx.coroutines.CompletableDeferred<Unit>()
        suspend fun pairOnce(): String {
            val result = LanSyncClient(mac).pair(peer, code, deviceId, "Pixel")
            paired = true
            return "Appairé avec ${result.serverName}."
        }
        val first = async {
            gate.run({ paired }) {
                started.complete(Unit)
                release.await()
                pairOnce()
            }
        }
        started.await()
        assertTrue(gate.active.value)
        assertNull("second toucher ignoré", gate.run({ paired }) { pairOnce() })
        release.complete(Unit)
        assertEquals("Appairé avec Mac de test.", first.await())
        assertFalse(gate.active.value)
        assertNull("déjà appairé", gate.run({ paired }) { pairOnce() })
        assertEquals(1, mac.paths.count { it == "/v2/pair" })
    }

    /**
     * lan-sync-13 : une résolution à la fois (jusqu'à Android 13, une seconde
     * échoue aussitôt), et une résolution échouée est réessayée.
     */
    @Test fun servicesAreResolvedOneAtATimeAndRetried() {
        val queue = LanResolveQueue<String>(maxAttempts = 2)
        assertEquals("bureau", queue.found("bureau"))
        assertNull("une résolution est en cours", queue.found("portable"))
        // Celle du bureau échoue (FAILURE_ALREADY_ACTIVE, par exemple) : réessayée après le portable.
        assertTrue(queue.failed())
        assertEquals("portable", queue.next())
        assertNull(queue.next())
        assertEquals("bureau", queue.resolved())
        // Second échec du bureau : abandonné.
        assertFalse(queue.failed())
        assertNull(queue.next())
    }

    /** Une suppression reçue du Mac efface les pièces jointes de la note sur ce téléphone (finding nextcloud-sync-16). */
    @Test fun aDeletionReceivedRemovesTheAttachments() = runBlocking {
        val (mac, paired) = pairedMac()
        mac.notes["memo"] = cloudNote("memo", "mémo vocal", updatedAt = 1_800_000_060_000).copy(isDeleted = true, deletedAt = 1_800_000_060_000)
        val local = FakeNotes(listOf(localNote(1, "memo", "mémo vocal")))
        LanSyncEngine(local) { 1_800_000_100_000 }.sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey))
        assertTrue(local.notes.single().isDeleted)
        assertEquals(listOf("memo"), local.removedAttachments)
    }

    /** Supprimée sur le Mac pendant l'envoi : la suppression revient, les pièces jointes partent d'ici aussi. */
    @Test fun aDeletionAnsweredByTheMacRemovesTheAttachments() = runBlocking {
        val (mac, paired) = pairedMac()
        mac.notes["memo"] = cloudNote("memo", "mémo vocal", updatedAt = 1_800_000_000_000)
        val local = FakeNotes(listOf(localNote(1, "memo", "mémo vocal, complété", updatedAt = 1_800_000_060_000)))
        mac.beforePut["memo"] = {
            mac.notes["memo"] = cloudNote("memo", "mémo vocal", updatedAt = 1_800_000_090_000).copy(isDeleted = true, deletedAt = 1_800_000_090_000)
        }
        LanSyncEngine(local) { 1_800_000_100_000 }.sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey))
        assertTrue(local.notes.single().isDeleted)
        assertEquals(listOf("memo"), local.removedAttachments)
    }

    @Test fun unreadableNoteListStopsThePass() {
        val (mac, paired) = pairedMac()
        mac.rawNoteList = "pas une liste"
        assertThrows(LanSyncException::class.java) {
            runBlocking { LanSyncEngine(FakeNotes()).sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey)) }
        }
    }

    // ---- Étagères face à un Mac en 0.7.0 (Lot E) ----

    /**
     * Un Mac resté en 0.7.0 ne garde pas les étagères : ses copies n'ont jamais
     * les clés. Le téléphone ne lui renvoie pas ses notes rangées à chaque passe
     * (toutes les 2 min) : seul un texte plus récent part, une fois.
     */
    @Test fun aLegacyMacIsNotFloodedWithShelvedNotes() = runBlocking {
        val (mac, paired) = pairedMac()
        mac.legacy070 = true
        val t = 1_800_000_000_000
        // Rangée ici, même texte des deux côtés.
        mac.notes["rangee"] = cloudNote("rangee", "Tarte", updatedAt = t, device = deviceId)
        // Migrée ici (ligne retirée, + 1 ms) ; le Mac a encore la ligne.
        mac.notes["migree"] = cloudNote("migree", "Facture\nthème : Argent & papiers", updatedAt = t, device = deviceId)
        val local = FakeNotes(listOf(
            localNote(1, "rangee", "Tarte", updatedAt = t).copy(shelf = "Cuisine", shelfUpdatedAt = t + 5),
            localNote(2, "migree", "Facture", updatedAt = t + 1).copy(shelf = "Argent & papiers", shelfUpdatedAt = t)
        ))

        val first = LanSyncEngine(local) { t + 100_000 }.sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey))
        assertEquals("seule la note dont le texte a changé part", 1, first.pushed)
        assertEquals("Facture", mac.notes["migree"]?.content)
        for (pass in 2..4) {
            val again = LanSyncEngine(local) { t + pass * 120_000L }.sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey))
            assertEquals("passe $pass", LanSyncEngine.Report(applied = 0, pushed = 0, refused = 0), again)
        }
        assertEquals(1, mac.putCount)
        // Les étagères d'ici restent : une copie sans les clés n'a pas d'avis.
        assertEquals("Cuisine", local.notes.single { it.uuid == "rangee" }.shelfName)
        assertEquals("Argent & papiers", local.notes.single { it.uuid == "migree" }.shelfName)
    }

    /** Une ligne « thème : » écrite sur le Mac en 0.7.0 devient l'étagère ici, puis le texte sans elle repart une fois. */
    @Test fun aThemeLineWrittenOnALegacyMacIsAbsorbed() = runBlocking {
        val (mac, paired) = pairedMac()
        mac.legacy070 = true
        val t = 1_800_000_000_000
        mac.notes["n"] = cloudNote("n", "Tarte\nthème : Desserts", updatedAt = t + 60_000)
        val local = FakeNotes(listOf(localNote(1, "n", "Tarte", updatedAt = t).copy(shelf = "Cuisine", shelfUpdatedAt = t)))

        LanSyncEngine(local) { t + 100_000 }.sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey))
        val here = local.notes.single()
        assertEquals("Tarte", here.content)
        assertEquals("Desserts", here.shelfName)
        assertEquals(t + 60_000, here.shelfUpdatedAt)
        assertEquals(t + 60_001, here.updatedAt)
        assertEquals("mac", here.lastModifiedByDeviceId)
        assertEquals("Tarte", mac.notes["n"]?.content)
        val again = LanSyncEngine(local) { t + 300_000 }.sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey))
        assertEquals(LanSyncEngine.Report(applied = 0, pushed = 0, refused = 0), again)
    }

    /** Un Mac à jour reçoit l'étagère seule (sans changement de texte), une fois. */
    @Test fun aCurrentMacReceivesAShelfChangeOnce() = runBlocking {
        val (mac, paired) = pairedMac()
        val t = 1_800_000_000_000
        mac.notes["n"] = cloudNote("n", "Tarte", updatedAt = t, device = deviceId).copy(shelf = be.cobaltfilms.alphanote.domain.ShelfState.NEVER)
        val local = FakeNotes(listOf(localNote(1, "n", "Tarte", updatedAt = t).copy(shelf = "Cuisine", shelfUpdatedAt = t + 9)))
        assertEquals(1, LanSyncEngine(local) { t + 100_000 }.sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey)).pushed)
        assertEquals("Cuisine", mac.notes["n"]?.shelf?.name)
        assertEquals(t, mac.notes["n"]?.updatedAt)
        assertEquals(0, LanSyncEngine(local) { t + 200_000 }.sync(LanSyncClient(mac).channel(peer, deviceId, paired.pairKey)).pushed)
    }
}
