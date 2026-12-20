package com.infernalinsights.manareader

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.CancellationSignal
import android.os.OperationCanceledException
import android.provider.DocumentsContract
import android.system.ErrnoException
import android.system.OsConstants
import android.view.WindowManager
import android.view.KeyEvent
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
    private var backupRead: java.io.InputStream? = null
    private var backupWrite: java.io.OutputStream? = null
    private fun closeBackup() {
        val read = backupRead
        val write = backupWrite
        backupRead = null
        backupWrite = null
        try { read?.close() } finally { write?.close() }
    }
    private var scanSignal: CancellationSignal? = null
    private var busy = false
    private var volumePaging = false
    private var readingKeys: MethodChannel? = null
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (volumePaging && hasWindowFocus() &&
            (event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN || event.keyCode == KeyEvent.KEYCODE_VOLUME_UP)) {
            if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
                readingKeys?.invokeMethod(if (event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN) "forward" else "back", null)
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        readingKeys = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "mana_reader/keys")
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "mana_reader/folder")
        channel?.setMethodCallHandler(::onFolderCall)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        channel?.setMethodCallHandler(null)
        channel = null
        readingKeys = null
        volumePaging = false
        picker = null
        scanSignal?.cancel()
        worker.shutdownNow()
        runCatching { folders.closeBook() }
        runCatching { closeBackup() }
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun onFolderCall(call: MethodCall, result: MethodChannel.Result) {
        when {
            call.method == "deviceBudget" -> {
                val manager = getSystemService(ACTIVITY_SERVICE) as android.app.ActivityManager
                val info = android.app.ActivityManager.MemoryInfo()
                manager.getMemoryInfo(info)
                result.success(mapOf(
                    "memoryMiB" to (info.totalMem / 1048576L),
                    "lowRam" to manager.isLowRamDevice,
                    "cores" to Runtime.getRuntime().availableProcessors()
                ))
            }
            call.method == "readingControls" -> {
                volumePaging = call.argument<Boolean>("volume") == true
                val brightness = call.argument<Number>("brightness")?.toFloat() ?: -1f
                window.attributes = window.attributes.apply { screenBrightness = brightness }
                result.success(null)
            }
            call.method == "privateWindow" -> {
                val flag = WindowManager.LayoutParams.FLAG_SECURE
                if (call.arguments == true) window.addFlags(flag) else window.clearFlags(flag)
                result.success(null)
            }
            call.method == "cancel" -> {
                scanSignal?.cancel()
                result.success(null)
            }
            busy || picker != null ->
                result.error("busy", "A folder operation is in progress.", null)
            call.method == "pickBackup" -> {
                val save = call.argument<Boolean>("save") == true
                picker = result
                try {
                    val intent = Intent(if (save) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE)
                        .putExtra(Intent.EXTRA_LOCAL_ONLY, true)
                        .setType(if (save) "application/octet-stream" else "*/*")
                    if (save) intent.putExtra(Intent.EXTRA_TITLE, "Mana Reader.manabackup")
                    startActivityForResult(intent, if (save) BACKUP_WRITE else BACKUP_READ)
                } catch (_: Exception) {
                    picker = null
                    result.error("unavailable", "Could not open a local document.", null)
                }
            }
            call.method == "readBackup" -> runTask(result) {
                val input = checkNotNull(backupRead)
                val chunk = ByteArray(256 * 1024)
                val n = input.read(chunk)
                if (n < 0) ByteArray(0) else if (n == chunk.size) chunk else chunk.copyOf(n)
            }
            call.method == "writeBackup" -> {
                val bytes = call.arguments as? ByteArray
                runTask(result) {
                    checkNotNull(backupWrite).write(checkNotNull(bytes))
                    true
                }
            }
            call.method == "closeBackup" -> runTask(result) { closeBackup(); true }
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
            call.method == "openBook" -> {
                val path = call.argument<String>("path").orEmpty()
                runTask(result) { folders.openBook(path) }
            }
            call.method == "readBook" -> runTask(result) { folders.readBook() }
            call.method == "closeBook" -> runTask(result) { folders.closeBook() }
            call.method == "freeBytes" -> runTask(result) { filesDir.usableSpace }
            else -> result.notImplemented()
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == BACKUP_WRITE || requestCode == BACKUP_READ) {
            val pending = picker ?: return
            picker = null
            val uri = data?.data
            if (resultCode != Activity.RESULT_OK) {
                pending.success(false)
            } else if (uri == null || uri.scheme != "content") {
                pending.error("permission", "Choose a local backup document.", null)
            } else {
                runTask(pending) {
                    closeBackup()
                    if (requestCode == BACKUP_WRITE) {
                        backupWrite = checkNotNull(contentResolver.openOutputStream(uri, "wt")).buffered(262144)
                    } else {
                        backupRead = checkNotNull(contentResolver.openInputStream(uri)).buffered(262144)
                    }
                    true
                }
            }
            return
        }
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
        const val BACKUP_WRITE = 0x4D54
        const val BACKUP_READ = 0x4D55
    }
}
