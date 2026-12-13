import AppKit
import SwiftUI

struct Quota: Decodable {
    let title: String
    let percent: Double?
    let reset: Double?
    let amount: Double?
    let limit: Double?

    var resetDate: Date? { reset.map(Date.init(timeIntervalSince1970:)) }
    var isExpired: Bool { resetDate.map { $0 <= .now } ?? false }
    var isWeeklyDepleted: Bool {
        (title == "주간" || title.hasSuffix(" · 주간")) && percent == 0 && !isExpired
    }

    var value: String {
        if isExpired { return "갱신 대기" }
        if let percent {
            if percent > 0 && percent < 1 { return "<1%" }
            return "\(Int(percent.rounded(.down)))%"
        }
        if let amount {
            let remaining = amount.formatted(.number.precision(.fractionLength(0...1)))
            if let limit {
                return "\(remaining)/\(limit.formatted(.number.precision(.fractionLength(0...1))))"
            }
            return "\(remaining) 남음"
        }
        return "—"
    }
}

struct Reading: Decodable {
    let status: String
    let windows: [Quota]?
    let observed: Double?
    let source: String?
    let identity: AccountIdentity?

    var observedDate: Date? { observed.map(Date.init(timeIntervalSince1970:)) }
    var isStale: Bool { observedDate.map { Date.now.timeIntervalSince($0) > 1800 } ?? false }

    var statusText: String {
        switch status {
        case "claude_cache": return "Claude에서 설정 → 사용량을 열어 주세요."
        case "agy_login": return "Antigravity CLI 로그인 확인 필요"
        case "agy_profile": return "Antigravity 프로필 폴더를 찾을 수 없음"
        case "agy_install": return "Antigravity CLI를 찾을 수 없음"
        case "agy_offline": return "Antigravity 한도를 읽지 못함"
        case "agy_connection": return "인증 서버에 연결할 수 없음"
        case "agy_permission": return "CLI 접근 권한 오류"
        case "agy_status": return "CLI 로그인 상태를 읽지 못함"
        case "agy_timeout": return "CLI 응답 시간 초과"
        case "agy_no_quota": return "CLI가 한도 값을 반환하지 않음"
        case "collector_error": return "이 계정의 조회 응답을 처리하지 못함"
        case "codex_profile": return "ChatGPT 계정 프로필을 찾을 수 없음"
        case "codex_install": return "ChatGPT의 Codex CLI를 찾을 수 없음"
        case "codex_offline": return "ChatGPT 한도를 읽지 못함"
        default: return "사용량 데이터 없음"
        }
    }
}

struct Provider: Identifiable {
    let id: String
    let title: String
    let accounts: [String]
    let color: Color

    static let all: [Provider] = [
        Provider(id: "codex", title: "ChatGPT", accounts: ["ChatGPT", "ChatGPT 2"],
                 color: Color(red: 0.47, green: 0.87, blue: 0.76)),
        Provider(id: "agy", title: "Antigravity", accounts: (1...4).map { "Antigravity \($0)" },
                 color: Color(red: 0.65, green: 0.71, blue: 0.99)),
        Provider(id: "claude", title: "Claude", accounts: ["Claude", "Claude 2"],
                 color: Color(red: 0.99, green: 0.71, blue: 0.49)),
    ]
}

@MainActor
final class UsageModel: ObservableObject {
    @Published private(set) var data: [String: Reading] = [:]
    @Published private(set) var refreshing = false
    @Published private(set) var lastRefresh: Date?
    @Published private(set) var error: String?
    private var accountEditor: NSWindow?

    func showAccountEditor(account: String, identity: AccountIdentity, save: @escaping (AccountIdentity) -> Void) {
        if let accountEditor, accountEditor.isVisible {
            NSApp.activate()
            accountEditor.makeKeyAndOrderFront(nil)
            return
        }

        let size = NSSize(width: 385, height: 150)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "\(account) 계정 정보"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AccountEditorView(
            identity: identity,
            cancel: { [weak window] in window?.close() },
            save: { [weak window] identity in
                save(identity)
                window?.close()
            }
        ))
        window.setContentSize(size)
        window.center()
        accountEditor = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func refresh() {
        guard !refreshing else { return }
        guard let script = Bundle.main.url(forResource: "usage", withExtension: "py"),
              let python = ["/usr/local/bin/python3", "/opt/homebrew/bin/python3", "/usr/bin/python3"]
                .first(where: FileManager.default.isExecutableFile(atPath:)) else {
            error = "Python 3 또는 사용량 모듈을 찾을 수 없습니다."
            return
        }

        refreshing = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: python)
            process.arguments = ["-I", "-B", script.path]
            process.currentDirectoryURL = FileManager.default.temporaryDirectory
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            let result = Result {
                try process.run()
                let bytes = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return try JSONDecoder().decode([String: Reading].self, from: bytes)
            }
            Task { @MainActor in
                guard let self else { return }
                self.refreshing = false
                switch result {
                case .success(let data):
                    self.data = data
                    self.lastRefresh = .now
                    self.error = nil
                case .failure:
                    self.error = "이번 조회가 실패했습니다."
                }
            }
        }
    }
}

struct AccountIdentity: Codable {
    var name: String
    var email: String
}

private struct AccountEditorView: View {
    @State var identity: AccountIdentity
    let cancel: () -> Void
    let save: (AccountIdentity) -> Void
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("표시 이름")
                    TextField("표시 이름", text: $identity.name)
                        .labelsHidden()
                        .focused($nameFocused)
                }
                GridRow {
                    Text("이메일")
                    TextField("이메일", text: $identity.email)
                        .labelsHidden()
                }
            }
            HStack {
                Spacer()
                Button("취소", action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("저장", action: saveIdentity)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 385, height: 150)
        .onAppear { nameFocused = true }
    }

    private func saveIdentity() {
        save(AccountIdentity(
            name: identity.name.trimmingCharacters(in: .whitespacesAndNewlines),
            email: identity.email.trimmingCharacters(in: .whitespacesAndNewlines)
        ))
    }
}

struct DesktopWidget: View {
    @ObservedObject var model: UsageModel
    @State private var selected: String?
    @State private var copied: String?
    @AppStorage("accountIdentities") private var storedIdentities = Data()

    private var identities: [String: AccountIdentity] {
        (try? JSONDecoder().decode([String: AccountIdentity].self, from: storedIdentities)) ?? [:]
    }

    private let ink = Color(red: 0.09, green: 0.11, blue: 0.15)
    private let dim = Color(red: 0.69, green: 0.73, blue: 0.79)

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Provider.all) { provider in
                        section(for: provider)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
            }
            .scrollIndicators(.visible)
            footer
        }
        .frame(width: 432, height: 688)
        .foregroundStyle(.white)
        .background(ink, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .strokeBorder(.white.opacity(0.15), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .padding(7)
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("AI 사용량").font(.system(size: 26, weight: .semibold))
                Text("계정별 남은 한도").font(.system(size: 12)).foregroundStyle(dim)
            }
            Spacer()
            Button(action: model.refresh) {
                Image(systemName: model.refreshing ? "hourglass" : "arrow.clockwise")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 34, height: 34)
                    .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain)
            .disabled(model.refreshing)
            .help("지금 새로고침")
            .accessibilityLabel("지금 새로고침")
        }
        .padding(.horizontal, 18)
        .padding(.top, 17)
        .padding(.bottom, 13)
    }

    private func section(for provider: Provider) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(provider.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(provider.color)
                .padding(.horizontal, 3)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(provider.accounts.enumerated()), id: \.offset) { index, name in
                account(name, provider: provider, number: index + 1)
            }
        }
    }

    private func account(_ name: String, provider: Provider, number: Int) -> some View {
        let key = "\(provider.id)\(number)"
        let reading = model.data[key]
        let reportedWindows = reading?.windows ?? []
        let windows = provider.id == "agy" ? antigravityWindows(reportedWindows) : reportedWindows
        let weeklyDepleted = windows.contains(where: \.isWeeklyDepleted)
        let isOpen = selected == key
        let identity = accountIdentity(key)
        let displayName = identity.name.isEmpty ? name : identity.name
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        selected = isOpen ? nil : key
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8, weight: .semibold)).foregroundStyle(dim)
                        Text(displayName).font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                        if displayName != name {
                            Text(name).font(.system(size: 10)).foregroundStyle(dim)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if !isOpen {
                            ForEach(Array(windows.prefix(2).enumerated()), id: \.offset) { _, window in
                                summary(window, tint: weeklyDepleted ? dim : provider.color)
                            }
                        }
                    }
                    .frame(minHeight: 31)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    editIdentity(key, account: name)
                } label: {
                    Image(systemName: "pencil").frame(width: 20, height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(dim)
                .help("이름과 이메일 수정")
                .accessibilityLabel("\(name) 이름과 이메일 수정")

                Button("열기") { openAccount(name, provider: provider, number: number) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(weeklyDepleted)
                    .help(weeklyDepleted ? "주간 한도 소진" : "\(name) 열기")
                    .accessibilityLabel("\(name) 열기")
            }
            HStack(spacing: 6) {
                if !identity.email.isEmpty {
                    Text(identity.email).foregroundStyle(dim)
                        .lineLimit(1).help(identity.email)
                } else {
                    Button("이메일 입력") { editIdentity(key, account: name) }
                        .buttonStyle(.link)
                }
                Spacer(minLength: 0)
                if weeklyDepleted {
                    Text("주간 소진").foregroundStyle(.orange)
                } else if windows.isEmpty {
                    Text(reading?.statusText ?? (model.refreshing ? "조회 중" : "조회 대기"))
                        .foregroundStyle(dim).lineLimit(1)
                } else if reading?.isStale == true {
                    Text("이전 기록").foregroundStyle(.orange)
                }
            }
            .font(.system(size: 10))
            if isOpen {
                if !windows.isEmpty {
                    Divider().overlay(.white.opacity(0.1))
                    ForEach(Array(windows.enumerated()), id: \.offset) { _, window in
                        detail(window, tint: provider.color, source: reading?.source)
                    }
                    if let date = reading?.observedDate {
                        Text("기록 \(date.formatted(.dateTime.month().day().hour().minute()))")
                            .font(.system(size: 10)).foregroundStyle(dim)
                    }
                } else if reading?.status == "agy_login" {
                    Button(copied == key ? "복사됨. 터미널에서 실행하세요." : "이 계정의 CLI 로그인 명령 복사") {
                        copyLogin(number)
                        copied = key
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 7)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
    }

    private func accountIdentity(_ key: String) -> AccountIdentity {
        let automatic = model.data[key]?.identity
        let edited = identities[key]
        return AccountIdentity(
            name: edited.flatMap { $0.name.isEmpty ? nil : $0.name } ?? automatic?.name ?? "",
            email: edited.flatMap { $0.email.isEmpty ? nil : $0.email } ?? automatic?.email ?? ""
        )
    }

    private func editIdentity(_ key: String, account: String) {
        let storage = $storedIdentities
        model.showAccountEditor(account: account, identity: accountIdentity(key)) { edited in
            var updated = (try? JSONDecoder().decode([String: AccountIdentity].self, from: storage.wrappedValue)) ?? [:]
            updated[key] = edited
            if let encoded = try? JSONEncoder().encode(updated) {
                storage.wrappedValue = encoded
            }
        }
    }

    private func openAccount(_ account: String, provider: Provider, number: Int) {
        let launcher = provider.id == "agy" ? "anti\(number)" : account
        let url = URL(fileURLWithPath: "/Applications/\(launcher).app")
        guard FileManager.default.fileExists(atPath: url.path) else {
            showLaunchError(launcher)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            guard error != nil else { return }
            Task { @MainActor in showLaunchError(launcher) }
        }
    }

    private func showLaunchError(_ launcher: String) {
        let alert = NSAlert()
        alert.messageText = "\(launcher).app을 열 수 없습니다"
        alert.informativeText = "응용 프로그램 폴더의 런처를 확인해 주세요."
        NSApp.activate()
        alert.runModal()
    }

    private func antigravityWindows(_ windows: [Quota]) -> [Quota] {
        ["5시간", "주간"].compactMap { period in
            let matches = windows.filter { $0.title.hasSuffix(" · \(period)") }
            let current = matches.filter { !$0.isExpired }
            let candidates = current.isEmpty ? matches : current
            guard let tightest = candidates.min(by: { ($0.percent ?? 101) < ($1.percent ?? 101) }) else {
                return nil
            }
            return Quota(title: period, percent: tightest.percent, reset: tightest.reset,
                         amount: tightest.amount, limit: tightest.limit)
        }
    }

    private func summary(_ window: Quota, tint: Color) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(window.value)
                .font(.system(size: window.isExpired ? 10 : 15, weight: .semibold, design: .monospaced))
                .foregroundStyle(window.percent.map { $0 <= 15 && !window.isExpired } == true ? .orange : tint)
                .lineLimit(1)
            Text(window.title.replacingOccurrences(of: " Models", with: "", options: .caseInsensitive))
                .font(.system(size: 9)).foregroundStyle(dim)
                .lineLimit(1)
        }
        .frame(width: 76, alignment: .trailing)
        .accessibilityElement(children: .combine)
    }

    private func detail(_ window: Quota, tint: Color, source: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(window.title).font(.system(size: 11)).lineLimit(2)
                Spacer()
                Text(window.value).font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(tint)
            }
            if let value = window.percent, !window.isExpired {
                ProgressView(value: value / 100)
                    .progressViewStyle(.linear)
                    .tint(value <= 15 ? .orange : tint)
                    .accessibilityLabel("남은 한도")
            }
            if let date = window.resetDate {
                Text("초기화 \(date.formatted(.dateTime.month().day().weekday(.abbreviated).hour().minute()))")
                    .font(.system(size: 10)).foregroundStyle(dim)
            } else if source == "Claude Desktop" {
                Text("초기화 시각 기록 없음").font(.system(size: 10)).foregroundStyle(dim)
            }
        }
    }

    private var footer: some View {
        HStack {
            Text(model.error ?? "5분마다 새로고침")
            Spacer()
            if model.refreshing {
                Text("조회 중")
            } else if let date = model.lastRefresh {
                Text("조회 \(date.formatted(.dateTime.hour().minute()))")
            }
        }
        .font(.system(size: 10))
        .foregroundStyle(dim)
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
    }

    private func copyLogin(_ number: Int) {
        let userDir = FileManager.default.homeDirectoryForCurrentUser
        let binary = userDir.appendingPathComponent(".local/bin/agy").path
        var arguments = ["/usr/bin/env", "AGY_CLI_DISABLE_AUTO_UPDATE=1"]
        if number > 1 {
            let profile = userDir.appendingPathComponent("AntigravityProfiles/\(number)").path
            arguments += ["HOME=\(profile)", "AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1"]
        }
        arguments += [binary, "login"]
        let command = "cd ~ && " + arguments.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
    }
}

@MainActor
final class WidgetApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let model = UsageModel()
    private var panel: NSPanel!
    private var statusItem: NSStatusItem!
    private var timer: Timer?
    private var pinItem: NSMenuItem!
    private var showItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        let content = NSHostingView(rootView: DesktopWidget(model: model))
        let size = NSSize(width: 446, height: 702)
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
        panel = NSPanel(contentRect: NSRect(x: screen.maxX - size.width - 14,
                                           y: max(screen.minY, screen.maxY - size.height - 15),
                                           width: size.width, height: size.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "AI 사용량 위젯"
        panel.contentView = content
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        panel.setFrameAutosaveName("AIUsageWidgetWindow")
        panel.orderFrontRegardless()

        let menu = NSMenu()
        menu.delegate = self
        showItem = menu.addItem(withTitle: "바탕화면 위젯 숨기기", action: #selector(toggleWindow), keyEquivalent: "")
        pinItem = menu.addItem(withTitle: "항상 위에 표시", action: #selector(togglePin), keyEquivalent: "")
        menu.addItem(withTitle: "사용량 새로고침", action: #selector(refresh), keyEquivalent: "r")
        menu.addItem(.separator())
        menu.addItem(withTitle: "종료", action: #selector(quit), keyEquivalent: "q")
        for item in menu.items where !item.isSeparatorItem { item.target = self }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "chart.bar.fill", accessibilityDescription: "AI 사용량")
        statusItem.menu = menu
        model.refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.model.refresh() }
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        showItem.title = panel.isVisible ? "바탕화면 위젯 숨기기" : "바탕화면 위젯 보이기"
        pinItem.state = panel.level == .floating ? .on : .off
    }

    @objc private func toggleWindow() {
        if panel.isVisible { panel.orderOut(nil) }
        else { panel.orderFrontRegardless() }
    }

    @objc private func togglePin() {
        panel.level = panel.level == .floating
            ? NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1) : .floating
        panel.orderFrontRegardless()
    }

    @objc private func refresh() { model.refresh() }
    @objc private func quit() { NSApp.terminate(nil) }
}

@main
struct WidgetMain {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let controller = WidgetApp()
        application.delegate = controller
        withExtendedLifetime(controller) {
            application.run()
        }
    }
}
