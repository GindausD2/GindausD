package com.gindausd.max.services

import com.gindausd.max.Config
import com.gindausd.max.Message
import com.gindausd.max.brain.BrainCommand
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.addJsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okio.BufferedSource
import java.io.IOException
import java.nio.ByteBuffer
import java.util.Base64
import java.util.concurrent.TimeUnit

sealed class ClaudeChunk {
    data class Text(val text: String) : ClaudeChunk()
    object Reset : ClaudeChunk()
    object Done : ClaudeChunk()
    data class Error(val message: String) : ClaudeChunk()
}

private class ChatFailure(val notice: String) : IOException()

/** Native Max transport. Model selection, access checks and quotas belong to the Max server. */
internal object MaxChatProtocol {
    private const val MAX_LINE = 131072L
    private const val MAX_BYTES = 1048576L
    private const val MAX_TEXT = 24000

    fun request(
        baseUrl: String,
        messages: List<Message>,
        image: ByteArray?,
        token: String?,
        consent: Boolean,
        playHeader: String? = null
    ): Request {
        if (!consent) throw ChatFailure("Review cloud AI privacy in Max settings first.")
        if (token.isNullOrBlank() || token.any { it.code !in 33..126 }) {
            throw ChatFailure("Sign in to Max to use cloud chat.")
        }
        val url = baseUrl.trimEnd('/').toHttpUrlOrNull()
        if (url == null || !url.isHttps || url.username.isNotEmpty() || url.password.isNotEmpty() ||
            url.query != null || url.fragment != null) {
            throw ChatFailure("Cloud chat is unavailable in this build.")
        }

        // Take only this request. Earlier turns can contain private local recall or task results.
        val turn = messages.lastOrNull()
        if (turn == null || turn.role != "user" || turn.isStreaming ||
            (turn.content.isBlank() && image == null) || turn.content.length > MAX_TEXT) {
            throw ChatFailure("Send a short message or choose a photo.")
        }
        // The home screen handles these locally. Enforce the boundary for alternate callers too.
        if (BrainCommand.parse(turn.content) != null) {
            throw ChatFailure("Open Max Brain to review this request on your device.")
        }
        if (image != null && (image.size !in 5..300000 ||
                    image[0] != 0xFF.toByte() || image[1] != 0xD8.toByte() || image[2] != 0xFF.toByte() ||
                    image[image.size - 2] != 0xFF.toByte() || image.last() != 0xD9.toByte())) {
            throw ChatFailure("Choose a smaller JPEG photo.")
        }
        val body = buildJsonObject {
            put("stream", true)
            put("context", "Give a concise spoken answer. No device actions or stored memories are available in this chat. Never claim an action was taken.")
            putJsonArray("tools") {}
            putJsonArray("messages") {
                addJsonObject {
                    put("role", "user")
                    if (image == null) put("content", turn.content)
                    else putJsonArray("content") {
                        addJsonObject {
                            put("type", "image")
                            putJsonObject("source") {
                                put("type", "base64")
                                put("media_type", "image/jpeg")
                                put("data", Base64.getEncoder().encodeToString(image))
                            }
                        }
                        addJsonObject {
                            put("type", "text")
                            put("text", turn.content.ifBlank { "Describe this photo." })
                        }
                    }
                }
            }
        }
        return Request.Builder()
            .url(url.newBuilder().addPathSegments("v1/messages").build())
            .header("Authorization", "Bearer " + token)
            .apply {
                if (playHeader != null) {
                    require(playHeader.startsWith("play:") && PlayProof.validToken(playHeader.substring(5)))
                    header("X-Max-Transaction", playHeader)
                }
            }
            .header("X-Max-OpenAI-Consent", "1")
            .header("Accept", "text/event-stream")
            .header("Cache-Control", "no-store")
            .post(body.toString().toRequestBody("application/json".toMediaType()))
            .build()
    }

    /** Accept only the Max server's bounded text frames, followed by end_turn and message_stop. */
    suspend fun read(source: BufferedSource, onText: suspend (String) -> Unit) {
        var bytes = 0L
        var length = 0
        var hasText = false
        var ended = false
        val decoder = Charsets.UTF_8.newDecoder()
        fun line(): String {
            val size = source.indexOf(10.toByte(), 0L, MAX_LINE + 1)
            require(size >= 0)
            bytes += size + 1
            require(bytes <= MAX_BYTES)
            val value = decoder.decode(ByteBuffer.wrap(source.readByteArray(size))).toString()
            source.skip(1)
            return value.removeSuffix("\r")
        }
        while (!source.exhausted()) {
            currentCoroutineContext().ensureActive()
            val event = line()
            if (event.isEmpty() || event.startsWith(":")) continue
            require(event.startsWith("event:"))
            val name = event.substringAfter(':').trim()
            val data = line()
            require(data.startsWith("data:") && line().isEmpty())
            val obj = Json.parseToJsonElement(data.substringAfter(':')).jsonObject
            require(obj["type"] == JsonPrimitive(name) && !obj.containsKey("error"))
            when (name) {
                "content_block_delta" -> {
                    require(!ended && obj["index"] == JsonPrimitive(0))
                    val delta = obj.getValue("delta").jsonObject
                    require(delta["type"] == JsonPrimitive("text_delta"))
                    val text = delta["text"] as? JsonPrimitive
                    require(text != null && text.isString)
                    length += text.content.length
                    require(length <= MAX_TEXT)
                    hasText = hasText || text.content.isNotBlank()
                    if (text.content.isNotEmpty()) onText(text.content)
                }
                "message_delta" -> {
                    require(!ended && hasText)
                    require(obj.getValue("delta").jsonObject["stop_reason"] == JsonPrimitive("end_turn"))
                    ended = true
                }
                "message_stop" -> {
                    require(ended && source.exhausted())
                    return
                }
                // Never interpret tool frames, malformed responses or error bodies as user-facing text.
                else -> throw IOException()
            }
        }
        throw IOException()
    }
}

class ClaudeService private constructor() {
    private val client = OkHttpClient.Builder()
        .connectTimeout(12, TimeUnit.SECONDS)
        .readTimeout(35, TimeUnit.SECONDS)
        .callTimeout(50, TimeUnit.SECONDS)
        .followRedirects(false)
        .followSslRedirects(false)
        .retryOnConnectionFailure(false)
        .build()

    suspend fun streamMessage(
        messages: List<Message>,
        imageData: ByteArray?,
        accessToken: String?,
        consent: Boolean,
        playHeader: String? = null,
        onChunk: (ClaudeChunk) -> Unit
    ): Unit = withContext(Dispatchers.Main.immediate) {
        try {
            val request = withContext(Dispatchers.Default) {
                MaxChatProtocol.request(Config.MAX_API_BASE_URL, messages, imageData, accessToken, consent, playHeader)
            }
            val call = client.newCall(request)
            coroutineScope {
                // Cancel the socket immediately when the caller stops a turn or the account changes.
                val stream = async(Dispatchers.IO) {
                    call.execute().use { response ->
                        if (response.code != 200) throw ChatFailure(when (response.code) {
                            401 -> "Sign in to Max again."
                            402 -> "Max needs a verified trial or subscription for cloud chat."
                            403 -> "Review your cloud AI permissions in Max."
                            413 -> "Try a shorter message or a smaller photo."
                            429 -> "Max reached a request limit. Try again later."
                            else -> "Max can't reply right now. Try again later."
                        })
                        val body = response.body ?: throw IOException()
                        val type = body.contentType()
                        require(type?.type == "text" && type.subtype == "event-stream")
                        MaxChatProtocol.read(body.source()) { part ->
                            withContext(Dispatchers.Main.immediate) { onChunk(ClaudeChunk.Text(part)) }
                        }
                    }
                }
                try {
                    stream.await()
                } finally {
                    if (!stream.isCompleted) call.cancel()
                }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            currentCoroutineContext().ensureActive()
            onChunk(ClaudeChunk.Reset)
            val notice = (failure as? ChatFailure)?.notice ?: "Max couldn't finish this reply. Try again."
            onChunk(ClaudeChunk.Error(notice))
            return@withContext
        }
        currentCoroutineContext().ensureActive()
        onChunk(ClaudeChunk.Done)
    }

    companion object {
        private val shared by lazy { ClaudeService() }
        fun getInstance(): ClaudeService = shared
    }
}
