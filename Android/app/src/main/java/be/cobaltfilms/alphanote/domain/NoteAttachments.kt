package be.cobaltfilms.alphanote.domain

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import kotlinx.coroutines.flow.MutableStateFlow
import java.io.File
import java.util.UUID
import kotlin.math.roundToInt

/**
 * Pièces jointes des notes (images et notes vocales), même format que la
 * version Apple (`Models/NoteAttachments.swift`).
 *
 * Les octets vivent dans `filesDir/attachments/<uuid de la note>/<nom>` ; le
 * texte de la note ne garde qu'une ligne `![image](att:<nom>.jpg)`,
 * `![audio](att:<nom>.m4a)` ou, pour une réunion,
 * `![transcription](att:<nom>.transcript.json)`. La synchro Nextcloud fait circuler les fichiers
 * à côté des notes (`sync/AttachmentSync.kt`) : envoyés s'ils manquent sur le
 * serveur, téléchargés s'ils manquent ici, jamais modifiés. La synchro Wi-Fi
 * directe ne transporte que le texte.
 *
 * L'UUID de la note et le nom du fichier viennent parfois d'un autre appareil
 * (synchro) : aucun chemin n'est construit sans [directory] / [fileIn], qui
 * refusent (null) tout ce qui sortirait du dossier `attachments`.
 *
 * Une pièce jointe de la note, c'est une ligne faite d'une seule référence
 * ([isImageLine]) : l'éditeur la cache, la galerie la montre, [withImages] la
 * remet en fin de note, [removingReference] la retire. Une référence écrite au
 * milieu d'une ligne de texte n'est que du texte ; seul [names] la compte encore,
 * pour les fichiers (synchro, copie, suppression). Même règle que sur Apple.
 */
object NoteAttachments {
    // Un nom ne commence jamais par un point : « . », « .. » et les fichiers
    // cachés ne sont pas des pièces jointes (voir NoteIdentifier).
    private val reference = Regex("""!\[[^\]]*\]\(att:([A-Za-z0-9_-][A-Za-z0-9._-]*)\)""")
    private const val MAX_SIDE = 1600

    /**
     * Augmente quand la synchro a téléchargé des fichiers : les vues qui ont
     * constaté une absence (note vocale, vignette) relisent le disque.
     */
    val revision = MutableStateFlow(0)

    /**
     * Tous les fichiers que le texte cite, même au milieu d'une ligne, dans l'ordre
     * d'apparition : pour les fichiers (synchro, copie, suppression), pas pour l'affichage.
     */
    fun names(content: String): List<String> = reference.findAll(content).map { it.groupValues[1] }.toList()

    /**
     * Le fichier d'une ligne faite d'une seule référence ; null pour toute autre ligne.
     * Bords ignorés : espaces, tabulations et le « \r » d'une fin de ligne Windows (comme sur Apple).
     */
    private fun lineReference(line: String): String? =
        reference.matchEntire(line.trim { it == '\t' || it == '\r' || Character.getType(it) == Character.SPACE_SEPARATOR.toInt() })
            ?.groupValues?.get(1)

    /** Pièces jointes de la note (lignes de référence), dans l'ordre, sans doublon. */
    fun attachmentNames(content: String): List<String> = content.split("\n").mapNotNull(::lineReference).distinct()

    /** Extensions des enregistrements (m4a sur Apple et Android, wav en repli). */
    val audioExtensions: Set<String> = setOf("m4a", "wav")

    fun isAudio(name: String): Boolean = name.substringAfterLast('.', "").lowercase() in audioExtensions

    /** Fin du nom d'une transcription de réunion ([be.cobaltfilms.alphanote.meetings.MeetingTranscript]). */
    const val TRANSCRIPT_SUFFIX = ".transcript.json"

    fun isTranscript(name: String): Boolean = name.lowercase().endsWith(TRANSCRIPT_SUFFIX)

    /** Transcriptions de réunion, dans l'ordre d'apparition. */
    fun transcriptNames(content: String): List<String> = attachmentNames(content).filter(::isTranscript)

    /** Images seulement, dans l'ordre d'apparition (galeries). */
    fun imageNames(content: String): List<String> = attachmentNames(content).filterNot { isAudio(it) || isTranscript(it) }

    /** Notes vocales seulement, dans l'ordre d'apparition. */
    fun audioNames(content: String): List<String> = attachmentNames(content).filter(::isAudio)

    fun markdown(name: String): String =
        "![${if (isAudio(name)) "audio" else if (isTranscript(name)) "transcription" else "image"}](att:$name)"

    /** Nom de fichier d'un nouvel enregistrement. */
    fun newAudioName(): String = "${UUID.randomUUID().toString().lowercase()}.m4a"

    /** Nom de fichier d'une nouvelle transcription : un fichier joint ne change jamais (la synchro ne le renvoie pas). */
    fun newTranscriptName(): String = "${UUID.randomUUID().toString().lowercase()}$TRANSCRIPT_SUFFIX"

    /** Ligne faite d'une seule pièce jointe (image, note vocale ou transcription). */
    fun isImageLine(line: String): Boolean = lineReference(line) != null

    /** Ligne faite d'une seule référence vers une note vocale. */
    fun isAudioLine(line: String): Boolean = lineReference(line)?.let(::isAudio) == true

    /**
     * Ajoute une note vocale : la transcription rejoint le texte (paragraphe à
     * part), la référence du fichier va en fin de note avec les autres pièces
     * jointes. Une ligne « thème : … » reste à sa place (l'étagère n'est plus
     * dans le texte).
     */
    fun addingVoiceNote(content: String, audioName: String, transcript: String): String {
        val lines = content.split("\n")
        var body = lines.filterNot(::isImageLine).joinToString("\n").trimEnd('\n', ' ')
        // Nettoyée : une ligne dictée ne devient jamais un rappel, un thème ou un en-tête (ExternalText).
        val spoken = ExternalText.transcript(transcript)
        if (spoken.isNotEmpty()) body += if (body.isEmpty()) spoken else "\n\n$spoken"
        val tail = (attachmentNames(content) + audioName).joinToString("\n") { markdown(it) }
        return if (body.isEmpty()) tail else body + "\n" + tail
    }

    /**
     * Retire la référence d'une pièce jointe (la ligne entière). Une ligne de texte
     * qui la cite au passage reste : c'est du texte.
     */
    fun removingReference(name: String, content: String): String =
        content.split("\n").filterNot { lineReference(it) == name }.joinToString("\n")

    /**
     * Texte montré dans l'éditeur : la note sans ses lignes de pièces jointes
     * (images en galerie, notes vocales en rangées de lecture). Inverse exact de [withImages] tant que les
     * images sont en fin de note, ce que [withImages] garantit.
     */
    fun visibleText(content: String): String =
        content.split("\n").filterNot(::isImageLine).joinToString("\n")

    /**
     * Contenu stocké : le texte de l'éditeur, puis les pièces jointes (images et audio) de [content],
     * chacune une fois. Une référence citée dans une ligne de texte reste dans ce texte : elle n'est
     * pas ajoutée une fois de plus à chaque frappe.
     */
    fun withImages(visible: String, content: String): String {
        val refs = attachmentNames(content)
        if (refs.isEmpty()) return visible
        return visible + "\n" + refs.joinToString("\n") { markdown(it) }
    }

    /** La note avec une image (ou une autre pièce jointe) de plus : sa ligne rejoint les pièces jointes, en fin de note. */
    fun addingImage(content: String, name: String): String =
        withImages(visibleText(content), content + "\n" + markdown(name))

    /** Texte sans les lignes d'images (pour le partage et l'aperçu). */
    fun textWithoutImages(content: String): String =
        content.lines().filterNot(::isImageLine).joinToString("\n").trim()

    fun root(context: Context): File = File(context.filesDir, "attachments")

    /**
     * Dossier des pièces jointes d'une note ; null si l'UUID n'est pas un nom
     * de dossier sûr ([NoteIdentifier.isValidUuid]).
     */
    fun directory(root: File, noteUuid: String): File? {
        if (!NoteIdentifier.isValidUuid(noteUuid)) return null
        return contained(File(root, noteUuid), root)
    }

    /** Fichier d'une pièce jointe ; null si l'UUID ou le nom ne sont pas sûrs. */
    fun fileIn(root: File, noteUuid: String, name: String): File? {
        if (!NoteIdentifier.isValidAttachmentName(name)) return null
        val folder = directory(root, noteUuid) ?: return null
        return contained(File(folder, name), folder)
    }

    fun file(context: Context, noteUuid: String, name: String): File? = fileIn(root(context), noteUuid, name)

    /**
     * Dernier rempart, indépendant des règles de nommage : le chemin normalisé
     * (sans « . » ni « .. ») doit rester strictement sous [parent].
     */
    private fun contained(candidate: File, parent: File): File? {
        val base = parent.absoluteFile.toPath().normalize()
        val path = candidate.absoluteFile.toPath().normalize()
        return if (path != base && path.startsWith(base)) candidate else null
    }

    /**
     * Copie l'image dans le stockage de l'app, réduite à [MAX_SIDE] px et
     * réencodée en JPEG (orientation EXIF appliquée). Retourne le nom, ou null
     * si le fichier n'est pas une image lisible.
     */
    fun import(context: Context, noteUuid: String, source: Uri): String? {
        val bitmap = decode(context, source) ?: return null
        val name = "${UUID.randomUUID().toString().lowercase()}.jpg"
        val target = file(context, noteUuid, name) ?: run { bitmap.recycle(); return null }
        target.parentFile?.mkdirs()
        // Le JPEG n'a pas de transparence : une image avec alpha (logo,
        // autocollant, capture PNG) aplatie telle quelle donnerait du noir. Elle
        // est d'abord posée sur du blanc, dans son propre espace de couleurs
        // (une photo P3 ne passe pas en sRGB) ; les autres sont encodées telles
        // que décodées, sans copie.
        val opaque = if (bitmap.hasAlpha()) onWhite(bitmap) else bitmap
        if (opaque !== bitmap) bitmap.recycle()
        // compress() rend false (sans exception) quand l'encodage échoue : un
        // fichier vide ne doit pas rester référencé par la note.
        val written = runCatching {
            target.outputStream().use { opaque.compress(Bitmap.CompressFormat.JPEG, 85, it) }
        }.getOrDefault(false)
        opaque.recycle()
        if (!written) { target.delete(); return null }
        return name
    }

    /** L'image posée sur du blanc, même taille et même espace de couleurs. */
    private fun onWhite(bitmap: Bitmap): Bitmap {
        val config = if (bitmap.config == Bitmap.Config.RGBA_F16) Bitmap.Config.RGBA_F16 else Bitmap.Config.ARGB_8888
        // Un espace que cette configuration refuse (étendu, non RGB) : sRGB.
        val opaque = bitmap.colorSpace?.let { space ->
            runCatching { Bitmap.createBitmap(bitmap.width, bitmap.height, config, true, space) }.getOrNull()
        } ?: Bitmap.createBitmap(bitmap.width, bitmap.height, config)
        Canvas(opaque).apply { drawColor(Color.WHITE); drawBitmap(bitmap, 0f, 0f, null) }
        return opaque
    }

    fun remove(context: Context, noteUuid: String, name: String): Boolean = removeIn(root(context), noteUuid, name)

    /**
     * Supprime une pièce jointe. Ne fait rien (false) si l'UUID ou le nom ne
     * désignent pas un fichier du dossier de la note.
     */
    fun removeIn(root: File, noteUuid: String, name: String): Boolean {
        val target = fileIn(root, noteUuid, name) ?: return false
        target.delete()
        return true
    }

    /**
     * Copie d'une note : les fichiers que [content] référence passent du dossier
     * de [fromUuid] à celui de [toUuid] (la copie a son propre UUID, donc son
     * propre dossier ; sans cela ses références ne mènent nulle part, et la
     * synchro n'envoie rien : absent des deux côtés). Rend le contenu que la
     * copie peut garder : sans les lignes de référence dont le fichier n'a pas
     * pu être copié (absent ici, jamais téléchargé, erreur disque). Une même
     * image citée deux fois n'est copiée qu'une fois.
     */
    fun copyingAttachments(content: String, fromUuid: String, toUuid: String, root: File): String {
        val lost = names(content).distinct().filterNot { copy(root, fromUuid, toUuid, it) }
        return lost.fold(content) { text, name -> removingReference(name, text) }
    }

    private fun copy(root: File, fromUuid: String, toUuid: String, name: String): Boolean {
        val source = fileIn(root, fromUuid, name)?.takeIf { it.isFile } ?: return false
        val target = fileIn(root, toUuid, name) ?: return false
        return runCatching {
            target.parentFile?.mkdirs()
            if (!target.exists()) source.copyTo(target)
            true
        }.getOrDefault(false)
    }

    /** Supprime tous les fichiers joints d'une note. */
    fun removeAll(context: Context, noteUuid: String): Boolean = removeAllIn(root(context), noteUuid)

    /** Ne fait rien (false) si l'UUID ne désigne pas un dossier situé sous [root]. */
    fun removeAllIn(root: File, noteUuid: String): Boolean {
        val folder = directory(root, noteUuid) ?: return false
        folder.deleteRecursively()
        return true
    }

    /**
     * Notes vocales en cours d'enregistrement, par note. Une suppression reçue
     * par une synchro pendant l'enregistrement n'efface pas le dossier de la
     * note (le fichier audio s'y écrit) : elle est reportée à la fin de
     * l'enregistrement, et faite alors si la note est toujours supprimée.
     * Même règle que macOS (NoteAttachments.Recordings).
     */
    object Recordings {
        private val counts = mutableMapOf<String, Int>()
        /** Dossier racine de chaque suppression reportée. */
        private val deferred = mutableMapOf<String, File>()

        /** Un enregistrement commence dans cette note. */
        @Synchronized
        fun begin(noteUuid: String) {
            counts[noteUuid] = (counts[noteUuid] ?: 0) + 1
        }

        /**
         * Un enregistrement de cette note est fini (ajouté ou abandonné). Rend
         * le dossier racine d'une suppression reçue entre-temps, quand plus
         * rien ne s'enregistre dans la note : à faire maintenant si la note est
         * toujours supprimée.
         */
        @Synchronized
        fun end(noteUuid: String): File? {
            val count = counts[noteUuid] ?: return null
            if (count > 1) {
                counts[noteUuid] = count - 1
                return null
            }
            counts.remove(noteUuid)
            return deferred.remove(noteUuid)
        }

        @Synchronized
        fun isRecording(noteUuid: String): Boolean = counts.containsKey(noteUuid)

        /** Garde la suppression pour la fin de l'enregistrement ; faux s'il n'y en a pas. */
        @Synchronized
        private fun deferIfRecording(noteUuid: String, root: File): Boolean {
            if (!counts.containsKey(noteUuid)) return false
            deferred[noteUuid] = root
            return true
        }

        /**
         * Suppression reçue par une synchro : les pièces jointes partent, sauf
         * pendant un enregistrement dans cette note (reportée à sa fin). Vrai
         * si elles sont parties maintenant.
         */
        fun removeAfterSyncDeletion(root: File, noteUuid: String): Boolean {
            if (deferIfRecording(noteUuid, root)) return false
            return removeAllIn(root, noteUuid)
        }

        fun removeAfterSyncDeletion(context: Context, noteUuid: String): Boolean =
            removeAfterSyncDeletion(root(context), noteUuid)

        /**
         * Fin d'un enregistrement ([end]) : la suppression reçue entre-temps est
         * faite si la note est toujours supprimée ([isStillDeleted] : aussi
         * quand sa ligne a disparu). Vrai si le dossier est parti.
         */
        suspend fun finish(noteUuid: String, isStillDeleted: suspend () -> Boolean): Boolean {
            val root = end(noteUuid) ?: return false
            if (!isStillDeleted()) return false
            return removeAllIn(root, noteUuid)
        }
    }

    /** L'image choisie, plus grande que la copie gardée ([maxSide] px), pour en reconnaître le texte. */
    fun decodeForRecognition(context: Context, source: Uri, maxSide: Int): Bitmap? = decode(context, source, maxSide)

    private fun decode(context: Context, source: Uri, maxSide: Int = MAX_SIDE): Bitmap? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            return runCatching {
                ImageDecoder.decodeBitmap(ImageDecoder.createSource(context.contentResolver, source)) { decoder, info, _ ->
                    // Software : indispensable pour compresser en JPEG.
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                    val largest = maxOf(info.size.width, info.size.height)
                    if (largest > maxSide) {
                        val scale = maxSide.toFloat() / largest
                        decoder.setTargetSize((info.size.width * scale).roundToInt(), (info.size.height * scale).roundToInt())
                    }
                }
            }.getOrNull()
        }
        // Android 8–9 : pas d'ImageDecoder ; orientation EXIF non appliquée.
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        context.contentResolver.openInputStream(source)?.use { BitmapFactory.decodeStream(it, null, bounds) } ?: return null
        val largest = maxOf(bounds.outWidth, bounds.outHeight)
        if (largest <= 0) return null
        var sample = 1
        while (largest / (sample * 2) >= maxSide) sample *= 2
        val options = BitmapFactory.Options().apply { inSampleSize = sample }
        return context.contentResolver.openInputStream(source)?.use { BitmapFactory.decodeStream(it, null, options) }
    }
}
