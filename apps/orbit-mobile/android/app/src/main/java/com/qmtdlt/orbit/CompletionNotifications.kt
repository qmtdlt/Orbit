package com.qmtdlt.orbit

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import androidx.compose.runtime.*
import androidx.work.*
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.*
import kotlinx.serialization.Serializable

private const val completionChannel = "orbit.completion"
private const val openCompletion = "com.qmtdlt.orbit.OPEN_COMPLETION"
private const val watchesKey = "orbit.completion.watch"
// The worker and the foreground store use separate Vault instances.
private val watchesLock = Any()
private const val preference = "orbit.completion.requested"
private const val detailsPreference = "orbit.pushDetails"
private const val workName = "orbit.completion.background"
private fun didNotify(scope: String, id: String) = "orbit.notified." + (scope + "/" + id).digest()
private fun NotificationManager.allowed() = areNotificationsEnabled() &&
    getNotificationChannel(completionChannel)?.importance != NotificationManager.IMPORTANCE_NONE

// Notification metadata stays encrypted on this device. No APNs tokens or cookies go into WorkManager.
@Serializable private data class Watch(val scope: String, val id: String, val modern: Boolean,
    val title: String? = null, val subtitle: String? = null, var cursor: String = "",
    var outboxVersion: String? = null, var historyLimited: Boolean = false) {
    val key get() = didNotify(scope, id)
}
private fun watch(core: Connection, id: String, details: Boolean): Watch {
    val link = if (details) core.cachedLibrary?.conversations?.find { it.conversation.id == id } else null
    return Watch(core.record.scopeKey, id, core.modern, link?.title, link?.project?.let { it.agent.title + " · " + it.folderName },
        core.activity.cursor(id))
}
private fun post(context: Context, defaults: SharedPreferences, record: PairedHost, watch: Watch, text: String) {
    val manager = requireNotNull(context.getSystemService(NotificationManager::class.java))
    if (!manager.allowed() || !defaults.getBoolean(preference, false) || defaults.getBoolean(watch.key, false)) return
    val details = defaults.getBoolean(detailsPreference, false)
    val tap = Intent(context, MainActivity::class.java).apply {
        action = openCompletion
        identifier = watch.key
        flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        putExtra("origin", record.credentials.origin)
        putExtra("session", watch.id)
    }
    val open = PendingIntent.getActivity(context, 0, tap, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    val title = if (details) watch.title?.takeIf { it.isNotBlank() } ?: "任务已完成" else "任务已完成"
    val body = if (details) text.trim().take(130).ifBlank { "打开 Orbit 查看回复" } else "打开 Orbit 查看回复"
    val notification = Notification.Builder(context, completionChannel)
        .setSmallIcon(R.drawable.notification).setAutoCancel(true).setOnlyAlertOnce(true)
        .addExtras(android.os.Bundle().apply { putString("orbit.scope", record.scopeKey) })
        .setContentTitle(title).setContentText(body).setContentIntent(open)
        .setSubText(watch.subtitle.takeIf { details }).setStyle(Notification.BigTextStyle().bigText(body))
        .setVisibility(if (details) Notification.VISIBILITY_PUBLIC else Notification.VISIBILITY_PRIVATE).build()
    try {
        manager.notify(watch.key, 1, notification)
        defaults.edit().putBoolean(watch.key, true).apply()
    } catch (_: SecurityException) { /* Permission can be revoked while the request is in flight. */ }
}

class CompletionNotifications(private val store: DeviceStore) {
    data class Destination(val origin: String, val session: String, val tap: String = uuid())
    var destination by mutableStateOf<Destination?>(null)
    var status by mutableStateOf("")
        private set
    var denied by mutableStateOf(false)
        private set
    var enabled by mutableStateOf(false)
        private set
    var showDetails by mutableStateOf(store.defaults.getBoolean(detailsPreference, false))
    private val manager = requireNotNull(store.app.getSystemService(NotificationManager::class.java))
    private val scheduler by lazy { WorkManager.getInstance(store.app) }
    private var watching: Job? = null
    private val registered = mutableSetOf<String>()

    init { application() }
    private fun application() {
        manager.createNotificationChannel(NotificationChannel(completionChannel, "任务完成通知", NotificationManager.IMPORTANCE_DEFAULT))
    }
    fun refresh(request: Boolean = false, granted: Boolean = true) {
        val requested = request || store.defaults.getBoolean(preference, false)
        if (request) store.defaults.edit().putBoolean(preference, true).apply()
        if (requested && granted && manager.allowed()) registrationSucceeded()
        else registrationUnavailable(requested)
    }
    private fun registrationSucceeded() {
        enabled = true
        denied = false
        status = if (store.devices.isEmpty()) "配对电脑后可接收通知" else "已开启任务完成通知"
    }
    private fun registrationUnavailable(requested: Boolean) {
        enabled = false
        denied = requested
        status = if (denied) "系统通知已关闭" else "尚未开启"
        watching?.cancel()
        registered.clear()
        scheduler.cancelUniqueWork(workName)
        synchronized(watchesLock) { store.vault.remove(watchesKey) }
    }
    fun register(core: Connection, showDetails: Boolean) {
        if (!enabled || !core.isPaired) return
        registered.add(core.record.scopeKey)
        if (this.showDetails != showDetails) this.showDetails = showDetails
    }
    fun unregister(core: Connection) {
        registered.remove(core.record.scopeKey)
        manager.activeNotifications.filter { item ->
            item.notification.extras.getString("orbit.scope") == core.record.scopeKey
        }.forEach { manager.cancel(it.tag, it.id) }
    }
    fun sync(devices: List<Connection>, showDetails: Boolean) {
        refresh()
        registered.clear()
        if (enabled) devices.forEach { it.registerPush(showDetails) }
        watching?.cancel()
        if (!enabled) return
        watching = store.scope.launch {
            while (!store.backgrounded && isActive) {
                // Visible rows and the open chat already have live readers. Refresh dormant sessions too.
                delay(12000)
                for (core in devices) {
                    if (!core.isPaired || core.record.scopeKey !in registered) continue
                    for (id in core.activity.running) {
                        if (id == core.activity.viewing || store.backgrounded) continue
                        runCatching { core.activity.refresh(id) }
                        ensureActive()
                    }
                }
            }
        }
    }
    fun started(core: Connection, id: String) {
        store.defaults.edit().remove(didNotify(core.record.scopeKey, id)).apply()
    }
    fun completed(core: Connection, id: String, completed: Boolean, text: String) {
        if (enabled && completed && core.isPaired) post(store.app, store.defaults, core.record, watch(core, id, showDetails), text)
    }
    fun userNotificationCenter(intent: Intent) {
        if (intent.action != openCompletion) return
        val origin = intent.getStringExtra("origin") ?: return
        val session = intent.getStringExtra("session") ?: return
        val record = store.devices.find { it.record.credentials.origin == origin }?.record ?: return
        if (intent.identifier != didNotify(record.scopeKey, session)) return
        destination = Destination(origin.trimEnd('/'), session)
    }
    fun backgrounded(value: Boolean) {
        CompletionWorker.foreground = !value
        if (!value) {
            scheduler.cancelUniqueWork(workName)
            synchronized(watchesLock) { store.vault.remove(watchesKey) }
            return
        }
        watching?.cancel()
        if (!enabled || !manager.allowed()) return
        val watches = store.devices.flatMap { core -> core.activity.running.map { watch(core, it, showDetails) } }
        if (watches.isEmpty()) return
        runCatching {
            synchronized(watchesLock) { store.vault.save(watches, watchesKey) }
            val request = OneTimeWorkRequest.Builder(CompletionWorker::class.java)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .setInitialDelay(12, TimeUnit.SECONDS).setBackoffCriteria(BackoffPolicy.LINEAR, 10, TimeUnit.SECONDS).build()
            scheduler.enqueueUniqueWork(workName, ExistingWorkPolicy.REPLACE, request)
        }.onFailure { status = "无法安排后台通知，请检查系统设置。" }
    }
    fun stop() { watching?.cancel() }
}

class CompletionWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    companion object { @Volatile var foreground = false }
    private val defaults = applicationContext.getSharedPreferences("orbit", Context.MODE_PRIVATE)
    private val vault = Vault(applicationContext)
    override suspend fun doWork(): Result {
        if (foreground || !defaults.getBoolean(preference, false) ||
            !requireNotNull(applicationContext.getSystemService(NotificationManager::class.java)).allowed()) return Result.success()
        val original = synchronized(watchesLock) { vault.load<List<Watch>>(watchesKey) } ?: return Result.success()
        val watches = original.map { it.copy() }
        val paired = vault.read<List<PairedHost>>("paired-hosts") ?: return Result.success()
        var pending = false
        for (host in paired) {
            if (host.renewal != null) continue
            if (foreground) return Result.success()
            val running = vault.load<Map<String, ConversationActivity.Status>>("orbit.activity." + host.scopeKey).orEmpty()
            val list = watches.filter { it.scope == host.scopeKey && running[it.id] == ConversationActivity.Status.running &&
                !defaults.getBoolean(it.key, false) }
            if (list.isEmpty()) continue
            withContext(Dispatchers.Main.immediate) {
                val router = HostRouter(applicationContext, this)
                try {
                    val sessions = router.sessions(host)
                    for (item in list) {
                        if (foreground) break
                        try {
                            if (!check(host, sessions, item)) pending = true
                        } catch (e: OrbitFailure) {
                            if (e.status !in listOf(401, 403, 404)) pending = true
                        }
                    }
                } catch (e: Exception) {
                    ensureActive()
                    pending = true
                } finally { router.reset() }
            }
        }
        if (!pending || runAttemptCount >= 80 || foreground) return Result.success()
        if (original != watches) synchronized(watchesLock) {
            // Do not overwrite a new set of watches after returning to the foreground.
            if (!foreground && vault.load<List<Watch>>(watchesKey) == original)
                runCatching { vault.save(watches, watchesKey) }
        }
        return Result.retry()
    }
    private suspend fun check(host: PairedHost, sessions: HostSessions, item: Watch): Boolean {
        val base = "v1/sessions/${item.id}/"
        suspend fun read(path: String, body: kotlinx.serialization.json.JsonObject?) = OrbitHTTP.fetch(base + path, body,
            sessions.endpoint.url, host.credentials.ticket, sessions.transfers, 32000, host.credentials.origin)
        val reader = SessionUpdates(item.historyLimited)
        val update = try {
            reader.read(item.cursor, item.outboxVersion) { path, body -> read(path, body).data }
        } finally { item.historyLimited = reader.historyLimited }
        val writer = update.writer
        if (writer.outbox.firstOrNull()?.failed == true) return true
        if (writer.state == "busy") {
            // Only echo a version when its queue head is known not to have failed.
            item.outboxVersion = writer.outboxVersion
            if (update.changes.lastOrNull()?.role != "assistant") item.cursor = update.cursor
            return false
        }
        val last = update.changes.lastOrNull()?.takeIf { it.role == "assistant" }
        val live = if (writer.lease != null && item.modern) {
            val reply = read("live", fields("lease" to writer.lease, "after" to 0))
            withContext(Dispatchers.Default) { json.decodeFromString<Live>(reply.data.decodeToString()) }
        } else null
        if (live?.running == true) return false
        val finished = if (live != null) live.phase == "idle" && live.outcome !in listOf("failed", "stopped") &&
            (live.outcome == "completed" || live.messageId != null || last != null) else last != null
        currentCoroutineContext().ensureActive()
        if (finished && !foreground) post(applicationContext, defaults, host, item, live?.text ?: last?.text.orEmpty())
        return true
    }
}
