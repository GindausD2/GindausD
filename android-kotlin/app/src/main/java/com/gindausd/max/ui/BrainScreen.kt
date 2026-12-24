@file:OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)

package com.gindausd.max.ui

import android.Manifest
import android.app.DatePickerDialog
import android.app.TimePickerDialog
import android.content.pm.PackageManager
import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import com.gindausd.max.Note
import com.gindausd.max.Reminder
import com.gindausd.max.UserMemory
import com.gindausd.max.brain.*
import com.gindausd.max.data.BrainData
import com.gindausd.max.services.BrainCue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.math.BigDecimal
import java.text.DateFormat
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime
import java.util.Date
import java.util.UUID

private enum class Shelf(val label: String) {
    SKILLS("Skills"), TASKS("Tasks"), FACTS("Facts"), NOTES("Notes")
}

// Keep drafts, prices and report text in memory only, never in the activity's saved state.
private sealed class Page(val title: String, val shelf: Shelf = Shelf.SKILLS) {
    data class Browse(val tab: Shelf) : Page("Max Brain", tab)
    object UseCode : Page("Use a skill code")
    data class Edit(val plan: SkillPlan, val old: BrainSkill? = null, val imported: Boolean = false) :
        Page(if (old == null) "Teach a skill" else "Correct skill")
    data class Review(val id: String) : Page("Saved skill")
    data class Schedule(val skill: BrainSkill) : Page("Schedule weekly")
    data class Run(val skill: BrainSkill, val direct: Boolean = false) : Page("Prepare now")
    data class Output(val body: String) : Page("Your result")
    data class Fact(val name: String, val value: String, val old: UserMemory?) : Page("Review fact", Shelf.FACTS)
    data class Task(val item: Reminder?, val titleText: String = "", val due: Long = 0) : Page("Review task", Shelf.TASKS)
    data class Memo(val item: Note?) : Page("Review note", Shelf.NOTES)
    data class Recap(val step: BrainStep?) : Page("Task recap", Shelf.TASKS)
    data class Recall(val name: String) : Page("Saved fact", Shelf.FACTS)
    object Privacy : Page("Learning & privacy")
}

private fun startPage(data: BrainData, raw: String?): Pair<Page, String?> {
    val home = Page.Browse(Shelf.SKILLS)
    val now = System.currentTimeMillis()
    fun missing() = home to "I couldn’t match that request. Check the skill name and steps."
    return when (val request = raw?.let { BrainCommand.parse(it) }) {
        is BrainCommand.Teach -> {
            val old = data.book.find(request.plan.name, now)
            if (request.replacing != (old != null)) missing()
            else Page.Edit(request.plan.copy(format = old?.plan?.format ?: request.plan.format), old) to null
        }
        is BrainCommand.Perform -> data.book.find(request.name, now)?.let {
            Page.Run(it, direct = true) to null
        } ?: missing()
        is BrainCommand.Fact -> {
            val old = data.facts.firstOrNull { it.key.equals(request.key, true) }
            Page.Fact(request.key, request.value, old) to null
        }
        is BrainCommand.Remind -> Page.Task(null, request.title, now + request.delayMs) to null
        is BrainCommand.Recall -> Page.Recall(request.key) to null
        is BrainCommand.Recap -> Page.Recap(request.step) to null
        BrainCommand.Clarify -> home to "Try “Remember my review day is Friday” or open a saved item to edit it."
        else -> home to null
    }
}

private typealias Update = (BrainData) -> BrainData
private typealias Save = (String, Update) -> Unit

@Composable
fun BrainScreen(
    state: BrainData,
    initialRequest: String?,
    onChange: suspend ((BrainData) -> BrainData) -> Unit,
    onExport: () -> Unit,
    onVoicePage: (BrainCue?) -> Unit = {},
    onBack: () -> Unit
) = key(state.book.owner, initialRequest) {
    // Do not resubmit a typed or dictated request on Activity recreation.
    var opened by rememberSaveable { mutableStateOf(false) }
    val start = remember { startPage(state, if (opened) null else initialRequest) }
    LaunchedEffect(Unit) { opened = true }
    var page by remember { mutableStateOf(start.first) }
    var notice by remember { mutableStateOf(start.second) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (!granted) notice = "Notifications are off. Check your tasks and run history here."
    }

    fun go(next: Page) {
        if (!busy) {
            page = next
            notice = null
        }
    }
    fun back() {
        if (busy) return
        if (page is Page.Browse) onBack() else go(Page.Browse(page.shelf))
    }
    fun commit(message: String, notifications: Boolean = false, result: (() -> String)? = null, update: Update) {
        if (busy) return
        busy = true
        notice = null
        val shelf = page.shelf
        scope.launch {
            try {
                onChange { fresh ->
                    check(fresh.book.owner == state.book.owner)
                    update(fresh)
                }
                page = if (result == null) Page.Browse(shelf) else Page.Output(result())
                notice = message.takeIf { it.isNotBlank() }
                if (notifications && Build.VERSION.SDK_INT >= 33 &&
                    ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                ) permission.launch(Manifest.permission.POST_NOTIFICATIONS)
            } catch (cancel: CancellationException) {
                throw cancel
            } catch (_: IllegalArgumentException) {
                notice = "Check the name, steps and current inputs. This request couldn’t be completed."
            } catch (_: Exception) {
                notice = "Couldn’t confirm the update. Reopen Max Brain to check the current version."
            } finally {
                busy = false
            }
        }
    }

    val save: Save = { message, update -> commit(message, update = update) }
    val schedule: Save = { message, update -> commit(message, notifications = true, update = update) }
    BackHandler { back() }
    LaunchedEffect(page) {
        onVoicePage(when (val current = page) {
            is Page.Edit -> BrainCue.TEACH
            is Page.Recap -> BrainCue.RECAP
            is Page.Task -> BrainCue.REMINDER
            is Page.Fact -> BrainCue.FACT
            is Page.Recall -> if (state.facts.any { it.key.equals(current.name, true) })
                BrainCue.RECALL else BrainCue.MISSING
            is Page.Output -> BrainCue.REPORT
            is Page.Run -> BrainCue.WAITING
            else -> null
        })
    }
    // Only approved category counts are learned. No raw query is saved.
    var observed by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(page) {
        val recap = page as? Page.Recap ?: return@LaunchedEffect
        if (!state.book.learning || observed) return@LaunchedEffect
        observed = true
        try {
            onChange { fresh ->
                check(fresh.book.owner == state.book.owner)
                val steps = recap.step?.let { listOf(it) } ?: listOf(BrainStep.OPEN, BrainStep.COMPLETED)
                fresh.copy(book = steps.fold(fresh.book) { book, step -> book.observe(step) })
            }
        } catch (cancel: CancellationException) {
            throw cancel
        } catch (_: Exception) {
            notice = "Your recap is available. Max couldn’t update suggestions."
        }
    }
    Surface(color = MaterialTheme.colorScheme.background, modifier = Modifier.fillMaxSize()) {
        Box(contentAlignment = Alignment.TopCenter) {
            Column(Modifier.widthIn(max = 680.dp).fillMaxSize().safeDrawingPadding().imePadding()) {
                Row(Modifier.fillMaxWidth().padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = ::back, enabled = !busy) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back")
                    }
                    Text(page.title, Modifier.weight(1f).semantics { heading() },
                        style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
                    if (page is Page.Browse) IconButton(onClick = { go(Page.Privacy) }) {
                        Icon(Icons.Default.Lock, "Learning and privacy")
                    }
                }
                if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
                notice?.let {
                    Text(it, Modifier.padding(horizontal = 20.dp, vertical = 8.dp)
                        .semantics { liveRegion = LiveRegionMode.Polite },
                        color = MaterialTheme.colorScheme.onPrimaryContainer, style = MaterialTheme.typography.bodyMedium)
                }
                key(page) {
                    when (val current = page) {
                        is Page.Browse -> Library(state, current.tab, ::go, save)
                        else -> Column(
                            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(20.dp),
                            verticalArrangement = Arrangement.spacedBy(14.dp)
                        ) {
                            when (current) {
                                Page.UseCode -> UseSkillCode(::go)
                                is Page.Edit -> EditPlan(current, state.book, save)
                                is Page.Review -> ReviewSkill(state.book, current.id, ::go, save)
                                is Page.Schedule -> Weekly(current.skill, schedule)
                                is Page.Run -> RunSkill(current) { prices ->
                                    var text = ""
                                    commit("", result = { text }) { fresh ->
                                        val run = fresh.book.execute(current.skill.id, current.skill.version,
                                            fresh.context(prices), System.currentTimeMillis())
                                        text = run.text
                                        fresh.copy(book = run.book)
                                    }
                                }
                                is Page.Output -> SelectionContainer { Text(current.body) }
                                is Page.Recap -> SelectionContainer { Text(state.context().recap(current.step)) }
                                is Page.Recall -> {
                                    val fact = state.facts.firstOrNull { it.key.equals(current.name, true) }
                                    Title(fact?.key ?: "No matching fact")
                                    if (fact != null) SelectionContainer { Text(fact.value) }
                                    MainButton(if (fact == null) "Save this fact" else "Edit fact") {
                                        go(Page.Fact(current.name, fact?.value.orEmpty(), fact))
                                    }
                                }
                                is Page.Fact -> EditFact(current, state.facts, save)
                                is Page.Task -> EditTask(current, save, schedule)
                                is Page.Memo -> EditNote(current.item, save)
                                Page.Privacy -> Privacy(state.book, save, onExport)
                                else -> Unit
                            }
                            Spacer(Modifier.height(16.dp))
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun Library(data: BrainData, tab: Shelf, go: (Page) -> Unit, save: Save) {
    val book = data.book
    val now = System.currentTimeMillis()
    val skills = book.skills.filter { it.active(now) && it.id !in book.tombstones }
    val tasks = remember(data.tasks) {
        data.tasks.sortedWith(compareBy<Reminder> { it.completed }.thenByDescending { it.priority }
            .thenBy { if (it.fireDate == 0L) Long.MAX_VALUE else it.fireDate })
    }
    val notes = remember(data.notes) { data.notes.sortedByDescending { it.updatedAt } }
    LazyColumn(contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        item {
            Choices(Shelf.entries, tab, { it.label }) { go(Page.Browse(it)) }
        }
        item {
            val (heading, detail, action) = when (tab) {
                Shelf.SKILLS -> Triple("Teach Max once", "Try “Teach my weekly report to include open tasks and completed tasks.” Review the steps before saving.", "Teach a skill")
                Shelf.TASKS -> Triple("${tasks.count { !it.completed }} open · ${tasks.count { it.completed }} done",
                    "Use the checkboxes to update your recap. Tap a task to set a reminder.", "Add a task")
                Shelf.FACTS -> Triple("What Max remembers", "Save a preference like “Review day” and ask “What is my review day?”", "Add a fact")
                Shelf.NOTES -> Triple("Notes & ideas", "Mark a note as an idea to include it in your next ideas report.", "Write a note")
            }
            Panel(highlight = true) {
                Title(heading)
                Hint(detail)
                MainButton(action) {
                    go(when (tab) {
                        Shelf.SKILLS -> Page.Edit(SkillPlan("", emptyList()))
                        Shelf.TASKS -> Page.Task(null)
                        Shelf.FACTS -> Page.Fact("", "", null)
                        Shelf.NOTES -> Page.Memo(null)
                    })
                }
                if (tab == Shelf.SKILLS) {
                    OutlinedButton(onClick = { go(Page.UseCode) }, modifier = Modifier.fillMaxWidth()) {
                        Text("Use a skill code")
                    }
                }
                if (tab == Shelf.TASKS && tasks.isNotEmpty()) {
                    TextButton(onClick = { go(Page.Recap(null)) }) { Text("View recap") }
                }
            }
        }
        when (tab) {
            Shelf.SKILLS -> {
                book.suggestion()?.let { suggestion ->
                    item {
                        Panel {
                            Title("Suggested routine")
                            Hint(suggestion.steps.joinToString(" → ") { it.label })
                            FlowRow {
                                TextButton(onClick = { go(Page.Edit(suggestion)) }) { Text("Review") }
                                TextButton(onClick = {
                                    save("Suggestion dismissed.") { it.copy(book = it.book.dismissSuggestion()) }
                                }) { Text("Dismiss") }
                            }
                        }
                    }
                }
                if (skills.isNotEmpty()) item { Title("Saved skills") }
                items(skills, key = { it.id }) { skill ->
                    val next = skill.nextRun?.let { "Weekly · " + whenText(it) } ?: skill.plan.format.label
                    Entry(skill.plan.name, next + "\n" + skill.plan.steps.joinToString(" → ") { it.label }) {
                        go(Page.Review(skill.id))
                    }
                }
            }
            Shelf.TASKS -> items(tasks, key = { it.id }) { task ->
                Surface(shape = RoundedCornerShape(18.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(checked = task.completed, onCheckedChange = { done ->
                            save(if (done) "Task completed." else "Task reopened.") { fresh ->
                                check(task in fresh.tasks)
                                // Reopening never revives a previous notification.
                                fresh.copy(tasks = fresh.tasks.map {
                                    if (it == task) it.copy(completed = done, fireDate = 0L) else it
                                })
                            }
                        }, modifier = Modifier.semantics { contentDescription = (if (task.completed) "Reopen " else "Complete ") + task.title })
                        Column(Modifier.weight(1f).clickable { go(Page.Task(task)) }.padding(14.dp)) {
                            Text(task.title, fontWeight = FontWeight.SemiBold)
                            val status = when {
                                task.completed -> "Completed"
                                task.fireDate > 0 -> whenText(task.fireDate)
                                else -> "Open"
                            }
                            Hint(if (task.priority && !task.completed) "Priority · $status" else status)
                        }
                    }
                }
            }
            Shelf.FACTS -> items(data.facts, key = { it.key }) { fact ->
                Entry(fact.key, fact.value) { go(Page.Fact(fact.key, fact.value, fact)) }
            }
            Shelf.NOTES -> items(notes, key = { it.id }) { note ->
                Entry(note.title, (if (note.idea) "Idea · " else "") + note.content) { go(Page.Memo(note)) }
            }
        }
        item {
            TextButton(onClick = { go(Page.Privacy) }) {
                Icon(Icons.Default.Lock, null, Modifier.size(18.dp))
                Spacer(Modifier.width(8.dp))
                Text("Learning & privacy")
            }
        }
    }
}

@Composable
private fun UseSkillCode(go: (Page) -> Unit) {
    var code by remember { mutableStateOf("") }
    var invalid by remember { mutableStateOf(false) }
    Title("Copy steps from another device")
    Hint("Open a saved skill on the other device and choose Show skill code. Enter the uppercase code here.")
    OutlinedTextField(
        value = code,
        onValueChange = {
            invalid = it.length > 32
            code = if (invalid) "" else it
        },
        label = { Text("Skill code") }, modifier = Modifier.fillMaxWidth(),
        singleLine = true, isError = invalid, shape = RoundedCornerShape(16.dp),
        keyboardOptions = KeyboardOptions(
            keyboardType = KeyboardType.Ascii, capitalization = KeyboardCapitalization.Characters
        )
    )
    if (invalid) Text("Check the skill code and try again.",
        Modifier.semantics { liveRegion = LiveRegionMode.Polite }, color = MaterialTheme.colorScheme.error)
    Hint("Only the format and ordered section types transfer. You’ll name and approve a separate copy here. Changes and deletions won’t sync.")
    MainButton("Review steps", code.isNotBlank()) {
        try {
            go(Page.Edit(SkillTemplate.decode(code), imported = true))
        } catch (_: IllegalArgumentException) {
            invalid = true
        }
    }
}

@Composable
private fun EditPlan(page: Page.Edit, book: BrainBook, save: Save) {
    var plan by remember { mutableStateOf(page.plan) }
    val old = page.old
    if (page.imported) Hint("Name your copy and review the steps. Saving won’t run or schedule the skill.")
    Field("Skill name", plan.name, 60) { plan = plan.copy(name = it) }
    Hint("Use letters, spaces, apostrophes or hyphens. Leave out secrets and temporary details.")
    Title("Choose a format")
    Choices(BrainFormat.entries, plan.format, { it.label }) { plan = plan.copy(format = it) }
    Title("Build your sequence")
    Hint("Choose in order. Tap a step again to remove it.")
    Panel {
        BrainStep.entries.forEach { step ->
            val order = plan.steps.indexOf(step)
            val label = if (order < 0) step.label else "${order + 1} · ${step.label}"
            CheckRow(label, order >= 0) { checked ->
                plan = plan.copy(steps = if (checked) plan.steps + step else plan.steps - step)
            }
        }
    }
    val candidate = plan.copy(name = plan.name.trim())
    val valid = runCatching { candidate.validate() }.isSuccess
    val duplicate = book.find(candidate.name, System.currentTimeMillis())?.let { it.id != old?.id } == true
    Panel(highlight = true) {
        Title("Review access")
        Text(plan.steps.joinToString(" → ") { it.label }.ifEmpty { "Choose at least one step." })
        Hint("Max will read current entries for these steps on this device. Nothing will be sent or purchased.")
        if (old?.nextRun != null) Hint("Saving this correction also stops the old weekly schedule.")
        if (duplicate) Hint("A skill already has this name. Edit that skill or choose another name.")
        if (!valid && candidate.name.isNotEmpty() && candidate.steps.isNotEmpty()) {
            Hint("Try a descriptive name like Weekly report without a payment or sending instruction.")
        }
        MainButton(if (old == null) "Approve and save skill" else "Save correction", valid && !duplicate) {
            save("Saved. Ask Max to prepare this skill by name.") { data ->
                data.copy(book = data.book.approve(candidate, old?.id, old?.version, System.currentTimeMillis()))
            }
        }
    }
}

@Composable
private fun ReviewSkill(book: BrainBook, id: String, go: (Page) -> Unit, save: Save) {
    val skill = book.skills.firstOrNull { it.id == id }
    if (skill == null || skill.id in book.tombstones || !skill.active(System.currentTimeMillis())) {
        Hint("This skill is no longer available.")
        return
    }
    val plan = skill.plan
    var showCode by remember(skill.id, skill.version) { mutableStateOf(false) }
    Title(plan.name)
    Hint("${plan.format.label} · Version ${skill.version} · ${skill.confidence}")
    skill.expires?.let { Hint("Expires " + whenText(it)) }
    Panel {
        plan.steps.forEachIndexed { index, step -> Text("${index + 1}   ${step.label}") }
        MainButton("Prepare now") { go(Page.Run(skill, direct = true)) }
        TextButton(onClick = { go(Page.Edit(plan, skill)) }) { Text("Edit steps") }
        OutlinedButton(onClick = { showCode = !showCode }) {
            Text(if (showCode) "Hide skill code" else "Show skill code")
        }
        if (showCode) {
            SelectionContainer {
                Text(SkillTemplate.encode(plan), Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.titleLarge)
            }
            Hint("On another device, open Skills and choose Use a skill code. The code reveals only the format and ordered section types. Your skill name, entries, permissions, history and schedule stay here.")
            Hint("Each copy needs approval. Changes and deletions won’t sync.")
        }
    }
    val nextRun = skill.nextRun
    if (nextRun != null) {
        Panel {
            Title("Weekly on this device")
            Hint("Next due " + whenText(nextRun))
            OutlinedButton(onClick = {
                save("Weekly runs stopped.") { it.copy(book = it.book.cancel(skill.id)) }
            }) { Text("Stop weekly runs") }
        }
    } else if (BrainStep.COMPARISON !in plan.steps) {
        if (book.proactive) {
            OutlinedButton(onClick = { go(Page.Schedule(skill)) }) { Text("Set a weekly schedule") }
        } else {
            TextButton(onClick = { go(Page.Privacy) }) { Text("Enable weekly runs in privacy settings") }
        }
    }
    if (skill.receipts.isNotEmpty()) {
        Title("Run history")
        skill.receipts.asReversed().forEach { run ->
            val type = if (run.occurrence == null) "Manual" else "Weekly"
            Hint("${whenText(run.at)} · $type · v${run.version} · ${run.count} entries")
        }
    }
    if (skill.history.isNotEmpty()) {
        Title("Previous versions")
        skill.history.asReversed().forEach {
            Text("v${it.version} · ${it.plan.name} · ${it.plan.format.label}")
            Hint(it.plan.steps.joinToString(" → ") { step -> step.label } + "\n" + whenText(it.approvedAt))
        }
    }
    DeleteButton("skill", "This removes its versions, run history and schedule.") {
        save("Skill deleted.") {
            check(skill in it.book.skills)
            it.copy(book = it.book.delete(skill.id, System.currentTimeMillis()))
        }
    }
}

@Composable
private fun RunSkill(page: Page.Run, run: (PricePair?) -> Unit) {
    val plan = page.skill.plan
    Title(plan.name)
    Hint(plan.steps.joinToString(" → ") { it.label })
    if (BrainStep.COMPARISON !in plan.steps) {
        LaunchedEffect(Unit) { if (page.direct) run(null) }
        MainButton("Prepare now") { run(null) }
        return
    }
    var currency by remember { mutableStateOf("NGN") }
    var current by remember { mutableStateOf("") }
    var alternative by remember { mutableStateOf("") }
    var same by remember { mutableStateOf(false) }
    Hint("Enter both monthly prices in the same currency, for example 24.99. These amounts stay out of the skill and run history.")
    Choices(listOf("NGN", "USD", "EUR", "GBP", "CAD"), currency, { it }) { currency = it; same = false }
    Field("Current price ($currency)", current, 11, decimal = true) { current = it; same = false }
    Field("Alternative price ($currency)", alternative, 11, decimal = true) { alternative = it; same = false }
    CheckRow("Both offers have the same monthly terms", same) { same = it }
    fun minor(value: String): Long? {
        if (!value.matches(Regex("""\d{1,8}(\.\d{1,2})?"""))) return null
        return BigDecimal(value).movePointRight(2).longValueExact().takeIf { it <= 1_000_000_000L }
    }
    val prices = minor(current)?.let { a -> minor(alternative)?.let { b -> PricePair(currency, a, b, same) } }
    MainButton("Compare and prepare", same && prices != null) { if (prices != null) run(prices) }
}

@Composable
private fun Weekly(skill: BrainSkill, save: Save) {
    var first by remember { mutableStateOf(tomorrow()) }
    Title(skill.plan.name + " · v" + skill.version)
    Hint("Max will read these entries weekly on this device. It will never send a draft or make a purchase.")
    Text(skill.plan.steps.joinToString(" → ") { it.label })
    TimeChoice(first) { first = it }
    Hint("The schedule follows ${ZoneId.systemDefault().id}. Android may delay background work. Stop runs in the saved skill at any time.")
    val allowed = first > System.currentTimeMillis() && skill.active(first)
    if (!allowed) Hint("Choose a future time before this skill expires.")
    MainButton("Approve weekly runs", allowed) {
        val chosen = first
        save("Weekly runs enabled.") { fresh ->
            fresh.copy(book = fresh.book.weekly(skill.id, skill.version, chosen, System.currentTimeMillis()))
        }
    }
}

@Composable
private fun EditFact(page: Page.Fact, facts: List<UserMemory>, save: Save) {
    val old = page.old
    var name by remember { mutableStateOf(page.name) }
    var value by remember { mutableStateOf(page.value) }
    Field("Fact name", name, 60) { name = it }
    Field("What should Max remember?", value, 500, lines = 3) { value = it }
    if (old != null && value.trim() != old.value) {
        Panel { Hint("Previously saved"); Text(old.value) }
    }
    val duplicate = facts.any { it != old && it.key.equals(name.trim(), true) }
    val safe = remember(name, value) {
        BrainCommand.parse("Remember " + name.trim() + " is " + value.trim()) is BrainCommand.Fact
    }
    Hint(if (duplicate) "That name is already saved. Open that fact to edit it."
        else "Keep passwords, access codes and payment details out of saved facts.")
    MainButton(if (old == null) "Approve and remember" else "Save correction",
        name.isNotBlank() && value.isNotBlank() && safe && !duplicate) {
        val item = UserMemory(key = name.trim(), value = value.trim())
        save("Fact saved.") { fresh ->
            check(old == null || old in fresh.facts)
            val remaining = fresh.facts.filterNot { it == old }
            check(remaining.none { it.key.equals(item.key, true) })
            fresh.copy(facts = listOf(item) + remaining)
        }
    }
    if (old != null) DeleteButton("fact") {
        save("Fact deleted.") { fresh ->
            check(old in fresh.facts)
            fresh.copy(facts = fresh.facts - old)
        }
    }
}

@Composable
private fun EditTask(page: Page.Task, save: Save, schedule: Save) {
    val old = page.item
    var title by remember { mutableStateOf(old?.title ?: page.titleText) }
    var detail by remember { mutableStateOf(old?.body.orEmpty()) }
    var priority by remember { mutableStateOf(old?.priority ?: false) }
    var done by remember { mutableStateOf(old?.completed ?: false) }
    var due by remember { mutableStateOf(old?.fireDate ?: page.due) }
    Field("Task", title, 160) { title = it }
    Field("Details (optional)", detail, 5000, lines = 2) { detail = it }
    CheckRow("Completed", done) { done = it }
    if (!done) {
        CheckRow("Make this a priority", priority) { priority = it }
        CheckRow("Remind me", due > 0) { due = if (it) tomorrow() else 0 }
        if (due > 0) {
            TimeChoice(due) { due = it }
            Hint(if (due <= System.currentTimeMillis()) "Choose a future time or turn off the reminder."
                else "Android may delay reminder delivery.")
        }
    }
    if (title.length > 160) Hint("Please shorten the task to 160 characters.")
    val remind = !done && due > 0
    MainButton(if (remind) "Confirm reminder" else "Save task",
        title.isNotBlank() && title.length <= 160 && (!remind || due > System.currentTimeMillis())) {
        val now = System.currentTimeMillis()
        val task = Reminder(
            id = old?.id ?: UUID.randomUUID().toString(), title = title.trim(), body = detail.trim(),
            fireDate = if (remind) due else 0L, createdAt = old?.createdAt ?: now, completed = done, priority = priority
        )
        val write = if (remind) schedule else save
        write(if (remind) "Reminder saved." else "Task saved.") { fresh ->
            check(old == null || old in fresh.tasks)
            require(!remind || task.fireDate > System.currentTimeMillis())
            fresh.copy(tasks = listOf(task) + fresh.tasks.filterNot { it == old })
        }
    }
    if (old != null) DeleteButton("task", "Any reminder for this task will stop.") {
        save("Task deleted.") { fresh ->
            check(old in fresh.tasks)
            fresh.copy(tasks = fresh.tasks - old)
        }
    }
}

@Composable
private fun EditNote(old: Note?, save: Save) {
    var title by remember { mutableStateOf(old?.title.orEmpty()) }
    var content by remember { mutableStateOf(old?.content.orEmpty()) }
    var idea by remember { mutableStateOf(old?.idea ?: false) }
    Field("Title", title, 160) { title = it }
    Field("Note", content, 5000, lines = 5) { content = it }
    CheckRow("Mark as an idea", idea) { idea = it }
    MainButton("Save note", title.isNotBlank() && content.isNotBlank()) {
        val item = Note(
            id = old?.id ?: UUID.randomUUID().toString(), title = title.trim(), content = content.trim(),
            createdAt = old?.createdAt ?: System.currentTimeMillis(), idea = idea
        )
        save("Note saved.") { fresh ->
            check(old == null || old in fresh.notes)
            fresh.copy(notes = listOf(item) + fresh.notes.filterNot { it == old })
        }
    }
    if (old != null) DeleteButton("note") {
        save("Note deleted.") { fresh ->
            check(old in fresh.notes)
            fresh.copy(notes = fresh.notes - old)
        }
    }
}

@Composable
private fun Privacy(book: BrainBook, save: Save, onExport: () -> Unit) {
    var learning by remember(book.learning) { mutableStateOf(book.learning) }
    var proactive by remember(book.proactive) { mutableStateOf(book.proactive) }
    var retention by remember(book.retentionDays) { mutableStateOf(book.retentionDays) }
    var askExport by remember { mutableStateOf(false) }
    Panel {
        Title("Personal learning")
        CheckRow("Learn repeated requests", learning) { learning = it }
        Hint("Count repeated recap categories on this device. Turning this off clears the counts.")
        CheckRow("Allow suggestions and schedules", proactive) { proactive = it }
        Hint("Each new routine needs your approval. Turning this off stops all weekly runs.")
    }
    Panel {
        Title("Keep new skills for")
        Choices(listOf(30, 90, 365, null), retention, { days ->
            days?.let { "$it days" } ?: "Until deleted"
        }) { retention = it }
        Hint("This applies to future skills only. Existing records keep their current settings.")
    }
    val changed = learning != book.learning || proactive != book.proactive || retention != book.retentionDays
    MainButton(if (!proactive && book.proactive) "Save and stop weekly runs" else "Save preferences", changed) {
        val values = Triple(learning, proactive, retention)
        save("Preferences saved.") { data ->
            check(book == data.book)
            data.copy(book = data.book.settings(values.first, values.second, values.third))
        }
    }
    OutlinedButton(onClick = { askExport = true }, modifier = Modifier.fillMaxWidth()) { Text("Export Max Brain") }
    if (askExport) AlertDialog(
        onDismissRequest = { askExport = false },
        title = { Text("Export your private data?") },
        text = { Text("The file contains personal information in readable form. Choose a private location. Deleting records in Max won’t delete exported copies.") },
        confirmButton = { TextButton(onClick = { askExport = false; onExport() }) { Text("Choose location") } },
        dismissButton = { TextButton(onClick = { askExport = false }) { Text("Cancel") } }
    )
}

@Composable
private fun Panel(highlight: Boolean = false, content: @Composable ColumnScope.() -> Unit) {
    Surface(
        color = if (highlight) MaterialTheme.colorScheme.secondaryContainer else MaterialTheme.colorScheme.surface,
        shape = RoundedCornerShape(22.dp),
        modifier = Modifier.fillMaxWidth()
    ) {
        Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(8.dp), content = content)
    }
}

@Composable
private fun Entry(title: String, detail: String, click: () -> Unit) {
    Surface(shape = RoundedCornerShape(18.dp), modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.clickable(role = Role.Button, onClick = click).padding(18.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(title, fontWeight = FontWeight.SemiBold)
                Text(detail, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 3, overflow = TextOverflow.Ellipsis)
            }
            Icon(Icons.Default.ChevronRight, contentDescription = null)
        }
    }
}

@Composable
private fun Title(value: String) {
    Text(value, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleMedium,
        fontWeight = FontWeight.SemiBold)
}

@Composable
private fun Hint(value: String) {
    Text(value, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
}

@Composable
private fun MainButton(title: String, enabled: Boolean = true, action: () -> Unit) {
    Button(onClick = action, enabled = enabled, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
        colors = ButtonDefaults.buttonColors(contentColor = Color.Black)) {
        Text(title, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
private fun Field(
    label: String, value: String, limit: Int, lines: Int = 1, decimal: Boolean = false, changed: (String) -> Unit
) {
    OutlinedTextField(
        value = value, onValueChange = { if (it.length <= limit || it.length < value.length) changed(it) },
        label = { Text(label) }, modifier = Modifier.fillMaxWidth(),
        singleLine = lines == 1, minLines = lines, maxLines = if (lines == 1) 1 else 10,
        shape = RoundedCornerShape(16.dp),
        keyboardOptions = KeyboardOptions(keyboardType = if (decimal) KeyboardType.Decimal else KeyboardType.Text)
    )
}

@Composable
private fun <T> Choices(items: List<T>, active: T, label: (T) -> String, select: (T) -> Unit) {
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        items.forEach { item ->
            FilterChip(selected = item == active, onClick = { select(item) }, label = { Text(label(item)) })
        }
    }
}

@Composable
private fun CheckRow(title: String, checked: Boolean, change: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp)
        .toggleable(value = checked, role = Role.Checkbox, onValueChange = change),
        verticalAlignment = Alignment.CenterVertically) {
        Checkbox(checked, onCheckedChange = null)
        Spacer(Modifier.width(12.dp))
        Text(title)
    }
}

private fun whenText(millis: Long): String =
    DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(millis))

private fun tomorrow(): Long =
    ZonedDateTime.now().plusDays(1).withHour(9).withMinute(0).withSecond(0).withNano(0).toInstant().toEpochMilli()

@Composable
private fun TimeChoice(value: Long, onChange: (Long) -> Unit) {
    val context = LocalContext.current
    val chosen = Instant.ofEpochMilli(value).atZone(ZoneId.systemDefault())
    Text(whenText(value), fontWeight = FontWeight.SemiBold)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        OutlinedButton(onClick = {
            DatePickerDialog(context, { _, year, month, day ->
                val date = java.time.LocalDate.of(year, month + 1, day)
                onChange(date.atTime(chosen.toLocalTime()).atZone(chosen.zone).toInstant().toEpochMilli())
            }, chosen.year, chosen.monthValue - 1, chosen.dayOfMonth).apply {
                datePicker.minDate = System.currentTimeMillis()
            }.show()
        }) { Text("Choose date") }
        OutlinedButton(onClick = {
            TimePickerDialog(context, { _, hour, minute ->
                onChange(chosen.withHour(hour).withMinute(minute).withSecond(0).withNano(0).toInstant().toEpochMilli())
            }, chosen.hour, chosen.minute, android.text.format.DateFormat.is24HourFormat(context)).show()
        }) { Text("Choose time") }
    }
}

@Composable
private fun DeleteButton(type: String, message: String = "This removes the saved $type from Max Brain.", remove: () -> Unit) {
    var showing by remember { mutableStateOf(false) }
    val danger = Color(0xFFFFB4AB)
    TextButton(onClick = { showing = true }) { Text("Delete $type", color = danger) }
    if (showing) AlertDialog(
        onDismissRequest = { showing = false },
        title = { Text("Delete this $type?") },
        text = { Text(message) },
        confirmButton = { TextButton(onClick = { showing = false; remove() }) { Text("Delete", color = danger) } },
        dismissButton = { TextButton(onClick = { showing = false }) { Text("Keep") } }
    )
}
