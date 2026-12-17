import AppKit

@main
@MainActor
final class DuetLauncher: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let number = Bundle.main.object(forInfoDictionaryKey: "DuetProfileNumber") as? Int,
              DuetProfiles.numbers.contains(number) else {
            finish("런처의 Duet 프로필 번호를 확인해 주세요.")
            return
        }
        Task {
            do {
                try await DuetProfiles.open(number)
                finish()
            } catch {
                finish(error.localizedDescription)
            }
        }
    }

    private func finish(_ message: String? = nil) {
        if let message {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = "Claude Duet을 열 수 없습니다."
            alert.informativeText = message
            alert.runModal()
        }
        NSApp.terminate(nil)
    }

    static func main() {
        let application = NSApplication.shared
        let launcher = DuetLauncher()
        application.delegate = launcher
        withExtendedLifetime(launcher) {
            application.run()
        }
    }
}
