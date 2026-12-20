package com.infernalinsights.manareader

import android.content.Context
import android.net.Uri
import android.os.CancellationSignal
import android.os.OperationCanceledException
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import java.io.IOException
import java.io.InputStream
import java.util.ArrayDeque

/** One read-only Android document tree. Provider names are labels, never local paths. */
internal class FolderImport(private val context: Context) {
    private val documents = mutableSetOf<String>()
    private val projection = arrayOf(
        Document.COLUMN_DOCUMENT_ID,
        Document.COLUMN_DISPLAY_NAME,
        Document.COLUMN_MIME_TYPE,
        Document.COLUMN_SIZE,
    )

    fun clear() = documents.clear()

    fun scan(root: Uri, extensions: Set<String>, signal: CancellationSignal): Map<String, Any> {
        clear()
        val files = mutableListOf<Map<String, Any>>()
        val skipped = mutableSetOf<String>()
        val rootId = DocumentsContract.getTreeDocumentId(root)
        val seen = mutableSetOf(rootId)
        val pending = ArrayDeque<Pair<String, String>>()
        pending.add(rootId to "")
        while (pending.isNotEmpty()) {
            signal.throwIfCanceled()
            val (directory, prefix) = pending.removeLast()
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(root, directory)
            try {
                val rows = context.contentResolver.query(children, projection, null, null, null, signal)
                    ?: throw IOException("Folder unavailable")
                rows.use {
                    val idColumn = it.getColumnIndexOrThrow(Document.COLUMN_DOCUMENT_ID)
                    val nameColumn = it.getColumnIndexOrThrow(Document.COLUMN_DISPLAY_NAME)
                    val typeColumn = it.getColumnIndexOrThrow(Document.COLUMN_MIME_TYPE)
                    val sizeColumn = it.getColumnIndex(Document.COLUMN_SIZE)
                    while (it.moveToNext()) {
                        signal.throwIfCanceled()
                        val id = it.getString(idColumn)
                        val name = it.getString(nameColumn)
                        if (id.isNullOrBlank() || name.isNullOrBlank() || name == "." || name == ".." ||
                            name.any { ch -> ch == '/' || ch == '\\' || ch == '\u0000' }
                        ) {
                            skipped.add(prefix.ifEmpty { "." })
                            continue
                        }
                        if (!seen.add(id)) continue
                        val relative = if (prefix.isEmpty()) name else "$prefix/$name"
                        if (it.getString(typeColumn) == Document.MIME_TYPE_DIR) {
                            pending.add(id to relative)
                            continue
                        }
                        val dot = name.lastIndexOf('.')
                        if (dot <= 0 || name.substring(dot).lowercase() !in extensions) continue
                        val size = if (sizeColumn >= 0 && !it.isNull(sizeColumn)) {
                            it.getString(sizeColumn)?.toLongOrNull()?.coerceAtLeast(-1L) ?: -1L
                        } else -1L
                        val path = DocumentsContract.buildDocumentUriUsingTree(root, id).toString()
                        documents.add(path)
                        files.add(mapOf(
                            "name" to name, "relative" to relative, "path" to path, "size" to size,
                        ))
                    }
                    if (it.extras.getBoolean(DocumentsContract.EXTRA_LOADING)) {
                        skipped.add(prefix.ifEmpty { "." })
                    }
                }
            } catch (e: OperationCanceledException) {
                throw e
            } catch (e: Exception) {
                // A disconnected subfolder should not prevent import of its siblings.
                if (directory == rootId && files.isEmpty() && pending.isEmpty()) throw e
                skipped.add(prefix.ifEmpty { "." })
            }
        }
        return mapOf("files" to files, "skipped" to skipped.toList())
    }

    // Pull one bounded chunk at a time. Dart requests another chunk only
    // after writing the previous one to the library's staging file.
    @Volatile private var input: InputStream? = null

    fun openBook(path: String): Boolean {
        if (path !in documents) throw SecurityException("Choose a document from the current scan.")
        closeBook()
        input = context.contentResolver.openInputStream(Uri.parse(path))
            ?: throw IOException("Document unavailable")
        if (Thread.currentThread().isInterrupted) {
            closeBook()
            throw OperationCanceledException()
        }
        return true
    }

    fun readBook(): ByteArray {
        val source = input ?: throw IOException("Document is closed")
        val buffer = ByteArray(256 * 1024)
        var used = 0
        while (used < buffer.size) {
            if (Thread.currentThread().isInterrupted) throw OperationCanceledException()
            val read = source.read(buffer, used, buffer.size - used)
            if (read < 0) break
            if (read == 0) throw IOException("Could not read document")
            used += read
        }
        return if (used == buffer.size) buffer else buffer.copyOf(used)
    }

    fun closeBook(): Boolean {
        val current = input
        input = null
        current?.close()
        return true
    }
}
