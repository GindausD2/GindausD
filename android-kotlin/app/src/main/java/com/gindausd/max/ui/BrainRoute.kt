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
import com.gindausd.max.data.*
import kotlinx.coroutines.*
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

@Composable
fun BrainRoute(owner: String, request: String?, onBack: () -> Unit) {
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
    val current = data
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
        onExport = { export.launch("Max-Brain.json") }, onBack = onBack
    )
}
