package com.gindausd.max.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.gindausd.max.ui.components.MaxBrandImage
import kotlinx.coroutines.launch

private data class Lesson(val title: String, val detail: String, val example: String, val outcome: String)

private val lessons = listOf(
    Lesson(
        "Teach Max a routine",
        "Start with a name and the steps you want. Try typing this request.",
        "Teach my weekly report to include open tasks and completed tasks.",
        "Check the steps before approving. Max saves the routine on this device."
    ),
    Lesson(
        "Ask again by name",
        "A saved routine uses your current entries each time you run it.",
        "Max, prepare my weekly report.",
        "You can edit the steps in Max Brain. Saving a correction stops any previous weekly schedule."
    ),
    Lesson(
        "Keep track of promises",
        "Use a reminder for a task you want to come back to.",
        "Remind me to buy groceries in 2 hours.",
        "Review the date and time before confirming. Allow notifications to receive reminders."
    ),
    Lesson(
        "Choose what Max learns",
        "Save a preference once, then ask Max to recall it later.",
        "Remember my review day is Thursday.",
        "You can review, change or delete facts in Max Brain. Learning from repeated requests and cloud chat are optional."
    )
)

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun OnboardingScreen(onComplete: () -> Unit) {
    val pager = rememberPagerState(pageCount = { lessons.size })
    val scope = rememberCoroutineScope()
    val colors = MaterialTheme.colorScheme

    fun previous() {
        if (pager.currentPage == 0) onComplete()
        else scope.launch { pager.animateScrollToPage((pager.currentPage - 1).coerceAtLeast(0)) }
    }

    BackHandler { previous() }
    HorizontalPager(
        state = pager,
        modifier = Modifier.fillMaxSize().background(colors.background).safeDrawingPadding()
    ) { index ->
        val lesson = lessons[index]
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            Column(
                modifier = Modifier.widthIn(max = 500.dp).fillMaxWidth().verticalScroll(rememberScrollState())
                    .padding(horizontal = 24.dp, vertical = 16.dp),
                verticalArrangement = Arrangement.spacedBy(20.dp)
            ) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    if (index > 0) IconButton(onClick = ::previous) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, "Previous example", tint = colors.onBackground)
                    }
                    Text("${index + 1} of ${lessons.size}", color = colors.onSurfaceVariant,
                        style = MaterialTheme.typography.labelLarge, modifier = Modifier.weight(1f))
                    if (index < lessons.lastIndex) TextButton(onClick = onComplete) { Text("Skip") }
                }
                MaxBrandImage(Modifier.size(88.dp, 48.dp))
                Text(
                    lesson.title, Modifier.semantics { heading() }, color = colors.onBackground,
                    style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.Bold
                )
                Text(lesson.detail, color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodyLarge)
                Surface(
                    color = colors.secondaryContainer, contentColor = colors.onSecondaryContainer,
                    shape = RoundedCornerShape(22.dp), modifier = Modifier.fillMaxWidth()
                ) {
                    Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("Example", style = MaterialTheme.typography.labelLarge, color = colors.primary)
                        Text("“${lesson.example}”", style = MaterialTheme.typography.titleMedium)
                    }
                }
                Text(lesson.outcome, style = MaterialTheme.typography.bodyMedium, color = colors.onSurfaceVariant)
                Button(
                    onClick = {
                        if (index == lessons.lastIndex) onComplete()
                        else scope.launch { pager.animateScrollToPage(index + 1) }
                    },
                    modifier = Modifier.fillMaxWidth().heightIn(min = 54.dp),
                    enabled = !pager.isScrollInProgress
                ) {
                    Text(if (index == lessons.lastIndex) "Done" else "Next", fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}
