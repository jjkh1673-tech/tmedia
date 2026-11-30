package com.tmedia.app.ui.screens

import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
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
import androidx.compose.material.icons.outlined.AudioFile
import androidx.compose.material.icons.outlined.Clear
import androidx.compose.material.icons.outlined.ContentPaste
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.Download
import androidx.compose.material.icons.outlined.FolderOpen
import androidx.compose.material.icons.outlined.Language
import androidx.compose.material.icons.outlined.ListAlt
import androidx.compose.material.icons.outlined.Movie
import androidx.compose.material.icons.outlined.PictureAsPdf
import androidx.compose.material.icons.outlined.Send
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.tmedia.app.model.FetchMode
import com.tmedia.app.model.InspectResult
import com.tmedia.app.model.MainTab
import com.tmedia.app.theme.LocalStudioPalette
import com.tmedia.app.ui.TmediaUiState
import com.tmedia.app.ui.TmediaViewModel
import com.tmedia.app.ui.components.IncompleteDownloadsSection
import com.tmedia.app.ui.components.SectionHeader
import com.tmedia.app.ui.components.StatusDotPill
import com.tmedia.app.ui.components.StudioCard
import com.tmedia.app.ui.components.StudioTag
import com.tmedia.app.ui.components.formatBytes
import com.tmedia.app.ui.components.formatDurationSec

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DownloadScreen(
    ui: TmediaUiState,
    vm: TmediaViewModel
) {
    val p = LocalStudioPalette.current
    val ctx = LocalContext.current
    var showBatchDialog by remember { mutableStateOf(false) }
    var batchText by remember { mutableStateOf("") }

    val txtPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        if (uri != null) {
            val content = runCatching {
                ctx.contentResolver.openInputStream(uri)?.bufferedReader()?.use { it.readText() }
            }.getOrNull()
            if (!content.isNullOrBlank()) {
                batchText = content
            }
        }
    }

    val detectedBadge = remember(ui.urlInput) { detectUrlHint(ui.urlInput) }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp, vertical = 14.dp)
    ) {
        // Header Bar
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    text = "tmedia",
                    style = MaterialTheme.typography.headlineMedium,
                    color = p.ink
                )
                Spacer(Modifier.width(8.dp))
                StudioTag(label = "v1.5")
            }
            Box(modifier = Modifier.clickable { vm.selectTab(MainTab.TELEGRAM) }) {
                StatusDotPill(
                    label = if (ui.telegramStatus.authorized) ui.telegramStatus.accountLabel.ifBlank { "Telegram Ready" } else "Telegram Offline",
                    active = ui.telegramStatus.authorized
                )
            }
        }

        Spacer(Modifier.height(16.dp))

        // Main Fetch Studio Card
        StudioCard {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = "Universal Media Fetch",
                    style = MaterialTheme.typography.titleLarge,
                    color = p.ink
                )
                if (detectedBadge != null) {
                    StudioTag(label = detectedBadge, color = p.success, softBg = p.surfaceElevated)
                }
            }
            Spacer(Modifier.height(4.dp))
            Text(
                text = "Paste a Telegram post, YouTube/social video, PDF, or any webpage link.",
                style = MaterialTheme.typography.bodyMedium,
                color = p.inkMuted
            )

            Spacer(Modifier.height(14.dp))

            OutlinedTextField(
                value = ui.urlInput,
                onValueChange = { vm.updateUrlInput(it) },
                modifier = Modifier.fillMaxWidth(),
                singleLine = true,
                placeholder = {
                    Text(
                        "https://t.me/...  or  https://youtu.be/...  or  https://.../file.pdf",
                        color = p.inkMuted.copy(alpha = 0.65f),
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                },
                trailingIcon = {
                    Row {
                        if (ui.urlInput.isNotEmpty()) {
                            IconButton(onClick = { vm.updateUrlInput("") }) {
                                Icon(Icons.Outlined.Clear, contentDescription = "Clear", tint = p.inkMuted)
                            }
                        } else {
                            IconButton(onClick = {
                                val cm = ctx.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                                val clip = cm?.primaryClip?.getItemAt(0)?.coerceToText(ctx)?.toString().orEmpty()
                                if (clip.isNotBlank()) vm.updateUrlInput(clip.trim())
                            }) {
                                Icon(Icons.Outlined.ContentPaste, contentDescription = "Paste", tint = p.accent)
                            }
                        }
                    }
                },
                shape = RoundedCornerShape(14.dp),
                colors = OutlinedTextFieldDefaults.colors(
                    focusedBorderColor = p.accent,
                    unfocusedBorderColor = p.border,
                    focusedContainerColor = p.surfaceElevated,
                    unfocusedContainerColor = p.surfaceElevated,
                    focusedTextColor = p.ink,
                    unfocusedTextColor = p.ink,
                    cursorColor = p.accent
                )
            )

            Spacer(Modifier.height(12.dp))

            // Mode Selector Pills
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                FetchMode.entries.forEach { mode ->
                    val selected = ui.fetchMode == mode
                    Box(
                        modifier = Modifier
                            .clip(RoundedCornerShape(11.dp))
                            .background(if (selected) p.accentSoft else p.surfaceElevated)
                            .border(
                                1.dp,
                                if (selected) p.accent else p.border,
                                RoundedCornerShape(11.dp)
                            )
                            .clickable { vm.setFetchMode(mode) }
                            .padding(horizontal = 12.dp, vertical = 7.dp)
                    ) {
                        Text(
                            text = mode.label,
                            style = MaterialTheme.typography.labelMedium,
                            color = if (selected) p.accent else p.inkMuted,
                            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium
                        )
                    }
                }
            }

            AnimatedVisibility(visible = !ui.inspectError.isNullOrBlank()) {
                Column {
                    Spacer(Modifier.height(10.dp))
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(12.dp))
                            .background(p.danger.copy(alpha = 0.14f))
                            .border(1.dp, p.danger.copy(alpha = 0.45f), RoundedCornerShape(12.dp))
                            .padding(12.dp)
                    ) {
                        Text(
                            text = ui.inspectError.orEmpty(),
                            style = MaterialTheme.typography.bodyMedium,
                            color = p.danger
                        )
                    }
                }
            }

            Spacer(Modifier.height(16.dp))

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Button(
                    onClick = { vm.inspectAndHandleUrl() },
                    enabled = !ui.isInspecting,
                    modifier = Modifier
                        .weight(1f)
                        .height(50.dp),
                    shape = RoundedCornerShape(14.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = p.accent,
                        contentColor = p.accentOn
                    )
                ) {
                    if (ui.isInspecting) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(18.dp),
                            strokeWidth = 2.dp,
                            color = p.accentOn
                        )
                        Spacer(Modifier.width(10.dp))
                        Text("Inspecting…", fontWeight = FontWeight.SemiBold)
                    } else {
                        Icon(Icons.Outlined.Download, contentDescription = null, modifier = Modifier.size(18.dp))
                        Spacer(Modifier.width(8.dp))
                        Text("Inspect & Download", fontWeight = FontWeight.SemiBold)
                    }
                }

                OutlinedButton(
                    onClick = { showBatchDialog = true },
                    modifier = Modifier.height(50.dp),
                    shape = RoundedCornerShape(14.dp),
                    border = BorderStroke(1.dp, p.border),
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = p.ink)
                ) {
                    Icon(Icons.Outlined.ListAlt, contentDescription = "Batch", modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text("Batch")
                }
            }
        }

        if (ui.incompleteItems.isNotEmpty()) {
            Spacer(Modifier.height(16.dp))
            IncompleteDownloadsSection(
                items = ui.incompleteItems,
                onResume = { vm.resumeIncompleteItem(it) },
                onResumeAll = { vm.resumeAllIncomplete() },
                onDelete = { vm.deleteIncompleteItem(it) },
                onClearAll = { vm.clearAllIncomplete() }
            )
        }

        Spacer(Modifier.height(20.dp))
        SectionHeader("Supported Engines")
        Spacer(Modifier.height(8.dp))

        // Clean 2x2 Capability Grid
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            CapabilityTile(
                modifier = Modifier.weight(1f),
                icon = Icons.Outlined.Send,
                title = "Telegram MTProto",
                detail = "Public, private /c/, folders, albums & Saved forwards"
            )
            CapabilityTile(
                modifier = Modifier.weight(1f),
                icon = Icons.Outlined.Description,
                title = "Text Only (.md)",
                detail = "Exact Markdown formatting & topic filename"
            )
        }
        Spacer(Modifier.height(12.dp))
        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            CapabilityTile(
                modifier = Modifier.weight(1f),
                icon = Icons.Outlined.Movie,
                title = "Video / MP3",
                detail = "Choose MP4 quality (up to 4K) or extract MP3 audio"
            )
            CapabilityTile(
                modifier = Modifier.weight(1f),
                icon = Icons.Outlined.PictureAsPdf,
                title = "Direct Files & Web",
                detail = "PDFs, ZIPs & embedded webpage media — zero login"
            )
        }
        Spacer(Modifier.height(24.dp))
    }

    // Batch Queue Dialog
    if (showBatchDialog) {
        AlertDialog(
            onDismissRequest = { showBatchDialog = false },
            containerColor = p.surface,
            title = { Text("Batch Links", color = p.ink, fontWeight = FontWeight.SemiBold) },
            text = {
                Column {
                    Text(
                        "Paste multiple Telegram or web URLs (one per line), or import a .txt file.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = p.inkMuted
                    )
                    Spacer(Modifier.height(10.dp))
                    OutlinedTextField(
                        value = batchText,
                        onValueChange = { batchText = it },
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(160.dp),
                        placeholder = { Text("https://...\nhttps://...", color = p.inkMuted.copy(alpha = 0.6f)) },
                        colors = OutlinedTextFieldDefaults.colors(
                            focusedBorderColor = p.accent,
                            unfocusedBorderColor = p.border,
                            focusedTextColor = p.ink,
                            unfocusedTextColor = p.ink
                        )
                    )
                    Spacer(Modifier.height(8.dp))
                    TextButton(onClick = { txtPicker.launch(arrayOf("text/plain", "*/*")) }) {
                        Icon(Icons.Outlined.FolderOpen, contentDescription = null, tint = p.accent)
                        Spacer(Modifier.width(6.dp))
                        Text("Load from .txt file", color = p.accent)
                    }
                }
            },
            confirmButton = {
                Button(
                    onClick = {
                        showBatchDialog = false
                        vm.runBatchText(batchText)
                    },
                    colors = ButtonDefaults.buttonColors(containerColor = p.accent, contentColor = p.accentOn)
                ) { Text("Queue All") }
            },
            dismissButton = {
                TextButton(onClick = { showBatchDialog = false }) { Text("Cancel", color = p.inkMuted) }
            }
        )
    }

    // Bottom Sheet: Video MP4 vs MP3 + Quality Picker OR HTML Resource Picker
    val inspected = ui.inspectResult
    if (inspected != null) {
        val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
        ModalBottomSheet(
            onDismissRequest = { vm.clearInspectSheet() },
            sheetState = sheetState,
            containerColor = p.surface,
            contentColor = p.ink
        ) {
            when (inspected.kind) {
                "telegram_post" -> {
                    TelegramPostSheetContent(
                        result = inspected,
                        onDownloadMedia = { vm.downloadTelegramSingleMedia(inspected) },
                        onDownloadText = { vm.downloadTelegramText(inspected) },
                        onDownloadAlbum = { includeText -> vm.downloadTelegramAlbumAll(inspected, includeText) }
                    )
                }
                "terabox" -> {
                    TeraBoxSheetContent(
                        result = inspected,
                        onSaveCookie = { ck -> vm.saveTeraBoxCookie(ck, reinspectUrl = inspected.url) },
                        onDownloadFile = { file, preview, mode -> vm.startTeraBoxDownload(inspected, file, preview, mode) }
                    )
                }
                "video" -> {
                    VideoPickerSheetContent(
                        result = inspected,
                        onPick = { mode, quality -> vm.startVideoDownload(inspected, mode, quality) }
                    )
                }
                "html_gallery" -> {
                    HtmlGallerySheetContent(
                        result = inspected,
                        onPickSingle = { vm.startHtmlCandidate(it) },
                        onPickAll = { vm.startAllHtmlCandidates(inspected.htmlItems) }
                    )
                }
            }
        }
    }
}

@Composable
private fun CapabilityTile(
    modifier: Modifier,
    icon: ImageVector,
    title: String,
    detail: String
) {
    val p = LocalStudioPalette.current
    StudioCard(modifier = modifier) {
        Icon(icon, contentDescription = null, tint = p.accent, modifier = Modifier.size(20.dp))
        Spacer(Modifier.height(10.dp))
        Text(title, style = MaterialTheme.typography.titleMedium, color = p.ink)
        Spacer(Modifier.height(4.dp))
        Text(detail, style = MaterialTheme.typography.labelMedium, color = p.inkMuted)
    }
}

@Composable
private fun TelegramPostSheetContent(
    result: InspectResult,
    onDownloadMedia: () -> Unit,
    onDownloadText: () -> Unit,
    onDownloadAlbum: (includeText: Boolean) -> Unit
) {
    val p = LocalStudioPalette.current
    val albumCount = result.albumItems.size

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp, vertical = 8.dp)
            .padding(bottom = 26.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            StudioTag(label = if (albumCount > 1) "Album • $albumCount files" else "Telegram Post")
            if (result.site.isNotBlank()) {
                StudioTag(label = result.site, color = p.inkMuted, softBg = p.surfaceElevated)
            }
        }

        StudioCard(elevated = true) {
            Text(
                text = result.filename.ifBlank { result.title },
                style = MaterialTheme.typography.titleMedium,
                color = p.ink,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis
            )
            Spacer(Modifier.height(4.dp))
            Text(
                text = "${formatBytes(result.sizeBytes)} • ${result.mimeType.ifBlank { "original binary" }}",
                style = MaterialTheme.typography.labelMedium,
                color = p.inkMuted
            )
        }

        if (result.hasText && result.preview.isNotBlank()) {
            StudioCard {
                Text(
                    text = "Caption / Post Text (${result.textFilename})",
                    style = MaterialTheme.typography.labelMedium,
                    color = p.accent,
                    fontWeight = FontWeight.SemiBold
                )
                Spacer(Modifier.height(6.dp))
                Text(
                    text = result.preview,
                    style = MaterialTheme.typography.bodyMedium,
                    color = p.ink,
                    maxLines = 4,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }

        if (albumCount > 1) {
            Button(
                onClick = { onDownloadAlbum(false) },
                modifier = Modifier.fillMaxWidth().height(48.dp),
                shape = RoundedCornerShape(12.dp),
                colors = ButtonDefaults.buttonColors(containerColor = p.accent, contentColor = p.accentOn)
            ) {
                Text("Download All $albumCount Album Files", fontWeight = FontWeight.SemiBold)
            }
            if (result.hasText) {
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    OutlinedButton(
                        onClick = { onDownloadAlbum(true) },
                        modifier = Modifier.weight(1f).height(46.dp),
                        shape = RoundedCornerShape(12.dp),
                        border = BorderStroke(1.dp, p.border),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = p.ink)
                    ) { Text("Album + .md") }
                    OutlinedButton(
                        onClick = onDownloadText,
                        modifier = Modifier.weight(1f).height(46.dp),
                        shape = RoundedCornerShape(12.dp),
                        border = BorderStroke(1.dp, p.border),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = p.accent)
                    ) { Text("Text Only (.md)") }
                }
            }
        } else {
            Button(
                onClick = onDownloadMedia,
                modifier = Modifier.fillMaxWidth().height(48.dp),
                shape = RoundedCornerShape(12.dp),
                colors = ButtonDefaults.buttonColors(containerColor = p.accent, contentColor = p.accentOn)
            ) {
                Text("Download Original File", fontWeight = FontWeight.SemiBold)
            }
            if (result.hasText) {
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    OutlinedButton(
                        onClick = onDownloadText,
                        modifier = Modifier.weight(1f).height(46.dp),
                        shape = RoundedCornerShape(12.dp),
                        border = BorderStroke(1.dp, p.border),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = p.accent)
                    ) { Text("Save Text (.md)") }
                    OutlinedButton(
                        onClick = { onDownloadAlbum(true) },
                        modifier = Modifier.weight(1f).height(46.dp),
                        shape = RoundedCornerShape(12.dp),
                        border = BorderStroke(1.dp, p.border),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = p.ink)
                    ) { Text("Both (File + .md)") }
                }
            }
        }
    }
}

@Composable
private fun VideoPickerSheetContent(
    result: InspectResult,
    onPick: (mediaMode: String, quality: com.tmedia.app.model.VideoQualityOption?) -> Unit
) {
    val p = LocalStudioPalette.current
    var selectedMode by remember { mutableStateOf("mp4") }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp, vertical = 8.dp)
            .padding(bottom = 26.dp)
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            StudioTag(label = result.site.ifBlank { "Video" })
            val dur = formatDurationSec(result.durationSec)
            if (dur.isNotEmpty()) StudioTag(label = dur, color = p.inkMuted, softBg = p.surfaceElevated)
        }
        Spacer(Modifier.height(8.dp))
        Text(
            text = result.title,
            style = MaterialTheme.typography.titleLarge,
            color = p.ink,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis
        )

        Spacer(Modifier.height(16.dp))

        // Segmented Format Switch: MP4 vs MP3
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(14.dp))
                .background(p.surfaceElevated)
                .border(1.dp, p.border, RoundedCornerShape(14.dp))
                .padding(4.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            listOf("mp4" to "Video (MP4)", "mp3" to "Audio Only (MP3)").forEach { (key, label) ->
                val active = selectedMode == key
                Box(
                    modifier = Modifier
                        .weight(1f)
                        .clip(RoundedCornerShape(10.dp))
                        .background(if (active) p.accent else p.surfaceElevated)
                        .clickable { selectedMode = key }
                        .padding(vertical = 10.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        text = label,
                        style = MaterialTheme.typography.labelMedium,
                        color = if (active) p.accentOn else p.inkMuted,
                        fontWeight = FontWeight.SemiBold
                    )
                }
            }
        }

        Spacer(Modifier.height(16.dp))

        if (selectedMode == "mp3") {
            StudioCard(elevated = true) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.AudioFile, contentDescription = null, tint = p.accent, modifier = Modifier.size(22.dp))
                    Spacer(Modifier.width(12.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text("MP3 Studio Audio", style = MaterialTheme.typography.titleMedium, color = p.ink)
                        Text("Extracted via FFmpeg libmp3lame (192kbps VBR)", style = MaterialTheme.typography.labelMedium, color = p.inkMuted)
                    }
                }
                Spacer(Modifier.height(14.dp))
                Button(
                    onClick = { onPick("mp3", null) },
                    modifier = Modifier.fillMaxWidth().height(48.dp),
                    shape = RoundedCornerShape(12.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = p.accent, contentColor = p.accentOn)
                ) {
                    Text("Download MP3 Audio", fontWeight = FontWeight.SemiBold)
                }
            }
        } else {
            Text("Choose supported MP4 quality", style = MaterialTheme.typography.labelMedium, color = p.inkMuted)
            Spacer(Modifier.height(8.dp))
            LazyColumn(
                modifier = Modifier.fillMaxWidth().height(260.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                items(result.qualities) { q ->
                    Surface(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .clickable { onPick("mp4", q) },
                        shape = RoundedCornerShape(14.dp),
                        color = p.surfaceElevated,
                        border = BorderStroke(1.dp, p.border)
                    ) {
                        Row(
                            modifier = Modifier.padding(horizontal = 16.dp, vertical = 14.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text(q.label, style = MaterialTheme.typography.titleMedium, color = p.ink)
                                if (q.note.isNotBlank()) {
                                    Text(q.note, style = MaterialTheme.typography.labelMedium, color = p.inkMuted)
                                }
                            }
                            StudioTag(label = formatBytes(q.sizeBytes))
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun HtmlGallerySheetContent(
    result: InspectResult,
    onPickSingle: (com.tmedia.app.model.HtmlCandidateItem) -> Unit,
    onPickAll: () -> Unit
) {
    val p = LocalStudioPalette.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp, vertical = 8.dp)
            .padding(bottom = 26.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(result.title.ifBlank { "Media & Files Found" }, style = MaterialTheme.typography.titleLarge, color = p.ink)
                Text("${result.htmlItems.size} item(s) detected", style = MaterialTheme.typography.labelMedium, color = p.inkMuted)
            }
            if (result.htmlItems.size > 1) {
                Button(
                    onClick = onPickAll,
                    shape = RoundedCornerShape(10.dp),
                    contentPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = p.accent, contentColor = p.accentOn)
                ) { Text("Download All") }
            }
        }
        Spacer(Modifier.height(12.dp))
        LazyColumn(
            modifier = Modifier.fillMaxWidth().height(290.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            items(result.htmlItems) { item ->
                Surface(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(14.dp))
                        .clickable { onPickSingle(item) },
                    shape = RoundedCornerShape(14.dp),
                    color = p.surfaceElevated,
                    border = BorderStroke(1.dp, p.border)
                ) {
                    Row(
                        modifier = Modifier.padding(14.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        StudioTag(label = item.kind)
                        Spacer(Modifier.width(12.dp))
                        Text(
                            text = item.filename,
                            style = MaterialTheme.typography.bodyMedium,
                            color = p.ink,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f)
                        )
                        Icon(Icons.Outlined.Language, contentDescription = null, tint = p.inkMuted, modifier = Modifier.size(18.dp))
                    }
                }
            }
        }
    }
}

@Composable
private fun TeraBoxSheetContent(
    result: InspectResult,
    onSaveCookie: (String) -> Unit,
    onDownloadFile: (file: com.tmedia.app.model.TeraBoxFileItem, preview: Boolean, mode: String) -> Unit
) {
    val p = LocalStudioPalette.current
    var cookieInput by remember { mutableStateOf("") }
    var showCookieBox by remember { mutableStateOf(result.needsCookie) }
    val files = result.teraboxFiles

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp, vertical = 8.dp)
            .padding(bottom = 26.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            StudioTag(label = "TeraBox • ${files.size} file${if (files.size == 1) "" else "s"}")
            if (result.site.isNotBlank()) {
                StudioTag(label = result.site, color = p.inkMuted, softBg = p.surfaceElevated)
            }
        }

        if (showCookieBox) {
            StudioCard {
                Text("TeraBox 'ndus' Cookie (One-Time Setup)", style = MaterialTheme.typography.titleSmall, color = p.warning, fontWeight = FontWeight.SemiBold)
                Spacer(Modifier.height(4.dp))
                Text(
                    "TeraBox requires a logged-in 'ndus' cookie for full original file downloads. Saved privately on device.",
                    style = MaterialTheme.typography.labelMedium,
                    color = p.inkMuted
                )
                Spacer(Modifier.height(8.dp))
                OutlinedTextField(
                    value = cookieInput,
                    onValueChange = { cookieInput = it },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                    placeholder = { Text("Paste ndus=... or cookie value", color = p.inkMuted.copy(alpha = 0.6f)) },
                    colors = OutlinedTextFieldDefaults.colors(
                        focusedBorderColor = p.accent,
                        unfocusedBorderColor = p.border,
                        focusedTextColor = p.ink,
                        unfocusedTextColor = p.ink
                    )
                )
                Spacer(Modifier.height(8.dp))
                Button(
                    onClick = { if (cookieInput.isNotBlank()) onSaveCookie(cookieInput.trim()) },
                    enabled = cookieInput.isNotBlank(),
                    modifier = Modifier.fillMaxWidth().height(42.dp),
                    shape = RoundedCornerShape(10.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = p.accent, contentColor = p.accentOn)
                ) {
                    Text("Save Cookie & Unlock Full Download", fontWeight = FontWeight.SemiBold)
                }
            }
        }

        LazyColumn(
            modifier = Modifier.fillMaxWidth().height(if (files.size > 1) 260.dp else 180.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            items(files) { file ->
                StudioCard(elevated = true) {
                    Text(
                        text = file.filename,
                        style = MaterialTheme.typography.titleMedium,
                        color = p.ink,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis
                    )
                    Spacer(Modifier.height(4.dp))
                    val durTxt = formatDurationSec(file.durationSec)
                    Text(
                        text = listOfNotNull(
                            formatBytes(file.sizeBytes),
                            if (durTxt.isNotEmpty()) durTxt else null,
                            if (file.isVideo) "Video" else "File"
                        ).joinToString(" • "),
                        style = MaterialTheme.typography.labelMedium,
                        color = p.inkMuted
                    )
                    Spacer(Modifier.height(10.dp))
                    if (file.hasDlink) {
                        Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Button(
                                onClick = { onDownloadFile(file, false, "mp4") },
                                modifier = Modifier.weight(1f).height(44.dp),
                                shape = RoundedCornerShape(10.dp),
                                colors = ButtonDefaults.buttonColors(containerColor = p.accent, contentColor = p.accentOn)
                            ) { Text("Download Full File", fontWeight = FontWeight.SemiBold) }
                            if (file.isVideo) {
                                OutlinedButton(
                                    onClick = { onDownloadFile(file, false, "mp3") },
                                    modifier = Modifier.height(44.dp),
                                    shape = RoundedCornerShape(10.dp),
                                    border = BorderStroke(1.dp, p.border),
                                    colors = ButtonDefaults.outlinedButtonColors(contentColor = p.accent)
                                ) { Text("MP3") }
                            }
                        }
                    } else if (file.hasPreview) {
                        Button(
                            onClick = { onDownloadFile(file, true, "mp4") },
                            modifier = Modifier.fillMaxWidth().height(44.dp),
                            shape = RoundedCornerShape(10.dp),
                            colors = ButtonDefaults.buttonColors(containerColor = p.accent, contentColor = p.accentOn)
                        ) { Text("Download ${file.previewLabel.ifBlank { "30s Preview (MP4)" }}", fontWeight = FontWeight.SemiBold) }
                    } else {
                        Text(
                            text = "Paste your TeraBox 'ndus' cookie above to download this file.",
                            style = MaterialTheme.typography.labelMedium,
                            color = p.warning
                        )
                    }
                }
            }
        }
    }
}

private fun detectUrlHint(raw: String): String? {
    val s = raw.trim().lowercase()
    if (s.isEmpty()) return null
    if (s.startsWith("tg://") || "t.me/" in s || "telegram.me/" in s || "telegram.dog/" in s) return "Telegram Link"
    if ("mega.nz/" in s || "mega.co.nz/" in s) return "MEGA Cloud"
    if ("terabox" in s || "1024tera" in s || "terafileshare" in s || "teraboxlink" in s || "freeterabox" in s || "nephobox" in s || "mirrobox" in s || "4funbox" in s || "dubox.com" in s) return "TeraBox Share"
    if ("youtube.com" in s || "youtu.be" in s || "tiktok.com" in s || "instagram.com" in s || "facebook.com" in s || "fb.watch" in s) return "Social Video"
    if (Regex("\\.(pdf|zip|rar|7z|apk|docx?|xlsx?|png|jpe?g)(\\?|$)").containsMatchIn(s)) return "Direct File"
    if (Regex("\\.(mp4|mkv|webm|m3u8|mp3|m4a)(\\?|$)").containsMatchIn(s)) return "Stream / Media"
    if ("." in s) return "Website URL"
    return null
}
