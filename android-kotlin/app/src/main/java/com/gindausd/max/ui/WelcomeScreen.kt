package com.gindausd.max.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.viewmodel.compose.viewModel
import com.gindausd.max.ui.components.MaxBrandImage
import com.gindausd.max.viewmodels.AuthState
import com.gindausd.max.viewmodels.WelcomeViewModel

@Composable
fun WelcomeScreen(
    onNavigateToHome: () -> Unit,
    onNavigateToOnboarding: () -> Unit,
    viewModel: WelcomeViewModel = viewModel()
) {
    val auth by viewModel.authState.collectAsState()
    val busy = auth is AuthState.Loading || auth is AuthState.Success
    var page by rememberSaveable { mutableIntStateOf(0) }
    val focus = LocalFocusManager.current

    fun open(destination: Int) {
        if (busy) return
        focus.clearFocus()
        viewModel.clearError()
        page = destination
    }

    LaunchedEffect(auth) {
        val success = auth as? AuthState.Success ?: return@LaunchedEffect
        if (success.isNewUser) onNavigateToOnboarding() else onNavigateToHome()
    }
    BackHandler(enabled = page != 0) { open(0) }

    val colors = MaterialTheme.colorScheme
    Box(
        Modifier.fillMaxSize().background(
            Brush.verticalGradient(listOf(Color(0xFF102C44), colors.background, colors.background))
        ).safeDrawingPadding().imePadding(),
        contentAlignment = Alignment.Center
    ) {
        key(page) {
            Column(
                Modifier.widthIn(max = 480.dp).fillMaxWidth()
                    .verticalScroll(rememberScrollState()).padding(horizontal = 24.dp, vertical = 18.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(14.dp)
            ) {
                if (page != 0) {
                    IconButton(onClick = { open(0) }, enabled = !busy, modifier = Modifier.align(Alignment.Start)) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, "Back", tint = colors.onBackground)
                    }
                }
                MaxBrandImage(if (page == 0) Modifier.size(156.dp, 90.dp) else Modifier.size(94.dp, 54.dp))
                when (page) {
                    0 -> {
                        WelcomeHeading("Max")
                        IntroText("Teach Max how you like things done. Ask again by name whenever you need it.")
                        Spacer(Modifier.height(10.dp))
                        Surface(
                            shape = RoundedCornerShape(22.dp),
                            color = colors.surface,
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                Text("Three-day local preview", color = colors.primary,
                                    style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                                Text("Save your first routine, track a task or remember a preference on this phone.",
                                    style = MaterialTheme.typography.bodyMedium, color = colors.onSurfaceVariant)
                            }
                        }
                        WelcomeButton("Try Max Brain", busy) { open(2) }
                        OutlinedButton(
                            onClick = { open(1) }, enabled = !busy,
                            modifier = Modifier.fillMaxWidth().heightIn(min = 54.dp)
                        ) { Text("Sign in with email") }
                    }
                    1 -> {
                        WelcomeHeading("Welcome back")
                        IntroText("Sign in with the email and password for your Max account.")
                        SignInFields(auth, busy, viewModel)
                        TextButton(onClick = { open(2) }, enabled = !busy) { Text("Try Max Brain") }
                    }
                    2 -> {
                        WelcomeHeading("Try Max Brain")
                        IntroText("Your three-day preview starts the first time you open a guest workspace.")
                        Surface(
                            shape = RoundedCornerShape(22.dp),
                            color = colors.surface,
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                Text("On this phone", color = colors.primary, fontWeight = FontWeight.SemiBold)
                                Text("Save skills, notes, tasks and facts locally. Export anything you want to keep before signing out or before the preview ends.",
                                    style = MaterialTheme.typography.bodyMedium)
                                Spacer(Modifier.height(4.dp))
                                Text("Optional cloud chat", color = colors.primary, fontWeight = FontWeight.SemiBold)
                                Text("Cloud chat is off by default. If you enable it in Settings, Max uses an anonymous guest session to send chat requests.",
                                    style = MaterialTheme.typography.bodyMedium)
                            }
                        }
                        val expired = (auth as? AuthState.Error)?.message == "Your three-day preview has ended."
                        if (auth is AuthState.Error) AuthNotice(
                            if (expired) "Your three-day preview has ended. Sign in with an existing account to continue."
                            else "Max couldn’t open your local preview. Unlock your device and try again."
                        )
                        if (!expired) WelcomeButton("Open local preview", busy) { viewModel.startDemo() }
                        TextButton(onClick = { open(1) }, enabled = !busy) { Text("Sign in with email") }
                    }
                }
            }
        }
    }
}

@Composable
private fun SignInFields(auth: AuthState, busy: Boolean, viewModel: WelcomeViewModel) {
    // Credentials stay in this screen's current composition only.
    var email by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    val focus = LocalFocusManager.current
    val valid = email.isNotBlank() && password.isNotBlank()

    fun submit() {
        if (!valid || busy) return
        focus.clearFocus()
        viewModel.signIn(email.trim(), password)
    }

    OutlinedTextField(
        value = email,
        onValueChange = { email = it; viewModel.clearError() },
        label = { Text("Email") }, singleLine = true, enabled = !busy,
        shape = RoundedCornerShape(16.dp), modifier = Modifier.fillMaxWidth(),
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email, imeAction = ImeAction.Next),
        keyboardActions = KeyboardActions(onNext = { focus.moveFocus(FocusDirection.Down) })
    )
    OutlinedTextField(
        value = password,
        onValueChange = { password = it; viewModel.clearError() },
        label = { Text("Password") }, singleLine = true, enabled = !busy,
        shape = RoundedCornerShape(16.dp), modifier = Modifier.fillMaxWidth(),
        visualTransformation = PasswordVisualTransformation(),
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = ImeAction.Done),
        keyboardActions = KeyboardActions(onDone = { submit() })
    )
    if (auth is AuthState.Error) AuthNotice("Couldn’t verify this account. Check your email, password and connection.")
    WelcomeButton("Sign in", busy, valid, ::submit)
}

@Composable
private fun WelcomeHeading(title: String) {
    Text(
        title, modifier = Modifier.semantics { heading() }, color = MaterialTheme.colorScheme.onBackground,
        style = MaterialTheme.typography.displaySmall, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center
    )
}

@Composable
private fun IntroText(value: String) {
    Text(
        value, color = MaterialTheme.colorScheme.onSurfaceVariant,
        style = MaterialTheme.typography.bodyLarge, textAlign = TextAlign.Center
    )
}

@Composable
private fun AuthNotice(value: String) {
    Text(
        value, Modifier.semantics { liveRegion = LiveRegionMode.Polite },
        color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodyMedium
    )
}

@Composable
private fun WelcomeButton(title: String, busy: Boolean, enabled: Boolean = true, onClick: () -> Unit) {
    Button(
        onClick = onClick, enabled = enabled && !busy, modifier = Modifier.fillMaxWidth().heightIn(min = 54.dp)
    ) {
        if (busy) CircularProgressIndicator(
            color = MaterialTheme.colorScheme.onSurface, modifier = Modifier.size(20.dp), strokeWidth = 2.dp
        ) else Text(title, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
    }
}
