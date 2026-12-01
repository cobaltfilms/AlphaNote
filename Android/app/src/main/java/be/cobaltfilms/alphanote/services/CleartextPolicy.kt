package be.cobaltfilms.alphanote.services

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
            return h.startsWith("fc") || h.startsWith("fd") ||
                h.startsWith("fe8") || h.startsWith("fe9") || h.startsWith("fea") || h.startsWith("feb")
        }
        return '.' !in h || h.endsWith(".local") || h.endsWith(".home.arpa") || h.endsWith(".ts.net")
    }

    private fun normalize(host: String): String =
        host.trim().removePrefix("[").removeSuffix("]").trimEnd('.').lowercase(Locale.ROOT)

    private fun ipv4(host: String): List<Int>? {
        val parts = host.split('.')
        if (parts.size != 4) return null
        val bytes = parts.map { part -> part.toIntOrNull()?.takeIf { part.isNotEmpty() && part.length <= 3 && it in 0..255 } ?: return null }
        return bytes
    }
}
