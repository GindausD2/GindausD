package com.gindausd.max.ui

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.withResumed
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.gindausd.max.*
import com.gindausd.max.R
import com.gindausd.max.ui.components.OrbView
import com.gindausd.max.ui.components.TranscriptBubble
import com.gindausd.max.viewmodels.BrainLaunch
import com.gindausd.max.viewmodels.HomeViewModel

@Composable
fun HomeScreen(
    onNavigateToSettings: () -> Unit,
    onNavigateToHistory: () -> Unit,
    onBrain: (BrainLaunch?) -> Unit,
    viewModel: HomeViewModel = viewModel()
) {
    val context = LocalContext.current
    val messages by viewModel.messages.collectAsStateWithLifecycle()
    val state by viewModel.conversationState.collectAsStateWithLifecycle()
    val draft by viewModel.draft.collectAsStateWithLifecycle()
    val image by viewModel.image.collectAsStateWithLifecycle()
    val error by viewModel.errorMessage.collectAsStateWithLifecycle()
    val brain by viewModel.brain.collectAsStateWithLifecycle()
    val shortcut by AppEvents.listen.collectAsStateWithLifecycle()
    val list = rememberLazyListState()
    val focus = LocalFocusManager.current
    val lifecycle = androidx.compose.ui.platform.LocalLifecycleOwner.current.lifecycle
    val idle = state == ConversationState.IDLE
    val tint = MaterialTheme.colorScheme.primary
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted && lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) viewModel.listenWhenResumed(lifecycle)
    }
    val select = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        uri?.let { viewModel.selectPhoto(it) }
    }
    fun listen() {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED) viewModel.listen()
        else permission.launch(Manifest.permission.RECORD_AUDIO)
    }
    fun send() { focus.clearFocus(); viewModel.submit() }
    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP) viewModel.stop()
            if (event == Lifecycle.Event.ON_RESUME) viewModel.restoreHistory()
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer); viewModel.stop() }
    }
    LaunchedEffect(shortcut) {
        val request = shortcut ?: return@LaunchedEffect
        AppEvents.listen.value = null
        lifecycle.withResumed { if (request.current() && idle) listen() }
    }
    LaunchedEffect(brain) {
        val command = brain ?: return@LaunchedEffect
        viewModel.handledBrain()
        focus.clearFocus()
        onBrain(command)
    }
    LaunchedEffect(messages.size, messages.lastOrNull()?.isStreaming) {
        if (messages.isNotEmpty()) list.scrollToItem(messages.lastIndex)
    }

    Box(Modifier.fillMaxSize().safeDrawingPadding().imePadding(), contentAlignment = Alignment.TopCenter) {
        Column(Modifier.widthIn(max = 760.dp).fillMaxSize().padding(horizontal = 14.dp)) {
            Row(Modifier.fillMaxWidth().heightIn(min = 56.dp), verticalAlignment = Alignment.CenterVertically) {
                Image(painterResource(R.drawable.max_logo), null, Modifier.size(44.dp))
                Text("Max", Modifier.padding(start = 6.dp).weight(1f), style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold)
                IconButton(onClick = { viewModel.newChat() }, enabled = idle) { Icon(Icons.Default.EditNote, "New chat") }
                IconButton(onClick = onNavigateToHistory, enabled = idle) { Icon(Icons.Default.History, "Conversation history") }
                IconButton(onClick = onNavigateToSettings) { Icon(Icons.Default.Settings, "Settings") }
            }
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                FilledTonalButton(onClick = { onBrain(null) }, enabled = idle) {
                    Icon(Icons.Default.Psychology, null, Modifier.size(20.dp))
                    Text("Max Brain", Modifier.padding(start = 6.dp))
                }
                Spacer(Modifier.weight(1f))
                TextButton(onClick = { onBrain(BrainLaunch("Recap my tasks")) }, enabled = idle) { Text("My tasks") }
            }
            if (messages.isEmpty()) {
                Column(Modifier.fillMaxWidth().weight(1f).verticalScroll(rememberScrollState()).padding(vertical = 20.dp),
                    verticalArrangement = Arrangement.Center) {
                    Text("What’s on your mind?", fontWeight = FontWeight.SemiBold,
                        style = MaterialTheme.typography.headlineMedium)
                    Text("Start with a task, a fact or a routine.", style = MaterialTheme.typography.bodyLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(vertical = 12.dp))
                    listOf("Teach a weekly report" to "Teach my weekly report to include open tasks and completed tasks.",
                        "Remember a preference" to "Remember my review day is Friday",
                        "Remind me about groceries" to "Remind me to buy groceries in 30 minutes").forEach { (label, phrase) ->
                        TextButton(enabled = idle, onClick = { viewModel.draft.value = phrase }) {
                            Icon(Icons.Default.NorthWest, null, Modifier.size(16.dp))
                            Text(label, Modifier.padding(start = 10.dp))
                        }
                    }
                }
            } else LazyColumn(Modifier.weight(1f).fillMaxWidth(), state = list) {
                items(messages, key = { it.id }) { TranscriptBubble(it) }
            }
            error?.let { notice ->
                Row(Modifier.fillMaxWidth().heightIn(max = 108.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(notice, Modifier.weight(1f).verticalScroll(rememberScrollState()).semantics {
                        liveRegion = LiveRegionMode.Polite
                    }, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    IconButton(onClick = viewModel::dismissError) { Icon(Icons.Default.Close, "Dismiss") }
                }
            }
            if (!idle) {
                val status = when (state) {
                    ConversationState.LISTENING -> "Listening"
                    ConversationState.THINKING -> "Thinking"
                    ConversationState.SPEAKING -> "Speaking"
                    else -> "Ready"
                }
                Surface(color = Color.Black, shape = CircleShape, modifier = Modifier.align(Alignment.CenterHorizontally)) {
                    Row(Modifier.padding(horizontal = 18.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Image(painterResource(R.drawable.max_logo), null, Modifier.size(28.dp))
                        Text(status, Modifier.padding(horizontal = 10.dp).semantics { liveRegion = LiveRegionMode.Polite }, color = Color(0xFF8BD7FF))
                        if (state == ConversationState.LISTENING) {
                            TextButton(onClick = viewModel::finishListening) {
                                Text("Finish", color = Color(0xFFA7ECCC))
                            }
                        } else Text("LIVE", style = MaterialTheme.typography.labelSmall, color = Color(0xFFA7ECCC))
                    }
                }
            }
            image?.let {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Image(it.asImageBitmap(), "Selected photo", Modifier.size(54.dp))
                    Text("Attach to this message", Modifier.weight(1f).padding(start = 12.dp))
                    IconButton(onClick = { viewModel.image.value = null }, enabled = idle) { Icon(Icons.Default.Close, "Remove photo") }
                }
            }
            Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(
                    value = draft, onValueChange = { viewModel.draft.value = it.take(12000) },
                    modifier = Modifier.weight(1f), enabled = idle,
                    placeholder = { Text("Message Max") }, maxLines = 4,
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
                    keyboardActions = KeyboardActions(onSend = { send() }), shape = RoundedCornerShape(25.dp),
                    leadingIcon = { IconButton(onClick = { select.launch("image/*") }, enabled = idle) {
                        Icon(Icons.Default.Add, "Attach a photo")
                    } },
                    trailingIcon = {
                        if (draft.isNotBlank() || image != null)
                            IconButton(onClick = { send() }, enabled = idle) { Icon(Icons.AutoMirrored.Filled.Send, "Send", tint = tint) }
                    }
                )
                Spacer(Modifier.width(8.dp))
                IconButton(modifier = Modifier.size(58.dp).semantics {
                    contentDescription = when (state) {
                        ConversationState.IDLE -> "Talk to Max"
                        ConversationState.LISTENING -> "Cancel recording"
                        else -> "Stop Max"
                    }
                }, onClick = { if (idle) listen() else viewModel.stop() }) {
                    Box(contentAlignment = Alignment.Center) {
                        OrbView(state = OrbState.valueOf(state.name), sizeDp = 54.dp)
                        Icon(if (idle) Icons.Default.Mic else Icons.Default.Stop, null, tint = Color(0xFF092031))
                    }
                }
            }
        }
    }
}
