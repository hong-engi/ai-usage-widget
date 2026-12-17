import Foundation
import UserNotifications

@MainActor
final class QuotaNotifications: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private let defaults = UserDefaults.standard
    private let enabledKey = "lowQuotaNotificationsEnabled"
    private let notifiedKey = "lowQuotaNotifiedResets"
    private let rechargeStateKey = "fiveHourRechargeState"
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

    func check(_ readings: [String: Reading]) {
        guard isEnabled, !checking else { return }
        checking = true
        Task {
            defer { checking = false }
            let settings = await center.notificationSettings()
            guard isEnabled, settings.authorizationStatus == .authorized else { return }

            var state = LowQuotaAlertState(notifiedResets: defaults.dictionary(forKey: notifiedKey) as? [String: Double] ?? [:])
            var recharge = defaults.data(forKey: rechargeStateKey)
                .flatMap { try? PropertyListDecoder().decode(RechargeAlertState.self, from: $0) } ?? RechargeAlertState()
            defer {
                defaults.set(state.notifiedResets, forKey: notifiedKey)
                if let data = try? PropertyListEncoder().encode(recharge) {
                    defaults.set(data, forKey: rechargeStateKey)
                }
            }
            let now = Date.now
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
                }
            }
        }
    }

    private func send(title: String, messages: [String]) async -> Bool {
        guard isEnabled else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = messages.joined(separator: "\n")
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        do {
            try await center.add(request)
            return true
        } catch {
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
            guard window.isFiveHour, let remaining = window.remaining, !window.isExpired(at: now) else { return nil }
            let key = "\(account)\t\(window.title)"
            let previous = observations[key]
            if let previous, observed <= previous.time { return nil }

            if remaining > 0, previous?.depleted == true {
                let value = window.value(at: now, rounding: provider.percentRounding)
                return Alert(key: key, observed: observed, message: "\(window.title) · \(value)")
            }
            observations[key] = Observation(time: observed, depleted: remaining == 0)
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
