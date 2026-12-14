package com.qmtdlt.orbit

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject

// One reader per open chat or activity watch. A history error must not clear the
// transcript, advance its cursor or keep asking Core to rebuild the same history.
internal class SessionUpdates(var historyLimited: Boolean = false) {
    suspend fun read(core: Connection, base: String, cursor: String, version: String?) =
        read(cursor, version) { path, body -> core.fetch(base + path, body).data }

    suspend fun read(cursor: String, version: String?, fetch: suspend (String, JsonObject?) -> ByteArray): Batch {
        if (!historyLimited) {
            try {
                val bytes = try {
                    fetch("updates", fields("cursor" to cursor, "outboxVersion" to version))
                } catch (e: OrbitFailure) {
                    // A host downgraded between polls can reject unknown request fields.
                    if (version == null || e.status != 400) throw e
                    fetch("updates", fields("cursor" to cursor))
                }
                return withContext(Dispatchers.Default) { json.decodeFromString<Batch>(bytes.decodeToString()) }
            } catch (e: OrbitFailure) {
                if (e.status != 413 || e.code != "history_limit") throw e
                historyLimited = true
            }
        }
        val bytes = fetch("writer", null)
        val status = withContext(Dispatchers.Default) { json.decodeFromString<Writer>(bytes.decodeToString()) }
        return Batch(reset = false, cursor = cursor, writer = status)
    }
}
