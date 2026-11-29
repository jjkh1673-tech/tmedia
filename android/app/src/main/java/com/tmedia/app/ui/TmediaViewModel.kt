package com.tmedia.app.ui

import android.app.Application
import android.content.Context
import android.net.Uri
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.tmedia.app.bridge.DownloadProgressBridge
import com.tmedia.app.bridge.PythonBridge
import com.tmedia.app.media.FfmpegRunner
import com.tmedia.app.model.AppSettings
import com.tmedia.app.model.AppThemeId
import com.tmedia.app.model.DoctorStats
import com.tmedia.app.model.DownloadTask
import com.tmedia.app.model.FetchMode
import com.tmedia.app.model.HtmlCandidateItem
import com.tmedia.app.model.IncompleteItem
import com.tmedia.app.model.InspectResult
import com.tmedia.app.model.MainTab
import com.tmedia.app.model.TaskState
import com.tmedia.app.model.TelegramStatus
import com.tmedia.app.model.TeraBoxFileItem
import com.tmedia.app.model.VideoQualityOption
import com.tmedia.app.service.DownloadForegroundService
import com.tmedia.app.storage.DownloadSaver
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

data class TmediaUiState(
    val activeTab: MainTab = MainTab.DOWNLOAD,
    val urlInput: String = "",
    val fetchMode: FetchMode = FetchMode.AUTO,
    val isInspecting: Boolean = false,
    val inspectResult: InspectResult? = null,
    val inspectError: String? = null,
    val tasks: List<DownloadTask> = emptyList(),
    val incompleteItems: List<IncompleteItem> = emptyList(),
    val telegramStatus: TelegramStatus = TelegramStatus(),
    val telegramBusy: Boolean = false,
    val telegramCodeSent: Boolean = false,
    val telegramNeeds2Fa: Boolean = false,
    val telegramMessage: String? = null,
    val settings: AppSettings = AppSettings(),
    val doctor: DoctorStats = DoctorStats(),
    val bannerMessage: String? = null,
    val markdownPreviewTitle: String? = null,
    val markdownPreviewText: String? = null
)

class TmediaViewModel(application: Application) : AndroidViewModel(application) {

    private val prefs = application.getSharedPreferences("tmedia_studio_prefs", Context.MODE_PRIVATE)
    private val cancelFlags = ConcurrentHashMap<String, AtomicBoolean>()

    private val _ui = MutableStateFlow(
        TmediaUiState(
            settings = loadSettings(),
            tasks = loadHistory()
        )
    )
    val ui: StateFlow<TmediaUiState> = _ui.asStateFlow()

    init {
        refreshTelegramAndDoctor()
        refreshIncomplete()
    }

    fun refreshIncomplete() {
        viewModelScope.launch {
            runCatching { PythonBridge.listIncomplete() }.onSuccess { items ->
                _ui.update { it.copy(incompleteItems = items) }
            }
        }
    }

    fun resumeIncompleteItem(item: IncompleteItem) {
        _ui.update { it.copy(activeTab = MainTab.TASKS, bannerMessage = "Resuming ${item.title}") }
        enqueueDownload(
            rawUrl = item.sourceUrl,
            title = item.title,
            kind = item.kind,
            mediaMode = item.mediaMode,
            qualityHeight = item.qualityHeight,
            formatId = item.formatId,
            albumMsgId = item.albumMsgId,
            textFormatOverride = item.textFormat
        )
    }

    fun resumeAllIncomplete() {
        val current = _ui.value.incompleteItems
        if (current.isEmpty()) return
        _ui.update { it.copy(activeTab = MainTab.TASKS, bannerMessage = "Resuming ${current.size} incomplete item(s)…") }
        current.forEach { item ->
            enqueueDownload(
                rawUrl = item.sourceUrl,
                title = item.title,
                kind = item.kind,
                mediaMode = item.mediaMode,
                qualityHeight = item.qualityHeight,
                formatId = item.formatId,
                albumMsgId = item.albumMsgId,
                textFormatOverride = item.textFormat
            )
        }
    }

    fun deleteIncompleteItem(item: IncompleteItem) {
        viewModelScope.launch {
            runCatching { PythonBridge.removeIncomplete(item.id, deleteFiles = true) }
            refreshIncomplete()
        }
    }

    fun clearAllIncomplete() {
        viewModelScope.launch {
            runCatching { PythonBridge.clearAllIncomplete() }
            refreshIncomplete()
        }
    }

    fun refreshTelegramAndDoctor() {
        viewModelScope.launch {
            runCatching { PythonBridge.getTelegramStatus() }.onSuccess { st ->
                _ui.update { it.copy(telegramStatus = st) }
            }
            runCatching { PythonBridge.doctorInfo() }.onSuccess { doc ->
                _ui.update { it.copy(doctor = doc) }
            }
        }
    }

    fun selectTab(tab: MainTab) {
        _ui.update { it.copy(activeTab = tab) }
    }

    fun updateUrlInput(value: String) {
        _ui.update { it.copy(urlInput = value, inspectError = null) }
    }

    fun setFetchMode(mode: FetchMode) {
        _ui.update { it.copy(fetchMode = mode) }
    }

    fun clearBanner() {
        _ui.update { it.copy(bannerMessage = null) }
    }

    fun clearInspectSheet() {
        _ui.update { it.copy(inspectResult = null) }
    }

    fun closeMarkdownPreview() {
        _ui.update { it.copy(markdownPreviewTitle = null, markdownPreviewText = null) }
    }

    fun openTaskItem(task: DownloadTask) {
        val ctx = getApplication<Application>()
        val uri = task.savedUriString ?: return
        if (task.title.endsWith(".md", ignoreCase = true) || task.title.endsWith(".txt", ignoreCase = true)) {
            val content = DownloadSaver.readTextFromUri(ctx, uri)
            if (content != null) {
                _ui.update { it.copy(markdownPreviewTitle = task.title, markdownPreviewText = content) }
                return
            }
        }
        runCatching {
            DownloadSaver.openFileIntent(ctx, uri, task.mimeType)
        }.onFailure {
            _ui.update { s -> s.copy(bannerMessage = "Saved in ${task.savedDisplayPath}") }
        }
    }

    fun shareTaskItem(task: DownloadTask) {
        val ctx = getApplication<Application>()
        val uri = task.savedUriString ?: return
        runCatching {
            DownloadSaver.shareFileIntent(ctx, uri, task.mimeType, task.title)
        }
    }

    fun setTheme(themeId: AppThemeId) {
        _ui.update { it.copy(settings = it.settings.copy(themeId = themeId)) }
        saveSettings(_ui.value.settings)
    }

    fun setTextFormat(fmt: String) {
        _ui.update { it.copy(settings = it.settings.copy(textFormat = fmt)) }
        saveSettings(_ui.value.settings)
    }

    fun setPreferredQuality(height: Int) {
        _ui.update { it.copy(settings = it.settings.copy(preferredQuality = height)) }
        saveSettings(_ui.value.settings)
    }

    fun setAutoAskFormat(ask: Boolean) {
        _ui.update { it.copy(settings = it.settings.copy(autoAskFormat = ask)) }
        saveSettings(_ui.value.settings)
    }

    fun setMtprotoWorkers(workers: Int) {
        _ui.update { it.copy(settings = it.settings.copy(mtprotoWorkers = workers.coerceIn(1, 8))) }
        saveSettings(_ui.value.settings)
    }

    fun downloadTelegramSingleMedia(result: InspectResult) {
        _ui.update { it.copy(inspectResult = null) }
        enqueueDownload(
            rawUrl = result.url,
            title = result.filename.ifBlank { result.title },
            kind = "telegram_media",
            mediaMode = "mp4",
            qualityHeight = 0,
            formatId = ""
        )
    }

    fun downloadTelegramText(result: InspectResult) {
        _ui.update { it.copy(inspectResult = null) }
        enqueueDownload(
            rawUrl = result.url,
            title = result.textFilename.ifBlank { "telegram_post.md" },
            kind = "telegram_text",
            mediaMode = "mp4",
            qualityHeight = 0,
            formatId = ""
        )
    }

    fun downloadTelegramAlbumAll(result: InspectResult, includeText: Boolean = false) {
        _ui.update { it.copy(inspectResult = null, activeTab = MainTab.TASKS) }
        if (result.albumItems.isNotEmpty()) {
            result.albumItems.forEach { item ->
                enqueueDownload(
                    rawUrl = result.url,
                    title = item.filename,
                    kind = "telegram_media",
                    mediaMode = "mp4",
                    qualityHeight = 0,
                    formatId = "",
                    albumMsgId = item.messageId
                )
            }
        } else {
            enqueueDownload(
                rawUrl = result.url,
                title = result.filename.ifBlank { result.title },
                kind = "telegram_media",
                mediaMode = "mp4",
                qualityHeight = 0,
                formatId = ""
            )
        }
        if (includeText && result.hasText) {
            enqueueDownload(
                rawUrl = result.url,
                title = result.textFilename.ifBlank { "telegram_post.md" },
                kind = "telegram_text",
                mediaMode = "mp4",
                qualityHeight = 0,
                formatId = ""
            )
        }
    }

    fun inspectAndHandleUrl(rawOverride: String? = null) {
        val target = (rawOverride ?: _ui.value.urlInput).trim()
        if (target.isEmpty()) {
            _ui.update { it.copy(inspectError = "Paste a Telegram or website link first.") }
            return
        }
        if (rawOverride != null) {
            _ui.update { it.copy(urlInput = rawOverride, activeTab = MainTab.DOWNLOAD) }
        }
        _ui.update { it.copy(isInspecting = true, inspectError = null, inspectResult = null) }
        viewModelScope.launch {
            val res = runCatching {
                PythonBridge.inspectUrl(target, _ui.value.fetchMode.key)
            }.getOrElse {
                InspectResult(ok = false, error = it.localizedMessage ?: "Could not inspect URL.")
            }
            if (!res.ok) {
                _ui.update { it.copy(isInspecting = false, inspectError = res.error ?: "Failed to inspect URL.") }
                return@launch
            }
            when (res.kind) {
                "direct_file", "telegram_media", "telegram_text" -> {
                    _ui.update { it.copy(isInspecting = false) }
                    enqueueDownload(
                        rawUrl = res.url.ifBlank { target },
                        title = res.title.ifBlank { res.filename.ifBlank { "tmedia_download" } },
                        kind = res.kind,
                        mediaMode = "mp4",
                        qualityHeight = 0,
                        formatId = ""
                    )
                }
                "audio" -> {
                    _ui.update { it.copy(isInspecting = false) }
                    enqueueDownload(
                        rawUrl = res.url.ifBlank { target },
                        title = res.title,
                        kind = "audio",
                        mediaMode = if (res.filename.endsWith(".mp3", true)) "mp3" else "mp3",
                        qualityHeight = 0,
                        formatId = ""
                    )
                }
                "video" -> {
                    val s = _ui.value.settings
                    if (!s.autoAskFormat && res.qualities.isNotEmpty()) {
                        val chosen = res.qualities.firstOrNull { it.height == s.preferredQuality } ?: res.qualities.first()
                        _ui.update { it.copy(isInspecting = false) }
                        enqueueDownload(
                            rawUrl = res.url,
                            title = res.title,
                            kind = "video",
                            mediaMode = "mp4",
                            qualityHeight = chosen.height,
                            formatId = chosen.formatId
                        )
                    } else {
                        _ui.update { it.copy(isInspecting = false, inspectResult = res) }
                    }
                }
                else -> {
                    _ui.update { it.copy(isInspecting = false, inspectResult = res) }
                }
            }
        }
    }

    fun startVideoDownload(result: InspectResult, mediaMode: String, quality: VideoQualityOption?) {
        _ui.update { it.copy(inspectResult = null) }
        val suffix = if (mediaMode == "mp3") " (MP3)" else if (quality != null) " (${quality.label})" else ""
        enqueueDownload(
            rawUrl = result.url,
            title = result.title + suffix,
            kind = "video",
            mediaMode = mediaMode,
            qualityHeight = quality?.height ?: 0,
            formatId = quality?.formatId ?: ""
        )
    }

    fun startTeraBoxDownload(result: InspectResult, file: TeraBoxFileItem, preview: Boolean, mediaMode: String = "mp4") {
        _ui.update { it.copy(inspectResult = null) }
        val fmtSpec = if (preview) "preview:${file.fsId}" else file.fsId
        val label = if (preview) "${file.filename} (30s Preview)" else if (mediaMode == "mp3") "${file.filename} (MP3)" else file.filename
        enqueueDownload(
            rawUrl = result.url,
            title = label,
            kind = "terabox",
            mediaMode = mediaMode,
            qualityHeight = 0,
            formatId = fmtSpec
        )
    }

    fun saveTeraBoxCookie(rawCookie: String, reinspectUrl: String? = null) {
        viewModelScope.launch {
            runCatching { PythonBridge.saveTeraBoxCookie(rawCookie) }.onSuccess {
                refreshTelegramAndDoctor()
                _ui.update { it.copy(bannerMessage = if (rawCookie.isBlank()) "TeraBox cookie cleared." else "TeraBox cookie saved!") }
                if (!reinspectUrl.isNullOrBlank()) {
                    inspectAndHandleUrl(reinspectUrl)
                }
            }
        }
    }

    fun startHtmlCandidate(item: HtmlCandidateItem) {
        _ui.update { it.copy(inspectResult = null) }
        inspectAndHandleUrl(item.url)
    }

    fun startAllHtmlCandidates(items: List<HtmlCandidateItem>) {
        _ui.update { it.copy(inspectResult = null, activeTab = MainTab.TASKS) }
        items.forEach { item ->
            enqueueDownload(
                rawUrl = item.url,
                title = item.filename,
                kind = if (item.kind == "VIDEO") "video" else if (item.kind == "AUDIO") "audio" else "direct_file",
                mediaMode = if (item.kind == "AUDIO") "mp3" else "mp4",
                qualityHeight = 0,
                formatId = ""
            )
        }
    }

    fun runBatchText(rawLines: String) {
        val urls = rawLines.lines().map { it.trim() }.filter { it.isNotEmpty() && !it.startsWith("#") }.distinct()
        if (urls.isEmpty()) {
            _ui.update { it.copy(bannerMessage = "No valid URLs found in batch list.") }
            return
        }
        _ui.update { it.copy(activeTab = MainTab.TASKS, bannerMessage = "Queued ${urls.size} item(s) for download.") }
        viewModelScope.launch {
            for (u in urls) {
                val res = runCatching { PythonBridge.inspectUrl(u, _ui.value.fetchMode.key) }.getOrNull()
                if (res != null && res.ok) {
                    val q = res.qualities.firstOrNull()
                    val tb0 = res.teraboxFiles.firstOrNull()
                    val fmtId = if (res.kind == "terabox" && tb0 != null) {
                        if (tb0.hasDlink) tb0.fsId else if (tb0.hasPreview) "preview:${tb0.fsId}" else tb0.fsId
                    } else (q?.formatId ?: "")
                    enqueueDownload(
                        rawUrl = res.url.ifBlank { u },
                        title = res.title.ifBlank { res.filename.ifBlank { u } },
                        kind = if (res.kind == "html_gallery") "direct_file" else res.kind,
                        mediaMode = if (res.kind == "audio") "mp3" else "mp4",
                        qualityHeight = q?.height ?: 0,
                        formatId = fmtId
                    )
                }
            }
        }
    }

    fun cancelTask(taskId: String) {
        cancelFlags[taskId]?.set(true)
        _ui.update { state ->
            state.copy(
                tasks = state.tasks.map {
                    if (it.id == taskId && (it.state == TaskState.DOWNLOADING || it.state == TaskState.QUEUED)) {
                        it.copy(state = TaskState.CANCELLED, phaseLabel = "Cancelled")
                    } else it
                }
            )
        }
    }

    fun removeTask(taskId: String) {
        _ui.update { state ->
            val updated = state.tasks.filterNot { it.id == taskId }
            saveHistory(updated)
            state.copy(tasks = updated)
        }
    }

    private fun enqueueDownload(
        rawUrl: String,
        title: String,
        kind: String,
        mediaMode: String,
        qualityHeight: Int,
        formatId: String,
        albumMsgId: Int = 0,
        textFormatOverride: String? = null
    ) {
        val taskId = UUID.randomUUID().toString()
        val cancelFlag = AtomicBoolean(false)
        cancelFlags[taskId] = cancelFlag

        val initial = DownloadTask(
            id = taskId,
            title = title,
            sourceUrl = rawUrl,
            kind = kind,
            state = TaskState.DOWNLOADING,
            phaseLabel = "Starting…"
        )
        _ui.update {
            it.copy(
                tasks = listOf(initial) + it.tasks,
                activeTab = MainTab.TASKS
            )
        }

        val ctx = getApplication<Application>()
        viewModelScope.launch(Dispatchers.IO) {
            DownloadForegroundService.update(ctx, title, "Preparing download…", -1)
            val bridge = object : DownloadProgressBridge {
                override fun onProgress(phase: String, doneBytes: Long, totalBytes: Long, speedBps: Double) {
                    val pct = if (totalBytes > 0) ((doneBytes * 100L) / totalBytes).toInt().coerceIn(0, 100) else -1
                    DownloadForegroundService.update(ctx, title, phase, pct)
                    _ui.update { state ->
                        state.copy(
                            tasks = state.tasks.map { t ->
                                if (t.id == taskId) {
                                    t.copy(
                                        phaseLabel = phase,
                                        downloadedBytes = doneBytes,
                                        totalBytes = totalBytes,
                                        speedBps = speedBps
                                    )
                                } else t
                            }
                        )
                    }
                }
            }

            try {
                val res = PythonBridge.executeDownload(
                    rawUrl = rawUrl,
                    kind = kind,
                    mediaMode = mediaMode,
                    qualityHeight = qualityHeight,
                    formatId = formatId,
                    textFormat = textFormatOverride ?: _ui.value.settings.textFormat,
                    progressBridge = bridge,
                    cancelFlag = cancelFlag,
                    workers = _ui.value.settings.mtprotoWorkers,
                    albumMsgId = albumMsgId,
                    titleHint = title
                )
                if (!res.ok) {
                    val finalState = if (cancelFlag.get()) TaskState.CANCELLED else TaskState.FAILED
                    updateTaskDone(taskId, finalState, error = res.error)
                    refreshIncomplete()
                    return@launch
                }

                var finalFile = File(res.filePath)
                if (res.ffmpegAction != "none") {
                    _ui.update { s ->
                        s.copy(tasks = s.tasks.map { if (it.id == taskId) it.copy(state = TaskState.PROCESSING_FFMPEG, phaseLabel = "FFmpeg processing…") else it })
                    }
                    DownloadForegroundService.update(ctx, title, "FFmpeg processing…", -1)
                    val outTemp = File(finalFile.parentFile, "out_${res.filename}")
                    val ffRes = when (res.ffmpegAction) {
                        "mux_mp4" -> FfmpegRunner.muxMp4(finalFile, File(res.audioPath), outTemp)
                        "remux_mp4" -> FfmpegRunner.remuxMp4(finalFile, outTemp)
                        "to_mp3" -> FfmpegRunner.convertToMp3(finalFile, outTemp)
                        "scale_mp4" -> FfmpegRunner.scaleMp4(finalFile, outTemp, res.scaleHeight)
                        else -> FfmpegRunner.FfmpegResult(true, finalFile)
                    }
                    if (!ffRes.ok || ffRes.outputFile == null) {
                        updateTaskDone(taskId, TaskState.FAILED, error = ffRes.error ?: "FFmpeg conversion failed.")
                        refreshIncomplete()
                        return@launch
                    }
                    finalFile = ffRes.outputFile
                }

                val saved = DownloadSaver.saveToPublicDownloads(
                    context = ctx,
                    sourceFile = finalFile,
                    desiredName = res.filename,
                    mimeType = res.mimeType
                )
                runCatching { PythonBridge.removeIncomplete(res.jobId, deleteFiles = true) }
                runCatching { finalFile.parentFile?.deleteRecursively() }

                _ui.update { state ->
                    val updated = state.tasks.map { t ->
                        if (t.id == taskId) {
                            t.copy(
                                title = res.filename,
                                state = TaskState.COMPLETED,
                                phaseLabel = "Saved",
                                downloadedBytes = saved.bytes,
                                totalBytes = saved.bytes,
                                speedBps = 0.0,
                                savedUriString = saved.uriString,
                                savedDisplayPath = saved.displayPath,
                                mimeType = res.mimeType
                            )
                        } else t
                    }
                    saveHistory(updated)
                    state.copy(tasks = updated, bannerMessage = "Saved to ${saved.displayPath}")
                }
                refreshIncomplete()
            } catch (t: Throwable) {
                updateTaskDone(taskId, TaskState.FAILED, error = t.localizedMessage ?: "Download failed.")
                refreshIncomplete()
            } finally {
                cancelFlags.remove(taskId)
                val stillActive = _ui.value.tasks.any { it.state == TaskState.DOWNLOADING || it.state == TaskState.PROCESSING_FFMPEG }
                if (!stillActive) {
                    DownloadForegroundService.stop(ctx)
                }
            }
        }
    }

    private fun updateTaskDone(taskId: String, state: TaskState, error: String? = null) {
        _ui.update { s ->
            val updated = s.tasks.map { t ->
                if (t.id == taskId) t.copy(state = state, phaseLabel = if (state == TaskState.CANCELLED) "Cancelled" else "Failed", errorMessage = error) else t
            }
            saveHistory(updated)
            s.copy(tasks = updated)
        }
    }

    // --- Telegram auth actions ----------------------------------------------

    fun sendTelegramCode(apiId: String, apiHash: String, phone: String) {
        _ui.update { it.copy(telegramBusy = true, telegramMessage = null) }
        viewModelScope.launch {
            val res = PythonBridge.requestTelegramCode(apiId, apiHash, phone)
            if (res.optBoolean("ok")) {
                if (res.optBoolean("already_authorized")) {
                    _ui.update { it.copy(telegramBusy = false, telegramCodeSent = false, telegramNeeds2Fa = false, telegramMessage = "Connected!") }
                    refreshTelegramAndDoctor()
                } else {
                    _ui.update { it.copy(telegramBusy = false, telegramCodeSent = true, telegramMessage = "Verification code sent to Telegram.") }
                }
            } else {
                _ui.update { it.copy(telegramBusy = false, telegramMessage = res.optString("error", "Could not send code.")) }
            }
        }
    }

    fun submitTelegramVerification(code: String, password: String) {
        _ui.update { it.copy(telegramBusy = true, telegramMessage = null) }
        viewModelScope.launch {
            val res = PythonBridge.verifyTelegramCode(code, password)
            if (res.optBoolean("ok")) {
                _ui.update { it.copy(telegramBusy = false, telegramCodeSent = false, telegramNeeds2Fa = false, telegramMessage = "Connected as ${res.optString("account")}") }
                refreshTelegramAndDoctor()
            } else if (res.optBoolean("needs_password")) {
                _ui.update { it.copy(telegramBusy = false, telegramNeeds2Fa = true, telegramMessage = "Enter your Telegram 2FA cloud password.") }
            } else {
                _ui.update { it.copy(telegramBusy = false, telegramMessage = res.optString("error", "Verification failed.")) }
            }
        }
    }

    fun importProfileUri(uri: Uri) {
        val ctx = getApplication<Application>()
        _ui.update { it.copy(telegramBusy = true, telegramMessage = null) }
        viewModelScope.launch(Dispatchers.IO) {
            try {
                val temp = DownloadSaver.copyUriToTempFile(ctx, uri, "import_profile.tar.gz")
                val res = PythonBridge.importProfileArchive(temp.absolutePath)
                temp.delete()
                if (res.optBoolean("ok")) {
                    _ui.update { it.copy(telegramBusy = false, telegramMessage = "Profile imported! Zero re-login needed.") }
                    refreshTelegramAndDoctor()
                } else {
                    _ui.update { it.copy(telegramBusy = false, telegramMessage = res.optString("error", "Invalid profile archive.")) }
                }
            } catch (t: Throwable) {
                _ui.update { it.copy(telegramBusy = false, telegramMessage = t.localizedMessage ?: "Import failed.") }
            }
        }
    }

    fun exportProfileToDownloads() {
        val ctx = getApplication<Application>()
        _ui.update { it.copy(telegramBusy = true) }
        viewModelScope.launch(Dispatchers.IO) {
            val temp = File(ctx.cacheDir, "tmedia-profile-android.tar.gz")
            val res = PythonBridge.exportProfileArchive(temp.absolutePath)
            if (res.optBoolean("ok")) {
                val saved = DownloadSaver.saveToPublicDownloads(ctx, temp, "tmedia-profile-android.tar.gz", "application/gzip")
                temp.delete()
                _ui.update { it.copy(telegramBusy = false, telegramMessage = "Exported to ${saved.displayPath}") }
            } else {
                _ui.update { it.copy(telegramBusy = false, telegramMessage = res.optString("error", "Export failed.")) }
            }
        }
    }

    fun logoutTelegram() {
        viewModelScope.launch {
            PythonBridge.logoutTelegram()
            _ui.update { it.copy(telegramCodeSent = false, telegramNeeds2Fa = false, telegramMessage = "Logged out.") }
            refreshTelegramAndDoctor()
        }
    }

    // --- Persistence --------------------------------------------------------

    private fun loadSettings(): AppSettings = AppSettings(
        themeId = AppThemeId.fromKey(prefs.getString("theme_id", "obsidian")),
        textFormat = prefs.getString("text_format", "md") ?: "md",
        preferredQuality = prefs.getInt("pref_quality", 0),
        autoAskFormat = prefs.getBoolean("auto_ask_format", true),
        mtprotoWorkers = prefs.getInt("mtproto_workers", 4).coerceIn(1, 8)
    )

    private fun saveSettings(s: AppSettings) {
        prefs.edit()
            .putString("theme_id", s.themeId.key)
            .putString("text_format", s.textFormat)
            .putInt("pref_quality", s.preferredQuality)
            .putBoolean("auto_ask_format", s.autoAskFormat)
            .putInt("mtproto_workers", s.mtprotoWorkers)
            .apply()
    }

    private fun saveHistory(tasks: List<DownloadTask>) {
        val finished = tasks.filter { it.state == TaskState.COMPLETED || it.state == TaskState.FAILED }.take(40)
        val arr = JSONArray()
        for (t in finished) {
            arr.put(
                JSONObject().apply {
                    put("id", t.id)
                    put("title", t.title)
                    put("sourceUrl", t.sourceUrl)
                    put("kind", t.kind)
                    put("state", t.state.name)
                    put("downloadedBytes", t.downloadedBytes)
                    put("totalBytes", t.totalBytes)
                    put("savedUriString", t.savedUriString ?: "")
                    put("savedDisplayPath", t.savedDisplayPath)
                    put("mimeType", t.mimeType)
                    put("errorMessage", t.errorMessage ?: "")
                    put("createdAtMs", t.createdAtMs)
                }
            )
        }
        prefs.edit().putString("history_json", arr.toString()).apply()
    }

    private fun loadHistory(): List<DownloadTask> {
        val raw = prefs.getString("history_json", null) ?: return emptyList()
        return runCatching {
            val arr = JSONArray(raw)
            (0 until arr.length()).map { i ->
                val o = arr.getJSONObject(i)
                DownloadTask(
                    id = o.optString("id"),
                    title = o.optString("title"),
                    sourceUrl = o.optString("sourceUrl"),
                    kind = o.optString("kind"),
                    state = runCatching { TaskState.valueOf(o.optString("state")) }.getOrDefault(TaskState.COMPLETED),
                    phaseLabel = if (o.optString("state") == "COMPLETED") "Saved" else "Failed",
                    downloadedBytes = o.optLong("downloadedBytes"),
                    totalBytes = o.optLong("totalBytes"),
                    savedUriString = o.optString("savedUriString").takeIf { it.isNotBlank() },
                    savedDisplayPath = o.optString("savedDisplayPath"),
                    mimeType = o.optString("mimeType"),
                    errorMessage = o.optString("errorMessage").takeIf { it.isNotBlank() },
                    createdAtMs = o.optLong("createdAtMs")
                )
            }
        }.getOrDefault(emptyList())
    }
}
