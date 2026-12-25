package be.cobaltfilms.alphanote.data

import android.content.Context
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.doublePreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.floatPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import be.cobaltfilms.alphanote.domain.MathSettings
import be.cobaltfilms.alphanote.domain.NoteGrouping
import be.cobaltfilms.alphanote.domain.NoteMarkdown
import be.cobaltfilms.alphanote.domain.ShelfChoice
import be.cobaltfilms.alphanote.domain.ShelfTint
import be.cobaltfilms.alphanote.timer.AlarmSound
import be.cobaltfilms.alphanote.ui.theme.ColorTheme

enum class ThemeMode(val raw: String, val label: String) {
    SYSTEM("system", "Système"), LIGHT("light", "Clair"), DARK("dark", "Sombre");

    companion object {
        fun fromRaw(raw: String?): ThemeMode = entries.firstOrNull { it.raw == raw } ?: SYSTEM
    }
}

data class AppSettings(
    val theme: ThemeMode = ThemeMode.SYSTEM,
    val colorTheme: ColorTheme = ColorTheme.OR,
    val alarmSound: AlarmSound = AlarmSound.MINUTERIE,
    val fontSize: Float = 16f,
    val listCheckTrigger: String = "/x",
    val autoCleanup: Boolean = true,
    val confirmDelete: Boolean = true,
    /** Façon de ranger la liste des notes (même réglage que « noteGrouping » côté Apple). */
    val grouping: NoteGrouping = NoteGrouping.RECENT,
    /** Rayon montré par la liste (même réglage que « noteShelf » côté Apple). */
    val shelf: ShelfChoice = ShelfChoice.All,
    /** Couleurs de rayon choisies ici, JSON (même réglage que « shelfTints » côté Apple). */
    val shelfTints: String = "",
    /** Notes de texte montrées interprétées (Markdown) sur cet appareil (même réglage que « markdownNotes » côté Apple). */
    val markdownNotes: String = "",
    val appcastUrl: String = AppSettingsRepository.APPCAST_URL_DEFAULT,
    /** Taux de TVA des calculs, en % (21 par défaut ; même réglage que « mathVATRate » côté Apple). */
    val vatRate: Double = MathSettings.DEFAULT_VAT_RATE,
    /** Texte reconnu sur l'appareil dans une image ajoutée (décision 10 ; même réglage que « recognizeImageText » côté Apple). */
    val recognizeImageText: Boolean = true
)

/** Réglages généraux (miroir de Réglages › Général / Apparence sur macOS). */
class AppSettingsRepository(context: Context) {
    private val dataStore = context.applicationContext.alphaNoteSettingsDataStore

    val settings: Flow<AppSettings> = dataStore.data.map { prefs ->
        AppSettings(
            theme = ThemeMode.fromRaw(prefs[THEME]),
            colorTheme = ColorTheme.fromRaw(prefs[COLOR_THEME]),
            alarmSound = AlarmSound.fromRaw(prefs[ALARM_SOUND]),
            fontSize = (prefs[FONT_SIZE] ?: 16f).coerceIn(12f, 26f),
            listCheckTrigger = (prefs[LIST_TRIGGER] ?: "/x").ifBlank { "/x" },
            autoCleanup = prefs[AUTO_CLEANUP] ?: true,
            confirmDelete = prefs[CONFIRM_DELETE] ?: true,
            grouping = NoteGrouping.fromRaw(prefs[NOTE_GROUPING]),
            shelf = ShelfChoice.fromRaw(prefs[NOTE_SHELF]),
            shelfTints = prefs[SHELF_TINTS] ?: "",
            markdownNotes = prefs[MARKDOWN_NOTES] ?: "",
            appcastUrl = prefs[APPCAST_URL]?.takeUnless { it == LEGACY_APPCAST_URL } ?: APPCAST_URL_DEFAULT,
            vatRate = MathSettings.sanitized(prefs[VAT_RATE] ?: MathSettings.DEFAULT_VAT_RATE),
            recognizeImageText = prefs[RECOGNIZE_IMAGE_TEXT] ?: true
        ).also { lastRead = it; MathSettings.vatRate = it.vatRate }
    }

    suspend fun setTheme(mode: ThemeMode) { dataStore.edit { it[THEME] = mode.raw } }
    suspend fun setColorTheme(theme: ColorTheme) { dataStore.edit { it[COLOR_THEME] = theme.raw } }
    suspend fun setAlarmSound(sound: AlarmSound) { dataStore.edit { it[ALARM_SOUND] = sound.raw } }
    suspend fun setFontSize(size: Float) { dataStore.edit { it[FONT_SIZE] = size.coerceIn(12f, 26f) } }
    suspend fun setListCheckTrigger(trigger: String) { dataStore.edit { it[LIST_TRIGGER] = trigger.trim().ifBlank { "/x" } } }
    suspend fun setAutoCleanup(enabled: Boolean) { dataStore.edit { it[AUTO_CLEANUP] = enabled } }
    suspend fun setConfirmDelete(enabled: Boolean) { dataStore.edit { it[CONFIRM_DELETE] = enabled } }
    suspend fun setGrouping(grouping: NoteGrouping) { dataStore.edit { it[NOTE_GROUPING] = grouping.raw } }
    suspend fun setShelf(choice: ShelfChoice) { dataStore.edit { it[NOTE_SHELF] = choice.raw } }
    /** null : la couleur d'office. */
    suspend fun setShelfTint(shelf: String, tint: ShelfTint?) { dataStore.edit { it[SHELF_TINTS] = ShelfTint.setting(tint, shelf, it[SHELF_TINTS] ?: "") } }
    suspend fun resetShelfTints() { dataStore.edit { it.remove(SHELF_TINTS) } }
    suspend fun setMarkdownInterpreted(uuid: String, interpreted: Boolean) {
        dataStore.edit { it[MARKDOWN_NOTES] = NoteMarkdown.setting(interpreted, uuid, it[MARKDOWN_NOTES] ?: "") }
    }
    suspend fun setRecognizeImageText(enabled: Boolean) { dataStore.edit { it[RECOGNIZE_IMAGE_TEXT] = enabled } }
    suspend fun setAppcastUrl(url: String) { dataStore.edit { it[APPCAST_URL] = url.trim() } }

    /** Taux de TVA : refusé hors de 0–100 % (rien n'est enregistré). */
    suspend fun setVatRate(rate: Double): Boolean {
        if (!rate.isFinite() || rate < 0 || rate > 100) return false
        dataStore.edit { it[VAT_RATE] = rate }
        MathSettings.vatRate = rate
        return true
    }

    companion object {
        /**
         * Derniers réglages lus dans ce processus (en mémoire seulement) : une
         * activité recréée (rotation, mode sombre) s'affiche d'emblée dans le
         * thème choisi, sans attendre une nouvelle lecture.
         */
        @Volatile var lastRead: AppSettings? = null
            private set

        /** Dépôt public de releases : Gitea exige une connexion, même pour un dépôt public. */
        const val APPCAST_URL_DEFAULT = "https://raw.githubusercontent.com/cobaltfilms/AlphaNote/main/appcast-android.json"
        private const val LEGACY_APPCAST_URL = "https://git.cobaltfilms.be/paul/AlphaNote/raw/branch/main/appcast-android.json"
        private val THEME = stringPreferencesKey("theme")
        private val COLOR_THEME = stringPreferencesKey("color_theme")
        private val ALARM_SOUND = stringPreferencesKey("alarm_sound")
        private val FONT_SIZE = floatPreferencesKey("font_size")
        private val LIST_TRIGGER = stringPreferencesKey("list_check_trigger")
        private val AUTO_CLEANUP = booleanPreferencesKey("auto_cleanup")
        private val CONFIRM_DELETE = booleanPreferencesKey("confirm_delete")
        private val NOTE_GROUPING = stringPreferencesKey("note_grouping")
        private val NOTE_SHELF = stringPreferencesKey("note_shelf")
        private val SHELF_TINTS = stringPreferencesKey("shelf_tints")
        private val MARKDOWN_NOTES = stringPreferencesKey("markdown_notes")
        private val APPCAST_URL = stringPreferencesKey("appcast_url")
        private val VAT_RATE = doublePreferencesKey("math_vat_rate")
        private val RECOGNIZE_IMAGE_TEXT = booleanPreferencesKey("recognize_image_text")
    }
}
