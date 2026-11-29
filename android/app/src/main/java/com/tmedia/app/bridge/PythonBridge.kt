package com.tmedia.app.bridge

import com.chaquo.python.PyObject
import com.chaquo.python.Python
import com.tmedia.app.model.DoctorStats
import com.tmedia.app.model.HtmlCandidateItem
import com.tmedia.app.model.IncompleteItem
import com.tmedia.app.model.InspectResult
import com.tmedia.app.model.TelegramAlbumItem
import com.tmedia.app.model.TelegramStatus
import com.tmedia.app.model.TeraBoxFileItem
import com.tmedia.app.model.VideoQualityOption
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.util.concurrent.atomic.AtomicBoolean

interface DownloadProgressBridge {
    fun onProgress(phase: String, doneBytes: Long, totalBytes: Long, speedBps: Double)
}

data class PythonDownloadResult(
    val ok: Boolean,
    val jobId: String = "",
    val error: String? = null,
    val filePath: String = "",
    val audioPath: String = "",
    val filename: String = "",
    val mimeType: String = "",
    val ffmpegAction: String = "none",
    val scaleHeight: Int = 0
)

object PythonBridge {

    private fun module(): PyObject = Python.getInstance().getModule("tmedia_android")

    suspend fun getTelegramStatus(): TelegramStatus = withContext(Dispatchers.IO) {
        val raw = module().callAttr("get_telegram_status").toString()
        val j = JSONObject(raw)
        TelegramStatus(
            hasCredentials = j.optBoolean("has_credentials"),
            apiId = j.optString("api_id"),
            phone = j.optString("phone"),
            authorized = j.optBoolean("authorized"),
            accountLabel = j.optString("account"),
            configDir = j.optString("config_dir")
        )
    }

    suspend fun requestTelegramCode(apiId: String, apiHash: String, phone: String): JSONObject =
        withContext(Dispatchers.IO) {
            JSONObject(module().callAttr("request_telegram_code", apiId, apiHash, phone).toString())
        }

    suspend fun verifyTelegramCode(code: String, password: String = ""): JSONObject =
        withContext(Dispatchers.IO) {
            JSONObject(module().callAttr("verify_telegram_code", code, password).toString())
        }

    suspend fun importProfileArchive(path: String): JSONObject = withContext(Dispatchers.IO) {
        JSONObject(module().callAttr("import_profile_archive", path).toString())
    }

    suspend fun exportProfileArchive(destPath: String): JSONObject = withContext(Dispatchers.IO) {
        JSONObject(module().callAttr("export_profile_archive", destPath).toString())
    }

    suspend fun logoutTelegram(): Unit = withContext(Dispatchers.IO) {
        module().callAttr("logout_telegram")
    }

    suspend fun inspectUrl(rawUrl: String, modeHint: String): InspectResult = withContext(Dispatchers.IO) {
        val raw = module().callAttr("inspect_url", rawUrl, modeHint).toString()
        val j = JSONObject(raw)
        if (!j.optBoolean("ok")) {
            return@withContext InspectResult(ok = false, error = j.optString("error", "Inspection failed."))
        }
        val quals = mutableListOf<VideoQualityOption>()
        val qArr = j.optJSONArray("qualities")
        if (qArr != null) {
            for (i in 0 until qArr.length()) {
                val o = qArr.getJSONObject(i)
                quals.add(
                    VideoQualityOption(
                        label = o.optString("label"),
                        height = o.optInt("height"),
                        sizeBytes = if (o.isNull("size_bytes")) null else o.optLong("size_bytes"),
                        note = o.optString("note"),
                        progressive = o.optBoolean("progressive", true),
                        formatId = o.optString("format_id")
                    )
                )
            }
        }
        val htmlItems = mutableListOf<HtmlCandidateItem>()
        val hArr = j.optJSONArray("items")
        if (hArr != null) {
            for (i in 0 until hArr.length()) {
                val o = hArr.getJSONObject(i)
                htmlItems.add(
                    HtmlCandidateItem(
                        kind = o.optString("kind"),
                        url = o.optString("url"),
                        filename = o.optString("filename")
                    )
                )
            }
        }
        val albumItems = mutableListOf<TelegramAlbumItem>()
        val aArr = j.optJSONArray("album_items")
        if (aArr != null) {
            for (i in 0 until aArr.length()) {
                val o = aArr.getJSONObject(i)
                albumItems.add(
                    TelegramAlbumItem(
                        messageId = o.optInt("message_id"),
                        filename = o.optString("filename"),
                        sizeBytes = if (o.isNull("size_bytes")) null else o.optLong("size_bytes"),
                        mimeType = o.optString("mime_type")
                    )
                )
            }
        }
        val tbFiles = mutableListOf<TeraBoxFileItem>()
        val tbArr = j.optJSONArray("terabox_files")
        if (tbArr != null) {
            for (i in 0 until tbArr.length()) {
                val o = tbArr.getJSONObject(i)
                tbFiles.add(
                    TeraBoxFileItem(
                        fsId = o.optString("fs_id"),
                        filename = o.optString("filename"),
                        sizeBytes = if (o.isNull("size_bytes")) null else o.optLong("size_bytes"),
                        isVideo = o.optBoolean("is_video"),
                        durationSec = o.optInt("duration"),
                        hasDlink = o.optBoolean("has_dlink"),
                        hasPreview = o.optBoolean("has_preview"),
                        previewLabel = o.optString("preview_label")
                    )
                )
            }
        }
        InspectResult(
            ok = true,
            kind = j.optString("kind"),
            url = j.optString("url"),
            title = j.optString("title"),
            filename = j.optString("filename"),
            site = j.optString("site"),
            durationSec = j.optInt("duration"),
            sizeBytes = if (j.isNull("size_bytes")) null else j.optLong("size_bytes"),
            mimeType = j.optString("mime_type", j.optString("content_type")),
            preview = j.optString("preview"),
            textFilename = j.optString("text_filename"),
            hasText = j.optBoolean("has_text"),
            hasVideo = j.optBoolean("has_video"),
            hasAudio = j.optBoolean("has_audio"),
            needsCookie = j.optBoolean("needs_cookie"),
            hasPreview = j.optBoolean("has_preview"),
            qualities = quals,
            htmlItems = htmlItems,
            albumItems = albumItems,
            teraboxFiles = tbFiles
        )
    }

    suspend fun executeDownload(
        rawUrl: String,
        kind: String,
        mediaMode: String,
        qualityHeight: Int,
        formatId: String,
        textFormat: String,
        progressBridge: DownloadProgressBridge,
        cancelFlag: AtomicBoolean,
        workers: Int = 4,
        albumMsgId: Int = 0,
        titleHint: String = ""
    ): PythonDownloadResult = withContext(Dispatchers.IO) {
        val raw = module().callAttr(
            "execute_download",
            rawUrl,
            kind,
            mediaMode,
            qualityHeight,
            formatId,
            textFormat,
            progressBridge,
            cancelFlag,
            workers,
            albumMsgId,
            titleHint
        ).toString()
        val j = JSONObject(raw)
        val jId = j.optString("job_id")
        if (!j.optBoolean("ok")) {
            return@withContext PythonDownloadResult(ok = false, jobId = jId, error = j.optString("error", "Download failed."))
        }
        PythonDownloadResult(
            ok = true,
            jobId = jId,
            filePath = j.optString("file_path"),
            audioPath = j.optString("audio_path"),
            filename = j.optString("filename"),
            mimeType = j.optString("mime_type"),
            ffmpegAction = j.optString("ffmpeg_action", "none"),
            scaleHeight = j.optInt("scale_height", 0)
        )
    }

    suspend fun listIncomplete(): List<IncompleteItem> = withContext(Dispatchers.IO) {
        val j = JSONObject(module().callAttr("list_incomplete").toString())
        val arr = j.optJSONArray("items") ?: return@withContext emptyList()
        val out = mutableListOf<IncompleteItem>()
        for (i in 0 until arr.length()) {
            val o = arr.getJSONObject(i)
            out.add(
                IncompleteItem(
                    id = o.optString("id"),
                    title = o.optString("title"),
                    sourceUrl = o.optString("source_url"),
                    kind = o.optString("kind"),
                    mediaMode = o.optString("media_mode", "mp4"),
                    qualityHeight = o.optInt("quality_height", 0),
                    formatId = o.optString("format_id"),
                    textFormat = o.optString("text_format", "md"),
                    albumMsgId = o.optInt("album_msg_id", 0),
                    downloadedBytes = o.optLong("downloaded_bytes", 0L),
                    totalBytes = if (o.isNull("total_bytes")) null else o.optLong("total_bytes"),
                    remainingBytes = if (o.isNull("remaining_bytes")) null else o.optLong("remaining_bytes"),
                    startedAt = o.optString("started_at"),
                    updatedAt = o.optString("updated_at"),
                    reason = o.optString("reason")
                )
            )
        }
        out
    }

    suspend fun removeIncomplete(jobId: String, deleteFiles: Boolean = true): Unit = withContext(Dispatchers.IO) {
        if (jobId.isNotBlank()) {
            module().callAttr("remove_incomplete", jobId, deleteFiles)
        }
    }

    suspend fun clearAllIncomplete(): Unit = withContext(Dispatchers.IO) {
        module().callAttr("clear_all_incomplete")
    }

    suspend fun saveTeraBoxCookie(cookie: String): Boolean = withContext(Dispatchers.IO) {
        val j = JSONObject(module().callAttr("save_terabox_cookie", cookie).toString())
        j.optBoolean("ok")
    }

    suspend fun getTeraBoxCookie(): String = withContext(Dispatchers.IO) {
        module().callAttr("get_terabox_cookie").toString()
    }

    suspend fun doctorInfo(): DoctorStats = withContext(Dispatchers.IO) {
        val j = JSONObject(module().callAttr("doctor_info").toString())
        DoctorStats(
            appVersion = j.optString("app_version", "1.5.0"),
            pythonVersion = j.optString("python", "3.11"),
            telethonVersion = j.optString("telethon", "-"),
            ytDlpVersion = j.optString("yt_dlp", "-"),
            sessionValid = j.optBoolean("session_valid", false),
            teraboxCookieSet = j.optBoolean("terabox_cookie_set", false)
        )
    }
}
