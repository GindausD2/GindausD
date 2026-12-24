package com.gindausd.max.ui.components

import android.animation.ValueAnimator
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.gindausd.max.OrbState
import com.gindausd.max.R
import com.gindausd.max.ui.theme.GlacierBlue
import com.gindausd.max.ui.theme.StatusListening
import com.gindausd.max.ui.theme.StatusSpeaking
import com.gindausd.max.ui.theme.StatusThinking
import com.gindausd.max.ui.theme.SurfaceDark

@Composable
internal fun MaxBrandImage(modifier: Modifier = Modifier, description: String? = null) {
    Image(
        painter = painterResource(R.drawable.max_logo),
        contentDescription = description,
        contentScale = ContentScale.Fit,
        modifier = modifier
    )
}

@Composable
fun OrbView(
    state: OrbState,
    sizeDp: Dp,
    modifier: Modifier = Modifier
) {
    val (accent, label) = when (state) {
        OrbState.IDLE -> GlacierBlue to "Ready"
        OrbState.LISTENING -> StatusListening to "Listening"
        OrbState.THINKING -> StatusThinking to "Thinking"
        OrbState.SPEAKING -> StatusSpeaking to "Speaking"
    }
    // Keep the logo still. Only the halo responds to the current voice state.
    val pulse = if (state != OrbState.IDLE && ValueAnimator.areAnimatorsEnabled()) {
        rememberInfiniteTransition(label = "Voice").animateFloat(
            initialValue = 0f,
            targetValue = 1f,
            animationSpec = infiniteRepeatable(
                animation = tween(state.pulseSpeed.toInt()),
                repeatMode = RepeatMode.Reverse
            ),
            label = "Voice halo"
        )
    } else null
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier.size(sizeDp)
            .semantics { stateDescription = label }
            .drawBehind {
                val level = pulse?.value ?: 0f
                val radius = size.minDimension * 0.45f
                drawCircle(
                    brush = Brush.radialGradient(
                        listOf(accent.copy(alpha = 0.28f + 0.2f * level), Color.Transparent),
                        radius = radius * 1.45f
                    ),
                    radius = radius * 1.45f
                )
                drawCircle(brush = Brush.verticalGradient(listOf(Color(0xFF24425C), SurfaceDark)), radius = radius)
                drawCircle(accent.copy(alpha = 0.45f + 0.4f * level), radius, style = Stroke(1.dp.toPx()))
                if (state != OrbState.IDLE) {
                    drawCircle(accent.copy(alpha = 0.3f - 0.2f * level),
                        radius * (1.06f + 0.16f * level), style = Stroke(1.dp.toPx()))
                }
            }
    ) {
        MaxBrandImage(Modifier.size(sizeDp * 0.72f, sizeDp * 0.44f), "Max")
    }
}
