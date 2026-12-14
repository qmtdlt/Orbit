package com.qmtdlt.orbit

import kotlinx.serialization.json.jsonObject
import org.junit.Assert.*
import org.junit.Test

class ClipboardSettingsTest {
    @Test fun autoShareRequiresOptInEvenForAnExistingWorkspace() {
        val old = json.parseToJsonElement("""{"allowed":{"phone":{"policy":"automatic"}}}""").jsonObject
        val settings = ClipSettings.decode(old) { null }
        assertFalse(settings.autoShare)
        assertTrue("phone" in settings.allowed)
        val enabled = settings.copy(autoShare = true)
        assertEquals(enabled, ClipSettings.decode(enabled.wire().jsonObject) { null })
        assertEquals(settings, enabled.copy(autoShare = false))
    }

    @Test fun directCopyFiltersCredentials() {
        assertNull(ClipContent.fromText("请加入 orbit://invite"))
        assertNull(ClipContent.fromText("https://example.org/#pair=token"))
        assertEquals("text", ClipContent.fromText("普通回复")?.kind)
    }

    @Test fun discoveryAcceptsOnlyTheExpectedInstanceAndConflictSuffixes() {
        val base = "oc-0123456789abcdef"
        assertEquals(base, clipInstanceBase(base.uppercase()))
        assertEquals(base, clipInstanceBase("$base (2)"))
        assertEquals(base, clipInstanceBase("$base-3"))
        assertNull(clipInstanceBase("$base-extra"))
        assertNull(clipInstanceBase("oc-0123"))
    }

    @Test fun resumingDoesNotRedateAnOlderSystemCopy() {
        val android = ClipOffer("android", uuid(), clipPublishTime(100L, 90L, 300L), "text", "", 3)
        val windows = ClipOffer("windows", uuid(), 200L, "text", "", 3)
        assertFalse(android.newerThan(windows))
        assertTrue(windows.newerThan(android))
        assertEquals(300L, clipPublishTime(null, 200L, 300L))
        assertEquals(100L, clipPublishTime(100L, 200L, 300L))
        assertEquals(301L, clipPublishTime(300L, 300L, 300L))
    }

    @Test fun malformedOfferIsIgnoredAndNextCopyStillWorks() {
        val copy = ClipMessage("offer", uuid(), 10, "text", "", 3)
        assertNull(copy.copy(at = Long.MAX_VALUE).offerFrom("windows"))
        assertNull(copy.copy(kind = "file", name = "../path").offerFrom("windows"))
        assertNull(copy.copy(kind = "clear").offerFrom("windows"))
        assertNull(copy.copy(size = -1).offerFrom("windows"))
        assertNull(copy.copy(id = "invalid").offerFrom("windows"))
        val accepted = requireNotNull(copy.offerFrom("windows"))
        assertEquals("windows", accepted.source)
        assertEquals(copy, accepted.packet())
        assertFalse(accepted.copy(at = 11).newerThan(accepted))
        assertTrue(accepted.copy(id = uuid(), at = 11).newerThan(accepted))
    }

    @Test fun inheritedPolicyIsCopiedOnlyOnce() {
        val old = json.parseToJsonElement("""{
            "tablet": {"policy":"automatic","computer":"host","lan":"192.168.1.2","tail":"100.64.0.8"},
            "phone": {"policy":"lanOnly","lan":"192.168.1.3"}
        }""").jsonObject
        val settings = ClipSettings.decode(old) { if (it == "host") ConnectionPolicy.tailscaleOnly else null }
        assertFalse(settings.autoShare)
        assertEquals(ClipRoute(ConnectionPolicy.tailscaleOnly, "192.168.1.2", "100.64.0.8"), settings.allowed["tablet"])
        assertEquals(ClipRoute(ConnectionPolicy.lanOnly, "192.168.1.3"), settings.allowed["phone"])
        val saved = settings.wire().jsonObject
        assertFalse(saved.toString().contains("computer"))
        assertEquals(settings, ClipSettings.decode(saved) { error("Unexpected host lookup") })
    }

    @Test fun missingPairingKeepsAddressesWithoutGrantingAccess() {
        val old = json.parseToJsonElement("""{"phone":{"computer":"gone","tail":"100.64.0.8"}}""").jsonObject
        val settings = ClipSettings.decode(old) { null }
        assertTrue(settings.allowed.isEmpty())
        assertEquals(ClipRoute(tail = "100.64.0.8"), settings.paused["phone"])
        assertEquals(settings, ClipSettings.decode(settings.wire().jsonObject) { ConnectionPolicy.automatic })
    }

    @Test fun onlyAutomaticAllowsBothNetworks() {
        assertTrue(ClipRoute().permits(true))
        assertTrue(ClipRoute().permits(false))
        assertFalse(ClipRoute(ConnectionPolicy.tailscaleOnly).permits(true))
        assertFalse(ClipRoute(ConnectionPolicy.lanOnly).permits(false))
    }
}
