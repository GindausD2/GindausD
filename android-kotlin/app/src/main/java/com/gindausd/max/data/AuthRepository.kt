package com.gindausd.max.data

import android.content.Context
import androidx.core.app.NotificationManagerCompat
import androidx.work.WorkManager
import com.gindausd.max.AuthUser
import com.gindausd.max.Config
import com.gindausd.max.services.BriefingService
import com.gindausd.max.services.PlayProof
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject
import java.util.UUID
import java.util.concurrent.TimeUnit

@Serializable
internal data class Session(
    val profile: AuthUser, val started: Long, val serverId: String? = null,
    val access: String = "", val refresh: String = "", val expires: Long = 0
)

class AuthRepository private constructor(private val context: android.app.Application) {
    private val vault = context.getSharedPreferences("max_session_v2", Context.MODE_PRIVATE)
    private val client = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
        .callTimeout(20, TimeUnit.SECONDS).build()
    private val mutex = Mutex()
    private val user = MutableStateFlow<AuthUser?>(null)
    val currentUser = user.asStateFlow()
    @Volatile private var playProof: PlayProof? = null

    internal suspend fun installPlayProof(expected: String, value: PlayProof) = mutex.withLock {
        check(owner() == expected && user.value?.isDemo == false)
        check(value.validFor(expected, java.time.Instant.now()))
        playProof = value
    }

    internal fun hasPlayProof(expected: String): Boolean =
        user.value?.id == expected && user.value?.isDemo == false &&
            playProof?.validFor(expected, java.time.Instant.now()) == true

    internal fun playHeader(expected: String): String? =
        if (user.value?.id == expected && user.value?.isDemo == false)
            playProof?.headerFor(expected, java.time.Instant.now()) else null

    internal fun forgetPlayProof() { playProof = null }

    @Volatile private var active: Session? = null
    val demoStartDate: Long get() = active?.started ?: 0
    val isDemoExpired: Boolean get() = active?.let { it.profile.isDemo == true &&
        (System.currentTimeMillis() - it.started) !in 0 until TRIAL } == true
    val demoTrialDaysRemaining: Int get() = if (user.value?.isDemo == true)
        ((TRIAL - (System.currentTimeMillis() - demoStartDate)).coerceIn(0L, TRIAL) + DAY - 1).div(DAY).toInt() else 0

    // A fresh demo has a random, local identity. Never adopt the earlier stub's
    // unverified email or claim old, unscoped personal data as this user's.
    private val loaded = CoroutineScope(SupervisorJob() + Dispatchers.IO).async {
        val raw = vault.getString("active", null)
        if (raw != null) {
            val stored = runCatching {
                Json.decodeFromString<Session>(PrivateStore.open("auth", "session", raw))
            }.getOrNull()
            if (stored != null && stored.profile.id.isNotBlank()) {
                active = stored
                if (!isDemoExpired) user.value = stored.profile
            }
        }
    }
    suspend fun awaitReady() { loaded.await() }

    fun owner(): String {
        val profile = checkNotNull(currentUser.value)
        check(active?.profile?.id == profile.id && !isDemoExpired)
        return profile.id
    }

    private fun save(next: Session) {
        val encoded = PrivateStore.seal("auth", "session", Json.encodeToString(next))
        val edit = vault.edit().putString("active", encoded)
        if (next.profile.isDemo == true) edit.putLong("first_trial", next.started)
        check(edit.commit())
        if (active?.profile?.id != next.profile.id) {
            playProof = null
            com.gindausd.max.AppEvents.request.value = null
            com.gindausd.max.AppEvents.listen.value = null
        }
        active = next
        user.value = next.profile
    }

    suspend fun startDemo() = withContext(Dispatchers.IO) {
        awaitReady()
        mutex.withLock {
            check(user.value == null)
            val now = System.currentTimeMillis()
            val start = vault.getLong("first_trial", now)
            check(now - start in 0 until TRIAL) { "Your three-day preview has ended." }
            save(Session(AuthUser(UUID.randomUUID().toString(), name = "Guest", isDemo = true), start))
        }
    }

    private fun exchange(route: String, input: JSONObject, guest: Boolean, expected: String? = null): Session {
        val url = Config.SUPABASE_URL.trimEnd('/')
        require(url.startsWith("https://") && Config.SUPABASE_ANON_KEY.startsWith("sb_publishable_"))
        val request = Request.Builder().url("$url/auth/v1/$route")
            .header("apikey", Config.SUPABASE_ANON_KEY)
            .post(input.toString().toRequestBody("application/json".toMediaType())).build()
        val result = client.newCall(request).execute().use {
            check(it.isSuccessful)
            JSONObject(it.body!!.string())
        }
        val u = result.getJSONObject("user")
        val id = UUID.fromString(u.getString("id")).toString()
        require(u.getBoolean("is_anonymous") == guest && (expected == null || id == expected))
        val access = result.getString("access_token")
        val refresh = result.getString("refresh_token")
        require(access.isNotBlank() && refresh.isNotBlank())
        val now = System.currentTimeMillis()
        val email = if (guest) null else u.getString("email")
        return Session(AuthUser(id, email?.substringBefore('@') ?: "Guest", email, guest), now,
            id, access, refresh, now + 1000L * result.getLong("expires_in").coerceIn(1, 86400))
    }

    suspend fun signIn(email: String, password: String) = authenticate("token?grant_type=password", email, password, null)
    suspend fun signUp(email: String, password: String, name: String) = authenticate("signup", email, password, name)

    private suspend fun authenticate(route: String, email: String, password: String, name: String?): Result<AuthUser> =
        withContext(Dispatchers.IO) {
            awaitReady()
            mutex.withLock {
                try {
                    check(user.value == null)
                    val input = JSONObject().put("email", email.trim()).put("password", password)
                    if (name != null) input.put("data", JSONObject().put("name", name))
                    val session = exchange(route, input, false)
                    save(session)
                    Result.success(session.profile)
                } catch (e: CancellationException) { throw e }
                catch (_: Exception) {
                    Result.failure(IllegalStateException("Couldn’t verify this account. Check your sign-in details and connection."))
                }
            }
        }

    /** Called only after a user enables cloud chat. Never mint a new guest on refresh failure. */
    suspend fun accessToken(expectedOwner: String): String? = withContext(Dispatchers.IO) {
        awaitReady()
        mutex.withLock {
            val session = active ?: return@withLock null
            if (isDemoExpired || user.value?.id != expectedOwner || session.profile.id != expectedOwner) return@withLock null
            if (session.expires > System.currentTimeMillis() + 60_000L) return@withLock session.access
            try {
                val response = if (session.serverId == null && session.profile.isDemo == true) {
                    exchange("signup", JSONObject().put("data", JSONObject()), true)
                } else {
                    check(session.refresh.isNotBlank())
                    exchange("token?grant_type=refresh_token", JSONObject().put("refresh_token", session.refresh),
                        session.profile.isDemo == true, session.serverId)
                }
                if (isDemoExpired || user.value?.id != expectedOwner) return@withLock null
                save(response.copy(profile = session.profile, started = session.started))
                response.access
            } catch (e: CancellationException) { throw e }
            catch (_: Exception) { null }
        }
    }

    suspend fun signOut() = withContext(Dispatchers.IO) {
        awaitReady()
        mutex.withLock {
            val previous = active
            check(vault.edit().remove("active").commit())
            playProof = null
            active = null
            user.value = null
            previous?.let {
                WorkManager.getInstance(context).cancelAllWorkByTag("max-brain-" + it.profile.id)
            }
            BriefingService.cancelBriefing(context)
            NotificationManagerCompat.from(context).cancelAll()
            if (!previous?.access.isNullOrBlank()) {
                CoroutineScope(Dispatchers.IO).launch {
                    runCatching {
                        val request = Request.Builder().url(Config.SUPABASE_URL + "/auth/v1/logout?scope=local")
                            .header("apikey", Config.SUPABASE_ANON_KEY)
                            .header("Authorization", "Bearer " + previous!!.access)
                            .post(ByteArray(0).toRequestBody()).build()
                        client.newCall(request).execute().close()
                    }
                }
            }
        }
        Unit
    }

    suspend fun expireDemoIfNeeded() {
        awaitReady()
        if (isDemoExpired) signOut()
    }

    companion object {
        private const val DAY = 86_400_000L
        private const val TRIAL = 3 * DAY
        @Volatile private var instance: AuthRepository? = null
        fun getInstance(context: Context): AuthRepository = instance ?: synchronized(this) {
            instance ?: AuthRepository(context.applicationContext as android.app.Application).also { instance = it }
        }
    }
}
