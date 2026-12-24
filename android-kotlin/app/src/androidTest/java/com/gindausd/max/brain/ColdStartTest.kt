package com.gindausd.max.brain

import android.os.Build
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.gindausd.max.MainActivity
import com.gindausd.max.data.*
import kotlinx.coroutines.runBlocking
import org.junit.*
import org.junit.runner.RunWith

/** The CI runner starts one fresh app process per stage in a disposable emulator. */
@RunWith(AndroidJUnit4::class)
class ColdStartTest {
    @get:Rule val ui = createAndroidComposeRule<MainActivity>()

    private fun await(matcher: SemanticsMatcher): SemanticsNodeInteraction {
        ui.waitUntil(timeoutMillis = 25_000) { ui.onAllNodes(matcher).fetchSemanticsNodes().isNotEmpty() }
        return ui.onNode(matcher)
    }
    private fun send(text: String) {
        await(hasText("My tasks"))
        await(hasSetTextAction()).performTextReplacement(text)
        await(hasContentDescription("Send")).performClick()
    }
    private fun approve(text: String) {
        await(hasText(text)).performScrollTo().performClick()
        await(hasText("Saved. Ask Max to prepare this skill by name."))
    }
    private fun openSkillsItem(label: String) {
        send("Show my skills")
        await(hasText("Teach Max once"))
        await(hasScrollToIndexAction()).performScrollToNode(hasText(label))
        await(hasText(label) and hasClickAction()).performClick()
    }
    private fun verifyCopy(skills: List<BrainSkill>, originalId: String?) {
        check(skills.size == 2)
        val original = skills.single { it.id == originalId }
        check(original.version == 2 && original.plan.steps == listOf(BrainStep.COMPLETED, BrainStep.PRIORITIES))
        check(original.receipts.map { it.version } == listOf(1, 2))
        val copy = skills.single { it.id != originalId }
        check(copy.plan == SkillPlan("Travel brief",
            listOf(BrainStep.NOTES, BrainStep.FACTS, BrainStep.OPEN), BrainFormat.CHECKLIST))
        check(copy.version == 1 && copy.history.isEmpty() && copy.receipts.isEmpty() && copy.schedule == null)
    }
    @Test fun stage() {
        val stage = InstrumentationRegistry.getArguments().getString("maxStage")
        val app = InstrumentationRegistry.getInstrumentation().targetContext
        Assume.assumeTrue(stage != null && app.packageName.endsWith(".brainpreview") &&
            (Build.HARDWARE in setOf("ranchu", "goldfish") || Build.PRODUCT.startsWith("sdk_gphone")))
        val auth = AuthRepository.getInstance(app)
        runBlocking { auth.awaitReady() }
        val stamp = app.getSharedPreferences("test-fixture", 0)
        if (stage == "teach") {
            check(auth.currentUser.value == null)
            await(hasText("Try Max Brain")).performScrollTo().performClick()
            await(hasText("Open local preview")).performScrollTo().performClick()
            await(hasText("My tasks") or hasText("Skip"))
            if (ui.onAllNodesWithText("Skip").fetchSemanticsNodes().isNotEmpty())
                ui.onNodeWithText("Skip").performClick()
            await(hasContentDescription("New chat")).performClick()
            await(hasContentDescription("Talk to Max"))
            send("Teach my weekly report to include open tasks and completed tasks.")
            approve("Approve and save skill")
            check(stamp.edit().putString("owner", auth.owner()).commit())
            return
        }
        check(auth.owner() == stamp.getString("owner", null) && auth.currentUser.value?.isDemo == true)
        val store = StorageRepository.getInstance(app)
        if (stage == "fact") {
            send("Remember my review day is Friday")
            await(hasText("Approve and remember")).performScrollTo().performClick()
            await(hasText("Fact saved."))
            check(runBlocking { store.brain() }.facts.single().value == "Friday")
        } else if (stage == "factRecall") {
            send("What is my review day?")
            await(hasText("Friday"))
            check(runBlocking { store.loadMessages() }.isEmpty())
        } else if (stage == "task") {
            send("Remind me to buy groceries in 30 minutes")
            await(hasText("Confirm reminder")).performScrollTo().performClick()
            await(hasText("Reminder saved."))
            check(runBlocking { store.brain() }.tasks.single().fireDate > System.currentTimeMillis())
        } else if (stage == "taskRecall") {
            send("What haven't I finished?")
            await(hasText("buy groceries", substring = true))
            check(runBlocking { store.loadMessages() }.isEmpty())
        } else if (stage == "importCode") {
            val original = runBlocking { store.brain() }.book.skills.single()
            check(stamp.edit().putString("originalSkill", original.id).commit())
            openSkillsItem("Use a skill code")
            await(hasText("Review steps"))
            await(hasSetTextAction()).performTextReplacement("MAX1-C-NNO")
            await(hasText("Review steps")).performScrollTo().performClick()
            await(hasText("Check the skill code and try again."))
            await(hasSetTextAction()).performTextReplacement("MAX1-C-NFO")
            await(hasText("Review steps")).performScrollTo().performClick()
            await(hasText("Notes → Saved facts → Open tasks"))
            await(hasText("Approve and save skill")).assertIsNotEnabled()
            await(hasSetTextAction()).performTextReplacement(original.plan.name)
            await(hasText("Approve and save skill")).assertIsNotEnabled()
            check(runBlocking { store.brain() }.book.skills == listOf(original))
            await(hasSetTextAction()).performTextReplacement("Travel brief")
            approve("Approve and save skill")
            val skills = runBlocking { store.brain() }.book.skills
            check(original in skills)
            verifyCopy(skills, original.id)
        } else if (stage == "verifyCode") {
            val skills = runBlocking { store.brain() }.book.skills
            verifyCopy(skills, stamp.getString("originalSkill", null))
            openSkillsItem("Travel brief")
            val reveal = await(hasText("Show skill code"))
            ui.onAllNodesWithText("MAX1-C-NFO").assertCountEquals(0)
            reveal.performScrollTo().performClick()
            await(hasText("MAX1-C-NFO")).performScrollTo().assertIsDisplayed()
            check(runBlocking { store.brain() }.book.skills == skills)
            check(runBlocking { store.loadMessages() }.isEmpty())
        } else if (stage == "recall") {
            check(runBlocking { store.brain() }.book.skills.single().version == 1)
            send("Max, prepare my weekly report.")
            await(hasText("Open tasks\nNo current entries", substring = true))
            check(runBlocking { store.brain() }.book.skills.single().receipts.single().version == 1)
        } else if (stage == "correct") {
            send("Correct my weekly report to include completed tasks then priorities.")
            approve("Save correction")
        } else {
            check(stage == "verify")
            send("Prepare my weekly report")
            await(hasText("Priorities\nNo current entries", substring = true))
            val state = runBlocking { store.brain() }
            val item = state.book.skills.single()
            check(item.version == 2 && item.plan.steps == listOf(BrainStep.COMPLETED, BrainStep.PRIORITIES))
            check(item.receipts.map { it.version } == listOf(1, 2))
            check(runBlocking { store.loadMessages() }.isEmpty())
        }
    }
}
