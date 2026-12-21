package be.cobaltfilms.alphanote.update

import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** La vérification faite une fois au lancement (macOS la fait déjà) : sans bruit, une seule fois par processus. */
class UpdateLaunchCheckTest {
    private val channel = FakeUpdateChannel()
    private val info get() = channel.info
    private val appcastUrl get() = channel.appcastUrl
    private var appcast by channel::appcast
    private val appcastHits get() = channel.appcastHits

    private fun manager(code: Int = 600) = channel.manager(code)
    private fun versionCodeAppcast(code: Int = 700) = channel.appcastFor(code)

    @Before fun start() {
        appcast = versionCodeAppcast()
    }

    @After fun stop() = channel.close()

    // ---- update-4 : vérification au lancement, sans bruit ----

    /** Une mise à jour trouvée au lancement est annoncée (le téléphone ne la cherchait jamais). */
    @Test fun theLaunchCheckReturnsTheUpdateItFinds() = runBlocking {
        val updates = manager()
        assertEquals(info, updates.checkAtLaunch(appcastUrl))
        assertEquals(UpdateManager.Phase.Available(info), updates.phase.value)
    }

    @Test fun theLaunchCheckSaysNothingWhenUpToDate() = runBlocking {
        appcast = versionCodeAppcast(code = 600)
        val updates = manager()
        assertNull(updates.checkAtLaunch(appcastUrl))
        assertEquals(UpdateManager.Phase.UpToDate, updates.phase.value)
    }

    /** Hors ligne au lancement : pas d'erreur dans la carte « Mises à jour » que personne n'a demandée. */
    @Test fun anOfflineLaunchCheckLeavesNoError() = runBlocking {
        val updates = manager()
        assertNull(updates.checkAtLaunch(channel.closedPortUrl()))
        assertEquals(UpdateManager.Phase.Idle, updates.phase.value)
    }

    @Test fun theLaunchCheckDoesNothingWithoutAChannel() = runBlocking {
        val updates = manager()
        assertNull(updates.checkAtLaunch("  "))
        assertEquals(UpdateManager.Phase.Idle, updates.phase.value)
        assertEquals(0, appcastHits.get())
    }

    /** Une fois par processus : un écran recréé ne relance pas la vérification. */
    @Test fun theLaunchCheckIsClaimedOncePerProcess() {
        UpdateManager.resetLaunchCheckForTests()
        assertTrue(UpdateManager.claimLaunchCheck())
        assertFalse(UpdateManager.claimLaunchCheck())
        assertFalse(UpdateManager.claimLaunchCheck())
        UpdateManager.resetLaunchCheckForTests()
        assertTrue(UpdateManager.claimLaunchCheck())
        UpdateManager.resetLaunchCheckForTests()
    }
}
