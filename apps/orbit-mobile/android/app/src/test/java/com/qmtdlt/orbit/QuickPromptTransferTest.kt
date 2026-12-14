package com.qmtdlt.orbit

import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.*
import org.junit.Test

class QuickPromptTransferTest {
    private val host = SpaceHost("mac", "https://computer", policy = ConnectionPolicy.automatic)
    private val roster = SpaceRoster("owner", 1, listOf(host), listOf(
        SpaceMember("phone", "iPhone", true), SpaceMember("tablet", "平板", false)
    ), ownerDeviceKind = "mac")

    @Test fun includesOwnerAndOtherClientsButExcludesSelf() {
        assertEquals(listOf("owner", "phone"), roster.promptPeers("tablet").map { it.key })
        assertEquals(listOf("phone", "tablet"), roster.promptPeers("owner").map { it.key })
        assertTrue(roster.promptPeers("removed").isEmpty())
    }

    @Test fun exchangeRequiresTheSameWorkspaceAndAnAuthorizedCommonComputer() {
        val exchange = PromptExchange("owner", "tablet", "phone", "request")
        assertTrue(exchange.permits(roster, "mac"))
        assertTrue(exchange.copy(peer = "owner").permits(roster, "mac"))
        assertFalse(exchange.copy(peer = "tablet").permits(roster, "mac"))
        assertFalse(exchange.permits(roster.copy(root = "other"), "mac"))
        assertFalse(exchange.permits(roster.copy(hosts = listOf(host.copy(removed = true))), "mac"))
        assertFalse(exchange.permits(roster.copy(clients = roster.clients.take(1)), "mac"))
        assertFalse(exchange.permits(roster.copy(clients = roster.clients.drop(1)), "mac"))
        for (client in roster.clients) {
            val clients = roster.clients - client + client.copy(access = mapOf("mac" to HostAccess.deny))
            assertFalse(exchange.permits(roster.copy(clients = clients), "mac"))
        }
    }

    @Test fun transfersOnlyTitlesAndBodiesAndKeepsOrderWithFreshIds() {
        val items = listOf(SharedPrompt("同名", " 第一段\n下一段 "), SharedPrompt("同名", "第二段"))
        assertEquals(setOf("title", "text"), items.wire().jsonArray.first().jsonObject.keys)
        val imported = items.localPrompts()
        assertEquals(items, imported.map { SharedPrompt(it.title, it.text) })
        assertNotEquals(imported[0].id, imported[1].id)
        assertNotEquals(imported[0].id, items.localPrompts()[0].id)
    }

    @Test fun emptyOrInvalidListsNeverBecomeAnImport() {
        assertTrue(emptyList<SharedPrompt>().validated().isEmpty())
        assertThrows(OrbitFailure::class.java) { emptyList<SharedPrompt>().localPrompts() }
        assertThrows(OrbitFailure::class.java) { listOf(SharedPrompt(" ", "正文")).localPrompts() }
        assertThrows(OrbitFailure::class.java) { listOf(SharedPrompt("标题", "\n")).localPrompts() }
        assertThrows(OrbitFailure::class.java) { List(1001) { SharedPrompt("a", "b") }.localPrompts() }
        val full = SharedPrompt("中", "a".repeat(512 * 1024 - 3))
        assertEquals(full, listOf(full).validated().single())
        assertThrows(OrbitFailure::class.java) { listOf(full.copy(title = "中a")).localPrompts() }
    }
}
