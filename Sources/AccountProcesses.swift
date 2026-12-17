import AppKit
import Darwin

@MainActor
enum AccountProcesses {
    static func runningAccounts(for providerID: String, in applicationURL: URL) -> [Int: NSRunningApplication] {
        guard let bundle = Bundle(url: applicationURL),
              let identifier = bundle.bundleIdentifier else { return [:] }
        let bundlePath = canonical(applicationURL.path)
        let candidates = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .filter { !$0.isTerminated && $0.bundleURL.map { canonical($0.path) } == bundlePath }
        let secondChatGPTPath = providerID == "codex" ? chatGPTSecondDataPath().map(canonical) : nil
        var result: [Int: NSRunningApplication] = [:]
        for app in candidates {
            guard let arguments = arguments(for: app.processIdentifier),
                  let number = profileNumber(arguments, providerID: providerID, secondChatGPTPath: secondChatGPTPath)
            else { continue }
            if let existing = result[number],
               (existing.launchDate ?? .distantPast, existing.processIdentifier)
                >= (app.launchDate ?? .distantPast, app.processIdentifier) { continue }
            result[number] = app
        }
        return result
    }

    static func openApplication(at url: URL, configuration: NSWorkspace.OpenConfiguration) async throws -> NSRunningApplication {
        try await withCheckedThrowingContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
                if let app {
                    continuation.resume(returning: app)
                } else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: url]))
                }
            }
        }
    }

    static func focus(_ app: NSRunningApplication) async -> Bool {
        if app.isHidden { _ = app.unhide() }
        let options: NSApplication.ActivationOptions = [.activateAllWindows]
        if app.isActive { return app.activate(options: options) }

        // Clicks in the nonactivating panel can leave another app in front.
        if !NSApp.isActive {
            NSApp.activate()
            for _ in 0..<10 {
                if NSApp.isActive || app.isTerminated { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        guard !app.isTerminated else { return false }
        if NSApp.isActive {
            NSApp.yieldActivation(to: app)
            _ = app.activate(from: .current, options: options)
        } else {
            _ = app.activate(options: options)
        }
        for _ in 0..<10 {
            if app.isActive { return true }
            if app.isTerminated { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return app.isActive
    }

    private static func profileNumber(_ arguments: [String], providerID: String, secondChatGPTPath: String?) -> Int? {
        if providerID == "duet" { return DuetProfiles.profileNumber(in: arguments) }

        let option = "--user-data-dir"
        let selectors = arguments.indices.dropFirst().filter {
            arguments[$0] == option || arguments[$0].hasPrefix(option + "=")
        }
        if selectors.isEmpty { return 1 }
        guard selectors.count == 1, let index = selectors.first else { return nil }
        let flag = arguments[index]
        let value: String
        if flag == option {
            guard arguments.indices.contains(index + 1) else { return nil }
            value = arguments[index + 1]
        } else {
            value = String(flag.dropFirst(option.count + 1))
        }
        guard value.hasPrefix("/") else { return nil }

        let path = canonical(value)
        if providerID == "codex" {
            if path == canonical(AccountProfiles.defaultChatGPTData.path) { return 1 }
            if path == secondChatGPTPath { return 2 }
        }
        let directory = URL(fileURLWithPath: value).deletingLastPathComponent().lastPathComponent
        guard let number = Int(directory.split(separator: " ").last ?? ""), number > 1 else { return nil }
        let expected: URL
        switch providerID {
        case "agy":
            expected = AccountProfiles.antigravityDirectory(for: number).appendingPathComponent("data")
        case "claude":
            expected = AccountProfiles.claudeDirectory(for: number).appendingPathComponent("Desktop")
        case "codex":
            expected = AccountProfiles.chatGPTDirectory(for: number).appendingPathComponent("Desktop")
        default:
            return nil
        }
        return path == canonical(expected.path) ? number : nil
    }

    private static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func chatGPTSecondDataPath() -> String? {
        let launcher = URL(fileURLWithPath: "/Applications/ChatGPT 2.app/Contents/MacOS/Codex2")
        guard let handle = try? FileHandle(forReadingFrom: launcher) else { return nil }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: 16_384),
              let script = String(data: bytes, encoding: .utf8),
              let option = script.range(of: "--user-data-dir=") else { return nil }
        let tail = script[option.upperBound...]
        guard let first = tail.first else { return nil }
        let value: String
        if first == "\"" || first == "'" {
            value = String(tail.dropFirst().prefix { $0 != first })
        } else {
            value = String(tail.prefix { !$0.isWhitespace && $0 != "\"" && $0 != "'" })
        }
        return value.hasPrefix("/") ? value : nil
    }

    private static func arguments(for pid: pid_t) -> [String]? {
        var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&name, UInt32(name.count), nil, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size, size <= 1024 * 1024 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, UInt32(name.count), &bytes, &size, nil, 0) == 0,
              size <= bytes.count else { return nil }
        return parseArguments(Array(bytes.prefix(size)))
    }

    static func parseArguments(_ bytes: [UInt8]) -> [String]? {
        let header = MemoryLayout<Int32>.size
        guard bytes.count > header else { return nil }
        let count = bytes.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        guard (1...4096).contains(count), let executableEnd = bytes[header...].firstIndex(of: 0) else { return nil }
        var cursor = executableEnd + 1
        while cursor < bytes.count && bytes[cursor] == 0 { cursor += 1 }

        var arguments: [String] = []
        for _ in 0..<count {
            guard cursor < bytes.count, let end = bytes[cursor...].firstIndex(of: 0),
                  let argument = String(bytes: bytes[cursor..<end], encoding: .utf8) else { return nil }
            arguments.append(argument)
            cursor = end + 1
        }
        return arguments
    }
}
