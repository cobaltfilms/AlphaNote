package be.cobaltfilms.alphanote.ai

import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import be.cobaltfilms.alphanote.services.MemoryPasswordSlot
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/**
 * Jeton Cloudflare Access : si le Keystore refuse le secret, rien n'est
 * enregistré, l'ancien jeton reste entier, et l'appelant le sait.
 */
class AISettingsRepositoryTest {
    @get:Rule val folder = TemporaryFolder()

    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private val secret = MemoryPasswordSlot()
    private val repository by lazy {
        AISettingsRepository(PreferenceDataStoreFactory.create(scope = scope) { File(folder.root, "ai.preferences_pb") }, secret)
    }

    @After
    fun tearDown() = scope.cancel()

    @Test
    fun refusedSecretKeepsThePreviousTokenWhole() = runBlocking {
        assertTrue(repository.setAccessToken("ancien-id", "ancien-secret"))

        secret.works = false
        assertFalse(repository.setAccessToken("nouvel-id", "nouveau-secret"))

        val current = repository.current()
        assertEquals("ancien-id", current.accessClientId)
        assertEquals("ancien-secret", current.accessClientSecret)
        assertEquals(
            mapOf("CF-Access-Client-Id" to "ancien-id", "CF-Access-Client-Secret" to "ancien-secret"),
            current.accessHeaders
        )
    }

    @Test
    fun refusedFirstSecretLeavesNoHalfToken() = runBlocking {
        secret.works = false
        assertFalse(repository.setAccessToken("id", "secret"))

        val current = repository.current()
        assertEquals("", current.accessClientId)
        assertEquals("", current.accessClientSecret)
        assertTrue(current.accessHeaders.isEmpty())
    }

    @Test
    fun storedSecretUpdatesBoth() = runBlocking {
        assertTrue(repository.setAccessToken(" id ", " secret "))
        val current = repository.current()
        assertEquals("id", current.accessClientId)
        assertEquals("secret", current.accessClientSecret)
    }

    /** Effacer le jeton ne demande rien au Keystore : possible même s'il refuse. */
    @Test
    fun blankSecretClearsTheTokenEvenWhenTheKeystoreRefuses() = runBlocking {
        assertTrue(repository.setAccessToken("id", "secret"))
        secret.works = false
        assertTrue(repository.setAccessToken("", ""))
        assertNull(secret.value)
        assertEquals("", repository.current().accessClientId)
    }

    /**
     * Le Keystore refuse de lire le secret (pas prêt au démarrage, clé
     * invalidée) : la demande ne part pas sans jeton, le message dit pourquoi,
     * et le refus n'est pas gardé — la demande suivante relit et emporte le
     * jeton. Même cas que JEVClientTests.testRefusedReadIsRetriedAtTheNextRequest (Swift).
     */
    @Test
    fun refusedSecretReadIsNeverKeptAndTheNextRequestCarriesTheToken() = runBlocking {
        JevReachability.forget()
        repository.setEnabled(true)
        repository.setJevUrl("https://jev.example.org")
        assertTrue(repository.setAccessToken("id", "secret"))
        val sent = mutableListOf<Map<String, String>>()
        val transport = JEVTransport { _, body, _, headers ->
            sent += headers
            val contexts = org.json.JSONObject(body).getJSONArray("contexts").length()
            val results = org.json.JSONArray()
            repeat(contexts) { results.put(org.json.JSONObject().put("decision", org.json.JSONObject().put("mode", "math"))) }
            org.json.JSONObject().put("results", results).toString()
        }

        secret.readFails = true
        // Ce que l'écran garde (NoteViewModel._aiSettings), lu pendant le refus.
        val held = repository.current()
        assertTrue(held.accessSecretRefused)
        assertEquals(AISettingsRepository.ACCESS_SECRET_READ_REFUSED, held.config?.accessRefusal)
        val stillRefused = repository.forRequest(held)
        for (outcome in listOf(
            JEVClient.decider(stillRefused.config!!, ModeRoutingFeature.instructions, ModeRoutingFeature.schema, listOf("2+2"), transport),
            FormulaDraftFeature.draft("aire d'un cercle de rayon 3", stillRefused.config!!, transport)
        )) {
            assertEquals(JEVOutcome.Erreur(AISettingsRepository.ACCESS_SECRET_READ_REFUSED), outcome)
        }
        assertTrue("rien ne part sans le jeton", sent.isEmpty())
        // La barre de commande le dit, et le modèle local prend le relais.
        assertEquals(AISettingsRepository.ACCESS_SECRET_READ_REFUSED,
            ModeRoutingFeature.route("2+2", null, stillRefused.config, transport).echec)
        assertTrue(sent.isEmpty())

        secret.readFails = false
        val readsBefore = secret.reads
        val next = repository.forRequest(held)
        assertTrue("relu à la demande suivante", secret.reads > readsBefore)
        assertFalse(next.accessSecretRefused)
        assertTrue(JEVClient.decider(next.config!!, ModeRoutingFeature.instructions, ModeRoutingFeature.schema, listOf("2+2"), transport) is JEVOutcome.Ok)
        assertEquals(mapOf("CF-Access-Client-Id" to "id", "CF-Access-Client-Secret" to "secret"), sent.single())
        // Lecture réussie : pas relue à chaque demande.
        val readsAfter = secret.reads
        assertTrue(repository.forRequest(next) === next)
        assertEquals(readsAfter, secret.reads)
        JevReachability.forget()
    }

    /**
     * « Enregistrer » avec le champ secret vide parce que le Keystore n'a pas
     * donné le secret : le secret enregistré reste (sinon une lecture refusée
     * effacerait le jeton).
     */
    @Test
    fun savingAnEmptySecretFieldAfterARefusedReadKeepsTheSecret() = runBlocking {
        assertTrue(repository.setAccessToken("id", "secret"))
        secret.readFails = true
        assertTrue(repository.current().accessSecretRefused)
        assertTrue(repository.setAccessToken("id", ""))
        assertEquals("secret", secret.value)
        secret.readFails = false
        assertEquals("secret", repository.current().accessClientSecret)
        // Un autre identifiant, ou aucun : effacer reste possible.
        secret.readFails = true
        assertTrue(repository.setAccessToken("", ""))
        assertNull(secret.value)
    }

    /** Sans identifiant, pas de jeton à demander : un refus du Keystore ne bloque rien. */
    @Test
    fun refusedReadWithoutClientIdBlocksNothing() = runBlocking {
        repository.setEnabled(true)
        repository.setJevUrl("http://jev.local:8096")
        secret.readFails = true
        val current = repository.current()
        assertFalse(current.accessSecretRefused)
        assertNull(current.config?.accessRefusal)
    }

    /** « Tester » prend le secret saisi : un refus de lecture ne s'y applique pas. */
    @Test
    fun typedSecretIsTestedEvenAfterARefusedRead() {
        val held = AISettings(enabled = true, jevUrl = "https://jev.example.org", accessClientId = "id", accessSecretRefused = true)
        assertEquals(AISettingsRepository.ACCESS_SECRET_READ_REFUSED, held.config?.accessRefusal)
        val typed = held.typed("https://jev.example.org", "id", "secret", "20").config
        assertNull(typed?.accessRefusal)
        assertEquals(mapOf("CF-Access-Client-Id" to "id", "CF-Access-Client-Secret" to "secret"), typed?.headers)
    }

    /** « Envoyer à JEV les demandes non reconnues » : coupé par défaut, gardé une fois activé (décision 5). */
    @Test
    fun unrecognisedRequestsStayOnThePhoneByDefault() = runBlocking {
        assertFalse(repository.current().sendUnrecognisedToJev)
        repository.setSendUnrecognisedToJev(true)
        assertTrue(repository.current().sendUnrecognisedToJev)
    }

    /** Le moteur affiché est celui qui sert vraiment : sans URL, le modèle local classe (ai-20). */
    @Test
    fun engineLabelsFollowTheConfiguration() {
        assertEquals("Modèle local", AISettings(enabled = false, jevUrl = "https://jev.test").classificationEngine.first)
        assertEquals("Modèle local (aucune URL)", AISettings(enabled = true, jevUrl = " ").classificationEngine.first)
        // JEV ne suggère que si le réglage le permet (décision 5) ; sinon le modèle local.
        assertEquals("Modèle local", AISettings(enabled = true, jevUrl = "https://jev.test").classificationEngine.first)
        assertEquals("Serveur JEV", AISettings(enabled = true, jevUrl = "https://jev.test", sendUnrecognisedToJev = true).classificationEngine.first)
        assertEquals("Indisponible", AISettings(enabled = true, jevUrl = "").formulaEngine.first)
        assertEquals("Serveur JEV", AISettings(enabled = true, jevUrl = "https://jev.test").formulaEngine.first)
        assertEquals("Désactivée", AISettings(enabled = true, jevUrl = "https://jev.test", formulaDraftEnabled = false).formulaEngine.first)
    }

    /** « Tester » prend ce qui est saisi, pas les réglages enregistrés (ai-18). */
    @Test
    fun typedFieldsAreTestedNotTheSavedOnes() {
        val saved = AISettings(enabled = false, jevUrl = "https://ancien.test", accessClientId = "a", accessClientSecret = "b")
        val typed = saved.typed("https://nouveau.test/", "id", "secret", "30").config
        assertEquals("https://nouveau.test", typed?.url)
        assertEquals(30_000, typed?.delaiMs)
        assertEquals(mapOf("CF-Access-Client-Id" to "id", "CF-Access-Client-Secret" to "secret"), typed?.headers)
        assertNull(saved.typed(" ", "", "", "").config)
    }
}
