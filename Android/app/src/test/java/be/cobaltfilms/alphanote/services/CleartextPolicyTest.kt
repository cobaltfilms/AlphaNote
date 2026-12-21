package be.cobaltfilms.alphanote.services

import be.cobaltfilms.alphanote.ai.FormulaDraftFeature
import be.cobaltfilms.alphanote.ai.JEVCleartextRefused
import be.cobaltfilms.alphanote.ai.JEVClient
import be.cobaltfilms.alphanote.ai.JEVConfig
import be.cobaltfilms.alphanote.ai.JEVOutcome
import be.cobaltfilms.alphanote.ai.ModeRoutingFeature
import be.cobaltfilms.alphanote.ai.OkHttpJEVTransport
import be.cobaltfilms.alphanote.sync.NextcloudClientException
import be.cobaltfilms.alphanote.sync.NextcloudWebDavClient
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Où l'app accepte http:// : Nextcloud jamais (sauf boucle locale), JEV seulement en local. */
class CleartextPolicyTest {

    /**
     * Classement des hôtes : mêmes cas que CleartextPolicyTests.swift
     * (docs/vectors/cleartext-hosts.json). Les écritures numériques que le
     * résolveur peut lire comme une adresse IPv4 publique (« 134744072 » =
     * 8.8.8.8, « 010.0.0.1 » = 8.0.0.1 en octal) ou qui ne sont pas dans les
     * plages locales IPv6 (« fc::1 » = 00fc::1) ne sont jamais locales.
     */
    @Test
    fun hostClassesFollowTheSharedVectors() {
        val vectors = vectors("cleartext-hosts.json")
        val failures = mutableListOf<String>()
        fun each(key: String, check: (String) -> Boolean) {
            val hosts = vectors.getJSONArray(key)
            assertTrue(key, hosts.length() > 0)
            for (index in 0 until hosts.length()) {
                val host = hosts.getString(index)
                if (!check(host)) failures += "$key : « $host »"
            }
        }
        each("local") { CleartextPolicy.isLocalNetwork(it) }
        each("public") { !CleartextPolicy.isLocalNetwork(it) && !CleartextPolicy.isLoopback(it) }
        each("loopback") { CleartextPolicy.isLoopback(it) && CleartextPolicy.isLocalNetwork(it) }
        each("notLoopback") { !CleartextPolicy.isLoopback(it) }
        assertTrue(failures.joinToString("\n"), failures.isEmpty())
    }

    private fun vectors(name: String): JSONObject {
        var folder: File? = File(System.getProperty("user.dir") ?: ".").absoluteFile
        while (folder != null) {
            val file = File(folder, "docs/vectors/$name")
            if (file.isFile) return JSONObject(file.readText())
            folder = folder.parentFile
        }
        throw AssertionError("docs/vectors/$name introuvable depuis ${System.getProperty("user.dir")}")
    }

    @Test
    fun nextcloudOverHttpIsRefusedExceptLoopback() {
        assertThrows(NextcloudClientException.InsecureServerUrl::class.java) {
            NextcloudWebDavClient("http://cloud.example.com", "paul", "secret")
        }
        assertThrows(NextcloudClientException.InsecureServerUrl::class.java) {
            NextcloudWebDavClient("http://192.168.1.10/nextcloud", "paul", "secret")
        }
        NextcloudWebDavClient("https://cloud.example.com", "paul", "secret")
        NextcloudWebDavClient("http://localhost:8080", "paul", "secret")
    }

    @Test
    fun jevOverHttpToAPublicHostIsRefusedBeforeSending() {
        assertThrows(JEVCleartextRefused::class.java) {
            runBlocking { OkHttpJEVTransport.post("http://jev.example.com/v1/decision", "{}", 1000, mapOf("CF-Access-Client-Secret" to "x")) }
        }
    }

    /** Adresse JEV saisie : en clair seulement vers le réseau local (mêmes cas que CleartextPolicyTests.swift). */
    @Test
    fun jevAddressesOverHttpMustBeLocal() {
        for (url in listOf("https://jev.example.org", "http://192.168.1.20:8096", "http://[fd12:3456::1]:8096",
            "http://100.64.0.7:8096", "http://jev.tail1234.ts.net", "http://serveur.local:8096", "HTTP://localhost:8096", "")) {
            assertNull(url, CleartextPolicy.jevRefusal(url))
        }
        for (url in listOf("http://jev.example.org", "http://8.8.8.8:8096", "http://134744072", "http://[2001:db8::1]:8096")) {
            assertEquals(url, CleartextPolicy.JEV_HTTP_REFUSED, CleartextPolicy.jevRefusal(url))
        }
    }

    /**
     * Adresse saisie sans http:// ni https:// (« jev.local:8096 ») : le message
     * dit ce qui manque, dans les réglages comme à l'envoi (w5-s2) ; avant, les
     * réglages ne disaient rien et la demande finissait en « n'a pas répondu ».
     */
    @Test
    fun jevAddressWithoutSchemeAsksForOne() {
        val addresses = vectors("cleartext-hosts.json").getJSONArray("jevWithoutScheme")
        assertTrue(addresses.length() > 0)
        for (index in 0 until addresses.length()) {
            val address = addresses.getString(index)
            assertEquals(address, CleartextPolicy.JEV_SCHEME_MISSING, CleartextPolicy.jevRefusal(address))
        }
        // Le même message à l'envoi, avant tout appel réseau, pour chaque adresse.
        for (index in 0 until addresses.length()) {
            val address = addresses.getString(index)
            val config = JEVConfig(address, 1000)
            val outcome = runBlocking {
                JEVClient.decider(config, ModeRoutingFeature.instructions, ModeRoutingFeature.schema, listOf("minuteur 5 minutes"))
            }
            assertEquals(address, CleartextPolicy.JEV_SCHEME_MISSING, (outcome as? JEVOutcome.Erreur)?.message)
            val formula = runBlocking { FormulaDraftFeature.draft("aire d'un carré de côté 2", config, OkHttpJEVTransport) }
            assertEquals(address, CleartextPolicy.JEV_SCHEME_MISSING, (formula as? JEVOutcome.Erreur)?.message)
        }
    }
}
