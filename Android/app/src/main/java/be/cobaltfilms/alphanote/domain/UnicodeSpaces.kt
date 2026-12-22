package be.cobaltfilms.alphanote.domain

/**
 * Espaces insécables (U+00A0, U+202F…) lus comme des espaces, pour la lecture
 * seulement : le texte enregistré ne change pas. Sur Mac, `\s` (ICU) les
 * reconnaît déjà ; la JVM non. Une ligne de rappel, de thème ou une demande de
 * la barre se lit ainsi de la même façon partout (docs/vectors/reminder-lines.json,
 * command-bar-v1.json, writing-v1.json).
 */
object UnicodeSpaces {
    private val separators = Regex("\\p{Zs}")

    fun normalized(text: String): String = text.replace(separators, " ")
}
