import AppKit
import ApplicationServices
import Darwin

@MainActor
enum AccountProcesses {
    /// Restores the environment Finder would provide. `open` passes on the caller's variables, so a widget
    /// started from an agent's shell would otherwise look up every login under that agent's HOME.
    static func resetInheritedEnvironment() {
        let kept: Set = ["USER", "LOGNAME", "SHELL", "LANG", "SSH_AUTH_SOCK", "SECURITYSESSIONID",
                         "XPC_FLAGS", "XPC_SERVICE_NAME", "__CFBundleIdentifier", "__CF_USER_TEXT_ENCODING"]
        for key in ProcessInfo.processInfo.environment.keys where !kept.contains(key) {
            unsetenv(key)
        }
        if let home = getpwuid(getuid())?.pointee.pw_dir { setenv("HOME", home, 1) }
        setenv("PATH", "/usr/bin:/bin:/usr/sbin:/sbin", 1)
        setenv("TMPDIR", NSTemporaryDirectory(), 1)
    }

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
        guard !app.isTerminated else { return false }
        if app.isHidden { _ = app.unhide() }

        // The widget's nonactivating panel can receive clicks while another app owns focus.
        if !app.isActive && !NSApp.isActive {
            NSApp.activate()
            for _ in 0..<10 {
                if NSApp.isActive || app.isActive || app.isTerminated { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        guard !app.isTerminated else { return false }
        if NSApp.isActive {
            NSApp.yieldActivation(to: app)
        }
        // Bring the selected process's key and main windows forward, even with sibling profiles running.
        _ = app.activate(options: [])

        let pid = app.processIdentifier
        // A minimized app may never become frontmost until it has a window again.
        var sentReopen = false
        for attempt in 0..<40 {
            guard !app.isTerminated else { return false }
            let visible = hasVisibleWindow(for: pid)
            if visible && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                return true
            }
            if attempt == 5 || attempt == 15 {
                if !visible && !sentReopen {
                    let restored = attempt == 5 && AXIsProcessTrusted() && restoreMinimizedWindow(for: pid)
                    if !restored {
                        reopen(pid)
                        sentReopen = true
                    }
                }
                _ = app.activate(options: [])
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return !app.isTerminated && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            && hasVisibleWindow(for: pid)
    }

    // Send the Dock-style reopen event to this instance only. Sibling profiles share a bundle ID.
    private static func reopen(_ pid: pid_t) {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        _ = try? event.sendEvent(options: [.noReply, .neverInteract], timeout: 1)
    }

    private static func hasVisibleWindow(for pid: pid_t) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let normalLevel = Int(CGWindowLevelForKey(.normalWindow))
        return windows.contains { window in
            window[kCGWindowOwnerPID as String] as? pid_t == pid
                && window[kCGWindowLayer as String] as? Int == normalLevel
                && (window[kCGWindowAlpha as String] as? Double ?? 0) > 0
        }
    }

    private static func restoreMinimizedWindow(for pid: pid_t) -> Bool {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.2)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return false }
        for window in windows {
            var minimized: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized) == .success,
               minimized as? Bool == true,
               AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success {
                _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                return true
            }
        }
        return false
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
