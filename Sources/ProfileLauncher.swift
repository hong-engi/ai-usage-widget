import AppKit

@main
struct ProfileLauncher {
    @MainActor
    static func main() async {
        _ = NSApplication.shared
        let info = Bundle.main.infoDictionary
        let services = ["codex": "ChatGPT", "agy": "Antigravity", "claude": "Claude", "duet": "Claude Duet"]
        guard let service = info?["ProfileService"] as? String, let title = services[service],
              let number = info?["ProfileNumber"] as? Int, number > 0 else { return }
        do {
            if service == "duet" {
                guard DuetProfiles.numbers.contains(number) else { return }
                try await DuetProfiles.open(number)
                return
            }
            guard number > 1 else { return }
            let url = URL(fileURLWithPath: "/Applications/\(title).app")
            if let app = AccountProcesses.runningAccounts(for: service, in: url)[number] {
                if await AccountProfiles.focus(app, for: service, number: number, applicationURL: url) { return }
                if !app.isTerminated { throw CocoaError(.executableLoad) }
            }
            try await AccountProfiles.launch(service, number: number, applicationURL: url)
        } catch {
            NSApp.activate()
            NSAlert(error: error).runModal()
        }
    }
}
