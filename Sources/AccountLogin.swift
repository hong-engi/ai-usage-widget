import AppKit
import SwiftUI

@MainActor
final class AccountLogin: ObservableObject {
    private struct Event: Decodable {
        let url: URL?
        let manual: Bool?
        let reading: Reading?
    }

    @Published var reading: Reading?
    @Published var message = ""
    @Published var busy = false
    @Published var needsCode = false
    @Published var code = ""
    private var process: Process?
    private var input: Pipe?

    func cancel() {
        if let process, process.isRunning { process.terminate() }
        process = nil
        input = nil
        needsCode = false
        code = ""
        busy = false
    }

    func submitCode() {
        let value = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let input else { return }
        do {
            try input.fileHandleForWriting.write(contentsOf: Data((value + "\n").utf8))
            needsCode = false
            code = ""
            message = "사용량 확인 중…"
        } catch {
            cancel()
            message = "인증이 만료되었습니다. 다시 로그인해 주세요."
        }
    }

    func start(key: String, login: Bool) async {
        guard !busy else { return }
        guard let python = AccountProfiles.python,
              let script = Bundle.main.url(forResource: "login", withExtension: "py") else {
            message = "Python 3와 위젯 설치 상태를 확인해 주세요."
            return
        }
        let task = Process()
        let output = Pipe()
        let input = Pipe()
        task.executableURL = URL(fileURLWithPath: python)
        task.arguments = ["-I", "-B", script.path, login ? "login" : "check", key]
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        task.standardInput = input
        task.currentDirectoryURL = FileManager.default.temporaryDirectory
        self.input = input
        process = task
        busy = true
        reading = nil
        message = login ? "전용 Chrome 로그인 준비 중…" : "계정과 사용량 확인 중…"
        defer {
            if process === task { cancel() }
        }
        do {
            try task.run()
            for try await line in output.fileHandleForReading.bytes.lines {
                guard process === task else { return }
                let event = try JSONDecoder().decode(Event.self, from: Data(line.utf8))
                if let url = event.url {
                    try await AccountProfiles.openInChrome(url, accountKey: key)
                    guard process === task else { return }
                    needsCode = event.manual == true
                    message = needsCode ? "Chrome에서 받은 인증 코드를 입력하세요." : "Chrome에서 로그인을 마치면 자동으로 확인합니다."
                }
                if let result = event.reading {
                    reading = result
                    message = result.status == "ok" ? "" : result.statusText
                    return
                }
            }
            if process === task { message = "연결하지 못했습니다. 설치 상태와 로그인을 확인하고 다시 시도하세요." }
        } catch {
            if process === task { message = error.localizedDescription }
        }
    }
}
