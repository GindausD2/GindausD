package com.gindausd.max.services

import android.content.Context
import android.app.PendingIntent
import android.content.Intent
import android.app.NotificationManager
import androidx.core.app.NotificationCompat
import androidx.work.*
import com.gindausd.max.TalkActivity
import com.gindausd.max.MaxApplication
import com.gindausd.max.R
import com.gindausd.max.data.*
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException

/** One wake-up per revision. WorkManager receives no note, task title, price, or report. */
class BrainWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val app = applicationContext
        val owner = inputData.getString("owner") ?: return Result.failure()
        val expected = inputData.getLong("revision", -1)
        val auth = AuthRepository.getInstance(app)
        auth.awaitReady()
        if (auth.currentUser.value?.id != owner || auth.isDemoExpired) return Result.success()
        return try {
            val store = StorageRepository.getInstance(app)
            if (store.owner != owner) return Result.success()
            val now = System.currentTimeMillis()
            var count = 0
            var tasksOnly = false
            val committed = store.editBrain(expected, fromWorker = true) { data ->
                var book = data.book
                for (skill in book.skills) {
                    val slot = skill.nextRun ?: continue
                    if (slot > now) continue
                    val run = book.execute(skill.id, skill.version, data.context(), now, slot)
                    book = run.book
                    count++
                }
                val due = data.tasks.filter { !it.completed && it.fireDate in 1L..now &&
                    data.notified[it.id] != it.fireDate }
                tasksOnly = count == 0 && due.isNotEmpty()
                count += due.size
                data.copy(book = book, notified = data.notified + due.associate { it.id to it.fireDate })
            }
            if (count == 0 && committed.revision == expected) return Result.retry()
            // Any re-authorization, deletion or sign-out revokes a pending disclosure.
            if (count > 0 && auth.owner() == owner && store.brain().revision == committed.revision) {
                val review = PendingIntent.getActivity(app, 7,
                    Intent(app, TalkActivity::class.java).apply {
                        action = if (tasksOnly)
                            com.gindausd.max.AppEvents.TASKS else com.gindausd.max.AppEvents.REVIEW
                        flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
                    }, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
                val notice = NotificationCompat.Builder(app, MaxApplication.CHANNEL_GENERAL)
                    .setSmallIcon(R.drawable.ic_max_tile).setContentTitle("Max Brain")
                    .setContentText("Open Max to review your reminders or scheduled reports.")
                    .setContentIntent(review).setAutoCancel(true)
                    .setVisibility(NotificationCompat.VISIBILITY_PRIVATE).build()
                try { app.getSystemService(NotificationManager::class.java).notify(NOTICE, notice) }
                catch (_: SecurityException) { /* Notification permission is optional. */ }
            }
            Result.success()
        } catch (e: CancellationException) { throw e }
        catch (_: IllegalStateException) { Result.success() } // stale work
        catch (_: Exception) { if (runAttemptCount < 3) Result.retry() else Result.failure() }
    }

    companion object {
        private const val NOTICE = 1560
        fun reconcile(app: Context, data: BrainData, old: Long, fromWorker: Boolean) {
            val tag = "max-brain-" + data.book.owner
            val work = WorkManager.getInstance(app)
            if (old != data.revision) {
                app.getSystemService(NotificationManager::class.java).cancel(NOTICE)
                // Never cancel a running occurrence while it is committing the next slot.
                if (!fromWorker) work.cancelUniqueWork("$tag-$old")
            }
            val next = data.nextCheck() ?: return
            val request = OneTimeWorkRequestBuilder<BrainWorker>()
                .addTag(tag)
                .setInputData(workDataOf("owner" to data.book.owner, "revision" to data.revision))
                .setInitialDelay((next - System.currentTimeMillis()).coerceAtLeast(0L), TimeUnit.MILLISECONDS)
                .build()
            work.enqueueUniqueWork("$tag-" + data.revision, ExistingWorkPolicy.KEEP, request)
        }
    }
}
