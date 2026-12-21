package be.cobaltfilms.alphanote.sync

import android.util.Xml
import be.cobaltfilms.alphanote.domain.NoteIdentifier
import be.cobaltfilms.alphanote.services.CleartextPolicy
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.Credentials
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.RequestBody.Companion.asRequestBody
import okhttp3.RequestBody.Companion.toRequestBody
import org.xmlpull.v1.XmlPullParser
import java.io.File
import java.io.StringReader
import java.net.SocketTimeoutException
import java.util.concurrent.TimeUnit
import kotlin.math.pow

data class RemoteFileEntry(
    val href: String,
    val etag: String?
)

data class RemoteNotePayload(
    val dto: CloudNoteDto,
    val etag: String?
)

sealed class NextcloudClientException(message: String) : Exception(message) {
    object InvalidServerUrl : NextcloudClientException("URL Nextcloud invalide.")
    object InsecureServerUrl : NextcloudClientException(CleartextPolicy.NEXTCLOUD_HTTP_REFUSED)
    object MissingBackup : NextcloudClientException("Aucun backup AlphaNote trouvé sur Nextcloud.")
    object Unauthorized : NextcloudClientException("Identifiants Nextcloud invalides (401).")
    object Forbidden : NextcloudClientException("Accès refusé par Nextcloud (403).")
    object InvalidResponse : NextcloudClientException("Réponse Nextcloud inattendue.")
    data class HttpStatus(val code: Int) : NextcloudClientException("Réponse Nextcloud inattendue ($code).")
}

class NextcloudWebDavClient(
    serverUrl: String,
    private val username: String,
    private val password: String
) : NextcloudNoteRemote {
    private val client = httpClient()

    private val serverBaseUrl: HttpUrl = serverUrl.trim().removeSuffix("/").toHttpUrlOrNull()
        ?.also { if (!it.isHttps && !CleartextPolicy.isLoopback(it.host)) throw NextcloudClientException.InsecureServerUrl }
        ?: throw NextcloudClientException.InvalidServerUrl
    private val webDavRootUrl: HttpUrl = serverBaseUrl.newBuilder()
        .addPathSegment("remote.php")
        .addPathSegment("dav")
        .addPathSegment("files")
        .addPathSegment(username)
        .build()
    private val alphaFolderUrl: HttpUrl = webDavRootUrl.newBuilder().addPathSegment("AlphaNote").build()
    private val notesFolderUrl: HttpUrl = alphaFolderUrl.newBuilder().addPathSegment("notes").build()
    private val backupsFolderUrl: HttpUrl = alphaFolderUrl.newBuilder().addPathSegment("backups").build()
    private val manifestUrl: HttpUrl = alphaFolderUrl.newBuilder().addPathSegment("manifest.json").build()
    private val attachmentsFolderUrl: HttpUrl =
        alphaFolderUrl.newBuilder().addPathSegment(AttachmentSyncPlanner.FOLDER_NAME).build()

    /**
     * Identifiants, adresse et dossier des notes (créé s'il manque). Le
     * manifeste n'est pas lu : abîmé, il ne fait pas échouer le test.
     */
    suspend fun testConnection() {
        listNotes()
    }

    suspend fun ensureDirectories() {
        ensureDirectory(alphaFolderUrl)
        ensureDirectory(notesFolderUrl)
    }

    suspend fun ensureBackupDirectory() {
        ensureDirectory(alphaFolderUrl)
        ensureDirectory(backupsFolderUrl)
    }

    /**
     * Les fichiers de `notes/`. Le dossier n'est créé (MKCOL) que s'il n'existe
     * pas encore : une synchro ordinaire ne coûte qu'un PROPFIND.
     */
    override suspend fun listNotes(): List<RemoteFileEntry> {
        val entries = try {
            propfind(notesFolderUrl, depth = 1)
        } catch (error: NextcloudClientException.HttpStatus) {
            if (error.code != 404) throw error
            ensureDirectories()
            return emptyList()
        }
        return entries.filter { it.href.endsWith(".json") }
    }

    suspend fun fetchManifest(): ManifestDto? {
        val result = sendRequest(manifestUrl, "GET", expectedStatusCodes = setOf(200, 404))
        if (result.statusCode == 404) return null
        return CloudJsonCoder.decodeManifest(result.body)
    }

    override suspend fun uploadManifest(manifest: ManifestDto) {
        sendRequest(
            manifestUrl,
            "PUT",
            body = CloudJsonCoder.encodeManifest(manifest).toRequestBody(JSON_MEDIA_TYPE),
            expectedStatusCodes = setOf(200, 201, 204)
        )
    }

    /**
     * La note doit porter l'UUID de son nom de fichier
     * ([CloudJsonCoder.decodeNote]) ; sinon [InvalidNoteIdentifierException],
     * et la synchro ignore cette note.
     */
    override suspend fun fetchNote(uuid: String): RemoteNotePayload? {
        val result = sendRequest(noteUrl(uuid), "GET", expectedStatusCodes = setOf(200, 404))
        if (result.statusCode == 404) return null
        return RemoteNotePayload(CloudJsonCoder.decodeNote(result.body, expectedUuid = uuid), result.headers["etag"] ?: result.headers["oc-etag"])
    }

    private fun noteUrl(uuid: String): HttpUrl {
        if (!NoteIdentifier.isValidUuid(uuid)) throw InvalidNoteIdentifierException()
        return notesFolderUrl.newBuilder().addPathSegment("$uuid.json").build()
    }

    /** Envoie la note ; rend le nouvel ETag (nil si le serveur ne le donne pas). */
    override suspend fun uploadNote(dto: CloudNoteDto, etag: String?): String? {
        val url = noteUrl(dto.uuid)
        val headers = if (etag.isNullOrBlank()) emptyMap() else mapOf("If-Match" to etag)
        val result = sendRequest(
            url,
            "PUT",
            headers = headers,
            body = CloudJsonCoder.encodeNote(dto).toRequestBody(JSON_MEDIA_TYPE),
            expectedStatusCodes = setOf(200, 201, 204, 412)
        )
        if (result.statusCode == 412) {
            throw NextcloudClientException.HttpStatus(412)
        }
        return (result.headers["etag"] ?: result.headers["oc-etag"])?.takeIf { it.isNotBlank() }
    }

    override suspend fun deleteNote(uuid: String) {
        sendRequest(noteUrl(uuid), "DELETE", expectedStatusCodes = setOf(200, 204, 404))
    }

    suspend fun uploadBackup(backup: BackupDto): String {
        ensureBackupDirectory()
        val filename = "alphanote-backup-${CloudJsonCoder.formatInstant(backup.exportedAt).replace(":", "-")}.json"
        val url = backupsFolderUrl.newBuilder().addPathSegment(filename).build()
        sendRequest(
            url,
            "PUT",
            body = CloudJsonCoder.encodeBackup(backup).toRequestBody(JSON_MEDIA_TYPE),
            expectedStatusCodes = setOf(200, 201, 204)
        )
        return filename
    }

    suspend fun fetchLatestBackup(): BackupDto {
        ensureBackupDirectory()
        val entries = propfind(backupsFolderUrl, depth = 1)
            .filter { it.href.substringAfterLast("/").startsWith("alphanote-backup-") && it.href.endsWith(".json") }
            .sortedBy { it.href }
        val latest = entries.lastOrNull() ?: throw NextcloudClientException.MissingBackup
        val filename = latest.href.substringAfterLast("/")
        val url = backupsFolderUrl.newBuilder().addPathSegment(filename).build()
        val result = sendRequest(url, "GET", expectedStatusCodes = setOf(200))
        return CloudJsonCoder.decodeBackup(result.body)
    }

    // ---- Pièces jointes (`AlphaNote/attachments/<uuid de la note>/<nom>`) ----

    /**
     * Dossiers de notes sous `attachments` (avec leur ETag) ; null si le dossier
     * `attachments` n'existe pas encore sur le serveur.
     */
    suspend fun listAttachmentFolders(): List<RemoteFileEntry>? = try {
        propfind(attachmentsFolderUrl, depth = 1)
    } catch (error: NextcloudClientException.HttpStatus) {
        if (error.code != 404) throw error
        null
    }

    /** Fichiers joints d'une note présents sur le serveur. */
    suspend fun listAttachments(noteUuid: String): List<RemoteFileEntry> = try {
        propfind(attachmentFolderUrl(noteUuid), depth = 1)
    } catch (error: NextcloudClientException.HttpStatus) {
        if (error.code != 404) throw error
        emptyList()
    }

    /** Crée `attachments` ([noteUuid] null) ou le dossier d'une note. */
    suspend fun ensureAttachmentsFolder(noteUuid: String?) {
        ensureDirectory(if (noteUuid == null) attachmentsFolderUrl else attachmentFolderUrl(noteUuid))
    }

    /** Envoie le fichier tel quel, lu depuis le disque (jamais chargé en mémoire). */
    suspend fun uploadAttachment(noteUuid: String, name: String, file: File) {
        sendRequest(
            attachmentUrl(noteUuid, name),
            "PUT",
            body = file.asRequestBody(BINARY_MEDIA_TYPE),
            expectedStatusCodes = setOf(200, 201, 204)
        )
    }

    /**
     * Télécharge le fichier en flux vers un fichier provisoire du même dossier,
     * puis le renomme (jamais de fichier à moitié écrit sous son nom final).
     * Rend false s'il n'est pas (ou plus) sur le serveur.
     */
    suspend fun downloadAttachment(noteUuid: String, name: String, target: File): Boolean = withContext(Dispatchers.IO) {
        val request = Request.Builder()
            .url(attachmentUrl(noteUuid, name))
            .get()
            .header("Authorization", Credentials.basic(username, password))
            .build()
        client.newCall(request).execute().use { response ->
            when (response.code) {
                200 -> Unit
                404 -> return@withContext false
                401 -> throw NextcloudClientException.Unauthorized
                403 -> throw NextcloudClientException.Forbidden
                else -> throw NextcloudClientException.HttpStatus(response.code)
            }
            val body = response.body ?: throw NextcloudClientException.InvalidResponse
            val folder = target.parentFile ?: throw NextcloudClientException.InvalidResponse
            folder.mkdirs()
            val staging = File(folder, ".$name.part")
            try {
                body.byteStream().use { input -> staging.outputStream().use { output -> input.copyTo(output) } }
                if (staging.length() == 0L) throw NextcloudClientException.InvalidResponse
                if (!staging.renameTo(target)) throw java.io.IOException("Renommage impossible : ${target.name}")
            } finally {
                staging.delete()
            }
            true
        }
    }

    /**
     * Supprime le dossier distant des pièces jointes d'une note (purge d'une
     * note supprimée depuis plus de 30 jours).
     */
    override suspend fun deleteAttachments(noteUuid: String) {
        sendRequest(attachmentFolderUrl(noteUuid), "DELETE", expectedStatusCodes = setOf(200, 204, 404))
    }

    private fun attachmentFolderUrl(noteUuid: String): HttpUrl {
        // Un UUID vide ou farfelu viserait un autre dossier (voire `attachments` entier).
        if (!AttachmentSyncPlanner.isSafeNoteUuid(noteUuid)) throw NextcloudClientException.InvalidResponse
        return attachmentsFolderUrl.newBuilder().addPathSegment(noteUuid).build()
    }

    private fun attachmentUrl(noteUuid: String, name: String): HttpUrl {
        if (!AttachmentSyncPlanner.isSafeName(name)) throw NextcloudClientException.InvalidResponse
        return attachmentFolderUrl(noteUuid).newBuilder().addPathSegment(name).build()
    }

    private suspend fun ensureDirectory(url: HttpUrl) {
        val result = sendRequest(url, "MKCOL", expectedStatusCodes = setOf(201, 405, 301))
        if (result.statusCode == 301) throw NextcloudClientException.HttpStatus(301)
    }

    private suspend fun propfind(url: HttpUrl, depth: Int): List<RemoteFileEntry> {
        val body = """
            <?xml version="1.0"?>
            <d:propfind xmlns:d="DAV:">
              <d:prop>
                <d:getetag/>
              </d:prop>
            </d:propfind>
        """.trimIndent().toRequestBody(XML_MEDIA_TYPE)

        val result = sendRequest(
            url,
            "PROPFIND",
            headers = mapOf("Depth" to "$depth", "Content-Type" to "application/xml"),
            body = body,
            expectedStatusCodes = setOf(207)
        )
        return parsePropfind(result.body)
    }

    private suspend fun sendRequest(
        url: HttpUrl,
        method: String,
        headers: Map<String, String> = emptyMap(),
        body: RequestBody? = null,
        expectedStatusCodes: Set<Int>
    ): WebDavResponse {
        var attempt = 0
        val maxAttempts = 3

        while (true) {
            try {
                return executeRequest(url, method, headers, body, expectedStatusCodes)
            } catch (error: Exception) {
                if (shouldRetry(error, attempt, maxAttempts)) {
                    attempt += 1
                    kotlinx.coroutines.delay(backoffMillis(attempt))
                    continue
                }
                throw error
            }
        }
    }

    private suspend fun executeRequest(
        url: HttpUrl,
        method: String,
        headers: Map<String, String> = emptyMap(),
        body: RequestBody? = null,
        expectedStatusCodes: Set<Int>
    ): WebDavResponse = withContext(Dispatchers.IO) {
        val requestBody = body ?: if (method == "PUT" || method == "PROPFIND") ByteArray(0).toRequestBody() else null
        val builder = Request.Builder()
            .url(url)
            .method(method, requestBody)
            .header("Authorization", Credentials.basic(username, password))

        headers.forEach { (key, value) -> builder.header(key, value) }

        val response = client.newCall(builder.build()).execute()
        try {
            if (response.code == 401) throw NextcloudClientException.Unauthorized
            if (response.code == 403) throw NextcloudClientException.Forbidden

            if (response.code in expectedStatusCodes) {
                return@withContext WebDavResponse(
                    body = response.body?.string().orEmpty(),
                    statusCode = response.code,
                    headers = response.headers.toMultimap().mapValues { (_, values) -> values.firstOrNull().orEmpty() }
                )
            }

            throw NextcloudClientException.HttpStatus(response.code)
        } finally {
            response.close()
        }
    }

    private fun parsePropfind(xml: String): List<RemoteFileEntry> {
        val parser = Xml.newPullParser()
        parser.setInput(StringReader(xml))
        val entries = mutableListOf<RemoteFileEntry>()
        var inResponse = false
        var currentElement = ""
        var currentHref = ""
        var currentEtag = ""

        var event = parser.eventType
        while (event != XmlPullParser.END_DOCUMENT) {
            when (event) {
                XmlPullParser.START_TAG -> {
                    currentElement = parser.name.localName()
                    if (currentElement == "response") {
                        inResponse = true
                        currentHref = ""
                        currentEtag = ""
                    }
                }
                XmlPullParser.TEXT -> {
                    if (inResponse) {
                        when (currentElement) {
                            "href" -> currentHref += parser.text
                            "getetag" -> currentEtag += parser.text
                        }
                    }
                }
                XmlPullParser.END_TAG -> {
                    if (parser.name.localName() == "response") {
                        val href = currentHref.trim()
                        if (href.isNotEmpty()) {
                            entries.add(RemoteFileEntry(href, currentEtag.trim().ifBlank { null }))
                        }
                        inResponse = false
                    }
                    currentElement = ""
                }
            }
            event = parser.next()
        }
        return entries
    }

    private fun String.localName(): String = substringAfter(":").lowercase()

    private fun shouldRetry(statusCode: Int, attempt: Int, maxAttempts: Int): Boolean {
        return attempt + 1 < maxAttempts && statusCode in 500..599
    }

    private fun shouldRetry(error: Exception, attempt: Int, maxAttempts: Int): Boolean {
        if (attempt + 1 >= maxAttempts) return false
        return error is SocketTimeoutException || error is java.io.IOException ||
            (error is NextcloudClientException.HttpStatus && error.code in 500..599)
    }

    private fun backoffMillis(attempt: Int): Long {
        return (400.0 * 2.0.pow((attempt - 1).toDouble())).toLong()
    }

    private data class WebDavResponse(
        val body: String,
        val statusCode: Int,
        val headers: Map<String, String>
    )

    internal companion object {
        /**
         * Mêmes limites que macOS depuis la 0.2.11 : la connexion en 15 s, puis
         * jusqu'à 60 s de silence (un serveur chargé met plus de 15 s à
         * répondre à un PUT ; la requête était coupée et renvoyée).
         */
        fun httpClient(): OkHttpClient = OkHttpClient.Builder()
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(60, TimeUnit.SECONDS)
            .writeTimeout(60, TimeUnit.SECONDS)
            .build()

        private val JSON_MEDIA_TYPE = "application/json; charset=utf-8".toMediaType()
        private val XML_MEDIA_TYPE = "application/xml; charset=utf-8".toMediaType()
        private val BINARY_MEDIA_TYPE = "application/octet-stream".toMediaType()
    }
}
