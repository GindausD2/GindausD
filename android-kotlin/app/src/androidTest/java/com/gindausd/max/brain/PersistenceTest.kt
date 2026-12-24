package com.gindausd.max.brain

import android.content.Context
import android.os.Build
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.gindausd.max.UserMemory
import com.gindausd.max.data.AuthRepository
import com.gindausd.max.data.StorageRepository
import java.io.File
import java.security.KeyStore
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/** Run only in a disposable emulator with the isolated preview application ID. */
@RunWith(AndroidJUnit4::class)
class PersistenceTest {
    private suspend fun expectDenied(action: suspend () -> Unit) {
        val failure = runCatching { action() }.exceptionOrNull()
        assertTrue(failure is IllegalArgumentException || failure is IllegalStateException)
    }

    @Test fun privatePersistenceAndSingleOccurrenceAcrossProfileChanges() = runBlocking<Unit> {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        assumeTrue("A disposable preview emulator is required",
            context.packageName.endsWith(".brainpreview") &&
                (Build.HARDWARE in setOf("ranchu", "goldfish") || Build.PRODUCT.startsWith("sdk_gphone")))
        // Never log out an existing account or contact a backend.
        assumeTrue(!context.getSharedPreferences("max_session_v2", Context.MODE_PRIVATE).contains("active"))
        val auth = AuthRepository.getInstance(context)
        auth.awaitReady()
        assumeTrue(auth.currentUser.value == null)
        val demos = mutableSetOf<String>()
        try {
            auth.startDemo()
            val first = auth.owner()
            demos.add(first)
            val store = StorageRepository.getInstance(context)
            val turn = com.gindausd.max.Message("synthetic-message", "user", "Archive this test chat")
            store.saveMessages(listOf(turn))
            coroutineScope { List(3) { async(Dispatchers.IO) { store.archiveCurrentChat() } }.awaitAll() }
            assertTrue(store.loadMessages().isEmpty())
            assertEquals(listOf(turn), store.loadConversations().single().messages)
            store.clearHistory()
            assertTrue(store.loadConversations().isEmpty())
            val now = System.currentTimeMillis()
            val marker = "synthetic-" + UUID.randomUUID()
            val plan = SkillPlan("Weekly report", listOf(BrainStep.FACTS))
            val initial = store.brain()
            val approved = store.editBrain(initial.revision) { snapshot ->
                snapshot.copy(
                    facts = listOf(UserMemory("Review label", marker)),
                    book = snapshot.book.settings(false, true, null).approve(plan, now = now)
                )
            }
            val reloaded = StorageRepository.getInstance(context).brain()
            val skill = reloaded.book.skills.single()
            assertEquals(first, reloaded.book.owner)
            assertEquals(approved.revision, reloaded.revision)
            assertEquals(plan, skill.plan)
            assertEquals(marker, reloaded.facts.single().value)
            val keys = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            assertTrue(keys.containsAlias("com.gindausd.max.v1.$first"))
            val records = File(context.filesDir, "datastore").listFiles().orEmpty().filter { it.isFile }
            assertTrue(records.isNotEmpty())
            for (file in records) {
                val stored = file.readBytes().toString(Charsets.ISO_8859_1)
                assertFalse(stored.contains(marker))
                assertFalse(stored.contains(plan.name))
            }

            val slot = now + 600_000L
            store.editBrain(reloaded.revision) {
                it.copy(book = it.book.weekly(skill.id, skill.version, slot, now))
            }
            expectDenied { store.editBrain(reloaded.revision) { approved } }

            // Simulate duplicate worker callbacks. The real transaction decides
            // the winner. No waiting, notifications or external work is needed.
            val winners = coroutineScope {
                List(8) {
                    async(Dispatchers.IO) {
                        try {
                            store.editBrain { current ->
                                val result = current.book.execute(
                                    skill.id, skill.version, current.context(), slot, occurrence = slot
                                )
                                assertTrue(result.text.contains(marker))
                                current.copy(book = result.book)
                            }
                            1
                        } catch (_: IllegalArgumentException) {
                            0
                        }
                    }
                }.awaitAll().sum()
            }
            assertEquals(1, winners)
            val afterRun = store.brain()
            assertEquals(slot, afterRun.book.skills.single().receipts.single().occurrence)
            store.editBrain(afterRun.revision) {
                it.copy(book = it.book.delete(skill.id, slot + 1L))
            }
            val deleted = store.brain()
            assertNull(deleted.book.find(plan.name, slot + 1L))
            expectDenied { deleted.book.execute(skill.id, skill.version, deleted.context(), slot + 1L) }

            auth.signOut()
            expectDenied { store.brain() }
            auth.startDemo()
            val second = auth.owner()
            demos.add(second)
            assertNotEquals(first, second)
            expectDenied { store.brain() }
            expectDenied { store.editBrain { approved } }
            val other = StorageRepository.getInstance(context).brain()
            assertEquals(second, other.book.owner)
            assertTrue(other.facts.isEmpty() && other.book.skills.isEmpty() && other.book.tombstones.isEmpty())
        } finally {
            val current = auth.currentUser.value
            if (current != null && current.isDemo == true && current.id in demos) auth.signOut()
        }
    }
}
