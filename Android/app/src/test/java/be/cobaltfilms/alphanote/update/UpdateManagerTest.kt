package be.cobaltfilms.alphanote.update

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/**
 * Le gestionnaire de mises à jour face à un faux canal sur 127.0.0.1 (jamais
 * GitHub) : mêmes scénarios que UpdateTests.swift / UpdateManagerTests.swift
 * (macOS) pour les gardes de phase, plus les messages en français.
 */
class UpdateManagerTest {
    private val channel = FakeUpdateChannel()
    private val info get() = channel.info
    private val appcastUrl get() = channel.appcastUrl
    private val release get() = channel.release
    private val apk get() = channel.apk
    private var appcast by channel::appcast
    private val appcastHits get() = channel.appcastHits
    private val apkHits get() = channel.apkHits
    private val cache get() = channel.cache
    private val base get() = channel.base

    private fun manager(code: Int = 600) = channel.manager(code)
    private fun versionCodeAppcast(code: Int = 700) = channel.appcastFor(code)

    @Before fun start() {
        appcast = versionCodeAppcast()
    }

    @After fun stop() = channel.close()

    private suspend fun UpdateManager.waitFor(timeoutMs: Long = 5_000, condition: (UpdateManager.Phase) -> Boolean) {
        withTimeout(timeoutMs) { while (!condition(phase.value)) kotlinx.coroutines.delay(5) }
    }

    // ---- update-7 : une vérification n'écrase pas un téléchargement ----

    /** « Vérifier maintenant » pendant le téléchargement : la phase reste « Téléchargement » (avant : « Vérification… », puis « Télécharger » revenait). */
    @Test fun aCheckDuringADownloadChangesNothing() = runBlocking {
        val updates = manager()
        val download = async(Dispatchers.IO) { updates.download(info) }
        updates.waitFor { it is UpdateManager.Phase.Downloading && it.progress > 0f }

        updates.check(appcastUrl)
        assertTrue(updates.phase.value is UpdateManager.Phase.Downloading)
        assertEquals("aucune seconde lecture de l'appcast", 0, appcastHits.get())

        release.countDown()
        download.await()
        val ready = updates.phase.value as UpdateManager.Phase.ReadyToInstall
        assertEquals(apk.size.toLong(), ready.file.length())
        assertTrue(ready.file.readBytes().contentEquals(apk))
    }

    /** Une seconde demande de téléchargement ne repart pas sous le premier flux (elle supprimait le fichier en cours d'écriture). */
    @Test fun aSecondDownloadDoesNotStartWhileOneRuns() = runBlocking {
        val updates = manager()
        val first = async(Dispatchers.IO) { updates.download(info) }
        updates.waitFor { it is UpdateManager.Phase.Downloading && it.progress > 0f }

        updates.download(info)
        assertEquals(1, apkHits.get())

        release.countDown()
        first.await()
        assertTrue(updates.phase.value is UpdateManager.Phase.ReadyToInstall)
    }

    /**
     * Une vérification ne retire pas le bouton « Installer » d'un APK déjà
     * téléchargé. Mais elle reste possible (w5-s6 : « Vérifier maintenant »
     * était grisé pour toujours) : même version ou canal injoignable,
     * « Installer » reste ; version plus récente, elle est proposée.
     */
    @Test fun aCheckKeepsADownloadedUpdateReadyToInstall() = runBlocking {
        release.countDown()
        val updates = manager()
        updates.download(info)
        val ready = updates.phase.value
        assertTrue(ready is UpdateManager.Phase.ReadyToInstall)
        assertTrue("« Vérifier maintenant » reste possible", ready.canCheck)
        updates.check(appcastUrl)
        assertEquals(ready, updates.phase.value)
        assertEquals(1, appcastHits.get())

        updates.check(channel.closedPortUrl())
        assertEquals("canal injoignable : l'APK prêt reste", ready, updates.phase.value)
        updates.check("")
        assertEquals(ready, updates.phase.value)

        appcast = versionCodeAppcast(code = 800)
        updates.check(appcastUrl)
        assertEquals(800, (updates.phase.value as UpdateManager.Phase.Available).info.versionCode)
    }

    @Test fun aCheckStillRunsWhenIdleUpToDateOrFailed() = runBlocking {
        val updates = manager()
        updates.check(appcastUrl)
        assertEquals(UpdateManager.Phase.Available(info), updates.phase.value)
        appcast = versionCodeAppcast(code = 600)
        updates.check(appcastUrl)
        assertEquals(UpdateManager.Phase.UpToDate, updates.phase.value)
        updates.check("")
        assertTrue(updates.phase.value is UpdateManager.Phase.Failed)
        appcast = versionCodeAppcast()
        updates.check(appcastUrl)
        assertEquals(UpdateManager.Phase.Available(info), updates.phase.value)
        assertEquals(3, appcastHits.get())
    }

    /** Un téléchargement interrompu (ou annulé) ne laisse aucun APK, même partiel, que « Installer » pourrait ouvrir. */
    @Test fun anInterruptedDownloadLeavesNoFileAndAFrenchMessage() = runBlocking {
        val updates = manager()
        updates.download(info.copy(url = "$base/cut.apk"))
        val failed = updates.phase.value as UpdateManager.Phase.Failed
        assertEquals("Téléchargement impossible : la connexion a été interrompue.", failed.message)
        assertEquals(emptyList<String>(), File(cache, "updates").list().orEmpty().toList())
        // La phase n'est pas coincée : on peut revérifier.
        updates.check(appcastUrl)
        assertTrue(updates.phase.value is UpdateManager.Phase.Available)
    }

    @Test fun aCancelledDownloadLeavesThePhaseFree() = runBlocking {
        val updates = manager()
        val job = launch(Dispatchers.IO) { updates.download(info) }
        updates.waitFor { it is UpdateManager.Phase.Downloading && it.progress > 0f }
        job.cancel()
        release.countDown()
        job.join()
        assertEquals(UpdateManager.Phase.Idle, updates.phase.value)
        assertEquals(emptyList<String>(), File(cache, "updates").list().orEmpty().toList())
        updates.check(appcastUrl)
        assertTrue(updates.phase.value is UpdateManager.Phase.Available)
    }

    // ---- update-11 : les erreurs sont dites en français ----

    /** Hors ligne : plus « Unable to resolve host … » (anglais, technique). */
    @Test fun anUnreachableChannelSaysSoInFrench() = runBlocking {
        val updates = manager()
        updates.check(channel.closedPortUrl())
        assertEquals(
            UpdateManager.Phase.Failed("Vérification impossible : pas de connexion au canal de mise à jour."),
            updates.phase.value
        )
    }

    @Test fun anUnreadableAppcastSaysSoInFrench() = runBlocking {
        appcast = "pas du JSON"
        val updates = manager()
        updates.check(appcastUrl)
        assertEquals(UpdateManager.Phase.Failed("Vérification impossible : l'appcast est illisible."), updates.phase.value)
    }

    @Test fun theFrenchMessagesOfTheAppcastItselfAreKept() = runBlocking {
        val updates = manager()
        appcast = "<html>connexion</html>"
        updates.check(appcastUrl)
        assertEquals("Le canal renvoie une page web (dépôt privé ?), pas un appcast.", (updates.phase.value as UpdateManager.Phase.Failed).message)
        appcast = """{"url":"$base/app.apk"}"""
        updates.check(appcastUrl)
        assertEquals("Appcast sans version.", (updates.phase.value as UpdateManager.Phase.Failed).message)
    }

    // ---- Lecture de l'appcast ----

    @Test fun theAppcastIsParsed() {
        val parsed = UpdateManager.parseAppcast("""{"version":"0.7.0","versionCode":705,"notes":"n","url":"https://x.example/a.apk"}""")
        assertEquals(AppUpdateInfo("0.7.0", 705, "n", "https://x.example/a.apk"), parsed)
        assertEquals(701, UpdateManager.versionCodeFrom("0.7.1").let { it })
        assertNotNull(UpdateManager.parseAppcast("""{"version":"1.2.3","url":"u"}"""))
    }
}
