package com.qmtdlt.orbit

import kotlinx.serialization.json.jsonObject
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant

class HistoryAndSpeechTest {
    @Test fun deviceCardSlotsFollowTheCurrentList() {
        val ids = listOf("mac", "linux", "win")
        val mac = listOf("mac")
        assertEquals(listOf("linux", "mac", "win"), DeviceCardDestination.before.moving(mac, ids, "win"))
        assertEquals(listOf("linux", "win", "mac"), DeviceCardDestination.slot.moving(mac, ids, "win"))
        assertEquals(ids, DeviceCardDestination.end.moving(listOf("mac", "missing"), ids))
        assertEquals(ids, DeviceCardDestination.slot.moving(mac, ids, "missing"))
    }

    @Test fun visitsAndPinsKeepTheirOwnOrderAcrossComputers() {
        val mac = VisitID("mac", "same")
        val linux = VisitID("linux", "same")
        val win = VisitID("win", "other")
        val order = VisitOrder().open(mac).open(linux).setPinned(true, mac).open(win)
        assertEquals(listOf(win, linux, mac), order.ids)
        assertEquals(listOf(mac, win, linux), order.ordered(order.ids, order.pins) { it })
        assertEquals(listOf(win, linux), order.forget("mac").ids)
        assertTrue(order.forget("mac").pins.isEmpty())
    }

    @Test fun shortcutsDeduplicateByAgentAndNameWhilePreservingPins() {
        val a = VisitID("mac", "1")
        val b = VisitID("linux", "2")
        val c = VisitID("linux", "agy-3")
        val d = VisitID("win", "4")
        val order = VisitOrder().open(b).setPinned(true, a)
        val rows = order.shortcuts(listOf(a, b, c, d), 2, { Instant.EPOCH }, { it },
            { if (it == c) ProjectAgent.antigravity else ProjectAgent.codex },
            { when (it) { b -> " orbit "; d -> "其他"; else -> "Orbit" } })
        assertEquals(listOf(a, c, d), rows)
    }

    @Test fun narrationCoalescesHistoryAndNewText() {
        val speech = ReplyNarration()
        val first = Message("a", "assistant", "第一句。")
        speech.observe(listOf(Message("old", "assistant", "历史")), baseline = true)
        speech.observe(listOf(Message("q", "user", "提问"), first))
        assertEquals(first, speech.pop())
        speech.observe(listOf(first.copy(text = "第一句。第二句。")))
        speech.observe(listOf(first, Message("tool-image/x", "assistant", "截图")), baseline = true)
        assertEquals("第二句。", speech.pop()?.text)
        assertNull(speech.pop())
    }

    @Test fun speechReadsRenderedMarkdown() {
        assertEquals("进展\n已完成第一项。\n查看报告。",
            ReplyReader.spokenText("# 进展\n\n- **已完成**第一项。\n- 查看[报告](https://example.org/report)。"))
    }

    @Test fun chunksKeepJoinedEmojiAndBoundTheFirstRequest() {
        val sentence = "你好👨‍👩‍👦".repeat(135) + "。"
        val text = sentence + sentence + "A".repeat(1350)
        val pieces = ReplyReader.chunks(text)
        assertEquals(sentence, pieces.first())
        assertEquals(text, pieces.joinToString(""))
        val long = "第一句。" + "👨‍👩‍👦".repeat(250) + "结束。"
        val clips = ReplyReader.chunks(long, openAI = true)
        assertEquals("第一句。", clips.first())
        assertTrue(clips.all { it.codePointCount(0, it.length) <= 512 && !it.endsWith("\u200d") })
        assertEquals(long, clips.joinToString(""))
        assertTrue(ReplyReader.chunks(" \n ").isEmpty())
    }

    @Test fun existingSpeechSettingsRetainTheProviderAndVoice() {
        val old = json.parseToJsonElement("""{"microsoft":true,"region":"eastasia","key":"fixture"}""").jsonObject
        val settings = SpeechPreferences.decode(old)
        assertEquals(SpeechPreferences.Provider.microsoft, settings.provider)
        assertEquals("marin", settings.openAIVoice)
        assertEquals("fixture", settings.key)
        assertEquals(SpeechVoice.xiaoxiao, settings.voice)
        assertEquals(settings, SpeechPreferences.decode(settings.wire().jsonObject))
    }

    @Test fun regionCannotChangeTheCredentialDestination() {
        val settings = SpeechPreferences(region = "chinaeast2", key = "fixture")
        assertEquals("https://chinaeast2.tts.speech.azure.cn/cognitiveservices", settings.endpoint())
        for (region in listOf("a.example", "test/other", "user@test", "a b", "x#example", "https://example.org"))
            assertThrows(OrbitFailure::class.java) { settings.copy(region = region).endpoint() }
    }
}
