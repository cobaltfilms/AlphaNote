package be.cobaltfilms.alphanote.reminders

import java.time.LocalDateTime
import java.time.format.DateTimeFormatter

/**
 * Texte d'une notification de rappel (et de sa notification « manqué »), le
 * même que sur Mac et iPhone (Reminders/ReminderNotificationText.swift) :
 * docs/vectors/reminder-notifications.json.
 *
 * Décision 7 : sans le réglage « Afficher le texte des rappels sur l'écran
 * verrouillé » (désactivé par défaut), ni les mots du rappel ni le titre de la
 * note ne sont postés : [title] est « Rappel AlphaNote », partout, même
 * téléphone déverrouillé. [publicVisibility] : VISIBILITY_PUBLIC seulement
 * quand les mots sont permis (le contenu est sinon générique de toute façon).
 */
data class ReminderNotificationText(val title: String, val body: String, val publicVisibility: Boolean) {
    companion object {
        const val GENERIC_TITLE = "Rappel AlphaNote"
        private val CLOCK = DateTimeFormatter.ofPattern("HH:mm")

        /** « Rappel de 09:00 ». */
        fun body(at: LocalDateTime): String = "Rappel de ${at.format(CLOCK)}"

        fun build(words: String, at: LocalDateTime, showWords: Boolean): ReminderNotificationText =
            build(words, body(at), showWords)

        /** [body] donné : un rappel manqué garde son texte (« Rappel de 09:00 manqué — … »), jamais les mots. */
        fun build(words: String, body: String, showWords: Boolean): ReminderNotificationText =
            ReminderNotificationText(if (showWords) words.trim().ifEmpty { "Rappel" } else GENERIC_TITLE, body, showWords)
    }
}

/**
 * Texte des notifications de minuteur et d'alarme (sonnerie, manqué) : le
 * titre de la note n'y est que si le réglage de la décision 7 le permet.
 */
object TimerNotificationText {
    /** Le texte sous « Minuteur terminé » / « Alarme 07:00 » : le titre de la note, ou « AlphaNote ». */
    fun ringing(noteTitle: String?, showWords: Boolean): String =
        noteTitle?.trim()?.ifEmpty { null }?.takeIf { showWords } ?: "AlphaNote"

    /** « Dentiste — le téléphone était éteint », ou sans le titre. */
    fun missed(noteTitle: String, showWords: Boolean): String =
        listOfNotNull(noteTitle.trim().ifEmpty { null }?.takeIf { showWords }, "le téléphone était éteint").joinToString(" — ")
}
