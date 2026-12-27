package be.cobaltfilms.alphanote.ui.screens

import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.filled.SystemUpdate
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material.icons.filled.Timer
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Palette
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import be.cobaltfilms.alphanote.domain.MathSettings
import be.cobaltfilms.alphanote.timer.AlarmSound
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import android.content.Intent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import be.cobaltfilms.alphanote.vault.VaultKeyring
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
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
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import be.cobaltfilms.alphanote.ai.AISettingsRepository
import be.cobaltfilms.alphanote.ai.FormulaDraftFeature
import be.cobaltfilms.alphanote.ai.ModeRoutingFeature
import be.cobaltfilms.alphanote.ai.ThemeClassificationFeature
import be.cobaltfilms.alphanote.ai.WritingFeature
import be.cobaltfilms.alphanote.ai.WritingRequest
import be.cobaltfilms.alphanote.meetings.MeetingReport
import be.cobaltfilms.alphanote.data.ThemeMode
import be.cobaltfilms.alphanote.sync.SyncRunState
import be.cobaltfilms.alphanote.sync.NextcloudPasswordField
import be.cobaltfilms.alphanote.domain.NoteThemes
import be.cobaltfilms.alphanote.domain.SensitiveText
import be.cobaltfilms.alphanote.domain.ShelfTint
import be.cobaltfilms.alphanote.domain.ThemeSorter
import be.cobaltfilms.alphanote.ui.components.ShelfTintDialog
import be.cobaltfilms.alphanote.ui.components.TintTile
import be.cobaltfilms.alphanote.ui.theme.LocalShelfTints
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.ui.draw.clip
import be.cobaltfilms.alphanote.ui.theme.ColorTheme
import be.cobaltfilms.alphanote.ui.theme.LocalAlphaPalette
import be.cobaltfilms.alphanote.sync.LanPairingCode
import be.cobaltfilms.alphanote.sync.LanSyncCoordinator
import be.cobaltfilms.alphanote.update.UpdateManager
import kotlinx.coroutines.launch
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun SettingsScreen(viewModel: NoteViewModel, onBack: () -> Unit) {
    val palette = LocalAlphaPalette.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val settings by viewModel.settings.collectAsState()
    val aiSettings by viewModel.aiSettings.collectAsState()
    val aiTestResult by viewModel.aiTestResult.collectAsState()
    val syncSettings by viewModel.syncSettings.collectAsState()
    val syncStatus by viewModel.syncStatus.collectAsState()
    val syncMessage by viewModel.syncMessage.collectAsState()
    val updatePhase by viewModel.updatePhase.collectAsState()
    val dateFormat = remember { SimpleDateFormat("dd/MM/yyyy HH:mm", Locale.getDefault()) }

    var localServerUrl by remember { mutableStateOf(syncSettings.nextcloudServerUrl) }
    var localUsername by remember { mutableStateOf(syncSettings.nextcloudUsername) }
    var localPassword by remember { mutableStateOf("") }
    /** Serveur et identifiant affichés quand le mot de passe a été tapé ; null : rien de tapé à garder. */
    var passwordTypedFor by remember { mutableStateOf<NextcloudPasswordField.Account?>(null) }
    var passwordVisible by remember { mutableStateOf(false) }
    var intervalText by remember { mutableStateOf(syncSettings.syncIntervalMinutes.toString()) }
    var confirmRestore by remember { mutableStateOf(false) }
    var localJevUrl by remember(aiSettings.jevUrl) { mutableStateOf(aiSettings.jevUrl) }
    var localAccessId by remember(aiSettings.accessClientId) { mutableStateOf(aiSettings.accessClientId) }
    var localAccessSecret by remember(aiSettings.accessClientSecret) { mutableStateOf(aiSettings.accessClientSecret) }
    var localDelai by remember(aiSettings.jevDelaiMs) { mutableStateOf((aiSettings.jevDelaiMs / 1000).toString()) }
    var localTrigger by remember(settings.listCheckTrigger) { mutableStateOf(settings.listCheckTrigger) }
    var localVat by remember(settings.vatRate) { mutableStateOf(MathSettings.text(settings.vatRate)) }
    var localAppcast by remember(settings.appcastUrl) { mutableStateOf(settings.appcastUrl) }
    val lanEnabled by viewModel.lanSync.enabled.collectAsState()
    val lanPaired by viewModel.lanSync.pairedName.collectAsState()
    val lanState by viewModel.lanSync.state.collectAsState()
    val lanNeedsRepairing by viewModel.lanSync.needsRepairing.collectAsState()
    val lanPairing by viewModel.lanSync.pairing.collectAsState()
    var lanCode by remember { mutableStateOf("") }
    var lanMessage by remember { mutableStateOf("") }

    LaunchedEffect(syncSettings.nextcloudServerUrl) { localServerUrl = syncSettings.nextcloudServerUrl }
    LaunchedEffect(syncSettings.nextcloudUsername) { localUsername = syncSettings.nextcloudUsername }

    /**
     * Le mot de passe tapé est gardé quand la synchro est activée ou la page
     * quittée, comme sur Mac et iOS (sinon il était perdu sans « Enregistrer »).
     * Avec le serveur et l'identifiant pour lesquels il a été tapé, jamais
     * avec des champs encore en cours de saisie (w5-a6). Rend vrai s'il part.
     */
    fun saveTypedNextcloudPassword(enableSync: Boolean = false): Boolean {
        val account = NextcloudPasswordField.accountForAutomaticSave(
            passwordTypedFor, NextcloudPasswordField.Account(localServerUrl, localUsername)
        )
        if (localPassword.isEmpty() || account == null) return false
        viewModel.saveNextcloudAccount(account, localPassword, enableSync)
        localPassword = ""
        passwordTypedFor = null
        return true
    }

    // Une rubrique à la fois : la page d'accueil liste les rubriques.
    var page by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf<String?>(null) }
    androidx.activity.compose.BackHandler(enabled = page != null) { page = null }

    Scaffold(
        containerColor = palette.content,
        topBar = {
            TopAppBar(
                title = { Text(SETTINGS_PAGES.firstOrNull { it.id == page }?.title ?: "Réglages") },
                navigationIcon = { IconButton(onClick = { if (page != null) page = null else onBack() }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Retour") } },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = palette.window, titleContentColor = palette.text, navigationIconContentColor = palette.secondary)
            )
        }
    ) { padding ->
        Column(
            modifier = Modifier.fillMaxSize().padding(padding).verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            if (page == null) SettingsHome { page = it }

            if (page == "apparence") SettingsCard("Apparence") {
                Text("Thème", style = MaterialTheme.typography.bodyMedium)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    ThemeMode.entries.forEach { mode ->
                        FilterChip(selected = settings.theme == mode, onClick = { viewModel.setTheme(mode) }, label = { Text(mode.label) })
                    }
                }
                Text("Couleurs : ${settings.colorTheme.label}", style = MaterialTheme.typography.bodyMedium)
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    ColorTheme.entries.forEach { option ->
                        ColorThemeSwatch(option, selected = settings.colorTheme == option) { viewModel.setColorTheme(option) }
                    }
                }
                Text("Accent, couleur complémentaire et teinte des fonds assortie ; l'icône de l'app suit. Au changement, certains lanceurs retirent l'icône de l'écran d'accueil.", style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                Text("Taille du texte : ${settings.fontSize.toInt()}", style = MaterialTheme.typography.bodyMedium)
                Slider(value = settings.fontSize, onValueChange = { viewModel.setFontSize(it) }, valueRange = 12f..26f, steps = 13)
            }

            if (page == "apparence") ShelfTintsCard(viewModel)

            if (page == "notes") SettingsCard("Notes") {
                OutlinedTextField(
                    value = localTrigger, onValueChange = { localTrigger = it }, singleLine = true, modifier = Modifier.fillMaxWidth(),
                    label = { Text("Déclencheur « coché » (mode liste)") },
                    supportingText = { Text("Une ligne cochée se termine par ce texte. Défaut : /x") },
                    trailingIcon = { TextButton(onClick = { viewModel.setListCheckTrigger(localTrigger) }) { Text("OK") } }
                )
                SwitchSetting("Supprimer les notes vides", "À l'ouverture de la liste, les notes sans contenu disparaissent.", settings.autoCleanup, viewModel::setAutoCleanup)
                SwitchSetting("Confirmer la suppression", "Demande confirmation avant de supprimer une note non vide.", settings.confirmDelete, viewModel::setConfirmDelete)
                SwitchSetting(
                    "Reconnaître le texte des images",
                    "Sur l'appareil : le texte d'une image ajoutée s'écrit sous la note. Rien n'est envoyé. Jamais dans le coffre.",
                    settings.recognizeImageText, viewModel::setRecognizeImageText
                )
                OutlinedTextField(
                    value = localVat, onValueChange = { localVat = it.filter { ch -> ch.isDigit() || ch in ",. %" }.take(8) },
                    singleLine = true, modifier = Modifier.fillMaxWidth(),
                    label = { Text("TVA de la barre (%)") },
                    supportingText = { Text(MathSettings.HELP) },
                    trailingIcon = { TextButton(onClick = { viewModel.setVatRate(localVat) }) { Text("OK") } }
                )
            }

            if (page == "minuteur") SettingsCard("Minuteur") {
                Text("Sonnerie : ${settings.alarmSound.label}", style = MaterialTheme.typography.bodyMedium)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    AlarmSound.entries.forEach { sound ->
                        FilterChip(
                            selected = settings.alarmSound == sound,
                            onClick = { if (settings.alarmSound == sound) viewModel.previewAlarm(sound) else viewModel.setAlarmSound(sound) },
                            label = { Text(sound.label) }
                        )
                    }
                }
                Text("Jouée en boucle sur le canal alarme à la fin d'un minuteur. Toucher un choix le fait entendre.", style = MaterialTheme.typography.bodySmall, color = palette.secondary)
            }

            if (page == "minuteur") SettingsCard("Rappels") {
                // Décision 7 : désactivé par défaut ; lu à l'heure du rappel (ReminderScheduler.show).
                var showWords by remember { mutableStateOf(be.cobaltfilms.alphanote.reminders.ReminderScheduler.showsWordsOnLockScreen(context)) }
                SwitchSetting(
                    "Afficher le texte des rappels sur l'écran verrouillé",
                    "Désactivé : la notification montre seulement « Rappel AlphaNote » et l'heure, partout, même téléphone déverrouillé (minuteurs et alarmes : sans le titre de la note).",
                    showWords
                ) { show ->
                    showWords = show
                    be.cobaltfilms.alphanote.reminders.ReminderScheduler.setShowsWordsOnLockScreen(context, show)
                }
            }

            if (page == "synchro") SettingsCard("Mac sur le Wi-Fi") {
                SwitchSetting("Synchroniser avec mon Mac", "Sur le même Wi-Fi, les notes passent directement, sans Nextcloud. Côté Mac : Réglages › Synchronisation › Réseau local.", lanEnabled, viewModel::setLanEnabled)
                if (lanEnabled) {
                    val paired = lanPaired
                    if (lanNeedsRepairing) {
                        Text(LanSyncCoordinator.REPAIRING_NOTICE, style = MaterialTheme.typography.bodySmall, color = palette.danger)
                    }
                    if (paired != null) {
                        Text("Appairé avec $paired", style = MaterialTheme.typography.bodyMedium)
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                            Button(modifier = Modifier.weight(1f), onClick = viewModel::syncLanNow) { Text("Synchroniser") }
                            OutlinedButton(modifier = Modifier.weight(1f), onClick = { lanMessage = ""; viewModel.forgetLan() }) { Text("Oublier") }
                        }
                    } else {
                        Text("Sur le Mac, ouvrez Réglages › Synchronisation › Réseau local et appuyez sur « Appairer un téléphone ». Recopiez ici le code de 16 caractères : il sert une seule fois.", style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                        // Un code incomplet ou mal recopié grise le bouton : on dit pourquoi.
                        val codeIncomplete = lanCode.isNotBlank() && LanPairingCode.normalize(lanCode) == null
                        OutlinedTextField(
                            modifier = Modifier.fillMaxWidth(),
                            // Pendant l'appairage, ni le code ni le bouton ne changent : un second envoi serait refusé par le Mac.
                            enabled = !lanPairing,
                            supportingText = if (codeIncomplete) {
                                { Text("16 lettres et chiffres, tels qu'affichés sur le Mac (les tirets sont facultatifs).") }
                            } else null,
                            value = lanCode,
                            // Lettres et chiffres seulement ; les tirets de l'affichage du Mac sont facultatifs.
                            onValueChange = { typed -> lanCode = typed.uppercase().filter { it.isLetterOrDigit() || it == '-' || it == ' ' }.take(LanPairingCode.LENGTH + 3) },
                            singleLine = true,
                            // Pas de correction automatique sur un code.
                            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrect = false, keyboardType = KeyboardType.Ascii),
                            label = { Text("Code affiché sur le Mac") },
                            placeholder = { Text("XXXX-XXXX-XXXX-XXXX") }
                        )
                        Button(modifier = Modifier.fillMaxWidth(), enabled = !lanPairing && LanPairingCode.normalize(lanCode) != null, onClick = {
                            lanMessage = ""
                            viewModel.pairLan(lanCode) { message -> lanMessage = message; if (message.startsWith("Appairé")) lanCode = "" }
                        }) { Text("Appairer") }
                        if (lanPairing) Text("Recherche du Mac sur le Wi-Fi…", style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                    }
                    Text(lanStatusText(lanState, dateFormat), style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                    if (lanMessage.isNotBlank()) Text(lanMessage, style = MaterialTheme.typography.bodySmall, color = palette.accent)
                    // Ce qui est protégé, et ce qui ne l'est pas (docs/SYNC-LAN.md).
                    Text(
                        "Protégé : le texte des notes voyage chiffré et authentifié entre ce téléphone et le Mac appairé (AES-256-GCM). " +
                            "Un appareil qui se fait passer pour le Mac ne reçoit rien de lisible. " +
                            "Visible sur le Wi-Fi : qu'une synchro a lieu, quand, et son volume. " +
                            "Non couvert : les pièces jointes (elles passent par Nextcloud), et un téléphone ou un Mac déjà compromis.",
                        style = MaterialTheme.typography.bodySmall, color = palette.secondary
                    )
                    if (paired != null && !viewModel.lanSync.store.keyIsHardwareProtected) {
                        Text("Attention : le Keystore d'Android est indisponible sur cet appareil ; la clé d'appairage est gardée dans le stockage privé de l'app, sans protection matérielle.", style = MaterialTheme.typography.bodySmall, color = palette.danger)
                    }
                }
            }

            // Page quittée (retour, autre rubrique, écran fermé) : le mot de passe tapé est gardé.
            if (page == "synchro") androidx.compose.runtime.DisposableEffect(Unit) { onDispose { saveTypedNextcloudPassword() } }

            if (page == "synchro") SettingsCard("Synchronisation Nextcloud") {
                Text("Mêmes notes que sur le Mac : dossier AlphaNote/notes de ton Nextcloud, un JSON par note.", style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                OutlinedTextField(modifier = Modifier.fillMaxWidth(), value = localServerUrl, onValueChange = { localServerUrl = it }, singleLine = true,
                    label = { Text("Serveur") }, placeholder = { Text("https://cloud.example.com") },
                    isError = cleartextRefused(localServerUrl, localOnly = false),
                    supportingText = if (cleartextRefused(localServerUrl, localOnly = false)) {
                        { Text(be.cobaltfilms.alphanote.services.CleartextPolicy.NEXTCLOUD_HTTP_REFUSED) }
                    } else null)
                OutlinedTextField(modifier = Modifier.fillMaxWidth(), value = localUsername, onValueChange = { localUsername = it }, singleLine = true, label = { Text("Identifiant") })
                OutlinedTextField(
                    modifier = Modifier.fillMaxWidth(), value = localPassword, singleLine = true,
                    onValueChange = { localPassword = it; passwordTypedFor = NextcloudPasswordField.Account(localServerUrl, localUsername) },
                    label = { Text(if (syncSettings.hasPassword) "Nouveau mot de passe d'application" else "Mot de passe d'application") },
                    visualTransformation = if (passwordVisible) VisualTransformation.None else PasswordVisualTransformation(),
                    trailingIcon = { TextButton(onClick = { passwordVisible = !passwordVisible }) { Text(if (passwordVisible) "Cacher" else "Voir") } },
                    supportingText = { Text(if (syncSettings.hasPassword) "Un mot de passe est déjà enregistré." else "Nextcloud › Sécurité › Mots de passe d'application.") }
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                    Button(modifier = Modifier.weight(1f), onClick = {
                        viewModel.setNextcloudServerUrl(NextcloudPasswordField.normalizedServer(localServerUrl))
                        viewModel.setNextcloudUsername(localUsername.trim())
                        if (localPassword.isNotEmpty()) viewModel.setNextcloudPassword(localPassword)
                        localPassword = ""
                        passwordTypedFor = null
                    }) { Text("Enregistrer") }
                    OutlinedButton(modifier = Modifier.weight(1f), onClick = viewModel::testNextcloudConnection) { Text("Tester") }
                }
                OutlinedTextField(
                    modifier = Modifier.fillMaxWidth(), value = intervalText, singleLine = true,
                    onValueChange = { v -> intervalText = v.filter { it.isDigit() }.take(4); intervalText.toIntOrNull()?.let(viewModel::setSyncIntervalMinutes) },
                    label = { Text("Intervalle (minutes)") }
                )
                SwitchSetting("Synchronisation automatique", "Au lancement, toutes les N minutes, et 30 s après une modification.", syncSettings.syncEnabled) { enabled ->
                    // Le mot de passe tapé d'abord : la synchro activée le trouve.
                    if (!enabled || !saveTypedNextcloudPassword(enableSync = true)) viewModel.setSyncEnabled(enabled)
                }
                Text(syncStatusText(syncStatus, syncSettings.lastSyncAt, dateFormat), style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                if (syncMessage.isNotBlank()) Text(syncMessage, style = MaterialTheme.typography.bodySmall, color = palette.accent)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                    Button(modifier = Modifier.weight(1f), onClick = viewModel::runNextcloudSync) { Text("Synchroniser") }
                    OutlinedButton(modifier = Modifier.weight(1f), onClick = viewModel::createNextcloudBackup) { Text("Backup") }
                    TextButton(modifier = Modifier.weight(1f), onClick = { confirmRestore = true }) { Text("Restaurer") }
                }
            }

            if (page == "coffre") SettingsCard("Coffre — notes sécurisées") {
                val configured by VaultKeyring.isConfigured.collectAsState()
                val unlocked by VaultKeyring.isUnlocked.collectAsState()
                var autoLock by remember { mutableStateOf(VaultKeyring.autoLockMinutes) }
                var confirmForget by remember { mutableStateOf(false) }
                Text(
                    when { !configured -> "Pas de mot de passe maître sur ce téléphone."; unlocked -> "Coffre ouvert."; else -> "Coffre fermé." },
                    style = MaterialTheme.typography.bodyMedium
                )
                Text("Refermer après", style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    listOf(1 to "1 min", 5 to "5 min", 15 to "15 min", 60 to "1 h").forEach { (minutes, label) ->
                        FilterChip(selected = autoLock == minutes, onClick = { autoLock = minutes; VaultKeyring.setAutoLock(minutes) }, label = { Text(label) })
                    }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                    if (unlocked) OutlinedButton(modifier = Modifier.weight(1f), onClick = { VaultKeyring.lockNow() }) { Text("Verrouiller") }
                    if (configured) OutlinedButton(modifier = Modifier.weight(1f), onClick = { confirmForget = true }) { Text("Oublier le mot de passe", color = palette.danger) }
                }
                Text(
                    "Une note dont la première ligne est « vault » (ou « vault: Titre ») est chiffrée sur le téléphone avant d'être enregistrée ou synchronisée ; seul le titre reste lisible. L'IA n'y a jamais accès. Le mot de passe maître est le même sur tous tes appareils et ne peut pas être récupéré.",
                    style = MaterialTheme.typography.bodySmall, color = palette.secondary
                )
                if (confirmForget) AlertDialog(
                    onDismissRequest = { confirmForget = false },
                    title = { Text("Oublier le mot de passe maître ?") },
                    text = { Text("Les notes sécurisées restent chiffrées. Il faudra ressaisir le mot de passe maître pour les lire sur ce téléphone.") },
                    confirmButton = { TextButton(onClick = { confirmForget = false; VaultKeyring.forget() }) { Text("Oublier", color = palette.danger) } },
                    dismissButton = { TextButton(onClick = { confirmForget = false }) { Text("Annuler") } }
                )
            }

            if (page == "ia") SettingsCard("Moteurs en service") {
                // Comme le routage le fait vraiment : sans URL, le modèle local classe.
                val classifier = aiSettings.classificationEngine
                EngineRow("Suggestions de mode", classifier.first, classifier.second)
                val drafter = aiSettings.formulaEngine
                EngineRow("Rédaction des formules", drafter.first, drafter.second)
                Text("Une demande reconnue par les règles (calcul, liste, minuteur, rappel, lien de recette) ne part vers aucun modèle. Avec le réglage « Envoyer à JEV les demandes non reconnues », la phrase d'une demande non reconnue est envoyée au serveur JEV ; une formule à rédiger lui est envoyée aussi. Le contenu des notes ne part que si vous lancez « Ranger avec JEV » (titre et début des notes sans rayon, après confirmation), jamais celui des notes sécurisées ni des notes qui semblent contenir un mot de passe ou un numéro sensible. Une demande dictée passe par la reconnaissance vocale du téléphone (Google, éventuellement en ligne).", style = MaterialTheme.typography.bodySmall, color = palette.secondary)
            }

            if (page == "ia") SettingsCard("Rédaction des formules") {
                SwitchSetting("Laisser l'IA rédiger les formules", "Formule marquée « à vérifier », gardée seulement si la note sait la calculer.", aiSettings.formulaDraftEnabled, viewModel::setFormulaDraftEnabled)
            }

            if (page == "ia") SettingsCard("Rédaction (traduire, résumer, réécrire)") {
                // Décision 11 : sur demande de la barre (« traduis en anglais », « résume »,
                // « réécris plus court », « corrige les fautes »), aperçu avant toute écriture.
                SwitchSetting("Traduire, résumer, réécrire sur demande", "« traduis en anglais », « résume », « réécris plus court », « corrige les fautes » dans la barre : le résultat s'affiche dans un aperçu, écrit seulement si vous le choisissez (« Annuler » ensuite).", aiSettings.writingEnabled, viewModel::setWritingEnabled)
                val writer = aiSettings.writingEngine
                EngineRow("Moteur", writer.first, writer.second)
                Text("Android : serveur JEV seulement, si l'IA est activée et un serveur configuré ; les notes du coffre ne partent jamais. Seul le texte de la note de la demande part (sans son en-tête de mode ni ses lignes de rappel, de thème ou d'image), avec la consigne fixe ci-dessous ; au-delà de ${WritingFeature.grouped(WritingFeature.MAX_INPUT_CHARACTERS)} caractères, rien ne part. Le résultat s'affiche dans un aperçu : rien n'est écrit sans « Remplacer la note » ou « Insérer en dessous ».", style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                var prompts by remember { mutableStateOf(false) }
                TextButton(onClick = { prompts = !prompts }) { Text(if (prompts) "Masquer les consignes" else "Consignes envoyées…") }
                if (prompts) {
                    Text("POST /v1/chat/completions — messages : la consigne (« system ») et le texte de la note (« user ») ; temperature 0, max_tokens ${WritingFeature.MAX_TOKENS}.", style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                    WritingRequest.promptsForSettings.forEach { shown ->
                        Text(shown.title, style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                        Text(shown.template, style = MaterialTheme.typography.bodySmall.copy(fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace), color = palette.secondary)
                        shown.variables?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = palette.secondary) }
                    }
                }
            }

            if (page == "ia") SettingsCard("Comptes rendus de réunion") {
                EngineRow("Moteur", if (aiSettings.serverInUse) "Serveur JEV" else "Indisponible",
                    if (aiSettings.serverInUse) "La transcription d'une réunion part au serveur seulement si tu touches « Envoyer au serveur JEV ». Le compte rendu s'affiche dans un aperçu, écrit seulement si tu touches « Ajouter à la note »."
                    else "Il faut un serveur JEV activé, avec son URL. L'enregistrement et la transcription marchent sans lui.")
                var prompts by remember { mutableStateOf(false) }
                TextButton(onClick = { prompts = !prompts }) { Text(if (prompts) "Masquer les consignes" else "Consignes envoyées…") }
                if (prompts) {
                    Text("La transcription part en parties de ${WritingFeature.grouped(MeetingReport.MAX_PART_CODE_POINTS)} caractères au plus, chacune avec les lignes de la note qui en parlent. L'audio ne part jamais.", style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                    listOf("Relever une partie" to MeetingReport.SERVER_PART_PROMPT, "Résumer les résumés" to MeetingReport.CONDENSE_PROMPT).forEach { (title, prompt) ->
                        Text(title, style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                        Text(prompt, style = MaterialTheme.typography.bodySmall.copy(fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace), color = palette.secondary)
                    }
                }
            }

            if (page == "ia") SettingsCard("Mesure") {
                val journal by viewModel.journalState.collectAsState()
                var confirmClear by remember { mutableStateOf(false) }
                LaunchedEffect(Unit) { viewModel.refreshJournal() }
                SwitchSetting(
                    "Journal des demandes ⌘K (local)",
                    "Tes demandes ⌘K restent sur cet appareil : jamais synchronisées ni envoyées. Coupé tout seul après 21 jours.",
                    journal.enabled, viewModel::setJournalEnabled
                )
                journal.notice?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = palette.secondary) }
                Text(
                    when (journal.count) { 0 -> "Aucune demande notée."; 1 -> "1 demande notée."; else -> "${journal.count} demandes notées." },
                    style = MaterialTheme.typography.bodyMedium
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(enabled = journal.count > 0, onClick = {
                        scope.launch { share(context, viewModel.journalExportName, "application/json", viewModel.exportJournal(), "Exporter le journal") }
                    }) { Text("Exporter…") }
                    OutlinedButton(enabled = journal.count > 0, onClick = { confirmClear = true }) { Text("Effacer le journal") }
                }
                if (confirmClear) AlertDialog(
                    onDismissRequest = { confirmClear = false },
                    title = { Text("Effacer le journal ?") },
                    text = { Text("Les demandes notées sur cet appareil sont effacées. Le réglage reste tel quel.") },
                    confirmButton = { TextButton(onClick = { confirmClear = false; viewModel.clearJournal() }) { Text("Effacer") } },
                    dismissButton = { TextButton(onClick = { confirmClear = false }) { Text("Annuler") } }
                )
            }

            if (page == "ia") SettingsCard("Serveur JEV (facultatif)") {
                SwitchSetting("Utiliser un serveur JEV", "Pour rédiger les formules avec votre propre serveur et, si vous le permettez, suggérer un mode.", aiSettings.enabled, viewModel::setAiEnabled)
                if (aiSettings.enabled) {
                    SwitchSetting("Envoyer à JEV les demandes non reconnues", "Une demande qu'aucune règle ne reconnaît part vers votre serveur JEV pour suggérer un mode. Sinon, seul le modèle de ce téléphone suggère.", aiSettings.sendUnrecognisedToJev, viewModel::setSendUnrecognisedToJev)
                    OutlinedTextField(modifier = Modifier.fillMaxWidth(), value = localJevUrl, onValueChange = { localJevUrl = it }, singleLine = true, label = { Text("URL du serveur") },
                        placeholder = { Text("https://jev.exemple.com") },
                        isError = be.cobaltfilms.alphanote.services.CleartextPolicy.jevRefusal(localJevUrl) != null,
                        supportingText = be.cobaltfilms.alphanote.services.CleartextPolicy.jevRefusal(localJevUrl)?.let { refusal -> { Text(refusal) } })
                    OutlinedTextField(modifier = Modifier.fillMaxWidth(), value = localAccessId, onValueChange = { localAccessId = it }, singleLine = true,
                        label = { Text("Jeton d'accès — Client ID") }, supportingText = { Text("Cloudflare Access ; vide pour un serveur local ou Tailscale.") })
                    OutlinedTextField(modifier = Modifier.fillMaxWidth(), value = localAccessSecret, onValueChange = { localAccessSecret = it }, singleLine = true,
                        label = { Text("Jeton d'accès — Client Secret") }, visualTransformation = PasswordVisualTransformation())
                    // Le Keystore n'a pas donné le secret : dit ici, et relu à l'ouverture de la page.
                    LaunchedEffect(Unit) { viewModel.retryAccessSecretRead() }
                    if (aiSettings.accessSecretRefused) {
                        Text(AISettingsRepository.ACCESS_SECRET_READ_REFUSED_SETTINGS, style = MaterialTheme.typography.bodySmall, color = palette.danger)
                    }
                    OutlinedTextField(modifier = Modifier.fillMaxWidth(), value = localDelai, onValueChange = { localDelai = it.filter(Char::isDigit).take(3) }, singleLine = true, label = { Text("Délai (secondes)") })
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                        Button(modifier = Modifier.weight(1f), onClick = { viewModel.setJevUrl(localJevUrl); viewModel.setJevAccessToken(localAccessId, localAccessSecret); localDelai.toIntOrNull()?.let { viewModel.setJevDelaiMs(it * 1000) } }) { Text("Enregistrer") }
                        // Les deux tests prennent ce qui est saisi, même pas encore enregistré.
                        OutlinedButton(modifier = Modifier.weight(1f), onClick = { viewModel.testJev(localJevUrl, localAccessId, localAccessSecret, localDelai) }) { Text("Tester") }
                    }
                    if (aiSettings.formulaDraftEnabled) {
                        OutlinedButton(modifier = Modifier.fillMaxWidth(), onClick = { viewModel.testJevFormula(localJevUrl, localAccessId, localAccessSecret, localDelai) }) {
                            Text("Tester une formule (7 à 20 s)")
                        }
                    }
                    if (aiTestResult.isNotBlank()) Text(aiTestResult, style = MaterialTheme.typography.bodySmall, color = palette.accent)
                    var details by remember { mutableStateOf(false) }
                    TextButton(onClick = { details = !details }) { Text(if (details) "Masquer ce que reçoit le serveur" else "Ce que reçoit le serveur…") }
                    if (details) {
                        Text("Classement : un champ « mode » (${ModeRoutingFeature.modeField.choices.joinToString(", ")}).", style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                        Text(ModeRoutingFeature.modeField.description, style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                        Text("Rangement par rayon, à la demande (« Ranger avec JEV ») : seul cas où le contenu de notes est envoyé — le titre et les ${ThemeClassificationFeature.EXCERPT_LENGTH} premiers caractères de chaque note sans rayon. Jamais une note sécurisée, ni une note qui semble contenir un mot de passe ou un numéro sensible (reconnue sur l'appareil).", style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                        Text(ThemeClassificationFeature.instructions + "\n\n" + ThemeClassificationFeature.rayonField().description + "\n\nTes propres rayons s'ajoutent à cette liste, chacun décrit par son nom seul : " + ThemeClassificationFeature.customDescription("nom du rayon") + ". Une note minuteur part avec la mention « " + ThemeClassificationFeature.TIMER_TYPE + " ».", style = MaterialTheme.typography.bodySmall.copy(fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace), color = palette.secondary)
                        Text("Formules :", style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                        Text(FormulaDraftFeature.systemPrompt, style = MaterialTheme.typography.bodySmall.copy(fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace), color = palette.secondary)
                    }
                }
            }

            if (page == "maj") SettingsCard("Mises à jour") {
                Text("Version installée : ${viewModel.currentVersion}", style = MaterialTheme.typography.bodyMedium)
                OutlinedTextField(modifier = Modifier.fillMaxWidth(), value = localAppcast, onValueChange = { localAppcast = it }, singleLine = true, label = { Text("Appcast (JSON)") },
                    trailingIcon = { TextButton(onClick = { viewModel.setAppcastUrl(localAppcast) }) { Text("OK") } })
                when (val phase = updatePhase) {
                    UpdateManager.Phase.Idle -> Unit
                    UpdateManager.Phase.Checking -> Text("Vérification…", color = palette.secondary, style = MaterialTheme.typography.bodySmall)
                    UpdateManager.Phase.UpToDate -> Text("AlphaNote est à jour.", color = palette.accent2, style = MaterialTheme.typography.bodySmall)
                    is UpdateManager.Phase.Available -> {
                        Text("Version ${phase.info.version} disponible — ${phase.info.notes}", style = MaterialTheme.typography.bodySmall)
                        Button(onClick = { viewModel.downloadUpdate(phase.info) }) { Text("Télécharger") }
                    }
                    is UpdateManager.Phase.Downloading -> LinearProgressIndicator(progress = phase.progress, modifier = Modifier.fillMaxWidth())
                    is UpdateManager.Phase.ReadyToInstall -> Button(onClick = { viewModel.installUpdate(phase.file) }) { Text("Installer ${phase.info.version}") }
                    is UpdateManager.Phase.Failed -> Text(phase.message, color = palette.danger, style = MaterialTheme.typography.bodySmall)
                }
                Text("Vérifié une fois au lancement, puis à la demande : la vérification ne contacte que le canal ci-dessus, qui voit votre adresse IP.", style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                // Pas pendant une vérification ou un téléchargement ; une mise à jour prête reste prête, sauf si une plus récente existe.
                OutlinedButton(onClick = viewModel::checkForUpdates, enabled = updatePhase.canCheck) { Text("Vérifier maintenant") }
            }

            if (page == "avance") SettingsCard("Avancé") {
                Text("Export : partage un fichier avec toutes les notes actives.", style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.fillMaxWidth()) {
                    OutlinedButton(modifier = Modifier.weight(1f), onClick = { scope.launch { share(context, "alphanote-export.json", "application/json", viewModel.exportJson()) } }) { Text("JSON") }
                    OutlinedButton(modifier = Modifier.weight(1f), onClick = { scope.launch { share(context, "alphanote-export.md", "text/markdown", viewModel.exportMarkdown()) } }) { Text("Markdown") }
                }
                Text("AlphaNote Android ${viewModel.currentVersion} — même cœur que la version Mac : éditeur unique, math, liste, code, minuteur, synchro Nextcloud.", style = MaterialTheme.typography.bodySmall, color = palette.secondary)
            }
            Spacer(Modifier.height(24.dp))
        }
    }

    if (confirmRestore) {
        AlertDialog(
            onDismissRequest = { confirmRestore = false },
            title = { Text("Restaurer le dernier backup") },
            text = { Text("Les notes du dernier backup Nextcloud seront importées. Les notes locales de même UUID seront mises à jour.") },
            confirmButton = { TextButton(onClick = { confirmRestore = false; viewModel.restoreLatestNextcloudBackup() }) { Text("Restaurer") } },
            dismissButton = { TextButton(onClick = { confirmRestore = false }) { Text("Annuler") } }
        )
    }
}

private fun share(context: android.content.Context, filename: String, mime: String, content: String, title: String = "Exporter les notes") {
    val dir = java.io.File(context.cacheDir, "exports").apply { mkdirs() }
    val file = java.io.File(dir, filename).apply { writeText(content) }
    val uri = androidx.core.content.FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", file)
    val intent = Intent(Intent.ACTION_SEND).setType(mime).putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    context.startActivity(Intent.createChooser(intent, title))
}

@Composable
private fun SettingsCard(title: String, content: @Composable () -> Unit) {
    val palette = LocalAlphaPalette.current
    Card(colors = CardDefaults.cardColors(containerColor = palette.sidebar)) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(title, style = MaterialTheme.typography.titleMedium, color = palette.text)
            content()
        }
    }
}

@Composable
private fun SwitchSetting(title: String, subtitle: String, checked: Boolean, onCheckedChange: (Boolean) -> Unit) {
    val palette = LocalAlphaPalette.current
    Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Column(modifier = Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            Spacer(modifier = Modifier.height(2.dp))
            Text(subtitle, style = MaterialTheme.typography.bodySmall, color = palette.secondary)
        }
        Spacer(modifier = Modifier.width(14.dp))
        Switch(checked = checked, onCheckedChange = onCheckedChange)
    }
}

private fun syncStatusText(status: SyncRunState, lastSyncAt: Long?, dateFormat: SimpleDateFormat): String = when (status) {
    SyncRunState.Idle -> lastSyncAt?.let { "Dernière synchro : ${dateFormat.format(Date(it))}" } ?: "Aucune synchronisation."
    SyncRunState.Syncing -> "Synchronisation en cours…"
    SyncRunState.TestingConnection -> "Test de connexion…"
    SyncRunState.BackingUp -> "Backup en cours…"
    SyncRunState.Restoring -> "Restauration en cours…"
    is SyncRunState.Success -> "Dernière opération réussie : ${dateFormat.format(Date(status.timestamp))}"
    is SyncRunState.Error -> status.message
}

/** Une ligne par rayon, utilisé ou proposé par l'app ; toucher pour changer sa couleur. */
@Composable
private fun ShelfTintsCard(viewModel: NoteViewModel) {
    val palette = LocalAlphaPalette.current
    val themes by viewModel.themeByUuid.collectAsState()
    val choices = LocalShelfTints.current
    val shelves = remember(themes) { NoteThemes.distinctNames(themes.values + ThemeSorter.catalog.map { it.name } + SensitiveText.SHELF) }
    var picking by remember { mutableStateOf<String?>(null) }
    SettingsCard("Couleurs des rayons") {
        Text("Réglage de cet appareil. Aussi dans la liste des notes : appui long sur un rayon.", style = MaterialTheme.typography.bodySmall, color = palette.secondary)
        shelves.forEach { shelf ->
            val tint = ShelfTint.of(shelf, choices)
            Row(
                modifier = Modifier.fillMaxWidth().clickable { picking = shelf }.padding(vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Box(Modifier.size(18.dp).background(palette.pastel(tint), CircleShape))
                Text(shelf, style = MaterialTheme.typography.bodyMedium, color = palette.text, modifier = Modifier.weight(1f))
                Text(tint.label, style = MaterialTheme.typography.bodySmall, color = palette.secondary)
            }
        }
        if (choices.isNotEmpty()) TextButton(onClick = { viewModel.resetShelfTints() }) { Text("Remettre les couleurs d'origine") }
    }
    picking?.let { shelf -> ShelfTintDialog(shelf, onPick = { viewModel.setShelfTint(shelf, it) }, onDismiss = { picking = null }) }
}

/** Pastille d'un thème : fond de nuit, accent et complémentaire, anneau si choisi. */
@Composable
private fun ColorThemeSwatch(theme: ColorTheme, selected: Boolean, onClick: () -> Unit) {
    val palette = LocalAlphaPalette.current
    fun solid(rgb: Int) = Color(0xFF000000.toInt() or rgb)
    Box(
        modifier = Modifier
            .size(36.dp)
            .border(if (selected) 2.dp else 1.dp, if (selected) palette.text else palette.line, CircleShape)
            .padding(3.dp)
            .background(Color(0xFF000000.toInt() or theme.night.window), CircleShape)
            .clickable(onClickLabel = theme.label, onClick = onClick)
            .semantics { contentDescription = theme.label },
        contentAlignment = Alignment.Center
    ) {
        // Deux moitiés : l'accent et sa complémentaire.
        Row(Modifier.size(20.dp).clip(CircleShape)) {
            Box(Modifier.weight(1f).fillMaxHeight().background(solid(theme.night.accent)))
            Box(Modifier.weight(1f).fillMaxHeight().background(solid(theme.night.complement)))
        }
    }
}

private fun lanStatusText(state: LanSyncCoordinator.State, dateFormat: SimpleDateFormat): String = when (state) {
    LanSyncCoordinator.State.Idle -> ""
    LanSyncCoordinator.State.Searching -> "Recherche du Mac sur le Wi-Fi…"
    LanSyncCoordinator.State.Syncing -> "Synchronisation avec le Mac…"
    LanSyncCoordinator.State.NotFound -> "Mac introuvable sur ce Wi-Fi : est-il allumé, sur le même réseau ?"
    is LanSyncCoordinator.State.Done -> "Dernière synchro : ${dateFormat.format(Date(state.at))} — ${state.applied} reçue(s), ${state.pushed} envoyée(s)." +
        (if (state.refused > 0) " ${state.refused} note(s) trop lourde(s) ou refusée(s) par le Mac." else "") +
        (if (state.withheld > 0) " ${state.withheld} note(s) sécurisée(s) dont le texte n'était pas chiffré sont restées ici : ouvrez le coffre pour les chiffrer." else "")
    is LanSyncCoordinator.State.Failed -> state.message
}

private data class SettingsPage(val id: String, val title: String, val subtitle: String, val icon: androidx.compose.ui.graphics.vector.ImageVector, val tint: ShelfTint)

private val SETTINGS_PAGES = listOf(
    SettingsPage("apparence", "Apparence", "Thème, couleurs, rayons, taille du texte", Icons.Default.Palette, ShelfTint.INDIGO),
    SettingsPage("notes", "Notes", "Listes, notes vides, texte des images", Icons.Default.Description, ShelfTint.JAUNE),
    SettingsPage("minuteur", "Minuteur et rappels", "Sonnerie, écran verrouillé", Icons.Default.Timer, ShelfTint.ABRICOT),
    SettingsPage("synchro", "Synchronisation", "Mac sur le Wi-Fi, Nextcloud", Icons.Default.Sync, ShelfTint.CIEL),
    SettingsPage("coffre", "Coffre", "Notes sécurisées", Icons.Default.Lock, ShelfTint.VIOLET),
    SettingsPage("ia", "Intelligence artificielle", "Modèle local, serveur JEV, journal ⌘K", Icons.Default.AutoAwesome, ShelfTint.ROSE),
    SettingsPage("maj", "Mises à jour", "Version installée, vérification", Icons.Default.SystemUpdate, ShelfTint.VERT),
    SettingsPage("avance", "Avancé", "Export, sauvegarde", Icons.Default.Tune, ShelfTint.GRIS),
)

@Composable
private fun SettingsHome(onOpen: (String) -> Unit) {
    val palette = LocalAlphaPalette.current
    Card(colors = CardDefaults.cardColors(containerColor = palette.sidebar)) {
        Column {
            SETTINGS_PAGES.forEachIndexed { index, item ->
                Row(
                    modifier = Modifier.fillMaxWidth().clickable { onOpen(item.id) }.padding(horizontal = 16.dp, vertical = 14.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)
                ) {
                    TintTile(item.tint, item.icon, 32.dp)
                    Column(modifier = Modifier.weight(1f)) {
                        Text(item.title, style = MaterialTheme.typography.bodyLarge, color = palette.text)
                        Text(item.subtitle, style = MaterialTheme.typography.bodySmall, color = palette.secondary)
                    }
                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = palette.secondary)
                }
                if (index < SETTINGS_PAGES.lastIndex) androidx.compose.material3.HorizontalDivider(color = palette.line)
            }
        }
    }
}

@Composable
private fun EngineRow(title: String, value: String, detail: String) {
    val palette = LocalAlphaPalette.current
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Row(modifier = Modifier.fillMaxWidth()) {
            Text(title, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f))
            Text(value, style = MaterialTheme.typography.bodyMedium, color = palette.accent)
        }
        Text(detail, style = MaterialTheme.typography.bodySmall, color = palette.secondary)
    }
}

/** Adresse http:// que l'app refusera (Nextcloud : hors boucle locale ; JEV : hors réseau local). */
private fun cleartextRefused(url: String, localOnly: Boolean): Boolean {
    val trimmed = url.trim()
    if (!trimmed.startsWith("http://", ignoreCase = true)) return false
    val host = android.net.Uri.parse(trimmed).host ?: return true
    val policy = be.cobaltfilms.alphanote.services.CleartextPolicy
    return if (localOnly) !policy.isLocalNetwork(host) else !policy.isLoopback(host)
}
