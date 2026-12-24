import Foundation
import UserNotifications

@MainActor
final class QuotaNotifications: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private let defaults = UserDefaults.standard
    private let enabledKey = "lowQuotaNotificationsEnabled"
    private let notifiedKey = "lowQuotaNotifiedResets"
    private let rechargeStateKey = "fiveHourRechargeState"
    private let upcomingKey = "quotaUpcomingResetAlerts"
    private var checking = false

    var isEnabled: Bool { defaults.bool(forKey: enabledKey) }

    func start() {
        center.delegate = self
    }

    func enable() async -> Bool {
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }
        defaults.set(true, forKey: enabledKey)
        return true
    }

    func disable() {
        defaults.set(false, forKey: enabledKey)
    }

    func deliveryStatus() async -> String {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined: return "macOS 알림 권한 요청 전"
        case .denied: return "macOS 알림 권한 꺼짐"
        default:
            if settings.alertSetting != .enabled { return "macOS 배너 및 알림 스타일 꺼짐" }
            if settings.soundSetting != .enabled { return "macOS 알림 소리 꺼짐" }
            return "macOS 알림 허용됨"
        }
    }

    func sendTest() async -> Bool {
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }
        return await send(title: "AI 사용량 위젯 테스트", messages: ["이 알림이 보이면 macOS 알림을 받을 수 있습니다."],
                          requiresEnabled: false)
    }

    func check(_ readings: [String: Reading], removedProfiles: Set<String>) {
        guard isEnabled, !checking else { return }
        checking = true
        Task {
            defer { checking = false }
            let settings = await center.notificationSettings()
            guard isEnabled, settings.authorizationStatus == .authorized else { return }

            var state = LowQuotaAlertState(notifiedResets: defaults.dictionary(forKey: notifiedKey) as? [String: Double] ?? [:])
            var recharge = defaults.data(forKey: rechargeStateKey)
                .flatMap { try? PropertyListDecoder().decode(RechargeAlertState.self, from: $0) } ?? RechargeAlertState()
            let now = Date.now
            var upcoming = (defaults.dictionary(forKey: upcomingKey) as? [String: Double] ?? [:])
                .filter { $0.value > now.timeIntervalSince1970 }
            defer {
                defaults.set(upcoming, forKey: upcomingKey)
                defaults.set(state.notifiedResets, forKey: notifiedKey)
                if let data = try? PropertyListEncoder().encode(recharge) {
                    defaults.set(data, forKey: rechargeStateKey)
                }
            }
            for provider in Provider.all {
                for number in provider.numbers {
                    guard isEnabled else { return }
                    let key = "\(provider.id)\(number)"
                    let account = provider.accountName(number)
                    guard let reading = readings[key] else { continue }
                    let alertKey: String
                    if provider.id == "agy", let email = reading.identity?.email {
                        alertKey = "\(key)/\(email.lowercased())"
                    } else {
                        alertKey = key
                    }

                    let recharged = recharge.alerts(for: alertKey, reading: reading, provider: provider, at: now)
                    if !recharged.isEmpty, await send(title: "\(account) 5시간 한도 재충전", messages: recharged.map(\.message)) {
                        recharge.markDelivered(recharged)
                    }

                    let low = state.alerts(for: alertKey, reading: reading, provider: provider, at: now)
                    if !low.isEmpty, await send(title: "\(account) 남은 사용량 10% 미만", messages: low.map(\.message)) {
                        for alert in low { state.notifiedResets[alert.key] = alert.reset }
                    }
                    if reading.status == "ok", reading.observedDate != nil, !reading.isStale(at: now) {
                        let windows = provider.displayWindows(reading, at: now)
                        for window in windows where (window.isFiveHour || window.isWeekly) && (window.percent ?? 100) < 10 {
                            await warnBeforeReset(account: account, key: "\(alertKey)\t\(window.title)",
                                                  reset: window.resetDate, now: now, delivered: &upcoming)
                        }
                    }
                }
            }
            let credits = defaults.data(forKey: "duetCredits")
                .flatMap { try? PropertyListDecoder().decode([Int: DuetCredit].self, from: $0) } ?? [:]
            for (number, credit) in credits.sorted(by: { $0.key < $1.key }) {
                let key = "duet\(number)"
                guard !removedProfiles.contains(key),
                      credit.markedDepleted || (credit.cents ?? DuetCredit.limit) < DuetCredit.limit / 10 else { continue }
                await warnBeforeReset(account: Provider.duet.accountName(number), key: key,
                                      reset: credit.resetsAt, now: now, delivered: &upcoming)
            }
        }
    }

    private func warnBeforeReset(account: String, key: String, reset: Date?, now: Date,
                                 delivered: inout [String: Double]) async {
        guard let reset else { return }
        let remaining = reset.timeIntervalSince(now)
        guard remaining > 0, remaining <= 600,
              delivered[key].map({ abs($0 - reset.timeIntervalSince1970) > 60 }) ?? true else { return }
        let minutes = max(1, Int(ceil(remaining / 60)))
        let time = reset.formatted(.dateTime.hour().minute())
        if await send(title: "\(account) 재충전 임박", messages: ["약 \(minutes)분 후 (\(time)) 한도가 초기화됩니다."]) {
            delivered[key] = reset.timeIntervalSince1970
        }
    }

    private func send(title: String, messages: [String], requiresEnabled: Bool = true) async -> Bool {
        guard !requiresEnabled || isEnabled else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = messages.joined(separator: "\n")
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        do {
            try await center.add(request)
            return true
        } catch {
            NSLog("Could not submit quota notification: %@", error.localizedDescription)
            return false
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

struct RechargeAlertState: Codable {
    struct Alert {
        let key: String
        let observed: Date
        let message: String
    }

    private struct Observation: Codable {
        let time: Date
        let depleted: Bool
    }

    private var observations: [String: Observation] = [:]

    mutating func alerts(for account: String, reading: Reading, provider: Provider, at now: Date) -> [Alert] {
        guard reading.status == "ok", let observed = reading.observedDate, !reading.isStale(at: now) else { return [] }
        return provider.displayWindows(reading, at: now).compactMap { window in
            guard window.isFiveHour, window.remaining != nil, !window.isExpired(at: now) else { return nil }
            let key = "\(account)\t\(window.title)"
            let previous = observations[key]
            if let previous, observed <= previous.time { return nil }

            if !window.isDepleted(at: now), previous?.depleted == true {
                let value = window.value(at: now, rounding: provider.percentRounding)
                return Alert(key: key, observed: observed, message: "\(window.title) · \(value)")
            }
            observations[key] = Observation(time: observed, depleted: window.isDepleted(at: now))
            return nil
        }
    }

    mutating func markDelivered(_ alerts: [Alert]) {
        for alert in alerts {
            observations[alert.key] = Observation(time: alert.observed, depleted: false)
        }
    }
}

struct LowQuotaAlertState {
    struct Alert {
        let key: String
        let reset: Double
        let message: String
    }

    var notifiedResets: [String: Double]

    mutating func alerts(for account: String, reading: Reading, provider: Provider, at now: Date) -> [Alert] {
        guard reading.status == "ok", let observed = reading.observedDate, !reading.isStale(at: now) else { return [] }
        return provider.displayWindows(reading, at: now).compactMap { window in
            guard let percent = window.percent, !window.isExpired(at: now) else { return nil }
            let key = "\(account)\t\(window.title)"
            if percent >= 10 {
                notifiedResets.removeValue(forKey: key)
                return nil
            }

            let reset = window.reset ?? 0
            if let notifiedReset = notifiedResets[key] {
                if notifiedReset == 0, reset > 0 { notifiedResets[key] = reset }
                // A record without a reset date cannot confirm that a new quota window began.
                guard notifiedReset > 0, notifiedReset <= observed.timeIntervalSince1970, reset > 0 else { return nil }
            }

            let value = window.value(at: now, rounding: provider.percentRounding)
            return Alert(key: key, reset: reset, message: "\(window.title) \(value) 남음")
        }
    }
}
