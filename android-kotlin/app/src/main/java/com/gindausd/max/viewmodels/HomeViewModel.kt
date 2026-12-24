package com.gindausd.max.viewmodels

import android.app.Application
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.withResumed
import androidx.lifecycle.viewModelScope
import com.gindausd.max.*
import com.gindausd.max.brain.BrainCommand
import com.gindausd.max.data.*
import com.gindausd.max.services.*
import java.io.ByteArrayOutputStream
import java.util.UUID
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*

// In-memory navigation only. Never pass a transcript through route arguments or saved state.
class BrainLaunch(val text: String, val spoken: Boolean = false)

class HomeViewModel(application: Application) : AndroidViewModel(application) {
    private val auth = AuthRepository.getInstance(application)
    private val storage = StorageRepository.getInstance(application)
    private val voice = VoiceService(application)
    private var turn: Job? = null
    private var generation = 0L
    private var loadingPhoto: Job? = null
    private val transcript = MutableStateFlow<List<Message>>(emptyList())
    val messages = transcript.asStateFlow()
    private val status = MutableStateFlow(ConversationState.IDLE)
    val conversationState = status.asStateFlow()
    private val notice = MutableStateFlow<String?>(null)
    val errorMessage = notice.asStateFlow()
    private val brainRequest = MutableStateFlow<BrainLaunch?>(null)
    val brain = brainRequest.asStateFlow()
    val image = MutableStateFlow<Bitmap?>(null)
    val draft = MutableStateFlow("")
    private var restore: Job? = null

    private fun active() = auth.currentUser.value?.id == storage.owner && !auth.isDemoExpired

    fun restoreHistory() {
        if (status.value != ConversationState.IDLE || !active()) return
        restore?.cancel()
        restore = viewModelScope.launch {
            try { transcript.value = storage.loadMessages() }
            catch (cancel: CancellationException) { throw cancel }
            catch (_: Exception) { notice.value = "Couldn’t load this conversation." }
        }
    }

    fun handledBrain() { brainRequest.value = null }
    fun dismissError() { notice.value = null }

    fun stop() {
        generation++
        brainRequest.value = null
        loadingPhoto?.cancel()
        turn?.cancel()
        voice.cancelListening()
        voice.stopSpeaking()
        status.value = ConversationState.IDLE
        transcript.value = transcript.value.filterNot { it.isStreaming }
    }

    fun listenWhenResumed(lifecycle: Lifecycle) {
        val id = generation
        viewModelScope.launch {
            withTimeoutOrNull(3000L) {
                lifecycle.withResumed { if (generation == id) listen() }
            }
        }
    }

    fun finishListening() {
        if (status.value != ConversationState.LISTENING) return
        status.value = ConversationState.THINKING
        voice.stopListening()
    }

    fun listen() {
        if (status.value != ConversationState.IDLE || !active()) return
        if (draft.value.isNotBlank() || image.value != null || loadingPhoto?.isActive == true) {
            notice.value = "Send or clear the current draft and photo before talking."
            return
        }
        val id = ++generation
        // Keep Finish hidden until a recognizer can actually receive it.
        status.value = ConversationState.THINKING
        turn = viewModelScope.launch {
            try {
                val options = storage.loadSettings()
                if (id != generation) return@launch
                if (!active()) {
                    status.value = ConversationState.IDLE
                    return@launch
                }
                if (!options.allowNetworkRecognition && !voice.hasOnDeviceRecognition()) {
                    notice.value = "Offline speech is unavailable. Type, or allow Android speech services in Settings."
                    status.value = ConversationState.IDLE
                    return@launch
                }
                status.value = ConversationState.LISTENING
                voice.startListening(options.allowNetworkRecognition) { result ->
                    if (id != generation) return@startListening
                    status.value = ConversationState.IDLE
                    if (active()) {
                        if (result.isNullOrBlank()) notice.value = "I didn’t catch that. You can try again or type."
                        else { draft.value = result; submit(spoken = true) }
                    }
                }
            } catch (cancel: CancellationException) { throw cancel }
            catch (_: Exception) {
                status.value = ConversationState.IDLE
                notice.value = "Couldn’t start listening."
            }
        }
    }

    fun selectPhoto(uri: Uri) {
        if (!active() || status.value != ConversationState.IDLE) return
        loadingPhoto?.cancel()
        loadingPhoto = viewModelScope.launch {
            val app = getApplication<Application>()
            val loaded = withContext(Dispatchers.IO) {
                runCatching {
                    val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    app.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) }
                    require(options.outWidth > 0 && options.outHeight > 0)
                    while (maxOf(options.outWidth, options.outHeight) / options.inSampleSize.coerceAtLeast(1) > 1600)
                        options.inSampleSize = options.inSampleSize.coerceAtLeast(1) * 2
                    options.inJustDecodeBounds = false
                    app.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) }
                }.getOrNull()
            }
            if (!active()) return@launch
            image.value = loaded
            if (loaded == null) notice.value = "I couldn’t open that photo."
        }
    }

    private fun compress(bitmap: Bitmap): ByteArray {
        var current = bitmap
        repeat(6) {
            val bytes = ByteArrayOutputStream()
            check(current.compress(Bitmap.CompressFormat.JPEG, 80, bytes))
            if (bytes.size() <= 300000) return bytes.toByteArray()
            current = Bitmap.createScaledBitmap(current, (current.width * 3 / 4).coerceAtLeast(1),
                (current.height * 3 / 4).coerceAtLeast(1), true)
        }
        throw IllegalArgumentException()
    }

    fun submit() = submit(spoken = false)

    private fun submit(spoken: Boolean) {
        if (!active() || status.value != ConversationState.IDLE) return
        if (loadingPhoto?.isActive == true) {
            notice.value = "Wait for the photo to finish loading."
            return
        }
        val id = ++generation
        val photo = image.value
        val text = draft.value.trim().ifBlank { if (photo != null) "Describe this photo." else return }
        status.value = ConversationState.THINKING
        turn = viewModelScope.launch {
            try {
                val command = BrainCommand.parse(text)
                if (command != null) {
                    if (photo != null) {
                        notice.value = "Remove the photo before using Max Brain."
                        return@launch
                    }
                    // Memory requests and suggestions never enter cloud history or the widget.
                    draft.value = ""
                    brainRequest.value = BrainLaunch(text, spoken)
                    return@launch
                }
                val prefs = storage.loadSettings()
                if (!prefs.cloudConsent) {
                    notice.value = "Enable cloud chat in Settings to send this. You can use Max Brain offline."
                    return@launch
                }
                val bytes = photo?.let { withContext(Dispatchers.Default) { compress(it) } }
                val token = auth.accessToken(storage.owner)
                if (token == null) {
                    notice.value = "Max couldn’t verify cloud access. Your local skills are available."
                    return@launch
                }
                restore?.join()
                if (!active() || !storage.loadSettings().cloudConsent) return@launch
                val prompt = Message(UUID.randomUUID().toString(), "user", text)
                val reply = Message(UUID.randomUUID().toString(), "assistant", "", isStreaming = true)
                val prior = transcript.value.takeLast(248)
                val words = StringBuilder()
                var done = false
                transcript.value = prior + prompt + reply
                draft.value = ""
                image.value = null
                ClaudeService.getInstance().streamMessage(listOf(prompt), bytes, token, true, auth.playHeader(storage.owner)) { chunk ->
                    if (!active() || generation != id) throw CancellationException()
                    when (chunk) {
                        is ClaudeChunk.Text -> {
                            words.append(chunk.text)
                            transcript.value = prior + prompt + reply.copy(content = words.toString())
                        }
                        ClaudeChunk.Reset -> words.clear()
                        ClaudeChunk.Done -> done = true
                        is ClaudeChunk.Error -> notice.value = chunk.message
                    }
                }
                if (!done || words.isBlank()) {
                    transcript.value = prior
                    draft.value = text
                    image.value = photo
                    return@launch
                }
                val answer = words.toString()
                val saved = prior + prompt + reply.copy(content = answer, isStreaming = false)
                storage.saveMessages(saved)
                if (!active()) return@launch
                transcript.value = saved
                if (prefs.voiceEnabled) {
                    status.value = ConversationState.SPEAKING
                    voice.speak(answer, prefs.preferredVoice) { played ->
                        if (!played) notice.value = "Reply ready. No offline voice is available."
                        status.value = ConversationState.IDLE
                    }
                }
            } catch (e: CancellationException) { throw e }
            catch (_: Exception) {
                transcript.value = transcript.value.filterNot { it.isStreaming }
                notice.value = "Couldn’t complete this turn. Try again."
            } finally {
                if (generation == id && status.value == ConversationState.THINKING) status.value = ConversationState.IDLE
            }
        }
    }

    fun newChat() {
        if (!active() || status.value != ConversationState.IDLE) return
        loadingPhoto?.cancel()
        val id = ++generation
        status.value = ConversationState.THINKING
        turn = viewModelScope.launch {
            try {
                restore?.join()
                storage.archiveCurrentChat()
                if (generation != id || !active()) return@launch
                transcript.value = emptyList()
                draft.value = ""
                image.value = null
            } catch (e: CancellationException) { throw e }
            catch (_: Exception) { notice.value = "Couldn’t save your current conversation." }
            finally {
                if (generation == id) status.value = ConversationState.IDLE
            }
        }
    }

    override fun onCleared() {
        stop()
        voice.release()
        super.onCleared()
    }
}
