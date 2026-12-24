package com.gindausd.max.ui.components

import android.text.format.DateFormat
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.gindausd.max.Message
import java.util.Date

@Composable
fun TranscriptBubble(message: Message) {
    val user = message.role == "user"
    val colors = MaterialTheme.colorScheme
    val time = DateFormat.getTimeFormat(LocalContext.current).format(Date(message.timestamp))
    Row(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 7.dp),
        horizontalArrangement = if (user) Arrangement.End else Arrangement.Start
    ) {
        Column(
            Modifier.widthIn(max = 480.dp).semantics(mergeDescendants = true) {},
            horizontalAlignment = if (user) Alignment.End else Alignment.Start,
            verticalArrangement = Arrangement.spacedBy(5.dp)
        ) {
            Text(
                text = (if (user) "You" else "Max") + " · " + time,
                modifier = Modifier.padding(horizontal = 6.dp),
                style = MaterialTheme.typography.labelMedium,
                color = if (user) colors.onSurfaceVariant else colors.primary,
                fontWeight = FontWeight.Medium
            )
            Surface(
                color = if (user) colors.primaryContainer else colors.surface,
                contentColor = if (user) colors.onPrimaryContainer else colors.onSurface,
                shape = RoundedCornerShape(
                    topStart = if (user) 20.dp else 5.dp,
                    topEnd = if (user) 5.dp else 20.dp,
                    bottomStart = 20.dp,
                    bottomEnd = 20.dp
                )
            ) {
                val thinking = !user && message.isStreaming && message.content.isEmpty()
                Text(
                    text = if (thinking) "Thinking…" else message.content,
                    style = MaterialTheme.typography.bodyLarge,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp)
                )
            }
            if (!user && message.isStreaming && message.content.isNotEmpty()) {
                Text("Replying…", style = MaterialTheme.typography.labelMedium, color = colors.onSurfaceVariant)
            }
        }
    }
}
