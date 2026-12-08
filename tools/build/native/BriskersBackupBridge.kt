package com.briskers.briskers_app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract as DC
import android.os.SystemClock
import android.system.ErrnoException
import android.system.OsConstants
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.io.InputStream
import java.security.DigestInputStream
import java.security.MessageDigest
import java.util.Locale
import org.json.JSONObject

/** Stream originals and folder snapshots through Android's persisted folder grant.
 * No broad storage permission, network, deletion, or live database access. */
class BriskersBackupBridge(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "com.briskers/backup")
    private var pending: MethodChannel.Result? = null
    private val requestCode = 7450
    private val resolver get() = activity.contentResolver
    private var working = false

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method in setOf("pickFolder", "pickRestoreFolder", "pickExpenseIqOriginalsFolder", "pickBackupRepository")) {
                if (pending != null || working) { result.error("busy", "A backup operation is already running", null) }
                else {
                    pending = result
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                        Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
                    if (call.method == "pickFolder") {
                        intent.addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                    }
                    try {
                        activity.startActivityForResult(intent, requestCode)
                    } catch (error: Exception) {
                        pending = null
                        result.error("folder_permission", "Android could not open the folder picker.", null)
                    }
                }
            } else if (working || pending != null) {
                result.error("busy", "A backup operation is already running", null)
            } else {
                working = true
                Thread {
                    try {
                        val answer: Any? = when(call.method) {
                            "copyOriginal" -> {
                                val uri = Uri.parse(call.argument<String>("uri")!!)
                                require(uri.scheme == "content")
                                val target = ownedFile(call.argument<String>("destination")!!)
                                target.parentFile!!.mkdirs()
                                read(uri).use { input -> target.outputStream().use { input.copyTo(it) } }
                                null
                            }
                            "listExpenseIqOriginals" ->
                                listExpenseIqOriginals(Uri.parse(call.argument<String>("tree")!!))
                            "copyExpenseIqOriginal" -> {
                                val uri = Uri.parse(call.argument<String>("uri")!!)
                                require(uri.authority == "com.android.externalstorage.documents" &&
                                    DC.getTreeDocumentId(uri).equals("primary:ExpenseIQ/Photos", ignoreCase = true) &&
                                    DC.getDocumentId(uri).startsWith("primary:ExpenseIQ/Photos/", ignoreCase = true))
                                val target = ownedFile(call.argument<String>("destination")!!)
                                require(!target.exists())
                                val digest = MessageDigest.getInstance("SHA-256")
                                read(uri).use { original ->
                                    DigestInputStream(original, digest).use { input ->
                                        target.outputStream().use { input.copyTo(it, 128 * 1024) }
                                    }
                                }
                                digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
                            }
                            "copyApk" -> {
                                val target = ownedFile(call.argument<String>("destination")!!)
                                target.parentFile!!.mkdirs()
                                if (!activity.applicationInfo.splitSourceDirs.isNullOrEmpty()) {
                                    throw UnsupportedOperationException("Split APK requires its matching installer")
                                }
                                File(activity.applicationInfo.sourceDir).copyTo(target, overwrite = false)
                                null
                            }
                            "exportFolder" -> {
                                val tree = Uri.parse(call.argument<String>("tree")!!)
                                val source = ownedFile(call.argument<String>("source")!!)
                                val name = safeName(call.argument<String>("name")!!)
                                requireFolderPermission(tree, write = true)
                                exportFolder(source, tree, name)
                            }
                            "incrementalIndex" -> {
                                val tree = Uri.parse(call.argument<String>("tree")!!)
                                requireFolderPermission(tree, write = true)
                                incrementalIndex(
                                    tree, call.argument<String>("businessId")!!,
                                    ownedFile(call.argument<String>("previousDatabase")!!),
                                )
                            }
                            "importFolder" -> {
                                val tree = Uri.parse(call.argument<String>("tree")!!)
                                requireFolderPermission(tree, write = false)
                                val source = DC.buildDocumentUriUsingTree(tree, DC.getTreeDocumentId(tree))
                                val target = ownedFile(call.argument<String>("destination")!!)
                                require(!target.exists()) { "Restore staging already exists" }
                                importFolder(
                                    source, target, call.argument<String>("repository")?.let(Uri::parse),
                                    call.argument<String>("businessId")!!,
                                )
                                null
                            }
                            else -> throw IllegalArgumentException("Unknown backup operation")
                        }
                        activity.runOnUiThread {
                            working = false
                            result.success(answer)
                        }
                    } catch (error: Exception) {
                        val causes = generateSequence<Throwable>(error) { it.cause }
                        val outOfSpace = causes.any {
                            (it is ErrnoException && it.errno == OsConstants.ENOSPC) ||
                                it.message.orEmpty().contains("ENOSPC", ignoreCase = true) ||
                                it.message.orEmpty().contains("No space left", ignoreCase = true)
                        }
                        val permission = causes.any { it is SecurityException }
                        val code = when {
                            error is BackupRepositoryRequired -> "backup_repository_required"
                            error is ReusedBackupFilesUnavailable -> "backup_reuse_unavailable"
                            outOfSpace -> "storage_full"
                            permission -> "folder_permission"
                            error is UnsupportedOperationException && call.method == "copyApk" -> "apk_unsupported"
                            else -> "backup_failed"
                        }
                        val message = when {
                            outOfSpace -> "There is not enough space on the device or in the selected folder."
                            permission -> "Android access was revoked. Select the folder again and tap Use this folder."
                            else -> error.message ?: "File transfer was interrupted."
                        }
                        activity.runOnUiThread {
                            working = false
                            result.error(code, message, (error as? ReusedBackupFilesUnavailable)?.paths)
                        }
                    }
                }.start()
            }
        }
    }
    fun onActivityResult(request: Int, code: Int, data: Intent?): Boolean {
        if (request != requestCode) return false
        val result = pending ?: return true
        pending = null
        val uri = data?.data
        if (code != Activity.RESULT_OK || uri == null) { result.success(null); return true }
        try {
            val flags = (data?.flags ?: 0) and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            resolver.takePersistableUriPermission(uri, flags)
            result.success(uri.toString())
        } catch (error: Exception) { result.error("folder_permission", error.message, null) }
        return true
    }
    private data class Child(val uri: Uri, val name: String, val directory: Boolean)
    private fun children(parent: Uri): List<Child> {
        val tree = parent
        val id = DC.getDocumentId(parent)
        val query = DC.buildChildDocumentsUriUsingTree(tree, id)
        val children = mutableListOf<Child>()
        resolver.query(query, arrayOf(DC.Document.COLUMN_DOCUMENT_ID, DC.Document.COLUMN_DISPLAY_NAME,
            DC.Document.COLUMN_MIME_TYPE), null, null, null)?.use { cursor ->
            while(cursor.moveToNext()) children.add(Child(
                DC.buildDocumentUriUsingTree(tree, cursor.getString(0)), cursor.getString(1),
                cursor.getString(2) == DC.Document.MIME_TYPE_DIR))
        } ?: throw IOException("Cannot list the selected backup folder.")
        return children
    }
    private fun listExpenseIqOriginals(tree: Uri): List<Map<String, Any?>> {
        val rootId = DC.getTreeDocumentId(tree)
        require(tree.authority == "com.android.externalstorage.documents" &&
            rootId.equals("primary:ExpenseIQ/Photos", ignoreCase = true)) {
            "Select Internal storage / ExpenseIQ / photos"
        }
        val files = mutableListOf<Map<String, Any?>>()
        val folders = java.util.ArrayDeque<Pair<String, String>>()
        folders.add(rootId to "")
        val visited = mutableSetOf<String>()
        val extensions = setOf("jpg", "jpeg", "png", "webp", "heic", "heif", "gif", "bmp", "tif", "tiff", "avif")
        while (folders.isNotEmpty()) {
            val (id, prefix) = folders.removeFirst()
            check(visited.add(id)) { "Duplicate folder returned by Android" }
            val query = DC.buildChildDocumentsUriUsingTree(tree, id)
            val columns = arrayOf(DC.Document.COLUMN_DOCUMENT_ID, DC.Document.COLUMN_DISPLAY_NAME,
                DC.Document.COLUMN_MIME_TYPE, DC.Document.COLUMN_SIZE, DC.Document.COLUMN_LAST_MODIFIED)
            checkNotNull(resolver.query(query, columns, null, null, null)) { "Could not read the photo folder" }
                .use { cursor ->
                    while (cursor.moveToNext()) {
                        val childId = cursor.getString(0)
                        val name = safeName(cursor.getString(1))
                        val type = cursor.getString(2).orEmpty()
                        val path = if (prefix.isEmpty()) name else "$prefix/$name"
                        if (type == DC.Document.MIME_TYPE_DIR) {
                            folders.add(childId to path)
                        } else if (type.startsWith("image/") || name.substringAfterLast('.').lowercase() in extensions) {
                            files.add(mapOf(
                                "path" to path,
                                "uri" to DC.buildDocumentUriUsingTree(tree, childId).toString(),
                                "size" to if (cursor.isNull(3)) null else cursor.getLong(3),
                                "modified" to if (cursor.isNull(4)) null else cursor.getLong(4),
                            ))
                        }
                    }
                }
        }
        return files
    }
    private fun directory(parent: Uri, name: String): Uri {
        val matches = children(parent).filter { it.name == name }
        require(matches.size <= 1) { "Multiple folders named $name" }
        val found = matches.singleOrNull()
        if (found != null) {
            require(found.directory) { "$name is a file. Choose another folder." }
            return found.uri
        }
        return create(parent, DC.Document.MIME_TYPE_DIR, name)
    }
    private fun safeName(name: String): String {
        require(name.isNotEmpty() && name != "." && name != ".." && !name.contains('/') &&
            !name.contains('\\') && !name.contains(':')) { "Unsafe backup filename" }
        return name
    }
    private fun ownedFile(path: String): File {
        val file = File(path).canonicalFile
        val roots = listOf(activity.filesDir.canonicalPath, activity.cacheDir.canonicalPath,
            File(activity.applicationInfo.dataDir, "app_flutter").canonicalPath)
        require(roots.any { file.path.startsWith("$it/") }) { "File is outside app storage" }
        return file
    }
    private fun requireFolderPermission(tree: Uri, write: Boolean) {
        if (resolver.persistedUriPermissions.none {
            it.uri == tree && it.isReadPermission && (!write || it.isWritePermission)
        }) {
            throw SecurityException("Backup folder permission is unavailable")
        }
    }

    private fun create(parent: Uri, type: String, name: String): Uri =
        DC.createDocument(resolver, parent, type, name)
            ?: throw IOException("Cannot create $name in the selected folder.")

    private fun read(uri: Uri) = resolver.openInputStream(uri)
        ?: throw IOException("Android could not read a backup file.")

    private fun write(uri: Uri) = resolver.openOutputStream(uri, "w")
        ?: throw IOException("Android could not open a backup file for writing.")

    private fun rawBackupFile(uri: Uri, mode: String): ParcelFileDescriptor =
        resolver.openFileDescriptor(uri, mode)
            ?: throw IOException("Android could not open the backup file descriptor.")

    private fun readBackupFile(uri: Uri): InputStream = try {
        ParcelFileDescriptor.AutoCloseInputStream(rawBackupFile(uri, "r"))
    } catch (_: FileNotFoundException) {
        read(uri)
    }

    private class BackupRepositoryRequired : IOException(
        "Select the storage folder containing Briskers_Backup to open this incremental backup."
    )

    private class ReusedBackupFilesUnavailable(val paths: List<String>) : IOException(
        "${paths.size} saved backup files could not be verified."
    )

    private companion object {
        const val MANIFEST = "backup-info.json"
        const val DATABASE = "Database/briskers_local.sqlite"
    }

    private fun find(parent: Uri, name: String, directory: Boolean): Uri? {
        val matches = children(parent).filter { it.name == name }
        require(matches.size <= 1) { "Duplicate backup entry: $name" }
        return matches.singleOrNull()?.takeIf { it.directory == directory }?.uri
    }

    private fun manifest(folder: Uri): JSONObject? {
        val uri = find(folder, MANIFEST, directory = false) ?: return null
        return read(uri).bufferedReader(Charsets.UTF_8).use { JSONObject(it.readText()) }
    }

    private fun backupSet(tree: Uri): Uri? {
        val root = DC.buildDocumentUriUsingTree(tree, DC.getTreeDocumentId(tree))
        val home = find(root, "Briskers_Backup", directory = true) ?: return null
        return find(home, "Backups", directory = true)
    }

    private fun payload(info: JSONObject): List<BackupPayload> {
        val files = info.getJSONObject("files")
        return files.keys().asSequence().map { path ->
            val parts = path.split('/')
            parts.forEach { safeName(it) }
            require(parts.size == 2) { "Invalid backup payload path" }
            val entry = files.getJSONObject(path)
            val length = entry.getLong("bytes")
            val hash = entry.getString("sha256")
            require(length >= 0 && hash.length == 64 && hash.all { it in "0123456789abcdef" }) {
                "Invalid backup file information"
            }
            BackupPayload(path, length, hash)
        }.toList()
    }

    private fun storedPath(folder: String, path: String, info: JSONObject): String =
        info.optJSONObject("stored_files")?.optString(path)?.takeIf { it.isNotEmpty() }
            ?: "$folder/$path"

    // Cache complete SAF listings. One query per photograph is prohibitively slow.
    private inner class BackupFiles(private val backups: Uri) {
        private val listings = mutableMapOf<Uri, Map<String, Child>>()
        private fun entry(parent: Uri, name: String, directory: Boolean): Uri? =
            listings.getOrPut(parent) {
                val entries = children(parent)
                val byName = entries.associateBy { it.name }
                require(byName.size == entries.size) { "Duplicate backup filenames" }
                byName
            }[name]?.takeIf { it.directory == directory }?.uri

        fun locate(path: String): Uri? {
            val parts = path.split('/')
            require(parts.size == 3 && parts[0].startsWith("backup-")) {
                "Invalid saved backup path"
            }
            parts.forEach { safeName(it) }
            val dated = entry(backups, parts[0], directory = true) ?: return null
            val area = entry(dated, parts[1], directory = true) ?: return null
            return entry(area, parts[2], directory = false)
        }

        fun open(path: String): InputStream = readBackupFile(
            locate(path) ?: throw IOException(
                "A required backup file is missing. Keep the dated backups together."
            )
        )
    }

    private fun incrementalIndex(tree: Uri, businessId: String, previousDatabase: File): Map<String, Any>? {
        val backups = backupSet(tree) ?: return null
        val savedFiles = BackupFiles(backups)
        for (folder in children(backups).filter {
            it.directory && it.name.startsWith("backup-")
        }.sortedByDescending { it.name }) {
            val info = try {
                manifest(folder.uri)
            } catch (_: org.json.JSONException) {
                continue
            } ?: continue
            if (info.optInt("format") !in 1..2 || info.optString("business_id") != businessId) continue
            val entries = payload(info).associateBy { it.path }
            val index = mutableMapOf<String, String>()
            for (item in entries.values) {
                if (item.path == DATABASE && info.has("database_parts")) continue
                val path = storedPath(folder.name, item.path, info)
                if (savedFiles.locate(path) != null) index["${item.bytes}:${item.sha256}"] = path
            }
            val originals = entries.values.filterNot { it.path.startsWith("DatabasePages/") }
            // The earlier database is staged only for reporting; its absence
            // must not prevent a new backup from the current database.
            val canCompare = try {
                val parts = databaseParts(info, entries)
                copySavedFile(savedFiles, folder.name, info, entries, DATABASE, parts, previousDatabase)
                true
            } catch (_: IOException) {
                previousDatabase.delete()
                false
            } catch (_: IllegalArgumentException) {
                previousDatabase.delete()
                false
            }
            return mapOf(
                "index" to index,
                "previousFiles" to originals.size,
                "previousBytes" to originals.sumOf { it.bytes },
                "previousCreatedAt" to info.optString("created_at"),
                "canCompareRecords" to canCompare,
            )
        }
        return null
    }

    private fun databaseParts(info: JSONObject, entries: Map<String, BackupPayload>): List<String> {
        val parts = info.optJSONArray("database_parts")?.let { array ->
            List(array.length()) { index -> array.getString(index) }
        }.orEmpty()
        require(entries.containsKey(DATABASE) && entries.size <= 100000 &&
            parts.size == parts.toSet().size && parts.all {
                it.startsWith("DatabasePages/") && entries.containsKey(it)
            }) { "Invalid database blocks" }
        require(entries.keys.filter { it.startsWith("DatabasePages/") }.toSet() == parts.toSet()) {
            "Backup database blocks are incomplete"
        }
        return parts
    }

    private fun copySavedFile(
        files: BackupFiles, name: String, info: JSONObject, entries: Map<String, BackupPayload>,
        path: String, databaseParts: List<String>, output: File,
    ) {
        val parts = if (path == DATABASE && databaseParts.isNotEmpty()) databaseParts else listOf(path)
        require(output.parentFile!!.isDirectory || output.parentFile!!.mkdirs()) {
            "Cannot create backup staging folder"
        }
        output.outputStream().use { destination ->
            for (part in parts) {
                BriskersBackupTransfer.copyChecked(
                    files.open(storedPath(name, part, info)), destination, entries.getValue(part),
                )
            }
        }
        if (path == DATABASE && databaseParts.isNotEmpty()) {
            BriskersBackupTransfer.verify(output.inputStream(), entries.getValue(path))
        }
    }

    private fun importFolder(source: Uri, target: File, repository: Uri?, businessId: String) {
        val info = manifest(source) ?: throw IOException(
            "Select one dated backup folder containing backup-info.json."
        )
        require(info.optString("business_id") == businessId && info.optInt("format") in 1..2) {
            "Unsupported backup or different business."
        }
        if (info.getInt("format") == 1) {
            var remaining = 100000
            fun copyFolder(uri: Uri, folder: File, depth: Int) {
                require(depth < 32) { "Backup folders too deep" }
                require(folder.mkdirs()) { "Cannot create restore folder" }
                for (child in children(uri)) {
                    require(--remaining >= 0) { "Too many backup files" }
                    val file = File(folder, safeName(child.name))
                    require(!file.exists()) { "Duplicate backup filename" }
                    if (child.directory) copyFolder(child.uri, file, depth + 1)
                    else readBackupFile(child.uri).use { input ->
                        file.outputStream().use { output -> input.copyTo(output) }
                    }
                }
            }
            copyFolder(source, target, 0)
            return
        }

        val root = repository ?: throw BackupRepositoryRequired()
        try {
            requireFolderPermission(root, write = false)
        } catch (_: SecurityException) {
            throw BackupRepositoryRequired()
        }
        val backups = backupSet(root) ?: throw BackupRepositoryRequired()
        val dated = children(backups).singleOrNull {
            it.directory && DC.getDocumentId(it.uri) == DC.getDocumentId(source)
        } ?: throw BackupRepositoryRequired()
        if (dated.uri.authority != source.authority) throw BackupRepositoryRequired()
        val files = BackupFiles(backups)
        val entries = payload(info).associateBy { it.path }
        val parts = databaseParts(info, entries)
        require(target.mkdirs()) { "Cannot create restore folder" }
        for (path in entries.keys) {
            if (path.startsWith("DatabasePages/")) continue
            copySavedFile(files, dated.name, info, entries, path, parts, File(target, path))
        }
        for (part in parts) info.getJSONObject("files").remove(part)
        info.remove("stored_files")
        info.remove("database_parts")
        info.put("format", 1)
        File(target, MANIFEST).writeText(info.toString())
    }

    private fun exportFolder(source: File, tree: Uri, name: String): String {
        val manifestName = MANIFEST
        val originalManifest = File(source, manifestName).readBytes()
        val info = JSONObject(String(originalManifest, Charsets.UTF_8))
        val increments = info.optJSONObject("stored_files")
        val allPayload = payload(info)
        val payload = allPayload.filterNot {
            increments?.has(it.path) == true || (it.path == DATABASE && info.has("database_parts"))
        }.sortedWith(compareBy {
            when (it.path.substringBefore('/')) {
                "Database", "DatabasePages" -> 0
                "Photos", "Receipts" -> 1
                "App" -> 3
                else -> 2
            }
        })

        val root = DC.buildDocumentUriUsingTree(tree, DC.getTreeDocumentId(tree))
        val backups = directory(directory(root, "Briskers_Backup"), "Backups")
        if (increments != null) {
            val savedFiles = BackupFiles(backups)
            val checked = mutableMapOf<Pair<String, String>, Boolean>()
            val unavailable = mutableListOf<String>()
            val reused = allPayload.filter { increments.has(it.path) }
            var lastReport = 0L
            for ((index, item) in reused.withIndex()) {
                val path = increments.getString(item.path)
                val verified = checked.getOrPut(path to "${item.bytes}:${item.sha256}") {
                    try {
                        BriskersBackupTransfer.verify(savedFiles.open(path), item)
                        true
                    } catch (_: IOException) {
                        false
                    }
                }
                if (!verified) unavailable += item.path
                val now = SystemClock.elapsedRealtime()
                if (now - lastReport >= 200) {
                    lastReport = now
                    val update = mapOf("operation" to "Checking saved files",
                        "copied" to index + 1, "total" to reused.size,
                        "bytes" to 0L, "checked" to 0L, "verified" to 0L, "totalBytes" to 0L)
                    activity.runOnUiThread { channel.invokeMethod("backupProgress", update) }
                }
            }
            if (unavailable.isNotEmpty()) throw ReusedBackupFilesUnavailable(unavailable)
        }
        require(children(backups).none { it.name == name }) { "Backup already exists" }
        val destination = create(backups, DC.Document.MIME_TYPE_DIR, name)
        val folders = mutableMapOf<String, Uri>()
        val alternateNames = mutableMapOf<String, String>()
        var currentFile: Uri? = null
        var readRaw = false
        BriskersBackupTransfer(SystemClock::elapsedRealtime) { update ->
            activity.runOnUiThread { channel.invokeMethod("backupProgress", update) }
        }.export(
            source,
            payload,
            copyToDestination = { path, retry, copy ->
                val area = path.substringBefore('/')
                val parent = folders.getOrPut(area) {
                    create(destination, DC.Document.MIME_TYPE_DIR, area)
                }
                val filename = path.substringAfter('/')
                val extension = filename.substringAfterLast('.', "").lowercase(Locale.ROOT)
                val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension)
                    ?: "application/octet-stream"
                if (retry) {
                    var uri = checkNotNull(currentFile)
                    val alternate = if (increments != null) {
                        BriskersBackupTransfer.incrementalImageRetryName(filename, mime)
                    } else null
                    if (alternate != null) {
                        // Retry verified app-owned bytes in a fresh, non-media document.
                        // The restore index retains the original filename and digest.
                        if (!DC.deleteDocument(resolver, uri)) {
                            throw IOException("Android could not replace the unverified copy of $path.")
                        }
                        uri = create(parent, "application/octet-stream", alternate)
                        currentFile = uri
                        alternateNames[path] = alternate
                    }
                    readRaw = true
                    val descriptor = rawBackupFile(uri, "rwt")
                    val canSync = descriptor.statSize >= 0L
                    ParcelFileDescriptor.AutoCloseOutputStream(descriptor).use { output ->
                        copy(output)
                        if (canSync) output.fd.sync()
                    }
                } else {
                    val uri = create(parent, mime, filename)
                    currentFile = uri
                    readRaw = false
                    write(uri).use(copy)
                }
            },
            openDestination = {
                val uri = checkNotNull(currentFile)
                if (readRaw) ParcelFileDescriptor.AutoCloseInputStream(rawBackupFile(uri, "r"))
                else readBackupFile(uri)
            },
        )

        // Providers may change display names on create. Verify the actual
        // directory layout before exposing the completion marker.
        val layout = payload.groupBy { it.path.substringBefore('/') }
        val actualFolders = children(destination).associate { it.name to DC.getDocumentId(it.uri) }
        require(actualFolders == folders.mapValues { DC.getDocumentId(it.value) }) {
            "Android changed the backup folder layout."
        }
        for ((area, entries) in layout) {
            val actual = children(folders.getValue(area)).filterNot { it.directory }.map { it.name }.sorted()
            require(actual == entries.map { alternateNames[it.path] ?: it.path.substringAfter('/') }.sorted()) {
                "Android changed one or more backup filenames in $area."
            }
        }

        val manifest = if (alternateNames.isEmpty()) {
            originalManifest
        } else {
            val savedLocations = checkNotNull(increments)
            for ((path, filename) in alternateNames) {
                savedLocations.put(path, "$name/${path.substringBefore('/')}/$filename")
            }
            info.toString().toByteArray(Charsets.UTF_8)
        }
        val staged = create(destination, "application/json", "backup-info-pending.json")
        write(staged).use { it.write(manifest) }
        val sha = MessageDigest.getInstance("SHA-256").digest(manifest)
            .joinToString("") { "%02x".format(it) }
        BriskersBackupTransfer.verify(
            read(staged),
            BackupPayload(manifestName, manifest.size.toLong(), sha),
        )
        val published = DC.renameDocument(resolver, staged, manifestName)
            ?: throw IOException("Android could not finish the backup manifest. Select another folder.")
        require(children(destination).any {
            it.name == manifestName && DC.getDocumentId(it.uri) == DC.getDocumentId(published)
        }) {
            "Android changed the backup manifest filename. Select another folder."
        }
        return destination.toString()
    }
}
