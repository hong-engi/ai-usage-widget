import AppKit

enum AccountProfiles {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static var python: String? {
        ["/usr/local/bin/python3", "/opt/homebrew/bin/python3", "/usr/bin/python3"]
            .first(where: FileManager.default.isExecutableFile(atPath:))
    }
    private static let support = home.appendingPathComponent("Library/Application Support", isDirectory: true)
    private static let root = support.appendingPathComponent("AI Usage Widget", isDirectory: true)
    private static let connectionsKey = "accountConnections"

    static var connections: [String: String] {
        UserDefaults.standard.dictionary(forKey: connectionsKey) as? [String: String] ?? [:]
    }

    static func save(_ connections: [String: String]) {
        UserDefaults.standard.set(connections, forKey: connectionsKey)
    }

    static func numbers(for providerID: String, legacyCount: Int) -> [Int] {
        let keys = Set(connections.keys).union(managed.keys)
        let configured = keys.compactMap { key -> Int? in
            guard key.hasPrefix(providerID), let number = Int(key.dropFirst(providerID.count)), number > 0 else { return nil }
            return number
        }
        return Set(Array(1...legacyCount) + configured).sorted()
    }

    static var managed: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "profileLauncherIDs") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "profileLauncherIDs") }
    }

    static var removed: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "removedProfiles") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "removedProfiles") }
    }

    @MainActor
    static func focus(_ app: NSRunningApplication, for id: String, number: Int, applicationURL: URL) async -> Bool {
        if await AccountProcesses.focus(app) { return true }
        guard id == "agy", !app.isTerminated else { return false }

        // Antigravity can stay running with all its windows closed. Its single-instance
        // handler opens a window in the process that owns the requested profile.
        try? await launch(id, number: number, applicationURL: applicationURL)
        return await AccountProcesses.focus(app)
    }

    @MainActor
    static func launch(_ id: String, number: Int, applicationURL: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        if id == "codex" && number == 1 {
            let desktop = AccountProfiles.defaultChatGPTData.path
            configuration.environment = ["CODEX_HOME": AccountProfiles.defaultCodexHome.path,
                                         "CODEX_ELECTRON_USER_DATA_PATH": desktop]
            configuration.arguments = ["--user-data-dir=\(desktop)"]
        }
        if number > 1 {
            switch id {
            case "codex":
                let profile = AccountProfiles.chatGPTDirectory(for: number)
                let desktop = profile.appendingPathComponent("Desktop", isDirectory: true)
                let cli = profile.appendingPathComponent("Codex", isDirectory: true)
                try AccountProfiles.createDirectory(desktop)
                try AccountProfiles.createDirectory(cli)
                configuration.arguments = ["--user-data-dir=\(desktop.path)"]
                configuration.environment = ["CODEX_HOME": cli.path, "CODEX_ELECTRON_USER_DATA_PATH": desktop.path]
            case "agy":
                let profile = AccountProfiles.antigravityDirectory(for: number)
                let data = profile.appendingPathComponent("data", isDirectory: true)
                let extensions = profile.appendingPathComponent("extensions", isDirectory: true)
                try AccountProfiles.createDirectory(data)
                try AccountProfiles.createDirectory(extensions)
                configuration.arguments = ["--user-data-dir=\(data.path)", "--extensions-dir=\(extensions.path)"]
                configuration.environment = ["HOME": profile.path, "AGY_CLI_FORCE_FILE_TOKEN_STORAGE": "1"]
            case "claude":
                let profile = AccountProfiles.claudeDirectory(for: number)
                let desktop = profile.appendingPathComponent("Desktop", isDirectory: true)
                let cli = profile.appendingPathComponent("Code", isDirectory: true)
                try AccountProfiles.createDirectory(desktop)
                try AccountProfiles.createDirectory(cli)
                configuration.arguments = ["--user-data-dir=\(desktop.path)"]
                configuration.environment = ["CLAUDE_CONFIG_DIR": cli.path]
            default:
                break
            }
        }
        _ = try await AccountProcesses.openApplication(at: applicationURL, configuration: configuration)
    }

    static let defaultChatGPTData = support.appendingPathComponent("Codex", isDirectory: true)
    static let defaultCodexHome = home.appendingPathComponent(".codex", isDirectory: true)

    static func chatGPTDirectory(for number: Int) -> URL {
        root.appendingPathComponent("ChatGPT/\(number)", isDirectory: true)
    }

    static func antigravityDirectory(for number: Int) -> URL {
        home.appendingPathComponent("AntigravityProfiles/\(number)", isDirectory: true)
    }

    static func claudeDirectory(for number: Int) -> URL {
        support.appendingPathComponent("Claude \(number)", isDirectory: true)
    }

    static func hasData(_ service: String, number: Int) -> Bool {
        let directory: URL
        switch service {
        case "codex": directory = chatGPTDirectory(for: number)
        case "agy": directory = antigravityDirectory(for: number)
        case "claude": directory = claudeDirectory(for: number)
        default: return false
        }
        let chrome = root.appendingPathComponent("Chrome/\(service)\(number)")
        return [directory, chrome].contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func createDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    @MainActor
    static func openInChrome(_ url: URL?, accountKey: String) async throws {
        let chromeID = "com.google.Chrome"
        guard let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: chromeID) else {
            throw ProfileError.chromeUnavailable
        }
        let folder = root.appendingPathComponent("Chrome/\(accountKey)", isDirectory: true)
        try createDirectory(folder)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.addsToRecentItems = false
        configuration.arguments = ["--user-data-dir=\(folder.path)", "--no-first-run", "--no-default-browser-check",
                                   "--disable-sync", "--new-window", url?.absoluteString ?? "about:blank"]
        _ = try await AccountProcesses.openApplication(at: chrome, configuration: configuration)
    }

    private enum ProfileError: LocalizedError {
        case chromeUnavailable

        var errorDescription: String? { "Google Chrome을 설치한 뒤 다시 시도해 주세요." }
    }
}
