package com.gindausd.max.services

import android.content.Context
import com.android.billingclient.api.*
import com.gindausd.max.Config
import com.gindausd.max.data.AuthRepository
import java.io.IOException
import java.security.MessageDigest
import java.time.Instant
import java.util.Locale
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.*
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject

/** Never serialize a Play token to DataStore, saved state, a URL or a diagnostic. */
internal class PlayProof private constructor(
    private val owner: String, private val raw: String, private val expiry: Instant
) {
    fun validFor(current: String, now: Instant): Boolean = owner == current && now < expiry

    fun headerFor(current: String, now: Instant): String? =
        if (validFor(current, now)) "play:$raw" else null

    companion object {
        private val tokenPattern = Regex("[A-Za-z0-9._~:+=-]{1,4096}")
        fun validToken(token: String) = tokenPattern.matches(token) && token.any { it.isLetterOrDigit() }

        fun accountId(id: String): String {
            val owner = UUID.fromString(id).toString()
            require(owner == id.lowercase(Locale.ROOT))
            return MessageDigest.getInstance("SHA-256").digest(("max-play-v1:" + owner).toByteArray())
                .joinToString("") { "%02x".format(Locale.ROOT, it.toInt() and 255) }
        }

        fun candidate(owner: String, account: String?, purchased: Boolean, acknowledged: Boolean,
                      products: List<String>, token: String): Boolean =
            purchased && acknowledged && products.size == 1 && products.single().isNotBlank() &&
                validToken(token) && account == accountId(owner)

        fun fromVerified(owner: String, token: String, product: String, json: String, now: Instant): PlayProof {
            require(validToken(token) && product.isNotBlank())
            val response = JSONObject(json)
            require(response.get("active") == true && response.get("productID") == product)
            val expiry = Instant.parse(response.getString("expiresAt"))
            require(expiry > now)
            return PlayProof(owner, token, expiry)
        }
    }
}

internal class PlayRestoreUnavailable : IOException()

/** Restoration only. No purchase, acknowledgement, cancellation or automated Play access. */
internal object PlayRestore {
    private val network = OkHttpClient.Builder().callTimeout(12, TimeUnit.SECONDS)
        .followRedirects(false).followSslRedirects(false).retryOnConnectionFailure(false).build()

    // Never ask Play for purchases until this deployment explicitly advertises restore.
    // The public capability request carries no user, authorization or transaction data.
    internal suspend fun checkedBase(baseUrl: String, client: OkHttpClient = network): HttpUrl =
        withContext(Dispatchers.IO) {
            try {
                val base = requireNotNull(baseUrl.trimEnd('/').toHttpUrlOrNull())
                require(base.isHttps && base.username.isEmpty() && base.password.isEmpty() &&
                    base.query == null && base.fragment == null)
                val request = Request.Builder().url(base.newBuilder().addPathSegment("health").build())
                    .header("Accept", "application/json").header("Cache-Control", "no-store").get().build()
                client.newCall(request).execute().use { response ->
                    require(response.code == 200)
                    val body = checkNotNull(response.body)
                    val type = body.contentType()
                    require(type?.type == "application" && type.subtype == "json")
                    val source = body.source()
                    require(!source.request(16_385L))
                    val flags = Json.parseToJsonElement(source.readUtf8()).jsonObject
                    require(flags["playRestoreConfigured"] == JsonPrimitive(true))
                }
                base
            } catch (cancel: CancellationException) {
                throw cancel
            } catch (_: Exception) {
                throw PlayRestoreUnavailable()
            }
        }

    private suspend fun purchases(app: Context): List<Purchase> = withContext(Dispatchers.Main.immediate) {
        val result = CompletableDeferred<List<Purchase>>()
        val client = BillingClient.newBuilder(app)
            .setListener { _, _ -> /* No purchase UI in this flow. */ }
            .enablePendingPurchases(PendingPurchasesParams.newBuilder().enableOneTimeProducts().build())
            .build()
        try {
            client.startConnection(object : BillingClientStateListener {
                override fun onBillingServiceDisconnected() { result.completeExceptionally(IOException()) }
                override fun onBillingSetupFinished(status: BillingResult) {
                    if (!result.isActive) return
                    if (status.responseCode != BillingClient.BillingResponseCode.OK) {
                        result.completeExceptionally(IOException())
                        return
                    }
                    val request = QueryPurchasesParams.newBuilder()
                        .setProductType(BillingClient.ProductType.SUBS).build()
                    try {
                        client.queryPurchasesAsync(request) { response, owned ->
                            if (response.responseCode == BillingClient.BillingResponseCode.OK) result.complete(owned)
                            else result.completeExceptionally(IOException())
                        }
                    } catch (_: RuntimeException) { result.completeExceptionally(IOException()) }
                }
            })
            withTimeout(12_000) { result.await() }
        } finally {
            result.cancel()
            client.endConnection()
        }
    }

    suspend fun restore(context: Context, auth: AuthRepository, owner: String): Boolean {
        check(context.packageName == "com.gindausd.max")
        check(auth.owner() == owner && auth.currentUser.value?.isDemo == false)
        val base = checkedBase(Config.MAX_API_BASE_URL)
        check(auth.owner() == owner && auth.currentUser.value?.isDemo == false)
        val candidates = purchases(context.applicationContext).filter { item ->
            item.packageName == context.packageName && PlayProof.candidate(owner,
                item.accountIdentifiers?.obfuscatedAccountId,
                item.purchaseState == Purchase.PurchaseState.PURCHASED, item.isAcknowledged,
                item.productsList.map { it.productId }, item.purchaseToken)
        }
        if (candidates.isEmpty()) return false
        val authToken = auth.accessToken(owner) ?: throw IOException()
        for (item in candidates.take(5)) {
            val verified = withContext(Dispatchers.IO) {
                check(auth.owner() == owner && auth.currentUser.value?.isDemo == false)
                val payload = JSONObject().put("signedTransaction", "play:" + item.purchaseToken)
                val request = Request.Builder().url(base.newBuilder().addPathSegments("v1/subscription").build())
                    .header("Authorization", "Bearer $authToken").header("Cache-Control", "no-store")
                    .post(payload.toString().toRequestBody("application/json".toMediaType())).build()
                network.newCall(request).execute().use { response ->
                    if (response.code == 402) return@use null
                    if (response.code != 200) throw IOException()
                    val source = checkNotNull(response.body).source()
                    require(!source.request(16_385L))
                    PlayProof.fromVerified(owner, item.purchaseToken, item.productsList.single().productId,
                        source.readUtf8(), Instant.now())
                }
            }
            if (verified != null) {
                currentCoroutineContext().ensureActive()
                auth.installPlayProof(owner, verified)
                return true
            }
        }
        return false
    }
}
