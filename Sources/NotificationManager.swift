import AppKit
import Foundation
import UserNotifications

struct QuotaAlert: Equatable, Sendable {
    let id: String
    let dedupKey: String?
    let title: String
    let body: String
}

/// Pure, side-effect-free transition detector so notification rules can be exhaustively tested.
enum NotificationEvaluator {
    static let lowQuotaThreshold = 10

    /// Round timestamps to nearest 10 minutes so ±1-2 min clock/API jitter doesn't create a new cycle key.
    private static func cycleBucket(_ date: Date?) -> String? {
        guard let date else { return nil }
        let bucket = Int64((date.timeIntervalSince1970 / 600.0).rounded())
        return "\(bucket)"
    }

    static func evaluate(
        previous: UsageReport?,
        current: UsageReport,
        settings: NotificationSettings,
        deliveredKeys: Set<String>,
        now: Date = Date()
    ) -> [QuotaAlert] {
        guard settings.enabled else { return [] }
        var alerts: [QuotaAlert] = []
        var newlyQueued = Set<String>()

        func emit(id: String, dedupKey: String?, title: String, body: String) {
            if let dedupKey {
                guard !deliveredKeys.contains(dedupKey), newlyQueued.insert(dedupKey).inserted else { return }
            }
            alerts.append(QuotaAlert(id: id, dedupKey: dedupKey, title: title, body: body))
        }

        for toolUsage in current.tools {
            // Never fire alerts for inactive tools, failed tools, or stale preserved windows.
            guard toolUsage.error == nil,
                  !toolUsage.isInactive,
                  toolUsage.staleSince == nil else {
                continue
            }

            let prevUsage = previous?[toolUsage.tool]
            // Allow stale preserved windows from `previous` so a transient network hiccup
            // while waiting for a 0% window to reset still delivers the reset alert on recovery.
            let prevValid = prevUsage != nil && prevUsage?.error == nil
            var prevByLabel: [String: UsageWindow] = [:]
            if prevValid, let prevUsage {
                for w in prevUsage.windows {
                    prevByLabel[w.label] = w
                }
            }

            for win in toolUsage.windows {
                let prevWin = prevByLabel[win.label]
                let bucket = cycleBucket(win.resetsAt)
                let fallbackBucket = bucket ?? cycleBucket(prevWin?.resetsAt)

                // 1) Low quota / depleted alert (requires previous reading to avoid launch spam)
                if settings.onLowQuota, let prevWin {
                    let crossedLow = prevWin.leftPct > lowQuotaThreshold && win.leftPct <= lowQuotaThreshold
                    let crossedDepleted = prevWin.leftPct > 0 && win.leftPct == 0
                    let displayLabel = L10n.windowLabel(win.label)
                    if crossedDepleted {
                        let key = bucket.map { "depleted:\(toolUsage.tool.rawValue):\(win.label):\($0)" }
                        let id = key ?? "depleted:\(toolUsage.tool.rawValue):\(win.label):\(Int64(now.timeIntervalSince1970))"
                        let resetText = win.resetsAt.map {
                            let dur = relativeDuration(until: $0, from: now)
                            return L10n.text("Resets in \(dur)", zh: "\(dur)后重置")
                        } ?? L10n.text("Quota exhausted", zh: "当前周期额度已用尽")
                        emit(
                            id: id,
                            dedupKey: key,
                            title: L10n.text(
                                "\(toolUsage.tool.name) \(win.label) depleted",
                                zh: "\(toolUsage.tool.name) \(displayLabel)额度已耗尽"
                            ),
                            body: resetText
                        )
                    } else if crossedLow {
                        let key = bucket.map { "low:\(toolUsage.tool.rawValue):\(win.label):\($0)" }
                        let id = key ?? "low:\(toolUsage.tool.rawValue):\(win.label):\(Int64(now.timeIntervalSince1970))"
                        let resetText = win.resetsAt.map {
                            let dur = relativeDuration(until: $0, from: now)
                            return L10n.text("Resets in \(dur)", zh: "\(dur)后重置")
                        } ?? L10n.text("Consider pacing usage", zh: "建议控制使用节奏")
                        emit(
                            id: id,
                            dedupKey: key,
                            title: L10n.text(
                                "\(toolUsage.tool.name) \(win.label) low (\(win.leftPct)% left)",
                                zh: "\(toolUsage.tool.name) \(displayLabel)额度偏低（剩余 \(win.leftPct)%）"
                            ),
                            body: resetText
                        )
                    }
                }

                // 2) Quota reset alert: only notify when the window had been completely drained (0% left)
                // and has now reset to fresh capacity.
                if settings.onReset, let prevWin {
                    let wasDrained = prevWin.leftPct == 0
                    let hasResetCapacity = win.leftPct >= 50
                    let resetMovedForward: Bool = {
                        guard let prevR = prevWin.resetsAt, let currR = win.resetsAt else { return false }
                        return currR.timeIntervalSince(prevR) > 3600
                    }()
                    if wasDrained && (hasResetCapacity || (resetMovedForward && win.leftPct > 0)) {
                        let key = fallbackBucket.map { "reset:\(toolUsage.tool.rawValue):\(win.label):\($0)" }
                        let id = key ?? "reset:\(toolUsage.tool.rawValue):\(win.label):\(Int64(now.timeIntervalSince1970))"
                        let displayLabel = L10n.windowLabel(win.label)
                        emit(
                            id: id,
                            dedupKey: key,
                            title: L10n.text(
                                "\(toolUsage.tool.name) \(win.label) reset",
                                zh: "\(toolUsage.tool.name) \(displayLabel)额度已重置"
                            ),
                            body: L10n.text(
                                "Quota is back to \(win.leftPct)% left.",
                                zh: "额度已恢复至 \(win.leftPct)%。"
                            )
                        )
                    }
                }
            }

            // 3) Expiring Codex free-reset credits (deduplicated across restarts per credit expiry)
            if settings.onExpiringCredit && toolUsage.tool == .codex {
                for credit in toolUsage.resetCredits where credit.isExpiring(within: current.resetWarnDays, at: now) {
                    let expBucket = cycleBucket(credit.expiresAt) ?? "unknown"
                    let key = "credit:\(credit.title):\(expBucket)"
                    let rem = relativeDuration(until: credit.expiresAt, from: now)
                    let displayTitle = L10n.creditTitle(credit.title)
                    emit(
                        id: key,
                        dedupKey: key,
                        title: L10n.text("Codex free reset expiring soon", zh: "Codex 免费重置额度即将过期"),
                        body: L10n.text("\(credit.title) expires in \(rem).", zh: "\(displayTitle)将在 \(rem)后过期。")
                    )
                }
            }
        }

        return alerts
    }
}

enum NotificationAuthState: Equatable {
    case unknown
    case notDetermined
    case authorized
    case denied
}

@MainActor
final class NotificationManager: NSObject, ObservableObject, @preconcurrency UNUserNotificationCenterDelegate {
    @Published private(set) var authState: NotificationAuthState = .unknown

    var onNotificationClicked: (() -> Void)?

    private static let deliveredDefaultsKey = "deliveredNotificationKeys"
    private static let maxStoredKeys = 200

    private var deliveredKeys: [String] = []
    private var deliveredSet = Set<String>()
    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    override init() {
        super.init()
        if let saved = UserDefaults.standard.stringArray(forKey: Self.deliveredDefaultsKey) {
            deliveredKeys = saved
            deliveredSet = Set(saved)
        }
        if isBundledApp {
            UNUserNotificationCenter.current().delegate = self
            refreshAuthorizationStatus()
        }
    }

    func refreshAuthorizationStatus() {
        guard isBundledApp else { return }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let state: NotificationAuthState
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                state = .authorized
            case .denied:
                state = .denied
            case .notDetermined:
                state = .notDetermined
            @unknown default:
                state = .unknown
            }
            Task { @MainActor in
                self?.authState = state
            }
        }
    }

    func requestAuthorizationIfNeeded() {
        guard isBundledApp else { return }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            if settings.authorizationStatus == .notDetermined {
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
                    Task { @MainActor in
                        self?.authState = granted ? .authorized : .denied
                    }
                }
            } else {
                Task { @MainActor in
                    self?.refreshAuthorizationStatus()
                }
            }
        }
    }

    func openSystemNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func evaluateAndNotify(previous: UsageReport?, current: UsageReport, settings: NotificationSettings) {
        guard isBundledApp, settings.enabled, authState == .authorized else { return }
        let alerts = NotificationEvaluator.evaluate(
            previous: previous,
            current: current,
            settings: settings,
            deliveredKeys: deliveredSet,
            now: Date()
        )
        guard !alerts.isEmpty else { return }

        let center = UNUserNotificationCenter.current()
        for alert in alerts {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            let req = UNNotificationRequest(identifier: alert.id, content: content, trigger: nil)
            let dedupKey = alert.dedupKey
            center.add(req) { [weak self] error in
                guard error == nil, let dedupKey else { return }
                Task { @MainActor in
                    self?.recordDeliveredKey(dedupKey)
                }
            }
        }
    }

    private func recordDeliveredKey(_ key: String) {
        guard deliveredSet.insert(key).inserted else { return }
        deliveredKeys.append(key)
        if deliveredKeys.count > Self.maxStoredKeys {
            let overflow = deliveredKeys.count - Self.maxStoredKeys
            let removed = deliveredKeys.prefix(overflow)
            deliveredKeys.removeFirst(overflow)
            for k in removed {
                deliveredSet.remove(k)
            }
        }
        UserDefaults.standard.set(deliveredKeys, forKey: Self.deliveredDefaultsKey)
    }

    // Show banner even while popover/settings window is active.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        onNotificationClicked?()
    }
}
