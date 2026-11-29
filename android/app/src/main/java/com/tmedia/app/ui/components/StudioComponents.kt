package com.tmedia.app.ui.components

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.DeleteOutline
import androidx.compose.material.icons.outlined.Refresh
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CheckboxDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.tmedia.app.model.IncompleteItem
import com.tmedia.app.theme.LocalStudioPalette

@Composable
fun StudioCard(
    modifier: Modifier = Modifier,
    elevated: Boolean = false,
    onClick: (() -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit
) {
    val p = LocalStudioPalette.current
    val shape = RoundedCornerShape(18.dp)
    Surface(
        modifier = modifier
            .fillMaxWidth()
            .then(if (onClick != null) Modifier.clip(shape).clickable(onClick = onClick) else Modifier),
        shape = shape,
        color = if (elevated) p.surfaceElevated else p.surface,
        border = BorderStroke(1.dp, p.border)
    ) {
        Column(modifier = Modifier.padding(18.dp), content = content)
    }
}

@Composable
fun StudioTag(
    label: String,
    color: Color? = null,
    softBg: Color? = null
) {
    val p = LocalStudioPalette.current
    val fg = color ?: p.accent
    val bg = softBg ?: p.accentSoft
    Box(
        modifier = Modifier
            .clip(RoundedCornerShape(8.dp))
            .background(bg)
            .padding(horizontal = 9.dp, vertical = 4.dp)
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.labelSmall,
            color = fg,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
    }
}

@Composable
fun SectionHeader(title: String, trailing: (@Composable () -> Unit)? = null) {
    val p = LocalStudioPalette.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween
    ) {
        Text(
            text = title,
            style = MaterialTheme.typography.titleMedium,
            color = p.ink,
            fontWeight = FontWeight.SemiBold
        )
        if (trailing != null) trailing()
    }
}

@Composable
fun StatusDotPill(label: String, active: Boolean) {
    val p = LocalStudioPalette.current
    val dotColor = if (active) p.success else p.warning
    Row(
        modifier = Modifier
            .clip(RoundedCornerShape(20.dp))
            .background(p.surfaceElevated)
            .border(1.dp, p.border, RoundedCornerShape(20.dp))
            .padding(horizontal = 10.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Box(
            modifier = Modifier
                .size(7.dp)
                .clip(CircleShape)
                .background(dotColor)
        )
        Spacer(Modifier.width(7.dp))
        Text(
            text = label,
            style = MaterialTheme.typography.labelMedium,
            color = p.ink,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis
        )
    }
}

fun formatBytes(bytes: Long?): String {
    if (bytes == null || bytes <= 0L) return "auto"
    val units = arrayOf("B", "KB", "MB", "GB")
    var v = bytes.toDouble()
    var idx = 0
    while (v >= 1024.0 && idx < units.lastIndex) {
        v /= 1024.0
        idx++
    }
    return if (idx == 0) "${bytes} B" else String.format("%.1f %s", v, units[idx])
}

fun formatSpeed(bps: Double): String {
    if (bps <= 1.0) return ""
    return "${formatBytes(bps.toLong())}/s"
}

fun formatDurationSec(sec: Int): String {
    if (sec <= 0) return ""
    val h = sec / 3600
    val m = (sec % 3600) / 60
    val s = sec % 60
    return if (h > 0) String.format("%d:%02d:%02d", h, m, s) else String.format("%d:%02d", m, s)
}

@Composable
fun IncompleteDownloadsSection(
    items: List<IncompleteItem>,
    onResume: (IncompleteItem) -> Unit,
    onResumeAll: () -> Unit,
    onDelete: (IncompleteItem) -> Unit,
    onClearAll: () -> Unit
) {
    if (items.isEmpty()) return
    val p = LocalStudioPalette.current
    var selectedIds by remember(items) { mutableStateOf(emptySet<String>()) }
    var confirmClearAll by remember { mutableStateOf(false) }

    val totalRemBytes = items.mapNotNull { it.remainingBytes }.sum()
    val hasKnownRem = items.any { it.remainingBytes != null }

    StudioCard(elevated = true) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = "Incomplete Downloads",
                    style = MaterialTheme.typography.titleMedium,
                    color = p.warning,
                    fontWeight = FontWeight.SemiBold
                )
                Spacer(Modifier.width(8.dp))
                StudioTag(label = "${items.size}", color = p.warning, softBg = p.surface)
            }
            if (hasKnownRem && totalRemBytes > 0L) {
                StudioTag(label = "${formatBytes(totalRemBytes)} left", color = p.ink, softBg = p.surface)
            }
        }
        Spacer(Modifier.height(4.dp))
        Text(
            text = "Select items one by one, continue all at once, or remove partial files completely.",
            style = MaterialTheme.typography.labelMedium,
            color = p.inkMuted
        )
        Spacer(Modifier.height(10.dp))

        // Bulk action controls: Continue All / Continue Selected / Remove All
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            val selectedItems = items.filter { it.id in selectedIds }
            if (selectedItems.isNotEmpty()) {
                Button(
                    onClick = {
                        selectedItems.forEach(onResume)
                        selectedIds = emptySet()
                    },
                    modifier = Modifier.weight(1f).height(40.dp),
                    shape = RoundedCornerShape(10.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = p.accent, contentColor = p.accentOn)
                ) {
                    Text("Continue Selected (${selectedItems.size})", fontWeight = FontWeight.SemiBold)
                }
                OutlinedButton(
                    onClick = {
                        selectedItems.forEach(onDelete)
                        selectedIds = emptySet()
                    },
                    modifier = Modifier.height(40.dp),
                    shape = RoundedCornerShape(10.dp),
                    border = BorderStroke(1.dp, p.danger.copy(alpha = 0.5f)),
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = p.danger)
                ) {
                    Text("Remove (${selectedItems.size})")
                }
            } else {
                Button(
                    onClick = onResumeAll,
                    modifier = Modifier.weight(1f).height(40.dp),
                    shape = RoundedCornerShape(10.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = p.accent, contentColor = p.accentOn)
                ) {
                    Text(
                        if (items.size > 1) "Continue All (${items.size})" else "Continue Download",
                        fontWeight = FontWeight.SemiBold
                    )
                }
                OutlinedButton(
                    onClick = { confirmClearAll = true },
                    modifier = Modifier.height(40.dp),
                    shape = RoundedCornerShape(10.dp),
                    border = BorderStroke(1.dp, p.border),
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = p.danger)
                ) {
                    Text("Remove All")
                }
            }
        }
        Spacer(Modifier.height(12.dp))

        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            items.forEachIndexed { idx, item ->
                val tot = item.totalBytes
                val rem = item.remainingBytes
                val pct = if (tot != null && tot > 0L) (item.downloadedBytes.toFloat() / tot.toFloat()).coerceIn(0f, 1f) else null
                val checked = item.id in selectedIds
                val modeTag = when {
                    item.kind.startsWith("telegram") -> "TELEGRAM"
                    item.mediaMode.equals("mp3", true) -> "MP3"
                    item.qualityHeight > 0 -> "MP4 ${item.qualityHeight}p"
                    else -> "FILE"
                }

                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(14.dp))
                        .background(p.surface)
                        .border(
                            1.dp,
                            if (checked) p.accent else p.warning.copy(alpha = 0.4f),
                            RoundedCornerShape(14.dp)
                        )
                        .padding(14.dp)
                ) {
                    Column {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            if (items.size > 1) {
                                Checkbox(
                                    checked = checked,
                                    onCheckedChange = { isChecked ->
                                        selectedIds = if (isChecked) selectedIds + item.id else selectedIds - item.id
                                    },
                                    colors = CheckboxDefaults.colors(
                                        checkedColor = p.accent,
                                        uncheckedColor = p.inkMuted,
                                        checkmarkColor = p.accentOn
                                    )
                                )
                            }
                            Text(
                                text = "[${idx + 1}] ${item.title}",
                                style = MaterialTheme.typography.titleSmall,
                                color = p.ink,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f)
                            )
                            Spacer(Modifier.width(8.dp))
                            StudioTag(label = modeTag, color = p.warning, softBg = p.surfaceElevated)
                        }
                        Spacer(Modifier.height(4.dp))
                        Text(
                            text = "Stopped: ${item.updatedAt.ifBlank { item.startedAt }}",
                            style = MaterialTheme.typography.labelSmall,
                            color = p.inkMuted
                        )
                        Spacer(Modifier.height(6.dp))
                        if (pct != null) {
                            LinearProgressIndicator(
                                progress = { pct },
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .height(5.dp)
                                    .clip(RoundedCornerShape(4.dp)),
                                color = p.warning,
                                trackColor = p.border
                            )
                            Spacer(Modifier.height(6.dp))
                            val remLabel = if (rem != null) "${formatBytes(rem)} remaining" else "remaining unknown"
                            Text(
                                text = "${formatBytes(item.downloadedBytes)} / ${formatBytes(tot)} (${(pct * 100).toInt()}%)  •  $remLabel",
                                style = MaterialTheme.typography.labelSmall,
                                color = p.warning,
                                fontWeight = FontWeight.Medium
                            )
                        } else {
                            Text(
                                text = "${formatBytes(item.downloadedBytes)} downloaded  •  remaining size unknown",
                                style = MaterialTheme.typography.labelSmall,
                                color = p.warning,
                                fontWeight = FontWeight.Medium
                            )
                        }
                        if (item.reason.isNotBlank()) {
                            Spacer(Modifier.height(3.dp))
                            Text(
                                text = item.reason,
                                style = MaterialTheme.typography.labelSmall,
                                color = p.danger,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        Spacer(Modifier.height(10.dp))
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Button(
                                onClick = { onResume(item) },
                                modifier = Modifier.weight(1f).height(40.dp),
                                shape = RoundedCornerShape(10.dp),
                                colors = ButtonDefaults.buttonColors(containerColor = p.accent, contentColor = p.accentOn)
                            ) {
                                Icon(Icons.Outlined.Refresh, contentDescription = null, modifier = Modifier.size(16.dp))
                                Spacer(Modifier.width(6.dp))
                                Text("Resume", fontWeight = FontWeight.SemiBold)
                            }
                            OutlinedButton(
                                onClick = { onDelete(item) },
                                modifier = Modifier.height(40.dp),
                                shape = RoundedCornerShape(10.dp),
                                border = BorderStroke(1.dp, p.border),
                                colors = ButtonDefaults.outlinedButtonColors(contentColor = p.danger)
                            ) {
                                Icon(Icons.Outlined.DeleteOutline, contentDescription = "Remove completely", modifier = Modifier.size(16.dp))
                            }
                        }
                    }
                }
            }
        }
    }

    if (confirmClearAll) {
        AlertDialog(
            onDismissRequest = { confirmClearAll = false },
            containerColor = p.surface,
            title = { Text("Remove All Completely?", color = p.ink, fontWeight = FontWeight.SemiBold) },
            text = {
                Text(
                    "This will permanently delete all ${items.size} incomplete entries and their partial temporary files.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = p.inkMuted
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        confirmClearAll = false
                        onClearAll()
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = p.danger, contentColor = p.accentOn)
                ) { Text("Remove Completely") }
            },
            dismissButton = {
                TextButton(onClick = { confirmClearAll = false }) { Text("Cancel", color = p.inkMuted) }
            }
        )
    }
}
