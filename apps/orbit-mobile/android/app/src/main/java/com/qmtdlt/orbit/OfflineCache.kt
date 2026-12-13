package com.qmtdlt.orbit

import java.io.File
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.*

class OfflineCache(core: Connection) {
    @Serializable data class Transcript(val messages: List<Message>, val cursor: String)
    private val key = core.record.scopeKey
    private val directory = File(core.store.app.cacheDir, "OrbitHistory/$key")
    private val vault = core.store.vault
    private val lock = Mutex()
    private var active = true
    private suspend fun <T> io(action: () -> T) = withContext(Dispatchers.IO) { lock.withLock { action() } }
    private inline fun <reified T> read(name: String): T? = if (!active) null else runCatching {
        vault.readBytes(key + name, File(directory, name))?.let { json.decodeFromString<T>(it.decodeToString()) }
    }.getOrNull()
    private inline fun <reified T> write(value: T, name: String) {
        if (active) runCatching { vault.writeBytes(key + name, json.encodeToString(value).toByteArray(), File(directory, name)) }
    }
    suspend fun library() = io { read<LibraryIndex>("library") }
    suspend fun save(index: LibraryIndex) = io { write(index, "library") }
    private fun digest(id: String) = id.digest()
    suspend fun transcript(id: String) = io { read<Transcript>(digest(id)) }
    suspend fun save(messages: List<Message>, cursor: String, id: String) = io {
        var budget = 256 * 1024
        val recent = mutableListOf<Message>()
        var complete = true
        for (message in messages.takeLast(100).asReversed()) {
            val data = message.text.toByteArray()
            if (data.size > budget) {
                if (recent.isEmpty()) recent += message.copy(text = "…" + data.decodeToString(data.size - budget))
                complete = false
                break
            }
            recent += message
            budget -= data.size
        }
        write(Transcript(recent.asReversed(), if (complete && recent.size == messages.size) cursor else ""), digest(id))
        directory.listFiles()?.filter { it.name.length == 64 }?.sortedByDescending { it.lastModified() }
            ?.drop(16)?.forEach { it.delete() }
    }
    suspend fun forgetTranscript(id: String) = io { File(directory, digest(id)).delete() }
    suspend fun invalidate() = io { active = false; directory.deleteRecursively() }
}

class UnconfirmedFiles(core: Connection) {
    private val ticket = core.record.credentials.ticket
    private val root = File(core.store.app.noBackupFilesDir, "Unconfirmed")
    private val directory = File(root, ("pairing/" + ticket).digest())
    private val vault = core.store.vault
    private var active = true
    private fun digest(value: String) = value.digest()
    private fun legacyFile(id: String) = File(root, digest("$ticket/$id"))
    private fun variants(file: File) = listOf(file, File(file.path + ".edit"), File(file.path + ".first"))
    fun file(id: String): File {
        val old = legacyFile(id)
        val current = File(directory, old.name)
        if (active) variants(old).zip(variants(current)).forEach { (source, target) ->
            if (source.exists() && !target.exists()) {
                directory.mkdirs()
                if (!source.renameTo(target)) return old
            }
        }
        return current
    }
    fun hasPendingMessage(id: String) = variants(file(id)).any { it.exists() }
    @Synchronized fun discard() { active = false; directory.deleteRecursively() }
    // The encrypted first-prompt backup and the pending send share one pairing/session binding.
    // A successful queue receipt can then move a 20 MiB draft without decoding it on Main.
    private fun binding(file: File) = file.name.removeSuffix(".first")
    @Synchronized fun keepFirst(pending: File, first: File) {
        if (!active || first.path != pending.path + ".first") return
        java.nio.file.Files.move(pending.toPath(), first.toPath(), java.nio.file.StandardCopyOption.ATOMIC_MOVE,
            java.nio.file.StandardCopyOption.REPLACE_EXISTING)
    }
    @Synchronized fun read(file: File) = if (active) vault.readBytes(binding(file), file) else null
    @Synchronized fun write(file: File, data: ByteArray?) {
        if (!active) throw CancellationException()
        if (data == null) vault.erase(file) else vault.writeBytes(binding(file), data, file)
    }
}
