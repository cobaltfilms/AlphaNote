package be.cobaltfilms.alphanote.services

import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import java.util.Locale

/**
 * Où AlphaNote accepte de parler en clair (`http://`).
 *
 * Le manifeste laisse le trafic en clair ouvert parce que deux usages en ont
 * réellement besoin — la synchro Wi-Fi avec le Mac et un serveur JEV du réseau
 * local ou de Tailscale — et qu'Android ne sait pas l'autoriser par plage
 * d'adresses (network_security_config ne connaît que des noms de domaine).
 * C'est donc ici que l'app le borne :
 * - Nextcloud : jamais en clair (identifiants + notes), sauf boucle locale ;
 * - JEV : en clair seulement vers une adresse locale ou Tailscale.
 */
object CleartextPolicy {

    const val NEXTCLOUD_HTTP_REFUSED =
        "Nextcloud doit être en https:// : en http://, le mot de passe d'application et les notes circuleraient en clair."
    const val JEV_HTTP_REFUSED =
        "En http://, le serveur JEV doit être sur le réseau local ou Tailscale ; sinon, utilisez https://."
    /** Adresse saisie sans http:// ni https:// (« jev.local:8096 ») (w5-s2). */
    const val JEV_SCHEME_MISSING = "L'adresse du serveur JEV doit commencer par http:// ou https://."

    /**
     * Message de refus pour une adresse JEV saisie (réglages) ou appelée, sinon
     * null (vide, https://, ou http:// vers le réseau local). Même règle que
     * `CleartextPolicy.jevRefusal` côté macOS.
     */
    fun jevRefusal(url: String): String? {
        val trimmed = url.trim()
        if (trimmed.isEmpty()) return null
        val lowered = trimmed.lowercase(Locale.ROOT)
        if (lowered.startsWith("https://")) return null
        if (!lowered.startsWith("http://")) return JEV_SCHEME_MISSING
        val host = trimmed.toHttpUrlOrNull()?.host ?: return JEV_HTTP_REFUSED
        return if (isLocalNetwork(host)) null else JEV_HTTP_REFUSED
    }

    /** `localhost`, 127.0.0.0/8, ::1. */
    fun isLoopback(host: String): Boolean {
        val h = normalize(host)
        if (h == "localhost" || h.endsWith(".localhost") || h == "::1") return true
        return ipv4(h)?.let { it[0] == 127 } ?: false
    }

    /**
     * Boucle locale, réseau privé (RFC 1918, lien local, IPv6 ULA / lien local),
     * Tailscale (100.64.0.0/10, `*.ts.net`), noms mDNS `.local`, `.home.arpa`,
     * ou nom sans point. Aucun appel DNS : un nom public qui pointe vers une
     * adresse privée n'en fait pas partie.
     */
    fun isLocalNetwork(host: String): Boolean {
        val h = normalize(host)
        if (h.isEmpty()) return false
        if (isLoopback(h)) return true
        ipv4(h)?.let { (a, b) ->
            return a == 10 ||
                (a == 172 && b in 16..31) ||
                (a == 192 && b == 168) ||
                (a == 169 && b == 254) ||
                (a == 100 && b in 64..127)
        }
        if (':' in h) {
            // fc00::/7 et fe80::/10 : le premier groupe a ses quatre chiffres
            // (« fc::1 » est 00fc::1, pas une adresse locale unique).
            if (h.substringBefore(':').length != 4) return false
            return h.startsWith("fc") || h.startsWith("fd") ||
                h.startsWith("fe8") || h.startsWith("fe9") || h.startsWith("fea") || h.startsWith("feb")
        }
        // « 134744072 », « 0x8080808 », « 010.0.0.1 », « 127.1 » : pas des noms
        // locaux. Le résolveur peut les lire comme une adresse IPv4 écrite à
        // l'ancienne (ici 8.8.8.8, 8.0.0.1…), donc publique.
        if (isNumericForm(h)) return false
        return '.' !in h || h.endsWith(".local") || h.endsWith(".home.arpa") || h.endsWith(".ts.net")
    }

    /** Hôte fait seulement de nombres (décimal, octal « 0… », hexadécimal « 0x… »), avec ou sans points. */
    private fun isNumericForm(host: String): Boolean =
        host.split('.').all { part ->
            part.isNotEmpty() && (part.all { it in '0'..'9' } ||
                (part.startsWith("0x") && part.drop(2).all { it in '0'..'9' || it in 'a'..'f' }))
        }

    private fun normalize(host: String): String =
        host.trim().removePrefix("[").removeSuffix("]").trimEnd('.').lowercase(Locale.ROOT)

    private fun ipv4(host: String): List<Int>? {
        val parts = host.split('.')
        if (parts.size != 4) return null
        // Décimal strict : ni signe, ni zéro de tête (« 010 » serait de l'octal
        // pour le résolveur, donc une autre adresse que celle classée ici).
        val bytes = parts.map { part ->
            if (part.isEmpty() || part.length > 3 || !part.all { it in '0'..'9' } || (part.length > 1 && part[0] == '0')) return null
            part.toInt().takeIf { it <= 255 } ?: return null
        }
        return bytes
    }
}
