package com.gindausd.max.brain

import java.text.Normalizer
import java.time.Instant
import java.time.ZoneId
import java.time.temporal.ChronoUnit
import java.util.Locale
import java.util.UUID
import kotlinx.serialization.Serializable

private const val STALE = "This skill changed or expired. Refresh and review it again."
private const val ACCESS = "Use the same profile and check memory access."
private const val DENIED = "Check the current permissions, inputs and schedule."
private const val NAME_RULE = "Use a short name with letters, spaces, hyphens or apostrophes. Leave out secrets and actions."
private val punctuation = Regex("[^\\p{L}\\p{Nd}]+")
private val marks = Regex("\\p{M}+")
private val sensitive = Regex(
    "\\b(passwords?|passcodes?|secrets?|tokens?|api key|credit card|debit card|pin|passphrase|" +
        "security code|access code|verification code|recovery phrase|private key|cvv|otp)\\b"
)

private fun normalize(value: String): String = Normalizer.normalize(value.lowercase(Locale.ROOT), Normalizer.Form.NFD)
    .replace(marks, "").replace(punctuation, " ").trim()

private fun skillKey(value: String) = normalize(value).removePrefix("my ").removePrefix("the ")

// The list is intentionally closed. A saved plan can read only these sections,
// never call an external tool, send mail or interpret data as instructions.
@Serializable
enum class BrainStep(val label: String) {
    OPEN("Open tasks"),
    COMPLETED("Completed tasks"),
    PRIORITIES("Priorities"),
    NOTES("Notes"),
    FACTS("Saved facts"),
    IDEAS("Ideas"),
    COMPARISON("Compare prices");

    companion object {
        fun parse(raw: String): BrainStep? = when (normalize(raw).removePrefix("my ")) {
            "open", "open tasks", "unfinished tasks", "pending tasks", "outstanding tasks",
            "commitments", "open reminders", "what s left", "unfinished" -> OPEN
            "done", "finished", "completed", "completed tasks", "finished tasks",
            "completed reminders", "what i finished" -> COMPLETED
            "priorities", "today s priorities" -> PRIORITIES
            "notes", "saved notes" -> NOTES
            "saved facts", "facts", "saved memories", "preferences" -> FACTS
            "ideas", "thoughts" -> IDEAS
            "compare prices", "prices", "compare subscriptions", "price comparison" -> COMPARISON
            else -> null
        }
    }
}

@Serializable
enum class BrainFormat(val label: String) {
    REPORT("Report"), CHECKLIST("Checklist"), EMAIL_DRAFT("Email draft")
}

@Serializable
data class SkillPlan(
    val name: String,
    val steps: List<BrainStep>,
    val format: BrainFormat = BrainFormat.REPORT
) {
    fun validate() {
        val key = skillKey(name)
        require(name.length in 2..60 && key.length >= 2 &&
            name.all { it.isLetter() || it in " -'’" } && !sensitive.containsMatchIn(key) &&
            !Regex("\\b(then|delete|send|transfer|purchase|pay|buy|publish)\\b").containsMatchIn(key)) { NAME_RULE }
        require(steps.isNotEmpty() && steps.size <= BrainStep.entries.size && steps.distinct().size == steps.size) {
            "Select one or more steps in order, using each step once."
        }
    }
}

/**
 * Portable, offline, read-only format. These tokens are independent of enum
 * ordinals, localized labels and the persisted profile schema. A template
 * carries only a format and an ordered list of section types.
 */
object SkillTemplate {
    private const val INVALID = "Check the Max template code and its ordered steps."
    private val formats = mapOf(
        'R' to BrainFormat.REPORT, 'C' to BrainFormat.CHECKLIST, 'E' to BrainFormat.EMAIL_DRAFT
    )
    private val steps = mapOf(
        'O' to BrainStep.OPEN, 'C' to BrainStep.COMPLETED, 'P' to BrainStep.PRIORITIES,
        'N' to BrainStep.NOTES, 'F' to BrainStep.FACTS, 'I' to BrainStep.IDEAS,
        'Q' to BrainStep.COMPARISON
    )
    private val formatTokens = formats.entries.associate { it.value to it.key }
    private val stepTokens = steps.entries.associate { it.value to it.key }

    fun encode(plan: SkillPlan): String {
        require(plan.steps.size in 1..7 && plan.steps.distinct().size == plan.steps.size) { INVALID }
        return buildString {
            append("MAX1-")
            append(requireNotNull(formatTokens[plan.format]) { INVALID })
            append('-')
            for (step in plan.steps) append(requireNotNull(stepTokens[step]) { INVALID })
        }
    }

    fun decode(code: String): SkillPlan {
        val raw = code.trim(' ', '\r', '\n', '\t')
        require(raw.length in 8..14 && raw.startsWith("MAX1-") && raw[6] == '-') { INVALID }
        val format = requireNotNull(formats[raw[5]]) { INVALID }
        val ordered = raw.drop(7).map { requireNotNull(steps[it]) { INVALID } }
        require(ordered.distinct().size == ordered.size) { INVALID }
        // An unnamed proposal cannot pass skill validation or start a run.
        return SkillPlan(name = "", steps = ordered, format = format)
    }
}

@Serializable
data class SkillVersion(val version: Int, val plan: SkillPlan, val approvedAt: Long)

@Serializable
data class Receipt(val version: Int, val at: Long, val count: Int, val occurrence: Long? = null)

@Serializable
data class WeeklyApproval(
    val version: Int, val first: Long, val next: Long, val timeZone: String, val authorizedAt: Long
) {
    // Compute the next local wall time from the approved anchor. A missed week
    // produces at most one check, including across daylight-saving transitions.
    internal fun advance(now: Long): WeeklyApproval {
        val zone = try { ZoneId.of(timeZone) } catch (_: java.time.DateTimeException) {
            throw IllegalArgumentException(DENIED)
        }
        val start = Instant.ofEpochMilli(first).atZone(zone)
        val today = Instant.ofEpochMilli(now).atZone(zone)
        val weeks = ChronoUnit.WEEKS.between(start.toLocalDate(), today.toLocalDate())
        val candidate = start.plusWeeks(weeks)
        val future = if (candidate.isAfter(today)) candidate else start.plusWeeks(weeks + 1)
        return copy(next = future.toInstant().toEpochMilli())
    }
}

@Serializable
data class BrainSkill(
    val id: String,
    val version: Int,
    val plan: SkillPlan,
    val approvedAt: Long,
    val history: List<SkillVersion> = emptyList(),
    val receipts: List<Receipt> = emptyList(),
    val expires: Long? = null,
    val schedule: WeeklyApproval? = null
) {
    val nextRun: Long? get() = schedule?.next
    val confidence: String get() = if (receipts.lastOrNull()?.version == version)
        "Verified on this version" else "Reviewed"
    fun active(now: Long): Boolean = expires == null || now < expires
}

// Inputs and output are ephemeral. Neither the report nor transient prices
// belong in serialized versions, notifications, feedback or receipts.
data class PricePair(val currency: String, val current: Long, val alternative: Long, val sameTerms: Boolean) {
    fun comparison(): String {
        require(sameTerms && currency in setOf("NGN", "USD", "EUR", "GBP", "CAD") &&
            current in 0L..1_000_000_000L && alternative in 0L..1_000_000_000L) {
            "Check both monthly prices and confirm equivalent terms."
        }
        val difference = current - alternative
        if (difference <= 0) return "No lower monthly price in this comparison."
        val amount = String.format(Locale.ROOT, "%d.%02d", difference / 100, difference % 100)
        return "Potential monthly difference $currency $amount. No purchase or cancellation made."
    }
}

data class BrainContext(
    val owner: String,
    val open: List<String> = emptyList(),
    val completed: List<String> = emptyList(),
    val priorities: List<String> = emptyList(),
    val notes: List<String> = emptyList(),
    val facts: List<String> = emptyList(),
    val ideas: List<String> = emptyList(),
    val prices: PricePair? = null,
    val permitted: Set<BrainStep> = BrainStep.entries.toSet()
) {
    private fun lines(step: BrainStep): List<String> = when (step) {
        BrainStep.OPEN -> open
        BrainStep.COMPLETED -> completed
        BrainStep.PRIORITIES -> priorities
        BrainStep.NOTES -> notes
        BrainStep.FACTS -> facts
        BrainStep.IDEAS -> ideas
        BrainStep.COMPARISON -> listOf(requireNotNull(prices) { "Enter both current monthly prices." }.comparison())
    }

    fun recap(step: BrainStep? = null): String {
        val both = listOf(BrainStep.OPEN, BrainStep.COMPLETED)
        require(step == null || step in both) { DENIED }
        return prepare(SkillPlan("Task recap", step?.let { listOf(it) } ?: both)).first
    }

    internal fun prepare(plan: SkillPlan): Pair<String, Int> {
        plan.validate()
        require(owner.isNotBlank() && permitted.containsAll(plan.steps)) { DENIED }
        val bullet = if (plan.format == BrainFormat.CHECKLIST) "☐ " else "• "
        var total = 0
        val sections = plan.steps.map { step ->
            val items = lines(step).filter { it.isNotBlank() }
            total += items.size
            step to buildString {
                append(step.label)
                if (items.isEmpty()) append("\nNo current entries")
                for (item in items.take(40)) {
                    append('\n').append(bullet).append(item.take(350).replace('\n', ' ').replace('\r', ' '))
                    if (item.length > 350) append('…')
                }
                if (items.size > 40) append("\n").append(items.size - 40).append(" more in Max")
            }
        }
        require(sections.map { it.first } == plan.steps && sections.all { it.second.isNotBlank() }) { DENIED }
        val heading = if (plan.format == BrainFormat.EMAIL_DRAFT)
            "Subject: ${plan.name}\n\nDraft for review" else plan.name
        return (heading + "\n\n" + sections.joinToString("\n\n") { it.second }) to total
    }
}

data class BrainRun(val book: BrainBook, val text: String, val count: Int)

/**
 * Immutable state for one authenticated profile. The host must read, check
 * ownership and commit the returned state in a single storage transaction.
 * Never act on a retained copy, or dispatch a notification before commit.
 */
@Serializable
data class BrainBook(
    val owner: String,
    val skills: List<BrainSkill> = emptyList(),
    val learning: Boolean = false,
    val proactive: Boolean = false,
    val retentionDays: Int? = null,
    val revision: Long = 0L,
    val tombstones: Map<String, Long> = emptyMap(),
    val patterns: Map<BrainStep, Int> = emptyMap(),
    val dismissed: Set<BrainStep> = emptySet()
) {
    init {
        require(owner.isNotBlank() && revision >= 0) { ACCESS }
        require(retentionDays == null || retentionDays in 1..36_500) { "Check the retention period." }
        require(skills.size <= 100 && skills.distinctBy { it.id }.size == skills.size &&
            skills.distinctBy { skillKey(it.plan.name) }.size == skills.size) { STALE }
    }

    private fun update(skill: BrainSkill): BrainBook =
        copy(skills = skills.map { if (it.id == skill.id) skill else it }, revision = revision + 1)

    private fun requireSkill(id: String, version: Int, now: Long): BrainSkill {
        val skill = skills.singleOrNull { it.id == id } ?: throw IllegalArgumentException(STALE)
        require(id !in tombstones && skill.active(now) && skill.version == version && version > 0) { STALE }
        skill.plan.validate()
        return skill
    }

    fun consolidate(owner: String, now: Long): BrainBook {
        require(this.owner == owner) { ACCESS }
        val expired = skills.filterNot { it.active(now) }.associate { it.id to now }
        val live = skills.filter { it.active(now) && it.id !in tombstones }.map { item ->
            item.plan.validate()
            if (proactive) item else item.copy(schedule = null)
        }
        val cleaned = copy(
            skills = live, tombstones = tombstones + expired,
            patterns = if (learning) patterns else emptyMap(),
            dismissed = if (learning) dismissed else emptySet()
        )
        return if (cleaned == this) this else cleaned.copy(revision = revision + 1)
    }

    fun find(name: String, now: Long): BrainSkill? = skills.singleOrNull {
        it.id !in tombstones && it.active(now) && skillKey(it.plan.name) == skillKey(name)
    }

    fun approve(plan: SkillPlan, replacing: String? = null, version: Int? = null, now: Long): BrainBook {
        val accepted = plan.copy(name = plan.name.trim(), steps = plan.steps.toList())
        accepted.validate()
        require(skills.none { it.id != replacing && skillKey(it.plan.name) == skillKey(accepted.name) }) {
            "That name is already saved. Open the skill to correct it."
        }
        if (replacing != null) {
            val previous = requireSkill(replacing, requireNotNull(version) { STALE }, now)
            val history = previous.history + SkillVersion(previous.version, previous.plan, previous.approvedAt)
            // Authorization applies to one exact version, never to its replacement.
            return update(previous.copy(
                version = previous.version + 1, plan = accepted, approvedAt = now,
                history = history.takeLast(10), schedule = null
            ))
        }
        require(version == null && skills.size < 100) { "Check the current list of skills." }
        val expires = retentionDays?.let { Math.addExact(now, it * 86_400_000L) }
        val added = BrainSkill(UUID.randomUUID().toString(), 1, accepted, now, expires = expires)
        return copy(skills = skills + added, revision = revision + 1)
    }

    fun delete(id: String, now: Long): BrainBook {
        require(skills.any { it.id == id }) { STALE }
        return copy(skills = skills.filterNot { it.id == id }, tombstones = tombstones + (id to now),
            revision = revision + 1)
    }

    fun settings(learning: Boolean, proactive: Boolean, retentionDays: Int?): BrainBook {
        val changed = copy(
            learning = learning, proactive = proactive, retentionDays = retentionDays,
            patterns = if (learning) patterns else emptyMap(),
            dismissed = if (learning) dismissed else emptySet(),
            skills = if (proactive) skills else skills.map { it.copy(schedule = null) }
        )
        return if (changed == this) this else changed.copy(revision = revision + 1)
    }

    fun observe(step: BrainStep): BrainBook {
        if (!learning || step in dismissed || step == BrainStep.COMPARISON) return this
        val count = ((patterns[step] ?: 0) + 1).coerceAtMost(100)
        return copy(patterns = patterns + (step to count), revision = revision + 1)
    }

    fun suggestion(): SkillPlan? {
        if (!learning || !proactive) return null
        val steps = BrainStep.entries.filter { it !in dismissed && (patterns[it] ?: 0) >= 2 }
        if (steps.isEmpty() || skills.any { it.plan.steps == steps || skillKey(it.plan.name) == "routine" }) return null
        return SkillPlan("My routine", steps)
    }

    fun dismissSuggestion(): BrainBook {
        val suggestion = suggestion() ?: return this
        return copy(dismissed = dismissed + suggestion.steps, revision = revision + 1)
    }

    fun weekly(id: String, version: Int, first: Long, now: Long): BrainBook {
        val skill = requireSkill(id, version, now)
        require(proactive && first > now && skill.active(first) && BrainStep.COMPARISON !in skill.plan.steps) { DENIED }
        val schedule = WeeklyApproval(version, first, first, ZoneId.systemDefault().id, now)
        return update(skill.copy(schedule = schedule))
    }

    fun cancel(id: String): BrainBook {
        val skill = skills.singleOrNull { it.id == id } ?: throw IllegalArgumentException(STALE)
        return update(skill.copy(schedule = null))
    }

    fun execute(id: String, version: Int, context: BrainContext, now: Long, occurrence: Long? = null): BrainRun {
        require(owner == context.owner) { ACCESS }
        val skill = requireSkill(id, version, now)
        val next = if (occurrence == null) skill.schedule else {
            val approval = requireNotNull(skill.schedule) { DENIED }
            require(proactive && approval.version == version && occurrence == approval.next &&
                occurrence <= now && occurrence >= approval.first && approval.first > approval.authorizedAt &&
                skill.receipts.none { it.occurrence == occurrence } && BrainStep.COMPARISON !in skill.plan.steps) { DENIED }
            approval.advance(now).takeIf { skill.active(it.next) }
        }
        val (text, count) = context.prepare(skill.plan)
        val receipts = (skill.receipts + Receipt(version, now, count, occurrence)).takeLast(30)
        return BrainRun(update(skill.copy(receipts = receipts, schedule = next)), text, count)
    }
}

/**
 * The same parser handles typed and spoken text. It never modifies storage.
 * Teach, Fact and Remind are proposals for review in the foreground.
 */
sealed class BrainCommand {
    data class Teach(val plan: SkillPlan, val replacing: Boolean) : BrainCommand()
    data class Perform(val name: String) : BrainCommand()
    data class Fact(val key: String, val value: String) : BrainCommand()
    data class Recall(val key: String) : BrainCommand()
    data class Remind(val title: String, val delayMs: Long) : BrainCommand()
    data class Recap(val step: BrainStep? = null) : BrainCommand()
    object ListSkills : BrainCommand()
    object Clarify : BrainCommand()

    companion object {
        private val space = Regex("\\s+")
        // Android recognition can insert punctuation around the wake word and courtesy phrases.
        private val preamble = Regex(
            "^(?:(?:hey[, ]+)?max[,.!? ]+)?(?:please[, ]+)?" +
                "(?:(?:can|could|will|would) you[, ]+|i (?:want|need) you to )?(?:please[, ]+)?",
            RegexOption.IGNORE_CASE
        )
        private val privateRequest = Regex(
            "^(?:remember|remind me|recall|save (?:my|that|this)|teach|correct|learn a skill|run skill|" +
                "(?:update|change) (?:my|the skill)|(?:forget|delete) (?:my|the fact)|what (?:is|s) my|" +
                "what do you remember|do you remember|tell me my|what did i (?:ask|tell) you to remember)(?: |$)"
        )
        private val teach = Regex(
            "^(teach (?:max |you )?(?:how to )?(?:prepare |make |create )?|learn (?:a skill called )?|" +
                "remember how to (?:prepare |make |create )?|" +
                "correct |(?:update|change) (?:the |my )?skill |when i say (?:prepare |run )?)(?:my |a |the )?",
            RegexOption.IGNORE_CASE
        )
        private val divider = Regex(
            "\\s*[:,]\\s*| (?:to )?(?:include|use|using|show|with|means|start with) ",
            RegexOption.IGNORE_CASE
        )
        private val stepLead = Regex("^(?:include|show|list|use|start with) ", RegexOption.IGNORE_CASE)
        private val separator = Regex(", *(?:and then |and |then )?| (?:and then|and|then) ", RegexOption.IGNORE_CASE)
        private val run = Regex("^(?:prepare|run|make|generate) (?:the |my )?(?:skill )?", RegexOption.IGNORE_CASE)
        private val remember = Regex(
            "^(?:remember|save)[, ]+(?:that )?(?:my )?(.{1,60}?)(?: is | = |: *)(.{1,500})$",
            RegexOption.IGNORE_CASE
        )
        private val correction = Regex(
            "^(?:update|change|correct) my (?!skill )(.{1,60}?) to (?!include |show |use |start with )(.{1,500})$",
            RegexOption.IGNORE_CASE
        )
        private val recall = Regex(
            "^(?:recall (?:my )?|what is my |what['’]s my |tell me my |do you remember my |" +
                "what do you remember about (?:my )?)(.{1,60})$",
            RegexOption.IGNORE_CASE
        )
        private const val INTERVAL = "(\\d{1,6}|one|a|an) (minute|hour|day|week)s?"
        private val reminderLast = Regex("^remind me to (.{1,180}) in $INTERVAL$", RegexOption.IGNORE_CASE)
        private val reminderFirst = Regex("^remind me in $INTERVAL to (.{1,180})$", RegexOption.IGNORE_CASE)

        fun parse(raw: String): BrainCommand? {
            if (raw.trim().trimEnd('?', '!', '.').equals("Max Brain", ignoreCase = true)) return ListSkills
            val text = raw.trim().trimEnd('?', '!', '.').replace(space, " ").replaceFirst(preamble, "").trim()
            if (text.isEmpty()) return null
            // Even a malformed or partial pasted code stays out of cloud chat.
            if (text.startsWith("MAX1-", ignoreCase = true)) return Clarify
            val q = normalize(text)
            when (q) {
                "start teaching", "teach a skill", "teach max a skill", "show my skills", "list my skills",
                "what skills do you know", "show max brain", "open max brain", "max brain" -> return ListSkills
                "what haven t i finished", "what have i not finished", "what s left", "what is left",
                "what do i still have to do", "show my open tasks", "show my unfinished tasks",
                "what are my open tasks" -> return Recap(BrainStep.OPEN)
                "what have i finished", "what did i finish", "what did i complete", "what have i completed",
                "show my completed tasks" -> return Recap(BrainStep.COMPLETED)
                "recap", "recap my day", "give me a recap", "give me a task recap", "show my tasks",
                "recap my tasks", "what have i finished and what s left" -> return Recap()
            }
            val privateInstruction = privateRequest.containsMatchIn(q)
            if (sensitive.containsMatchIn(q)) return Clarify
            if (text.length > 1600) return if (privateInstruction) Clarify else null
            val fact = if (q.startsWith("remember how to ")) null
                else remember.matchEntire(text) ?: correction.matchEntire(text)
            fact?.let {
                val (key, value) = it.destructured
                return if (normalize(key).isEmpty() || value.isBlank()) Clarify else Fact(key.trim(), value.trim())
            }
            recall.matchEntire(text)?.let { return Recall(it.groupValues[1].trim()) }
            reminderLast.matchEntire(text)?.let {
                val (title, number, unit) = it.destructured
                return reminder(title, number, unit)
            }
            reminderFirst.matchEntire(text)?.let {
                val (number, unit, title) = it.destructured
                return reminder(title, number, unit)
            }
            teach.find(text)?.let { prefix ->
                val replacing = normalize(prefix.value).substringBefore(" ") in setOf("correct", "update", "change")
                val content = text.drop(prefix.value.length)
                val split = divider.find(content) ?: return Clarify
                val name = content.take(split.range.first).trim()
                val instructions = content.drop(split.range.last + 1).replaceFirst(stepLead, "")
                val steps = instructions.split(separator).map { BrainStep.parse(it) ?: return Clarify }
                val plan = SkillPlan(name, steps)
                return try {
                    plan.validate()
                    Teach(plan, replacing)
                } catch (_: IllegalArgumentException) {
                    Clarify
                }
            }
            // Ordinary creative prompts stay in chat. Explicit skill names and
            // personal requests always stay local, including when unmatched.
            if (Regex("^(make|generate|prepare) (me )?(a|an|some) ").containsMatchIn(q) &&
                !Regex("\\b(my|skill|report|routine|recap|facts|tasks|notes|memories|schedule|reminders|saved)\\b").containsMatchIn(q))
                return null
            run.find(text)?.let { prefix ->
                val name = text.drop(prefix.value.length).trim()
                if (name.isNotEmpty()) return Perform(name)
            }
            return if (privateInstruction) Clarify else null
        }

        private fun reminder(title: String, number: String, unit: String): BrainCommand {
            val count = number.toLongOrNull() ?: 1L // Only one, a or an can reach this branch.
            val multiplier = when (unit.lowercase(Locale.ROOT)) {
                "minute" -> 60_000L
                "hour" -> 3_600_000L
                "day" -> 86_400_000L
                "week" -> 604_800_000L
                else -> return Clarify
            }
            val delay = count * multiplier
            return if (delay in 60_000L..31_536_000_000L && title.isNotBlank()) Remind(title.trim(), delay)
            else Clarify
        }
    }
}
