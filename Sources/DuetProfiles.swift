import AppKit

enum DuetProfiles {
    static let numbers = 1...3
    static let applicationURL = URL(fileURLWithPath: "/Applications/Claude Duet.app", isDirectory: true)
    private static let profileArgument = "-DuetWidgetProfile"

    static func profileNumber(in arguments: [String]) -> Int? {
        let markers = arguments.indices.dropFirst().filter { arguments[$0] == profileArgument }
        guard markers.count == 1, let index = markers.first, arguments.indices.contains(index + 1),
              let number = Int(arguments[index + 1]), numbers.contains(number) else { return nil }
        return number
    }

    static func nextReset(for number: Int, after date: Date) -> Date? {
        let schedule: [Int: DateComponents] = [
            1: DateComponents(hour: 16, minute: 0, second: 0, weekday: 4),
            2: DateComponents(hour: 4, minute: 0, second: 0, weekday: 3),
            3: DateComponents(hour: 21, minute: 0, second: 0, weekday: 2),
        ]
        guard let time = schedule[number], let zone = TimeZone(identifier: "Asia/Seoul") else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.nextDate(after: date, matching: time, matchingPolicy: .nextTime)
    }

    @MainActor
    static func open(_ number: Int) async throws {
        guard Bundle(url: applicationURL)?.bundleIdentifier == "com.anthropic.aibo.macOS" else {
            throw LaunchError.duetUnavailable
        }

        if let running = AccountProcesses.runningAccounts(for: "duet", in: applicationURL)[number] {
            if await AccountProcesses.focus(running) { return }
            if !running.isTerminated { throw LaunchError.cannotFocus }
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.addsToRecentItems = false
        configuration.arguments = [profileArgument, String(number)]
        _ = try await AccountProcesses.openApplication(at: applicationURL, configuration: configuration)

        for _ in 0..<30 {
            if AccountProcesses.runningAccounts(for: "duet", in: applicationURL)[number] != nil { return }
            try? await Task.sleep(for: .milliseconds(500))
        }
        throw LaunchError.profileUnavailable
    }

    private enum LaunchError: LocalizedError {
        case duetUnavailable
        case cannotFocus
        case profileUnavailable

        var errorDescription: String? {
            switch self {
            case .duetUnavailable: "응용 프로그램 폴더에서 Claude Duet을 찾을 수 없습니다."
            case .cannotFocus: "열려 있는 Duet 창을 앞으로 가져올 수 없습니다."
            case .profileUnavailable: "실행 중인 Duet 프로필을 확인할 수 없습니다."
            }
        }
    }
}
