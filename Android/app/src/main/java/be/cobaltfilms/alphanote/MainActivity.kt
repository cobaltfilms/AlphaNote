package be.cobaltfilms.alphanote

import android.app.KeyguardManager
import android.content.Intent
import android.os.Bundle
import androidx.fragment.app.FragmentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import be.cobaltfilms.alphanote.data.AppSettingsRepository
import be.cobaltfilms.alphanote.timer.TimerAlarms
import be.cobaltfilms.alphanote.timer.TimerRegistry
import be.cobaltfilms.alphanote.ui.screens.AlphaNoteNavHost
import be.cobaltfilms.alphanote.ui.screens.SharedTextEvent
import be.cobaltfilms.alphanote.ui.theme.AlphaNoteTheme

/** Activité unique. Le thème suit le réglage (Système / Clair / Sombre). */
class MainActivity : FragmentActivity() {

    private var sharedTextEvent: SharedTextEvent? by mutableStateOf(null)
    private var sharedEventId = 0L

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        consumeIncomingShareIntent(intent, restored = savedInstanceState != null)

        setContent {
            val settingsRepository = remember { AppSettingsRepository(this) }
            // Le thème choisi dès la première image : rien n'est dessiné tant que
            // les réglages ne sont pas lus (le fond de la fenêtre suit le mode de
            // l'appareil, values/values-night), et pas le thème par défaut.
            val settings by settingsRepository.settings.collectAsState(initial = AppSettingsRepository.lastRead)
            val current = settings
            if (current != null) {
                AlphaNoteTheme(themeMode = current.theme, colorTheme = current.colorTheme, shelfTints = current.shelfTints) {
                    AlphaNoteNavHost(
                        sharedTextEvent = sharedTextEvent,
                        onSharedTextConsumed = { consumedId -> if (sharedTextEvent?.id == consumedId) sharedTextEvent = null }
                    )
                }
            }
        }
    }

    override fun onStart() {
        super.onStart()
        TimerRegistry.shared.appVisible = true
    }

    override fun onResume() {
        super.onResume()
        // Seul un vrai retour dans l'app arrête les sonneries : pas une
        // activité ouverte derrière l'écran de verrouillage.
        val locked = getSystemService(KeyguardManager::class.java)?.isKeyguardLocked == true
        if (!locked) TimerAlarms.cancelAllNotifications(this)
    }

    override fun onStop() {
        TimerRegistry.shared.appVisible = false
        super.onStop()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        consumeIncomingShareIntent(intent, restored = false)
    }

    private fun consumeIncomingShareIntent(incoming: Intent?, restored: Boolean) {
        incoming ?: return
        val text = SharedTextIntent.textToImport(incoming.action, incoming.type, incoming.getStringExtra(Intent.EXTRA_TEXT), incoming.flags, restored) ?: return
        sharedEventId += 1
        sharedTextEvent = SharedTextEvent(id = sharedEventId, text = text)
    }
}

/**
 * Texte partagé par une autre app (ACTION_SEND, text/plain), lu une seule fois.
 * Une activité recréée (rotation, mode sombre, taille du texte, retour après la
 * mort du processus : [restored]) ou relancée depuis les apps récentes retrouve
 * le même Intent ; le relire créait chaque fois une seconde note identique. Un
 * nouveau partage, lui, arrive par un nouvel Intent (onCreate sans état
 * sauvegardé, ou onNewIntent). Règle pure, testée sans Android.
 */
internal object SharedTextIntent {
    fun textToImport(action: String?, type: String?, text: String?, flags: Int, restored: Boolean): String? {
        if (restored || flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return null
        if (action != Intent.ACTION_SEND || type != "text/plain") return null
        return text?.trim()?.takeIf { it.isNotEmpty() }
    }
}
