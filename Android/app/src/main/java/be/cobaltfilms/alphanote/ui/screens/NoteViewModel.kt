package be.cobaltfilms.alphanote.ui.screens

import android.app.Application
import android.net.Uri
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import be.cobaltfilms.alphanote.ai.AISettings
import be.cobaltfilms.alphanote.ai.BarAction
import be.cobaltfilms.alphanote.ai.BarNotes
import be.cobaltfilms.alphanote.ai.BarOutcome
import be.cobaltfilms.alphanote.ai.BarPlan
import be.cobaltfilms.alphanote.ai.BarToast
import be.cobaltfilms.alphanote.ai.BarToastAction
import be.cobaltfilms.alphanote.ai.CommandBarPlanner
import be.cobaltfilms.alphanote.ai.CommandBarSession
import be.cobaltfilms.alphanote.ai.ReminderChoiceState
import be.cobaltfilms.alphanote.ai.RouteSource
import be.cobaltfilms.alphanote.ai.AISettingsRepository
import be.cobaltfilms.alphanote.ai.FormulaDraftFeature
import be.cobaltfilms.alphanote.ai.JEVOutcome
import be.cobaltfilms.alphanote.ai.JEVTransport
import be.cobaltfilms.alphanote.ai.JevServerProbe
import be.cobaltfilms.alphanote.ai.KeywordIntentRouter
import be.cobaltfilms.alphanote.ai.ModeDecision
import be.cobaltfilms.alphanote.ai.LocalModeClassifier
import be.cobaltfilms.alphanote.ai.ModeRoutingFeature
import be.cobaltfilms.alphanote.ai.NoteMode
import be.cobaltfilms.alphanote.ai.OkHttpJEVTransport
import be.cobaltfilms.alphanote.ai.ThemeClassificationFeature
import be.cobaltfilms.alphanote.data.AppSettings
import be.cobaltfilms.alphanote.data.AppSettingsRepository
import be.cobaltfilms.alphanote.data.NoteRepository
import be.cobaltfilms.alphanote.data.ThemeMode
import be.cobaltfilms.alphanote.services.DeviceIdentity
import be.cobaltfilms.alphanote.services.LauncherIcons
import be.cobaltfilms.alphanote.services.MeetingRecorder
import be.cobaltfilms.alphanote.services.VoiceNotePlayer
import be.cobaltfilms.alphanote.services.VoiceNoteRecorder
import be.cobaltfilms.alphanote.services.VoiceNoteResult
import be.cobaltfilms.alphanote.services.VoiceNoteRules
import be.cobaltfilms.alphanote.vault.VaultEnvelope
import be.cobaltfilms.alphanote.vault.VaultKeyring
import be.cobaltfilms.alphanote.vault.VaultNotes
import be.cobaltfilms.alphanote.timer.AlarmPlayer
import be.cobaltfilms.alphanote.timer.AlarmSound
import be.cobaltfilms.alphanote.ui.theme.ColorTheme
import be.cobaltfilms.alphanote.domain.Converter
import be.cobaltfilms.alphanote.domain.ListModeFormatter
import be.cobaltfilms.alphanote.domain.MathDocumentEvaluator
import be.cobaltfilms.alphanote.domain.MathEvaluator
import be.cobaltfilms.alphanote.domain.MathInlineApplier
import be.cobaltfilms.alphanote.domain.QuantityCalculator
import be.cobaltfilms.alphanote.domain.MathSettings
import be.cobaltfilms.alphanote.domain.NumberStyle
import be.cobaltfilms.alphanote.domain.EmptyNotes
import be.cobaltfilms.alphanote.domain.NoteAttachments
import be.cobaltfilms.alphanote.domain.NoteGrouping
import be.cobaltfilms.alphanote.domain.NoteThemes
import be.cobaltfilms.alphanote.domain.ShelfBar
import be.cobaltfilms.alphanote.domain.ShelfChoice
import be.cobaltfilms.alphanote.domain.ShelfTint
import be.cobaltfilms.alphanote.domain.NoteShelves
import be.cobaltfilms.alphanote.domain.ThemeSorter
import be.cobaltfilms.alphanote.domain.RecipeIngredientExtractor
import be.cobaltfilms.alphanote.domain.Reminders
import be.cobaltfilms.alphanote.domain.ReminderRepeat
import be.cobaltfilms.alphanote.domain.ReminderKind
import be.cobaltfilms.alphanote.domain.ReminderRequest
import be.cobaltfilms.alphanote.reminders.ReminderScheduler
import be.cobaltfilms.alphanote.meetings.MeetingNotes
import be.cobaltfilms.alphanote.meetings.MeetingReportFlow
import be.cobaltfilms.alphanote.meetings.MeetingReportPreview
import be.cobaltfilms.alphanote.meetings.MeetingRules
import be.cobaltfilms.alphanote.meetings.MeetingTranscript
import be.cobaltfilms.alphanote.model.Note
import be.cobaltfilms.alphanote.search.SemanticSearch
import be.cobaltfilms.alphanote.sync.CloudJsonCoder
import be.cobaltfilms.alphanote.sync.CloudNoteDto
import be.cobaltfilms.alphanote.sync.LanSyncCoordinator
import be.cobaltfilms.alphanote.sync.SyncEngine
import be.cobaltfilms.alphanote.sync.SyncRunState
import be.cobaltfilms.alphanote.sync.SyncSettings
import be.cobaltfilms.alphanote.sync.SyncSettingsRepository
import be.cobaltfilms.alphanote.timer.TimerRegistry
import be.cobaltfilms.alphanote.timer.TimerSession
import be.cobaltfilms.alphanote.update.AppUpdateInfo
import be.cobaltfilms.alphanote.update.UpdateManager
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.launch
import org.json.JSONArray
import java.io.File
import java.time.LocalDateTime

/**
 * ViewModel principal — miroir de NoteStore + AIStore (macOS) : notes,
 * édition avec sauvegarde groupée (400 ms), modes, routage de mode, réglages,
 * synchro, mises à jour.
 */
class NoteViewModel(application: Application) : AndroidViewModel(application) {

    private val repository = NoteRepository(application)
    private val appSettingsRepository = AppSettingsRepository(application)
    private val aiSettingsRepository = AISettingsRepository(application)
    private val syncSettingsRepository = SyncSettingsRepository(application)
    private val syncEngine = SyncEngine(application, repository, syncSettingsRepository)
    val lanSync = LanSyncCoordinator(application, repository)
    private val updateManager = UpdateManager(application)
    private val semanticSearchEngine = SemanticSearch()
    private val localClassifier by lazy { LocalModeClassifier(application) }
    private val converter = Converter()
    private val mathEvaluator = MathEvaluator()

    private val _activeNotes = MutableStateFlow<List<Note>>(emptyList())
    val activeNotes: StateFlow<List<Note>> = _activeNotes.asStateFlow()

    private val _archivedNotes = MutableStateFlow<List<Note>>(emptyList())
    val archivedNotes: StateFlow<List<Note>> = _archivedNotes.asStateFlow()

    private val _currentNote = MutableStateFlow<Note?>(null)
    val currentNote: StateFlow<Note?> = _currentNote.asStateFlow()

    /** La note ouverte appartient au coffre, même si son en-tête « vault » vient
     *  d'être effacé (sa ligne enregistrée est scellée) : FLAG_SECURE, écran du
     *  coffre, ni IA ni micro. */
    val currentIsVault: StateFlow<Boolean> = combine(_currentNote, _activeNotes, _archivedNotes) { current, active, archived ->
        current != null && VaultNotes.belongsToVault(current, active.firstOrNull { it.id == current.id } ?: archived.firstOrNull { it.id == current.id })
    }.stateIn(viewModelScope, SharingStarted.Eagerly, false)

    /**
     * Dernière enveloppe que le coffre ouvert n'a pas su ouvrir (autre mot de
     * passe maître). Tant que la note à l'écran n'a pas été essayée (clé d'un
     * autre sel : ~1 s après l'ouverture), l'écran du coffre dit « Ouverture du
     * coffre… », pas « chiffrée avec un autre mot de passe maître ».
     */
    private val _unopenableEnvelope = MutableStateFlow<String?>(null)
    val unopenableEnvelope: StateFlow<String?> = _unopenableEnvelope.asStateFlow()

    private val _settings = MutableStateFlow(AppSettings())
    val settings: StateFlow<AppSettings> = _settings.asStateFlow()

    private val _aiSettings = MutableStateFlow(AISettings())
    val aiSettings: StateFlow<AISettings> = _aiSettings.asStateFlow()

    private val _syncSettings = MutableStateFlow(SyncSettings())
    val syncSettings: StateFlow<SyncSettings> = _syncSettings.asStateFlow()

    private val _syncStatus = MutableStateFlow<SyncRunState>(SyncRunState.Idle)
    val syncStatus: StateFlow<SyncRunState> = _syncStatus.asStateFlow()

    private val _syncMessage = MutableStateFlow("")
    val syncMessage: StateFlow<String> = _syncMessage.asStateFlow()

    private val _aiTestResult = MutableStateFlow("")
    val aiTestResult: StateFlow<String> = _aiTestResult.asStateFlow()

    private val _toast = MutableSharedFlow<String>(extraBufferCapacity = 4)
    val toast: SharedFlow<String> = _toast.asSharedFlow()

    /** Message d'une action de la barre, avec « Annuler » (et « Appliquer : … ») pendant 10 s. */
    private val _barToast = MutableSharedFlow<BarToast>(extraBufferCapacity = 2)
    val barToast: SharedFlow<BarToast> = _barToast.asSharedFlow()

    private val _isRouting = MutableStateFlow(false)
    val isRouting: StateFlow<Boolean> = _isRouting.asStateFlow()

    private val _lastRoute = MutableStateFlow<ModeDecision?>(null)
    val lastRoute: StateFlow<ModeDecision?> = _lastRoute.asStateFlow()

    /** Une demande a créé une autre note : l'écran d'édition l'ouvre (sa route
     *  change), sinon une recomposition rouvrirait l'ancienne note. */
    private val _openNote = MutableSharedFlow<Long>(extraBufferCapacity = 1)
    val openNote: SharedFlow<Long> = _openNote.asSharedFlow()

    private val _semanticResults = MutableStateFlow<List<Note>>(emptyList())
    val semanticResults: StateFlow<List<Note>> = _semanticResults.asStateFlow()

    /** uuid → rayon (choisi, ou proposé par [ThemeSorter]).
     *  Recalculé hors du fil principal après chaque changement. */
    private val _themeByUuid = MutableStateFlow<Map<String, String>>(emptyMap())
    val themeByUuid: StateFlow<Map<String, String>> = _themeByUuid.asStateFlow()

    /** Ordre des rayons affichés : fixé à l'ouverture, il ne bouge pas sous le doigt. */
    private val _shelfOrder = MutableStateFlow<List<String>>(emptyList())
    val shelfOrder: StateFlow<List<String>> = _shelfOrder.asStateFlow()

    data class PendingShelf(val noteId: Long, val name: String)

    /** Note vide créée dans un rayon : elle y va dès la première frappe ([NoteRepository.filePending]). */
    private val _pendingShelf = MutableStateFlow<PendingShelf?>(null)
    val pendingShelf: StateFlow<PendingShelf?> = _pendingShelf.asStateFlow()

    data class ClassificationProgress(val done: Int, val total: Int)

    /** Non null pendant un rangement par JEV. */
    private val _classification = MutableStateFlow<ClassificationProgress?>(null)
    val classification: StateFlow<ClassificationProgress?> = _classification.asStateFlow()

    /** Note vocale en cours (une seule à la fois) et lecture des enregistrements. */
    val voiceRecorder = VoiceNoteRecorder(application)
    val voicePlayer = VoiceNotePlayer()
    /**
     * Registre des notes vocales en cours : la note de chacune, de son départ
     * jusqu'à son ajout à la note (l'arrêt attend la fin du fichier et du
     * texte). Le nettoyage des notes vides ne supprime pas ces notes, et leur
     * suppression demande confirmation.
     */
    private val voiceNoteTargets = mutableListOf<String>()

    val updatePhase: StateFlow<UpdateManager.Phase> = updateManager.phase
    val currentVersion: String get() = updateManager.currentVersion

    private var pendingSave: Job? = null
    private var dirtyNote: Note? = null
    /** Notes sécurisées modifiées coffre fermé, une par note : en mémoire
     *  seulement (jamais écrites en clair), chiffrées à l'ouverture du coffre.
     *  Une seconde note modifiée ne remplace plus la première. */
    private val waitingVaultNotes = LinkedHashMap<Long, Note>()

    /** Les notes telles que la barre les lit et les écrit (Boîte de réception, « Annuler »). */
    private val barNotes = object : BarNotes {
        override suspend fun all(): List<Note> = repository.getAllNotDeleted()
        override suspend fun update(note: Note, content: String): Note {
            val saved = repository.updateNote(note.copy(content = content))
            scheduleReminders(saved)
            if (_currentNote.value?.id == saved.id) _currentNote.value = saved
            noteChanged()
            return saved
        }
        override suspend fun create(content: String): Note {
            val created = repository.createNote(content)
            noteChanged()
            return created
        }
        override suspend fun delete(note: Note) {
            if (_currentNote.value?.id == note.id) _currentNote.value = null
            repository.deleteNote(note)
            ReminderScheduler.sync(getApplication(), note.uuid, "", "", TimerRegistry.shared.alarmSound)
            TimerRegistry.shared.discard(note.uuid)
            noteChanged()
        }
        override fun isWaitingForVault(id: Long): Boolean = waitingVaultNotes.containsKey(id)
        override fun discardTimer(uuid: String) { TimerRegistry.shared.discard(uuid) }
        override fun reopen(id: Long) { if (_currentNote.value?.id != id) _openNote.tryEmit(id) }
    }

    /** Les notes pour une réunion qui se termine : la note à l'écran passe par [edit], comme la frappe. */
    private val meetingNotes = object : MeetingNotes {
        override suspend fun row(uuid: String): Note? {
            flush()
            return repository.getNoteByUuid(uuid)
        }
        override fun isWaitingForVault(note: Note): Boolean = waitingVaultNotes.containsKey(note.id)
        override suspend fun write(uuid: String, change: (Note) -> Note?) {
            val row = row(uuid) ?: return
            val shown = _currentNote.value?.takeIf { it.uuid == uuid }
            if (shown == null) {
                change(row)?.let { replaceCurrent(it, it.content) }
                return
            }
            // Aucune attente entre la lecture de l'écran et l'écriture : aucune frappe n'est perdue.
            val changed = change(shown) ?: return
            edit(changed.content)
            flush()
            if (changed.title != shown.title) rename(shown, changed.title)
        }
        override suspend fun create(uuid: String, title: String, content: String) {
            repository.createNote(content = content, title = title, uuid = uuid)
            noteChanged()
        }
    }

    /** La dernière action de la barre, annulable. En mémoire seulement, jamais sur disque (règle du coffre). */
    private val barSession = CommandBarSession(barNotes)

    /** La barre demande l'heure d'un rappel (décision 8) : ses choix, affichés sous le champ. */
    private val reminderBar = be.cobaltfilms.alphanote.ai.ReminderBarFlow(barSession)
    private val reminderChoices = reminderBar.choices
    val reminderChoice: StateFlow<be.cobaltfilms.alphanote.ai.PendingReminderChoice?> = reminderChoices.choice

    /** Rédaction demandée à la barre (décision 11) : l'aperçu, avant toute écriture. */
    private val writingBar = be.cobaltfilms.alphanote.ai.WritingBarFlow(barSession, barNotes)
    val writingPreview: StateFlow<be.cobaltfilms.alphanote.ai.WritingPreview?> = writingBar.preview
    private var writingJob: Job? = null

    /**
     * Journal local des demandes ⌘K (décision 13) : coupé par défaut, fichier
     * privé hors sauvegarde (noBackupFilesDir), jamais synchronisé ni envoyé.
     * Lu et écrit sur un seul fil, dans l'ordre des demandes.
     */
    private val commandJournal = be.cobaltfilms.alphanote.ai.CommandJournal(
        application.noBackupFilesDir, exportDirectory = java.io.File(application.cacheDir, "exports")
    )
    private val journalLinks = be.cobaltfilms.alphanote.ai.CommandJournalLinks(commandJournal)
    private val journalExecutor = java.util.concurrent.Executors.newSingleThreadExecutor()

    data class JournalState(val enabled: Boolean = false, val count: Int = 0, val notice: String? = null)
    private val _journalState = MutableStateFlow(JournalState())
    val journalState: StateFlow<JournalState> = _journalState.asStateFlow()

    /** Sur le fil du journal ; jamais d'exception (fil arrêté, disque plein) : le journal n'est qu'une mesure. */
    private fun onJournal(block: () -> Unit) {
        runCatching { journalExecutor.execute { runCatching(block) } }
    }

    private fun journal(block: be.cobaltfilms.alphanote.ai.CommandJournalLinks.() -> Unit) = onJournal { journalLinks.block() }

    fun refreshJournal() = onJournal {
        _journalState.value = JournalState(commandJournal.isEnabled(), commandJournal.count(), commandJournal.autoOffNotice())
    }

    fun setJournalEnabled(enabled: Boolean) = onJournal {
        commandJournal.setEnabled(enabled)
        _journalState.value = JournalState(commandJournal.isEnabled(), commandJournal.count(), commandJournal.autoOffNotice())
    }

    fun clearJournal() = onJournal {
        commandJournal.clear()
        _journalState.value = JournalState(commandJournal.isEnabled(), commandJournal.count(), commandJournal.autoOffNotice())
    }

    /** Le journal en JSON, pour « Exporter… ». */
    suspend fun exportJournal(): String = withContext(journalDispatcher) { commandJournal.exportJson() }

    /** Le nom du fichier exporté (dans cacheDir/exports, effacé avec le journal). */
    val journalExportName: String get() = be.cobaltfilms.alphanote.ai.CommandJournal.EXPORT_FILE_NAME
    private val journalDispatcher by lazy { journalExecutor.asCoroutineDispatcher() }

    /** Écritures de la note courante en cours : une relecture faite pendant ce temps est déjà dépassée. */
    private var savesInFlight = 0
    /** Dernière note demandée par open() : une ouverture plus ancienne qui finit après elle
     *  (déchiffrement d'un autre sel, ~1 s) ne la remplace pas à l'écran. */
    private var requestedNoteId = 0L

    init {
        // Journal coupé : une copie exportée restée dans le cache part (décision 13).
        onJournal { commandJournal.removeStaleExport() }
        VaultKeyring.init(application)
        viewModelScope.launch {
            VaultKeyring.isUnlocked.collectLatest { unlocked -> if (unlocked) onVaultOpened() else onVaultClosed() }
        }
        viewModelScope.launch {
            // Avant toute synchro : les lignes « thème : … » deviennent des
            // étagères, une fois par appareil (chaque passe l'attend aussi).
            runCatching { be.cobaltfilms.alphanote.data.ShelfMigration.ensure(application, repository) }
            // Avant toute synchro : les notes à identifiant invalide (reçues
            // avant le correctif) sont renumérotées, sans rien supprimer.
            val quarantined = runCatching { repository.quarantineInvalidUuids() }.getOrDefault(0)
            if (quarantined > 0) {
                showToast("$quarantined note(s) reçue(s) par la synchro avaient un identifiant invalide : renumérotées, rien n'a été supprimé.")
            }
            // Réunions laissées par un arrêt de l'app : finies avant que la synchro n'envoie leur note.
            MeetingRecorder.recover()
            syncEngine.start(viewModelScope)
            lanSync.attach(viewModelScope)
            lanSync.requestSync(0)
        }
        viewModelScope.launch {
            // Après la mise à jour depuis la 0.6.2, l'ancien appairage Wi-Fi est
            // effacé : on le dit une fois dans la liste, pas seulement dans les
            // réglages (sinon la synchro s'arrêtait sans un mot). Montré quand
            // l'écran écoute les messages, puis noté comme montré.
            if (!lanSync.repairingNoticePending) return@launch
            _toast.subscriptionCount.first { it > 0 }
            if (lanSync.takeRepairingNotice()) showToast(LanSyncCoordinator.REPAIRING_TOAST)
        }
        viewModelScope.launch {
            // La sonnerie choisie d'abord : les alarmes reprogrammées la portent.
            runCatching { TimerRegistry.shared.alarmSound = appSettingsRepository.settings.first().alarmSound }
            // App arrêtée de force (sans redémarrage) : les rappels passés entre-temps
            // sont dits une fois, avant d'être reprogrammés (w5-a4).
            runCatching { ReminderScheduler.notifyMissed(application, repository, atLaunch = true) }
            runCatching { ReminderScheduler.rescheduleAll(application, repository) }
            // Minuteurs et alarmes en marche : ils reprennent vie sans que leur note soit ouverte.
            TimerRegistry.shared.reconcile(application, repository)
        }
        viewModelScope.launch {
            repository.activeNotes.collectLatest {
                _activeNotes.value = it
                // Une note passée au coffre (par n'importe quel chemin) : l'action de la barre qui la touche est oubliée.
                barSession.forgetVaultNotes(it)
                // Son aperçu de rédaction aussi : le texte ne reste pas en mémoire.
                it.filter { note -> note.isVault }.forEach { note -> writingBar.forgetNote(note.id) }
                filePendingNote(it)
            }
        }
        viewModelScope.launch { repository.archivedNotes.collectLatest { _archivedNotes.value = it } }
        viewModelScope.launch {
            combine(_activeNotes, _archivedNotes) { active, archived -> active + archived }.collectLatest { notes ->
                // Recalcul différé : une rafale de sauvegardes ne relance pas le classement à chaque fois.
                if (_themeByUuid.value.isNotEmpty()) delay(THEME_REFRESH_DELAY_MS)
                // Une note sécurisée n'est jamais classée : son texte est chiffré.
                val themes = themesOf(notes)
                if (themes != _themeByUuid.value) _themeByUuid.value = themes
                appendNewShelves()
            }
        }
        MeetingRecorder.screen = meetingNotes
        viewModelScope.launch {
            for (message in MeetingRecorder.messages) {
                // Réunion terminée depuis la notification ou au lancement : dit quand un écran écoute.
                _toast.subscriptionCount.first { it > 0 }
                showToast(message)
            }
        }
        // Le micro s'est arrêté tout seul : on garde ce qui a été enregistré.
        voiceRecorder.onInterrupted = { stopVoiceNote(interrupted = true) }
        viewModelScope.launch {
            appSettingsRepository.settings.collectLatest {
                _settings.value = it
                TimerRegistry.shared.alarmSound = it.alarmSound
            }
        }
        viewModelScope.launch { aiSettingsRepository.settings.collectLatest { _aiSettings.value = it } }
        viewModelScope.launch { syncSettingsRepository.settings.collectLatest { _syncSettings.value = it } }
        viewModelScope.launch {
            syncEngine.state.collectLatest {
                // Une nouvelle synchro efface l'ancien message (« Synchronisation terminée »
                // restait affiché sous une erreur plus récente).
                if (it == SyncRunState.Syncing) _syncMessage.value = ""
                _syncStatus.value = it
            }
        }
        // Une fois par processus, sans bruit (comme au lancement sur macOS) : une
        // mise à jour trouvée est annoncée ; hors ligne ou à jour, rien ne s'affiche.
        // L'adresse est lue dans les réglages enregistrés, pas dans _settings
        // (encore la valeur par défaut tant que DataStore n'a pas répondu).
        if (UpdateManager.claimLaunchCheck()) viewModelScope.launch {
            updateManager.checkAtLaunch(appSettingsRepository.settings.first().appcastUrl)?.let {
                showToast("AlphaNote ${it.version} est disponible : Réglages › Mises à jour.")
            }
        }
    }

    // ---- Notes ----

    /** [shelf] : rayon où ira la note, si elle naît vide, à sa première frappe. */
    suspend fun createNoteAndGetId(content: String = "", keyword: String = "", shelf: String? = null): Long {
        flush()
        if (Note(content = content).detectKeyword() != VaultEnvelope.KEYWORD) return repository.createNote(content, keyword).also { note ->
            _pendingShelf.value = NoteShelves.normalizedName(shelf)?.takeIf { EmptyNotes.isDisposable(note) }?.let { PendingShelf(note.id, it) }
        }.id
        // Texte partagé commençant par « vault » : la ligne est créée vide puis
        // chiffrée, jamais écrite en clair (comme addNote sur macOS/iOS).
        // Coffre fermé : il attend en mémoire, derrière l'écran du coffre.
        val created = repository.createNote()
        val note = created.copy(content = content, keyword = VaultEnvelope.KEYWORD)
        val toStore = storable(note)
        if (toStore == null) {
            waitingVaultNotes[created.id] = note
        } else {
            withContext(NonCancellable) { repository.updateNote(toStore) }
            purgeJournalIfNeeded()
            noteChanged()
        }
        return created.id
    }

    fun open(noteId: Long) {
        // Une autre note : la question d'heure laissée sans réponse ne vaut plus.
        if (_currentNote.value?.id != noteId) reminderBar.dismiss()
        requestedNoteId = noteId
        viewModelScope.launch {
            flush()
            // Une autre note : celle qu'on quitte range sa ligne « thème : X » tapée.
            openedText?.first?.takeIf { it != noteId }?.let { absorbTypedTheme(it) }
            // Note qui attend le coffre : son texte, pas la ligne enregistrée (plus ancienne).
            val opened = waitingVaultNotes[noteId] ?: repository.getNoteById(noteId)?.let { displayable(it) }
            // Une frappe arrivée pendant cette lecture (même note) reste à l'écran.
            val typing = dirtyNote?.id == noteId || savesInFlight > 0
            if (requestedNoteId == noteId) {
                _currentNote.value = OpenNoteRefresh.opening(_currentNote.value, opened, typing)
                if (openedText?.first != noteId) openedText = _currentNote.value?.let { it.id to it.content }
            }
        }
    }

    /**
     * La note ouverte et son texte à l'ouverture (ou après la dernière version
     * reçue d'ailleurs) : une ligne « thème : X » tapée depuis est absorbée
     * quand on la quitte ([absorbTypedTheme]), jamais pendant la frappe.
     */
    private var openedText: Pair<Long, String>? = null

    /**
     * Raccourci « thème : X » (décision Q4) : quand on quitte la note [noteId]
     * (retour, autre note, arrière-plan), une ligne de thème tapée depuis
     * l'ouverture ([NoteShelves.absorb]) quitte le texte (une frappe ordinaire :
     * maintenant, cet appareil) et devient l'étagère, rangée maintenant.
     * Rend vrai si une ligne a été absorbée.
     */
    private suspend fun absorbTypedTheme(noteId: Long): Boolean {
        val (id, baseline) = openedText ?: return false
        if (id != noteId) return false
        flush()
        if (waitingVaultNotes.containsKey(noteId)) return false
        // Relue, calculée et écrite en une transaction (texte et étagère ensemble) :
        // une synchro arrivée entre-temps ou une suppression ne sont jamais écrasées.
        val saved = withContext(NonCancellable) { repository.absorbTypedThemeLine(noteId, baseline) }
        if (saved == null) {
            repository.getNoteById(noteId)?.let { openedText = id to it.content }
            return false
        }
        withContext(NonCancellable) {
            openedText = id to saved.content
            scheduleReminders(saved)
            val shown = _currentNote.value
            if (shown?.id == noteId && dirtyNote == null) {
                _currentNote.value = shown.copy(
                    content = saved.content, keyword = saved.keyword, updatedAt = saved.updatedAt,
                    lastModifiedByDeviceId = saved.lastModifiedByDeviceId, shelf = saved.shelf, shelfUpdatedAt = saved.shelfUpdatedAt
                )
            }
            noteChanged()
        }
        return true
    }

    /**
     * Suit la note ouverte dans la base tant que son écran est affiché : une
     * synchro (Wi-Fi, Nextcloud, automatique ou non) qui l'a réécrite remplace
     * l'ancienne copie à l'écran, sauf pendant la frappe (sinon la frappe
     * suivante réécrirait l'ancien texte par-dessus). Rend la main quand la
     * note a été supprimée sur un autre appareil : l'écran se ferme alors.
     */
    suspend fun followOpenNote(noteId: Long) {
        val deviceId = DeviceIdentity.currentDeviceId(getApplication())
        repository.observeNote(noteId).first { stored ->
            val shown = _currentNote.value?.takeIf { it.id == noteId }
            val editing = dirtyNote != null || savesInFlight > 0
            // Note qui attend le coffre : son texte, pas la ligne enregistrée (comme open).
            val fresh = stored?.let { waitingVaultNotes[noteId] ?: displayable(it) }
            when (val action = OpenNoteRefresh.decide(shown, fresh, editing, deviceId)) {
                OpenNoteRefresh.Action.Keep -> false
                is OpenNoteRefresh.Action.Show -> {
                    _currentNote.value = action.note
                    // Version reçue d'ailleurs : une ligne de thème qu'elle porte n'a pas été tapée ici.
                    if (openedText?.first == noteId && action.note.content != shown?.content) openedText = noteId to action.note.content
                    false
                }
                OpenNoteRefresh.Action.Gone -> {
                    _currentNote.value = null
                    showToastAfterLeaving(OpenNoteRefresh.deletedElsewhereMessage(shown?.effectiveTitle.orEmpty()))
                    true
                }
            }
        }
    }

    /** Sortie de l'écran ou passage en arrière-plan : on écrit, et une note
     *  vocale en cours se termine (Android coupe le micro d'une app en arrière-plan).
     *  [recreating] (rotation, mode sombre) : on écrit seulement ; l'enregistrement
     *  et la lecture, tenus par ce ViewModel, continuent dans l'écran recréé. */
    fun close(recreating: Boolean = false) {
        if (!recreating) {
            // Note quittée : la question d'heure en attente disparaît, rien n'est créé.
            reminderBar.dismiss()
            stopVoiceNote()
            voicePlayer.stop()
        }
        val leaving = _currentNote.value?.id
        viewModelScope.launch {
            flush()
            // Note quittée (retour, arrière-plan) : sa ligne « thème : X » tapée devient l'étagère.
            if (!recreating && leaving != null) absorbTypedTheme(leaving)
        }
    }

    /**
     * Copie une image choisie dans la note courante et ajoute sa ligne au texte.
     * La référence va toujours à la note sous laquelle le fichier a été copié,
     * même si une autre note est ouverte entre-temps (comme sur Mac et iOS).
     * Jamais dans une note du coffre ni une note minuteur.
     */
    fun addImage(source: Uri) {
        val current = _currentNote.value ?: return
        if (!be.cobaltfilms.alphanote.domain.ImageTextFlow.accepts(current) || currentIsVault.value) {
            showToast(if (current.keyword == "timer") "Pas d'image dans une note minuteur." else "Pas d'image dans une note sécurisée : elle ne serait pas chiffrée.")
            return
        }
        viewModelScope.launch {
            val name = withContext(Dispatchers.IO) { NoteAttachments.import(getApplication(), current.uuid, source) }
            if (name == null) { showToast("Cette image ne peut pas être lue."); return@launch }
            if (!attachImage(current.id, current.uuid, name)) {
                NoteAttachments.remove(getApplication(), current.uuid, name)
                showToast("La note a changé pendant l'import : l'image n'est pas ajoutée.")
                return@launch
            }
            recognizeImageText(current.id, name, source)
        }
    }

    /** La ligne de l'image, en fin de note, dans la note [noteId] (ouverte ou non). Faux : note partie, du coffre ou minuteur. */
    private suspend fun attachImage(noteId: Long, noteUuid: String, name: String): Boolean {
        val shown = _currentNote.value
        if (shown?.id == noteId) {
            if (!be.cobaltfilms.alphanote.domain.ImageTextFlow.accepts(shown) || currentIsVault.value) return false
            // Les références d'images restent groupées en fin de note (l'éditeur les cache).
            edit(NoteAttachments.addingImage(shown.content, name))
            return true
        }
        flush()
        val fresh = repository.getNoteById(noteId)?.takeIf { it.uuid == noteUuid } ?: return false
        if (!be.cobaltfilms.alphanote.domain.ImageTextFlow.accepts(fresh) || waitingVaultNotes.containsKey(fresh.id)) return false
        replaceCurrent(fresh, NoteAttachments.addingImage(fresh.content, name))
        return true
    }

    /** Moteur du texte des images (décision 10) : ML Kit embarqué ; jamais le réseau. */
    var imageTextRecognizer: be.cobaltfilms.alphanote.services.ImageTextRecognizer = be.cobaltfilms.alphanote.services.MlKitImageTextRecognizer

    /** Le dernier texte d'image inséré, pour « Retirer le texte ». En mémoire seulement. */
    private var lastImageText: Triple<Long, Long, String>? = null // (id, note, bloc)
    private var imageTextIds = 0L

    private fun belongsToVault(note: Note): Boolean =
        waitingVaultNotes.containsKey(note.id) || (_currentNote.value?.id == note.id && currentIsVault.value)

    /**
     * Reconnaît le texte de l'image en arrière-plan, puis l'écrit sous la note
     * telle qu'elle est à ce moment-là, avec « Retirer le texte » pendant 10 s.
     * Jamais dans le coffre ; rien si le réglage est coupé ou si l'image n'a pas
     * de texte ; un message si l'image n'est plus dans la note.
     */
    private fun recognizeImageText(noteId: Long, image: String, source: Uri) {
        if (!_settings.value.recognizeImageText) return
        val app = getApplication<Application>()
        viewModelScope.launch {
            val block = be.cobaltfilms.alphanote.domain.ImageTextFlow.recognize(
                recognize = { withContext(Dispatchers.Default) { imageTextRecognizer.recognize(app, source) } },
                enabled = { _settings.value.recognizeImageText },
                read = { _currentNote.value?.takeIf { it.id == noteId } ?: repository.getNoteById(noteId) },
                belongsToVault = ::belongsToVault
            ) ?: return@launch
            val placed = writeAtNote(noteId) { note -> be.cobaltfilms.alphanote.domain.ImageTextFlow.place(block, image, note, ::belongsToVault) }
            if (!placed) {
                showToast("Texte de l'image non ajouté : l'image n'est plus dans la note (ou la note a changé de nature).")
                return@launch
            }
            val id = ++imageTextIds
            lastImageText = Triple(id, noteId, block)
            announceImageText(id)
        }
    }

    /**
     * Écrit [change] dans la note [noteId] sans perdre une frappe : la note ouverte
     * passe par [edit] (même chemin que la frappe) ; une autre note est relue
     * après l'écriture en attente, et l'écriture est retentée une fois si une
     * frappe est arrivée entre-temps. Faux : [change] a refusé.
     */
    private suspend fun writeAtNote(noteId: Long, change: (Note) -> String?): Boolean {
        _currentNote.value?.takeIf { it.id == noteId }?.let { shown ->
            val content = change(shown) ?: return false
            edit(content)
            return true
        }
        repeat(2) { attempt ->
            flush()
            if (_currentNote.value?.id == noteId) return writeAtNote(noteId, change)
            val fresh = repository.getNoteById(noteId) ?: return false
            if (dirtyNote?.id == noteId || savesInFlight > 0) { if (attempt == 0) { delay(50); return@repeat } }
            val content = change(fresh) ?: return false
            replaceCurrent(fresh, content)
            return true
        }
        return false
    }

    /** Le message du texte d'image ; ajouté à un message de la barre encore à l'écran plutôt que de le remplacer. */
    private fun announceImageText(id: Long) {
        val action = BarToastAction.UndoImageText(id)
        val live = lastBarToast?.takeIf { android.os.SystemClock.elapsedRealtime() - lastBarToastAt < BarToastAction.DURATION_MS }
        val toast = if (live != null && live.actions.none { it is BarToastAction.UndoImageText })
            BarToast("${live.text} — Texte de l'image ajouté.", live.actions + action)
        else BarToast("Texte de l'image ajouté sous la note.", listOf(action))
        emitBarToast(toast)
    }

    private var lastBarToast: BarToast? = null
    private var lastBarToastAt = 0L

    private fun emitBarToast(toast: BarToast) {
        lastBarToast = toast
        lastBarToastAt = android.os.SystemClock.elapsedRealtime()
        _barToast.tryEmit(toast)
    }

    /** « Retirer le texte » : le bloc part, le reste de la note (tapé depuis) reste. */
    private fun undoImageText(id: Long) {
        val (lastId, noteId, block) = lastImageText ?: run { showToast(BarAction.STALE); return }
        if (lastId != id) { showToast(BarAction.STALE); return }
        viewModelScope.launch {
            val done = writeAtNote(noteId) { note ->
                note.takeIf { !it.isVault && !belongsToVault(it) }?.let { be.cobaltfilms.alphanote.domain.ImageText.removing(block, it.content) }
            }
            if (!done) { showToast("Le texte de l'image a changé : rien n'est retiré."); return@launch }
            lastImageText = null
            showToast("Texte de l'image retiré.")
        }
    }

    /** Retire la ligne d'une image (ou d'une transcription) et son fichier ; une ligne de texte qui la cite au passage reste. */
    fun removeImage(name: String) {
        val current = _currentNote.value ?: return
        NoteAttachments.remove(getApplication(), current.uuid, name)
        edit(NoteAttachments.removingReference(name, current.content))
    }

    /**
     * Donne un nom à une voix de la transcription [name]. Un fichier joint ne
     * change jamais (la synchro ne le renvoie pas) : la version renommée prend sa place.
     */
    fun renameVoice(name: String, voice: Int, newName: String) {
        val uuid = _currentNote.value?.uuid ?: return
        val root = NoteAttachments.root(getApplication())
        viewModelScope.launch {
            val target = NoteAttachments.newTranscriptName()
            val written = withContext(Dispatchers.IO) {
                runCatching {
                    val old = MeetingTranscript.load(root, uuid, name) ?: return@runCatching false
                    val renamed = old.naming(voice, newName)
                    if (renamed == old) return@runCatching null
                    val file = NoteAttachments.fileIn(root, uuid, target) ?: return@runCatching false
                    file.writeText(renamed.encoded())
                    true
                }.getOrDefault(false)
            } ?: return@launch
            val current = _currentNote.value
            if (!written || current?.uuid != uuid || name !in NoteAttachments.transcriptNames(current.content)) {
                NoteAttachments.remove(getApplication(), uuid, target)
                showToast("Le nom n'a pas été enregistré.")
                return@launch
            }
            edit(current.content.split("\n").joinToString("\n") { if (it == NoteAttachments.markdown(name)) NoteAttachments.markdown(target) else it })
            NoteAttachments.remove(getApplication(), uuid, name)
        }
    }

    // ---- Rayons ----

    /** Rayons de [notes], choisis ou proposés. Une note sécurisée n'est jamais classée : son texte est chiffré. */
    private suspend fun themesOf(notes: List<Note>): Map<String, String> {
        val items = notes.filter { !it.isVault }.map { ThemeSorter.Item(it.uuid, it.title, it.content, it.keyword, it.shelfName) }
        return withContext(Dispatchers.Default) { ThemeSorter.assign(items) }
    }

    private fun appendNewShelves() {
        val known = _shelfOrder.value.map(NoteThemes::key).toSet()
        val added = ShelfBar.entries(_activeNotes.value, _themeByUuid.value, _shelfOrder.value, ShelfChoice.All)
            .map { it.name }.filter { NoteThemes.key(it) !in known }
        if (added.isNotEmpty()) _shelfOrder.value += added
    }

    /** App quittée : à la prochaine ouverture, du plus rempli au moins rempli. */
    private fun resetShelfOrder() {
        _shelfOrder.value = if (_themeByUuid.value.isEmpty()) emptyList()
        else ShelfBar.entries(_activeNotes.value, _themeByUuid.value, emptyList(), ShelfChoice.All).map { it.name }
    }

    /** La note créée dans un rayon n'est plus vide (texte, titre, image, note vocale) : elle y va. */
    private fun filePendingNote(notes: List<Note>) {
        val pending = _pendingShelf.value ?: return
        val note = notes.firstOrNull { it.id == pending.noteId } ?: return
        if (EmptyNotes.isDisposable(note)) return
        _pendingShelf.value = null
        if (note.isVault) return
        viewModelScope.launch {
            val saved = repository.filePending(note.id, pending.name) ?: return@launch
            showFiled(listOf(saved))
            noteChanged()
        }
    }

    /** Tout de suite à l'écran, sans attendre le classement. */
    private fun showFiled(saved: List<Note>) {
        val themes = _themeByUuid.value.toMutableMap()
        for (note in saved) {
            updateShownFlags(note.id) { it.copy(shelf = note.shelf, shelfUpdatedAt = note.shelfUpdatedAt) }
            note.shelfName?.let { themes[note.uuid] = it } ?: themes.remove(note.uuid)
        }
        _themeByUuid.value = themes
        appendNewShelves()
    }

    /** Dernier rangement fait ici, pour « Annuler ». En mémoire seulement. */
    private var lastFiling: Pair<Long, List<NoteRepository.Filing>>? = null
    private var filingIds = 0L

    private fun announceFiling(message: String, filings: List<NoteRepository.Filing>) {
        val id = ++filingIds
        lastFiling = id to filings
        emitBarToast(BarToast(message, listOf(BarToastAction.UndoFiling(id))))
    }

    /**
     * Range la note dans le rayon [shelf] (`null` : l'en retire, il redevient
     * proposé), avec « Annuler ». Seuls le rayon et sa date changent
     * ([NoteRepository.setShelf]) : ni le texte, ni la date de la note. Une
     * ligne « thème : … » tapée et pas encore absorbée l'est d'abord, puis le
     * rayon choisi l'emporte. Un nom déjà pris (« cuisine ») garde son
     * écriture (« Cuisine »).
     */
    fun fileNote(note: Note, shelf: String?) {
        if (note.isVault) { showToast("Une note du coffre n'a jamais de rayon."); return }
        if (_pendingShelf.value?.noteId == note.id) {
            _pendingShelf.value = null
            // Encore vide, pas encore rangée : elle n'ira nulle part.
            if (shelf == null) return
        }
        val name = NoteShelves.normalizedName(shelf)?.let { wanted ->
            _themeByUuid.value.values.sorted().firstOrNull { NoteThemes.key(it) == NoteThemes.key(wanted) } ?: wanted
        }
        viewModelScope.launch {
            flush()
            absorbTypedTheme(note.id)
            val fresh = repository.getNoteById(note.id) ?: return@launch
            if (fresh.isVault) return@launch
            val saved = repository.setShelf(fresh, name) ?: return@launch
            showFiled(listOf(saved))
            noteChanged()
            announceFiling(name?.let { "Rangée dans $it" } ?: "Retirée du rayon", listOf(NoteRepository.Filing(fresh.uuid, fresh.shelfName, name)))
        }
    }

    private fun undoFiling(id: Long) {
        val filings = lastFiling?.takeIf { it.first == id }?.second ?: return
        lastFiling = null
        viewModelScope.launch {
            flush()
            val restored = repository.undoFiling(filings)
            if (restored.isEmpty()) return@launch
            showFiled(restored)
            noteChanged()
        }
    }

    fun setShelfTint(shelf: String, tint: ShelfTint?) = viewModelScope.launch { appSettingsRepository.setShelfTint(shelf, tint) }
    fun setMarkdownInterpreted(uuid: String, interpreted: Boolean) = viewModelScope.launch { appSettingsRepository.setMarkdownInterpreted(uuid, interpreted) }
    fun resetShelfTints() = viewModelScope.launch { appSettingsRepository.resetShelfTints() }
    fun setShelfChoice(choice: ShelfChoice) = viewModelScope.launch { appSettingsRepository.setShelf(choice) }

    // ---- Rangement par JEV ----

    /** Notes qu'un rangement par JEV enverrait au serveur. */
    val jevCandidateCount: Int
        get() = ThemeClassificationFeature.candidates(_activeNotes.value + _archivedNotes.value, _themeByUuid.value).size

    /** Adresse du serveur de décision, pour le dire avant d'envoyer quoi que ce soit. */
    val jevServerName: String? get() = _aiSettings.value.config?.url

    /** « Ranger avec JEV » ne demande confirmation que si un serveur peut répondre. */
    val canClassifyWithJev: Boolean get() = _aiSettings.value.config != null

    /**
     * Réglages IA pour une demande qui part : si le Keystore avait refusé le
     * secret du jeton, il est relu maintenant (un refus n'est jamais gardé).
     */
    private suspend fun aiForRequest(): AISettings =
        aiSettingsRepository.forRequest(_aiSettings.value).also { _aiSettings.value = it }

    /** Réglages › IA rouverts après un refus du Keystore : relit le secret. */
    fun retryAccessSecretRead() {
        if (_aiSettings.value.accessSecretRefused) viewModelScope.launch { aiForRequest() }
    }

    /**
     * Envoie au serveur JEV les notes de « Sans rayon » (jamais celles du
     * coffre, ni celles qui semblent contenir une donnée sensible) et range
     * chacune dans le rayon décidé (hors du texte). Déclenché par
     * l'utilisateur seulement, autant de fois qu'il veut.
     */
    fun classifyWithJev(transport: JEVTransport = OkHttpJEVTransport) {
        if (_classification.value != null) return
        // Null si l'IA est désactivée ou sans serveur.
        val config = _aiSettings.value.config
        if (config == null) {
            showToast("Active l'IA et indique le serveur JEV dans Réglages › IA.")
            return
        }
        // Levé tout de suite : une seconde demande ne part pas en parallèle.
        _classification.value = ClassificationProgress(0, 0)
        viewModelScope.launch {
            val outcome = try {
                flush()
                // Relu si le Keystore avait refusé le secret ; sinon, le refus est dit à la fin.
                val requestConfig = aiForRequest().config ?: return@launch
                // Rayons recalculés sur le texte de maintenant, pas ceux du dernier affichage.
                val all = repository.getAllNotDeleted()
                val candidates = ThemeClassificationFeature.candidates(all, themesOf(all))
                if (candidates.isEmpty()) {
                    showToast(ThemeClassificationFeature.NOTHING_TO_SEND)
                    return@launch
                }
                _classification.value = ClassificationProgress(0, candidates.size)
                ThemeClassificationFeature.classify(candidates, requestConfig, transport) { done, total ->
                    _classification.value = ClassificationProgress(done, total)
                }
            } finally {
                _classification.value = null
            }

            flush()
            val filed = mutableListOf<Note>()
            for ((uuid, theme) in outcome.themes) {
                // Relue : la note a pu être rangée à la main ou supprimée entre-temps.
                val fresh = repository.getNoteByUuid(uuid) ?: continue
                if (fresh.isDeleted || fresh.isVault || fresh.shelfName != null) continue
                // Le rayon seul : jamais une ligne dans le texte, ni la date de la note.
                repository.setShelf(fresh, theme)?.let(filed::add)
            }
            val summary = ThemeClassificationFeature.summary(filed.mapNotNull { it.shelfName }, outcome.unsorted, outcome.failed)
            val message = outcome.error?.let { "$summary $it" } ?: summary
            if (filed.isEmpty()) { showToast(message); return@launch }
            showFiled(filed)
            // Une seule notification de synchro pour tout le rangement.
            noteChanged()
            announceFiling(message, filed.map { NoteRepository.Filing(it.uuid, null, it.shelfName) })
        }
    }

    // ---- Tri en série ----

    fun archiveNotes(batch: List<Note>) {
        viewModelScope.launch {
            flush()
            val stoppedTimers = TimerRegistry.shared.stopForArchivedNotes(batch.filterNot { it.archived }.map { it.uuid })
            for (note in batch) {
                if (note.archived) continue
                repository.archiveNote(note)
                if (_currentNote.value?.id == note.id) _currentNote.value = _currentNote.value?.copy(archived = true)
                followArchiving(note.id)
            }
            // Après le toast d'archivage de la liste : les minuteurs arrêtés avec les notes.
            stoppedTimers?.let { showToast(it) }
            noteChanged()
        }
    }

    fun deleteNotes(batch: List<Note>) {
        // Avant toute attente : un arrêt (sortie de l'écran) ne garderait pas l'enregistrement d'une note supprimée.
        batch.forEach(::abandonVoiceNoteOf)
        viewModelScope.launch {
            flush()
            voicePlayer.stop()
            for (note in batch) {
                if (_currentNote.value?.id == note.id) _currentNote.value = null
                repository.deleteNote(note)
                // Les fichiers joints (images, enregistrements) partent avec la note.
                withContext(Dispatchers.IO) { NoteAttachments.removeAll(getApplication(), note.uuid) }
                ReminderScheduler.sync(getApplication(), note.uuid, "", "", TimerRegistry.shared.alarmSound)
                TimerRegistry.shared.discard(note.uuid)
            }
            noteChanged()
        }
    }

    // ---- Notes vocales ----

    /** Démarre une note vocale dans la note courante (autorisation micro déjà accordée). */
    fun startVoiceNote() {
        val note = _currentNote.value ?: return
        if (voiceRecorder.isRecording) return
        if (MeetingRecorder.isActive) { showToast("Une réunion s'enregistre : termine-la d'abord."); return }
        if (note.isVault || currentIsVault.value) { showToast("Pas de note vocale dans une note sécurisée : l'audio ne serait pas chiffré."); return }
        voicePlayer.stop()
        // Inscrite avant le départ : aucun nettoyage ne supprime la note, même
        // vide, tant que l'enregistrement n'y est pas ajouté.
        voiceNoteTargets.add(note.uuid)
        // Une suppression reçue par la synchro n'efface pas le dossier où l'audio s'écrit.
        NoteAttachments.Recordings.begin(note.uuid)
        if (!voiceRecorder.start(note.uuid)) {
            voiceNoteTargets.remove(note.uuid)
            finishRecording(note.uuid)
            showToast(voiceRecorder.error ?: "Enregistrement impossible.")
        }
    }

    /** Fin d'une note vocale : une suppression reçue pendant l'enregistrement est faite si la note est toujours supprimée. */
    private fun finishRecording(uuid: String) {
        viewModelScope.launch(NonCancellable) { finishRecordingNow(uuid) }
    }

    private suspend fun finishRecordingNow(uuid: String) {
        withContext(Dispatchers.IO) {
            NoteAttachments.Recordings.finish(uuid) { repository.getNoteByUuid(uuid)?.isDeleted ?: true }
        }
    }

    /** Termine : l'enregistrement rejoint la note où il a commencé, même si une autre est affichée ; le message dit ce qui a été gardé. */
    fun stopVoiceNote(interrupted: Boolean = false) {
        if (!voiceRecorder.isRecording) return
        val target = voiceRecorder.noteUuid
        viewModelScope.launch {
            // Jusqu'au bout, même si le ViewModel se ferme entre-temps (retour
            // qui quitte l'app juste après) : sinon le fichier restait sans sa note.
            withContext(NonCancellable) {
                try {
                    val result = voiceRecorder.stop()
                    if (result == null) {
                        showToast(voiceRecorder.error ?: "Enregistrement trop court : rien n'a été gardé.")
                        return@withContext
                    }
                    val issue = voiceRecorder.transcriptionIssue
                    val outcome = addVoiceNote(result)
                    showToast(VoiceNoteRules.message(outcome, result.transcript, issue, interrupted))
                } finally {
                    voiceNoteTargets.remove(target)
                    finishRecordingNow(target)
                }
            }
        }
    }

    /** Abandonne : le fichier est supprimé, rien n'est ajouté à la note. */
    fun cancelVoiceNote() {
        if (!voiceRecorder.isRecording) return
        val target = voiceRecorder.noteUuid
        voiceNoteTargets.remove(target)
        voiceRecorder.cancel()
        finishRecording(target)
    }

    /** Une note vocale ou une réunion vise cette note (enregistrement, ou ajout pas encore fait). */
    private fun isRecording(uuid: String): Boolean = uuid in voiceNoteTargets || MeetingRecorder.isRecording(uuid)

    /** Supprimée sans confirmation : une note vide ([EmptyNotes]) sans enregistrement en cours. */
    fun deletesWithoutConfirmation(note: Note): Boolean = EmptyNotes.isDisposable(note) && !isRecording(note.uuid)

    /** Ce que la confirmation de suppression ajoute quand un enregistrement partirait avec la note. */
    fun recordingLostWith(note: Note): String? = when {
        MeetingRecorder.isRecording(note.uuid) -> "l'enregistrement de la réunion abandonné"
        note.uuid in voiceNoteTargets -> "la note vocale en cours d'enregistrement abandonnée"
        else -> null
    }

    /** La note supprimée ici est celle de l'enregistrement en cours : il est abandonné, et on le dit. */
    private fun abandonVoiceNoteOf(note: Note) {
        if (MeetingRecorder.isRecording && MeetingRecorder.isRecording(note.uuid)) {
            MeetingRecorder.cancel()
            showToast("Note supprimée : l'enregistrement de la réunion est abandonné.")
        }
        if (!voiceRecorder.isRecording || voiceRecorder.noteUuid != note.uuid) return
        cancelVoiceNote()
        showToast("Note supprimée : l'enregistrement en cours est abandonné.")
    }

    /**
     * Transcription dans le texte, référence du fichier en fin de note. Une
     * note supprimée sur un autre appareil pendant l'enregistrement revit
     * avec lui ; sinon, quand il n'est pas gardé, le fichier est supprimé.
     */
    private suspend fun addVoiceNote(result: VoiceNoteResult): VoiceNoteRules.Outcome {
        flush()
        val row = repository.getNoteByUuid(result.noteUuid)
        val waitingVault = row != null && waitingVaultNotes.containsKey(row.id)
        // La suppression reçue a pu emporter le dossier de la note, et l'audio avec.
        val audioKept = withContext(Dispatchers.IO) {
            NoteAttachments.file(getApplication(), result.noteUuid, result.audioName)?.exists() == true
        }
        val outcome = VoiceNoteRules.outcome(row, waitingVault, DeviceIdentity.currentDeviceId(getApplication()), audioKept, result.transcript)
        when (outcome) {
            VoiceNoteRules.Outcome.ADDED, VoiceNoteRules.Outcome.REVIVED, VoiceNoteRules.Outcome.REVIVED_AUDIO_LOST -> {
                val note = checkNotNull(row).copy(isDeleted = false, deletedAt = null)
                replaceCurrent(note, VoiceNoteRules.content(outcome, note.content, result.audioName, result.transcript))
            }
            VoiceNoteRules.Outcome.NOTE_DELETED, VoiceNoteRules.Outcome.VAULT ->
                withContext(Dispatchers.IO) { NoteAttachments.remove(getApplication(), result.noteUuid, result.audioName) }
        }
        return outcome
    }

    /** Supprime un enregistrement (fichier et référence) ; la transcription,
     *  devenue du texte de la note, reste. */
    fun removeVoiceNote(name: String) {
        val current = _currentNote.value ?: return
        voicePlayer.stop()
        NoteAttachments.remove(getApplication(), current.uuid, name)
        edit(NoteAttachments.removingReference(name, current.content))
    }

    // ---- Réunions (docs/REUNIONS.md) ----

    /** Démarre une réunion dans la note courante (autorisation micro déjà accordée) ; elle continue hors de cet écran. */
    fun startMeeting() {
        val note = _currentNote.value ?: return
        val refusal = MeetingRules.refusal(note, currentIsVault.value)
            ?: "Une note vocale s'enregistre : termine-la d'abord.".takeIf { voiceRecorder.isRecording || voiceRecorder.isStopping }
        if (refusal != null) { showToast(refusal); return }
        voicePlayer.stop()
        MeetingRecorder.start(note.uuid)?.let(::showToast)
    }

    private val meetingReport = MeetingReportFlow()
    val meetingReportPreview: StateFlow<MeetingReportPreview?> = meetingReport.preview
    private var meetingReportJob: Job? = null

    /** « Compte rendu » : l'aperçu s'ouvre et dit où ira la transcription ; rien ne part encore. */
    fun openMeetingReport(transcript: MeetingTranscript) { _currentNote.value?.let { meetingReport.open(it, transcript) } }

    /** « Envoyer au serveur JEV ». */
    fun sendMeetingReport() {
        val noteId = meetingReport.preview.value?.noteId ?: return
        meetingReportJob?.cancel()
        meetingReportJob = viewModelScope.launch {
            val config = aiForRequest().config ?: return@launch
            val note = _currentNote.value?.takeIf { it.id == noteId } ?: return@launch
            meetingReport.send(note.content, config)
        }
    }

    /** Annuler ou retour : la rédaction s'arrête, une réponse tardive n'est ni montrée ni écrite. */
    fun closeMeetingReport() {
        meetingReportJob?.cancel()
        meetingReportJob = null
        meetingReport.close()
    }

    fun addMeetingReport() {
        viewModelScope.launch { if (meetingReport.add(::writeAtNote)) showToast("Compte rendu ajouté sous la note, à relire.") }
    }

    /** Modification en mémoire, persistée au plus toutes les 400 ms. */
    fun edit(content: String) {
        val current = _currentNote.value ?: return
        if (current.content == content) return
        // Enveloppe à l'écran (chiffrée avec un autre mot de passe maître) :
        // retouchée, elle ne s'ouvrirait plus nulle part.
        if (!VaultNotes.acceptsEdit(current)) return
        val updated = current.copy(content = content, keyword = current.copy(content = content).detectKeyword())
        _currentNote.value = updated
        dirtyNote = updated
        pendingSave?.cancel()
        pendingSave = viewModelScope.launch {
            delay(SAVE_DEBOUNCE_MS)
            pendingSave = null
            persistDirty() // ne passe pas par flush() : il annulerait ce job, donc l'écriture
        }
    }

    /**
     * Écrit tout de suite la modification en attente (changement d'écran,
     * arrière-plan, avant une action sur la note). Rend la main quand plus rien
     * n'attend : une frappe arrivée pendant l'écriture est écrite aussi.
     */
    suspend fun flush() {
        do {
            pendingSave?.cancel(); pendingSave = null
            persistDirty()
        } while (dirtyNote != null)
    }

    private suspend fun persistDirty() {
        val dirty = dirtyNote ?: return
        val toStore = storable(dirty)
        // Une frappe arrivée pendant cette lecture est plus récente : elle reste
        // en attente (sa propre sauvegarde l'écrira), sinon elle était perdue.
        // Même texte (copie faite par un renommage) : rien de plus à écrire.
        val pending = dirtyNote
        if (pending === dirty || (pending?.id == dirty.id && pending.content == dirty.content)) dirtyNote = null
        // Note sécurisée et coffre fermé : elle attend en mémoire, jamais écrite
        // en clair, et la modification d'une autre note ne l'efface pas.
        if (toStore == null) { waitingVaultNotes[dirty.id] = dirty; barSession.forgetNote(dirty.id); return }
        // L'écriture ne doit jamais être interrompue à mi-chemin : une frappe
        // ou un retour arrière qui annule la coroutine ne perd pas la note.
        // Le texte seulement : une copie restée en retard sur une synchro ne
        // ramène pas en arrière le titre, l'épingle, l'archive ni la suppression.
        savesInFlight++
        val saved = try {
            withContext(NonCancellable) { repository.saveTypedText(toStore) }
        } finally {
            savesInFlight--
        }
        // Écrite : une copie en attente du coffre est dépassée et ne doit plus
        // la remplacer à l'ouverture (comme releaseHeld côté Mac).
        waitingVaultNotes.remove(dirty.id)
        scheduleReminders(toStore)
        purgeJournalIfNeeded()
        if (_currentNote.value?.id == saved.id) {
            _currentNote.value = _currentNote.value?.copy(
                updatedAt = saved.updatedAt, keyword = saved.keyword, lastModifiedByDeviceId = saved.lastModifiedByDeviceId,
                isDeleted = false, deletedAt = null
            )
        }
        noteChanged()
    }

    private fun persistNow(note: Note, unseal: Boolean = false) {
        viewModelScope.launch {
            pendingSave?.cancel()
            dirtyNote = null
            val toStore = storable(note, unseal) ?: run { waitingVaultNotes[note.id] = note; barSession.forgetNote(note.id); return@launch }
            waitingVaultNotes.remove(note.id)
            scheduleReminders(toStore)
            savesInFlight++
            val saved = try { repository.updateNote(toStore) } finally { savesInFlight-- }
            purgeJournalIfNeeded()
            // À l'écran, le texte en clair (pas l'enveloppe stockée). Une frappe
            // faite pendant l'écriture reste à l'écran (elle sera écrite à son tour).
            val shown = _currentNote.value
            if (shown == note) _currentNote.value = saved.copy(content = note.content)
            else if (shown?.id == saved.id) _currentNote.value = shown.copy(updatedAt = saved.updatedAt, lastModifiedByDeviceId = saved.lastModifiedByDeviceId)
            noteChanged()
        }
    }

    /**
     * Épingle ou désépingle. La frappe en attente est écrite d'abord (comme pour
     * l'archive), puis seule l'épingle change à l'écran : relire la ligne
     * enregistrée y remettait un texte sans les dernières lettres tapées, que la
     * frappe suivante écrivait ensuite par-dessus.
     */
    fun togglePin(note: Note) {
        viewModelScope.launch {
            flush()
            val pinned = !note.isPinned
            repository.setPinned(note, pinned)
            updateShownFlags(note.id) { it.copy(isPinned = pinned) }
            showToast(if (pinned) "Note épinglée" else "Note désépinglée")
            noteChanged()
        }
    }

    fun archive(note: Note) {
        viewModelScope.launch {
            flush()
            val toast = TimerRegistry.shared.stopForArchivedNote(note.uuid)
            repository.archiveNote(note)
            updateShownFlags(note.id) { it.copy(archived = true) }
            followArchiving(note.id)
            showToast(toast)
            noteChanged()
        }
    }

    fun unarchive(note: Note) {
        viewModelScope.launch {
            flush()
            repository.unarchiveNote(note)
            updateShownFlags(note.id) { it.copy(archived = false) }
            followArchiving(note.id)
            noteChanged()
        }
    }

    /** Épingle ou archive changée : la note à l'écran et sa copie en attente du coffre gardent leur texte, seul le drapeau change. */
    private fun updateShownFlags(id: Long, change: (Note) -> Note) {
        waitingVaultNotes[id]?.let { waitingVaultNotes[id] = change(it) }
        _currentNote.value?.takeIf { it.id == id }?.let { _currentNote.value = change(it) }
    }

    /** La copie part de la ligne enregistrée (chiffrée pour une note sécurisée), jamais du texte déchiffré affiché. */
    fun duplicate(note: Note) {
        viewModelScope.launch {
            flush()
            // Copie refusée par la base : ses fichiers sont déjà retirés, on le dit.
            val copy = try {
                repository.duplicateNote(note, NoteAttachments.root(getApplication()))
            } catch (cancelled: kotlinx.coroutines.CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                showToast("Copie impossible : elle n'a pas pu être enregistrée.")
                return@launch
            }
            if (copy == null) {
                if (note.isVault) showToast("Ouvre le coffre pour dupliquer cette note.")
                return@launch
            }
            noteChanged()
            showToast("Note dupliquée")
        }
    }

    /** Titre seul : le texte affiché (déchiffré pour une note sécurisée) n'est pas écrit par un renommage. */
    fun rename(note: Note, title: String) {
        pendingRenames.track(viewModelScope.launch {
            val saved = repository.renameNote(note, title)
            // Une frappe en attente garde le nouveau titre : sa sauvegarde ne le défait pas.
            dirtyNote = dirtyNote?.let { if (it.id == note.id) it.copy(title = saved) else it }
            waitingVaultNotes[note.id]?.let { waitingVaultNotes[note.id] = it.copy(title = saved) }
            if (_currentNote.value?.id == note.id) _currentNote.value = _currentNote.value?.copy(title = saved)
            noteChanged()
        })
    }

    /** Renommages pas encore écrits : le nettoyage des notes vides les attend ([PendingRenames]). */
    private val pendingRenames = PendingRenames()

    fun delete(note: Note) {
        // Avant toute attente : un arrêt (sortie de l'écran) ne garderait pas l'enregistrement d'une note supprimée.
        abandonVoiceNoteOf(note)
        viewModelScope.launch {
            if (_currentNote.value?.id == note.id) { dirtyNote = null; pendingSave?.cancel(); _currentNote.value = null }
            waitingVaultNotes.remove(note.id)
            repository.deleteNote(note)
            voicePlayer.stop()
            // Les fichiers joints (images, enregistrements) partent avec la note.
            withContext(Dispatchers.IO) { NoteAttachments.removeAll(getApplication(), note.uuid) }
            ReminderScheduler.sync(getApplication(), note.uuid, "", "", TimerRegistry.shared.alarmSound)
            TimerRegistry.shared.discard(note.uuid)
            noteChanged()
        }
    }

    /**
     * Nettoyage des notes vides, si le réglage le permet. Le réglage est lu
     * tel qu'enregistré : au lancement, [settings] vaut encore sa valeur par
     * défaut (oui) tant qu'il n'est pas lu, et nettoyait malgré un « non ».
     */
    fun deleteEmptyNotes() {
        viewModelScope.launch {
            if (!appSettingsRepository.settings.first().autoCleanup) return@launch
            // Un titre tapé juste avant Retour : la note n'est plus vide (w5-a3).
            pendingRenames.awaitAll()
            flush()
            // Une note qui attend le coffre a encore une ligne vide : le nettoyage
            // l'effacerait avec son texte. Il attendra l'ouverture du coffre.
            // La note d'une note vocale en cours va recevoir l'enregistrement.
            if (waitingVaultNotes.isEmpty()) repository.deleteEmpty(keep = ::isRecording)
        }
    }

    // ---- Notes sécurisées ----

    private var purgeJournal = false

    /** Version écrivable sur disque et synchronisable : le corps d'une note
     *  sécurisée y est toujours chiffré. Null quand il faudrait chiffrer mais
     *  que le coffre est fermé. */
    private suspend fun storable(note: Note, unseal: Boolean = false): Note? {
        val previous = repository.getNoteById(note.id)
        // Une note déjà au coffre y reste pendant la frappe, même si son
        // en-tête « vault » est momentanément effacé.
        val wasVault = previous?.isVault == true
        val wantsVault = note.keyword == VaultEnvelope.KEYWORD || (wasVault && !unseal)
        if (!wantsVault || VaultEnvelope.isSealed(note.content)) return note
        val sealed = VaultKeyring.seal(note.content) ?: return null
        // Première version chiffrée sur disque : l'ancienne était en clair.
        if (previous != null && !VaultEnvelope.isSealed(previous.content)) purgeJournal = true
        return note.copy(content = sealed, keyword = note.copy(content = sealed).detectKeyword())
    }

    private suspend fun purgeJournalIfNeeded() {
        if (!purgeJournal) return
        purgeJournal = false
        repository.purgeJournal()
    }

    /** Note telle qu'on l'affiche : déchiffrée si le coffre est ouvert. La clé
     *  d'une note scellée ailleurs (autre sel) se calcule hors du fil d'interface. */
    private suspend fun displayable(note: Note): Note {
        if (!VaultEnvelope.isSealed(note.content)) return note
        val opened = withContext(Dispatchers.Default) { VaultKeyring.open(note.content) }
        // Coffre ouvert, et cette enveloppe ne s'ouvre pas (autre mot de passe maître) : essai fait, l'écran du coffre peut le dire.
        if (opened == null && VaultKeyring.isUnlocked.value) _unopenableEnvelope.value = note.content
        return opened?.let { note.copy(content = it) } ?: note
    }

    /** Contenus scellés connus (vérifier le mot de passe saisi sur un nouvel appareil). */
    fun sealedVaultContents(): List<String> =
        (_activeNotes.value + _archivedNotes.value).map { it.content }.filter(VaultEnvelope::isSealed)

    private suspend fun onVaultOpened() {
        _currentNote.value?.let { current ->
            val opened = displayable(current)
            // Une autre note ouverte pendant le déchiffrement (~1 s pour un autre sel) reste à l'écran.
            val still = _currentNote.value
            if (opened !== current && still != null && still.id == current.id && still.content == current.content) {
                _currentNote.value = still.copy(content = opened.content)
            }
        }
        // Hors de collectLatest : un verrouillage rapide n'interrompt pas l'écriture.
        viewModelScope.launch { sealPendingVaultNotes() }
    }

    /**
     * À l'ouverture du coffre : la frappe en attente, les notes retenues coffre
     * fermé, puis toute note « vault » restée en clair (texte partagé, import,
     * synchro) ou d'enveloppe ancienne sont chiffrées et écrites. Le journal
     * est vidé ensuite (l'ancienne version en clair n'y reste pas).
     */
    private suspend fun sealPendingVaultNotes() {
        flush()
        // Chaque note écrite ici (en attente du coffre ou restée en clair) part à
        // la synchro, même si le coffre se referme en chemin.
        var written = 0
        try {
            for (waiting in waitingVaultNotes.values.toList()) {
                val row = repository.getNoteById(waiting.id)
                if (row == null || row.isDeleted) { waitingVaultNotes.remove(waiting.id); continue }
                // Titre, épingle et archive s'écrivent tout de suite, à part : la ligne enregistrée a les leurs.
                val toStore = storable(waiting.copy(title = row.title, isPinned = row.isPinned, archived = row.archived)) ?: return
                waitingVaultNotes.remove(waiting.id)
                withContext(NonCancellable) { repository.updateNote(toStore) }
                written++
                scheduleReminders(toStore)
            }
            val clearOnes = withContext(Dispatchers.Default) { repository.getAllNotDeleted().filter(VaultNotes::needsSealing) }
            for (note in clearOnes) {
                if (note.id == dirtyNote?.id || waitingVaultNotes.containsKey(note.id)) continue
                val clear = if (VaultEnvelope.isSealed(note.content)) {
                    // Ancien format : rouvert puis rescellé ; s'il ne s'ouvre pas ici, il reste intact.
                    VaultKeyring.open(note.content)?.let { note.copy(content = it) } ?: continue
                } else note
                // Mot-clé relu dans le texte : une ligne d'une version d'avant peut l'avoir vide
                // (« vault » puis U+2028), et storable() la laisserait en clair.
                val toStore = storable(clear.copy(keyword = clear.detectKeyword())) ?: return
                purgeJournal = true
                withContext(NonCancellable) { repository.updateNote(toStore) }
                written++
                scheduleReminders(toStore)
            }
            purgeJournalIfNeeded()
        } finally {
            if (written > 0) noteChanged()
        }
    }

    /** Coffre refermé : le texte en clair quitte la mémoire de l'écran, même
     *  si l'en-tête « vault » a été effacé (la ligne enregistrée est scellée). */
    private suspend fun onVaultClosed() {
        // Chaque ouverture réessaie (un nouveau mot de passe maître peut ouvrir cette enveloppe).
        _unopenableEnvelope.value = null
        val id = _currentNote.value?.id ?: return
        val stored = repository.getNoteById(id)
        // Relue après la lecture : une autre note ouverte entre-temps n'est pas remplacée.
        val current = _currentNote.value?.takeIf { it.id == id } ?: return
        val waiting = dirtyNote?.id == current.id || waitingVaultNotes.containsKey(current.id)
        _currentNote.value = VaultNotes.afterLock(current, stored, waiting)
    }

    /**
     * Arrière-plan : on écrit ce qui attend, puis le coffre se referme.
     * [recreating] : l'activité est recréée (rotation, mode sombre, taille du
     * texte), l'app reste au premier plan : on écrit seulement, le coffre reste
     * ouvert (l'aide promet le verrouillage en arrière-plan, pas à la rotation).
     */
    fun onAppBackground(recreating: Boolean = false) {
        viewModelScope.launch {
            flush()
            if (recreating) return@launch
            resetShelfOrder()
            // Ce qui attendait la synchro Nextcloud (30 s) part maintenant :
            // rien ne garantit qu'Android laissera l'app tourner jusque-là.
            syncEngine.onBackground()
            VaultKeyring.lock()
        }
    }

    // ---- Modes ----

    /** Change le mode de la note courante en réécrivant sa première ligne (port de NoteStore.setMode). */
    fun setMode(mode: NoteMode) {
        val note = _currentNote.value ?: return
        if (VaultEnvelope.isSealed(note.content)) {
            showToast(if (VaultKeyring.isUnlocked.value) VaultNotes.UNOPENABLE_MESSAGE else "Ouvre le coffre pour changer le mode de cette note.")
            return
        }
        val content = contentInMode(note.content, mode, MathDocumentEvaluator(converter))
        val updated = note.copy(content = content, keyword = note.copy(content = content).detectKeyword())
        // La note quitte le mode minuteur : son minuteur s'arrête, et c'est dit s'il tournait.
        TimerRegistry.shared.stopForModeChange(note.uuid, mode)?.let { showToast(it) }
        _currentNote.value = updated
        persistNow(updated, unseal = mode != NoteMode.VAULT)
    }

    // ---- Demande en langage naturel (⌘K) ----

    /** Issue d'une demande : la barre se ferme seulement quand une note a changé. */
    /** ASKING : l'heure du rappel manque, la barre montre les choix ; rien n'est écrit, le brouillon reste. */
    /** PREVIEWING : rédaction demandée (décision 11), l'aperçu s'ouvre ; rien n'est écrit sans un choix. */
    enum class RouteResult { APPLIED, UNCHANGED, ASKING, PREVIEWING }

    /** Ce qu'une demande fait à la note. Jamais d'écrasement : un texte garde son texte. */
    sealed class NoteEdit {
        /** Nouveau texte de la note de la demande (liste complétée, note vide remplie). */
        data class Update(val content: String) : NoteEdit()
        /** La note n'est pas du bon type : le résultat va dans une nouvelle note. */
        data class NewNote(val content: String) : NoteEdit()
        /** La note entière passe en liste, chaque ligne gardée (comme « Mode › Liste »). */
        object Convert : NoteEdit()
        /** Rien à écrire, et pourquoi. */
        data class Unchanged(val reason: String) : NoteEdit()
    }


    /** Arrêt d'une demande : [detail] null = annulée, rien à dire. */
    private class RouteStop(val detail: String?) : Exception()

    private var routeJob: Job? = null
    /** Numéro de la dernière demande : une demande annulée ou remplacée n'écrit plus rien. */
    private var routeGeneration = 0

    /**
     * [onResult] : APPLIED (une note a changé) ou UNCHANGED (rien écrit, la
     * raison est dans le message) ; rien quand la demande est annulée.
     */
    fun routeQuestion(question: String, onResult: (RouteResult) -> Unit = {}) {
        val trimmed = question.trim()
        if (trimmed.isEmpty() || _isRouting.value) return
        val note = _currentNote.value
        // Une note sécurisée ne sort jamais de l'appareil, même la demande ; aussi
        // celle dont l'en-tête « vault » vient d'être effacé (ligne enregistrée scellée).
        if (note?.isVault == true || currentIsVault.value) { showToast("Note sécurisée : la barre de commande et l'IA n'y ont pas accès."); return }
        val request = ++routeGeneration
        // Une nouvelle demande remplace la question d'heure laissée sans réponse.
        reminderChoices.dismiss()
        // Le résultat va à la note de la demande, relue par son id au moment d'écrire.
        val noteId = note?.id
        // Journal ⌘K (décision 13) : une entrée par demande, jamais pour une note du coffre.
        val fromVault = note?.isVault == true || currentIsVault.value
        var logged = false
        var plannedRule: String? = null
        fun log(outcome: String, wrote: Boolean, suggestion: be.cobaltfilms.alphanote.ai.Suggestion? = null,
                actionId: Long? = null, previewId: Long? = null, choiceId: Long? = null) {
            logged = true
            val rule = plannedRule
            val suggested = suggestion?.let { be.cobaltfilms.alphanote.ai.CommandJournal.Suggested(it.mode.keyword, be.cobaltfilms.alphanote.ai.CommandJournal.sourceName(it.source)) }
            journal { record(trimmed, outcome, rule, wrote, suggested, fromVault, actionId, previewId, choiceId) }
        }
        // Levé tout de suite (pas dans la coroutine) : l'écran garde la barre
        // de demande ouverte, avec son indicateur, jusqu'à la réponse.
        _isRouting.value = true
        routeJob = viewModelScope.launch {
            try {
                flush()
                // Réglages (et secret du Keystore) lus une fois pour toute la
                // demande ; un refus n'est pas gardé.
                val ai = aiForRequest()
                // 1. Les règles du code décident : aucun modèle n'est appelé quand l'une
                // d'elles reconnaît la demande (un lien seul compris, décision 15).
                // 2. Sinon un modèle peut suggérer un mode — JEV seulement si le réglage
                // « Envoyer à JEV les demandes non reconnues » est activé (décision 5).
                val plan = CommandBarPlanner.plan(trimmed, LocalDateTime.now(),
                    server = if (ai.sendUnrecognisedToJev) ai.config else null,
                    local = { text -> localClassifier.classify(text) })
                if (request != routeGeneration) return@launch
                if (plan is BarPlan.Rule) plannedRule = plan.rule.raw
                // Rédaction (décision 11) : la note de la demande, relue, part au
                // serveur ; l'aperçu montre le résultat, rien n'est écrit ici.
                if (plan is BarPlan.Rule && plan.rule == be.cobaltfilms.alphanote.ai.CommandRule.WRITING) {
                    _lastRoute.value = plan.decision
                    val source = noteId?.let { repository.getNoteById(it) }?.takeIf { !it.isDeleted }
                    when (val start = writingBar.start(trimmed, source, ai.writingEnabled, ai.config)) {
                        is be.cobaltfilms.alphanote.ai.WritingBarFlow.Start.Refused -> {
                            log(be.cobaltfilms.alphanote.ai.CommandJournal.RULE, wrote = false)
                            showToast(start.message)
                            onResult(RouteResult.UNCHANGED)
                        }
                        // Rédaction désactivée : la phrase va dans la Boîte de réception, sans modèle.
                        be.cobaltfilms.alphanote.ai.WritingBarFlow.Start.ToInbox -> {
                            val outcome = perform(noteId, trimmed, inbox = true) { appendToInbox(trimmed, request) } ?: return@launch
                            if (request != routeGeneration) return@launch
                            log(be.cobaltfilms.alphanote.ai.CommandJournal.INBOX, outcome.wrote, actionId = barSession.lastAction?.id.takeIf { outcome.wrote })
                            announce(if (outcome.wrote) be.cobaltfilms.alphanote.ai.WritingFeature.DISABLED_INBOX_MESSAGE else outcome.detail, outcome.wrote)
                            onResult(if (outcome.wrote) RouteResult.APPLIED else RouteResult.UNCHANGED)
                        }
                        is be.cobaltfilms.alphanote.ai.WritingBarFlow.Start.Opened -> {
                            writingJob?.cancel()
                            writingJob = viewModelScope.launch { writingBar.generate(start) }
                            log(be.cobaltfilms.alphanote.ai.CommandJournal.WRITING, wrote = false, previewId = start.preview.id)
                            onResult(RouteResult.PREVIEWING)
                        }
                    }
                    return@launch
                }
                val outcome: RouteOutcome
                val message: String
                when (plan) {
                    is BarPlan.Rule -> {
                        _lastRoute.value = plan.decision
                        outcome = perform(noteId, trimmed, inbox = false) { apply(plan.decision, trimmed, noteId, request, ai) } ?: return@launch
                        // L'heure du rappel manque : la barre demande, sans message.
                        if (outcome.asks) {
                            if (request == routeGeneration) {
                                log(be.cobaltfilms.alphanote.ai.CommandJournal.ASKS, wrote = false, choiceId = reminderChoices.choice.value?.id)
                                onResult(RouteResult.ASKING)
                            }
                            return@launch
                        }
                        message = routeMessage(plan.decision, outcome.detail)
                    }
                    is BarPlan.Inbox -> {
                        // La demande est notée telle quelle dans la Boîte de réception, jamais dans la note ouverte.
                        _lastRoute.value = plan.decision
                        outcome = perform(noteId, trimmed, inbox = true) { appendToInbox(trimmed, request) } ?: return@launch
                        if (outcome.wrote) barSession.suggest(plan.suggestion)
                        message = CommandBarPlanner.inboxMessage(outcome.detail, plan.suggestion.takeIf { outcome.wrote }, plan.decision.echec)
                    }
                }
                if (request != routeGeneration) return@launch
                val inboxPlan = plan as? BarPlan.Inbox
                log(if (inboxPlan != null) be.cobaltfilms.alphanote.ai.CommandJournal.INBOX else be.cobaltfilms.alphanote.ai.CommandJournal.RULE, outcome.wrote,
                    suggestion = inboxPlan?.suggestion.takeIf { outcome.wrote },
                    actionId = barSession.lastAction?.id.takeIf { outcome.wrote })
                announce(message, outcome.wrote)
                onResult(if (outcome.wrote) RouteResult.APPLIED else RouteResult.UNCHANGED)
            } finally {
                // Annulée ou remplacée avant d'avoir abouti : notée comme telle.
                if (!logged) log(be.cobaltfilms.alphanote.ai.CommandJournal.CANCELLED, wrote = false)
                if (request == routeGeneration) {
                    _isRouting.value = false
                    routeJob = null
                }
            }
        }
    }

    // ---- Boîte de réception, « Annuler » ----

    /** Écrit par [write] en relevant ce qu'il écrit, pour « Annuler ». null : demande annulée. */
    private suspend fun perform(originNoteId: Long?, question: String, inbox: Boolean, write: suspend () -> RouteOutcome): RouteOutcome? =
        barSession.perform(originNoteId, question, inbox) {
            try { write() } catch (stop: RouteStop) { stop.detail?.let { RouteOutcome(it, wrote = false) } }
        }

    /** Le message de la demande ; avec « Annuler » (et « Appliquer : … ») quand une note a été écrite. */
    private fun announce(message: String, wrote: Boolean) {
        val actions = if (wrote) BarToastAction.forAction(barSession.lastAction) else emptyList()
        if (actions.isEmpty()) showToast(message) else emitBarToast(BarToast(message, actions))
    }

    /** La demande, en nouveau paragraphe de la note « Boîte de réception » (créée au besoin, sans quitter la note ouverte). */
    private suspend fun appendToInbox(text: String, request: Int): RouteOutcome {
        if (request != routeGeneration) throw RouteStop(null)
        flush()
        if (request != routeGeneration) throw RouteStop(null)
        return barSession.appendToInbox(text)
    }

    /** Un bouton du message d'une action de la barre : sans effet si l'action n'est plus la dernière. */
    fun performBarToastAction(action: BarToastAction) {
        if (action is BarToastAction.UndoImageText) { undoImageText(action.actionId); return }
        if (action is BarToastAction.UndoFiling) { undoFiling(action.actionId); return }
        if (!barSession.isLast(action.actionId)) { showToast(BarAction.STALE); return }
        when (action) {
            is BarToastAction.UndoImageText, is BarToastAction.UndoFiling -> Unit
            is BarToastAction.Undo -> undoBarAction(action.actionId)
            is BarToastAction.ApplySuggestion -> applySuggestion(action.actionId)
        }
    }

    /** Défait la dernière action de la barre, si les notes qu'elle a écrites n'ont pas changé depuis. */
    fun undoBarAction(actionId: Long? = null) {
        if (_isRouting.value) return
        viewModelScope.launch {
            flush()
            val target = actionId ?: barSession.lastAction?.id
            val (done, message) = barSession.undo(actionId)
            if (done && target != null) journal { follow(be.cobaltfilms.alphanote.ai.CommandJournal.UNDO, actionId = target) }
            showToast(message)
        }
    }

    /**
     * « Appliquer : … » : le mode suggéré s'applique d'abord à la note d'où
     * venait la demande ; s'il écrit, la demande quitte la Boîte de réception.
     * Ignoré pendant une autre demande.
     */
    fun applySuggestion(actionId: Long) {
        if (_isRouting.value) return
        val request = ++routeGeneration
        _isRouting.value = true
        routeJob = viewModelScope.launch {
            try {
                flush()
                var decision: ModeDecision? = null
                var asked = false
                val outcome = barSession.applySuggestion(actionId,
                    originAvailable = { id -> id == null || repository.getNoteById(id)?.let { !it.isDeleted && !it.isVault } == true },
                    applyMode = { action, suggestion ->
                        val chosen = ModeDecision(suggestion.mode, suggestion.source)
                        decision = chosen
                        _lastRoute.value = chosen
                        val ai = aiForRequest()
                        try { apply(chosen, action.question, action.originNoteId, request, ai) }
                        catch (stop: RouteStop) { stop.detail?.let { RouteOutcome(it, wrote = false) } }
                            ?.also { asked = it.asks }
                    }) ?: return@launch
                if (request != routeGeneration) return@launch
                // L'heure du rappel manque : la question s'affiche, la demande reste dans la Boîte de réception.
                if (asked) return@launch
                if (outcome.wrote) {
                    val written = barSession.lastAction?.id
                    journal { follow(be.cobaltfilms.alphanote.ai.CommandJournal.APPLY, actionId = actionId, newActionId = written) }
                }
                val applied = decision
                if (applied != null && outcome.wrote) announce(routeMessage(applied, outcome.detail), wrote = true)
                else if (applied != null) showToast(routeMessage(applied, outcome.detail))
                else showToast(outcome.detail)
            } finally {
                if (request == routeGeneration) {
                    _isRouting.value = false
                    routeJob = null
                }
            }
        }
    }

    // ---- Rédaction (décision 11) ----

    /**
     * Annuler ou retour dans l'aperçu : la rédaction s'arrête, sa réponse
     * tardive n'est ni montrée ni écrite. [noteId] : seulement si l'aperçu
     * ouvert est celui de cette note (l'écran de la note se ferme).
     */
    fun cancelWriting(noteId: Long? = null) {
        val open = writingBar.preview.value ?: return
        if (noteId != null && open.noteId != noteId) return
        writingJob?.cancel()
        writingJob = null
        writingBar.cancel(open.id)
        // « Annuler » de l'aperçu (pas la fermeture de l'écran) : noté au journal.
        if (noteId == null) journal { follow(be.cobaltfilms.alphanote.ai.CommandJournal.UNDO, previewId = open.id) }
    }

    /** « Remplacer la note » / « Insérer en dessous » : écrit, puis « Annuler » pendant 10 s. */
    fun applyWriting(choice: be.cobaltfilms.alphanote.ai.WritingChoice, previewId: Long) {
        if (_isRouting.value) return
        // Réservé tout de suite, avant toute attente : un double appui n'écrit qu'une fois.
        if (!writingBar.claim(previewId)) return
        viewModelScope.launch {
            flush()
            val outcome = writingBar.apply(choice, previewId) ?: return@launch
            writingJob = null
            if (outcome.wrote) {
                val written = barSession.lastAction?.id
                journal { follow(be.cobaltfilms.alphanote.ai.CommandJournal.APPLY, previewId = previewId, newActionId = written) }
            }
            announce(outcome.detail, outcome.wrote)
        }
    }

    /** ✕ ou retour pendant l'attente : la demande en cours n'écrira rien, même si sa réponse arrive plus tard. */
    fun cancelRouting() {
        reminderChoices.dismiss()
        if (!_isRouting.value) return
        routeGeneration++
        routeJob?.cancel()
        routeJob = null
        _isRouting.value = false
        showToast("Demande annulée : rien n'est écrit.")
    }

    // ---- Heure du rappel choisie (décision 8) ----

    /**
     * Un choix de la question « à quelle heure ? » : le rappel est écrit et
     * programmé comme un rappel tapé avec son heure, annulable comme toute
     * action de la barre. [choiceId] : la question pour laquelle le bouton
     * s'est affiché ; une question remplacée depuis ne crée rien.
     */
    fun chooseReminderTime(at: LocalDateTime, choiceId: Long, onResult: (RouteResult) -> Unit = {}) {
        if (_isRouting.value) return
        // Heure passée : refusée, la question reste pour en choisir une autre.
        val current = reminderChoices.choice.value?.takeIf { it.id == choiceId } ?: return
        ReminderChoiceState.refusal(at, LocalDateTime.now())?.let { showToast(it); onResult(RouteResult.UNCHANGED); return }
        val request = ++routeGeneration
        _isRouting.value = true
        routeJob = viewModelScope.launch {
            try {
                val decision = ModeDecision(NoteMode.TIMER, RouteSource.MOTS_CLES)
                _lastRoute.value = decision
                val result = reminderBar.choose(current.id, at, LocalDateTime.now()) { choice, reminder ->
                    try { applyReminder(reminder, choice.originNoteId, request, choice.question) }
                    catch (stop: RouteStop) { stop.detail?.let { RouteOutcome(it, wrote = false) } }
                }
                val outcome = when (result) {
                    is be.cobaltfilms.alphanote.ai.ReminderBarFlow.Result.Done -> result.outcome
                    is be.cobaltfilms.alphanote.ai.ReminderBarFlow.Result.Refused -> { showToast(result.reason); onResult(RouteResult.UNCHANGED); return@launch }
                    be.cobaltfilms.alphanote.ai.ReminderBarFlow.Result.Gone -> return@launch
                }
                if (request != routeGeneration) return@launch
                if (outcome.wrote) {
                    val written = barSession.lastAction?.id
                    journal { follow(be.cobaltfilms.alphanote.ai.CommandJournal.APPLY, choiceId = choiceId, newActionId = written) }
                }
                announce(routeMessage(decision, outcome.detail), outcome.wrote)
                onResult(if (outcome.wrote) RouteResult.APPLIED else RouteResult.UNCHANGED)
            } finally {
                if (request == routeGeneration) {
                    _isRouting.value = false
                    routeJob = null
                }
            }
        }
    }

    /** Échap, ✕ ou un brouillon modifié devant la question : rien n'est créé, le brouillon reste. */
    fun dismissReminderChoice() = reminderChoices.dismiss()

    /**
     * La note telle qu'elle est au moment d'écrire, relue par son id : le texte
     * tapé pendant l'attente est gardé, et une demande faite depuis une note
     * n'écrit jamais dans celle qu'on a ouverte depuis. null : pas de note, la
     * demande en crée une.
     */
    private suspend fun liveNote(noteId: Long?, request: Int): Note? {
        if (request != routeGeneration) throw RouteStop(null)
        flush()
        val note = noteId?.let { repository.getNoteById(it) }
        // Annulée pendant la lecture : rien n'est écrit.
        if (request != routeGeneration) throw RouteStop(null)
        if (noteId == null) return null
        if (note == null || note.isDeleted) throw RouteStop("La note a été supprimée pendant la demande : rien n'est écrit.")
        if (note.isVault) throw RouteStop("La note est passée au coffre pendant la demande : rien n'est écrit.")
        return note
    }

    private suspend fun apply(decision: ModeDecision, question: String, noteId: Long?, request: Int, ai: AISettings): RouteOutcome = when (decision.mode) {
        NoteMode.MATH -> applyMath(question, noteId, request, ai)
        NoteMode.LIST -> applyList(question, noteId, request)
        NoteMode.TIMER -> ReminderRequest.parse(question, LocalDateTime.now())?.let { applyReminder(it, noteId, request, question) }
            ?: applyTimer(question, noteId, request)
        NoteMode.CODE -> applyCode(question, noteId, request)
        // Jamais appelé par la barre (une demande non reconnue va dans la Boîte
        // de réception) ; un rappel daté explicite reste un rappel.
        NoteMode.PLAIN, NoteMode.VAULT -> ReminderRequest.parse(question, LocalDateTime.now(), requireMarker = true)
            ?.let { applyReminder(it, noteId, request, question) }
            ?: RouteOutcome(NOTHING_APPLIED, wrote = false)
    }

    /**
     * Ordre : expression déjà écrite → conversion → formule rédigée par l'IA
     * (seule exception au contrat JEV) → dernier recours déterministe.
     */
    private suspend fun applyMath(question: String, noteId: Long?, request: Int, ai: AISettings): RouteOutcome {
        // TVA, dates, tailles, débits, images, timecode : la phrase est notée
        // telle quelle et la note la calcule (QuantityCalculator), sans IA.
        // Le taux du réglage est lu ici, dans DataStore (jamais une valeur par défaut
        // en attendant le chargement) : une TVA sans taux le reçoit s'il n'est pas 21 %.
        val vatRate = appSettingsRepository.settings.first().vatRate
        workCalculationLine(question, vatRate = vatRate)?.let {
            return writeMathBlock(it, noteId, request, "Calcul noté, résultat calculé par la note.")
        }
        strictExpression(question, mathEvaluator)?.let {
            return writeMathBlock("$it =", noteId, request, "Expression notée, résultat calculé par la note.")
        }
        if (converter.convert(question) != null) {
            return writeMathBlock(question.trim().trimEnd('=').trim() + " =", noteId, request, "Conversion notée.")
        }
        // Devise sans taux en cache : la note affiche le résultat dès que les
        // taux arrivent. Aucune IA ne connaît un taux du jour.
        if (Converter.looksLikeCurrencyConversion(question)) {
            return writeMathBlock(question.trim().trimEnd('=').trim() + " =", noteId, request,
                "Conversion notée — le résultat s'affiche dès que les taux sont chargés.")
        }

        var draftFailure: String? = null
        val config = ai.config
        if (config != null && ai.formulaDraftEnabled) {
            when (val outcome = FormulaDraftFeature.draft(question, config)) {
                is JEVOutcome.Ok -> {
                    val origin = outcome.value.model?.let { "IA ($it)" } ?: "IA"
                    val header = "// ${question.take(80)} — formule proposée par l'$origin, à vérifier"
                    return writeMathBlock((listOf(header) + outcome.value.lines).joinToString("\n"), noteId, request,
                        "Formule rédigée par l'$origin et calculée par la note — vérifie-la.")
                }
                is JEVOutcome.Erreur -> draftFailure = outcome.message
            }
        }

        val suffix = draftFailure?.let { " ($it)" }.orEmpty()
        numericFragment(question, mathEvaluator)?.let {
            return writeMathBlock("$it =", noteId, request, "Expression notée, résultat calculé par la note.$suffix")
        }
        // L'échec de la rédaction (donnée manquante, formule rejetée…) est la raison utile.
        return RouteOutcome(draftFailure?.let { "$it Note inchangée." } ?: "Aucune expression évaluable trouvée — note inchangée.", wrote = false)
    }

    private suspend fun writeMathBlock(block: String, noteId: Long?, request: Int, done: String): RouteOutcome {
        val trimmed = block.trim()
        if (trimmed.isEmpty()) return RouteOutcome("Rien à calculer — note inchangée.", wrote = false)
        val note = liveNote(noteId, request)
        val evaluator = MathDocumentEvaluator(converter)
        if (note == null) createAndOpen(mathContent(trimmed, "", "", evaluator), "math")
        else replaceCurrent(note, mathContent(trimmed, note.content, note.keyword, evaluator))
        return RouteOutcome(done, wrote = true)
    }

    private suspend fun applyList(question: String, noteId: Long?, request: Int): RouteOutcome {
        RecipeIngredientExtractor.firstUrl(question)?.let { return applyRecipe(it, noteId, request) }
        val note = liveNote(noteId, request)
        val content = note?.content.orEmpty()
        return write(listEdit(question, content, note?.keyword.orEmpty()), note, "list",
            updated = if (content.isBlank()) "Liste écrite dans la note." else "Éléments ajoutés à la liste.",
            created = if (note == null) "Liste écrite dans une nouvelle note."
            else "Liste écrite dans une nouvelle note — la note ouverte reste intacte.")
    }

    /** Ingrédients lus dans les données structurées de la page (schema.org), sans IA. */
    private suspend fun applyRecipe(url: String, noteId: Long?, request: Int): RouteOutcome {
        val host = url.substringAfter("://").substringBefore('/').removePrefix("www.")
        val fetched = RecipeIngredientExtractor.fetch(url)
        val note = liveNote(noteId, request)
        return when (fetched) {
            is RecipeIngredientExtractor.Outcome.Ok -> {
                val recipe = fetched.recipe
                val read = "${recipe.ingredients.size} ingrédient(s) lus sur $host"
                val edit = recipeEdit(recipe.title ?: "Recette", recipe.ingredients, url, note?.content.orEmpty(), note?.keyword.orEmpty())
                write(edit, note, "list", updated = "$read.", created = "$read, dans une nouvelle note.")
            }
            is RecipeIngredientExtractor.Outcome.Ko ->
                RouteOutcome("Recette illisible sur $host : ${fetched.failure.message} — note inchangée.", wrote = false)
        }
    }

    private suspend fun write(edit: NoteEdit, note: Note?, keyword: String, updated: String, created: String): RouteOutcome = when (edit) {
        is NoteEdit.Update ->
            if (note == null) { createAndOpen(edit.content, keyword); RouteOutcome(created, wrote = true) }
            else { replaceCurrent(note, edit.content); RouteOutcome(updated, wrote = true) }
        is NoteEdit.NewNote -> { createAndOpen(edit.content, keyword); RouteOutcome(created, wrote = true) }
        NoteEdit.Convert ->
            if (note == null) RouteOutcome("Aucune note à convertir.", wrote = false)
            else { replaceCurrent(note, contentInMode(note.content, NoteMode.LIST)); RouteOutcome("Note convertie en liste, chaque ligne gardée.", wrote = true) }
        is NoteEdit.Unchanged -> RouteOutcome(edit.reason, wrote = false)
    }

    /** La demande crée une autre note : elle s'ouvre, la note de la demande reste intacte. */
    private suspend fun createAndOpen(content: String, keyword: String): Note {
        flush()
        val created = if (Note(content = content).detectKeyword() == VaultEnvelope.KEYWORD) {
            // Rappel dont la tâche commence par « vault » : jamais écrite en clair
            // (chiffrée, ou en attente du coffre), comme un texte partagé.
            val id = createNoteAndGetId(content, keyword)
            waitingVaultNotes[id] ?: (repository.getNoteById(id) ?: Note(id = id)).copy(content = content, keyword = VaultEnvelope.KEYWORD)
        } else repository.createNote(content, keyword).also { barSession.recorder?.created(it) }
        _currentNote.value = created
        _openNote.tryEmit(created.id)
        noteChanged()
        return created
    }

    private suspend fun applyTimer(question: String, noteId: Long?, request: Int): RouteOutcome {
        val (type, totalSeconds) = KeywordIntentRouter.parseTimerRequest(question)
            ?: return RouteOutcome(KeywordIntentRouter.unreadableTimerMessage(question), wrote = false)
        val content: String
        val label: String
        when (type) {
            KeywordIntentRouter.TimerType.COUNTDOWN -> {
                val min = totalSeconds / 60; val sec = totalSeconds % 60
                content = "timer\ncountdown $min:${"%02d".format(sec)}"
                label = if (sec == 0) "Minuteur $min min" else if (min == 0) "Minuteur $sec sec" else "Minuteur $min min $sec sec"
            }
            KeywordIntentRouter.TimerType.STOPWATCH -> { content = "timer\nstopwatch"; label = "Chronomètre" }
            KeywordIntentRouter.TimerType.ALARM -> {
                val clock = TimerSession.clock(totalSeconds)
                content = "timer\nalarm $clock"; label = "Alarme $clock"
            }
        }
        // Une alarme sans heure dans la demande est créée à 7h sans être armée.
        val arms = type == KeywordIntentRouter.TimerType.ALARM && KeywordIntentRouter.armsAlarm(question)
        val done = when {
            type != KeywordIntentRouter.TimerType.ALARM -> "$label créé."
            arms -> "$label armée."
            else -> "$label créée, pas armée : la demande ne donne pas d'heure. Règle-la, puis Armer."
        }
        // Note vide (on vient de l'ouvrir pour la demande) : elle devient le minuteur.
        val note = liveNote(noteId, request)
        if (note != null && note.content.isBlank()) {
            replaceCurrent(note, content)
            if (arms) armAlarm(note.uuid, totalSeconds)
            return RouteOutcome(done, wrote = true)
        }
        val created = createAndOpen(content, "timer")
        if (arms) armAlarm(created.uuid, totalSeconds)
        return RouteOutcome(done, wrote = true)
    }

    /**
     * Rappel daté : une ligne de rappel ordinaire ([Reminders]), sous le texte
     * de la tâche, programmée comme celles de « Rappel… ». Une note vide le
     * reçoit ; sinon il va dans une nouvelle note.
     */
    private suspend fun applyReminder(reminder: ReminderRequest, noteId: Long?, request: Int, question: String): RouteOutcome = when (reminder) {
        is ReminderRequest.Unreadable -> RouteOutcome("${reminder.reason} Rien n'est programmé.", wrote = false)
        is ReminderRequest.Ask -> {
            // Rien n'est écrit : la barre demande l'heure (décision 8). La note est
            // relue pour que la question ne survive pas à sa suppression ou au coffre.
            liveNote(noteId, request)
            reminderChoices.ask(question, noteId, reminder.question)
            RouteOutcome.ASKING
        }
        is ReminderRequest.Reminder -> {
            val content = reminderContent(reminder)
            val note = liveNote(noteId, request)
            scheduleReminders(if (note != null && note.content.isBlank()) replaceCurrent(note, content) else createAndOpen(content, ""))
            val what = if (reminder.text.isEmpty()) "" else " : ${reminder.text}"
            val again = reminder.repeating?.let { ", puis ${it.pieces.joinToString(", ")}" }.orEmpty()
            RouteOutcome("Rappel programmé ${ReminderRequest.describe(reminder.at)}$again$what.", wrote = true)
        }
        is ReminderRequest.Alarm -> {
            // « réveille-moi tous les jours à 7h » : une vraie alarme répétée, dans
            // une note minuteur, armée tout de suite (et sur chaque appareil d'après le texte).
            val content = alarmContent(reminder)
            val note = liveNote(noteId, request)
            val target = if (note != null && note.content.isBlank()) replaceCurrent(note, content) else createAndOpen(content, "timer")
            barSession.recorder?.armed(target.uuid)
            TimerRegistry.shared.session(target.uuid, TimerSession.Mode.ALARM, reminder.clock).armRepeating(reminder.clock, reminder.days)
            RouteOutcome("Alarme ${TimerSession.clock(reminder.clock)} armée, ${repeatText(reminder.days)}.", wrote = true)
        }
    }

    /** Une alarme demandée est armée tout de suite, sans attendre « Armer ». */
    private fun armAlarm(noteUUID: String, alarmTime: Int) {
        barSession.recorder?.armed(noteUUID)
        TimerRegistry.shared.session(noteUUID, TimerSession.Mode.ALARM, alarmTime).arm(alarmTime)
    }

    /** AlphaNote n'écrit pas de code : le mode code n'affiche que la note elle-même comme du code. */
    private suspend fun applyCode(question: String, noteId: Long?, request: Int): RouteOutcome {
        val note = liveNote(noteId, request)
        val done = "Note passée en code — AlphaNote n'écrit pas le code lui-même."
        if (note == null) { createAndOpen("code", "code"); return RouteOutcome(done, wrote = true) }
        return when (val edit = codeEdit(question, note.content, note.keyword)) {
            is NoteEdit.Update -> {
                replaceCurrent(note, edit.content)
                RouteOutcome(if (note.content.isBlank()) done else "Note convertie en code.", wrote = true)
            }
            is NoteEdit.Unchanged -> RouteOutcome(edit.reason, wrote = false)
            else -> RouteOutcome(NOTHING_APPLIED, wrote = false)
        }
    }

    private suspend fun replaceCurrent(note: Note, content: String): Note {
        val updated = note.copy(content = content, keyword = note.copy(content = content).detectKeyword())
        // Jamais une note sécurisée en clair (résultat dont la première ligne est
        // « vault », transcription…) : chiffrée, ou, coffre fermé, en attente en mémoire.
        val toStore = storable(updated) ?: run {
            waitingVaultNotes[note.id] = updated
            barSession.forgetNote(note.id)
            if (_currentNote.value?.id == note.id) _currentNote.value = updated
            return updated
        }
        savesInFlight++
        val saved = try { repository.updateNote(toStore) } finally { savesInFlight-- }
        purgeJournalIfNeeded()
        // Relevé pour « Annuler » (barre) : le texte lu avant, celui écrit. Jamais une note du coffre.
        if (saved.isVault) barSession.forgetNote(note.id) else barSession.recorder?.updated(note.id, note.content, saved.content)
        // À l'écran, le texte en clair (pas l'enveloppe stockée).
        if (_currentNote.value?.id == note.id) _currentNote.value = saved.copy(content = updated.content)
        noteChanged()
        return saved
    }

    // ---- Recherche ----

    fun semanticSearch(query: String) {
        val trimmed = query.trim()
        if (trimmed.isEmpty()) { _semanticResults.value = emptyList(); return }
        viewModelScope.launch {
            // Seules les notes affichées avec les résultats (actives) : une note
            // archivée prendrait une place sans jamais être montrée.
            val hits = semanticSearchEngine.search(trimmed, _activeNotes.value.filter { !it.isVault })
            _semanticResults.value = hits.map { it.note }
        }
    }

    // ---- Réglages ----

    fun setTheme(mode: ThemeMode) = viewModelScope.launch { appSettingsRepository.setTheme(mode) }
    private val alarmPreview = AlarmPlayer()

    /** Choix de la sonnerie, joué une fois pour l'entendre. */
    fun setAlarmSound(sound: AlarmSound) {
        viewModelScope.launch { appSettingsRepository.setAlarmSound(sound) }
        previewAlarm(sound)
    }

    fun previewAlarm(sound: AlarmSound) = alarmPreview.play(getApplication(), sound, loop = false)

    override fun onCleared() {
        alarmPreview.stop()
        voiceRecorder.cancel()
        voicePlayer.stop()
        // Une réunion en cours continue ([MeetingRecorder]) : elle écrira par la base.
        if (MeetingRecorder.screen === meetingNotes) MeetingRecorder.screen = null
        super.onCleared()
    }

    fun setColorTheme(theme: ColorTheme) = viewModelScope.launch {
        appSettingsRepository.setColorTheme(theme)
        LauncherIcons.apply(getApplication(), theme)
    }
    fun setFontSize(size: Float) = viewModelScope.launch { appSettingsRepository.setFontSize(size) }
    fun setListCheckTrigger(trigger: String) = viewModelScope.launch { appSettingsRepository.setListCheckTrigger(trigger) }
    fun setAutoCleanup(enabled: Boolean) = viewModelScope.launch { appSettingsRepository.setAutoCleanup(enabled) }
    fun setConfirmDelete(enabled: Boolean) = viewModelScope.launch { appSettingsRepository.setConfirmDelete(enabled) }
    fun setRecognizeImageText(enabled: Boolean) = viewModelScope.launch { appSettingsRepository.setRecognizeImageText(enabled) }
    fun setGrouping(grouping: NoteGrouping) = viewModelScope.launch { appSettingsRepository.setGrouping(grouping) }
    fun setAppcastUrl(url: String) = viewModelScope.launch { appSettingsRepository.setAppcastUrl(url) }

    /**
     * Taux de TVA que la barre écrit dans une nouvelle ligne (« 21 », « 5,5 », « 6 % ») :
     * un texte vide, illisible ou hors de 0–100 % est refusé avec un message, et le
     * taux enregistré ne change pas (MathSettings.parse, testé dans MathUnitVectorTest).
     */
    fun setVatRate(text: String) = viewModelScope.launch {
        val rate = MathSettings.parse(text)
        if (rate == null || !appSettingsRepository.setVatRate(rate)) showToast("Taux de TVA entre 0 et 100 %.")
    }

    /** Ajoute une ligne de rappel à la note courante ; la planification suit la sauvegarde. */
    fun addReminder(at: java.time.LocalDateTime, kinds: Set<ReminderKind>) {
        val current = _currentNote.value ?: return
        edit(Reminders.withReminder(current.content, at, kinds))
    }

    /** Une note sécurisée n'a jamais de rappel : ceux posés avant son entrée au
     *  coffre sont annulés, comme sur macOS/iOS. Reçoit la version écrite (scellée). */
    private fun scheduleReminders(note: Note) {
        val (title, content) = VaultNotes.reminderSource(note)
        ReminderScheduler.sync(getApplication(), note.uuid, title, content, TimerRegistry.shared.alarmSound, archived = note.archived)
    }

    /**
     * Archivée ou désarchivée (Paul, 21 décembre 2026) : une note archivée ne
     * répète plus ses rappels ni son alarme ; désarchivée, ils reprennent
     * d'après son texte. Les rappels simples ne changent pas.
     */
    private suspend fun followArchiving(noteId: Long) {
        val stored = repository.getNoteById(noteId) ?: return
        scheduleReminders(stored)
        if (!stored.archived && !stored.isVault && !stored.isDeleted && stored.keyword == "timer") {
            TimerRegistry.shared.applyRepeats(mapOf(stored.uuid to stored.content), complete = false)
        }
    }

    fun setAiEnabled(enabled: Boolean) = viewModelScope.launch { aiSettingsRepository.setEnabled(enabled) }
    fun setFormulaDraftEnabled(enabled: Boolean) = viewModelScope.launch { aiSettingsRepository.setFormulaDraftEnabled(enabled) }
    fun setWritingEnabled(enabled: Boolean) = viewModelScope.launch { aiSettingsRepository.setWritingEnabled(enabled) }
    fun setSendUnrecognisedToJev(enabled: Boolean) = viewModelScope.launch { aiSettingsRepository.setSendUnrecognisedToJev(enabled) }
    fun setJevUrl(url: String) = viewModelScope.launch { aiSettingsRepository.setJevUrl(url) }
    fun setJevAccessToken(clientId: String, secret: String) = viewModelScope.launch {
        val refused = AISettingsRepository.ACCESS_SECRET_REFUSED
        if (!aiSettingsRepository.setAccessToken(clientId, secret)) _aiTestResult.value = refused
        else if (_aiTestResult.value == refused) _aiTestResult.value = ""
    }
    fun setJevDelaiMs(ms: Int) = viewModelScope.launch { aiSettingsRepository.setJevDelaiMs(ms) }

    /** « Tester » : la configuration saisie dans les champs, même pas encore enregistrée. */
    fun testJev(url: String, clientId: String, secret: String, delaiSeconds: String) {
        val config = _aiSettings.value.typed(url, clientId, secret, delaiSeconds).config
        if (config == null) { _aiTestResult.value = "Aucune URL de serveur."; return }
        _aiTestResult.value = "Test en cours…"
        viewModelScope.launch { _aiTestResult.value = JevServerProbe.decision(config).message }
    }

    /** « Tester une formule » : un vrai appel au modèle (7 à 20 s), par la même route que les demandes. */
    fun testJevFormula(url: String, clientId: String, secret: String, delaiSeconds: String) {
        val config = _aiSettings.value.typed(url, clientId, secret, delaiSeconds).config
        if (config == null) { _aiTestResult.value = "Aucune URL de serveur."; return }
        _aiTestResult.value = "Rédaction en cours…"
        viewModelScope.launch { _aiTestResult.value = JevServerProbe.formula(config).message }
    }

    // ---- Synchro Nextcloud ----

    fun setNextcloudServerUrl(url: String) = viewModelScope.launch { syncSettingsRepository.setServerUrl(url) }
    fun setNextcloudUsername(username: String) = viewModelScope.launch { syncSettingsRepository.setUsername(username) }
    fun setNextcloudPassword(password: String) {
        viewModelScope.launch {
            runCatching { syncSettingsRepository.savePassword(password) }
                .onSuccess { _syncMessage.value = if (password.isBlank()) "Mot de passe supprimé." else "Mot de passe enregistré." }
                .onFailure { _syncMessage.value = it.message ?: "Impossible d'enregistrer le mot de passe." }
        }
    }
    /**
     * Compte Nextcloud tapé dans les réglages, gardé sans « Enregistrer » (synchro
     * activée, page quittée) : serveur, identifiant puis mot de passe, dans cet
     * ordre, et la synchro activée ensuite le trouve.
     */
    fun saveNextcloudAccount(account: be.cobaltfilms.alphanote.sync.NextcloudPasswordField.Account, password: String, enableSync: Boolean) {
        viewModelScope.launch {
            syncSettingsRepository.setServerUrl(account.serverUrl)
            syncSettingsRepository.setUsername(account.username)
            runCatching { syncSettingsRepository.savePassword(password) }
                .onSuccess { _syncMessage.value = "Mot de passe enregistré." }
                .onFailure { _syncMessage.value = it.message ?: "Impossible d'enregistrer le mot de passe." }
            if (enableSync) syncSettingsRepository.setSyncEnabled(true)
        }
    }

    /** L'app revient au premier plan : synchro de rattrapage. */
    fun onAppForeground() {
        syncEngine.onForeground()
        lanSync.requestSync(0)
    }

    /** Une modification : synchro Nextcloud (30 s) et, si appairé, passe sur le réseau local (3 s). */
    private fun noteChanged() {
        syncEngine.notifyLocalChange()
        lanSync.requestSync(LAN_CHANGE_DELAY_MS)
    }

    fun setLanEnabled(enabled: Boolean) = lanSync.setEnabled(enabled)
    fun syncLanNow() = viewModelScope.launch { lanSync.syncNow() }
    fun forgetLan() = lanSync.forget()
    /** Rien n'est rendu quand la demande est ignorée (appairage déjà en cours, ou déjà appairé). */
    fun pairLan(code: String, onResult: (String) -> Unit) = viewModelScope.launch { lanSync.pair(code)?.let(onResult) }

    fun setSyncEnabled(enabled: Boolean) = viewModelScope.launch { syncSettingsRepository.setSyncEnabled(enabled) }
    fun setSyncIntervalMinutes(minutes: Int) = viewModelScope.launch { syncSettingsRepository.setSyncIntervalMinutes(minutes) }

    fun testNextcloudConnection() {
        viewModelScope.launch {
            runCatching { syncEngine.testConnection() }
                .onSuccess { _syncMessage.value = "Connexion Nextcloud validée." }
                .onFailure { _syncMessage.value = it.message ?: "Connexion Nextcloud impossible." }
        }
    }

    fun runNextcloudSync() {
        viewModelScope.launch {
            flush()
            runCatching { syncEngine.runManualSync() }
                .onSuccess { _syncMessage.value = "Synchronisation terminée."; _currentNote.value?.let { _currentNote.value = waitingVaultNotes[it.id] ?: repository.getNoteById(it.id)?.let { row -> displayable(row) } } }
                .onFailure { _syncMessage.value = it.message ?: "Synchronisation impossible." }
        }
    }

    fun createNextcloudBackup() {
        viewModelScope.launch {
            runCatching { syncEngine.createBackup() }
                .onSuccess { _syncMessage.value = "Backup créé : $it" }
                .onFailure { _syncMessage.value = it.message ?: "Backup Nextcloud impossible." }
        }
    }

    fun restoreLatestNextcloudBackup() {
        viewModelScope.launch {
            runCatching { syncEngine.restoreLatestBackup() }
                .onSuccess { _syncMessage.value = "Restauration terminée : $it note(s)." }
                .onFailure { _syncMessage.value = it.message ?: "Restauration Nextcloud impossible." }
        }
    }

    // ---- Mises à jour ----

    fun checkForUpdates() = viewModelScope.launch { updateManager.check(_settings.value.appcastUrl) }
    fun downloadUpdate(info: AppUpdateInfo) = viewModelScope.launch { updateManager.download(info) }
    fun installUpdate(file: File) {
        if (!updateManager.install(file)) showToast("Autorise l'installation depuis AlphaNote, puis réessaie.")
    }
    fun resetUpdate() = updateManager.reset()

    // ---- Export ----

    suspend fun exportJson(): String {
        flush()
        val notes = repository.getAllNotDeleted().map { CloudNoteDto.fromNote(it) }
        val array = JSONArray()
        notes.forEach { array.put(org.json.JSONObject(CloudJsonCoder.encodeNote(it))) }
        return array.toString(2)
    }

    suspend fun exportMarkdown(): String {
        flush()
        return markdownExport(repository.getAllNotDeleted())
    }

    // ---- Divers ----

    fun showToast(message: String) { _toast.tryEmit(message) }

    /** Message pour la liste, après la fermeture d'une note : émis tout de suite, il partirait avec l'écran qui se ferme. */
    fun showToastAfterLeaving(message: String) {
        viewModelScope.launch { delay(LEAVE_TOAST_DELAY_MS); showToast(message) }
    }

    companion object {
        /**
         * Export Markdown : chaque note sous son titre ; son étagère en dernière
         * ligne « thème : X », avant les pièces jointes qui ferment la note
         * ([NoteShelves.markdownText] ; pas de ligne pour une note à mode).
         * Le fichier se réimporte tel quel : la ligne finale redevient
         * l'étagère ([NoteShelves.finalLine]).
         */
        internal fun markdownExport(notes: List<Note>): String = notes.joinToString("\n\n---\n\n") { note ->
            "# ${note.effectiveTitle.ifEmpty { "Note sans titre" }}\n\n${NoteShelves.markdownText(note)}"
        }

        const val NOTHING_APPLIED = "Aucun mode appliqué : note inchangée. AlphaNote sait calculer, faire une liste, un minuteur, un rappel daté ou passer la note en code."

        /** « Mode X via source — détail », et la raison de l'échec du serveur quelle que soit la source qui a répondu à sa place. */
        internal fun routeMessage(decision: ModeDecision, detail: String): String {
            var message = "Mode ${decision.mode.label} via ${decision.source.label} — $detail"
            decision.echec?.let { message += " (JEV : $it)" }
            return message
        }

        /** Le texte de la note dans un autre mode : la première ligne change, chaque autre ligne est gardée (port de NoteStore.setMode). */
        /**
         * [evaluator] : passer en math est une modification faite ici, les résultats sont
         * calculés (l'éditeur montre la note reçue telle qu'elle est arrivée).
         */
        internal fun contentInMode(text: String, mode: NoteMode, evaluator: MathDocumentEvaluator? = null): String {
            val lines = text.split("\n").toMutableList()
            val firstTrimmed = lines.firstOrNull()?.trim().orEmpty()
            val headKeyword = firstTrimmed.substringBefore(":").trim().lowercase()
            val hasHeader = Note.knownKeywords.contains(firstTrimmed.lowercase()) || Note.knownKeywords.contains(headKeyword)
            var suffix = ""
            if (hasHeader && firstTrimmed.contains(":")) suffix = firstTrimmed.substringAfter(":").trim()
            if (hasHeader && lines.isNotEmpty()) lines.removeAt(0)

            if (mode != NoteMode.PLAIN) {
                lines.add(0, if (suffix.isEmpty()) mode.keyword else "${mode.keyword}: $suffix")
            }
            var content = lines.joinToString("\n")
            // Conversion : les énumérations deviennent des lignes. Une note déjà
            // en liste garde les siennes (ses virgules ne sont pas découpées).
            val wasList = hasHeader && (headKeyword == NoteMode.LIST.keyword || firstTrimmed.lowercase() == NoteMode.LIST.keyword)
            if (mode == NoteMode.LIST) content = ListModeFormatter.normalizeForListMode(content, forceListHeader = true, splitCommas = !wasList)
            if (mode == NoteMode.TIMER && lines.size == 1) content += "\ncountdown 10:00"
            if (mode == NoteMode.MATH && evaluator != null) content = MathInlineApplier.withResults(content, evaluator)
            return content
        }

        /** Minuscules, sans accents, apostrophe droite. */
        internal fun folded(text: String): String = KeywordIntentRouter.normalized(text.replace('’', '\''))

        private val REFERS_TO_NOTE = Regex("""(?<![\p{L}])(?:(?:cette|cet|ce|la|ma|mon|le)\s+(?:note|texte|contenu)|ca|cela|ceci)(?![\p{L}])""")
        private val LIST_WORD = Regex("""(?<![\p{L}])(?:liste|checklist|check-list|todo|to-do)(?![\p{L}])""")
        private val LIST_CONVERSION = Regex("""^(?:(?:passe|passer|mets|met|mettre|transforme|transformer|convertis|convertir|change|changer|bascule|formate)\s+)?(?:en\s+|mode\s+|sous\s+forme\s+de\s+)?(?:une\s+)?(?:liste|checklist|check-list|todo|to-do)(?:\s+(?:stp|svp|a\s+puces))?[\s.!]*$""")
        private val AS_CODE = Regex("""(?<![\p{L}])(?:en|mode)\s+code(?![\p{L}])""")

        /** La demande parle de la note elle-même : « cette note », « ce texte », « ça ». */
        internal fun refersToNote(question: String): Boolean = REFERS_TO_NOTE.containsMatchIn(folded(question))

        /** « transforme cette note en liste », « mets ça en liste », « en liste » : la note entière, pas des éléments à ajouter. */
        internal fun isListConversionRequest(question: String): Boolean {
            val text = folded(question).trim()
            if (!LIST_WORD.containsMatchIn(text) || text.contains(':') || text.contains(',')) return false
            return refersToNote(text) || LIST_CONVERSION.matches(text)
        }

        internal fun asksToShowNoteAsCode(question: String): Boolean = refersToNote(question) || AS_CODE.containsMatchIn(folded(question))

        private val LEAD_VERB = Regex("""^\s*(?:fais|fait|faire|cr[ée]e|cr[ée]er|cree|creer|donne|g[ée]n[èe]re|genere|ajoute|ajouter|rajoute|mets|met|mettre|note|noter|[ée]cris|ecris|[ée]crire|pr[ée]pare|prepare|pr[ée]parer|ach[èe]te|achete|acheter)(?:[- ]?moi)?\s+""", RegexOption.IGNORE_CASE)
        private val LEAD_LIST = Regex("""^\s*(?:(?:une?|la|ma|mes|les|des|nos|notre|cette)\s+)?(?:liste|checklist|check-list|todo|to-do|courses|t[âa]ches)(?:\s+(?:de|des|du|pour)\s+(?:courses|t[âa]ches|choses\s+[àa]\s+faire|ingr[ée]dients))?(?![\p{L}])""", RegexOption.IGNORE_CASE)
        private val LEAD_DESTINATION = Regex("""^\s*(?:à|a|dans|sur)\s+(?:ma|mes|la|le|les|notre|nos|une?)\s+(?:liste|checklist|todo|to-do|courses)(?![\p{L}])""", RegexOption.IGNORE_CASE)
        private val ITEMS_AFTER = Regex("""(?<![\p{L}])(?:avec|contenant)(?![\p{L}])""", RegexOption.IGNORE_CASE)
        private val ENUMERATES = Regex("""[,;|]|\s+et\s+""", RegexOption.IGNORE_CASE)
        private val QUALIFIER = Regex("""^(?:(?:de|du|des|pour|à|a|sur)(?![\p{L}])|d')""", RegexOption.IGNORE_CASE)
        private val PARTITIVE = Regex("""^(?:(?:de|du|des)(?![\p{L}])|d')\s*""", RegexOption.IGNORE_CASE)
        private val DESTINATION = Regex("""\s+(à|a|dans|sur|pour)\s+(ma|mes|la|le|les|notre|nos|une?)\s+(liste|checklist|todo|to-do|courses)(?![\p{L}]).*$""", RegexOption.IGNORE_CASE)

        /**
         * Éléments d'une demande de liste, sans IA (même règle que macOS). Après
         * « : », « avec » ou « contenant », la suite seulement ; sinon la phrase
         * d'appel (verbe, « -moi », « une liste de courses »…) est retirée en
         * entier. S'il ne reste rien d'énumérable (« une checklist pour le
         * tournage »), aucun élément.
         */
        internal fun listItems(text: String): List<String> {
            var raw = text.replace('’', '\'')
            val colon = raw.indexOf(':')
            val after = ITEMS_AFTER.find(raw)
            if (colon >= 0) {
                raw = raw.substring(colon + 1)
            } else if (after != null) {
                raw = raw.substring(after.range.last + 1)
            } else {
                raw = LEAD_VERB.replaceFirst(raw, "")
                val withoutList = LEAD_LIST.replaceFirst(raw, "")
                if (withoutList != raw) {
                    raw = withoutList.trim()
                    if (QUALIFIER.containsMatchIn(raw)) {
                        // « liste de pain, lait » : des éléments ; « liste des tâches de demain » : un titre.
                        if (!ENUMERATES.containsMatchIn(raw)) return emptyList()
                        raw = PARTITIVE.replaceFirst(raw, "")
                    }
                }
                raw = LEAD_DESTINATION.replaceFirst(raw, "")
            }
            val cleaned = raw
                // « … à mes courses », « … dans la liste » : la destination, pas un élément.
                .replace(DESTINATION, "")
                .replace(Regex("[;|]+"), ",")
                .replace(Regex("\\s+et\\s+", RegexOption.IGNORE_CASE), ", ")
                .trim()
            return cleaned.split(",")
                .map { it.trim().replace(Regex("\\s+"), " ") }
                .filter { part ->
                    if (part.length < 2) return@filter false
                    val lower = KeywordIntentRouter.normalized(part)
                    !(lower.startsWith("je veux") || lower.startsWith("stp") || lower.startsWith("svp"))
                }
                .distinct()
        }

        /** Titre générique : la demande entière ferait un titre bavard. */
        internal fun listTitle(question: String): String {
            val lower = KeywordIntentRouter.normalized(question)
            return when {
                lower.contains("course") -> "Courses"
                lower.contains("ingredient") -> "Ingrédients"
                lower.contains("tache") || lower.contains("todo") -> "Tâches"
                else -> "Liste"
            }
        }

        /** La note entière (en-tête compris) : les nouveaux éléments s'ajoutent à la suite. */
        internal fun listWithHeader(content: String): String {
            val trimmed = content.trim()
            val first = trimmed.lines().firstOrNull().orEmpty()
            return if (ListModeFormatter.isListHeader(first)) trimmed else "list\n$trimmed"
        }

        /** Ce qu'une demande de liste fait à la note. Jamais d'écrasement : un texte garde son texte, la liste va dans une nouvelle note. */
        internal fun listEdit(question: String, content: String, keyword: String): NoteEdit {
            val isList = keyword == "list"
            val isEmpty = content.isBlank()
            if (isListConversionRequest(question)) {
                if (isList) return NoteEdit.Unchanged("La note est déjà une liste.")
                return if (isEmpty) NoteEdit.Update("list") else NoteEdit.Convert
            }
            val items = listItems(question)
            if (items.isEmpty()) return NoteEdit.Unchanged("Aucun élément reconnu dans la demande — note inchangée. Exemple : « courses : pain, lait ».")
            val body = items.joinToString("\n") { "* $it" }
            if (isList) return NoteEdit.Update(ListModeFormatter.normalizeForListMode(listWithHeader(content) + "\n" + body, forceListHeader = true))
            val list = ListModeFormatter.normalizeForListMode("list: ${listTitle(question)}\n$body", forceListHeader = true)
            return if (isEmpty) NoteEdit.Update(list) else NoteEdit.NewNote(list)
        }

        /** Recette lue sur une page : ajoutée sous son titre à une liste en cours, écrite dans une note vide, sinon dans une nouvelle note. */
        internal fun recipeEdit(title: String, ingredients: List<String>, url: String, content: String, keyword: String): NoteEdit {
            val body = ingredients.joinToString("\n") { "* $it" }
            // Source en fin de liste : l'aperçu de la note montre les ingrédients.
            val source = "// $url"
            if (keyword == "list" && content.isNotBlank()) {
                return NoteEdit.Update(ListModeFormatter.normalizeForListMode("${listWithHeader(content)}\n# $title\n$body\n$source", forceListHeader = true))
            }
            val block = ListModeFormatter.normalizeForListMode("list: $title\n$body\n$source", forceListHeader = true)
            return if (content.isBlank()) NoteEdit.Update(block) else NoteEdit.NewNote(block)
        }

        /** Code : seulement la note elle-même affichée comme du code, quand la demande en parle ou que la note est vide. */
        internal fun codeEdit(question: String, content: String, keyword: String): NoteEdit {
            if (keyword == "code") return NoteEdit.Unchanged("La note est déjà en code.")
            val isEmpty = content.isBlank()
            if (!isEmpty && !asksToShowNoteAsCode(question)) {
                return NoteEdit.Unchanged("AlphaNote n'écrit pas de code : note inchangée. Pour afficher cette note comme du code : « passe cette note en code ».")
            }
            return NoteEdit.Update(if (isEmpty) "code" else "code\n$content")
        }

        /** Bloc math : ajouté à une note math, écrit dans une note vide, sinon placé au-dessus du texte gardé. */
        /**
         * Texte de la note après une demande ⌘K de calcul, résultats compris : c'est une
         * écriture faite ici, l'éditeur montre ensuite la note sans la recalculer.
         */
        internal fun mathContent(block: String, content: String, keyword: String, evaluator: MathDocumentEvaluator): String =
            MathInlineApplier.withResults(
                when {
                    keyword == "math" -> content + "\n" + block
                    content.isBlank() -> "math: Calcul\n$block"
                    else -> "math: Calcul\n$block\n\n$content"
                },
                evaluator
            )

        /** Texte de la note d'un rappel daté : la tâche, puis la ligne de rappel ordinaire. */
        internal fun reminderContent(reminder: ReminderRequest.Reminder): String =
            "${reminder.text.ifEmpty { "Rappel" }}\n${Reminders.line(reminder.at, ReminderRequest.DEFAULT_KINDS, reminder.repeating)}"

        /** Les jours d'une alarme répétée, sous leur forme écrite (« chaque jour », « chaque lundi et jeudi »). */
        internal fun repeatText(days: Set<Int>): String =
            (if (days.size == 7) ReminderRepeat(ReminderRepeat.Rule.Days(1)) else ReminderRepeat(ReminderRepeat.Rule.Weekly(days))).text

        /** Note d'une alarme répétée : « timer », « alarm 07:00 », puis « répéter : chaque jour » (mêmes lignes que le Mac). */
        internal fun alarmContent(alarm: ReminderRequest.Alarm): String =
            "timer\nalarm ${TimerSession.clock(alarm.clock)}\n${TimerRegistry.repeatLineText(alarm.days)}"

        /** « 3 x 12 » : x entre deux nombres est le signe de multiplication, comme pour l'évaluateur. */
        private val TIMES_SIGN = Regex("""(?<=[\d)%])\s*[xX]\s*(?=[\d(])""")

        /**
         * TVA, dates, tailles, débits, images, timecode : la ligne écrite dans la note
         * (la phrase sans mot d'appel ni « ? » ou « = » final, suivie de « = »), ou null.
         * Une TVA sans taux reçoit [vatRate] quand il n'est pas 21 % (« 100 HT en TTC (6 %) = »).
         * Comme AIStore.applyMath (macOS, iOS).
         */
        internal fun workCalculationLine(
            question: String,
            today: QuantityCalculator.Day = QuantityCalculator.Day.current(),
            vatRate: Double = MathSettings.DEFAULT_VAT_RATE,
            style: NumberStyle = NumberStyle.system()
        ): String? {
            val phrase = QuantityCalculator.cleanedQuestion(question)
            if (!QuantityCalculator(today = today).recognises(phrase)) return null
            return QuantityCalculator.commandLine(phrase, vatRate, style) + " ="
        }

        /**
         * La demande, débarrassée des mots d'appel, est déjà une expression
         * complète : aucun mot inconnu (l'évaluateur les ignorerait en silence,
         * « aire d'un cercle de rayon 3 » donnerait 3).
         */
        internal fun strictExpression(question: String, evaluator: MathEvaluator): String? {
            val stripped = question
                .replace(Regex("(?i)\\b(calcule|calcul|combien|resultat|résultat|donne|fait|font)\\b"), "")
                .replace("?", "").trim().trimEnd('=').trim()
            if (stripped.isEmpty() || stripped.none(Char::isDigit) || evaluator.evaluate(stripped) == null) return null
            // « of » fait partie de la syntaxe de l'évaluateur (« 50% of 200 »).
            val words = Regex("[\\p{L}_][\\p{L}\\p{N}_]*").findAll(stripped.replace(TIMES_SIGN, " * ")).map { it.value }
            return if (words.all { MathEvaluator.isKnownName(it) || it.lowercase() == "of" }) stripped else null
        }

        /** Dernier recours sans IA : le premier fragment numérique qui contient un opérateur (« 12*8 stp » → « 12*8 », « 3 x 12 »). */
        internal fun numericFragment(question: String, evaluator: MathEvaluator): String? {
            val expression = Regex("[0-9(][0-9()+\\-*/^.,\\sxX×÷]*[0-9)]").find(question)?.value?.trim() ?: return null
            if (expression.none { it in "+-*/^xX×÷" } || evaluator.evaluate(expression) == null) return null
            return expression
        }

        private const val SAVE_DEBOUNCE_MS = 400L
        private const val LEAVE_TOAST_DELAY_MS = 400L
        private const val THEME_REFRESH_DELAY_MS = 600L
        private const val LAN_CHANGE_DELAY_MS = 3_000L
    }
}

/** L'issue d'une demande de la barre : la même que [BarOutcome] (ai/CommandBar.kt). */
private typealias RouteOutcome = BarOutcome
