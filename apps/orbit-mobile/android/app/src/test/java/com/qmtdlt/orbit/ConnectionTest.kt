package com.qmtdlt.orbit

import kotlinx.serialization.encodeToString
import org.bouncycastle.crypto.params.Ed25519PrivateKeyParameters
import org.bouncycastle.crypto.params.X25519PrivateKeyParameters
import org.junit.Assert.*
import org.junit.Test
import java.security.SecureRandom

class ConnectionTest {
    private val origin = "https://orbit.example:8443"
    private val lan = LANIdentity("a".repeat(64), 47823, listOf("192.168.1.3"))

    @Test fun fixedPoliciesNeverUseTheOtherPath() {
        val onlyLAN = ConnectionPolicy.lanOnly.plan(origin, lan) { true }
        assertNull(onlyLAN.remote)
        assertEquals(lan, onlyLAN.lan)
        assertThrows(OrbitFailure::class.java) { ConnectionPolicy.lanOnly.plan(origin, lan) { false } }
        assertThrows(OrbitFailure::class.java) { ConnectionPolicy.lanOnly.plan(origin, null) { true } }
        val remote = ConnectionPolicy.tailscaleOnly.plan(origin, lan) { error("应跳过局域网探测") }
        assertNull(remote.lan)
        assertEquals(origin, remote.remote?.url)
        assertNull(ConnectionPolicy.automatic.plan(origin, lan) { false }.lan)
        val both = ConnectionPolicy.automatic.plan(origin, lan) { true }
        assertEquals(lan, both.lan)
        assertNotNull(both.remote)
    }

    @Test fun pairingAndAddressHintsUseTheTrustedIdentity() {
        assertEquals(origin, Invitation("  $origin/#pair=abc_D-45 ").origin)
        listOf("http://orbit.example/#pair=abc", "$origin/#pair=", "$origin/a#pair=abc",
            "https://user@orbit.example/#pair=abc", "$origin/?pair=abc").forEach {
            assertThrows(OrbitFailure::class.java) { Invitation(it) }
        }
        val previous = lan.copy(lastAddress = "192.168.1.9")
        val info = mapOf("lanKey" to lan.key, "lanPort" to "47823", "lanAddresses" to "192.168.1.3,192.168.1.9")
        assertEquals(listOf("192.168.1.9", "192.168.1.3"), LANIdentity.from(info, previous)?.candidates)
        assertNull(LANIdentity.from(info + ("lanKey" to "b".repeat(64)), previous)?.lastAddress)
        assertNull(LANIdentity.from(info + ("lanKey" to "short")))
        assertNull(LANIdentity.from(info + ("lanPort" to "65536")))
    }

    @Test fun refreshCannotReplayWrites() {
        val sessions = "v1/projects/folder/sessions"
        assertNotNull(OrbitHTTP.readTimeout(sessions, null))
        assertNull(OrbitHTTP.readTimeout(sessions, fields("requestId" to "create")))
        for (action in listOf("takeover", "prompts", "stop", "permission", "outbox", "config", "release", "unknown"))
            assertNull(OrbitHTTP.readTimeout("v1/sessions/thread/$action", fields()))
        for (path in listOf("pair/request", "v1/projects", "v1/projects/folder/remove", "v1/speech", "v1/workspace"))
            assertNull(OrbitHTTP.readTimeout(path, fields()))
        assertEquals("v1/sessions/{id}/images/{image}", OrbitHTTP.route("v1/sessions/session123/images/image456"))
    }

    @Test fun reconnectKeepsTheHistoryCursorAndForcesALiveSnapshot() {
        val body = fields("after" to 23, "lease" to "current", "offset" to 42, "epoch" to 12, "activityVersion" to 9)
        val live = "v1/sessions/id/live"
        assertEquals(body + fields("after" to 0), OrbitHTTP.retryBody(live, body))
        assertTrue(OrbitHTTP.readTimeout(live, body)!! > 20_000)
        val path = "v1/sessions/id/updates"
        val update = fields("cursor" to "resume")
        assertEquals(update, OrbitHTTP.retryBody(path, update))
        assertTrue(OrbitHTTP.readTimeout(path, update)!! < OrbitHTTP.readTimeout(path, fields("cursor" to ""))!!)
    }

    @Test fun commandScheduling() {
        assertTrue(ChatSendMode.requiresIdle(" /status"))
        assertTrue(ChatSendMode.requiresIdle("/future-command argument"))
        assertFalse(ChatSendMode.requiresIdle("/\$skill argument"))
        assertFalse(ChatSendMode.requiresIdle("/Users/example/notes"))
        assertEquals(ChatSendMode.queued, ChatSendMode.immediate.alternate)
    }

    @Test fun workspaceDeviceIconsPreferPlatformOverLegacyNames() {
        assertEquals(WorkspaceDevice.Linux, WorkspaceDevice.computer("linux", "Win"))
        assertEquals(WorkspaceDevice.Mac, WorkspaceDevice.computer("darwin", "电脑"))
        assertEquals(WorkspaceDevice.AndroidTablet, WorkspaceDevice.client("androidTablet", "iPad"))
        assertEquals(WorkspaceDevice.Windows, WorkspaceDevice.client(null, "Orbit · Windows"))
        assertEquals(WorkspaceDevice.Android, WorkspaceDevice.client(null, "DT1901A"))
        assertEquals(WorkspaceDevice.IPhone, WorkspaceDevice.client(null, "我的 iPhone"))
        assertEquals(WorkspaceDevice.Client, WorkspaceDevice.client("future", "Machine"))
        assertEquals(WorkspaceDevice.Computer, WorkspaceDevice.computer(null, "电脑"))
    }

    @Test fun workspaceNameSurvivesDelayedReplies() {
        val host = SpaceHost("pc", origin, name = "电脑", policy = ConnectionPolicy.automatic)
        val local = WorkspaceName("pc", 0, "旧名称", "Linux")
        val remote = WorkspaceName("pc", 1, "Ubuntu")
        assertEquals("Linux", local.receiving(remote, "Ubuntu").title(host))
        assertEquals(remote, local.receiving(remote, "Linux"))
        assertEquals("电脑", remote.copy(nickname = "").title(host))
    }

    @Test fun permissionsKeepIndividualOverrides() {
        val member = SpaceMember("client", "手机", true, mapOf("pc" to HostAccess.read, "linux" to HostAccess.deny))
        assertEquals(HostAccess.prompt, member.effective("new"))
        assertEquals(HostAccess.read, member.effective("pc"))
        assertEquals(HostAccess.deny, member.copy(prompt = false).effective("linux"))
    }

    @Test fun ownerInvitationIsBoundToItsURL() {
        val root = Ed25519PrivateKeyParameters(SecureRandom()).generatePublicKey().encoded.base64()
        val offer = SpaceInvite(root, SpaceHost("pc", origin, policy = ConnectionPolicy.tailscaleOnly, lan = lan), true)
        val link = offer.url()
        val decoded = SpaceInvite.parse(link)
        assertNull(decoded.lan)
        assertEquals(root, decoded.root)
        val join = JoinLink(root, X25519PrivateKeyParameters(SecureRandom()).generatePublicKey().encoded.base64(), "手机", decoded.expires)
        val packet = decoded.seal(join, SpaceInvite.id(link))
        assertEquals(join, offer.open(packet, SpaceInvite.id(link)))
        assertThrows(Exception::class.java) { offer.open(packet, SpaceInvite.id(link + "a")) }
        assertThrows(OrbitFailure::class.java) { SpaceInvite.parse(JoinLink.request + "bad") }
    }

    @Test fun encryptedReplyRequiresTheRecipientAndCorrectSigner() {
        val random = SecureRandom()
        val signer = Ed25519PrivateKeyParameters(random)
        val receiver = X25519PrivateKeyParameters(random)
        val sender = X25519PrivateKeyParameters(random)
        val root = signer.generatePublicKey().encoded.base64()
        val client = Ed25519PrivateKeyParameters(random).generatePublicKey().encoded.base64()
        val request = JoinLink(client, receiver.generatePublicKey().encoded.base64(), "Android", epochNow() + 120,
            deviceKind = "android")
        fun link(r: JoinLink) = JoinLink.request + JoinLink.encode(json.encodeToString(r).toByteArray())
        assertEquals(request, JoinLink.parse("  " + link(request) + "\n"))
        assertThrows(OrbitFailure::class.java) { JoinLink.parse(link(request.copy(expires = 0))) }
        val roster = SpaceRoster(root, 1, emptyList(),
            listOf(SpaceMember(client, request.name, false, deviceKind = request.deviceKind)), ownerDeviceKind = "iphone")
        val signed = SignedRoster.signed(roster, signer.encoded.base64())
        val packet = request.seal(signed, request.secret(sender, request.transport.unbase64()), sender.generatePublicKey().encoded)
        val received = request.open(packet, receiver)
        assertEquals(roster, received.verified(root))
        assertThrows(OrbitFailure::class.java) { received.verified(client) }
        assertThrows(Exception::class.java) { request.open(packet, X25519PrivateKeyParameters(random)) }
        packet[packet.lastIndex] = (packet.last().toInt() xor 1).toByte()
        assertThrows(Exception::class.java) { request.open(packet, receiver) }
    }
}
