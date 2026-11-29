package com.tmedia.app.model

enum class AppThemeId(val key: String) {
    OBSIDIAN("obsidian"),
    NORDIC_LIGHT("nordic_light"),
    EMERALD_MONO("emerald_mono"),
    CRIMSON_NOIR("crimson_noir"),
    AMBER_STUDIO("amber_studio");

    companion object {
        fun fromKey(k: String?): AppThemeId = entries.firstOrNull { it.key == k } ?: OBSIDIAN
    }
}

enum class MainTab(val title: String) {
    DOWNLOAD("Download"),
    TASKS("Tasks"),
    TELEGRAM("Telegram"),
    THEMES("Studio")
}

enum class FetchMode(val key: String, val label: String) {
    AUTO("auto", "Smart Auto"),
    TELEGRAM("telegram", "Telegram"),
    TELEGRAM_TEXT("telegram_text", "Text (.md)"),
    WEB("web", "Web / Video")
}

data class VideoQualityOption(
    val label: String,
    val height: Int,
    val sizeBytes: Long?,
    val note: String,
    val progressive: Boolean,
    val formatId: String
)

data class HtmlCandidateItem(
    val kind: String,
    val url: String,
    val filename: String
)

data class TelegramAlbumItem(
    val messageId: Int,
    val filename: String,
    val sizeBytes: Long?,
    val mimeType: String
)

data class TeraBoxFileItem(
    val fsId: String,
    val filename: String,
    val sizeBytes: Long?,
    val isVideo: Boolean,
    val durationSec: Int,
    val hasDlink: Boolean,
    val hasPreview: Boolean,
    val previewLabel: String = ""
)

data class InspectResult(
    val ok: Boolean,
    val error: String? = null,
    val kind: String = "",
    val url: String = "",
    val title: String = "",
    val filename: String = "",
    val site: String = "",
    val durationSec: Int = 0,
    val sizeBytes: Long? = null,
    val mimeType: String = "",
    val preview: String = "",
    val textFilename: String = "",
    val hasText: Boolean = false,
    val hasVideo: Boolean = false,
    val hasAudio: Boolean = false,
    val needsCookie: Boolean = false,
    val hasPreview: Boolean = false,
    val qualities: List<VideoQualityOption> = emptyList(),
    val htmlItems: List<HtmlCandidateItem> = emptyList(),
    val albumItems: List<TelegramAlbumItem> = emptyList(),
    val teraboxFiles: List<TeraBoxFileItem> = emptyList()
)

enum class TaskState {
    QUEUED,
    DOWNLOADING,
    PROCESSING_FFMPEG,
    COMPLETED,
    FAILED,
    CANCELLED
}

data class DownloadTask(
    val id: String,
    val title: String,
    val sourceUrl: String,
    val kind: String,
    val state: TaskState,
    val phaseLabel: String = "",
    val downloadedBytes: Long = 0L,
    val totalBytes: Long = 0L,
    val speedBps: Double = 0.0,
    val savedUriString: String? = null,
    val savedDisplayPath: String = "",
    val mimeType: String = "",
    val errorMessage: String? = null,
    val createdAtMs: Long = System.currentTimeMillis()
)

data class TelegramStatus(
    val hasCredentials: Boolean = false,
    val apiId: String = "",
    val phone: String = "",
    val authorized: Boolean = false,
    val accountLabel: String = "",
    val configDir: String = ""
)

data class AppSettings(
    val themeId: AppThemeId = AppThemeId.OBSIDIAN,
    val textFormat: String = "md",
    val preferredQuality: Int = 0,
    val autoAskFormat: Boolean = true,
    val mtprotoWorkers: Int = 4
)

data class DoctorStats(
    val appVersion: String = "1.5.0",
    val pythonVersion: String = "3.11",
    val telethonVersion: String = "-",
    val ytDlpVersion: String = "-",
    val sessionValid: Boolean = false,
    val teraboxCookieSet: Boolean = false
)

data class IncompleteItem(
    val id: String,
    val title: String,
    val sourceUrl: String,
    val kind: String,
    val mediaMode: String = "mp4",
    val qualityHeight: Int = 0,
    val formatId: String = "",
    val textFormat: String = "md",
    val albumMsgId: Int = 0,
    val downloadedBytes: Long = 0L,
    val totalBytes: Long? = null,
    val remainingBytes: Long? = null,
    val startedAt: String = "",
    val updatedAt: String = "",
    val reason: String = ""
)
