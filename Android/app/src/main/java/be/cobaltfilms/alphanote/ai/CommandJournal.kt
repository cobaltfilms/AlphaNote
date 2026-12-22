package be.cobaltfilms.alphanote.ai

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.time.Duration
import java.time.Instant
import java.time.temporal.ChronoUnit
import java.util.UUID

/**
 * Journal local des demandes ⌘K (décision 13, lot F), même forme que la
 * version Apple (`AI/Storage/CommandJournal.swift`) ; cas partagés dans
 * docs/vectors/command-journal-v1.json.
 *
 * Coupé par défaut. Activé, chaque demande de la barre faite depuis une note
 * hors coffre ajoute une entrée à `noBackupFilesDir/command-journal.json` :
 * jamais dans la base des notes, jamais synchronisé, jamais envoyé, hors des
 * sauvegardes Android. Se coupe tout seul [AUTO_OFF_DAYS] jours après son
 * activation ; ses entrées restent jusqu'à « Effacer le journal ».
 * L'état (activé, depuis quand, coupé tout seul) est dans un petit fichier à
 * côté, lui aussi hors sauvegarde.
 */
class CommandJournal(
    private val directory: File,
    private val now: () -> Instant = Instant::now,
    private val platform: String = "Android",
    private val maxEntries: Int = MAX_ENTRIES,
    /** Où « Exporter… » écrit sa copie (cacheDir/exports) : effacée avec le journal. */
    private val exportDirectory: File? = null
) {
    data class Suggested(val mode: String, val source: String)

    data class Entry(
        val id: String,
        val at: String,
        val text: String,
        val outcome: String,
        val rule: String?,
        val wrote: Boolean,
        val suggestion: Suggested?,
        val then: List<String>
    )

    private val file get() = File(directory, FILE_NAME)
    private val stateFile get() = File(directory, STATE_FILE_NAME)
    private var cache: MutableList<Entry>? = null

    // ---- Réglage ----

    /** Activé et pas encore expiré ; l'expiration coupe le journal et lève l'avis. */
    @Synchronized fun isEnabled(): Boolean {
        val state = readState()
        if (!state.optBoolean("enabled", false)) return false
        val since = state.optString("enabledAt").takeIf { it.isNotEmpty() }?.let(::parseInstant)
        // Date absente ou illisible : expiré (comme sur Apple).
        if (since == null || isExpired(since, now())) {
            writeState(JSONObject().put("enabled", false).put("autoOff", true))
            removeExport()
            return false
        }
        return true
    }

    @Synchronized fun setEnabled(enabled: Boolean) {
        val state = JSONObject().put("enabled", enabled).put("autoOff", false)
        if (enabled) state.put("enabledAt", stamp(now()))
        writeState(state)
    }

    /** L'avis d'une ligne après la coupure automatique ; null sinon. */
    @Synchronized fun autoOffNotice(): String? {
        isEnabled()
        return if (readState().optBoolean("autoOff", false)) AUTO_OFF_NOTICE else null
    }

    // ---- Entrées ----

    /**
     * Ajoute une demande ; rend son id, ou null si le journal est coupé, si la
     * demande vient d'une note du coffre ([fromVault]) ou si elle est vide.
     */
    @Synchronized fun record(text: String, outcome: String, rule: String?, wrote: Boolean,
                             suggestion: Suggested? = null, fromVault: Boolean): String? {
        // Une note du coffre ne sort jamais de son format scellé, même ici.
        if (fromVault) return null
        val trimmed = text.trim()
        if (trimmed.isEmpty() || !isEnabled()) return null
        val entries = load()
        val entry = Entry(UUID.randomUUID().toString().lowercase(), stamp(now()), trimmed, outcome, rule, wrote, suggestion, emptyList())
        entries += entry
        if (entries.size > maxEntries) entries.subList(0, entries.size - maxEntries).clear()
        save(entries)
        return entry.id
    }

    /** Ce que l'utilisateur a choisi ensuite ([APPLY] ou [UNDO]) pour l'entrée [id]. */
    @Synchronized fun mark(id: String?, follow: String) {
        id ?: return
        val entries = load()
        val index = entries.indexOfFirst { it.id == id }
        if (index < 0) return
        entries[index] = entries[index].copy(then = entries[index].then + follow)
        save(entries)
    }

    @Synchronized fun entries(): List<Entry> = load().toList()

    @Synchronized fun count(): Int = load().size

    /** Le fichier exporté (avec 'exportedAt'). */
    @Synchronized fun exportJson(): String = document(load(), platform, stamp(now())).toString(2)

    @Synchronized fun clear() {
        cache = mutableListOf()
        file.delete()
        removeExport()
        val state = readState()
        if (state.optBoolean("autoOff", false)) writeState(state.put("autoOff", false))
    }

    /** Au lancement : journal coupé, la copie exportée qui traîne dans le cache part. */
    @Synchronized fun removeStaleExport() {
        if (!isEnabled()) removeExport()
    }

    private fun removeExport() {
        exportDirectory?.let { File(it, EXPORT_FILE_NAME).delete() }
    }

    private fun load(): MutableList<Entry> {
        cache?.let { return it }
        val loaded = runCatching { parse(JSONObject(file.readText())) }.getOrNull()?.toMutableList() ?: mutableListOf()
        cache = loaded
        return loaded
    }

    private fun save(entries: List<Entry>) {
        directory.mkdirs()
        val tmp = File(directory, "$FILE_NAME.tmp")
        tmp.writeText(document(entries, platform, null).toString())
        if (!tmp.renameTo(file)) { file.writeText(tmp.readText()); tmp.delete() }
    }

    private fun readState(): JSONObject = runCatching { JSONObject(stateFile.readText()) }.getOrNull() ?: JSONObject()

    private fun writeState(state: JSONObject) {
        directory.mkdirs()
        stateFile.writeText(state.toString())
    }

    companion object {
        const val FILE_NAME = "command-journal.json"
        const val STATE_FILE_NAME = "command-journal-state.json"
        /** Copie partagée par « Exporter… ». */
        const val EXPORT_FILE_NAME = "alphanote-journal-cmdk.json"
        const val FORMAT = "alphanote-command-journal"
        const val VERSION = 1
        const val MAX_ENTRIES = 5000
        const val AUTO_OFF_DAYS = 21L
        const val APPLY = "appliquer"
        const val UNDO = "annuler"
        const val AUTO_OFF_NOTICE = "Journal coupé tout seul après 21 jours : exporte-le ou efface-le."

        // Issues d'une demande.
        const val RULE = "rule"
        const val INBOX = "inbox"
        const val ASKS = "asks"
        const val WRITING = "writing"
        const val CANCELLED = "cancelled"

        /** Coupé au bout de 21 jours pile ; une horloge revenue en arrière ne coupe rien. */
        fun isExpired(enabledAt: Instant, now: Instant): Boolean =
            !now.isBefore(enabledAt.plus(Duration.ofDays(AUTO_OFF_DAYS)))

        fun stamp(instant: Instant): String = instant.truncatedTo(ChronoUnit.SECONDS).toString()

        fun parseInstant(text: String): Instant? = runCatching { Instant.parse(text) }.getOrNull()

        fun sourceName(source: RouteSource): String = when (source) {
            RouteSource.JEV -> "jev"
            RouteSource.LOCAL -> "local"
            else -> "rules"
        }

        fun document(entries: List<Entry>, platform: String, exportedAt: String?): JSONObject {
            val doc = JSONObject().put("format", FORMAT).put("version", VERSION).put("platform", platform)
            exportedAt?.let { doc.put("exportedAt", it) }
            val array = JSONArray()
            for (e in entries) {
                array.put(JSONObject()
                    .put("id", e.id).put("at", e.at).put("text", e.text).put("outcome", e.outcome)
                    .put("rule", e.rule ?: JSONObject.NULL).put("wrote", e.wrote)
                    .put("suggestion", e.suggestion?.let { JSONObject().put("mode", it.mode).put("source", it.source) } ?: JSONObject.NULL)
                    .put("then", JSONArray(e.then)))
            }
            return doc.put("entries", array)
        }

        /** Les entrées d'un document ; une clé absente vaut null. */
        fun parse(doc: JSONObject): List<Entry> {
            val array = doc.optJSONArray("entries") ?: return emptyList()
            return (0 until array.length()).mapNotNull { i ->
                val o = array.optJSONObject(i) ?: return@mapNotNull null
                val s = o.optJSONObject("suggestion")
                val then = o.optJSONArray("then")
                Entry(
                    id = o.optString("id"), at = o.optString("at"), text = o.optString("text"),
                    outcome = o.optString("outcome"),
                    rule = if (o.isNull("rule")) null else o.optString("rule"),
                    wrote = o.optBoolean("wrote", false),
                    suggestion = s?.let { Suggested(it.optString("mode"), it.optString("source")) },
                    then = then?.let { t -> (0 until t.length()).map { t.optString(it) } } ?: emptyList()
                )
            }
        }
    }
}

/**
 * Relie les entrées du journal à ce que la barre montre ensuite (action
 * annulable, aperçu de rédaction, question d'heure), pour noter « appliquer »
 * ou « annuler ». En mémoire seulement ; appelé depuis un seul fil.
 */
class CommandJournalLinks(private val journal: CommandJournal) {
    private val byAction = mutableMapOf<Long, String>()
    private val byPreview = mutableMapOf<Long, String>()
    private val byChoice = mutableMapOf<Long, String>()

    fun record(text: String, outcome: String, rule: String?, wrote: Boolean, suggestion: CommandJournal.Suggested? = null,
               fromVault: Boolean, actionId: Long? = null, previewId: Long? = null, choiceId: Long? = null): String? {
        val id = journal.record(text, outcome, rule, wrote, suggestion, fromVault) ?: return null
        actionId?.let { byAction[it] = id }
        previewId?.let { byPreview[it] = id }
        choiceId?.let { byChoice[it] = id }
        return id
    }

    /** Le choix [follow] fait sur l'action, l'aperçu ou la question ; [newActionId] : l'action qu'il a écrite. */
    fun follow(follow: String, actionId: Long? = null, previewId: Long? = null, choiceId: Long? = null, newActionId: Long? = null) {
        val id = actionId?.let { byAction[it] } ?: previewId?.let { byPreview.remove(it) } ?: choiceId?.let { byChoice.remove(it) } ?: return
        journal.mark(id, follow)
        if (newActionId != null) byAction[newActionId] = id
    }
}
