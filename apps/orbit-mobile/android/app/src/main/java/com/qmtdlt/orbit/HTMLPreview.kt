@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class, androidx.compose.material3.ExperimentalMaterial3Api::class)

package com.qmtdlt.orbit

import android.net.Uri
import android.webkit.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.*
import androidx.compose.ui.viewinterop.AndroidView
import java.io.ByteArrayInputStream
import kotlinx.coroutines.*

fun localReplyPath(raw: String): String? {
    val input = raw.trim().removeSurrounding("<", ">").replace('\\', '/')
    val uri = Uri.parse(input)
    val scheme = uri.scheme?.lowercase()
    var path = uri.path?.replace('\\', '/') ?: return null
    if (scheme?.length == 1 && path.startsWith('/')) path = uri.scheme + ":" + path
    else if (scheme != null && scheme != "file") return null
    if ((!uri.host.isNullOrEmpty() && !(scheme == "file" && uri.host == "localhost")) || path.startsWith("//")) return null
    if (Regex("^/[A-Za-z]:/").containsMatchIn(path)) path = path.drop(1)
    return path.replace(Regex(""":\d+(?::\d+)?$"""), "")
}
data class ProjectHTML(val path: String) {
    val name get() = path.substringAfterLast('/')
    val previewURL get() = Uri.Builder().scheme("orbit-project-html").authority("preview").appendQueryParameter("path", path).build().toString()
    companion object {
        fun fromPreviewURL(value: String): ProjectHTML? {
            val uri = Uri.parse(value)
            if (uri.scheme != "orbit-project-html" || uri.authority != "preview") return null
            val path = uri.getQueryParameter("path") ?: return null
            if (path.substringAfterLast('.').lowercase() !in listOf("html", "htm") || path.startsWith("//")) return null
            return ProjectHTML(path)
        }
        fun from(link: String) = localReplyPath(link)?.takeIf { it.substringAfterLast('.').lowercase() in listOf("html", "htm") }?.let(::ProjectHTML)
    }
}
private const val offlinePolicy = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; media-src data: blob:; font-src data:; base-uri 'none'; form-action 'none'; connect-src 'none'; frame-src 'none'"
private class HTMLDocument(val bytes: ByteArray) {
    val url = "https://${uuid()}.orbit-preview.invalid/index.html"
    fun makeCoordinator() = object : WebViewClient() {
        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = webView(request)
        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse {
            return if (!webView(request)) WebResourceResponse("text/html", "UTF-8", 200, "OK",
                mapOf("Content-Security-Policy" to offlinePolicy, "Cache-Control" to "no-store"), ByteArrayInputStream(bytes))
            else WebResourceResponse("text/plain", "UTF-8", 403, "Forbidden", emptyMap(), ByteArrayInputStream(byteArrayOf()))
        }
    }
    fun webView(request: WebResourceRequest) = !request.isForMainFrame || request.url.toString().substringBefore('#') != url
    @Suppress("SetJavaScriptEnabled")
    fun makeUIView(context: android.content.Context) = WebView(context).apply {
        webViewClient = makeCoordinator()
        settings.apply {
            javaScriptEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            domStorageEnabled = false
            cacheMode = WebSettings.LOAD_NO_CACHE
            javaScriptCanOpenWindowsAutomatically = false
            setSupportMultipleWindows(false)
        }
        loadUrl(this@HTMLDocument.url)
    }
    fun updateUIView(view: WebView) { if (view.url != null && view.url?.substringBefore('#') != url) view.stopLoading() }
}
@Composable fun HTMLPreview(core: Connection, projectID: String, file: ProjectHTML, close: () -> Unit) {
    var document by remember { mutableStateOf<HTMLDocument?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var attempt by remember { mutableIntStateOf(0) }
    LaunchedEffect(file, attempt) {
        error = null
        try {
            val bytes = core.fetch("v1/projects/$projectID/html-preview", fields("path" to file.path)).data
            if (bytes.size > (8 shl 20)) fail("仅支持 8 MiB 以内的 HTML 文件。")
            document = HTMLDocument(bytes)
        } catch (e: Exception) {
            error = if (!core.htmlPreview && (e as? OrbitFailure)?.status == 404) "请先更新电脑上的 Orbit Core，再打开 HTML 文件。" else e.reason()
        }
    }
    Column(Modifier.fillMaxSize()) {
        TopBar(file.name) { LinkText("完成", click = close) }
        val doc = document
        when {
            doc != null -> AndroidView(factory = doc::makeUIView, modifier = Modifier.fillMaxSize(), onReset = null,
                onRelease = { it.stopLoading(); it.destroy() }, update = doc::updateUIView)
            error != null -> EmptyView("无法预览", error.orEmpty(), Icons.Rounded.Description) { LinkText("重试") { attempt++ } }
            else -> FormRow("正在从电脑读取文件") { Spinner() }
        }
    }
}
