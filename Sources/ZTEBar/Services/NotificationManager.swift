import Foundation
import UserNotifications

@MainActor
public final class NotificationManager {
    public static let shared = NotificationManager()

    private var isAuthorized = false
    private var hasRequestedPermission = false
    private var lowBatteryAlertedDevices: Set<String> = []
    private var seenSMSIDsByDevice: [String: Set<String>] = [:]

    private init() {}

    /// Only interact with UNUserNotificationCenter when running inside a proper `.app` bundle.
    private var canUseNotifications: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    public func requestPermissionIfNeeded() {
        guard canUseNotifications, !hasRequestedPermission else { return }
        hasRequestedPermission = true
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            Task { @MainActor in
                self.isAuthorized = granted
            }
        }
    }

    public func evaluate(snapshot: ZTEDeviceSnapshot, settings: AppSettings) {
        if settings.notifyLowBattery {
            evaluateLowBattery(snapshot: snapshot, threshold: settings.lowBatteryThreshold)
        }
        if settings.notifyNewSMS {
            evaluateNewSMS(snapshot: snapshot)
        }
    }

    private func evaluateLowBattery(snapshot: ZTEDeviceSnapshot, threshold: Int) {
        guard snapshot.battery.hasBattery, let percent = snapshot.battery.percent else { return }

        if snapshot.battery.isCharging || percent >= threshold + 5 {
            lowBatteryAlertedDevices.remove(snapshot.id)
            return
        }

        if percent <= threshold, !lowBatteryAlertedDevices.contains(snapshot.id) {
            lowBatteryAlertedDevices.insert(snapshot.id)
            sendNotification(
                id: "low-battery-\(snapshot.id)",
                title: "\(snapshot.displayTitle) 电量偏低",
                body: "当前剩余电量 \(percent)%，请及时充电。"
            )
        }
    }

    private func evaluateNewSMS(snapshot: ZTEDeviceSnapshot) {
        guard case .available(_, let messages) = snapshot.sms else { return }
        let currentIDs = Set(messages.map(\.id))

        // First observation establishes baseline so existing messages don't spam on launch.
        guard let previousIDs = seenSMSIDsByDevice[snapshot.id] else {
            seenSMSIDsByDevice[snapshot.id] = currentIDs
            return
        }

        let newlyArrived = messages.filter { !previousIDs.contains($0.id) }
        seenSMSIDsByDevice[snapshot.id] = previousIDs.union(currentIDs)

        for msg in newlyArrived.prefix(3) {
            let otpSuffix = msg.verificationCode.map { "（验证码：\($0)）" } ?? ""
            let preview = msg.content.count > 90 ? String(msg.content.prefix(90)) + "…" : msg.content
            sendNotification(
                id: "sms-\(snapshot.id)-\(msg.id)",
                title: "\(snapshot.displayTitle) 新短信 · \(msg.number)\(otpSuffix)",
                body: preview
            )
        }
    }

    private func sendNotification(id: String, title: String, body: String) {
        guard canUseNotifications else { return }
        requestPermissionIfNeeded()

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
