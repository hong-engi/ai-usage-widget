import AppKit

@main
@MainActor
final class Claude3Launcher: NSObject, NSApplicationDelegate {
    private let claude = URL(fileURLWithPath: "/Applications/Claude.app", isDirectory: true)
    private let number = 3

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { await openProfile() }
    }

    private func openProfile() async {
        guard let identifier = Bundle(url: claude)?.bundleIdentifier else {
            finish("응용 프로그램 폴더에서 Claude.app을 찾을 수 없습니다.")
            return
        }

        if let running = AccountProcesses.runningAccounts(for: "claude", in: claude)[number] {
            if await AccountProcesses.focus(running) {
                finish()
                return
            }
            if !running.isTerminated {
                finish("Claude 3 창을 앞으로 가져올 수 없습니다.")
                return
            }
        }

        let profile = AccountProfiles.claudeDirectory(for: number)
        let desktop = profile.appendingPathComponent("Desktop", isDirectory: true)
        let code = profile.appendingPathComponent("Code", isDirectory: true)
        do {
            for folder in [profile, desktop, code] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            }
        } catch {
            finish(error.localizedDescription)
            return
        }

        let existing = Set(NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .map(\.processIdentifier))
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.addsToRecentItems = false
        configuration.arguments = ["--user-data-dir=\(desktop.path)"]
        configuration.environment = ["CLAUDE_CONFIG_DIR": code.path]
        do {
            let app = try await AccountProcesses.openApplication(at: claude, configuration: configuration)
            guard !existing.contains(app.processIdentifier) else {
                finish("macOS에서 세 번째 프로필의 새 창을 열 수 없습니다.")
                return
            }
            finish()
        } catch {
            finish(error.localizedDescription)
        }
    }

    private func finish(_ error: String? = nil) {
        if let error {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = "Claude 3을 열 수 없습니다."
            alert.informativeText = error
            alert.runModal()
        }
        NSApp.terminate(nil)
    }

    static func main() {
        let application = NSApplication.shared
        let launcher = Claude3Launcher()
        application.delegate = launcher
        withExtendedLifetime(launcher) {
            application.run()
        }
    }
}
