package com.gindausd.max.services

import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import androidx.work.*
import com.gindausd.max.AppEvents
import com.gindausd.max.MaxApplication
import com.gindausd.max.R
import com.gindausd.max.TalkActivity
import com.gindausd.max.data.AuthRepository
import com.gindausd.max.data.StorageRepository
import kotlinx.coroutines.CancellationException
import java.util.Calendar
import java.util.concurrent.TimeUnit

class BriefingWorker(
    private val context: Context, params: WorkerParameters
) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val auth = AuthRepository.getInstance(context)
        auth.awaitReady()
        val owner = inputData.getString("owner") ?: return Result.failure()
        if (auth.currentUser.value?.id != owner || auth.isDemoExpired) return Result.failure()
        return try {
            val settings = StorageRepository.getInstance(context).loadSettings()
            if (settings.briefingEnabled && auth.owner() == owner) {
                notifyTasks(context, MaxApplication.CHANNEL_BRIEFING, 1561,
                    "Morning briefing", "Open Max to review your tasks for today.")
            }
            Result.success()
        } catch (cancel: CancellationException) { throw cancel }
        catch (_: Exception) { Result.failure() }
    }
}

// Existing OS jobs from older installations had no authenticated profile.
// Never copy their plaintext fields onto a lock screen or into a new account.
class ReminderWorker(
    private val context: Context, params: WorkerParameters
) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val auth = AuthRepository.getInstance(context)
        auth.awaitReady()
        if (auth.currentUser.value != null && !auth.isDemoExpired) {
            notifyTasks(context, MaxApplication.CHANNEL_GENERAL, 1562,
                "Max reminder", "A reminder from an earlier version is due.")
        }
        return Result.success()
    }
}

private fun notifyTasks(context: Context, channel: String, id: Int, title: String, body: String) {
    val intent = Intent(context, TalkActivity::class.java).apply { action = AppEvents.TASKS }
    val open = PendingIntent.getActivity(context, id, intent,
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    val notification = NotificationCompat.Builder(context, channel)
        .setSmallIcon(R.drawable.ic_max_tile)
        .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
        .setContentTitle(title).setContentText(body)
        .setContentIntent(open).setAutoCancel(true).build()
    try { context.getSystemService(NotificationManager::class.java).notify(id, notification) }
    catch (_: SecurityException) { /* Keep in-app review available without notifications. */ }
}

object BriefingService {

    private const val WORK_TAG = "max_briefing_work"

    fun scheduleDailyBriefing(context: Context, hour: Int, minute: Int, owner: String) {
        val now = Calendar.getInstance()
        val target = Calendar.getInstance().apply {
            set(Calendar.HOUR_OF_DAY, hour)
            set(Calendar.MINUTE, minute)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }

        // If target time has already passed today, schedule for tomorrow
        if (target.before(now)) {
            target.add(Calendar.DAY_OF_YEAR, 1)
        }

        val initialDelayMs = target.timeInMillis - now.timeInMillis

        val periodicRequest = PeriodicWorkRequestBuilder<BriefingWorker>(1, TimeUnit.DAYS)
            .setInitialDelay(initialDelayMs, TimeUnit.MILLISECONDS)
            .setInputData(workDataOf("owner" to owner))
            .addTag(WORK_TAG)
            .build()

        WorkManager.getInstance(context).enqueueUniquePeriodicWork(
            WORK_TAG,
            ExistingPeriodicWorkPolicy.CANCEL_AND_REENQUEUE,
            periodicRequest
        )
    }

    fun cancelBriefing(context: Context) {
        WorkManager.getInstance(context).cancelAllWorkByTag(WORK_TAG)
        context.getSystemService(NotificationManager::class.java).cancel(1561)
    }
}
