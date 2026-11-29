package com.tmedia.app.media

import com.arthenica.ffmpegkit.FFmpegKit
import com.arthenica.ffmpegkit.ReturnCode
import java.io.File

object FfmpegRunner {

    data class FfmpegResult(val ok: Boolean, val outputFile: File?, val error: String? = null)

    fun muxMp4(videoFile: File, audioFile: File, outputFile: File): FfmpegResult {
        val cmd = "-y -i ${q(videoFile)} -i ${q(audioFile)} -c copy -movflags +faststart ${q(outputFile)}"
        val session = FFmpegKit.execute(cmd)
        return if (ReturnCode.isSuccess(session.returnCode) && outputFile.exists() && outputFile.length() > 0L) {
            FfmpegResult(true, outputFile)
        } else {
            FfmpegResult(false, null, session.failStackTrace ?: "FFmpeg MP4 mux failed.")
        }
    }

    fun remuxMp4(inputFile: File, outputFile: File): FfmpegResult {
        val cmd = "-y -i ${q(inputFile)} -c copy -bsf:a aac_adtstoasc -movflags +faststart ${q(outputFile)}"
        val session = FFmpegKit.execute(cmd)
        if (ReturnCode.isSuccess(session.returnCode) && outputFile.exists() && outputFile.length() > 0L) {
            return FfmpegResult(true, outputFile)
        }
        val fb = FFmpegKit.execute("-y -i ${q(inputFile)} -c copy -movflags +faststart ${q(outputFile)}")
        return if (ReturnCode.isSuccess(fb.returnCode) && outputFile.exists() && outputFile.length() > 0L) {
            FfmpegResult(true, outputFile)
        } else {
            FfmpegResult(false, null, fb.failStackTrace ?: "FFmpeg MP4 remux failed.")
        }
    }

    fun convertToMp3(inputFile: File, outputFile: File): FfmpegResult {
        val cmd = "-y -i ${q(inputFile)} -vn -c:a libmp3lame -q:a 2 ${q(outputFile)}"
        val session = FFmpegKit.execute(cmd)
        return if (ReturnCode.isSuccess(session.returnCode) && outputFile.exists() && outputFile.length() > 0L) {
            FfmpegResult(true, outputFile)
        } else {
            FfmpegResult(false, null, session.failStackTrace ?: "FFmpeg MP3 conversion failed.")
        }
    }

    fun scaleMp4(inputFile: File, outputFile: File, height: Int): FfmpegResult {
        val cmd = "-y -i ${q(inputFile)} -vf scale=-2:$height -c:v libx264 -preset veryfast -crf 23 -c:a aac -movflags +faststart ${q(outputFile)}"
        val session = FFmpegKit.execute(cmd)
        return if (ReturnCode.isSuccess(session.returnCode) && outputFile.exists() && outputFile.length() > 0L) {
            FfmpegResult(true, outputFile)
        } else {
            // Hardware/codec fallback using mpeg4 if libx264 isn't in LGPL build
            val fbCmd = "-y -i ${q(inputFile)} -vf scale=-2:$height -c:v mpeg4 -q:v 4 -c:a aac -movflags +faststart ${q(outputFile)}"
            val fbSession = FFmpegKit.execute(fbCmd)
            if (ReturnCode.isSuccess(fbSession.returnCode) && outputFile.exists() && outputFile.length() > 0L) {
                FfmpegResult(true, outputFile)
            } else {
                FfmpegResult(false, null, fbSession.failStackTrace ?: "FFmpeg resize failed.")
            }
        }
    }

    private fun q(f: File): String = "\"${f.absolutePath.replace("\"", "\\\"")}\""
}
