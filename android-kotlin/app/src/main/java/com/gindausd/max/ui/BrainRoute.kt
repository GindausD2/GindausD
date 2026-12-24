package com.gindausd.max.ui

import android.widget.Toast
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.Alignment
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.withResumed
import com.gindausd.max.brain.BrainCommand
import com.gindausd.max.data.*
import com.gindausd.max.services.BrainCue
import com.gindausd.max.services.BrainCueGate
import com.gindausd.max.services.VoiceService
import kotlinx.coroutines.*
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

@Composable
fun BrainRoute(owner: String, request: String?, spoken: Boolean = false, onBack: () -> Unit) {
    val app = LocalContext.current.applicationContext
    val scope = rememberCoroutineScope()
    val storage = remember(owner) { StorageRepository.getInstance(app) }
    var data by remember(owner) { mutableStateOf<BrainData?>(null) }
    var failed by remember { mutableStateOf(false) }
    val export = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { uri ->
        if (uri != null) scope.launch {
            val ok = runCatching {
                withContext(Dispatchers.IO) {
                    val current = storage.brain()
                    check(current.book.owner == owner && AuthRepository.getInstance(app).owner() == owner)
                    val bytes = Json.encodeToString(current).toByteArray()
                    checkNotNull(app.contentResolver.openOutputStream(uri, "wt")).use { it.write(bytes) }
                }
            }.isSuccess
            Toast.makeText(app, if (ok) "Export saved" else "Couldn’t export this profile.", Toast.LENGTH_SHORT).show()
        }
    }
    LaunchedEffect(owner) {
        while (isActive) {
            try {
                data = storage.brain()
                failed = false
            } catch (e: CancellationException) { throw e }
            catch (_: Exception) { failed = true; data = null }
            delay(30_000L)
        }
    }
    val current = data?.takeIf { it.book.owner == owner }
    val lifecycle = androidx.compose.ui.platform.LocalLifecycleOwner.current.lifecycle
    val gate = remember(owner, request, spoken) {
        BrainCueGate(spoken, if (spoken) request?.let { BrainCommand.parse(it) } else null)
    }
    var cue by remember(gate) { mutableStateOf<BrainCue?>(null) }
    DisposableEffect(gate, lifecycle) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_PAUSE || event == Lifecycle.Event.ON_STOP) {
                gate.cancel()
                cue = null
            }
        }
        lifecycle.addObserver(observer)
        onDispose {
            gate.cancel()
            lifecycle.removeObserver(observer)
        }
    }
    if (current != null) {
        cue?.phrase?.let { phrase ->
            // NavHost composes the page before its transition completes. Never speak while
            // offscreen, on a later resume, or after this page/profile has been dismissed.
            DisposableEffect(gate, lifecycle, phrase) {
                var player: VoiceService? = null
                val play = scope.launch {
                    val settings = try { storage.loadSettings() }
                    catch (e: CancellationException) { throw e }
                    catch (_: Exception) { return@launch }
                    if (!settings.voiceEnabled) return@launch
                    withTimeoutOrNull(3000L) {
                        lifecycle.withResumed<Unit> {
                            val auth = AuthRepository.getInstance(app)
                            if (auth.currentUser.value?.id == owner && !auth.isDemoExpired &&
                                cue?.phrase == phrase && data?.book?.owner == owner) {
                                player = VoiceService(app)
                                player?.speak(phrase, settings.preferredVoice) { cue = null }
                            }
                        }
                    }
                }
                val stop = LifecycleEventObserver { _, event ->
                    if (event == Lifecycle.Event.ON_PAUSE || event == Lifecycle.Event.ON_STOP) {
                        play.cancel()
                        player?.stopSpeaking()
                    }
                }
                lifecycle.addObserver(stop)
                onDispose {
                    lifecycle.removeObserver(stop)
                    play.cancel()
                    player?.release()
                }
            }
        }
    }
    if (current == null) {
        Column(Modifier.fillMaxSize().padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center) {
            if (failed) Text("Couldn’t open this profile. Your saved data hasn’t been replaced.")
            else CircularProgressIndicator()
            TextButton(onClick = onBack) { Text("Back") }
        }
    } else BrainScreen(
        state = current, initialRequest = request,
        onChange = { edit ->
            try { data = storage.editBrain(current.revision, transform = edit) }
            catch (e: IllegalStateException) {
                data = storage.brain()
                throw e
            }
        },
        onExport = { export.launch("Max-Brain.json") },
        onVoicePage = { page -> cue = gate.arrive(page) },
        onBack = onBack
    )
}
