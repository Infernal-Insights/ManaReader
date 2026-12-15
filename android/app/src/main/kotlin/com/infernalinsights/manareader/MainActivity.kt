package com.infernalinsights.manareader

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.CancellationSignal
import android.os.OperationCanceledException
import android.provider.DocumentsContract
import android.system.ErrnoException
import android.system.OsConstants
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    private val folders by lazy { FolderImport(applicationContext) }
    private var channel: MethodChannel? = null
    private var picker: MethodChannel.Result? = null
    private var tree: Uri? = null
    private var scanSignal: CancellationSignal? = null
    private var busy = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "mana_reader/folder")
        channel?.setMethodCallHandler(::onFolderCall)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        channel?.setMethodCallHandler(null)
        channel = null
        picker = null
        scanSignal?.cancel()
        worker.shutdownNow()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun onFolderCall(call: MethodCall, result: MethodChannel.Result) {
        when {
            call.method == "cancel" -> {
                scanSignal?.cancel()
                result.success(null)
            }
            busy || picker != null ->
                result.error("busy", "A folder operation is in progress.", null)
            call.method == "pick" -> {
                picker = result
                try {
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    startActivityForResult(intent, PICK_FOLDER)
                } catch (_: Exception) {
                    picker = null
                    result.error("unavailable", "Could not open the system folder picker.", null)
                }
            }
            call.method == "scan" -> {
                val root = tree
                if (root == null || call.argument<String>("root") != root.toString()) {
                    result.error("permission", "Choose the folder again.", null)
                    return
                }
                val extensions = call.argument<List<String>>("extensions").orEmpty().toSet()
                val signal = CancellationSignal()
                scanSignal = signal
                runTask(result) { folders.scan(root, extensions, signal) }
            }
            call.method == "stage" -> {
                val path = call.argument<String>("path").orEmpty()
                runTask(result) { folders.stage(path) }
            }
            call.method == "freeBytes" -> runTask(result) { filesDir.usableSpace }
            else -> result.notImplemented()
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != PICK_FOLDER) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val pending = picker ?: return
        picker = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK) {
            pending.success(null)
        } else if (uri == null || uri.scheme != "content" || !DocumentsContract.isTreeUri(uri)) {
            pending.error("permission", "The selected folder is unavailable.", null)
        } else {
            tree = uri
            folders.clear()
            pending.success(uri.toString())
        }
    }

    private fun runTask(result: MethodChannel.Result, task: () -> Any) {
        busy = true
        worker.execute {
            val outcome = runCatching(task)
            runOnUiThread {
                if (channel == null) return@runOnUiThread
                busy = false
                val cancelled = scanSignal?.isCanceled == true
                scanSignal = null
                val error = outcome.exceptionOrNull()
                when {
                    cancelled || error is OperationCanceledException ->
                        result.error("cancelled", "Scan cancelled.", null)
                    error == null -> result.success(outcome.getOrNull())
                    error is SecurityException ->
                        result.error("permission", "Choose the folder again to grant access.", null)
                    generateSequence(error) { it.cause }.any {
                        it is ErrnoException && it.errno == OsConstants.ENOSPC
                    } -> result.error("no_space", "Not enough free space for this book.", null)
                    else -> result.error("read", "Could not read the selected item.", null)
                }
            }
        }
    }

    private companion object {
        const val PICK_FOLDER = 0x4D52
    }
}
