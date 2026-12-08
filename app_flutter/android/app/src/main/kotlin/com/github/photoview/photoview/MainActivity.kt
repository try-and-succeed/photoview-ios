package com.github.photoview.photoview

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.util.concurrent.Executors

/**
 * Hosts the Flutter UI, and gives it lasting access to folders the user picks
 * for copying server files onto the phone (`lib/sync/sync_folders.dart`).
 *
 * The folders are reached through the Storage Access Framework: the user
 * picks one once, the app keeps the permission across restarts, and every
 * file in it is a document addressed by its id. No storage permission is
 * needed for that, and the folder can be anywhere a document provider
 * offers, the SD card included.
 */
class MainActivity : FlutterActivity() {
    private var pendingPick: MethodChannel.Result? = null

    /** One thread for all file work: it keeps the UI thread free, and the
     *  operations of one sync run never overtake each other. */
    private val worker = Executors.newSingleThreadExecutor()
    private val mainThread = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler(::handle)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pick" -> pick(result)
            "hasAccess" -> result.success(hasAccess(Uri.parse(call.argument<String>("uri"))))
            "release" -> {
                release(Uri.parse(call.argument<String>("uri")))
                result.success(null)
            }
            "list" -> inBackground(result) { list(Uri.parse(call.argument<String>("uri"))) }
            "createDirectory" -> inBackground(result) {
                createDirectory(
                    Uri.parse(call.argument<String>("uri")),
                    call.argument<String>("parentId")!!,
                    call.argument<String>("name")!!,
                )
            }
            "writeFile" -> inBackground(result) {
                writeFile(
                    Uri.parse(call.argument<String>("uri")),
                    call.argument<String>("parentId")!!,
                    call.argument<String>("name")!!,
                    call.argument<String>("sourcePath")!!,
                    call.argument<String>("replaceId"),
                )
            }
            "delete" -> inBackground(result) {
                val tree = Uri.parse(call.argument<String>("uri"))
                val id = call.argument<String>("id")!!
                delete(DocumentsContract.buildDocumentUriUsingTree(tree, id))
                null
            }
            else -> result.notImplemented()
        }
    }

    /** Runs [work] on the worker thread and answers on the main thread, with
     *  an error code Dart can tell apart: a folder whose permission is gone,
     *  a document that is no longer there, or anything else. */
    private fun inBackground(result: MethodChannel.Result, work: () -> Any?) {
        worker.execute {
            try {
                val value = work()
                mainThread.post { result.success(value) }
            } catch (e: SecurityException) {
                mainThread.post { result.error("noAccess", e.message, null) }
            } catch (e: FileNotFoundException) {
                mainThread.post { result.error("notFound", e.message, null) }
            } catch (e: Exception) {
                mainThread.post { result.error("io", e.message ?: e.toString(), null) }
            }
        }
    }

    private fun pick(result: MethodChannel.Result) {
        if (pendingPick != null) {
            result.error("busy", "A folder is already being picked.", null)
            return
        }
        pendingPick = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
            Intent.FLAG_GRANT_READ_URI_PERMISSION or
                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
        )
        try {
            startActivityForResult(intent, PICK_REQUEST)
        } catch (e: Exception) {
            pendingPick = null
            result.error("io", e.message ?: e.toString(), null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != PICK_REQUEST) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val result = pendingPick ?: return
        pendingPick = null

        val tree = data?.data
        if (resultCode != Activity.RESULT_OK || tree == null) {
            result.success(null)
            return
        }
        try {
            contentResolver.takePersistableUriPermission(tree, READ_WRITE)
            val rootId = DocumentsContract.getTreeDocumentId(tree)
            result.success(
                mapOf(
                    "uri" to tree.toString(),
                    "name" to displayName(tree, rootId),
                    // For the internal storage and SD cards the id reads
                    // "primary:Pictures/Trip", which says more than the
                    // folder's name alone.
                    "path" to rootId.substringAfter(':', ""),
                ),
            )
        } catch (e: Exception) {
            result.error("io", e.message ?: e.toString(), null)
        }
    }

    private fun displayName(tree: Uri, documentId: String): String {
        val uri = DocumentsContract.buildDocumentUriUsingTree(tree, documentId)
        contentResolver.query(
            uri,
            arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
            null,
            null,
            null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) return cursor.getString(0) ?: ""
        }
        return ""
    }

    private fun hasAccess(tree: Uri): Boolean =
        contentResolver.persistedUriPermissions.any {
            it.uri == tree && it.isReadPermission && it.isWritePermission
        }

    private fun release(tree: Uri) {
        try {
            contentResolver.releasePersistableUriPermission(tree, READ_WRITE)
        } catch (_: Exception) {
            // Not held any more: nothing to give back.
        }
    }

    /** Every file and folder below the picked folder, with paths relative to
     *  it, so Dart can compare them with the server's files in one go. */
    private fun list(tree: Uri): Map<String, Any?> {
        val rootId = DocumentsContract.getTreeDocumentId(tree)
        val entries = mutableListOf<Map<String, Any?>>()

        fun walk(documentId: String, prefix: String) {
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, documentId)
            val cursor = contentResolver.query(
                children,
                arrayOf(
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_MIME_TYPE,
                    DocumentsContract.Document.COLUMN_SIZE,
                ),
                null,
                null,
                null,
            ) ?: throw FileNotFoundException("Cannot list $documentId")

            val folders = mutableListOf<Pair<String, String>>()
            cursor.use {
                while (it.moveToNext()) {
                    val id = it.getString(0) ?: continue
                    val name = it.getString(1) ?: continue
                    val isDirectory = it.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR
                    val size = if (it.isNull(3)) 0L else it.getLong(3)
                    val path = if (prefix.isEmpty()) name else "$prefix/$name"
                    entries.add(
                        mapOf("path" to path, "id" to id, "dir" to isDirectory, "size" to size),
                    )
                    if (isDirectory) folders.add(id to path)
                }
            }
            for ((id, path) in folders) walk(id, path)
        }

        walk(rootId, "")
        return mapOf("root" to rootId, "entries" to entries)
    }

    private fun createDirectory(tree: Uri, parentId: String, name: String): String {
        val parent = DocumentsContract.buildDocumentUriUsingTree(tree, parentId)
        val created = DocumentsContract.createDocument(
            contentResolver,
            parent,
            DocumentsContract.Document.MIME_TYPE_DIR,
            name,
        ) ?: throw FileNotFoundException("Cannot create folder $name")
        return DocumentsContract.getDocumentId(created)
    }

    /** Deletes [document]. The system answers false, rather than throwing,
     *  for some failures; that must not pass for deleted. */
    private fun delete(document: Uri) {
        if (!DocumentsContract.deleteDocument(contentResolver, document)) {
            throw IOException("Cannot delete ${document.lastPathSegment}")
        }
    }

    /** Renames [document] and returns where it is now. Null from the system
     *  means it failed. */
    private fun rename(document: Uri, name: String): Uri =
        DocumentsContract.renameDocument(contentResolver, document, name)
            ?: throw IOException("Cannot rename to $name")

    /** Copies [sourcePath] into the folder [parentId] as [name].
     *
     *  Written under a temporary name first and renamed once complete, so an
     *  interrupted copy never leaves a half file under the real name — which
     *  the next run would take for the finished one if its size happened to
     *  fit.
     *
     *  A file to replace ([replaceId]) is first moved aside, and deleted only
     *  once the new one has its name; if that fails, it gets its name back.
     *  One left aside by a run that was killed in between is removed by a
     *  later run, once a file stands in its place again (`planSync`). */
    private fun writeFile(
        tree: Uri,
        parentId: String,
        name: String,
        sourcePath: String,
        replaceId: String?,
    ): String {
        val parent = DocumentsContract.buildDocumentUriUsingTree(tree, parentId)
        val temporary = DocumentsContract.createDocument(
            contentResolver,
            parent,
            "application/octet-stream",
            name + PART_SUFFIX,
        ) ?: throw FileNotFoundException("Cannot create $name")

        try {
            val output = contentResolver.openOutputStream(temporary, "w")
                ?: throw FileNotFoundException("Cannot write $name")
            output.use { out ->
                File(sourcePath).inputStream().use { it.copyTo(out, 1 shl 16) }
            }
            val replaced = replaceId?.let {
                rename(
                    DocumentsContract.buildDocumentUriUsingTree(tree, it),
                    name + REPLACED_SUFFIX,
                )
            }
            val finished = try {
                rename(temporary, name)
            } catch (e: Exception) {
                if (replaced != null) {
                    try {
                        rename(replaced, name)
                    } catch (_: Exception) {
                        // Still there under the other name; the first failure
                        // is the one to report.
                    }
                }
                throw e
            }
            if (replaced != null) {
                try {
                    delete(replaced)
                } catch (_: Exception) {
                    // The new file is in place; a later run clears this one.
                }
            }
            return DocumentsContract.getDocumentId(finished)
        } catch (e: Exception) {
            try {
                DocumentsContract.deleteDocument(contentResolver, temporary)
            } catch (_: Exception) {
            }
            throw e
        }
    }

    companion object {
        private const val CHANNEL = "photoview/sync_folders"
        private const val PICK_REQUEST = 4711
        private const val PART_SUFFIX = ".photoview-part"
        private const val REPLACED_SUFFIX = ".photoview-old"
        private const val READ_WRITE =
            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
    }
}
