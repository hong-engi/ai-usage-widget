import AppKit
import Darwin

@MainActor
enum AccountProcesses {
    static func runningAccounts(for providers: [Provider] = Provider.all) -> [String: NSRunningApplication] {
        var result: [String: NSRunningApplication] = [:]

        for provider in providers {
            guard let bundle = Bundle(url: provider.applicationURL),
                  let identifier = bundle.bundleIdentifier else { continue }
            let bundlePath = canonical(provider.applicationURL.path)
            let candidates = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
                .filter { !$0.isTerminated && $0.bundleURL.map { canonical($0.path) } == bundlePath }
            let secondChatGPTPath = provider.id == "codex" ? chatGPTSecondDataPath().map(canonical) : nil
            for app in candidates {
                guard let arguments = arguments(for: app.processIdentifier),
                      let number = profileNumber(arguments, provider: provider, secondChatGPTPath: secondChatGPTPath)
                else { continue }
                let key = "\(provider.id)\(number)"
                if let existing = result[key],
                   (existing.launchDate ?? .distantPast, existing.processIdentifier)
                    >= (app.launchDate ?? .distantPast, app.processIdentifier) { continue }
                result[key] = app
            }
        }
        return result
    }

    private static func profileNumber(_ arguments: [String], provider: Provider, secondChatGPTPath: String?) -> Int? {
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

        let home = FileManager.default.homeDirectoryForCurrentUser
        let path = canonical(value)
        switch provider.id {
        case "agy":
            return (2...4).first { number in
                path == canonical(home.appendingPathComponent("AntigravityProfiles/\(number)/data").path)
            }
        case "claude":
            return path == canonical(home.appendingPathComponent("Library/Application Support/Claude 2/Desktop").path)
                ? 2 : nil
        case "codex":
            return path == secondChatGPTPath ? 2 : nil
        default:
            return nil
        }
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
