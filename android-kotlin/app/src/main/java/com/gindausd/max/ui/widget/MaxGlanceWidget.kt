package com.gindausd.max.ui.widget

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.Image
import androidx.glance.ImageProvider
import androidx.glance.LocalSize
import androidx.glance.action.actionStartActivity
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.SizeMode
import androidx.glance.appwidget.cornerRadius
import androidx.glance.appwidget.provideContent
import androidx.glance.appwidget.state.updateAppWidgetState
import androidx.glance.background
import androidx.glance.layout.Alignment
import androidx.glance.layout.Box
import androidx.glance.layout.Column
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.height
import androidx.glance.layout.padding
import androidx.glance.layout.width
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextAlign
import androidx.glance.text.TextStyle
import androidx.glance.unit.ColorProvider
import com.gindausd.max.R
import com.gindausd.max.TalkActivity
import java.io.IOException

/** The home screen is public. Never store or render transcripts, activity times or account data. */
class MaxGlanceWidget : GlanceAppWidget() {
    override val sizeMode = SizeMode.Responsive(
        setOf(DpSize(110.dp, 110.dp), DpSize(250.dp, 110.dp))
    )

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        try {
            updateAppWidgetState(context, id) { prefs ->
                prefs.remove(stringPreferencesKey("max_widget_last_message"))
                prefs.remove(longPreferencesKey("max_widget_last_message_time"))
            }
        } catch (_: IOException) {
            // Retry cleanup on the next update. Render the static shortcut in either case.
        }
        val talk = actionStartActivity(TalkActivity::class.java)
        provideContent {
            Box(
                modifier = GlanceModifier.fillMaxSize()
                    .background(ColorProvider(Color(0xFF0B192D)))
                    .cornerRadius(24.dp)
                    .clickable(talk)
                    .padding(8.dp),
                contentAlignment = Alignment.Center
            ) {
                if (LocalSize.current.width >= 250.dp) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        MaxMark()
                        Spacer(GlanceModifier.width(16.dp))
                        Column {
                            CallToAction(wide = true)
                            Spacer(GlanceModifier.height(4.dp))
                            Text(
                                text = "Try “What’s left?”",
                                style = TextStyle(color = ColorProvider(Color(0xFFABE0FA)), fontSize = 13.sp),
                                maxLines = 2
                            )
                        }
                    }
                } else {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        MaxMark()
                        Spacer(GlanceModifier.height(8.dp))
                        CallToAction(wide = false)
                    }
                }
            }
        }
    }
}

@Composable
private fun MaxMark() {
    Image(
        provider = ImageProvider(R.drawable.max_logo),
        contentDescription = null,
        modifier = GlanceModifier.width(56.dp).height(32.dp)
    )
}

@Composable
private fun CallToAction(wide: Boolean) {
    Text(
        text = "Talk to Max",
        style = TextStyle(
            color = ColorProvider(Color.White),
            fontSize = if (wide) 18.sp else 14.sp,
            fontWeight = FontWeight.Bold,
            textAlign = if (wide) TextAlign.Start else TextAlign.Center
        ),
        maxLines = 2
    )
}
