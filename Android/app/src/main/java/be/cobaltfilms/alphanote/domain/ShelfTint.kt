package be.cobaltfilms.alphanote.domain

import org.json.JSONObject

/**
 * Couleurs des rayons : douze pastels. Chaque rayon en a une d'office, la même
 * sur tous les appareils ; un choix fait ici reste un réglage de cet appareil.
 * [fill] : l'aplat pastel ; [ink] : la même teinte lisible en texte. De nuit,
 * le pastel ([night]) sert aux deux. Mêmes valeurs et mêmes règles côté Apple
 * (`Models/ShelfTint.swift`), vérifiées par docs/vectors/shelf-tints-v1.json.
 */
enum class ShelfTint(val raw: String, val label: String, val fill: Int, val ink: Int, val night: Int) {
    ROUGE("rouge", "Rouge", 0xF4A6A0, 0x963430, 0xF5ABA5),
    ABRICOT("abricot", "Abricot", 0xF7C08A, 0x894A10, 0xF5BE8C),
    JAUNE("jaune", "Jaune", 0xF3D980, 0x76590A, 0xEFD588),
    VERT("vert", "Vert", 0xA9D8A0, 0x2C672B, 0xA8D8A2),
    MENTHE("menthe", "Menthe", 0x9EDCCB, 0x17685A, 0x9ADAC9),
    CIEL("ciel", "Ciel", 0x9FD6EC, 0x17627F, 0x9BD3EA),
    BLEU("bleu", "Bleu", 0xA6C4F5, 0x2C57A8, 0xA5C3F5),
    INDIGO("indigo", "Indigo", 0xB5B6F2, 0x4A49A8, 0xBABAF5),
    VIOLET("violet", "Violet", 0xD2B2EE, 0x74429B, 0xD0B2EE),
    ROSE("rose", "Rose", 0xF3B0CB, 0x983161, 0xF2B0CB),
    BRUN("brun", "Brun", 0xD6BFA6, 0x6F5238, 0xD4BEA6),
    GRIS("gris", "Gris", 0xC3C8CF, 0x555C66, 0xBFC4CB);

    companion object {
        private val known: Map<String, ShelfTint> = listOf(
            "Cuisine" to ABRICOT, "Image & son" to VIOLET, "Argent & papiers" to VERT, "Voyage" to CIEL,
            "Loisirs" to ROSE, "Vie perso" to JAUNE, "Informatique" to BLEU, SensitiveText.SHELF to ROUGE,
        ).associate { (name, tint) -> NoteThemes.key(name) to tint }

        /**
         * Les autres rayons : tirée de leur nom. Le rouge (à sécuriser) et le gris
         * (sans rayon) ont déjà un sens.
         */
        private val pool = listOf(MENTHE, INDIGO, BRUN, CIEL, ROSE, VERT, ABRICOT, VIOLET, BLEU, JAUNE)

        fun original(shelf: String): ShelfTint {
            val key = NoteThemes.key(shelf)
            known[key]?.let { return it }
            // FNV-1a 32 bits, comme côté Apple.
            var hash = -2128831035
            for (byte in key.toByteArray(Charsets.UTF_8)) hash = (hash xor (byte.toInt() and 0xFF)) * 16777619
            return pool[((hash.toLong() and 0xFFFFFFFFL) % pool.size).toInt()]
        }

        /** Choix enregistrés, JSON `{"clé du rayon": "teinte"}`. */
        fun choices(raw: String): Map<String, String> = runCatching {
            val json = JSONObject(raw)
            json.keys().asSequence().associateWith { json.getString(it) }
        }.getOrDefault(emptyMap())

        fun of(shelf: String, choices: Map<String, String>): ShelfTint =
            choices[NoteThemes.key(shelf)]?.let { raw -> entries.firstOrNull { it.raw == raw } } ?: original(shelf)

        /** Réglage après avoir donné [tint] au rayon ; null ou la couleur d'office : le choix est oublié. */
        fun setting(tint: ShelfTint?, shelf: String, raw: String): String {
            val all = choices(raw).toSortedMap()
            if (tint == null || tint == original(shelf)) all.remove(NoteThemes.key(shelf)) else all[NoteThemes.key(shelf)] = tint.raw
            if (all.isEmpty()) return ""
            return all.entries.joinToString(",", "{", "}") { (key, value) -> JSONObject.quote(key) + ":" + JSONObject.quote(value) }
        }
    }
}
