package com.tmedia.app.ui.screens

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Check
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.tmedia.app.theme.LocalStudioPalette
import com.tmedia.app.theme.StudioPalette
import com.tmedia.app.theme.StudioThemes
import com.tmedia.app.ui.TmediaUiState
import com.tmedia.app.ui.TmediaViewModel
import com.tmedia.app.ui.components.SectionHeader
import com.tmedia.app.ui.components.StudioCard
import com.tmedia.app.ui.components.StudioTag

@Composable
fun ThemesSettingsScreen(
    ui: TmediaUiState,
    vm: TmediaViewModel
) {
    val p = LocalStudioPalette.current

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)
    ) {
        Text("Studio & Themes", style = MaterialTheme.typography.headlineMedium, color = p.ink)

        SectionHeader("Visual Themes")
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            StudioThemes.All.forEach { palette ->
                ThemePreviewCard(
                    palette = palette,
                    selected = ui.settings.themeId == palette.id,
                    onClick = { vm.setTheme(palette.id) }
                )
            }
        }

        SectionHeader("Download Preferences")
        StudioCard {
            Text("Telegram Text Export Format", style = MaterialTheme.typography.titleMedium, color = p.ink)
            Spacer(Modifier.height(4.dp))
            Text(
                "Default format for text-only posts (automatically named from context).",
                style = MaterialTheme.typography.labelMedium,
                color = p.inkMuted
            )
            Spacer(Modifier.height(10.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf("md" to "Markdown (.md)", "txt" to "Formatted .txt", "plain" to "Plain raw").forEach { (key, label) ->
                    val active = ui.settings.textFormat == key
                    Box(
                        modifier = Modifier
                            .clip(RoundedCornerShape(10.dp))
                            .background(if (active) p.accentSoft else p.surfaceElevated)
                            .border(1.dp, if (active) p.accent else p.border, RoundedCornerShape(10.dp))
                            .clickable { vm.setTextFormat(key) }
                            .padding(horizontal = 12.dp, vertical = 8.dp)
                    ) {
                        Text(
                            label,
                            style = MaterialTheme.typography.labelMedium,
                            color = if (active) p.accent else p.inkMuted,
                            fontWeight = if (active) FontWeight.SemiBold else FontWeight.Medium
                        )
                    }
                }
            }

            Spacer(Modifier.height(16.dp))

            Text("Parallel MTProto Workers", style = MaterialTheme.typography.titleMedium, color = p.ink)
            Spacer(Modifier.height(4.dp))
            Text(
                "Concurrent 256 KiB chunk streams for large Telegram files (with automatic fallback).",
                style = MaterialTheme.typography.labelMedium,
                color = p.inkMuted
            )
            Spacer(Modifier.height(8.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf(1, 2, 4, 8).forEach { w ->
                    val active = ui.settings.mtprotoWorkers == w
                    Box(
                        modifier = Modifier
                            .clip(RoundedCornerShape(10.dp))
                            .background(if (active) p.accentSoft else p.surfaceElevated)
                            .border(1.dp, if (active) p.accent else p.border, RoundedCornerShape(10.dp))
                            .clickable { vm.setMtprotoWorkers(w) }
                            .padding(horizontal = 14.dp, vertical = 7.dp)
                    ) {
                        Text(
                            "${w}x",
                            style = MaterialTheme.typography.labelMedium,
                            color = if (active) p.accent else p.inkMuted,
                            fontWeight = if (active) FontWeight.SemiBold else FontWeight.Medium
                        )
                    }
                }
            }

            Spacer(Modifier.height(16.dp))

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text("Always Ask MP4 / MP3 & Quality", style = MaterialTheme.typography.titleMedium, color = p.ink)
                    Text(
                        "Prompt for video resolution & MP3 on every video link.",
                        style = MaterialTheme.typography.labelMedium,
                        color = p.inkMuted
                    )
                }
                Switch(
                    checked = ui.settings.autoAskFormat,
                    onCheckedChange = { vm.setAutoAskFormat(it) },
                    colors = SwitchDefaults.colors(checkedThumbColor = p.accentOn, checkedTrackColor = p.accent)
                )
            }

            if (!ui.settings.autoAskFormat) {
                Spacer(Modifier.height(12.dp))
                Text("Default Video Resolution", style = MaterialTheme.typography.labelMedium, color = p.inkMuted)
                Spacer(Modifier.height(8.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    listOf(0 to "Best", 1080 to "1080p", 720 to "720p", 480 to "480p").forEach { (h, lbl) ->
                        val active = ui.settings.preferredQuality == h
                        Box(
                            modifier = Modifier
                                .clip(RoundedCornerShape(10.dp))
                                .background(if (active) p.accentSoft else p.surfaceElevated)
                                .border(1.dp, if (active) p.accent else p.border, RoundedCornerShape(10.dp))
                                .clickable { vm.setPreferredQuality(h) }
                                .padding(horizontal = 12.dp, vertical = 7.dp)
                        ) {
                            Text(lbl, style = MaterialTheme.typography.labelMedium, color = if (active) p.accent else p.inkMuted)
                        }
                    }
                }
            }
        }

        SectionHeader("TeraBox Account Cookie (Optional)")
        var tbCookieInput by remember { mutableStateOf("") }
        StudioCard {
            Text(
                text = if (ui.doctor.teraboxCookieSet) "TeraBox Cookie: Configured (Saved)" else "TeraBox Cookie: Not Set",
                style = MaterialTheme.typography.titleMedium,
                color = if (ui.doctor.teraboxCookieSet) p.success else p.ink
            )
            Spacer(Modifier.height(4.dp))
            Text(
                "Paste your TeraBox 'ndus' cookie once to unlock full original downloads across terabox / 1024tera / terafileshare links.",
                style = MaterialTheme.typography.labelMedium,
                color = p.inkMuted
            )
            Spacer(Modifier.height(10.dp))
            OutlinedTextField(
                value = tbCookieInput,
                onValueChange = { tbCookieInput = it },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
                placeholder = { Text("ndus=...", color = p.inkMuted.copy(alpha = 0.6f)) },
                colors = OutlinedTextFieldDefaults.colors(
                    focusedBorderColor = p.accent,
                    unfocusedBorderColor = p.border,
                    focusedTextColor = p.ink,
                    unfocusedTextColor = p.ink
                )
            )
            Spacer(Modifier.height(10.dp))
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(
                    onClick = {
                        if (tbCookieInput.isNotBlank()) {
                            vm.saveTeraBoxCookie(tbCookieInput.trim())
                            tbCookieInput = ""
                        }
                    },
                    enabled = tbCookieInput.isNotBlank(),
                    modifier = Modifier.weight(1f).height(42.dp),
                    shape = RoundedCornerShape(10.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = p.accent, contentColor = p.accentOn)
                ) { Text("Save Cookie", fontWeight = FontWeight.SemiBold) }
                if (ui.doctor.teraboxCookieSet) {
                    OutlinedButton(
                        onClick = { vm.saveTeraBoxCookie("") },
                        modifier = Modifier.height(42.dp),
                        shape = RoundedCornerShape(10.dp),
                        border = BorderStroke(1.dp, p.border),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = p.inkMuted)
                    ) { Text("Clear") }
                }
            }
        }

        SectionHeader("Engine Diagnostics")
        StudioCard(elevated = true) {
            DoctorRow("App Release", "v${ui.doctor.appVersion}")
            DoctorRow("Embedded Python", ui.doctor.pythonVersion)
            DoctorRow("Telethon MTProto", ui.doctor.telethonVersion)
            DoctorRow("Web Extractor (yt-dlp)", ui.doctor.ytDlpVersion)
            DoctorRow("TeraBox Cookie", if (ui.doctor.teraboxCookieSet) "Saved" else "Not set")
            DoctorRow("Media Engine", "FFmpegKit 6.1 (MP3 & MP4 Mux)")
            DoctorRow("Output Folder", "Downloads/tmedia/")
        }

        Spacer(Modifier.height(20.dp))
    }
}

@Composable
private fun ThemePreviewCard(
    palette: StudioPalette,
    selected: Boolean,
    onClick: () -> Unit
) {
    val activePalette = LocalStudioPalette.current
    Surface(
        modifier = Modifier
            .width(156.dp)
            .clip(RoundedCornerShape(18.dp))
            .clickable(onClick = onClick),
        shape = RoundedCornerShape(18.dp),
        color = palette.canvas,
        border = BorderStroke(if (selected) 2.dp else 1.dp, if (selected) activePalette.accent else palette.border)
    ) {
        Column(modifier = Modifier.padding(14.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Row(horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    Box(modifier = Modifier.size(12.dp).clip(CircleShape).background(palette.accent))
                    Box(modifier = Modifier.size(12.dp).clip(CircleShape).background(palette.success))
                    Box(modifier = Modifier.size(12.dp).clip(CircleShape).background(palette.surfaceElevated))
                }
                if (selected) {
                    Box(
                        modifier = Modifier
                            .size(20.dp)
                            .clip(CircleShape)
                            .background(palette.accent),
                        contentAlignment = Alignment.Center
                    ) {
                        Icon(Icons.Outlined.Check, contentDescription = null, tint = palette.accentOn, modifier = Modifier.size(13.dp))
                    }
                }
            }
            Spacer(Modifier.height(12.dp))
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(28.dp)
                    .clip(RoundedCornerShape(8.dp))
                    .background(palette.surface)
                    .border(1.dp, palette.border, RoundedCornerShape(8.dp))
                    .padding(horizontal = 8.dp),
                contentAlignment = Alignment.CenterStart
            ) {
                Box(
                    modifier = Modifier
                        .width(46.dp)
                        .height(6.dp)
                        .clip(RoundedCornerShape(4.dp))
                        .background(palette.accent)
                )
            }
            Spacer(Modifier.height(10.dp))
            Text(palette.displayName, style = MaterialTheme.typography.titleMedium, color = palette.ink, maxLines = 1)
            Text(palette.subtitle, style = MaterialTheme.typography.labelMedium, color = palette.inkMuted, maxLines = 2)
        }
    }
}

@Composable
private fun DoctorRow(label: String, value: String) {
    val p = LocalStudioPalette.current
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 5.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(label, style = MaterialTheme.typography.bodyMedium, color = p.inkMuted)
        StudioTag(label = value, color = p.ink, softBg = p.surface)
    }
}
