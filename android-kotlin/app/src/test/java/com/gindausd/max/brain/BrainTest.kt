package com.gindausd.max.brain

import java.time.ZoneId
import java.time.ZonedDateTime
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class BrainTest {
    @Test fun creativePromptsAreDistinctFromPrivateSkills() {
        assertNull(BrainCommand.parse("Generate a short story"))
        assertNull(BrainCommand.parse("Max, make me a packing list"))
        assertTrue(BrainCommand.parse("Prepare a weekly report") is BrainCommand.Perform)
        assertTrue(BrainCommand.parse("Make a summary of my tasks") is BrainCommand.Perform)
        assertTrue(BrainCommand.parse("Run my skill Weekly report") is BrainCommand.Perform)
        assertEquals(BrainCommand.Clarify, BrainCommand.parse("Generate a password"))
    }

    @get:Rule val directory = TemporaryFolder()

    private val now = 1_800_000_000_000L
    private val owner = "synthetic-profile"
    private val base = BrainBook(owner)
    private val plan = SkillPlan("Weekly report", listOf(BrainStep.OPEN, BrainStep.COMPLETED))
    private val inputs = BrainContext(owner, open = listOf("Collect figures"), completed = listOf("Review sales"))
    private fun teach() = base.approve(plan, now = now)

    // A real file round trip of the production serialization format. Synthetic
    // plaintext only. This does not exercise Android Keystore or atomic writes.
    private fun reopen(book: BrainBook): BrainBook {
        val file = directory.newFile()
        file.writeText(Json.encodeToString(book))
        return Json.decodeFromString<BrainBook>(file.readText()).consolidate(owner, now)
    }

    private fun blocked(action: () -> Unit) {
        assertThrows(IllegalArgumentException::class.java) { action() }
    }

    @Test fun teachOnceAndRunAfterReload() {
        val request = BrainCommand.parse("Hey Max, teach my Weekly report to include open tasks and completed tasks.")
        assertEquals(BrainCommand.Teach(plan, false), request)
        assertEquals(request, BrainCommand.parse("Teach Max how to prepare my Weekly report: unfinished and completed tasks."))
        assertEquals(request, BrainCommand.parse("Remember how to prepare my Weekly report using open tasks then completed tasks"))
        assertEquals(BrainCommand.ListSkills, BrainCommand.parse("Max Brain"))
        val saved = reopen(base.approve((request as BrainCommand.Teach).plan, now = now))
        val command = BrainCommand.parse("Max, prepare my weekly report.") as BrainCommand.Perform
        val nextWeek = now + 604_800_000L
        val current = requireNotNull(saved.find(command.name, nextWeek))
        val result = saved.execute(current.id, current.version, inputs, nextWeek)
        assertEquals(2, result.count)
        assertTrue(result.text.contains("Collect figures"))
        assertTrue(result.text.indexOf("Review sales") > result.text.indexOf("Collect figures"))
        assertEquals(1, reopen(result.book).skills.single().receipts.size)
        assertFalse(Json.encodeToString(result.book).contains("Review sales"))
    }

    @Test fun correctionPersistsButOldAuthorizationDoesNot() {
        val first = teach().settings(false, true, null)
        val id = first.skills.single().id
        val scheduled = first.weekly(id, 1, now + 5000L, now)
        val request = BrainCommand.parse("Correct my weekly report to include completed tasks then priorities.")
            as BrainCommand.Teach
        assertTrue(request.replacing)
        val corrected = reopen(scheduled.approve(request.plan, id, 1, now))
        val revised = corrected.skills.single()
        assertEquals(plan, revised.history.single().plan)
        assertEquals(2, revised.version)
        assertNull(revised.nextRun)
        blocked { corrected.execute(id, 1, inputs, now) }
        blocked { corrected.approve(plan, id, 1, now) }
        blocked { corrected.execute(id, 2, inputs, now + 5000L, now + 5000L) }
        val text = corrected.execute(id, 2, inputs.copy(priorities = listOf("Plan review")), now).text
        assertTrue(text.contains("Plan review"))
        assertTrue(text.indexOf("Review sales") < text.indexOf("Plan review"))
        assertFalse(text.contains("Collect figures"))
    }

    @Test fun currentSourcesAndRevokedPermissionsAreCheckedForEveryRun() {
        val first = teach()
        val id = first.skills.single().id
        val previous = first.execute(id, 1, inputs, now)
        val refreshed = previous.book.execute(id, 1, inputs.copy(open = listOf("Different task")), now + 1L)
        assertTrue(refreshed.text.contains("Different task"))
        assertFalse(refreshed.text.contains("Collect figures"))
        assertFalse(first.execute(id, 1, BrainContext(owner), now).text.contains("Review sales"))
        blocked { first.execute(id, 1, inputs.copy(permitted = setOf(BrainStep.OPEN)), now) }
        blocked { inputs.copy(permitted = emptySet()).recap() }
    }

    @Test fun noImplicitPermissionFromPatternsAndLearningCanBeReset() {
        assertEquals(base, base.observe(BrainStep.OPEN))
        val learning = base.settings(true, false, null).observe(BrainStep.OPEN).observe(BrainStep.OPEN)
        assertNull(learning.suggestion())
        val suggested = reopen(learning.settings(true, true, null))
        assertTrue(suggested.skills.isEmpty())
        assertEquals(listOf(BrainStep.OPEN), suggested.suggestion()?.steps)
        assertNull(suggested.dismissSuggestion().observe(BrainStep.OPEN).suggestion())
        assertTrue(suggested.settings(false, true, null).patterns.isEmpty())
        assertNull(suggested.approve(requireNotNull(suggested.suggestion()), now = now).suggestion())
    }

    @Test fun oneOccurrenceAcrossMissedWeeksRestartAndCancellation() {
        val first = teach()
        val id = first.skills.single().id
        val due = now + 10_000L
        blocked { first.weekly(id, 1, due, now) }
        val scheduled = first.settings(false, true, null).weekly(id, 1, due, now)
        blocked { scheduled.execute(id, 1, inputs, due - 1, due) }
        blocked { scheduled.execute(id, 1, inputs.copy(permitted = emptySet()), due, due) }
        val late = due + 3 * 604_800_000L
        val result = reopen(scheduled.execute(id, 1, inputs, late, due).book)
        val updated = result.skills.single()
        assertEquals(due, updated.receipts.single().occurrence)
        val next = requireNotNull(updated.nextRun)
        assertTrue(next > late)
        blocked { result.execute(id, 1, inputs, late, due) }
        blocked { result.cancel(id).execute(id, 1, inputs, next, next) }
        blocked { result.settings(false, false, null).settings(false, true, null).execute(id, 1, inputs, next, next) }
    }

    @Test fun recurrenceUsesTheApprovedWallClockAcrossDaylightSavingTime() {
        val zone = ZoneId.of("America/New_York")
        val first = ZonedDateTime.of(2026, 3, 1, 9, 30, 0, 0, zone)
        val epoch = first.toInstant().toEpochMilli()
        val slot = WeeklyApproval(1, epoch, epoch, zone.id, epoch - 1)
        val next = slot.advance(epoch).next
        assertEquals(first.plusWeeks(1).toInstant().toEpochMilli(), next)
        assertNotEquals(epoch + 604_800_000L, next)
    }

    @Test fun forgottenSkillStaysGoneEvenIfNameIsReused() {
        val saved = teach()
        val id = saved.skills.single().id
        val deleted = reopen(saved.execute(id, 1, inputs, now).book.delete(id, now))
        assertTrue(deleted.skills.isEmpty())
        assertNull(deleted.find("weekly report", now))
        assertFalse(Json.encodeToString(deleted).contains(plan.name))
        blocked { deleted.execute(id, 1, inputs, now) }
        blocked { deleted.approve(plan, id, 1, now) }
        val replacement = deleted.approve(plan, now = now)
        assertNotEquals(id, replacement.skills.single().id)
        blocked { replacement.execute(id, 1, inputs, now) }
        assertTrue(deleted.copy(skills = saved.skills).consolidate(owner, now).skills.isEmpty())
    }

    @Test fun expirationIsEnforcedAtLookupExecutionAndConsolidation() {
        val book = base.settings(false, true, 30).approve(plan, now = now)
        val id = book.skills.single().id
        val expiry = now + 30L * 86_400_000L
        assertNull(book.find(plan.name, expiry))
        blocked { book.weekly(id, 1, expiry, now) }
        blocked { book.execute(id, 1, inputs, expiry) }
        assertTrue(reopen(book.consolidate(owner, expiry)).skills.isEmpty())
    }

    @Test fun compareOnlyMatchingSyntheticMonthlyPrices() {
        val skill = SkillPlan("Check prices", listOf(BrainStep.COMPARISON))
        val book = base.settings(false, true, null).approve(skill, now = now)
        val id = book.skills.single().id
        val prices = PricePair("USD", 2499, 1499, true)
        val result = book.execute(id, 1, inputs.copy(prices = prices), now)
        assertTrue(result.text.contains("USD 10.00"))
        assertFalse(Json.encodeToString(result.book).contains("\"current\":2499"))
        assertFalse(Json.encodeToString(result.book).contains("USD 10.00"))
        assertTrue(prices.copy(alternative = 3499).comparison().contains("No lower"))
        blocked { prices.copy(currency = "XXX").comparison() }
        blocked { prices.copy(sameTerms = false).comparison() }
        blocked { prices.copy(current = -1).comparison() }
        blocked { book.execute(id, 1, inputs, now) }
        blocked { book.weekly(id, 1, now + 1, now) }
    }

    @Test fun wrongOwnerAndStaleEditsCannotUseAnApprovedSkill() {
        val book = teach()
        val id = book.skills.single().id
        blocked { book.consolidate("other", now) }
        blocked { book.execute(id, 1, inputs.copy(owner = "other"), now) }
        blocked { book.approve(plan.copy(name = "My WEEKLY report"), now = now) }
        blocked { book.approve(plan, id, 42, now) }
        blocked { BrainBook("") }
    }

    @Test fun unclearOrConsequentialRequestsCannotBecomeAnExecutableStep() {
        for (raw in listOf(
            "Teach my report: notes, purchase milk",
            "Teach weekly report: open tasks and open tasks",
            "Correct my report to include payroll and facts",
            "Teach my password: notes",
            "Remember that my passcode is 1234",
            "Remind me to buy food in 0 minutes"
        )) assertEquals(BrainCommand.Clarify, BrainCommand.parse(raw))
        blocked { base.approve(plan.copy(name = "Send money"), now = now) }
        blocked { base.approve(plan.copy(steps = emptyList()), now = now) }
        assertNull(BrainCommand.parse("Explain how rainbows form"))
    }

    @Test fun remindersFactsAndRecapsAreLocalProposals() {
        assertEquals(BrainCommand.Fact("review day", "Thursday"), BrainCommand.parse("Remember that my review day is Thursday."))
        assertEquals(BrainCommand.Recall("review day"), BrainCommand.parse("What is my review day?"))
        assertEquals(BrainCommand.Remind("buy groceries", 1_800_000L), BrainCommand.parse("Remind me to buy groceries in 30 minutes."))
        assertEquals(BrainCommand.Remind("buy groceries", 3_600_000L), BrainCommand.parse("Remind me in an hour to buy groceries"))
        val open = BrainCommand.parse("What haven’t I finished?") as BrainCommand.Recap
        assertEquals(BrainStep.OPEN, open.step)
        assertTrue(inputs.recap(open.step).contains("Collect figures"))
        assertFalse(inputs.recap(open.step).contains("Review sales"))
        assertEquals(BrainCommand.Recap(BrainStep.COMPLETED), BrainCommand.parse("What have I finished?"))
        assertTrue(inputs.recap().contains("Review sales"))
        blocked { inputs.recap(BrainStep.FACTS) }
    }

    @Test fun historyAndExecutionReceiptsStayBounded() {
        var book = teach()
        val id = book.skills.single().id
        repeat(12) { book = book.approve(plan, id, it + 1, now + it) }
        repeat(35) { book = book.execute(id, 13, inputs, now + 100 + it).book }
        val skill = reopen(book).skills.single()
        assertEquals(10, skill.history.size)
        assertEquals(30, skill.receipts.size)
        assertEquals(13, skill.version)
    }

    @Test fun notesFactsAndIdeasStayLocalAndDraftsAreNeverSent() {
        val draft = SkillPlan("Monthly update", listOf(BrainStep.IDEAS, BrainStep.NOTES, BrainStep.FACTS), BrainFormat.EMAIL_DRAFT)
        val book = base.approve(draft, now = now)
        val context = inputs.copy(ideas = listOf("New design"), notes = listOf("Review sheet"), facts = listOf("Thursday"))
        val result = book.execute(book.skills.single().id, 1, context, now)
        assertTrue(result.text.startsWith("Subject: Monthly update"))
        assertTrue(result.text.contains("Draft for review"))
        assertEquals(3, result.count)
        assertFalse(Json.encodeToString(result.book).contains("Thursday"))
    }
}
