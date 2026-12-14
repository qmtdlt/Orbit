package com.qmtdlt.orbit

import kotlinx.coroutines.runBlocking
import kotlinx.serialization.encodeToString
import org.junit.Assert.*
import org.junit.Test

class MobileRecoveryTest {
    @Test fun onlyTheSameWorkspaceAndConfirmedTicketInheritLocalState() {
        val identity = PairedHost.Renewal("root", "member")
        val host = SpaceHost("host", "https://host", policy = ConnectionPolicy.automatic,
            lan = LANIdentity("pin", 443))
        val previous = host.record("old").copy(renewal = identity, policy = ConnectionPolicy.lanOnly,
            lan = host.lan?.copy(lastAddress = "192.168.1.4"), writeScope = "grant")
        assertTrue(previous.matches(host, identity))
        assertFalse(previous.matches(host.copy(removed = true), identity))
        assertFalse(previous.matches(host, identity.copy(member = "other")))
        assertFalse(previous.matches(host, identity.copy(root = "other")))
        assertFalse(previous.matches(host.copy(id = "other"), identity))
        assertFalse(previous.matches(host.copy(origin = "https://other"), identity))
        val fresh = host.record("new")
        assertNull(fresh.renewed(previous, null))
        assertNull(fresh.renewed(previous, "other".digest()))
        val next = requireNotNull(fresh.renewed(previous, "old".digest()))
        assertEquals("new", next.credentials.ticket)
        assertNull(next.renewal)
        assertEquals(previous.sshKey, next.sshKey)
        assertEquals(previous.promptKey, next.promptKey)
        assertEquals(previous.policy, next.policy)
        assertEquals(previous.lan?.lastAddress, next.lan?.lastAddress)
        assertNull(fresh.copy(lan = LANIdentity("new-pin", 443)).withRouteFrom(previous).lan?.lastAddress)
        val again = requireNotNull(host.record("third").renewed(next, "new".digest()))
        assertEquals(previous.scopeKey, again.scopeKey)
        assertNull(host.record("third").renewed(next, "old".digest()))
    }

    @Test fun changingWriteAccessKeepsHistoryButIsolatesPendingMessagesAndApprovals() {
        val host = PairedHost(Credentials("https://host", "secret"))
        val initial = host.withWriteScope("grant")
        assertEquals(host.approvalKey, initial.approvalKey)
        assertEquals(initial, initial.withWriteScope(null))
        assertEquals(initial, initial.withWriteScope("grant"))
        val read = initial.withWriteScope("read")
        val restored = read.withWriteScope("replacement")
        assertNotEquals(initial.promptKey, read.promptKey)
        assertNotEquals(initial.approvalKey, restored.approvalKey)
        assertNotEquals(initial.promptKey, initial.withWriteScope("other").promptKey)
        assertEquals(initial.scopeKey, restored.scopeKey)
    }

    @Test fun editedPromptRetainsItsSettingsAndChecksSupportedChoices() {
        val options = listOf(Option("model", "old", listOf(Option.Choice("new", "新模型"))),
            Option("mode", "read-only"), Option("reasoning_effort", "low"), Option("fast-mode", "off"))
        val queued = Writer("busy", "lease", outbox = listOf(
            QueuedMessage("a", "queue", settings = mapOf("model" to "new"))))
        val settings = queued.settingsForNextPrompt(emptyMap(), options)
        assertEquals(options.associate { it.id to it.currentValue }, settings)
        val edit = Pending("b", "hello", "queue", settings)
        val intent = PromptIntent(json.decodeFromString<Pending>(json.encodeToString(edit)))
        assertEquals(ChatSendMode.queued, intent.mode)
        assertEquals(settings, intent.settings)
        intent.validate(options)
        val switched = intent.copy(settings = intent.settings + mapOf("model" to "new", "reasoning_effort" to "high"))
        switched.validate(options)
        assertThrows(OrbitFailure::class.java) {
            switched.copy(settings = switched.settings + ("mode" to "unknown")).validate(options)
        }
        assertThrows(OrbitFailure::class.java) { intent.validate(options.drop(1)) }
    }

    @Test fun omittedQueueRequiresTheExactLeaseAndVersion() {
        val old = Writer("busy", "lease", outboxVersion = "v", receipts = mapOf("sent" to "message"),
            outbox = listOf(QueuedMessage("queued", "queue", failed = true)))
        val omitted = Writer("busy", "lease", outboxVersion = "v")
        val fresh = omitted.reusingQueue(old)
        assertTrue(fresh.hasAccepted("queued"))
        assertTrue(fresh.hasAccepted("sent"))
        assertFalse(fresh.hasAccepted("other"))
        assertEquals(old, fresh)
        assertTrue(omitted.copy(outboxVersion = "v2").reusingQueue(old).outbox.isEmpty())
        assertTrue(omitted.copy(lease = "different").reusingQueue(old).outbox.isEmpty())
        assertTrue(omitted.copy(receipts = emptyMap()).reusingQueue(old).outbox.isEmpty())
        val disk = old.copy(state = "available", lease = null)
        assertEquals(disk, Writer("available", outboxVersion = "v").reusingQueue(disk))
        assertTrue(Writer("occupied", outboxVersion = "v").reusingQueue(disk).outbox.isEmpty())
    }

    @Test fun historyLimitPreservesTheCursorAndPollsOnlyWriterAfterwards() = runBlocking {
        val reader = SessionUpdates()
        val calls = mutableListOf<String>()
        repeat(2) {
            val batch = reader.read("cursor", null) { path, body ->
                calls += path
                if (path == "updates") throw OrbitFailure("limit", 413, "history_limit")
                assertNull(body)
                json.encodeToString(Writer("available")).toByteArray()
            }
            assertEquals("cursor", batch.cursor)
            assertFalse(batch.reset)
            assertEquals("available", batch.writer.state)
        }
        assertEquals(listOf("updates", "writer", "writer"), calls)
    }

    @Test fun oldCoreRejectingQueueVersionGetsOnlyOneCursorRetry() = runBlocking {
        var calls = 0
        val expected = Batch(true, "next", writer = Writer("ready", "lease"), truncated = true)
        val result = SessionUpdates().read("previous", "version") { path, body ->
            assertEquals("updates", path)
            calls++
            if (calls == 1) {
                assertEquals(fields("cursor" to "previous", "outboxVersion" to "version"), body)
                throw OrbitFailure("unknown field", 400)
            }
            assertEquals(fields("cursor" to "previous"), body)
            json.encodeToString(expected).toByteArray()
        }
        assertEquals(2, calls)
        assertEquals(expected, result)
    }

    @Test fun onlyMissingProvidersRetainTheirCachedRows() {
        val codex = Project("c", "Codex", "/c")
        val agy = Project("agy-a", "Antigravity", "/a")
        val hidden = agy.copy(id = "agy-hidden")
        val old = LibraryIndex(listOf(codex, agy), listOf(Conversation("c", "C"), Conversation("agy-a", "A")),
            removedProjects = listOf(hidden))
        val partial = LibraryIndex(unavailableAgents = listOf("Antigravity")).mergingUnavailable(old)
        assertEquals(listOf(agy), partial.projects)
        assertEquals(listOf(hidden), partial.removedProjects)
        assertEquals(listOf("agy-a"), partial.sessions.map { it.id })
        val explicit = LibraryIndex(removedProjects = listOf(agy), unavailableAgents = listOf("Antigravity"))
        assertTrue(explicit.mergingUnavailable(old).projects.isEmpty())
        assertEquals(LibraryIndex(), LibraryIndex().mergingUnavailable(partial))
    }
}
