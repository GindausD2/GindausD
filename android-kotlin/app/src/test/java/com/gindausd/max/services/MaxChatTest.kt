package com.gindausd.max.services

import com.gindausd.max.Message
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import okio.Buffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException

class MaxChatTest {
    private val endpoint = "https://example.test/functions/v1/max-api/"
    private val turns = listOf(
        Message("one", "user", "Private fact"),
        Message("two", "assistant", "Private result"),
        Message("three", "user", "What is this?")
    )

    private fun request(
        base: String = endpoint,
        messages: List<Message> = turns,
        jpeg: ByteArray? = null,
        consent: Boolean = true,
        token: String? = "test-session"
    ) = MaxChatProtocol.request(base, messages, jpeg, token, consent)

    @Test fun sendsOnlyTheLatestTurnToTheAuthenticatedMaxEndpoint() {
        val request = request()
        assertEquals(endpoint + "v1/messages", request.url.toString())
        assertEquals("Bearer test-session", request.header("Authorization"))
        assertEquals("1", request.header("X-Max-OpenAI-Consent"))
        val bytes = Buffer()
        request.body!!.writeTo(bytes)
        val body = bytes.readUtf8()
        assertFalse(body.contains("Private"))
        assertFalse(body.contains("test-session"))
        val payload = Json.parseToJsonElement(body).jsonObject
        assertTrue(payload.getValue("tools").jsonArray.isEmpty())
        assertFalse(payload.containsKey("model"))
        val sent = payload.getValue("messages").jsonArray.single().jsonObject
        assertEquals("What is this?", sent.getValue("content").jsonPrimitive.content)
    }

    @Test fun blocksUnsignedUnapprovedAndInsecureRequestsBeforeNetworkUse() {
        assertThrows(IOException::class.java) { request(consent = false) }
        assertThrows(IOException::class.java) { request(token = "") }
        assertThrows(IOException::class.java) { request(token = null) }
        assertThrows(IOException::class.java) { request(token = "x\ninjected") }
        assertThrows(IOException::class.java) { request(base = "http://example.test") }
        assertThrows(IOException::class.java) { request(base = "https://user@example.test") }
        assertThrows(IOException::class.java) { request(messages = turns.dropLast(1)) }
        assertThrows(IOException::class.java) { request(messages = listOf(turns.last().copy(isStreaming = true))) }
        assertThrows(IOException::class.java) { request(messages = listOf(turns.last().copy(content = "x".repeat(24001)))) }
    }

    @Test fun jpegBoundAndEnvelopeMatchTheMaxServer() {
        val jpeg = byteArrayOf(-1, -40, -1, -1, -39)
        val bytes = Buffer()
        request(jpeg = jpeg).body!!.writeTo(bytes)
        val json = bytes.readUtf8()
        assertTrue(json.contains("image/jpeg"))
        assertTrue(json.contains("What is this?"))
        assertThrows(IOException::class.java) { request(jpeg = byteArrayOf(1, 2)) }
        assertThrows(IOException::class.java) { request(jpeg = jpeg + ByteArray(300000) + jpeg) }
    }

    private fun event(name: String, fields: String = "") =
        "event: " + name + "\ndata: {\"type\":\"" + name + "\"" + fields + "}\n\n"

    private val text = event("content_block_delta",
        ""","index":0,"delta":{"type":"text_delta","text":"Lagos ☀️ — café"}""")
    private val end = event("message_delta", ""","delta":{"stop_reason":"end_turn"}""")
    private val stop = event("message_stop")

    private fun parse(source: Buffer): String = runBlocking {
        val output = StringBuilder()
        MaxChatProtocol.read(source) { output.append(it) }
        output.toString()
    }

    @Test fun acceptsUtf8AndRequiresTheCompleteResponse() {
        val raw = text + end + stop
        assertEquals("Lagos ☀️ — café", parse(Buffer().writeUtf8(raw)))
        assertEquals("Lagos ☀️ — café", parse(Buffer().writeUtf8(raw.replace("\n", "\r\n"))))
        val badFrames = listOf(
            text, text + end, text + stop, end + stop, text + end + end + stop, raw + text,
            text + event("error"), text + event("content_block_start") + end + stop,
            text + end.replace("end_turn", "tool_use") + stop,
            text.replace("text_delta", "input_json_delta") + end + stop,
            text.replace("Lagos", "x".repeat(24001)) + end + stop,
            text.replace("Lagos", "x".repeat(131073)) + end + stop
        )
        for (frame in badFrames) {
            assertThrows(Exception::class.java) { parse(Buffer().writeUtf8(frame)) }
        }
        val invalid = Buffer().writeUtf8("event: ").writeByte(0xff).writeUtf8("\n")
        assertThrows(Exception::class.java) { parse(invalid) }
    }

    @Test fun longPlaybackKeepsEveryWordAndNeverBisectsEmoji() {
        val text = "I made a list. " + "1234567🌤".repeat(12) + " End."
        val parts = speechParts(text, 8)
        assertEquals(text, parts.joinToString(""))
        assertTrue(parts.all { it.length in 1..8 && !it.first().isLowSurrogate() && !it.last().isHighSurrogate() })
    }
}
