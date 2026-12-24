package com.gindausd.max.data

import android.content.Context
import androidx.datastore.preferences.core.*
import androidx.datastore.preferences.preferencesDataStore
import com.gindausd.max.*
import com.gindausd.max.brain.*
import com.gindausd.max.services.BrainWorker
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

private val Context.dataStore by preferencesDataStore(name = "max_storage")

@Serializable
data class BrainData(
    val book: BrainBook,
    val facts: List<UserMemory> = emptyList(),
    val tasks: List<Reminder> = emptyList(),
    val notes: List<Note> = emptyList(),
    val revision: Long = 0,
    val notified: Map<String, Long> = emptyMap()
) {
    fun context(prices: PricePair? = null) = BrainContext(
        owner = book.owner,
        open = tasks.filterNot { it.completed }.map { it.title },
        completed = tasks.filter { it.completed }.map { it.title },
        priorities = tasks.filter { it.priority && !it.completed }.map { it.title },
        facts = facts.map { it.key + " — " + it.value },
        notes = notes.filterNot { it.idea }.map { it.title + " — " + it.content },
        ideas = notes.filter { it.idea }.map { it.title + " — " + it.content },
        prices = prices
    )

    fun nextCheck(): Long? = (book.skills.mapNotNull { it.nextRun } +
        book.skills.mapNotNull { it.expires } +
        tasks.filter { !it.completed && it.fireDate > 0 && notified[it.id] != it.fireDate }
            .map { it.fireDate }).minOrNull()

    fun validated(owner: String, now: Long): BrainData {
        require(facts.size <= 1000 && tasks.size <= 1000 && notes.size <= 1000)
        require(facts.distinctBy { it.key.trim().lowercase() }.size == facts.size &&
            tasks.distinctBy { it.id }.size == tasks.size && notes.distinctBy { it.id }.size == notes.size)
        fun label(value: String) = value.isNotBlank() && value.length <= 160
        require(facts.all { label(it.key) && it.value.length in 1..5000 })
        require(tasks.all { label(it.id) && label(it.title) && it.body.length <= 5000 && it.fireDate >= 0 })
        require(notes.all { label(it.id) && label(it.title) && it.content.length <= 5000 })
        val dates = tasks.filterNot { it.completed }.associate { it.id to it.fireDate }
        return copy(book = book.consolidate(owner, now), notified = notified.filter { dates[it.key] == it.value })
    }
}

/** All access is bound at construction. A suspended caller cannot follow a profile switch.
 * Old unscoped keys are left untouched because the old login never proved ownership.
 */
class StorageRepository private constructor(private val app: Context, val owner: String) {
    private val auth = AuthRepository.getInstance(app)
    private val json = Json { ignoreUnknownKeys = true; encodeDefaults = true }
    private fun key(kind: String) = stringPreferencesKey("v2.$owner.$kind")
    private fun checkSession() = check(auth.owner() == owner)
    private inline fun <reified T> Preferences.read(kind: String, default: T): T {
        checkSession()
        val raw = this[key(kind)] ?: return default
        return json.decodeFromString<T>(PrivateStore.open(owner, kind, raw))
    }
    private inline fun <reified T> MutablePreferences.save(kind: String, value: T) {
        checkSession()
        val raw = json.encodeToString(value)
        require(raw.toByteArray().size <= 4 * 1024 * 1024)
        this[key(kind)] = PrivateStore.seal(owner, kind, raw)
        checkSession()
    }
    private suspend inline fun <reified T> load(kind: String, default: T): T = withContext(Dispatchers.IO) {
        app.dataStore.data.first().read(kind, default).also { checkSession() }
    }
    private suspend inline fun <reified T> update(kind: String, default: T, crossinline block: (T) -> T) =
        withContext(Dispatchers.IO) {
            app.dataStore.edit { prefs -> prefs.save(kind, block(prefs.read(kind, default))) }
            Unit
        }

    suspend fun brain() = editBrain { it }

    suspend fun editBrain(expected: Long? = null, fromWorker: Boolean = false, transform: (BrainData) -> BrainData): BrainData =
        withContext(Dispatchers.IO) {
            brainMutex.withLock {
                lateinit var result: BrainData
                var changed = false
                var previous = 0L
                app.dataStore.edit { prefs ->
                    val now = System.currentTimeMillis()
                    val original = prefs.read("brain", BrainData(BrainBook(owner)))
                    if (expected != null) check(original.revision == expected)
                    val next = transform(original.validated(owner, now)).validated(owner, now)
                    previous = original.revision
                    changed = original != next
                    result = if (changed) next.copy(revision = previous + 1) else original
                    if (changed) prefs.save("brain", result)
                }
                checkSession()
                if (changed || result.nextCheck() != null) BrainWorker.reconcile(app, result, previous, fromWorker)
                result
            }
        }

    suspend fun saveMessages(messages: List<Message>) =
        update("messages", emptyList<Message>()) { messages.filterNot { it.isStreaming }.takeLast(250) }
    suspend fun loadMessages() = load("messages", emptyList<Message>())
    suspend fun clearHistory() {
        app.dataStore.edit { p ->
            checkSession()
            p.remove(key("messages"))
            p.remove(key("conversations"))
        }
    }
    suspend fun saveSettings(settings: AppSettings) = update("settings", AppSettings()) { settings }
    suspend fun loadSettings() = load("settings", AppSettings())
    // One commit prevents a stopped or duplicated tap from archiving a chat twice.
    suspend fun archiveCurrentChat() = withContext(Dispatchers.IO) {
        app.dataStore.edit { prefs ->
            val messages = prefs.read("messages", emptyList<Message>())
            if (messages.isEmpty()) return@edit
            val item = Conversation(java.util.UUID.randomUUID().toString(),
                messages.first().content.take(50), messages, messages.first().timestamp)
            val prior = prefs.read("conversations", emptyList<Conversation>())
            prefs.save("conversations", listOf(item) + prior)
            prefs.remove(key("messages"))
            checkSession()
        }
        Unit
    }
    suspend fun loadConversations() = load("conversations", emptyList<Conversation>())
    suspend fun deleteConversation(id: String) =
        update("conversations", emptyList<Conversation>()) { list -> list.filterNot { it.id == id } }
    suspend fun saveNote(note: Note) = editBrain { data ->
        data.copy(notes = listOf(note) + data.notes.filterNot { it.id == note.id })
    }
    suspend fun loadNotes() = brain().notes
    suspend fun deleteNote(id: String) = editBrain { d -> d.copy(notes = d.notes.filterNot { it.id == id }) }
    suspend fun rememberFact(key: String, value: String) = editBrain { d ->
        d.copy(facts = d.facts.filterNot { it.key.equals(key, true) } + UserMemory(key, value))
    }
    suspend fun recallFacts() = brain().facts
    suspend fun saveProfilePhoto(base64: String) = update("profile", "") { base64 }
    suspend fun loadProfilePhoto(): String? = load("profile", "").ifEmpty { null }

    companion object {
        private val brainMutex = Mutex()
        fun getInstance(context: Context): StorageRepository {
            val app = context.applicationContext
            return StorageRepository(app, AuthRepository.getInstance(app).owner())
        }
    }
}
