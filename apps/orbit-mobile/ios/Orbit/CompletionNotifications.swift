import SwiftUI
import UserNotifications

@MainActor final class CompletionNotifications: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate, ObservableObject {
    struct Destination: Equatable {
        let origin, session: String
        let tap = UUID()
    }
    @Published var destination: Destination?
    @Published var token: String?
    @Published var status = ""
    @Published var denied = false

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func refresh(request: Bool = false) async {
        let center = UNUserNotificationCenter.current()
        do {
            if request { _ = try await center.requestAuthorization(options: [.alert, .sound]) }
            let permission = await center.notificationSettings().authorizationStatus
            denied = permission == .denied
            if permission == .authorized || permission == .provisional {
                if token == nil { status = "正在连接通知服务…" }
                UIApplication.shared.registerForRemoteNotifications()
            } else {
                token = nil
                status = denied ? "系统通知已关闭" : "尚未开启"
            }
        } catch { status = error.localizedDescription }
    }
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        token = deviceToken.map { String(format: "%02x", $0) }.joined()
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        status = "注册通知失败：" + error.localizedDescription
    }

    func sync(_ devices: [Connection]) async {
        guard let token else {
            if denied {
                for core in devices where core.record.pushRegistered == true { try? await core.registerPush("") }
            }
            return
        }
        var details: [String] = []
        for core in devices {
            do {
                let info = try await core.refreshHost()
                guard info["completionPush"] == "1" else {
                    details.append(core.name + " 尚未配置推送")
                    continue
                }
                try await core.registerPush(token)
            } catch { details.append(core.name + "：" + error.localizedDescription) }
        }
        guard !Task.isCancelled else { return }
        status = devices.isEmpty ? "配对电脑后可接收通知" : details.isEmpty ? "已开启任务完成通知" : details.joined(separator: "；")
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let origin = info["origin"] as? String, let session = info["session"] as? String else { return }
        await MainActor.run { destination = Destination(origin: origin, session: session) }
    }
}
