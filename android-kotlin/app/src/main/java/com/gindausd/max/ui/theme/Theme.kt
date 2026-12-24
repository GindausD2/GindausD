package com.gindausd.max.ui.theme

import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.graphics.Color

private val MaxDarkColorScheme = darkColorScheme(
    primary = GlacierBlue,
    onPrimary = DeepInk,
    primaryContainer = Color(0xFF174566),
    onPrimaryContainer = Ice,
    secondary = SkyBlue,
    onSecondary = DeepInk,
    secondaryContainer = Color(0xFF142F47),
    onSecondaryContainer = Ice,
    tertiary = SuccessGreen,
    onTertiary = Color(0xFF003528),
    tertiaryContainer = Color(0xFF12473C),
    onTertiaryContainer = Color(0xFFA6F5D8),
    background = BackgroundDark,
    onBackground = OnSurfaceWhite,
    surface = SurfaceDark,
    onSurface = OnSurfaceWhite,
    surfaceVariant = SurfaceVariantDark,
    onSurfaceVariant = OnSurfaceDim,
    error = ErrorRed,
    onError = Color(0xFF540100),
    outline = Color(0xFF788FA6),
    outlineVariant = Color(0xFF34495E),
    inverseSurface = Ice,
    inverseOnSurface = DeepInk,
    inversePrimary = Color(0xFF125674)
)

@Composable
fun MaxTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = MaxDarkColorScheme) {
        CompositionLocalProvider(LocalContentColor provides MaxDarkColorScheme.onBackground, content = content)
    }
}
