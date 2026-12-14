package com.qmtdlt.orbit

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material.icons.sharp.Window
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import coil.decode.SvgDecoder
import coil.request.ImageRequest

internal enum class WorkspaceDevice(val kind: String?, val title: String) {
    Mac("mac", "Mac"), Windows("windows", "Windows"), Linux("linux", "Linux"),
    IPhone("iphone", "iPhone"), IPad("ipad", "iPad"),
    Android("android", "Android 手机"), AndroidTablet("androidTablet", "Android 平板"),
    Computer(null, "电脑"), Client(null, "客户端");

    companion object {
        fun reported(kind: String?) = kind?.let { value -> entries.find { it.kind == value } }

        private val macName = Regex("(?<![a-z])i?mac(?:os|book(?:air|pro)?|mini|pro|studio)?(?![a-z])")
        private val windowsName = Regex("(?<![a-z])win(?:dows)?(?![a-z])")

        fun computer(os: String?, name: String): WorkspaceDevice {
            when (os?.trim()?.lowercase()) {
                "darwin", "macos", "mac" -> return Mac
                "windows", "win", "win32" -> return Windows
                "linux", "ubuntu" -> return Linux
                null, "" -> Unit
                else -> return Computer
            }
            val lower = name.lowercase()
            return when {
                macName.containsMatchIn(lower) -> Mac
                windowsName.containsMatchIn(lower) -> Windows
                "linux" in lower || "ubuntu" in lower -> Linux
                else -> Computer
            }
        }

        fun client(kind: String?, name: String = ""): WorkspaceDevice {
            reported(kind)?.let { return it }
            // Older rosters contain only the editable display name.
            val lower = name.trim().lowercase()
            return when {
                "iphone" in lower -> IPhone
                "ipad" in lower -> IPad
                "android" in lower || "安卓" in lower ->
                    if ("tablet" in lower || "平板" in lower) AndroidTablet else Android
                lower == "dt1901a" || lower == "dt1902a" -> Android
                else -> computer(null, lower).takeUnless { it == Computer } ?: Client
            }
        }
    }
}

@Composable private fun DeviceMark(file: String, size: Int, tint: Color? = null) {
    val context = LocalContext.current
    val request = remember(file, context) {
        ImageRequest.Builder(context).data("file:///android_asset/$file.svg").decoderFactory(SvgDecoder.Factory()).build()
    }
    AsyncImage(request, null, Modifier.size(size.dp), colorFilter = tint?.let { ColorFilter.tint(it) })
}

@Composable internal fun WorkspaceDeviceIcon(device: WorkspaceDevice, owner: Boolean = false) {
    // Match FormRow's 20 dp icon column while allowing room for the key badge.
    Box(Modifier.size(20.dp).requiredSize(24.dp).semantics { contentDescription = device.title },
        contentAlignment = Alignment.Center) {
        when (device) {
            WorkspaceDevice.Mac -> DeviceMark("apple-mark", 22, Ink)
            WorkspaceDevice.Windows -> Glyph(Icons.Sharp.Window, size = 24, color = Color(0xff0879e8))
            WorkspaceDevice.Linux -> DeviceMark("linux", 21)
            WorkspaceDevice.IPhone -> Glyph(Icons.Rounded.PhoneIphone, size = 23)
            WorkspaceDevice.IPad -> Icon(Icons.Rounded.TabletMac, null, Modifier.size(24.dp).rotate(90f), tint = Ink)
            WorkspaceDevice.Android -> DeviceMark("android-mark", 23)
            WorkspaceDevice.AndroidTablet -> Box(Modifier.size(22.dp, 17.dp)
                .border(1.5.dp, Ink, RoundedCornerShape(3.dp)), contentAlignment = Alignment.Center) {
                DeviceMark("android-mark", 14)
            }
            WorkspaceDevice.Computer -> Glyph(Icons.Rounded.DesktopWindows, size = 22)
            WorkspaceDevice.Client -> Glyph(Icons.Rounded.Devices, size = 22)
        }
        if (owner) Icon(Icons.Rounded.Key, null, Modifier.align(Alignment.BottomEnd).offset(3.dp, 3.dp)
            .size(14.dp).background(Panel, CircleShape).padding(1.dp).rotate(-45f), tint = Ink)
    }
}
