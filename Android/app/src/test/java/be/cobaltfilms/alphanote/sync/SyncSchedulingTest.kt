package be.cobaltfilms.alphanote.sync

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Quand les synchros partent : jamais deux à la fois, aucune demande oubliée, aucune passe coupée. */
@OptIn(ExperimentalCoroutinesApi::class)
class SyncSchedulingTest {

    /** Finding nextcloud-sync-17 : « Synchroniser » pendant une passe attend la fin de celle-ci, puis fait la sienne. */
    @Test fun aManualSyncWaitsForTheRunningPassThenRunsItsOwn() = runTest {
        val gate = SyncRunGate()
        val release = CompletableDeferred<Unit>()
        val passes = mutableListOf<String>()
        launch { gate.runOrQueue { passes += "démarrage"; release.await() } }
        runCurrent()

        var manualReturned = false
        launch {
            gate.runAfterCurrent { passes += "manuelle" }
            manualReturned = true
        }
        runCurrent()
        assertFalse("rend la main avant d'avoir synchronisé", manualReturned)

        release.complete(Unit)
        runCurrent()
        assertTrue(manualReturned)
        assertEquals(listOf("démarrage", "manuelle"), passes)
    }

    /** Une modification ou un retour au premier plan pendant une passe : refaite une fois juste après, pas oubliée. */
    @Test fun automaticRequestsDuringAPassRunOnceAfterIt() = runTest {
        val gate = SyncRunGate()
        val release = CompletableDeferred<Unit>()
        var passes = 0
        launch { gate.runOrQueue { passes++; release.await() } }
        runCurrent()
        repeat(3) { launch { gate.runOrQueue { passes++ } } }
        runCurrent()
        assertEquals(1, passes)

        release.complete(Unit)
        runCurrent()
        assertEquals(2, passes)
    }

    /** Finding nextcloud-sync-11 : en quittant l'app, la modification qui attendait ses 30 s part tout de suite. */
    @Test fun leavingTheAppSendsAWaitingChangeAtOnce() = runTest {
        var runs = 0
        val debounce = LocalChangeDebounce(30_000) { runs++ }
        debounce.schedule(this)
        advanceTimeBy(1_000)
        runCurrent()
        assertEquals(0, runs)

        debounce.flush(this)
        runCurrent()
        assertEquals(1, runs)
        advanceTimeBy(60_000)
        runCurrent()
        assertEquals("pas une seconde fois", 1, runs)

        debounce.flush(this)
        runCurrent()
        assertEquals("rien n'attendait", 1, runs)
    }

    /** Une frappe pendant la synchro qu'elle a déclenchée repousse la suivante sans couper celle-ci. */
    @Test fun typingDuringASyncDoesNotCancelIt() = runTest {
        val release = CompletableDeferred<Unit>()
        var finished = 0
        val debounce = LocalChangeDebounce(30_000) {
            if (finished == 0) release.await()
            finished++
        }
        debounce.schedule(this)
        advanceTimeBy(30_001)
        runCurrent()
        debounce.schedule(this)
        release.complete(Unit)
        runCurrent()
        assertEquals(1, finished)
        advanceTimeBy(30_001)
        runCurrent()
        assertEquals(2, finished)
    }

    /**
     * Finding lan-sync-14 : le minuteur de 2 min (ou une frappe) n'interrompt
     * plus une passe Wi-Fi en cours ; une seule autre passe suit.
     */
    @Test fun aLanRequestNeverCancelsTheRunningPass() = runTest {
        val release = CompletableDeferred<Unit>()
        var started = 0
        var finished = 0
        val passes = LanPassScheduler {
            started++
            if (started == 1) release.await()
            finished++
        }
        passes.request(this, 0)
        runCurrent()
        assertEquals(1, started)

        passes.request(this, 0) // minuteur de 2 min
        passes.request(this, 3_000) // frappe
        advanceTimeBy(3_001)
        passes.request(this, 0)
        runCurrent()
        assertEquals("la passe en cours continue", 0, finished)

        release.complete(Unit)
        runCurrent()
        assertEquals(2, finished)
        assertEquals(2, started)
    }
}
