package be.cobaltfilms.alphanote.model

import androidx.room.ColumnInfo
import androidx.room.Entity
import be.cobaltfilms.alphanote.domain.NoteShelves
import be.cobaltfilms.alphanote.vault.VaultEnvelope
import androidx.room.PrimaryKey
import java.util.UUID

/**
 * Entité Room représentant une note AlphaNote.
 * Portage fidèle de Models/Note.swift (macOS).
 *
 * La note est stockée en SQLite via Room.
 * Le mot-clé (keyword) détermine le mode d'affichage : math, list, code, timer.
 */
@Entity(tableName = "note")
data class Note(
    @PrimaryKey(autoGenerate = true)
    val id: Long = 0,
    val uuid: String = UUID.randomUUID().toString().lowercase(),
    val content: String = "",
    val keyword: String = "",
    val title: String = "",
    val position: Int = 0,
    val isPinned: Boolean = false,
    val archived: Boolean = false,
    val isDeleted: Boolean = false,
    val deletedAt: Long? = null,
    val lastSyncedAt: Long? = null,
    val lastModifiedByDeviceId: String = "",
    /**
     * Étagère (thème) de la note, hors de son texte ([NoteShelves]) ; "" : pas
     * d'étagère. Jamais de nom pour une note du coffre. Écrite seulement par
     * [be.cobaltfilms.alphanote.data.NoteDao.setShelf], la migration et la
     * fusion d'une synchro : une mise à jour ordinaire ne la touche pas.
     *
     * Colonne `aiSummary` de la 0.7.0, jamais écrite jusque-là : réutilisée
     * pour garder le schéma Room (et son hachage) de la 0.7.0, sans migration
     * ni effacement, même en revenant à la 0.7.0 (RoomSchemaLockTest).
     */
    @ColumnInfo(name = "aiSummary") val shelf: String = "",
    /**
     * Date du dernier rangement (ms), null : jamais rangée. Ranger ne touche ni
     * `updatedAt` ni `lastModifiedByDeviceId`. Colonne `aiLastProcessedAt` de la 0.7.0.
     */
    @ColumnInfo(name = "aiLastProcessedAt") val shelfUpdatedAt: Long? = null,
    val createdAt: Long = System.currentTimeMillis(),
    val updatedAt: Long = System.currentTimeMillis()
) {

    /** Nom de l'étagère, null : aucune (jamais pour une note du coffre). */
    val shelfName: String?
        get() = if (isVault || shelfUpdatedAt == null) null else NoteShelves.normalizedName(shelf)

    /** Note sécurisée (« vault » en première ligne, ou corps déjà chiffré). */
    val isVault: Boolean
        get() = keyword == VaultEnvelope.KEYWORD || VaultEnvelope.isSealed(content)

    /**
     * Détecte le mot-clé à partir du contenu.
     * - Première ligne = "math", "list", "code", "timer" → keyword
     * - Format "keyword: titre" → keyword extrait
     * - Sinon → keyword vide (mode plain)
     *
     * Première ligne lue comme sur macOS/iOS (docs/vectors/note-headers.json) :
     * elle s'arrête à toute fin de ligne (U+2028 compris), sinon « vault » suivi
     * d'un U+2028, note sécurisée sur le Mac, était écrite en clair ici.
     */
    fun detectKeyword(): String = detectedKeyword(content)

    companion object {
        /** Mots-clés connus — correspondent aux modes d'affichage */
        val knownKeywords: Set<String> = setOf("math", "list", "code", "timer", VaultEnvelope.KEYWORD)

        /** Mot-clé (mode) que donne la première ligne de [content], "" : texte ordinaire. */
        fun detectedKeyword(content: String): String {
            val rawFirstLine = trimHeaderSpaces(VaultEnvelope.header(content))
            val firstLine = rawFirstLine.lowercase()

            if (knownKeywords.contains(firstLine)) {
                return firstLine
            }

            val colonIndex = rawFirstLine.indexOf(':')
            if (colonIndex >= 0) {
                val possibleKeyword = trimHeaderSpaces(rawFirstLine.substring(0, colonIndex)).lowercase()
                if (knownKeywords.contains(possibleKeyword)) {
                    return possibleKeyword
                }
            }

            return ""
        }
    }

    /**
     * Titre effectif : utilise le champ `title` s'il est renseigné,
     * sinon extrait la première ligne significative du contenu.
     * Lignes et espaces lus comme sur macOS/iOS (docs/vectors/note-headers.json,
     * « titles ») : une ligne s'arrête aussi à U+2028 ou NEL.
     */
    val effectiveTitle: String
        get() {
            val explicitTitle = title.trim(::isAppleWhitespaceOrNewline)
            if (explicitTitle.isNotEmpty()) {
                return explicitTitle
            }

            val firstNonEmpty = content.split(*APPLE_LINE_TERMINATORS)
                .map { it.trim(::isAppleWhitespaceOrNewline) }
                .firstOrNull { it.isNotEmpty() } ?: return ""

            val colonIndex = firstNonEmpty.indexOf(':')
            if (colonIndex >= 0) {
                val possibleKeyword = trimHeaderSpaces(firstNonEmpty.substring(0, colonIndex)).lowercase()
                if (knownKeywords.contains(possibleKeyword)) {
                    val customTitle = firstNonEmpty.substring(colonIndex + 1).trim(::isAppleWhitespaceOrNewline)
                    return customTitle.ifEmpty { possibleKeyword }
                }
            }

            return firstNonEmpty
        }
}

/** Fins de ligne de CharacterSet.newlines (comme [VaultEnvelope.isLineTerminator]), pour découper le texte. */
private val APPLE_LINE_TERMINATORS = charArrayOf('\u000A', '\u000B', '\u000C', '\u000D', '\u0085', '\u2028', '\u2029')

/** Espace de CharacterSet.whitespaces côté Apple : tabulation, espaces Unicode Zs (insécable compris) et U+200B. */
internal fun isAppleWhitespace(c: Char): Boolean =
    c == '\t' || c == ' ' || c == '\u00A0' || c == '\u1680' || c in '\u2000'..'\u200B' || c == '\u202F' || c == '\u205F' || c == '\u3000'

/** CharacterSet.whitespacesAndNewlines côté Apple (U+001C à U+001F n'en sont pas, NEL en est). */
internal fun isAppleWhitespaceOrNewline(c: Char): Boolean = isAppleWhitespace(c) || VaultEnvelope.isLineTerminator(c)

/**
 * Espaces autour de l'en-tête : exactement CharacterSet.whitespaces côté Apple
 * (tabulation, espaces Unicode Zs dont l'insécable, et U+200B), rien d'autre.
 */
private fun trimHeaderSpaces(text: String): String = text.trim(::isAppleWhitespace)
