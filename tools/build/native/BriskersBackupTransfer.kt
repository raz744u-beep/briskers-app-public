package com.briskers.briskers_app

import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest

internal data class BackupPayload(val path: String, val bytes: Long, val sha256: String)

internal class BackupVerificationMismatch(
    path: String, val expectedBytes: Long, val actualBytes: Long,
) : IOException(
    "Backup copy verification failed: $path (expected $expectedBytes bytes, read $actualBytes bytes)"
)

internal class BriskersBackupTransfer(
    private val clock: () -> Long,
    private val report: (Map<String, Any>) -> Unit,
) {
    fun export(
        source: File,
        payload: List<BackupPayload>,
        copyToDestination: (String, Boolean, (OutputStream) -> Unit) -> Unit,
        openDestination: (String) -> InputStream,
    ) {
        val totalBytes = payload.sumOf { it.bytes }
        var lastProgressAt = 0L
        var copied = 0
        var transferred = 0L
        var checked = 0L
        var verified = 0L

        fun progress(operation: String, force: Boolean = false) {
            val now = clock()
            if (!force && now - lastProgressAt < 200L) return
            lastProgressAt = now
            report(mapOf(
                "operation" to operation, "copied" to copied, "total" to payload.size,
                "bytes" to transferred, "checked" to checked, "verified" to verified,
                "totalBytes" to totalBytes,
            ))
        }

        progress("Database", force = true)
        val buffer = ByteArray(128 * 1024)
        val root = source.canonicalFile
        for (entry in payload) {
            val original = File(root, entry.path)
            if (!original.isFile) throw IOException("Missing backup file: ${entry.path}")
            // File.canonicalFile also works on Android 7 (API levels 24–25).
            if (original.canonicalFile != original) {
                throw IOException("Invalid backup source path: ${entry.path}")
            }
            val operation = when (entry.path.substringBefore('/')) {
                "Database", "DatabasePages" -> "Database"
                "App" -> "APK"
                "Photos", "Receipts" -> "Photos"
                else -> "Documents"
            }
            val transferredBefore = transferred
            val checkedBefore = checked
            fun copyAndVerify(retry: Boolean) {
                var size = 0L
                copyToDestination(entry.path, retry) { output ->
                    original.inputStream().use { input ->
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            size += count
                            if (size > entry.bytes) throw IOException("Backup source changed: ${entry.path}")
                            output.write(buffer, 0, count)
                            transferred = maxOf(transferred, transferredBefore + size)
                            progress(operation)
                        }
                    }
                }
                if (size != entry.bytes) throw IOException("Backup source changed: ${entry.path}")
                var read = 0L
                progress("Verification")
                verify(openDestination(entry.path), entry, buffer) { count ->
                    read += count
                    checked = maxOf(checked, checkedBefore + read)
                    progress("Verification")
                }
            }
            try {
                copyAndVerify(retry = false)
            } catch (_: BackupVerificationMismatch) {
                try {
                    verify(original.inputStream(), entry, buffer)
                } catch (error: BackupVerificationMismatch) {
                    throw IOException("The staged backup file changed: ${entry.path}.", error)
                }
                try {
                    copyAndVerify(retry = true)
                } catch (error: BackupVerificationMismatch) {
                    val detail = if (error.expectedBytes == error.actualBytes) {
                        "the saved contents differ from the original"
                    } else {
                        "expected ${error.expectedBytes} bytes and read ${error.actualBytes} bytes"
                    }
                    throw IOException("Android could not verify the new copy of ${entry.path}: $detail.", error)
                }
            }
            copied++
            verified += entry.bytes
        }
        progress("Verification", force = true)
    }

    companion object {
        fun incrementalImageRetryName(filename: String, mime: String): String? =
            if (mime.startsWith("image/")) "$filename.bin" else null

        fun copyChecked(input: InputStream, output: OutputStream, entry: BackupPayload) {
            verify(input, entry, onChunk = { buffer, count -> output.write(buffer, 0, count) })
        }

        fun verify(
            input: InputStream,
            entry: BackupPayload,
            buffer: ByteArray = ByteArray(128 * 1024),
            onChunk: (ByteArray, Int) -> Unit = { _, _ -> },
            onRead: (Int) -> Unit = {},
        ) {
            val digest = MessageDigest.getInstance("SHA-256")
            var bytes = 0L
            input.use {
                while (true) {
                    val count = it.read(buffer)
                    if (count < 0) break
                    bytes += count
                    if (bytes > entry.bytes) throw BackupVerificationMismatch(entry.path, entry.bytes, bytes)
                    digest.update(buffer, 0, count)
                    onChunk(buffer, count)
                    onRead(count)
                }
            }
            val hash = digest.digest().joinToString("") { "%02x".format(it) }
            if (bytes != entry.bytes || hash != entry.sha256) {
                throw BackupVerificationMismatch(entry.path, entry.bytes, bytes)
            }
        }
    }
}
