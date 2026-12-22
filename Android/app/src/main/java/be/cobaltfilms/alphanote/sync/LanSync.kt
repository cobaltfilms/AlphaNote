package be.cobaltfilms.alphanote.sync

import android.content.Context
import android.content.SharedPreferences
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import be.cobaltfilms.alphanote.data.NoteRepository
import be.cobaltfilms.alphanote.domain.NoteIdentifier
import be.cobaltfilms.alphanote.services.DeviceIdentity
import be.cobaltfilms.alphanote.services.PasswordSlot
import be.cobaltfilms.alphanote.services.SecurePasswordStore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.mapNotNull
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.util.concurrent.atomic.AtomicBoolean
import okhttp3.Call
import okhttp3.Callback
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import kotlin.coroutines.resumeWithException
import org.json.JSONException
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InterruptedIOException
import java.security.GeneralSecurityException
import java.security.KeyPair
import java.security.PrivateKey
import java.util.concurrent.TimeUnit

/**
 * Synchro directe avec le Mac sur le réseau local — protocole version 2 (chiffré).
 *
 * Le Mac s'annonce en Bonjour ; ce fichier est le côté téléphone : découverte,
 * appairage, sessions, échange des notes. Protocole, modèle de menace et
 * limites : docs/SYNC-LAN.md. Cryptographie : LanCrypto.kt.
 *
 * Ce que le téléphone garantit :
 *  · il n'envoie jamais une note, ni un secret rejouable, en clair ;
 *  · il ne parle qu'au Mac qui prouve connaître la clé d'appairage : un appareil
 *    qui annonce le même nom sur le Wi-Fi n'obtient rien de lisible ;
 *  · il vérifie chaque réponse (authenticité, et qu'elle répond bien à sa requête).
 */
const val LAN_SERVICE_TYPE = "_alphanote._tcp."

/** Un service `_alphanote._tcp` trouvé sur le Wi-Fi. Rien ici n'est digne de confiance. */
data class LanPeer(
    val name: String,
    val host: String,
    val port: Int,
    /** Identifiant annoncé par le Mac (enregistrement TXT `id`) ; public, non authentifié. */
    val serverId: String? = null,
    /** Version de protocole annoncée (TXT `v`) ; null : Mac d'avant le protocole 2. */
    val protocol: Int? = null
) {
    val baseUrl: String get() = if (host.contains(':')) "http://[$host]:$port" else "http://$host:$port"
}

/** Le Mac a répondu par une erreur HTTP ([code] : le champ `error` de sa réponse). */
class LanSyncException(val status: Int, val code: String) : Exception("HTTP $status ($code)")

class LanHttpResponse(val status: Int, val body: ByteArray)

/** Le transport HTTP, abstrait pour les tests. */
interface LanTransport {
    /** POST d'un corps ; la lecture de la réponse s'arrête à [maxResponseBytes]. */
    suspend fun post(peer: LanPeer, path: String, body: ByteArray, contentType: String, maxResponseBytes: Int): LanHttpResponse
}

/** La réponse dépasse ce que le téléphone accepte de lire. */
class LanResponseTooLargeException : IOException("Réponse trop volumineuse.")

/**
 * Le transport réel. Tout ce qu'il lit vient d'un appareil qui n'est pas
 * encore authentifié (ou d'un intermédiaire) : chaque échange est borné en
 * durée et en taille, et s'interrompt dès que la passe est annulée.
 */
class OkHttpLanTransport(
    /** Durée totale d'un échange d'appairage ou d'ouverture de session. */
    handshakeTimeoutMs: Long = 8_000,
    /** Durée totale d'une requête de notes (la liste complète peut être longue). */
    callTimeoutMs: Long = 60_000
) : LanTransport {
    private val http: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(4, TimeUnit.SECONDS)
        .readTimeout(15, TimeUnit.SECONDS)
        .writeTimeout(15, TimeUnit.SECONDS)
        // Durée totale : un appareil qui répond octet par octet ne retient pas la synchro.
        .callTimeout(callTimeoutMs, TimeUnit.MILLISECONDS)
        // Jamais de redirection, de proxy ni de nouvel essai silencieux : la
        // requête part une fois, vers l'adresse trouvée sur le Wi-Fi.
        .followRedirects(false)
        .followSslRedirects(false)
        .proxy(java.net.Proxy.NO_PROXY)
        .retryOnConnectionFailure(false)
        .build()
    private val handshakeHttp: OkHttpClient = http.newBuilder().callTimeout(handshakeTimeoutMs, TimeUnit.MILLISECONDS).build()

    override suspend fun post(peer: LanPeer, path: String, body: ByteArray, contentType: String, maxResponseBytes: Int): LanHttpResponse {
        val request = Request.Builder().url(peer.baseUrl + path).post(body.toRequestBody(contentType.toMediaType())).build()
        val client = if (maxResponseBytes <= LanSyncClient.MAX_HANDSHAKE_RESPONSE) handshakeHttp else http
        return suspendCancellableCoroutine { continuation ->
            val call = client.newCall(request)
            // Passe annulée (délai de recherche, app fermée) : l'échange s'arrête tout de suite.
            continuation.invokeOnCancellation { call.cancel() }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (continuation.isActive) continuation.resumeWithException(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    val result = runCatching {
                        response.use { LanHttpResponse(it.code, readBounded(it, maxResponseBytes)) }
                    }
                    if (continuation.isActive) continuation.resumeWith(result)
                }
            })
        }
    }

    /** Lit le corps sans jamais garder plus que [limit] octets. */
    private fun readBounded(response: Response, limit: Int): ByteArray {
        val body = response.body ?: return ByteArray(0)
        val announced = body.contentLength()
        if (announced > limit) throw LanResponseTooLargeException()
        val stream = body.byteStream()
        // Longueur annoncée : un seul tableau, pas de recopie.
        if (announced >= 0) {
            val exact = ByteArray(announced.toInt())
            var read = 0
            while (read < exact.size) {
                val count = stream.read(exact, read, exact.size - read)
                if (count < 0) throw IOException("Réponse tronquée.")
                read += count
            }
            return exact
        }
        val out = ByteArrayOutputStream()
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val read = stream.read(buffer)
            if (read < 0) break
            if (out.size() + read > limit) throw LanResponseTooLargeException()
            out.write(buffer, 0, read)
        }
        return out.toByteArray()
    }
}

// ---- Protocole, côté téléphone (pur : pas de réseau ici) ----

/** Ce que le téléphone garde d'un appairage : l'identité du Mac et la clé partagée. */
class LanPairedMac(val serverId: String, val serverName: String, val pairKey: ByteArray)

class LanReply(val status: Int, val body: ByteArray)

/**
 * Une session ouverte avec le Mac : deux clés (une par sens) et un compteur
 * qui ne fait que croître. Une session par passe de synchro.
 */
class LanSession(val id: ByteArray, private val keys: LanSessionKeys) {
    var counter = 0L
        private set

    val exhausted: Boolean get() = counter >= LanProtocol.MAX_COUNTER

    /** Chiffre la requête suivante ; rend son compteur et le corps à envoyer. */
    fun seal(method: String, path: String, body: ByteArray): Pair<Long, ByteArray> {
        check(!exhausted) { "session épuisée" }
        counter += 1
        val sealed = LanCrypto.seal(LanCrypto.encodeRequest(method, path, body), keys.clientToServer, counter, LanCrypto.requestAad(id, counter))
        return counter to sealed
    }

    /**
     * Déchiffre la réponse à la requête [counter].
     * @throws LanAuthenticationException si elle n'est pas authentique, ou répond à une autre requête.
     */
    fun open(counter: Long, sealed: ByteArray): LanReply {
        val plain = LanCrypto.open(sealed, keys.serverToClient, counter, LanCrypto.responseAad(id, counter))
        val (status, body) = LanCrypto.decodeResponse(plain) ?: throw LanAuthenticationException("réponse illisible")
        return LanReply(status, body)
    }
}

object LanHandshake {
    const val MAX_DEVICE_NAME_LENGTH = 100

    class PairRequest internal constructor(
        val body: String,
        internal val transcript: ByteArray,
        internal val codeKey: ByteArray,
        internal val privateKey: PrivateKey
    )

    class SessionRequest internal constructor(
        val body: String,
        internal val transcript: ByteArray,
        internal val privateKey: PrivateKey
    )

    /** Nom d'appareil acceptable par le Mac : 1 à 100 caractères, sans caractère de contrôle. */
    fun deviceName(model: String?): String {
        val cleaned = model.orEmpty().filter { it.code >= 0x20 && it.code !in 0x7F..0x9F }.trim()
        val bounded = cleaned.take(MAX_DEVICE_NAME_LENGTH).trim()
        return bounded.ifEmpty { "Téléphone" }
    }

    /**
     * Demande d'appairage. Le code n'y figure pas : seulement une étiquette
     * calculée avec lui, qui lie aussi la clé éphémère du téléphone.
     * [code] est la forme canonique (16 caractères) rendue par [LanPairingCode.normalize].
     */
    fun pairRequest(
        code: String,
        deviceId: String,
        deviceName: String,
        keyPair: KeyPair = LanCrypto.generateKeyPair(),
        nonce: ByteArray = LanCrypto.randomBytes(LanProtocol.NONCE_LENGTH)
    ): PairRequest {
        val clientKey = LanCrypto.encodePublicKey(keyPair.public)
        val codeKey = LanCrypto.codeKey(code)
        val transcript = LanCrypto.pairTranscript(deviceId, deviceName, clientKey, nonce)
        val body = JSONObject()
            .put("v", LanProtocol.VERSION)
            .put("deviceId", deviceId)
            .put("deviceName", deviceName)
            .put("clientKey", LanCrypto.base64(clientKey))
            .put("clientNonce", LanCrypto.base64(nonce))
            .put("tag", LanCrypto.base64(LanCrypto.hmac(LanCrypto.pairRequestTagKey(codeKey), transcript)))
            .toString()
        return PairRequest(body, transcript, codeKey, keyPair.private)
    }

    /**
     * Vérifie la réponse du Mac : son étiquette prouve qu'il connaît le code
     * et le secret ECDH. Sans cette preuve, rien n'est enregistré.
     * @throws LanAuthenticationException si la réponse n'est pas celle du Mac qui affiche le code.
     */
    fun completePairing(request: PairRequest, responseBody: String): LanPairedMac {
        try {
            val json = JSONObject(responseBody)
            val serverKey = LanCrypto.fromBase64(json.getString("serverKey"), LanProtocol.PUBLIC_KEY_LENGTH)
            val serverNonce = LanCrypto.fromBase64(json.getString("serverNonce"), LanProtocol.NONCE_LENGTH)
            val tag = LanCrypto.fromBase64(json.getString("tag"), LanProtocol.TAG_LENGTH)
            val serverId = json.getString("serverId")
            val serverName = json.getString("serverName")
            if (serverKey == null || serverNonce == null || tag == null ||
                LanCrypto.fromHex(serverId)?.size != 16 || serverName.length > 400
            ) throw LanAuthenticationException("réponse d'appairage invalide")

            val accept = LanCrypto.pairAcceptTranscript(request.transcript, serverKey, serverNonce, serverId, serverName)
            val secret = LanCrypto.sharedSecret(request.privateKey, serverKey)
            val (pairKey, confirmKey) = LanCrypto.pairKeys(secret, request.codeKey, accept)
            if (!LanCrypto.isValidTag(tag, confirmKey, accept)) throw LanAuthenticationException("le Mac n'a pas prouvé qu'il connaît le code")
            return LanPairedMac(serverId, serverName, pairKey)
        } catch (error: JSONException) {
            throw LanAuthenticationException("réponse d'appairage invalide")
        } catch (error: LanAuthenticationException) {
            throw error
        } catch (error: GeneralSecurityException) {
            throw LanAuthenticationException("réponse d'appairage invalide")
        }
    }

    /** Ouverture de session : clé éphémère du téléphone, authentifiée par la clé d'appairage. */
    fun sessionRequest(
        deviceId: String,
        pairKey: ByteArray,
        keyPair: KeyPair = LanCrypto.generateKeyPair(),
        nonce: ByteArray = LanCrypto.randomBytes(LanProtocol.NONCE_LENGTH)
    ): SessionRequest {
        val clientKey = LanCrypto.encodePublicKey(keyPair.public)
        val transcript = LanCrypto.sessionTranscript(deviceId, clientKey, nonce)
        val body = JSONObject()
            .put("v", LanProtocol.VERSION)
            .put("deviceId", deviceId)
            .put("clientKey", LanCrypto.base64(clientKey))
            .put("clientNonce", LanCrypto.base64(nonce))
            .put("tag", LanCrypto.base64(LanCrypto.hmac(LanCrypto.sessionHelloTagKey(pairKey), transcript)))
            .toString()
        return SessionRequest(body, transcript, keyPair.private)
    }

    /**
     * Vérifie que le Mac connaît la clé d'appairage (donc que c'est bien le Mac
     * appairé) avant qu'une seule note ne parte.
     * @throws LanAuthenticationException sinon.
     */
    fun completeSession(request: SessionRequest, pairKey: ByteArray, responseBody: String): LanSession {
        try {
            val json = JSONObject(responseBody)
            val serverKey = LanCrypto.fromBase64(json.getString("serverKey"), LanProtocol.PUBLIC_KEY_LENGTH)
            val tag = LanCrypto.fromBase64(json.getString("tag"), LanProtocol.TAG_LENGTH)
            val sessionId = LanCrypto.fromHex(json.getString("sessionId"))
            if (serverKey == null || tag == null || sessionId?.size != LanProtocol.SESSION_ID_LENGTH) {
                throw LanAuthenticationException("réponse de session invalide")
            }
            val accept = LanCrypto.sessionAcceptTranscript(request.transcript, serverKey, sessionId)
            val keys = LanCrypto.sessionKeys(LanCrypto.sharedSecret(request.privateKey, serverKey), pairKey, accept)
            if (!LanCrypto.isValidTag(tag, keys.confirm, accept)) throw LanAuthenticationException("ce n'est pas le Mac appairé")
            return LanSession(sessionId, keys)
        } catch (error: JSONException) {
            throw LanAuthenticationException("réponse de session invalide")
        } catch (error: LanAuthenticationException) {
            throw error
        } catch (error: GeneralSecurityException) {
            throw LanAuthenticationException("réponse de session invalide")
        }
    }
}

/** Les échanges avec le Mac, au-dessus d'un [LanTransport]. */
class LanSyncClient(private val transport: LanTransport = OkHttpLanTransport()) {

    /**
     * Appaire avec [peer] s'il affiche [code] (forme canonique).
     * @throws LanSyncException s'il refuse (403 : pas ce code, ou plus valable ;
     *   503 « storage » : son trousseau n'a pas enregistré la clé)
     * @throws LanAuthenticationException s'il accepte sans prouver qu'il connaît le code
     */
    suspend fun pair(peer: LanPeer, code: String, deviceId: String, deviceName: String): LanPairedMac {
        val request = LanHandshake.pairRequest(code, deviceId, deviceName)
        val response = transport.post(peer, "/v2/pair", request.body.toByteArray(Charsets.UTF_8), JSON, MAX_HANDSHAKE_RESPONSE)
        if (response.status != 200) throw LanSyncException(response.status, errorCode(response))
        return LanHandshake.completePairing(request, String(response.body, Charsets.UTF_8))
    }

    suspend fun openSession(peer: LanPeer, deviceId: String, pairKey: ByteArray): LanSession {
        val request = LanHandshake.sessionRequest(deviceId, pairKey)
        val response = transport.post(peer, "/v2/session", request.body.toByteArray(Charsets.UTF_8), JSON, MAX_HANDSHAKE_RESPONSE)
        if (response.status != 200) throw LanSyncException(response.status, errorCode(response))
        return LanHandshake.completeSession(request, pairKey, String(response.body, Charsets.UTF_8))
    }

    fun channel(peer: LanPeer, deviceId: String, pairKey: ByteArray): LanChannel = LanChannel(this, transport, peer, deviceId, pairKey)

    companion object {
        const val JSON = "application/json; charset=utf-8"
        const val BINARY = "application/octet-stream"
        const val MAX_HANDSHAKE_RESPONSE = 16 * 1024
        /**
         * Toutes les notes en une réponse : large, mais borné. La réponse est
         * lue en entier avant de pouvoir être authentifiée ; un intermédiaire
         * ne doit pas pouvoir faire réserver au téléphone plus que cela.
         */
        const val MAX_CALL_RESPONSE = 16 * 1024 * 1024

        fun errorCode(response: LanHttpResponse): String =
            runCatching { JSONObject(String(response.body, Charsets.UTF_8)).optString("error") }.getOrNull().orEmpty()
    }
}

/**
 * Le canal chiffré vers le Mac appairé, pour une passe de synchro : ouvre une
 * session au premier besoin, et en rouvre une (une seule fois par requête) si
 * le Mac ne la connaît plus.
 */
class LanChannel internal constructor(
    private val client: LanSyncClient,
    private val transport: LanTransport,
    val peer: LanPeer,
    private val deviceId: String,
    private val pairKey: ByteArray
) {
    private var session: LanSession? = null

    /** Ouvre la session maintenant : c'est ce qui authentifie le Mac. */
    suspend fun open() {
        session = client.openSession(peer, deviceId, pairKey)
    }

    suspend fun request(method: String, path: String, body: ByteArray = ByteArray(0)): LanReply {
        for (attempt in 0..1) {
            val current = session?.takeUnless { it.exhausted } ?: client.openSession(peer, deviceId, pairKey).also { session = it }
            val (counter, sealed) = current.seal(method, path, body)
            val response = transport.post(peer, "/v2/call/${LanCrypto.hex(current.id)}/$counter", sealed, LanSyncClient.BINARY, LanSyncClient.MAX_CALL_RESPONSE)
            if (response.status == 401 && attempt == 0) {
                // Session inconnue du Mac (expirée, Mac relancé) : une nouvelle, une fois.
                session = null
                continue
            }
            if (response.status != 200) throw LanSyncException(response.status, LanSyncClient.errorCode(response))
            return current.open(counter, response.body)
        }
        throw LanSyncException(401, "session")
    }

    /** Toutes les notes du Mac ; celles dont l'UUID n'est pas un identifiant sont ignorées. */
    suspend fun fetchNotes(): List<CloudNoteDto> {
        val reply = request("GET", "/notes")
        if (reply.status != 200) throw LanSyncException(reply.status, "notes")
        return try {
            CloudJsonCoder.decodeNotes(String(reply.body, Charsets.UTF_8))
        } catch (error: JSONException) {
            throw LanSyncException(reply.status, "notes")
        }
    }

    /**
     * Envoie la note ; le Mac répond avec la version qui fait autorité.
     * Null : le Mac refuse cette note (invalide ou trop lourde), ou n'a pas pu
     * l'enregistrer (503) — les autres passent.
     */
    suspend fun pushNote(dto: CloudNoteDto): CloudNoteDto? {
        val body = CloudJsonCoder.encodeNote(dto).toByteArray(Charsets.UTF_8)
        if (body.size > MAX_NOTE_BYTES) return null
        val reply = try {
            request("PUT", "/notes/${dto.uuid}", body)
        } catch (error: LanSyncException) {
            if (error.status == 413) return null
            throw error
        }
        return when (reply.status) {
            200 -> try {
                CloudJsonCoder.decodeNote(String(reply.body, Charsets.UTF_8), expectedUuid = dto.uuid)
            } catch (error: JSONException) {
                throw LanSyncException(200, "note")
            } catch (error: InvalidNoteIdentifierException) {
                throw LanSyncException(200, "note")
            }
            400, 413, 503 -> null
            else -> throw LanSyncException(reply.status, "note")
        }
    }

    companion object {
        /** Même borne que le Mac (`LANHTTP.maxNoteBytes`). */
        const val MAX_NOTE_BYTES = 5 * 1024 * 1024
    }
}

/**
 * Une passe de synchro : fusion avec la même politique que Nextcloud (SyncMergePolicy),
 * puis envoi des notes locales qui doivent partir. Les suppressions de plus de
 * 30 jours ne sont plus échangées (l'autre côté les a peut-être purgées : les
 * renvoyer les ferait revenir à chaque passe). Elles ne sont pas purgées ici :
 * comme sur le Mac, seule la synchro Nextcloud les purge, après avoir retiré
 * leur fichier du serveur (purgée avant, la ligne ne retirait jamais le
 * fichier, et la note revenait de Nextcloud).
 */
class LanSyncEngine(
    private val notes: SyncNoteSource,
    private val clock: () -> Long = System::currentTimeMillis
) {
    data class Report(
        val applied: Int,
        val pushed: Int,
        val refused: Int = 0,
        /** Notes sécurisées dont le texte n'est pas chiffré : gardées ici, jamais envoyées. */
        val withheld: Int = 0
    )

    suspend fun sync(channel: LanChannel): Report {
        val now = clock()
        val cutoff = now - SyncMergePolicy.TOMBSTONE_RETENTION_MS
        val remote = channel.fetchNotes().associateBy { it.uuid }

        val localUuids = notes.getAllIncludingDeleted().mapTo(mutableSetOf()) { it.uuid }
        var applied = 0
        for ((uuid, incoming) in remote) {
            // Suppression expirée d'une note que ce téléphone n'a pas (ou plus) : rien à garder.
            if (uuid !in localUuids && SyncMergePolicy.isExpiredTombstone(incoming, cutoff)) continue
            // Relue et écrite en une transaction : une modification faite pendant la passe reste.
            val merged = notes.mergeFromSync(incoming, now) ?: continue
            if (merged.written) applied++
            if (merged.deletedHere) notes.removeAttachments(uuid)
        }

        // Relecture après fusion : ce qui vient d'arriver ne doit pas repartir.
        var pushed = 0
        var refused = 0
        var withheld = 0
        for (note in notes.getAllIncludingDeleted()) {
            if (!NoteIdentifier.isValidUuid(note.uuid)) continue // jamais dans un chemin de requête
            val local = CloudNoteDto.fromNote(note)
            val remoteCopy = remote[note.uuid]
            if (remoteCopy == null && SyncMergePolicy.isExpiredTombstone(local, cutoff)) continue
            // Un Mac en 0.7.0 (copie sans les clés d'étagère) ne reçoit pas les
            // étagères : sinon chaque passe lui renverrait toutes les notes rangées.
            if (!SyncMergePolicy.shouldUploadLocal(local, remoteCopy, SyncMergePolicy.ShelfUploadPolicy.LAN)) continue
            // Filet de sécurité : une note sécurisée dont le texte n'est pas
            // chiffré ne quitte jamais ce téléphone, quel que soit le chemin qui l'a écrite.
            if (local.exposesVaultText) { withheld++; continue }
            val winner = channel.pushNote(local)
            if (winner == null) { refused++; continue }
            // Supprimée sur le Mac entre-temps : ses pièces jointes ne restent pas ici.
            if (winner != local && notes.mergeFromSync(winner, now)?.deletedHere == true) notes.removeAttachments(note.uuid)
            notes.markLastSynced(note.uuid, now)
            pushed++
        }
        return Report(applied, pushed, refused, withheld)
    }
}

/**
 * Quand lancer une passe Wi-Fi. Une demande remplace celle qui attend encore
 * son délai (les frappes se regroupent), mais n'interrompt jamais une passe en
 * cours : elle en programme une autre juste après — une seule, même si
 * plusieurs demandes arrivent pendant ce temps (minuteur de 2 min, frappes).
 */
internal class LanPassScheduler(private val pass: suspend () -> Unit) {
    private val mutex = Mutex()
    private val queued = AtomicBoolean(false)
    private var waiting: Job? = null

    fun request(scope: CoroutineScope, delayMs: Long) {
        waiting?.cancel()
        waiting = scope.launch {
            delay(delayMs)
            // Lancée à part : une demande suivante n'annule que l'attente, jamais la passe.
            if (queued.compareAndSet(false, true)) scope.launch { run(fromQueue = true) }
        }
    }

    /** Une passe maintenant (après celle en cours, s'il y en a une). */
    suspend fun runNow() = run(fromQueue = false)

    /** Hors passe (appairage) : attend la passe en cours. */
    suspend fun <T> exclusive(block: suspend () -> T): T = mutex.withLock { block() }

    private suspend fun run(fromQueue: Boolean) = mutex.withLock {
        if (fromQueue) queued.set(false)
        pass()
    }
}

// ---- Stockage et découverte (Android) ----

/**
 * Activation, Mac appairé et clé d'appairage (stockée chiffrée, emplacement
 * « lan2 » de [SecurePasswordStore]).
 */
class LanSyncStore internal constructor(
    private val prefs: SharedPreferences,
    private val keys: PasswordSlot,
    /** Emplacement de l'ancien jeton (protocole 1), effacé par [revokeLegacyPairing]. */
    private val legacyKeys: PasswordSlot
) {
    constructor(context: Context) : this(
        context.applicationContext.getSharedPreferences("alphanote_lan_sync", Context.MODE_PRIVATE),
        SecurePasswordStore(context, slot = "lan2"),
        SecurePasswordStore(context, slot = "lan")
    )

    var enabled: Boolean
        get() = prefs.getBoolean(KEY_ENABLED, false)
        set(value) { prefs.edit().putBoolean(KEY_ENABLED, value).apply() }

    val pairedName: String? get() = prefs.getString(KEY_PAIRED_NAME, null)

    /** Le Mac appairé, ou null (pas d'appairage, ou clé illisible). */
    fun pairing(): LanPairedMac? {
        val name = pairedName ?: return null
        val serverId = prefs.getString(KEY_SERVER_ID, null) ?: return null
        val key = keys.readPassword()?.let { LanCrypto.fromBase64(it, LanProtocol.KEY_LENGTH) } ?: return null
        return LanPairedMac(serverId, name, key)
    }

    val isPaired: Boolean get() = pairedName != null

    /**
     * Enregistre l'appairage : la clé d'abord, puis le Mac. Si le stockage
     * sécurisé refuse la clé (Keystore indisponible), rien n'est enregistré,
     * le téléphone ne se dit pas appairé, et le résultat est false.
     */
    fun savePairing(mac: LanPairedMac): Boolean {
        if (!keys.savePassword(LanCrypto.base64(mac.pairKey))) return false
        prefs.edit()
            .putString(KEY_PAIRED_NAME, displayName(mac.serverName))
            .putString(KEY_SERVER_ID, mac.serverId)
            .remove(KEY_NEEDS_REPAIRING)
            .remove(KEY_REPAIRING_NOTICE)
            .apply()
        return true
    }

    fun forget() {
        prefs.edit().remove(KEY_PAIRED_NAME).remove(KEY_SERVER_ID).apply()
        keys.clearPassword()
    }

    /** La clé d'appairage est-elle gardée par le Keystore d'Android (pas de copie en clair héritée) ? */
    val keyIsHardwareProtected: Boolean get() = !keys.isUsingFallback()

    /**
     * Appairage du protocole 1 (jeton envoyé en clair à chaque requête) : il
     * est effacé, le Mac ne l'accepte plus. Vrai s'il y en avait un.
     */
    fun revokeLegacyPairing(): Boolean {
        if (!prefs.contains(LEGACY_PAIRED_NAME)) return false
        legacyKeys.clearPassword()
        prefs.edit().remove(LEGACY_PAIRED_NAME).putBoolean(KEY_NEEDS_REPAIRING, true).putBoolean(KEY_REPAIRING_NOTICE, true).apply()
        return true
    }

    /** Un ancien appairage a été effacé et rien ne l'a encore remplacé. */
    val needsRepairing: Boolean get() = prefs.getBoolean(KEY_NEEDS_REPAIRING, false) && !isPaired

    /**
     * L'avis « appairez de nouveau » reste à montrer une fois dans la liste
     * des notes (les réglages, eux, le disent tant qu'il le faut).
     */
    val repairingNoticePending: Boolean get() = prefs.getBoolean(KEY_REPAIRING_NOTICE, false) && needsRepairing

    fun markRepairingNoticeShown() {
        prefs.edit().remove(KEY_REPAIRING_NOTICE).apply()
    }

    private fun displayName(name: String): String =
        name.filter { it.code >= 0x20 && it.code !in 0x7F..0x9F }.take(100).ifBlank { "Mac" }

    private companion object {
        const val KEY_ENABLED = "enabled"
        const val KEY_PAIRED_NAME = "paired_name_v2"
        const val KEY_SERVER_ID = "server_id_v2"
        const val KEY_NEEDS_REPAIRING = "needs_repairing"
        const val KEY_REPAIRING_NOTICE = "repairing_notice_pending"
        const val LEGACY_PAIRED_NAME = "paired_name"
    }
}

/**
 * File des résolutions de services trouvés sur le Wi-Fi : une à la fois
 * (jusqu'à Android 13, une résolution lancée pendant une autre échoue aussitôt,
 * FAILURE_ALREADY_ACTIVE : avec deux Macs, l'un des deux n'était pas résolu),
 * et une résolution qui échoue est réessayée, [maxAttempts] fois en tout. Pure :
 * la découverte lui dit ce qui arrive, elle dit quoi résoudre ensuite.
 */
internal class LanResolveQueue<T>(private val maxAttempts: Int = 3) {
    private val waiting = ArrayDeque<Pair<T, Int>>()
    private var active: Pair<T, Int>? = null

    /** Un service trouvé : rend celui à résoudre maintenant (null : une résolution est déjà en cours). */
    @Synchronized
    fun found(service: T): T? {
        waiting.addLast(service to 0)
        return next()
    }

    /** Résolution réussie : rend le service suivant à résoudre, s'il y en a un. */
    @Synchronized
    fun resolved(): T? {
        active = null
        return next()
    }

    /**
     * Résolution échouée : le service repart en fin de file tant qu'il lui
     * reste des essais (vrai). La suite se lance par [next], après un court délai.
     */
    @Synchronized
    fun failed(): Boolean {
        val (service, attempts) = active ?: return false
        active = null
        if (attempts + 1 >= maxAttempts) return false
        waiting.addLast(service to attempts + 1)
        return true
    }

    /** Le service à résoudre maintenant ; null si une résolution est en cours ou s'il n'y a rien à faire. */
    @Synchronized
    fun next(): T? {
        if (active != null) return null
        val item = waiting.removeFirstOrNull() ?: return null
        active = item
        return item.first
    }
}

/** Cherche les Macs AlphaNote annoncés sur le Wi-Fi. */
class LanDiscovery(context: Context) {
    private val nsd = context.applicationContext.getSystemService(Context.NSD_SERVICE) as NsdManager

    /** Chaque Mac trouvé est émis une fois résolu (adresse et port). Le flux se ferme à l'annulation. */
    fun discover(): Flow<LanPeer> = callbackFlow {
        val queue = LanResolveQueue<NsdServiceInfo>()

        fun resolve(service: NsdServiceInfo) {
            val listener = object : NsdManager.ResolveListener {
                override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                    queue.failed()
                    // Nouvel essai (ou le service suivant) un peu plus tard, tant que la recherche dure.
                    launch {
                        delay(RESOLVE_RETRY_MS)
                        queue.next()?.let(::resolve)
                    }
                }

                override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
                    serviceInfo.host?.hostAddress?.let { host ->
                        val attributes = runCatching { serviceInfo.attributes }.getOrNull().orEmpty()
                        fun text(key: String): String? = attributes[key]?.let { String(it, Charsets.UTF_8) }?.take(64)
                        trySend(LanPeer(serviceInfo.serviceName, host.substringBefore('%'), serviceInfo.port, text("id"), text("v")?.toIntOrNull()))
                    }
                    queue.resolved()?.let(::resolve)
                }
            }
            @Suppress("DEPRECATION") // resolveService : seule API disponible à partir d'Android 8 (minSdk 26)
            val started = runCatching { nsd.resolveService(service, listener) }.isSuccess
            if (!started) listener.onResolveFailed(service, NsdManager.FAILURE_INTERNAL_ERROR)
        }

        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) { close() }
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onServiceLost(serviceInfo: NsdServiceInfo) {}

            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                if (!serviceInfo.serviceType.contains("_alphanote._tcp")) return
                queue.found(serviceInfo)?.let(::resolve)
            }
        }
        nsd.discoverServices(LAN_SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener)
        awaitClose { runCatching { nsd.stopServiceDiscovery(listener) } }
    }

    private companion object {
        const val RESOLVE_RETRY_MS = 300L
    }
}

/** Un appairage à la fois, et aucun quand le téléphone est déjà appairé. */
internal class LanPairingGate {
    private val running = AtomicBoolean(false)
    private val _active = MutableStateFlow(false)
    /** Vrai pendant un appairage (recherche du Mac comprise). */
    val active: StateFlow<Boolean> = _active.asStateFlow()

    /**
     * Lance [block] ; null quand la demande est ignorée : un appairage est
     * déjà en cours (un second toucher renvoyait le code, que le Mac refusait :
     * « Code refusé » s'affichait sous « Appairé avec… »), ou le téléphone est
     * déjà appairé.
     */
    suspend fun run(isPaired: () -> Boolean, block: suspend () -> String): String? {
        if (isPaired() || !running.compareAndSet(false, true)) return null
        _active.value = true
        try {
            return if (isPaired()) null else block()
        } finally {
            _active.value = false
            running.set(false)
        }
    }
}

/** Ce qui a été rencontré en cherchant le Mac appairé, pour dire à l'utilisateur ce qui cloche. */
internal class LanSearchReport {
    val tried = mutableSetOf<String>()
    var found = false
    /** Un service AlphaNote annonçait un autre identifiant que le Mac appairé. */
    var otherMac = false
    var impostor = false
    var unpaired = false
    var outdated = false
    /** Le Mac a répondu 503 « storage » : son trousseau refuse l'accès aux clés. */
    var macKeychain = false
    var error = false

    /** L'ouverture de session avec un service trouvé a échoué. */
    fun record(failure: Exception) {
        when (failure) {
            is LanAuthenticationException -> impostor = true
            is LanSyncException -> when {
                failure.status == 401 -> unpaired = true
                failure.status == 404 || failure.status == 410 -> outdated = true
                failure.status == 503 && failure.code == "storage" -> macKeychain = true
                else -> error = true
            }
            else -> error = true
        }
    }

    fun failure(): LanSyncCoordinator.State = when {
        !found && otherMac -> LanSyncCoordinator.State.Failed(LanSyncCoordinator.OTHER_MAC)
        !found -> LanSyncCoordinator.State.NotFound
        macKeychain -> LanSyncCoordinator.State.Failed(LanSyncCoordinator.MAC_KEYCHAIN_LOCKED)
        unpaired -> LanSyncCoordinator.State.Failed("Le Mac, ou un appareil qui répond à sa place, refuse ce téléphone. Si vous l'avez retiré dans les réglages du Mac, oubliez-le ici puis appairez de nouveau ; sinon, réessayez sur votre Wi-Fi habituel.")
        outdated -> LanSyncCoordinator.State.Failed("Le Mac utilise une ancienne version d'AlphaNote : mettez-le à jour, puis appairez de nouveau.")
        impostor -> LanSyncCoordinator.State.Failed("Un appareil se présente comme votre Mac sans en avoir la clé : rien ne lui a été envoyé. Vérifiez sur quel Wi-Fi vous êtes.")
        else -> LanSyncCoordinator.State.Failed("Mac injoignable sur le réseau.")
    }
}

/** Ce qu'a donné chaque demande d'appairage, pour le message final. */
internal class LanPairingReport {
    val tried = mutableSetOf<String>()
    var found = false
    var refused = false
    var impostor = false
    var outdated = false
    var macStorageFailed = false
    /** Une demande est partie et attend encore la réponse du Mac. */
    var waiting = false
    /** Une demande est partie, et le Mac n'a pas répondu à temps. */
    var timedOut = false

    fun record(failure: Exception) {
        when (failure) {
            is LanAuthenticationException -> impostor = true
            is LanSyncException -> when (failure.status) {
                403 -> refused = true
                404, 410 -> outdated = true
                503 -> if (failure.code == "storage") macStorageFailed = true
            }
            // Délai dépassé une fois la connexion faite : la demande est partie.
            is InterruptedIOException -> if (failure.message?.contains("connect", ignoreCase = true) != true) timedOut = true
        }
    }

    fun failureMessage(): String = when {
        !found -> "Mac introuvable sur ce Wi-Fi."
        macStorageFailed -> LanSyncCoordinator.MAC_KEYCHAIN_REFUSED
        refused -> "Code refusé ou expiré. Générez un nouveau code sur le Mac."
        impostor -> "Un appareil a répondu à la place du Mac sans connaître le code : rien n'a été appairé. Vérifiez sur quel Wi-Fi vous êtes."
        outdated -> "Le Mac utilise une ancienne version d'AlphaNote : mettez-le à jour pour appairer."
        timedOut || waiting -> LanSyncCoordinator.MAC_TOO_SLOW
        else -> "Mac injoignable sur le réseau."
    }
}

/** Point d'entrée de l'app : déclenchements, état affiché dans les réglages. */
class LanSyncCoordinator(context: Context, private val repository: NoteRepository) {
    sealed class State {
        object Idle : State()
        object Searching : State()
        object Syncing : State()
        data class Done(val at: Long, val applied: Int, val pushed: Int, val refused: Int = 0, val withheld: Int = 0) : State()
        object NotFound : State()
        data class Failed(val message: String) : State()
    }

    private val appContext = context.applicationContext
    val store = LanSyncStore(appContext)
    private val discovery = LanDiscovery(appContext)
    private val client = LanSyncClient()
    private val engine = LanSyncEngine(RepositoryNoteSource(appContext, repository))
    // Hors du fil d'interface : dérivations de clés, chiffrement des notes.
    private val passes = LanPassScheduler { withContext(Dispatchers.Default) { runPass() } }
    private var scope: CoroutineScope? = null

    private val _state = MutableStateFlow<State>(State.Idle)
    val state: StateFlow<State> = _state.asStateFlow()

    private val _enabled = MutableStateFlow(store.enabled)
    val enabled: StateFlow<Boolean> = _enabled.asStateFlow()

    private val _pairedName = MutableStateFlow<String?>(null)
    val pairedName: StateFlow<String?> = _pairedName.asStateFlow()

    /** Un appairage de l'ancien protocole (non chiffré) a été effacé : à refaire. */
    private val _needsRepairing = MutableStateFlow(false)
    val needsRepairing: StateFlow<Boolean> = _needsRepairing.asStateFlow()

    private val pairingGate = LanPairingGate()
    /** Vrai pendant un appairage : les réglages grisent le code et le bouton, et disent qu'on cherche le Mac. */
    val pairing: StateFlow<Boolean> = pairingGate.active

    init {
        store.revokeLegacyPairing()
        _pairedName.value = store.pairedName
        _needsRepairing.value = store.needsRepairing
    }

    /**
     * L'avis « appairez de nouveau » est-il à montrer dans la liste des notes ?
     * Une seule fois, et seulement si la synchro Wi-Fi est activée.
     */
    val repairingNoticePending: Boolean get() = store.enabled && store.repairingNoticePending

    /** Vrai une seule fois : l'avis est alors noté comme montré. */
    fun takeRepairingNotice(): Boolean {
        if (!repairingNoticePending) return false
        store.markRepairingNoticeShown()
        return true
    }

    fun attach(scope: CoroutineScope) {
        if (this.scope != null) return
        this.scope = scope
        // Filet de sécurité : une passe toutes les 2 min tant que c'est activé.
        scope.launch {
            while (isActive) {
                delay(TimeUnit.MINUTES.toMillis(2))
                requestSync(0)
            }
        }
    }

    /**
     * Demande une passe après `delayMs` ; une demande plus récente remplace
     * celle qui attend encore, sans jamais interrompre une passe en cours
     * ([LanPassScheduler]).
     */
    fun requestSync(delayMs: Long) {
        val scope = scope ?: return
        if (!store.enabled || !store.isPaired) return
        passes.request(scope, delayMs)
    }

    suspend fun syncNow() = passes.runNow()

    private suspend fun runPass() {
        if (!store.enabled || !store.isPaired) return
        val mac = store.pairing()
        if (mac == null) {
            _state.value = State.Failed("La clé d'appairage est illisible sur ce téléphone : oubliez le Mac, puis appairez de nouveau.")
            return
        }
        _state.value = State.Searching
        val deviceId = DeviceIdentity.currentDeviceId(appContext)
        val seen = LanSearchReport()
        val channel = try {
            withTimeoutOrNull(DISCOVERY_TIMEOUT_MS) {
                discovery.discover().mapNotNull { peer -> connect(peer, mac, deviceId, seen) }.first()
            }
        } catch (error: NoSuchElementException) {
            null // la découverte s'est arrêtée sans rien trouver
        }
        if (channel == null) {
            _state.value = seen.failure()
            return
        }
        _state.value = State.Syncing
        _state.value = try {
            // Jamais de synchro avant le passage aux étagères (une fois par appareil).
            be.cobaltfilms.alphanote.data.ShelfMigration.ensure(appContext, repository)
            val report = engine.sync(channel)
            // Les notes reçues portent peut-être des rappels : on reprogramme les alarmes
            // (sans jamais faire échouer la synchro) ; minuteurs des notes changées ailleurs arrêtés.
            be.cobaltfilms.alphanote.reminders.ReminderScheduler.afterSync(appContext, repository)
            State.Done(System.currentTimeMillis(), report.applied, report.pushed, report.refused, report.withheld)
        } catch (error: CancellationException) {
            throw error
        } catch (error: LanAuthenticationException) {
            State.Failed("Une réponse du Mac a été modifiée en route ou ne vient pas de lui : synchro interrompue, rien d'autre n'a été envoyé.")
        } catch (error: LanResponseTooLargeException) {
            State.Failed("Les notes du Mac dépassent ce que la synchro Wi-Fi transporte en une fois (${LanSyncClient.MAX_CALL_RESPONSE / (1024 * 1024)} Mio), ou la réponse a été remplacée en route. Utilisez la synchro Nextcloud.")
        } catch (error: LanSyncException) {
            if (error.status == 401) State.Failed("Le Mac, ou un appareil qui répond à sa place, refuse ce téléphone. Si vous l'avez retiré dans les réglages du Mac, oubliez-le ici puis appairez de nouveau ; sinon, réessayez sur votre Wi-Fi habituel.")
            else State.Failed("Le Mac a répondu par une erreur (${error.status}).")
        } catch (error: IOException) {
            State.Failed("Mac injoignable sur le réseau.")
        } catch (error: GeneralSecurityException) {
            State.Failed("Chiffrement indisponible sur ce téléphone : synchro interrompue.")
        } catch (error: RuntimeException) {
            // Réponse authentique mais inattendue : la passe s'arrête, l'app continue.
            State.Failed("Réponse inattendue du Mac : synchro interrompue.")
        } catch (error: OutOfMemoryError) {
            // Réponse trop lourde pour ce téléphone : la passe s'arrête, l'app continue.
            State.Failed("Mémoire insuffisante pour cette synchro Wi-Fi : utilisez la synchro Nextcloud.")
        }
    }

    /**
     * Ouvre une session avec ce service s'il est bien le Mac appairé. La
     * session ne s'ouvre que si le Mac prouve connaître la clé d'appairage :
     * un appareil qui se contente d'annoncer son nom est écarté ici.
     */
    private suspend fun connect(peer: LanPeer, mac: LanPairedMac, deviceId: String, seen: LanSearchReport): LanChannel? {
        // Un autre Mac (identifiant annoncé différent) : on ne le contacte même pas, mais on le dira.
        if (peer.serverId != null && peer.serverId != mac.serverId) {
            seen.otherMac = true
            return null
        }
        // Le même service annoncé deux fois (IPv4 et IPv6, par exemple) : un seul essai par adresse.
        if (!seen.tried.add("${peer.host}:${peer.port}")) return null
        seen.found = true
        val channel = client.channel(peer, deviceId, mac.pairKey)
        return try {
            channel.open()
            channel
        } catch (error: CancellationException) {
            throw error
        } catch (error: LanAuthenticationException) {
            seen.record(error)
            null
        } catch (error: LanSyncException) {
            seen.record(error)
            null
        } catch (error: IOException) {
            seen.record(error)
            null
        } catch (error: GeneralSecurityException) {
            seen.record(error)
            null
        } catch (error: RuntimeException) {
            // Réponse farfelue d'un appareil inconnu : ignorée, jamais fatale.
            seen.record(error)
            null
        }
    }

    fun setEnabled(value: Boolean) {
        store.enabled = value
        _enabled.value = value
        if (value) requestSync(0) else _state.value = State.Idle
    }

    /**
     * Appaire avec le code affiché sur le Mac. Retourne un message pour
     * l'utilisateur ; null si la demande est ignorée (un appairage est déjà en
     * cours, ou le téléphone est déjà appairé : [LanPairingGate]).
     */
    suspend fun pair(typedCode: String): String? = pairingGate.run({ store.isPaired }) {
        passes.exclusive { withContext(Dispatchers.Default) { runPairing(typedCode) } }
    }

    private suspend fun runPairing(typedCode: String): String {
        val code = LanPairingCode.normalize(typedCode)
            ?: return "Ce n'est pas un code d'appairage : 16 lettres et chiffres, affichés sur le Mac."
        val deviceId = DeviceIdentity.currentDeviceId(appContext)
        val deviceName = LanHandshake.deviceName(android.os.Build.MODEL)
        val attempts = LanPairingReport()

        // Le code désigne le Mac : la demande part vers chaque service trouvé,
        // mais seul celui qui prouve connaître le code est retenu. Les autres
        // ne reçoivent rien d'exploitable (ni le code, ni une note).
        val mac = try {
            withTimeoutOrNull(DISCOVERY_TIMEOUT_MS) {
                discovery.discover().mapNotNull { peer ->
                    // Un seul essai par adresse : chaque refus coûte un des cinq essais du code.
                    if (!attempts.tried.add("${peer.host}:${peer.port}")) return@mapNotNull null
                    attempts.found = true
                    try {
                        // Si la recherche s'arrête pendant l'attente, le Mac n'a pas répondu à temps.
                        attempts.waiting = true
                        client.pair(peer, code, deviceId, deviceName).also { attempts.waiting = false }
                    } catch (error: CancellationException) {
                        throw error
                    } catch (error: LanAuthenticationException) {
                        attempts.waiting = false
                        attempts.record(error)
                        null
                    } catch (error: LanSyncException) {
                        attempts.waiting = false
                        attempts.record(error)
                        null
                    } catch (error: IOException) {
                        attempts.waiting = false
                        attempts.record(error)
                        null
                    } catch (error: GeneralSecurityException) {
                        attempts.waiting = false
                        null
                    } catch (error: RuntimeException) {
                        attempts.waiting = false
                        null // réponse farfelue d'un appareil inconnu : ignorée
                    }
                }.first()
            }
        } catch (error: NoSuchElementException) {
            null
        }

        if (mac != null) {
            // Sans clé enregistrée, pas d'appairage : le dire plutôt que d'afficher un téléphone appairé qui ne peut rien ouvrir.
            if (!store.savePairing(mac)) return PAIRING_KEY_REFUSED
            _pairedName.value = store.pairedName
            _needsRepairing.value = false
            _state.value = State.Idle
            // Première passe sans attendre, demandée depuis le fil de l'app
            // (elle prendra le verrou une fois cet appairage terminé).
            scope?.launch { requestSync(0) }
            return "Appairé avec ${store.pairedName}. Les notes voyageront chiffrées."
        }
        return attempts.failureMessage()
    }

    fun forget() {
        store.forget()
        _pairedName.value = null
        _needsRepairing.value = store.needsRepairing
        _state.value = State.Idle
    }

    companion object {
        private const val DISCOVERY_TIMEOUT_MS = 8_000L

        /** L'avis des réglages, après l'effacement de l'ancien appairage. */
        const val REPAIRING_NOTICE = "La synchro Wi-Fi est maintenant chiffrée. L'ancien appairage, qui ne l'était pas, a été effacé : appairez de nouveau, avec AlphaNote à jour sur le Mac."

        /** Le même avis, une fois dans la liste des notes : il dit où appairer. */
        const val REPAIRING_TOAST = "$REPAIRING_NOTICE Réglages › Synchronisation › Mac sur le Wi-Fi."

        /** Le Mac a répondu 503 « storage » à l'ouverture de session. */
        internal const val MAC_KEYCHAIN_LOCKED = "Le trousseau du Mac refuse l'accès aux clés : ouvrez AlphaNote sur le Mac, autorisez l'accès au trousseau (Réglages › Synchronisation › Réseau local, « Réessayer »), puis synchronisez de nouveau."

        /** Seul un autre Mac AlphaNote est annoncé (autre Mac, ou réglages du Mac remis à zéro). */
        internal const val OTHER_MAC = "Un autre Mac AlphaNote est visible sur ce Wi-Fi, pas celui appairé. Si c'est bien le vôtre (réglages remis à zéro), oubliez-le ici puis appairez de nouveau."

        /** La demande d'appairage est partie, et le Mac n'a pas répondu à temps. */
        internal const val MAC_TOO_SLOW = "Le Mac n'a pas répondu à temps. Regardez son écran (une demande d'accès au trousseau attend peut-être), puis générez un nouveau code."

        /** Le Keystore a refusé la clé : rien n'est gardé ici. Le Mac, lui, a enregistré ce téléphone ; un nouvel appairage le remplace. */
        private const val PAIRING_KEY_REFUSED = "Le stockage sécurisé de ce téléphone (Keystore d'Android) a refusé la clé : l'appairage n'est pas enregistré. " +
            "Redémarrez le téléphone, puis générez un nouveau code sur le Mac. Le Mac affiche peut-être déjà ce téléphone : le nouvel appairage le remplacera."

        /** Réponse 503 « storage » du Mac : son trousseau a refusé la clé, il n'a rien enregistré. */
        internal const val MAC_KEYCHAIN_REFUSED = "Le trousseau du Mac a refusé d'enregistrer la clé : rien n'est appairé. " +
            "Sur le Mac, autorisez AlphaNote à utiliser le trousseau, puis générez un nouveau code."
    }
}
