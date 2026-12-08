package com.briskers.briskers_app

import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FilterOutputStream
import java.io.IOException
import java.nio.file.Files
import java.security.MessageDigest

private fun sha(bytes: ByteArray): String =
    MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

fun main() {
    val root = Files.createTempDirectory("briskers-transfer-test").toFile()
    try {
        val source = File(root, "source").apply { mkdir() }
        fun fixture(path: String, bytes: ByteArray): BackupPayload {
            val file = File(source, path)
            file.parentFile.mkdirs()
            file.writeBytes(bytes)
            return BackupPayload(path, bytes.size.toLong(), sha(bytes))
        }

        val database = fixture("Database/shop.sqlite", ByteArray(5 * 1024 * 1024) { it.toByte() })
        val document = fixture("Documents/invoice.pdf", byteArrayOf(1, 2, 3))
        val photos = (1..5_000).map { fixture("Photos/$it.jpg", byteArrayOf(it.toByte())) }
        val payload = listOf(database) + photos + document
        val previous = File(root, "earlier-backup").apply { writeText("unchanged") }

        fun transfer(
            name: String,
            entries: List<BackupPayload>,
            change: (File, Boolean) -> Unit = { _, _ -> },
            beforeWrite: (String) -> Unit = {},
            interruptWrite: Boolean = false,
            fullDestination: String? = null,
        ): List<Map<String, Any>> {
            val target = File(root, name).apply { check(mkdir()) }
            var time = 0L
            val updates = mutableListOf<Map<String, Any>>()
            BriskersBackupTransfer(clock = { time += 100L; time }, report = { updates += it }).export(
                source,
                entries,
                copyToDestination = { path, rawRetry, write ->
                    beforeWrite(path)
                    if (path == fullDestination) {
                        // Linux provides a real ENOSPC write failure without filling the runner.
                        File("/dev/full").outputStream().use { write(it) }
                        error("Expected the destination to reject the write")
                    }
                    val file = File(target, path)
                    file.parentFile.mkdirs()
                    file.outputStream().use { output ->
                        if (interruptWrite) {
                            write(object : FilterOutputStream(output) {
                                override fun write(bytes: ByteArray, offset: Int, length: Int) {
                                    out.write(bytes, offset, length / 2)
                                    throw IOException("Interrupted during a file")
                                }
                            })
                        } else {
                            write(output)
                        }
                    }
                    change(file, rawRetry)
                },
                openDestination = { File(target, it).inputStream() },
            )
            return updates
        }

        val events = transfer("large-copy", payload)
        val completed = events.last()
        check(completed["copied"] == 5002 && completed["total"] == 5002)
        check(completed["bytes"] == payload.sumOf { it.bytes })
        check(completed["bytes"] == completed["checked"] && completed["bytes"] == completed["verified"])
        check(events.any { it["copied"] == 0 && (it.getValue("bytes") as Long) in 1 until database.bytes })
        check(events.any { it["operation"] == "Verification" && it["verified"] == 0L &&
            (it.getValue("checked") as Long) in 1 until database.bytes })
        check(events.size < 8_000) { "Progress events were not throttled" }
        for (field in listOf("copied", "bytes", "checked", "verified")) {
            check(events.zipWithNext().all { (a, b) ->
                (a.getValue(field) as Number).toLong() <= (b.getValue(field) as Number).toLong()
            })
        }

        val interrupted = runCatching {
            transfer("interrupted", payload, interruptWrite = true)
        }.exceptionOrNull()
        check(interrupted is IOException)
        check(File(root, "interrupted/${database.path}").length() in 1 until database.bytes)
        check(transfer("retry", listOf(database, document)).last()["copied"] == 2)
        check(previous.readText() == "unchanged")

        val diskFull = runCatching {
            transfer("full-destination", listOf(database, document), fullDestination = document.path)
        }.exceptionOrNull()
        check(diskFull is IOException && diskFull.message!!.contains("No space left", ignoreCase = true))
        check(File(root, "full-destination/${database.path}").length() == database.bytes)
        check(transfer("retry-after-full", listOf(database, document)).last()["verified"] == database.bytes + document.bytes)
        check(previous.readText() == "unchanged")

        var attempts = 0
        val repaired = transfer("corrupt-once", listOf(document), change = { file, rawRetry ->
            ++attempts
            check(rawRetry == (attempts == 2))
            if (!rawRetry) file.writeBytes(byteArrayOf(1, 2, 4, 5))
        }).last()
        check(attempts == 2)
        check(repaired["copied"] == 1)
        check(repaired["bytes"] == document.bytes && repaired["checked"] == document.bytes)
        check(File(root, "corrupt-once/${document.path}").readBytes().contentEquals(byteArrayOf(1, 2, 3)))

        val jpegBytes = byteArrayOf(1, 2, 3)
        val jpeg = fixture("Photos/file-27713.jpg", jpegBytes)
        val photoBackup = File(root, "photo-readback").apply { mkdir() }
        val savedNames = mutableMapOf<String, String>()
        BriskersBackupTransfer(clock = { 0L }, report = {}).export(
            source, listOf(jpeg),
            copyToDestination = { path, retry, write ->
                val filename = path.substringAfter('/')
                val savedName = if (retry) {
                    check(File(photoBackup, filename).delete())
                    checkNotNull(BriskersBackupTransfer.incrementalImageRetryName(filename, "image/jpeg"))
                } else filename
                File(photoBackup, savedName).outputStream().use(write)
                savedNames[path] = savedName
            },
            openDestination = { path ->
                val savedName = savedNames.getValue(path)
                // The simulated media document provider changes bytes only on read.
                if (savedName.endsWith(".jpg")) byteArrayOf(1, 2, 4).inputStream()
                else File(photoBackup, savedName).inputStream()
            },
        )
        check(savedNames[jpeg.path] == "file-27713.jpg.bin")
        check(photoBackup.list()!!.toList() == listOf("file-27713.jpg.bin"))
        val restoredPhoto = ByteArrayOutputStream()
        BriskersBackupTransfer.copyChecked(
            File(photoBackup, savedNames.getValue(jpeg.path)).inputStream(), restoredPhoto, jpeg,
        )
        check(restoredPhoto.toByteArray().contentEquals(jpegBytes))

        val badHash = runCatching {
            transfer("corrupt", listOf(document), change = { file, _ -> file.writeBytes(byteArrayOf(1, 2, 4)) })
        }.exceptionOrNull()
        check(badHash is IOException && badHash.message!!.contains("saved contents differ"))
        check(badHash.cause is BackupVerificationMismatch)
        val changedSource = runCatching {
            transfer("changed-source", listOf(document), beforeWrite = {
                File(source, it).writeBytes(byteArrayOf(1, 2, 4))
            })
        }.exceptionOrNull()
        check(changedSource is IOException && changedSource.message!!.contains("staged backup file changed"))
        fixture(document.path, byteArrayOf(1, 2, 3))

        val assembled = ByteArrayOutputStream()
        for (entry in listOf(document, database)) {
            BriskersBackupTransfer.copyChecked(File(source, entry.path).inputStream(), assembled, entry)
        }
        check(assembled.size().toLong() == document.bytes + database.bytes)
        check(assembled.toByteArray().contentEquals(
            File(source, document.path).readBytes() + File(source, database.path).readBytes()
        ))
        val damagedBlock = runCatching {
            BriskersBackupTransfer.copyChecked(byteArrayOf(1, 2, 4).inputStream(), assembled, document)
        }.exceptionOrNull()
        check(damagedBlock is IOException)

        val revoked = runCatching {
            transfer("revoked", listOf(document), beforeWrite = { throw SecurityException("Revoked") })
        }.exceptionOrNull()
        check(revoked is SecurityException)
        check(File(source, document.path).delete())
        val missing = runCatching { transfer("missing", listOf(document)) }.exceptionOrNull()
        check(missing is IOException && missing.message!!.contains("Missing backup file"))
        Files.createSymbolicLink(File(source, document.path).toPath(), previous.toPath())
        val symlink = runCatching { transfer("symlink", listOf(document)) }.exceptionOrNull()
        check(symlink is IOException && symlink.message!!.contains("Invalid backup source path"))
        println("5,002 files, large-file progress, retry, insufficient storage, permissions, corruption and missing-file checks passed")
    } finally {
        root.deleteRecursively()
    }
}
