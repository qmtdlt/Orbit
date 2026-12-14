package com.qmtdlt.orbit

import org.junit.Assert.*
import org.junit.Test
import java.io.IOException
import java.net.ConnectException
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import javax.net.ssl.SSLHandshakeException
import javax.net.ssl.SSLPeerUnverifiedException

class ConnectionDiagnosticsTest {
    private val lan = OrbitEndpoint("https://192.168.1.3:47823", key = "a".repeat(64))
    private val remote = OrbitEndpoint("https://orbit.example:8443")

    @Test fun onlyAutomaticCanRetryViaTailscaleAfterSelectionOrLanFailure() {
        for (policy in listOf(ConnectionPolicy.lanOnly, ConnectionPolicy.tailscaleOnly)) {
            for (last in listOf(null, lan, remote)) assertFalse(shouldRetryInvitationViaTailscale(policy, last))
        }
        assertTrue(shouldRetryInvitationViaTailscale(ConnectionPolicy.automatic, null))
        assertTrue(shouldRetryInvitationViaTailscale(ConnectionPolicy.automatic, lan))
        assertFalse(shouldRetryInvitationViaTailscale(ConnectionPolicy.automatic, remote))
    }

    @Test fun issuesDescribeTheFailureWithoutExposingRawDetails() {
        val secrets = listOf("private.example", "mock-ticket-123", "mock-invite-456")
        val detail = "https://${secrets[0]}/#pair=${secrets[1]} orbit://workspace/invite#${secrets[2]}"
        fun checkIssue(error: Throwable, vararg expected: String) {
            val issue = connectionIssue(error)
            assertTrue(issue.isNotBlank())
            assertTrue(expected.isEmpty() || expected.any { issue.contains(it) })
            assertFalse(secrets.any { issue.contains(it) })
        }
        checkIssue(UnknownHostException(detail), "域名")
        checkIssue(ConnectException(detail), "连接")
        checkIssue(SocketTimeoutException(detail), "超时")
        checkIssue(SSLPeerUnverifiedException(detail), "证书")
        checkIssue(SSLHandshakeException(detail), "TLS", "证书")
        checkIssue(IOException(OrbitFailure(detail, 503)), "503")
        checkIssue(IOException(detail))
        checkIssue(IllegalStateException(detail))
    }
}
