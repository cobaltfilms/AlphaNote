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
}
