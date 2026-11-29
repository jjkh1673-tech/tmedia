package com.tmedia.app.storage

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.core.content.FileProvider
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream

object DownloadSaver {

    data class SavedLocation(
        val uriString: String,
        val displayPath: String,
        val bytes: Long
    )

    fun saveToPublicDownloads(
        context: Context,
        sourceFile: File,
        desiredName: String,
        mimeType: String
    ): SavedLocation {
        val safeName = desiredName.replace(Regex("[/\\\\:*?\"<>|\\x00]"), " ").trim().ifEmpty { "tmedia_file" }
        val resolvedMime = mimeType.ifBlank { "application/octet-stream" }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val resolver = context.contentResolver
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, safeName)
                put(MediaStore.Downloads.MIME_TYPE, resolvedMime)
                put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/tmedia")
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("Could not create MediaStore entry in Downloads/tmedia.")
            try {
                resolver.openOutputStream(uri)?.use { out ->
                    FileInputStream(sourceFile).use { input ->
                        input.copyTo(out, bufferSize = 128 * 1024)
                    }
                } ?: throw IllegalStateException("Could not open Downloads output stream.")
                val ready = ContentValues().apply {
                    put(MediaStore.Downloads.IS_PENDING, 0)
                }
                resolver.update(uri, ready, null, null)
                return SavedLocation(
                    uriString = uri.toString(),
                    displayPath = "Downloads/tmedia/$safeName",
                    bytes = sourceFile.length()
                )
            } catch (t: Throwable) {
                resolver.delete(uri, null, null)
                throw t
            }
        } else {
            @Suppress("DEPRECATION")
            val dir = File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS), "tmedia")
            dir.mkdirs()
            var target = File(dir, safeName)
            if (target.exists()) {
                val dot = safeName.lastIndexOf('.')
                val stem = if (dot > 0) safeName.substring(0, dot) else safeName
                val ext = if (dot > 0) safeName.substring(dot) else ""
                target = File(dir, "${stem}_${System.currentTimeMillis() / 1000}$ext")
            }
            FileInputStream(sourceFile).use { input ->
                FileOutputStream(target).use { out ->
                    input.copyTo(out, bufferSize = 128 * 1024)
                }
            }
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", target)
            return SavedLocation(
                uriString = uri.toString(),
                displayPath = target.absolutePath,
                bytes = target.length()
            )
        }
    }

    fun copyUriToTempFile(context: Context, uri: Uri, filename: String): File {
        val temp = File(context.cacheDir, filename)
        context.contentResolver.openInputStream(uri)?.use { input ->
            FileOutputStream(temp).use { out ->
                input.copyTo(out)
            }
        } ?: throw IllegalStateException("Could not read selected file.")
        return temp
    }

    fun readTextFromUri(context: Context, uriString: String): String? {
        return try {
            val uri = Uri.parse(uriString)
            context.contentResolver.openInputStream(uri)?.bufferedReader(Charsets.UTF_8)?.use {
                it.readText()
            }
        } catch (_: Exception) {
            null
        }
    }

    fun openFileIntent(context: Context, uriString: String, mimeType: String) {
        val uri = Uri.parse(uriString)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mimeType.ifBlank { "*/*" })
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(Intent.createChooser(intent, "Open with"))
    }

    fun shareFileIntent(context: Context, uriString: String, mimeType: String, title: String) {
        val uri = Uri.parse(uriString)
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = mimeType.ifBlank { "*/*" }
            putExtra(Intent.EXTRA_STREAM, uri)
            putExtra(Intent.EXTRA_SUBJECT, title)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        val chooser = Intent.createChooser(intent, "Share $title").apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(chooser)
    }
}
