package be.cobaltfilms.alphanote.ui.components

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Fingerprint
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.view.WindowManager
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import be.cobaltfilms.alphanote.ai.NoteMode
import be.cobaltfilms.alphanote.ui.theme.LocalAlphaPalette
import be.cobaltfilms.alphanote.vault.VaultKeyring
import be.cobaltfilms.alphanote.vault.VaultNotes
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Écran d'une note sécurisée quand le coffre est fermé (port de
 * VaultLockView.swift) : empreinte ou mot de passe maître, ou première mise en
 * place du mot de passe sur ce téléphone.
 */
/**
 * FLAG_SECURE tant qu'une note sécurisée est à l'écran : ni capture d'écran,
 * ni enregistrement, ni vignette dans les apps récentes. Retiré en quittant la note.
 */
@Composable
fun SecureWindow(enabled: Boolean) {
    val context = LocalContext.current
    DisposableEffect(enabled, context) {
        val window = context.findActivity()?.window
        if (enabled) window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        onDispose { if (enabled) window?.clearFlags(WindowManager.LayoutParams.FLAG_SECURE) }
    }
}

internal tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}

/**
 * [unopenable] : coffre ouvert, et l'enveloppe de cette note a été essayée sans
 * s'ouvrir (autre mot de passe maître). Avant l'essai, l'écran dit « Ouverture du
 * coffre… ». [onNotice] est appelé sur le fil d'interface, même si l'écran est
 * déjà parti (il part dès que le coffre s'ouvre).
 */
@Composable
fun VaultLockScreen(title: String, sealedContents: () -> List<String>, onNotice: (String) -> Unit = {}, unopenable: Boolean = true, modifier: Modifier = Modifier) {
    val palette = LocalAlphaPalette.current
    val context = LocalContext.current
    val activity = context as? FragmentActivity
    val configured by VaultKeyring.isConfigured.collectAsState()
    val unlocked by VaultKeyring.isUnlocked.collectAsState()
    var password by remember { mutableStateOf("") }
    var confirmation by remember { mutableStateOf("") }
    var message by remember { mutableStateOf<String?>(null) }
    // Clé en calcul (PBKDF2, ~1 s), hors du fil d'interface.
    var opening by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val main = remember(context) { ContextCompat.getMainExecutor(context) }
    val vaultColor = palette.mode(NoteMode.VAULT)

    fun biometrics() {
        activity ?: return
        // Calcul terminé, coffre ouvert ou non (refermé pendant le calcul) : les boutons reviennent.
        VaultKeyring.unlockWithBiometrics(activity, onFinished = { opening = false }) { error ->
            if (error == null) opening = true else if (error.isNotEmpty()) message = error
        }
    }

    /** Ouverture ou mise en place hors du fil d'interface ; l'écran dit qu'il travaille. */
    fun work(action: () -> Unit, onSuccess: () -> Unit) {
        if (opening) return
        opening = true
        message = null
        scope.launch {
            val result = withContext(Dispatchers.Default) { runCatching(action) }
            opening = false
            result.onFailure { message = it.message }.onSuccess { onSuccess() }
        }
    }

    // Empreinte proposée d'emblée, sauf juste après un verrouillage demandé.
    LaunchedEffect(Unit) {
        if (configured && !unlocked && !VaultKeyring.justLockedManually && activity != null && VaultKeyring.canUseBiometrics(activity)) biometrics()
    }

    Column(
        modifier = modifier.fillMaxSize().padding(28.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(14.dp, Alignment.CenterVertically)
    ) {
        Icon(Icons.Default.Lock, contentDescription = null, tint = vaultColor, modifier = Modifier.size(40.dp))
        Text(title.ifEmpty { "Note sécurisée" }, color = palette.text, fontSize = 20.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)

        // Liste affichée ; celle de la mise en place est relue au moment de valider
        // (des notes peuvent arriver par la synchro pendant la saisie).
        val existing = remember(configured) { sealedContents() }
        if (unlocked) {
            // Coffre ouvert, mais cette note ne s'ouvre pas : lecture seule, intacte.
            // Pas encore essayée (déchiffrement en cours) : rien d'alarmant.
            Text(if (unopenable) VaultNotes.UNOPENABLE_MESSAGE else "Ouverture du coffre…", color = palette.secondary, fontSize = 14.sp, textAlign = TextAlign.Center, modifier = Modifier.widthIn(max = 340.dp))
        } else if (configured) {
            Button(
                onClick = ::biometrics, enabled = !opening, modifier = Modifier.widthIn(max = 340.dp).fillMaxWidth(),
                colors = ButtonDefaults.buttonColors(containerColor = vaultColor)
            ) {
                Icon(Icons.Default.Fingerprint, contentDescription = null)
                Text("  Ouvrir le coffre")
            }
            PasswordField("Mot de passe maître", password, { password = it }) {
                val candidate = password
                work({ VaultKeyring.unlock(candidate) }) { password = "" }
            }
        } else {
            Text(
                if (existing.isEmpty()) "Choisis un mot de passe maître. Il chiffre tes notes sécurisées sur tous tes appareils : sans lui, elles sont illisibles, et personne ne peut le retrouver. Déjà choisi sur un autre appareil ? Saisis le même."
                else "Des notes sécurisées arrivent d'un autre appareil. Saisis le mot de passe maître choisi là-bas.",
                color = palette.secondary, fontSize = 14.sp, textAlign = TextAlign.Center, modifier = Modifier.widthIn(max = 340.dp)
            )
            val setUp: () -> Unit = {
                if (existing.isEmpty() && password != confirmation) {
                    message = "Les deux mots de passe diffèrent."
                } else {
                    val candidate = password
                    val current = sealedContents()
                    work({
                        val result = VaultKeyring.setUp(candidate, current)
                        // Dit depuis le calcul même : l'écran part dès que le coffre s'ouvre,
                        // et sa suite (annulée avec lui) perdait ces messages.
                        val notices = listOfNotNull(VaultNotes.unopenableNotice(result.unopenable), VaultNotes.PASSWORD_NOT_SAVED.takeUnless { result.saved })
                        notices.forEach { notice -> main.execute { onNotice(notice) } }
                    }) { password = ""; confirmation = "" }
                }
            }
            PasswordField("Mot de passe maître", password, { password = it }, onDone = if (existing.isEmpty()) null else setUp)
            if (existing.isEmpty()) PasswordField("Confirmation", confirmation, { confirmation = it }, onDone = setUp)
            Button(
                onClick = setUp, enabled = password.isNotEmpty() && !opening, modifier = Modifier.widthIn(max = 340.dp).fillMaxWidth(),
                colors = ButtonDefaults.buttonColors(containerColor = vaultColor)
            ) { Text("Définir le mot de passe") }
        }
        if (opening && !unlocked) Text("Ouverture du coffre…", color = palette.secondary, fontSize = 14.sp, textAlign = TextAlign.Center)
        message?.let { Text(it, color = palette.danger, fontSize = 14.sp, textAlign = TextAlign.Center) }
    }
}

@Composable
private fun PasswordField(label: String, value: String, onChange: (String) -> Unit, onDone: (() -> Unit)?) {
    OutlinedTextField(
        value = value, onValueChange = onChange, singleLine = true, label = { Text(label) },
        visualTransformation = PasswordVisualTransformation(),
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = if (onDone != null) ImeAction.Done else ImeAction.Next),
        keyboardActions = KeyboardActions(onDone = { onDone?.invoke() }),
        modifier = Modifier.widthIn(max = 340.dp).fillMaxWidth()
    )
}
