package com.barcelomega.groundpipe

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.io.IOException

/** Exports MP3s to a folder selected through the Storage Access Framework. */
internal class TrackExport(
    context: Context,
    messenger: BinaryMessenger,
    private val currentActivity: () -> Activity?,
) {
    private val resolver = context.contentResolver
    private val main = Handler(Looper.getMainLooper())
    private var folderRequest: Pair<Activity, MethodChannel.Result>? = null
    private var folderGrant: Pair<Uri, Int>? = null

    private val channel = MethodChannel(
        messenger,
        "ngmusic/track-export",
        StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue(),
    ).apply {
        setMethodCallHandler { call, result ->
            when (call.method) {
                "pickFolder" -> main.post { pickFolder(result) }
                "releaseFolder" -> main.post {
                    releaseFolder()
                    result.success(null)
                }
                "copyTrack" -> {
                    try {
                        val folder = requireNotNull(call.argument<String>("folder"))
                        val source = requireNotNull(call.argument<String>("source"))
                        val name = requireNotNull(call.argument<String>("name"))
                        copyTrack(Uri.parse(folder), File(source), name)
                        result.success(null)
                    } catch (error: Exception) {
                        result.error("EXPORT_FAILED", error.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    fun detachHost(host: Activity) {
        if (folderRequest?.first !== host) return
        folderRequest?.second?.success(null)
        folderRequest = null
    }

    fun close() {
        channel.setMethodCallHandler(null)
        releaseFolder()
    }

    private fun releaseFolder() {
        folderGrant?.let { (uri, flags) ->
            runCatching { resolver.releasePersistableUriPermission(uri, flags) }
        }
        folderGrant = null
    }

    @Suppress("DEPRECATION")
    private fun pickFolder(result: MethodChannel.Result) {
        val activity = currentActivity()
        if (activity == null || activity.isFinishing) {
            result.success(null)
            return
        }
        if (folderRequest != null || folderGrant != null) {
            result.error("BUSY", "A folder export is already running", null)
            return
        }
        folderRequest = activity to result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                .addFlags(GRANTS or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
            activity.startActivityForResult(intent, PICK_FOLDER)
        } catch (error: RuntimeException) {
            folderRequest = null
            result.error("PICK_FAILED", error.message, null)
        }
    }

    fun onActivityResult(host: Activity, requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PICK_FOLDER) return false
        val (activity, result) = folderRequest ?: return true
        if (activity !== host) return true
        folderRequest = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || data == null || uri == null) {
            result.success(null)
            return true
        }
        val flags = data.flags and GRANTS
        if (flags and Intent.FLAG_GRANT_WRITE_URI_PERMISSION == 0) {
            result.error("PICK_FAILED", "The selected folder is read-only", null)
            return true
        }
        try {
            resolver.takePersistableUriPermission(uri, flags)
            folderGrant = uri to flags
            result.success(uri.toString())
        } catch (error: SecurityException) {
            result.error("PICK_FAILED", error.message, null)
        }
        return true
    }

    private fun copyTrack(folder: Uri, source: File, name: String) {
        val parent = DocumentsContract.buildDocumentUriUsingTree(
            folder, DocumentsContract.getTreeDocumentId(folder),
        )
        source.inputStream().use { input ->
            val file = DocumentsContract.createDocument(resolver, parent, "audio/mpeg", name)
                ?: throw IOException("Could not create $name")
            try {
                val output = resolver.openOutputStream(file) ?: throw IOException("Could not open $name")
                output.use { input.copyTo(it) }
            } catch (error: Exception) {
                runCatching { DocumentsContract.deleteDocument(resolver, file) }
                throw error
            }
        }
    }

    private companion object {
        const val PICK_FOLDER = 711
        const val GRANTS = Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
            Intent.FLAG_GRANT_READ_URI_PERMISSION
    }
}
