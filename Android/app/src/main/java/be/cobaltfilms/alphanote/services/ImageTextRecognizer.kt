package be.cobaltfilms.alphanote.services

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume

/** Moteur de reconnaissance du texte d'une image, sur l'appareil (décision 10). */
fun interface ImageTextRecognizer {
    /** Le texte brut reconnu (lignes séparées par des fins de ligne), ou null. */
    suspend fun recognize(context: Context, source: Uri): String?
}

/**
 * Google ML Kit, modèle latin EMBARQUÉ dans l'app (com.google.mlkit:text-recognition) :
 * aucun téléchargement par les services Play ; ni l'image ni le texte ne sont
 * envoyés. Les statistiques d'usage d'ML Kit n'ont pas de transport (backend
 * « cct » retiré du manifeste, vérifié au build) : elles sont jetées sur l'appareil.
 */
object MlKitImageTextRecognizer : ImageTextRecognizer {
    /** Le plus grand côté donné au moteur : une photo de 48 Mpx ne tient pas en mémoire. */
    const val MAX_SIDE = 2560

    /** Un seul moteur pour toute l'app (le créer charge le modèle). */
    private val recognizer: TextRecognizer by lazy { TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS) }

    override suspend fun recognize(context: Context, source: Uri): String? {
        val bitmap = decode(context, source) ?: return null
        val image = runCatching { InputImage.fromBitmap(bitmap, 0) }.getOrElse { bitmap.recycle(); return null }
        return suspendCancellableCoroutine { cont ->
            // Le bitmap n'est rendu qu'une fois ML Kit fini, même si la demande a été annulée entre-temps.
            recognizer.process(image)
                .addOnCompleteListener { task ->
                    bitmap.recycle()
                    if (cont.isActive) cont.resume(if (task.isSuccessful) task.result?.text else null)
                }
        }
    }

    private fun decode(context: Context, source: Uri): Bitmap? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            return be.cobaltfilms.alphanote.domain.NoteAttachments.decodeForRecognition(context, source, MAX_SIDE)
        }
        // Android 8 : pas d'ImageDecoder. Côté borné par inSampleSize, orientation EXIF appliquée à la main.
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        runCatching { context.contentResolver.openInputStream(source)?.use { BitmapFactory.decodeStream(it, null, bounds) } }
        val largest = maxOf(bounds.outWidth, bounds.outHeight)
        if (largest <= 0) return null
        var sample = 1
        while (largest / sample > MAX_SIDE) sample *= 2
        val decoded = runCatching {
            context.contentResolver.openInputStream(source)?.use { BitmapFactory.decodeStream(it, null, BitmapFactory.Options().apply { inSampleSize = sample }) }
        }.getOrNull() ?: return null
        val orientation = runCatching {
            context.contentResolver.openInputStream(source)?.use { ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL) }
        }.getOrNull() ?: ExifInterface.ORIENTATION_NORMAL
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.postScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> { matrix.postRotate(90f); matrix.postScale(-1f, 1f) }
            ExifInterface.ORIENTATION_TRANSVERSE -> { matrix.postRotate(270f); matrix.postScale(-1f, 1f) }
            else -> return decoded
        }
        val rotated = runCatching { Bitmap.createBitmap(decoded, 0, 0, decoded.width, decoded.height, matrix, true) }.getOrNull() ?: return decoded
        if (rotated !== decoded) decoded.recycle()
        return rotated
    }
}
