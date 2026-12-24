package com.gindausd.max.brain

import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import android.os.Build
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.work.WorkInfo
import androidx.work.WorkManager
import com.gindausd.max.MaxApplication
import com.gindausd.max.Reminder
import com.gindausd.max.data.AuthRepository
import com.gindausd.max.data.StorageRepository
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Uses production WorkManager and real elapsed time on a fresh preview emulator.
 * Grant POST_NOTIFICATIONS to the preview package before launching this test.
 */
@RunWith(AndroidJUnit4::class)
class ScheduledRunTest {
    @Test fun weeklyWorkPostsPrivateNoticeAndHonorsCancellation() = runBlocking<Unit> {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        assumeTrue("Only run in the disposable preview emulator",
            context.packageName.endsWith(".brainpreview") &&
                (Build.HARDWARE in setOf("ranchu", "goldfish") || Build.PRODUCT.startsWith("sdk_gphone")))
        assumeTrue(!context.getSharedPreferences("max_session_v2", Context.MODE_PRIVATE).contains("active"))
        val auth = AuthRepository.getInstance(context)
        auth.awaitReady()
        assumeTrue(auth.currentUser.value == null)
        val manager = requireNotNull(context.getSystemService(NotificationManager::class.java))
        assertTrue("Grant POST_NOTIFICATIONS to the preview first", manager.areNotificationsEnabled())

        auth.startDemo()
        val owner = auth.owner()
        try {
            withTimeout(52_000L) {
                val work = WorkManager.getInstance(context)
                val store = StorageRepository.getInstance(context)
                fun jobs(revision: Long) = work.getWorkInfosForUniqueWork("max-brain-$owner-$revision")
                    .get(3, TimeUnit.SECONDS)
                fun notice() = manager.activeNotifications.firstOrNull {
                    it.packageName == context.packageName && it.id == 1560
                }?.notification

                val privateTitle = "Synthetic task " + UUID.randomUUID()
                val plan = SkillPlan("Private weekly review", listOf(BrainStep.OPEN))
                // An undated task can contribute to the report but cannot post
                // its own reminder. Only the approved skill can trigger a notice.
                val prepared = store.editBrain { data ->
                    data.copy(
                        tasks = listOf(Reminder(UUID.randomUUID().toString(), privateTitle, "", fireDate = 0L)),
                        book = data.book.settings(false, true, null).approve(plan, now = System.currentTimeMillis())
                    )
                }
                val skill = prepared.book.skills.single()
                assertNull(notice())
                val start = System.currentTimeMillis()
                val first = start + 3_000L
                val scheduled = store.editBrain(prepared.revision) {
                    it.copy(book = it.book.weekly(skill.id, skill.version, first, start))
                }
                // The test never invokes the worker or the skill directly.
                while (jobs(scheduled.revision).none { it.state == WorkInfo.State.SUCCEEDED } || notice() == null) {
                    delay(250)
                }
                val posted = requireNotNull(notice())
                assertEquals(MaxApplication.CHANNEL_GENERAL, posted.channelId)
                assertEquals(Notification.VISIBILITY_PRIVATE, posted.visibility)
                assertEquals("Max Brain", posted.extras.getCharSequence(Notification.EXTRA_TITLE)?.toString())
                assertEquals("Open Max to review your reminders or scheduled reports.",
                    posted.extras.getCharSequence(Notification.EXTRA_TEXT)?.toString())
                for (key in posted.extras.keySet()) {
                    @Suppress("DEPRECATION") val value = posted.extras.get(key).toString()
                    assertFalse(value.contains(privateTitle))
                    assertFalse(value.contains(plan.name))
                }
                val completed = store.brain()
                val revised = completed.book.skills.single()
                val receipt = revised.receipts.single()
                assertEquals(first, receipt.occurrence)
                assertTrue(receipt.at >= first)
                assertEquals(1, receipt.count)
                val next = requireNotNull(revised.nextRun)
                assertTrue(next - first in TimeUnit.HOURS.toMillis(166)..TimeUnit.HOURS.toMillis(170))
                assertTrue(completed.notified.isEmpty())

                // Move the next check close enough to observe its cancellation.
                // Then wait past that exact deadline, without advancing a fake clock.
                val changedAt = System.currentTimeMillis()
                val second = changedAt + 6_000L
                val rescheduled = store.editBrain(completed.revision) {
                    it.copy(book = it.book.weekly(skill.id, skill.version, second, changedAt))
                }
                while (jobs(rescheduled.revision).none { it.state == WorkInfo.State.ENQUEUED }) delay(100)
                val cancelled = store.editBrain(rescheduled.revision) { it.copy(book = it.book.cancel(skill.id)) }
                assertTrue("Schedule must be cancelled before the second deadline", System.currentTimeMillis() < second)
                assertNull(cancelled.nextCheck())
                while (jobs(rescheduled.revision).none { it.state == WorkInfo.State.CANCELLED } || notice() != null) {
                    delay(150)
                }
                delay((second + 1_500L - System.currentTimeMillis()).coerceAtLeast(0))
                val finalState = store.brain()
                assertNull(finalState.book.skills.single().nextRun)
                assertEquals(listOf(receipt), finalState.book.skills.single().receipts)
                assertNull(notice())
                assertTrue(work.getWorkInfosByTag("max-brain-$owner").get(3, TimeUnit.SECONDS)
                    .all { it.state.isFinished })
            }
        } finally {
            val current = auth.currentUser.value
            if (current?.isDemo == true && current.id == owner) auth.signOut()
        }
    }
}
