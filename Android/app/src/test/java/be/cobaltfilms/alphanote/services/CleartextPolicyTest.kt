package be.cobaltfilms.alphanote.services

import be.cobaltfilms.alphanote.ai.JEVCleartextRefused
import be.cobaltfilms.alphanote.ai.OkHttpJEVTransport
import be.cobaltfilms.alphanote.sync.NextcloudClientException
import be.cobaltfilms.alphanote.sync.NextcloudWebDavClient
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** Où l'app accepte http:// : Nextcloud jamais (sauf boucle locale), JEV seulement en local. */
class CleartextPolicyTest {

    @Test
    fun localNetworkHosts() {
        for (host in listOf("localhost", "127.0.0.1", "::1", "[::1]", "10.0.0.5", "172.16.0.1", "172.31.255.255",
            "192.168.3.169", "169.254.1.1", "100.95.198.127", "fd12:3456::1", "fe80::1", "jev", "mac-studio.local",
            "nas.home.arpa", "jev.tail1234.ts.net")) {
            assertTrue(host, CleartextPolicy.isLocalNetwork(host))
        }
    }

    @Test
    fun publicHostsAreNotLocal() {
        for (host in listOf("jev.cobaltfilms.be", "example.com", "8.8.8.8", "172.32.0.1", "100.128.0.1", "192.169.0.1",
            "2001:db8::1", "", "256.1.1.1", "1.2.3", "local.example.com")) {
            assertFalse(host, CleartextPolicy.isLocalNetwork(host))
        }
    }

    /**
     * Écritures que le résolveur peut lire comme une adresse IPv4 publique
     * (« 134744072 » = 8.8.8.8, « 010.0.0.1 » = 8.0.0.1 en octal) ou qui ne
     * sont pas dans les plages locales IPv6 (« fc::1 » = 00fc::1) : jamais
     * classées locales, donc jamais en clair.
     */
    @Test
    fun numericLookalikesAreNotLocal() {
        for (host in listOf("134744072", "0x8080808", "010.0.0.1", "0177.0.0.1", "127.1", "8.8.2056", "0x8.0x8.0x8.0x8",
            "+10.0.0.1", "fc::1", "fd::1", "fe8::1")) {
            assertFalse(host, CleartextPolicy.isLocalNetwork(host))
            assertFalse(host, CleartextPolicy.isLoopback(host))
        }
        for (host in listOf("nas2", "jev", "10.0.0.5", "100.64.0.1", "fd00::1", "fe80::1", "fc00::1")) {
            assertTrue(host, CleartextPolicy.isLocalNetwork(host))
        }
    }

    @Test
    fun loopbackOnly() {
        assertTrue(CleartextPolicy.isLoopback("localhost"))
        assertTrue(CleartextPolicy.isLoopback("127.0.0.1"))
        assertFalse(CleartextPolicy.isLoopback("192.168.1.10"))
        assertFalse(CleartextPolicy.isLoopback("cloud.example.com"))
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
}
