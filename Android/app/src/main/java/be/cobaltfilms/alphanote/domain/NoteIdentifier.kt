package be.cobaltfilms.alphanote.domain

import java.security.MessageDigest

/**
 * Identifiants venus de l'extérieur (synchro Wi-Fi, Nextcloud, restauration).
 *
 * L'UUID d'une note devient un nom de dossier (`attachments/<uuid>/`) et un nom
 * de fichier distant (`notes/<uuid>.json`) ; le nom d'une pièce jointe devient
 * un nom de fichier. Une valeur comme `../../databases` ferait sortir une
 * suppression du dossier des pièces jointes. Tout ce qui entre passe par ici,
 * et les fonctions qui touchent au disque ([NoteAttachments]) revérifient.
 *
 * Mêmes règles que la version Apple (`Models/NoteIdentifier.swift`).
 */
object NoteIdentifier {
    const val MAX_UUID_LENGTH = 100
    const val MAX_ATTACHMENT_NAME_LENGTH = 200

    // Regex.matches exige que toute la chaîne corresponde (pas de « $ » qui
    // tolérerait un saut de ligne final).
    private val uuidPattern = Regex("[a-z0-9_-]{1,$MAX_UUID_LENGTH}")
    private val attachmentPattern = Regex("[A-Za-z0-9_-][A-Za-z0-9._-]{0,${MAX_ATTACHMENT_NAME_LENGTH - 1}}")

    /**
     * `^[a-z0-9_-]{1,100}$`. Minuscules seulement : le disque d'un Mac ne
     * distingue pas la casse, et une note d'UUID `ABC…` y partagerait le
     * dossier de pièces jointes de la note `abc…`. AlphaNote n'a jamais créé
     * que des UUID en minuscules ; une seule écriture est admise, partout.
     */
    fun isValidUuid(uuid: String): Boolean = uuidPattern.matches(uuid)

    /**
     * `^[A-Za-z0-9_-][A-Za-z0-9._-]{0,199}$` : pas de point initial, donc ni
     * « . », ni « .. », ni fichier caché ; pas de séparateur de chemin.
     */
    fun isValidAttachmentName(name: String): Boolean = attachmentPattern.matches(name)

    /**
     * UUID de remplacement d'une note mise en quarantaine parce que le sien
     * n'est pas valide. Calculé à partir de l'ancien : deux appareils qui ont
     * reçu la même note lui donnent le même, sans créer de doublon.
     */
    fun quarantineUuid(uuid: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(uuid.toByteArray(Charsets.UTF_8))
        return "q-" + digest.take(16).joinToString("") { "%02x".format(it) }
    }

    /**
     * Notes à renuméroter : celles dont l'UUID n'est pas valide, avec leur
     * nouvel UUID (jamais un UUID déjà pris). Pur, pour les tests.
     */
    fun quarantinePlan(uuidsById: List<Pair<Long, String>>): Map<Long, String> {
        val taken = uuidsById.map { it.second }.toMutableSet()
        val plan = LinkedHashMap<Long, String>()
        for ((id, uuid) in uuidsById) {
            if (isValidUuid(uuid)) continue
            var replacement = quarantineUuid(uuid)
            if (!taken.add(replacement)) {
                replacement = java.util.UUID.randomUUID().toString().lowercase()
                taken.add(replacement)
            }
            plan[id] = replacement
        }
        return plan
    }
}
