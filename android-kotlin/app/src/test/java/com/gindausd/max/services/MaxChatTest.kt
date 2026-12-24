package com.gindausd.max.services

import com.gindausd.max.Message
import com.gindausd.max.brain.BrainCommand
import com.gindausd.max.brain.BrainStep
import com.gindausd.max.brain.SkillPlan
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

    @Test fun localCommandsAreRefusedAtTheTransportBoundaryEvenWithCloudConsent() {
        for (prompt in listOf(
            "Hey, Max! Can you remember my review day is Tuesday?",
            "Could you recall my review day?", "Change my review day to Thursday",
            "Can you save that I like to walk?", "Run my weekly report", "MAX1-R-O"
        )) {
            val messages = listOf(turns.last().copy(content = prompt))
            assertThrows(IOException::class.java) { request(messages = messages) }
            assertThrows(IOException::class.java) {
                request(messages = messages, jpeg = byteArrayOf(-1, -40, -1, -1, -39))
            }
        }
    }

    @Test fun finishingRecognitionWaitsForOneFinalTranscriptAndCancelDiscardsIt() {
        val output = mutableListOf<String?>()
        val turn = RecognitionTurn { output.add(it) }
        assertFalse(turn.finalizing)
        assertTrue(turn.beginFinal())
        assertTrue(turn.finalizing)
        assertFalse(turn.beginFinal())
        assertTrue(output.isEmpty())
        turn.complete("Remember my review day is Friday")
        turn.complete(null)
        assertFalse(turn.beginFinal())
        assertEquals(listOf("Remember my review day is Friday"), output)

        val cancelled = RecognitionTurn { output.add(it) }
        assertTrue(cancelled.beginFinal())
        cancelled.cancel()
        cancelled.complete("Too late")
        val silent = RecognitionTurn { output.add(it) }
        assertTrue(silent.beginFinal())
        silent.complete(null)
        silent.complete("Also too late")
        assertEquals(listOf("Remember my review day is Friday", null), output)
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

    @Test fun localSpeechOnlyAcknowledgesTheFirstVisibleResultOfAnExplicitVoiceRequest() {
        val commands = listOf(
            BrainCommand.Teach(SkillPlan("Confidential report", listOf(BrainStep.OPEN)), false) to BrainCue.TEACH,
            BrainCommand.Recap() to BrainCue.RECAP,
            BrainCommand.Remind("Confidential reminder", 60000) to BrainCue.REMINDER,
            BrainCommand.Fact("Review date", "Confidential value") to BrainCue.FACT,
            BrainCommand.Recall("Confidential key") to BrainCue.RECALL,
            BrainCommand.Perform("Confidential report") to BrainCue.REPORT
        )
        for ((command, page) in commands) {
            assertEquals(null, BrainCueGate(false, command).arrive(page))
            val gate = BrainCueGate(true, command)
            assertEquals(page, gate.arrive(page))
            assertFalse(page.phrase!!.contains("Confidential"))
            assertEquals(null, gate.arrive(page))
            val dismissed = BrainCueGate(true, command)
            dismissed.cancel()
            assertEquals(null, dismissed.arrive(page))
        }
    }

    @Test fun localSpeechRejectsInvalidOrUnfinishedActionsAndDistinguishesMissingFacts() {
        val run = BrainCommand.Perform("Weekly report")
        val gate = BrainCueGate(true, run)
        assertEquals(null, gate.arrive(BrainCue.WAITING))
        assertEquals(BrainCue.REPORT, gate.arrive(BrainCue.REPORT))
        val failure = BrainCueGate(true, run)
        assertEquals(null, failure.arrive(null))
        assertEquals(null, failure.arrive(BrainCue.REPORT))
        val missing = BrainCueGate(true, BrainCommand.Recall("Unknown fact"))
        assertEquals(BrainCue.MISSING, missing.arrive(BrainCue.MISSING))
        assertEquals(null, missing.arrive(BrainCue.RECALL))
        assertEquals(null, BrainCueGate(true, BrainCommand.Clarify).arrive(BrainCue.FACT))
        assertEquals(null, BrainCueGate(true, BrainCommand.ListSkills).arrive(BrainCue.REPORT))
        assertEquals(null, BrainCueGate(true, null).arrive(BrainCue.REPORT))
    }
}
