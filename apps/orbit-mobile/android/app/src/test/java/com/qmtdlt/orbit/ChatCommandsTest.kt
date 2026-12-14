package com.qmtdlt.orbit

import org.junit.Assert.*
import org.junit.Test

class ChatCommandsTest {
    @Test fun menuFiltersByCompleteCommandNameAndAdvertisedList() {
        val offered = listOf("goal", "compact", "btw", "logout", "plan")
        assertEquals(listOf("compact", "btw", "goal", "plan"), SlashInput.matching("/", offered))
        assertEquals(listOf("btw"), SlashInput.matching(" /B", offered))
        assertEquals(listOf("btw"), SlashInput.matching("/ b", offered))
        assertTrue(SlashInput.matching("/", emptyList()).isEmpty())
        for (draft in listOf("/plan ", "/goal build", "/status", "see /", "/btw/file", "/\$skill"))
            assertTrue(SlashInput.matching(draft, offered).isEmpty())
        for (text in listOf("讲讲 /btw", "/btw/folder", "/btw2", "/plan.md", "/\$plan", "\$btw"))
            assertNull(SlashInput.parse(text))
    }

    @Test fun sideQuestionsAndGoalControlsMustBypassTheQueue() {
        fun input(text: String) = requireNotNull(SlashInput.parse(text))
        assertEquals("解释协议", input(" /BTW\n 解释协议 ").argument)
        assertEquals(SlashInput("btw", "解释协议"), input("/  btw 解释协议"))
        for (text in listOf("/btw", "/btw 解释协议", "/goal", "/goal PAUSE", "/goal resume", "/goal clear"))
            assertTrue(input(text).separate)
        for (text in listOf("/plan", "/plan 添加方案", "/goal clear cache", "/compact", "/status", "/review"))
            assertFalse(input(text).separate)
    }

    @Test fun providerArgumentsAndAttachmentsFollowTheCoreContract() {
        fun input(text: String) = requireNotNull(SlashInput.parse(text))
        assertNull(input("/compact 继续整理").invalidReason(true, false))
        assertNotNull(input("/compact 继续整理").invalidReason(false, false))
        assertNotNull(input("/status 参数").invalidReason(false, false))
        assertNull(input("/plan 方案").invalidReason(false, true))
        for (text in listOf("/btw", "/goal 完成", "/plan", "/review", "/status", "/compact"))
            assertNotNull(input(text).invalidReason(false, true))
        val longGoal = input("/goal " + "字".repeat(4001))
        assertNotNull(longGoal.invalidReason(false, false))
        assertNull(longGoal.invalidReason(true, false))
    }

    @Test fun clearingGoalDoesNotResurrectItFromThePreviousFrame() {
        val old = Live(1, "idle", commands = listOf("goal"), goal = Live.Goal("清理", "active"))
        val update = json.decodeFromString<Live>("""{"version":2,"phase":"idle","commands":[]}""")
        val latest = update.merging(old)
        assertNull(latest.goal)
        assertEquals(emptyList<String>(), latest.commands)
    }

    @Test fun onlyReadOnlySideRequestsMayRetryAfterNetworkLoss() {
        val path = "v1/sessions/abc/side"
        assertNotNull(OrbitHTTP.readTimeout(path, fields("action" to "read")))
        for (action in listOf("ask", "cancel", "clear"))
            assertNull(OrbitHTTP.readTimeout(path, fields("action" to action)))
    }
}
