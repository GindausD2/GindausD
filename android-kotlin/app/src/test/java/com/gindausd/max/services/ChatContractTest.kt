package com.gindausd.max.services

import com.gindausd.max.Message
import java.io.File
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.runBlocking
import okio.Buffer
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Feed an actual Android request to the Max Edge handler, then read its actual stream back. */
class ChatContractTest {
    @Test fun roundTripThroughServerWithSyntheticProviders() = runBlocking<Unit> {
        val req = MaxChatProtocol.request("https://max.invalid/functions/v1/max-api",
            listOf(Message("prev","user","SYNTHETIC_PRIVATE_HISTORY"), Message("cur","user","Test Max voice")),
            null, "synthetic-session", true)
        val headers = JSONObject()
        req.headers.forEach { (name, value) -> headers.put(name, value) }
        headers.put("Content-Type", req.body!!.contentType().toString())
        val body = Buffer().also { req.body!!.writeTo(it) }.readUtf8()
        val envelope = JSONObject().put("url", req.url.toString()).put("method", req.method)
            .put("headers",headers).put("body",body)
        val fixture = File("../scripts/chat-contract.mjs").canonicalFile
        val child = ProcessBuilder("node",fixture.path).redirectError(ProcessBuilder.Redirect.INHERIT).start()
        try {
            child.outputStream.bufferedWriter().use { it.write(envelope.toString()) }
            assertTrue(child.waitFor(20,TimeUnit.SECONDS))
            assertEquals(0,child.exitValue())
            val stream = Buffer().write(child.inputStream.use { it.readBytes() })
            val answer = StringBuilder()
            MaxChatProtocol.read(stream) { answer.append(it) }
            assertEquals("Hello from Max ☀️",answer.toString())
        } finally { child.destroyForcibly() }
    }
}
