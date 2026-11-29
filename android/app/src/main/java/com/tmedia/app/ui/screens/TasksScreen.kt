package com.tmedia.app.ui.screens

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.OpenInNew
import androidx.compose.material.icons.outlined.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.tmedia.app.model.DownloadTask
import com.tmedia.app.model.TaskState
import com.tmedia.app.theme.LocalStudioPalette
import com.tmedia.app.ui.TmediaUiState
import com.tmedia.app.ui.TmediaViewModel
import com.tmedia.app.ui.components.IncompleteDownloadsSection
import com.tmedia.app.ui.components.SectionHeader
import com.tmedia.app.ui.components.StudioCard
import com.tmedia.app.ui.components.StudioTag
import com.tmedia.app.ui.components.formatBytes
import com.tmedia.app.ui.components.formatSpeed

@Composable
fun TasksScreen(
    ui: TmediaUiState,
    vm: TmediaViewModel
) {
    val p = LocalStudioPalette.current
    val active = ui.tasks.filter { it.state == TaskState.QUEUED || it.state == TaskState.DOWNLOADING || it.state == TaskState.PROCESSING_FFMPEG }
    val history = ui.tasks.filterNot { it in active }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(horizontal = 20.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        item {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text("Queue & Library", style = MaterialTheme.typography.headlineMedium, color = p.ink)
                StudioTag(label = "${history.count { it.state == TaskState.COMPLETED }} saved", color = p.success, softBg = p.surfaceElevated)
            }
            Text(
                "All completed files are saved in Downloads/tmedia/",
                style = MaterialTheme.typography.labelMedium,
                color = p.inkMuted
            )
        }

        if (ui.incompleteItems.isNotEmpty()) {
            item {
                IncompleteDownloadsSection(
                    items = ui.incompleteItems,
                    onResume = { vm.resumeIncompleteItem(it) },
                    onResumeAll = { vm.resumeAllIncomplete() },
                    onDelete = { vm.deleteIncompleteItem(it) },
                    onClearAll = { vm.clearAllIncomplete() }
                )
            }
        }

        if (ui.tasks.isEmpty() && ui.incompleteItems.isEmpty()) {
            item {
                Spacer(Modifier.height(20.dp))
                StudioCard {
                    Text("No downloads yet", style = MaterialTheme.typography.titleMedium, color = p.ink)
                    Spacer(Modifier.height(6.dp))
                    Text(
                        "Paste any Telegram, video, PDF, or webpage URL in the Download tab or share a link directly into tmedia.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = p.inkMuted
                    )
                }
            }
        }

        if (active.isNotEmpty()) {
            item { SectionHeader("Active Transfers") }
            items(active, key = { it.id }) { task ->
                ActiveTaskCard(task = task, onCancel = { vm.cancelTask(task.id) })
            }
        }

        if (history.isNotEmpty()) {
            item { SectionHeader("Recent Downloads") }
            items(history, key = { it.id }) { task ->
                HistoryTaskCard(
                    task = task,
                    onOpen = { vm.openTaskItem(task) },
                    onShare = { vm.shareTaskItem(task) },
                    onRemove = { vm.removeTask(task.id) }
                )
            }
        }
    }

    if (ui.markdownPreviewTitle != null && ui.markdownPreviewText != null) {
        AlertDialog(
            onDismissRequest = { vm.closeMarkdownPreview() },
            containerColor = p.surface,
            title = {
                Text(
                    ui.markdownPreviewTitle,
                    style = MaterialTheme.typography.titleMedium,
                    color = p.ink,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
            },
            text = {
                Column(modifier = Modifier.height(340.dp).verticalScroll(rememberScrollState())) {
                    Text(
                        text = ui.markdownPreviewText,
                        style = MaterialTheme.typography.bodyMedium.copy(fontFamily = FontFamily.Monospace),
                        color = p.ink
                    )
                }
            },
            confirmButton = {
                TextButton(onClick = { vm.closeMarkdownPreview() }) {
                    Text("Close", color = p.accent)
                }
            }
        )
    }
}

@Composable
private fun ActiveTaskCard(task: DownloadTask, onCancel: () -> Unit) {
    val p = LocalStudioPalette.current
    val pct = if (task.totalBytes > 0L) (task.downloadedBytes.toFloat() / task.totalBytes.toFloat()).coerceIn(0f, 1f) else null

    StudioCard(elevated = true) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = task.title,
                    style = MaterialTheme.typography.titleMedium,
                    color = p.ink,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
                Spacer(Modifier.height(4.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    StudioTag(label = task.phaseLabel.ifBlank { "Working…" })
                    val speed = formatSpeed(task.speedBps)
                    if (speed.isNotEmpty()) {
                        Text(speed, style = MaterialTheme.typography.labelSmall, color = p.inkMuted)
                    }
                }
            }
            IconButton(onClick = onCancel) {
                Icon(Icons.Outlined.Close, contentDescription = "Cancel", tint = p.inkMuted)
            }
        }
        Spacer(Modifier.height(10.dp))
        if (pct != null && task.state != TaskState.PROCESSING_FFMPEG) {
            LinearProgressIndicator(
                progress = { pct },
                modifier = Modifier.fillMaxWidth().height(6.dp).clip(RoundedCornerShape(4.dp)),
                color = p.accent,
                trackColor = p.border
            )
            Spacer(Modifier.height(6.dp))
            Text(
                "${formatBytes(task.downloadedBytes)} / ${formatBytes(task.totalBytes)} (${(pct * 100).toInt()}%)",
                style = MaterialTheme.typography.labelSmall,
                color = p.inkMuted
            )
        } else {
            LinearProgressIndicator(
                modifier = Modifier.fillMaxWidth().height(6.dp).clip(RoundedCornerShape(4.dp)),
                color = p.accent,
                trackColor = p.border
            )
        }
    }
}

@Composable
private fun HistoryTaskCard(
    task: DownloadTask,
    onOpen: () -> Unit,
    onShare: () -> Unit,
    onRemove: () -> Unit
) {
    val p = LocalStudioPalette.current
    val ok = task.state == TaskState.COMPLETED

    StudioCard {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = task.title,
                    style = MaterialTheme.typography.titleMedium,
                    color = p.ink,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis
                )
                Spacer(Modifier.height(4.dp))
                if (ok) {
                    Text(
                        "${formatBytes(task.totalBytes)} • ${task.savedDisplayPath}",
                        style = MaterialTheme.typography.labelSmall,
                        color = p.inkMuted,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                } else {
                    Text(
                        task.errorMessage ?: task.phaseLabel,
                        style = MaterialTheme.typography.labelMedium,
                        color = p.danger
                    )
                }
            }
            IconButton(onClick = onRemove) {
                Icon(Icons.Outlined.DeleteOutline, contentDescription = "Remove", tint = p.inkMuted, modifier = Modifier.size(18.dp))
            }
        }

        if (ok && task.savedUriString != null) {
            Spacer(Modifier.height(10.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedButton(
                    onClick = onOpen,
                    shape = RoundedCornerShape(10.dp),
                    border = BorderStroke(1.dp, p.border),
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = p.accent),
                    contentPadding = PaddingValues(horizontal = 14.dp, vertical = 6.dp)
                ) {
                    Icon(Icons.Outlined.OpenInNew, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(
                        if (task.title.endsWith(".md", true)) "Read .md" else "Open",
                        fontWeight = FontWeight.Medium
                    )
                }
                OutlinedButton(
                    onClick = onShare,
                    shape = RoundedCornerShape(10.dp),
                    border = BorderStroke(1.dp, p.border),
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = p.ink),
                    contentPadding = PaddingValues(horizontal = 14.dp, vertical = 6.dp)
                ) {
                    Icon(Icons.Outlined.Share, contentDescription = null, modifier = Modifier.size(16.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("Share")
                }
            }
        }
    }
}
