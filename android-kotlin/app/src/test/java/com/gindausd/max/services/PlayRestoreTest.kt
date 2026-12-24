package com.gindausd.max.services

import com.gindausd.max.Message
import java.time.Instant
import org.junit.Assert.*
import org.junit.Test

class PlayRestoreTest {
    private val user = "abcdef12-1234-4567-abcd-123456789abc"
    private val binding = "9765b20e10f6d04f725c0482ded61ea57c76e8e8691567e5b218a21e0b2bb905"
    private val now = Instant.parse("2026-12-24T00:00:00Z")
    private val token = "abc._-:12+=~"
    private val response = """{"active":true,"productID":"test.one","expiresAt":"2026-12-25T00:00:00Z"}"""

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
