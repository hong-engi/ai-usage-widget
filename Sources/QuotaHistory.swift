import Foundation

struct QuotaHistory: Codable {
    private struct Sample: Codable {
        let date: Date
        let percent: Double
        let reset: Date?
    }

    struct Totals {
        let day: Double?
        let week: Double?
    }

    private static let retention: TimeInterval = 7 * 86_400
    private static let maximumSamplesPerWindow = 2_100
    private var series: [String: [Sample]] = [:]

    private static var file: URL {
        URL.applicationSupportDirectory.appending(path: "AIUsageWidget/QuotaHistory.json")
    }

    static func load() -> Self {
        guard let data = try? Data(contentsOf: file),
              let history = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return history
    }

    func save() throws {
        let file = Self.file
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: file, options: .atomic)
    }

    mutating func record(_ readings: [String: Reading], at now: Date) -> Bool {
        var changed = false
        for key in Array(series.keys) {
            guard let samples = series[key] else { continue }
            // Retain one baseline immediately before the cutoff where available.
            let cutoff = now.addingTimeInterval(-Self.retention)
            guard let first = samples.firstIndex(where: { $0.date >= cutoff }) else {
                series.removeValue(forKey: key)
                changed = true
                continue
            }
            if first > 1 {
                series[key] = Array(samples.dropFirst(first - 1))
                changed = true
            }
        }
        for provider in Provider.all {
            for number in provider.numbers {
                let account = "\(provider.id)\(number)"
                guard let reading = readings[account], reading.status == "ok",
                      let date = reading.observedDate, date <= now, !reading.isStale(at: now) else { continue }
                for window in provider.displayWindows(reading, at: now) {
                    guard let percent = window.percent, (0...100).contains(percent),
                          !window.isExpired(at: date) else { continue }
                    let key = Self.key(account, reading: reading, window: window)
                    var samples = series[key, default: []]
                    if let last = samples.last, date <= last.date { continue }
                    samples.append(Sample(date: date, percent: percent, reset: window.resetDate))
                    if samples.count > Self.maximumSamplesPerWindow {
                        samples.removeFirst(samples.count - Self.maximumSamplesPerWindow)
                    }
                    series[key] = samples
                    changed = true
                }
            }
        }
        return changed
    }

    func totals(account: String, reading: Reading?, window: Quota, at now: Date) -> Totals {
        let samples = series[Self.key(account, reading: reading, window: window)] ?? []
        let dayStart = now.addingTimeInterval(-86_400)
        let weekStart = now.addingTimeInterval(-Self.retention)
        var day: Double?
        var week: Double?
        for (previous, next) in zip(samples, samples.dropFirst()) {
            guard let reset = previous.reset, let nextReset = next.reset,
                  abs(reset.timeIntervalSince(nextReset)) <= 60, reset > next.date else { continue }
            let used = max(0, previous.percent - next.percent)
            if previous.date >= weekStart, next.date <= now { week = (week ?? 0) + used }
            if previous.date >= dayStart, next.date <= now { day = (day ?? 0) + used }
        }
        return Totals(day: day, week: week)
    }

    func estimatedDepletion(account: String, reading: Reading?, window: Quota, at now: Date) -> Date? {
        guard reading?.status == "ok", reading?.isStale(at: now) == false,
              let reset = window.resetDate, let percent = window.percent, percent >= 2, reset > now,
              let samples = series[Self.key(account, reading: reading, window: window)],
              let latest = samples.last, latest.date == reading?.observedDate,
              abs((latest.reset ?? .distantPast).timeIntervalSince(reset)) <= 60 else { return nil }
        var first = latest
        for sample in samples.dropLast().reversed() {
            guard latest.date.timeIntervalSince(sample.date) <= 3_600,
                  first.date.timeIntervalSince(sample.date) <= 1_200,
                  let sampleReset = sample.reset,
                  abs(sampleReset.timeIntervalSince(reset)) <= 60,
                  sample.percent + 0.1 >= first.percent else { break }
            first = sample
        }
        let elapsed = latest.date.timeIntervalSince(first.date)
        let spent = first.percent - percent
        guard elapsed >= 600, spent >= 1 else { return nil }
        let estimate = latest.date.addingTimeInterval(percent * elapsed / spent)
        return estimate > now && estimate < reset ? estimate : nil
    }

    private static func key(_ account: String, reading: Reading?, window: Quota) -> String {
        let email = reading?.identity?.email ?? reading?.desktopIdentity?.email ?? ""
        return "\(account)\t\(email.lowercased())\t\(window.title)"
    }
}
