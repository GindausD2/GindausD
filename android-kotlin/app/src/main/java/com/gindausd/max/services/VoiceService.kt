package com.gindausd.max.services

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import androidx.annotation.MainThread
import com.gindausd.max.brain.BrainCommand
import java.util.Locale

/** Fixed phrases only. A local note, name, title, task or result is never sent to speech. */
enum class BrainCue(val phrase: String?) {
    TEACH("Review the steps to save this skill."),
    RECAP("Your task recap is ready."),
    REMINDER("Review the reminder to save it."),
    FACT("Review this fact before saving it."),
    RECALL("I found a matching fact. You can read it on screen."),
    MISSING("I couldn't find a matching fact."),
    REPORT("Your result is ready."),
    WAITING(null)
}

/** Consume the first matching visible destination once, even if the screen recomposes. */
internal class BrainCueGate(spoken: Boolean, command: BrainCommand?) {
    private var expected: BrainCue? = if (!spoken) null else when (command) {
        is BrainCommand.Teach -> BrainCue.TEACH
        is BrainCommand.Recap -> BrainCue.RECAP
        is BrainCommand.Remind -> BrainCue.REMINDER
        is BrainCommand.Fact -> BrainCue.FACT
        is BrainCommand.Recall -> BrainCue.RECALL
        is BrainCommand.Perform -> BrainCue.REPORT
        else -> null
    }

    fun cancel() { expected = null }

    fun arrive(page: BrainCue?): BrainCue? {
        val wanted = expected ?: return null
        // Opening the run form is not proof that preparation succeeded.
        if (wanted == BrainCue.REPORT && page == BrainCue.WAITING) return null
        cancel()
        return page?.takeIf { it == wanted || (wanted == BrainCue.RECALL && it == BrainCue.MISSING) }
    }
}

/** The first deadline requests a final transcript. Only the second expires it.
 * A manual finish or Android's end-of-speech event may get there first.
 */
internal class RecognitionTurn(private var result: ((String?) -> Unit)?) {
    var finalizing = false
        private set

    fun beginFinal(): Boolean {
        if (result == null || finalizing) return false
        finalizing = true
        return true
    }

    fun complete(text: String?) {
        val deliver = result
        result = null
        deliver?.invoke(text)
    }

    fun cancel() { result = null }
}

/** One foreground turn at a time. A stopped turn can never finish a newer one. */
@MainThread
class VoiceService(private val context: Context) {
    private val main = Handler(Looper.getMainLooper())
    private var recognizer: SpeechRecognizer? = null
    private var capture: RecognitionTurn? = null
    private val listenTimeout = Runnable {
        if (capture?.finalizing == true) finishListening(null) else stopListening()
    }
    private var released = false

    fun hasOnDeviceRecognition(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            runCatching { SpeechRecognizer.isOnDeviceRecognitionAvailable(context) }.getOrDefault(false)

    fun startListening(allowNetwork: Boolean = false, onResult: (String?) -> Unit) {
        cancelListening()
        stopSpeaking()
        if (released || context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            onResult(null)
            return
        }
        capture = RecognitionTurn(onResult)
        try {
            // EXTRA_PREFER_OFFLINE alone is a hint. Never use the default provider without consent.
            val local = hasOnDeviceRecognition()
            val session = when {
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && local ->
                    SpeechRecognizer.createOnDeviceSpeechRecognizer(context)
                allowNetwork && SpeechRecognizer.isRecognitionAvailable(context) ->
                    SpeechRecognizer.createSpeechRecognizer(context)
                else -> {
                    finishListening(null)
                    return
                }
            }
            recognizer = session
            session.setRecognitionListener(object : RecognitionListener {
                override fun onReadyForSpeech(params: Bundle?) {}
                override fun onBeginningOfSpeech() {}
                override fun onRmsChanged(rmsdB: Float) {}
                override fun onBufferReceived(buffer: ByteArray?) {}
                override fun onPartialResults(partialResults: Bundle?) {}
                override fun onEvent(eventType: Int, params: Bundle?) {}
                override fun onEndOfSpeech() {
                    if (session === recognizer) waitForFinalResult()
                }
                override fun onResults(results: Bundle?) {
                    if (session !== recognizer) return
                    val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        ?.firstOrNull()?.trim()?.takeIf { it.isNotEmpty() }
                    finishListening(text)
                }
                override fun onError(error: Int) {
                    if (session === recognizer) finishListening(null)
                }
            })
            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.getDefault().toLanguageTag())
                putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, local)
                putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, false)
                putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            }
            main.postDelayed(listenTimeout, 45_000)
            session.startListening(intent)
        } catch (_: RuntimeException) {
            finishListening(null)
        }
    }

    // Tapping finish asks for the final transcription. Destroying the recognizer
    // at this point would discard the user's words before onResults arrives.
    fun stopListening() {
        val session = recognizer ?: return
        if (!waitForFinalResult()) return
        try {
            session.stopListening()
        } catch (_: RuntimeException) {
            finishListening(null)
        }
    }

    private fun waitForFinalResult(): Boolean {
        if (capture?.beginFinal() != true) return false
        main.removeCallbacks(listenTimeout)
        main.postDelayed(listenTimeout, 8_000)
        return true
    }

    fun cancelListening() {
        capture?.cancel()
        finishListening(null)
    }

    private fun finishListening(text: String?) {
        val turn = capture
        val session = recognizer
        capture = null
        recognizer = null
        main.removeCallbacks(listenTimeout)
        if (session != null) {
            if (text == null) runCatching { session.cancel() }
            runCatching { session.destroy() }
        }
        turn?.complete(text)
    }

    private var engine: TextToSpeech? = null
    private var ready = false
    private var serial = 0L
    private var utterance: String? = null
    private var completion: ((Boolean) -> Unit)? = null
    private var preference = ""
    private val pending = ArrayDeque<String>()
    private val playbackTimeout = Runnable { finishSpeaking(false) }
    val isSpeaking: Boolean get() = completion != null

    // Android delivers these callbacks from worker threads. All state changes
    // happen on the main thread and are bound to one exact utterance ID.
    private val progress = object : UtteranceProgressListener() {
        override fun onStart(utteranceId: String?) {}
        override fun onDone(utteranceId: String?) = completed(utteranceId, true)
        @Deprecated("Android legacy TTS callback")
        override fun onError(utteranceId: String?) = completed(utteranceId, false)
        override fun onError(utteranceId: String?, errorCode: Int) = completed(utteranceId, false)
        override fun onStop(utteranceId: String?, interrupted: Boolean) = completed(utteranceId, false)
    }

    private fun completed(id: String?, success: Boolean) {
        main.post {
            if (id == null || id != utterance) return@post
            utterance = null
            if (success && pending.isNotEmpty()) playNext() else finishSpeaking(success)
        }
    }

    init {
        try {
            engine = TextToSpeech(context) { status ->
                main.post {
                    if (released) return@post
                    ready = status == TextToSpeech.SUCCESS && runCatching {
                        engine?.setOnUtteranceProgressListener(progress) == TextToSpeech.SUCCESS
                    }.getOrDefault(false)
                    if (!ready) {
                        runCatching { engine?.shutdown() }
                        engine = null
                        finishSpeaking(false)
                    } else if (isSpeaking) playNext()
                }
            }
        } catch (_: RuntimeException) {
            engine = null
        }
    }

    fun speak(text: String, voice: String = "female", onFinished: (Boolean) -> Unit = {}) {
        stopSpeaking()
        cancelListening()
        if (released || engine == null || text.isBlank() || text.length > 24_000) {
            onFinished(false)
            return
        }
        preference = voice
        pending.addAll(speechParts(text, TextToSpeech.getMaxSpeechInputLength().coerceIn(2, 1_500)))
        completion = onFinished
        if (ready) playNext() else main.postDelayed(playbackTimeout, 6_000)
    }

    private fun playNext() {
        main.removeCallbacks(playbackTimeout)
        val tts = engine ?: return finishSpeaking(false)
        try {
            val locale = Locale.getDefault()
            val chosen = tts.voices.orEmpty()
                .filter { !it.isNetworkConnectionRequired &&
                    TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in it.features.orEmpty() &&
                    (it.locale.language == locale.language || it.locale.language == "en") }
                .maxByOrNull { voice ->
                    val name = voice.name.lowercase(Locale.ROOT)
                    val matches = if (preference == "male") "male" in name && "female" !in name else "female" in name
                    (if (voice.locale == locale) 4 else if (voice.locale.language == locale.language) 2 else 0) +
                        (if (matches) 1 else 0)
                } ?: return finishSpeaking(false)
            if (tts.setVoice(chosen) != TextToSpeech.SUCCESS || tts.voice?.isNetworkConnectionRequired != false) {
                return finishSpeaking(false)
            }
            val id = "max-" + (++serial)
            utterance = id
            val part = pending.removeFirst()
            main.postDelayed(playbackTimeout, 15_000L + 150L * part.length)
            if (tts.speak(part, TextToSpeech.QUEUE_FLUSH, null, id) != TextToSpeech.SUCCESS) {
                finishSpeaking(false)
            }
        } catch (_: RuntimeException) {
            finishSpeaking(false)
        }
    }

    fun stopSpeaking() {
        completion = null
        finishSpeaking(false)
    }

    private fun finishSpeaking(success: Boolean) {
        val deliver = completion
        val active = utterance != null
        completion = null
        utterance = null
        pending.clear()
        main.removeCallbacks(playbackTimeout)
        if (!success && active) runCatching { engine?.stop() }
        deliver?.invoke(success)
    }

    fun release() {
        released = true
        cancelListening()
        stopSpeaking()
        runCatching { engine?.shutdown() }
        engine = null
    }
}

/** Prefer a word boundary, and keep a two-unit Unicode code point together. */
internal fun speechParts(text: String, limit: Int): List<String> {
    require(limit >= 2)
    val parts = mutableListOf<String>()
    var offset = 0
    while (offset < text.length) {
        var end = minOf(offset + limit, text.length)
        if (end < text.length) {
            if (text[end - 1].isHighSurrogate()) end--
            val boundary = text.substring(offset, end).indexOfLast { it.isWhitespace() }
            if (boundary >= limit / 2) end = offset + boundary + 1
        }
        parts.add(text.substring(offset, end))
        offset = end
    }
    return parts
}
