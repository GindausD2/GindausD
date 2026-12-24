package com.gindausd.max

import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.navigation.compose.*
import com.gindausd.max.data.AuthRepository
import com.gindausd.max.data.StorageRepository
import com.gindausd.max.ui.*
import com.gindausd.max.ui.theme.MaxTheme
import com.gindausd.max.viewmodels.BrainLaunch
import kotlinx.coroutines.delay

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        val auth = AuthRepository.getInstance(this)
        setContent {
            MaxTheme {
                val profile by auth.currentUser.collectAsStateWithLifecycle()
                var ready by remember { mutableStateOf(false) }
                var intro by remember { mutableStateOf(false) }
                LaunchedEffect(Unit) {
                    auth.awaitReady()
                    auth.expireDemoIfNeeded()
                    if (auth.currentUser.value == null) AppEvents.request.value = null
                    ready = true
                }
                Surface(Modifier.fillMaxSize()) {
                    when {
                        !ready -> Box(contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                        profile == null -> {
                            LaunchedEffect(Unit) {
                                AppEvents.listen.value = null
                                AppEvents.request.value = null
                                intro = false
                            }
                            WelcomeScreen(onNavigateToHome = {}, onNavigateToOnboarding = { intro = true })
                        }
                        intro -> OnboardingScreen { intro = false }
                        else -> profile?.let { account ->
                            key(account.id) { SignedInMax(auth, account) { intro = true } }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun SignedInMax(auth: AuthRepository, profile: AuthUser, showIntro: () -> Unit) {
    val nav = rememberNavController()
    val app = LocalContext.current.applicationContext
    var request by remember { mutableStateOf<BrainLaunch?>(null) }
    val shortcut by AppEvents.request.collectAsStateWithLifecycle()
    LaunchedEffect(profile.id) {
        // Re-arm outstanding work after a reboot or a missed enqueue.
        runCatching { StorageRepository.getInstance(app).brain() }
        if (profile.isDemo == true) {
            delay((auth.demoStartDate + 259_200_000L - System.currentTimeMillis()).coerceAtLeast(0L))
            auth.expireDemoIfNeeded()
        }
    }
    LaunchedEffect(shortcut) {
        val item = shortcut ?: return@LaunchedEffect
        AppEvents.request.value = null
        if (!item.current() || auth.currentUser.value?.id != profile.id) return@LaunchedEffect
        nav.popBackStack("home", false)
        if (item.review) {
            request = if (item.tasks) BrainLaunch("Recap my tasks") else null
            nav.navigate("brain")
        } else AppEvents.listen.value = item
    }
    NavHost(navController = nav, startDestination = "home") {
        composable("home") {
            HomeScreen(
                onNavigateToSettings = { nav.navigate("settings") },
                onNavigateToHistory = { nav.navigate("history") },
                onBrain = { command -> request = command; nav.navigate("brain") }
            )
        }
        composable("brain") {
            BrainRoute(profile.id, request?.text, spoken = request?.spoken == true) {
                request = null
                nav.popBackStack()
            }
        }
        composable("settings") {
            SettingsScreen(onNavigateBack = { nav.popBackStack() }, onSignOut = {},
                onBrain = { request = null; nav.navigate("brain") }, onIntro = showIntro)
        }
        composable("history") { ConversationHistoryScreen(onNavigateBack = { nav.popBackStack() }) }
    }
}
