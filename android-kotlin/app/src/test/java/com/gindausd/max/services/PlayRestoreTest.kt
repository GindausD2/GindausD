package com.gindausd.max.services

import com.gindausd.max.Message
import java.time.Instant
import kotlinx.coroutines.runBlocking
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

class PlayRestoreTest {
    private val user = "abcdef12-1234-4567-abcd-123456789abc"
    private val binding = "9765b20e10f6d04f725c0482ded61ea57c76e8e8691567e5b218a21e0b2bb905"
    private val now = Instant.parse("2026-12-24T00:00:00Z")
    private val token = "abc._-:12+=~"
    private val response = """{"active":true,"productID":"test.one","expiresAt":"2026-12-25T00:00:00Z"}"""

    private val endpoint = "https://example.invalid/functions/v1/max-api"
    private val ready = """{"service":"max","playRestoreConfigured":true}"""

    private fun preflight(body: String, status: Int = 200, type: String = "application/json",
                          baseUrl: String = "$endpoint/") = runBlocking {
        val client = OkHttpClient.Builder().addInterceptor { chain ->
            val request = chain.request()
            assertEquals("$endpoint/health", request.url.toString())
            assertEquals("GET", request.method)
            assertNull(request.body)
            assertEquals(setOf("Accept", "Cache-Control"), request.headers.names())
            assertEquals("no-store", request.header("Cache-Control"))
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(status).message("test")
                .body(body.toResponseBody(type.toMediaType())).build()
        }.build()
        PlayRestore.checkedBase(baseUrl, client)
    }

    @Test fun onlyExplicitPlaySupportEnablesRestore() {
        assertEquals(endpoint, preflight(ready, type = "application/json; charset=utf-8").toString())
        for (body in listOf(
            """{"playRestoreConfigured":false}""", """{"status":"running","authConfigured":true}""",
            """{"playRestoreConfigured":"true"}""", """{"playRestoreConfigured":1}""",
            """{"playRestoreConfigured":null}""", """{"playRestoreConfigured":{}}""",
            """{"nested":{"playRestoreConfigured":true}}""", "[]", "true", "{", "", ready + "extra"
        )) assertThrows(body, PlayRestoreUnavailable::class.java) { preflight(body) }
    }

    @Test fun preflightFailsClosedBeforePurchaseAccess() {
        for (status in listOf(204, 302, 403, 500))
            assertThrows(PlayRestoreUnavailable::class.java) { preflight(ready, status) }
        assertThrows(PlayRestoreUnavailable::class.java) { preflight(ready, type = "text/html") }
        assertThrows(PlayRestoreUnavailable::class.java) { preflight(ready + " ".repeat(16_384)) }
        for (base in listOf("", "http://example.invalid", "https://user@example.invalid", "$endpoint?query", "$endpoint#hash"))
            assertThrows(PlayRestoreUnavailable::class.java) { preflight(ready, baseUrl = base) }
    }

    @Test fun purchaseMustBeSettledAndBoundToThisUser() {
        assertEquals(binding, PlayProof.accountId(user.uppercase()))
        fun match(account: String? = binding, paid: Boolean = true, ack: Boolean = true,
                  products: List<String> = listOf("test.one"), raw: String = token) =
            PlayProof.candidate(user, account, paid, ack, products, raw)
        assertTrue(match())
        assertFalse(match(null))
        assertFalse(match("another"))
        assertFalse(match(ack = false))
        assertFalse(match(paid = false))
        assertFalse(match(products = listOf("test.one", "another")))
        for (bad in listOf("", " ", "\n", "../foo", "abc\r\nx-test:", "---", "x".repeat(4097))) {
            assertFalse(match(raw = bad))
        }
    }

    @Test fun receiptMismatchExpiryAndWrongAccountAreRejected() {
        val verified = PlayProof.fromVerified(user, token, "test.one", response, now)
        assertEquals("play:$token", verified.headerFor(user, now))
        assertNull(verified.headerFor("someone", now))
        assertNull(verified.headerFor(user, now.plusSeconds(86400)))
        assertFalse(verified.toString().contains(token))
        for (bad in listOf(response.replace("true","false"),response.replace("true","\"true\""),
            response.replace("test.one","test.two"),response.replace("2026","2025"))) {
            assertThrows(IllegalArgumentException::class.java) {
                PlayProof.fromVerified(user, token, "test.one", bad, now)
            }
        }
    }

    @Test fun proofIsExcludedFromPromptAndNeverBypassesConsent() {
        val messages = listOf(Message("1","user","Hello"))
        fun request(consent: Boolean, proof: String?) =
            MaxChatProtocol.request("https://example.invalid",messages,null,"jwt",consent,proof)
        assertNull(request(true,null).header("X-Max-Transaction"))
        val req = request(true,"play:$token")
        assertEquals("play:$token", req.header("X-Max-Transaction"))
        val body = okio.Buffer().also { req.body!!.writeTo(it) }.readUtf8()
        assertFalse(body.contains(token))
        assertFalse(req.url.toString().contains(token))
        assertThrows(java.io.IOException::class.java) { request(false,"play:$token") }
        assertThrows(IllegalArgumentException::class.java) { request(true,"bad") }
    }
}
