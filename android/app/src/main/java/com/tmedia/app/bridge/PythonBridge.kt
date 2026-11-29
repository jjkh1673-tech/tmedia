package com.tmedia.app.bridge

import com.chaquo.python.PyObject
import com.chaquo.python.Python
import com.tmedia.app.model.DoctorStats
import com.tmedia.app.model.HtmlCandidateItem
import com.tmedia.app.model.InspectResult
import com.tmedia.app.model.TelegramAlbumItem
import com.tmedia.app.model.TelegramStatus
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
            qualities = quals,
            htmlItems = htmlItems,
            albumItems = albumItems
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
        albumMsgId: Int = 0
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
            albumMsgId
        ).toString()
        val j = JSONObject(raw)
        if (!j.optBoolean("ok")) {
            return@withContext PythonDownloadResult(ok = false, error = j.optString("error", "Download failed."))
        }
        PythonDownloadResult(
            ok = true,
            filePath = j.optString("file_path"),
            audioPath = j.optString("audio_path"),
            filename = j.optString("filename"),
            mimeType = j.optString("mime_type"),
            ffmpegAction = j.optString("ffmpeg_action", "none"),
            scaleHeight = j.optInt("scale_height", 0)
        )
    }

    suspend fun doctorInfo(): DoctorStats = withContext(Dispatchers.IO) {
        val j = JSONObject(module().callAttr("doctor_info").toString())
        DoctorStats(
            appVersion = j.optString("app_version", "1.5.0"),
            pythonVersion = j.optString("python", "3.11"),
            telethonVersion = j.optString("telethon", "-"),
            ytDlpVersion = j.optString("yt_dlp", "-"),
            sessionValid = j.optBoolean("session_valid", false)
        )
    }
}
