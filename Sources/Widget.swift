import AppKit
import SwiftUI

struct Quota: Decodable {
    let title: String
    let percent: Double?
    let reset: Double?
    let amount: Double?
    let limit: Double?

    var resetDate: Date? { reset.map(Date.init(timeIntervalSince1970:)) }
    var isExpired: Bool { isExpired(at: .now) }
    var isLow: Bool { percent.map { $0 < 15 } ?? false }
    var isFiveHour: Bool { title == "5시간" || title.hasSuffix(" · 5시간") }
    var displayOrder: Int {
        if title == "주간" || title.hasSuffix(" · 주간") { return 0 }
        if isFiveHour { return 1 }
        return 2
    }
    var isWeeklyDepleted: Bool { displayOrder == 0 && percent == 0 && !isExpired }

    func isExpired(at date: Date) -> Bool {
        resetDate.map { $0 <= date } ?? false
    }

    func value(at date: Date) -> String {
        if isExpired(at: date) { return "갱신 대기" }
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

private struct ResetCountdown: TimelineSchedule {
    let resetDate: Date
    private let visibilityInterval: TimeInterval

    init(resetDate: Date, window: Quota) {
        self.resetDate = resetDate
        if window.isFiveHour {
            visibilityInterval = 3_600
        } else {
            visibilityInterval = window.isLow ? .infinity : 86_400
        }
    }

    func text(at date: Date) -> String? {
        let remaining = resetDate.timeIntervalSince(date)
        guard remaining > 0, remaining <= visibilityInterval else { return nil }
        let seconds = Int(ceil(remaining))

        switch precision(for: seconds) {
        case 3_600: return "\(seconds / 86_400)일 \((seconds % 86_400) / 3_600)시간"
        case 60: return "\(seconds / 3_600)시간 \((seconds % 3_600) / 60)분"
        default:
            if seconds < 60 { return "\(seconds)초" }
            return "\(seconds / 60)분 \(seconds % 60)초"
        }
    }

    func entries(from startDate: Date, mode: Mode) -> some Sequence<Date> {
        sequence(first: startDate) { date in
            let remaining = resetDate.timeIntervalSince(date)
            if remaining > visibilityInterval {
                return resetDate.addingTimeInterval(-visibilityInterval)
            }
            let seconds = Int(ceil(remaining))
            guard seconds > 0 else { return nil }

            let step = precision(for: seconds)
            let next = max(0, (seconds / step) * step - 1)
            return resetDate.addingTimeInterval(-Double(next))
        }
    }

    private func precision(for seconds: Int) -> Int {
        if seconds >= 86_400 { return 3_600 }
        if seconds >= 3_600 { return 60 }
        return 1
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
    var applicationURL: URL { URL(fileURLWithPath: "/Applications/\(title).app") }

    static let all: [Provider] = [
        Provider(id: "codex", title: "ChatGPT", accounts: ["ChatGPT", "ChatGPT 2"]),
        Provider(id: "agy", title: "Antigravity", accounts: (1...4).map { "Antigravity \($0)" }),
        Provider(id: "claude", title: "Claude", accounts: ["Claude", "Claude 2"]),
    ]

    func launcherURL(for number: Int) -> URL {
        let name = id == "agy" ? "anti\(number)" : accounts[number - 1]
        return URL(fileURLWithPath: "/Applications/\(name).app")
    }
}

@MainActor
final class UsageModel: ObservableObject {
    @Published private(set) var data: [String: Reading] = [:]
    @Published private(set) var refreshing = false
    @Published private(set) var lastRefresh: Date?
    @Published private(set) var error: String?
    private var accountEditor: NSWindow?
    @Published private(set) var runningAccounts: Set<String> = []
    @Published private(set) var openingAccounts: Set<String> = []

    func refreshRunningAccounts() {
        runningAccounts = Set(AccountProcesses.runningAccounts().keys)
    }

    func openAccount(_ key: String, provider: Provider, number: Int) {
        guard !openingAccounts.contains(key) else { return }
        if let running = AccountProcesses.runningAccounts(for: [provider])[key] {
            if running.isHidden { _ = running.unhide() }
            NSApp.yieldActivation(to: running)
            if running.activate(options: [.activateAllWindows]) {
                refreshRunningAccounts()
                return
            }
            guard running.isTerminated else {
                showAccountError("\(provider.accounts[number - 1]) 창을 열 수 없습니다.")
                return
            }
        }

        let url = provider.launcherURL(for: number)
        let errorTitle = "\(url.lastPathComponent)을 열 수 없습니다."
        guard FileManager.default.fileExists(atPath: url.path) else {
            showAccountError(errorTitle, detail: "응용 프로그램 폴더의 런처를 확인해 주세요.")
            return
        }

        openingAccounts.insert(key)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            Task { @MainActor in
                defer {
                    self.openingAccounts.remove(key)
                    self.refreshRunningAccounts()
                }
                if let error {
                    self.showAccountError(errorTitle, detail: error.localizedDescription)
                    return
                }
                // A launcher can exit before its profile appears in NSWorkspace.
                for _ in 0..<30 {
                    if AccountProcesses.runningAccounts(for: [provider])[key] != nil { return }
                    try? await Task.sleep(for: .milliseconds(500))
                }
                if AccountProcesses.runningAccounts(for: [provider])[key] == nil {
                    self.showAccountError("실행 중인 \(provider.accounts[number - 1]) 프로필을 확인할 수 없습니다.")
                }
            }
        }
    }

    func terminateAccount(_ key: String, name: String, provider: Provider) {
        guard let original = AccountProcesses.runningAccounts(for: [provider])[key],
              let launchDate = original.launchDate else {
            refreshRunningAccounts()
            return
        }
        let alert = NSAlert()
        alert.messageText = "\(name) 종료"
        alert.informativeText = "진행 중인 작업이 있다면 앱에서 저장한 뒤 종료하세요."
        alert.addButton(withTitle: "취소")
        alert.addButton(withTitle: "종료")
        NSApp.activate()
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        if let current = AccountProcesses.runningAccounts(for: [provider])[key],
           current.processIdentifier == original.processIdentifier,
           current.launchDate == launchDate,
           !current.terminate(), !current.isTerminated {
            showAccountError("\(name)을 종료할 수 없습니다.")
        }
        refreshRunningAccounts()
    }

    private func showAccountError(_ title: String, detail: String? = nil) {
        let alert = NSAlert()
        alert.messageText = title
        if let detail { alert.informativeText = detail }
        NSApp.activate()
        alert.runModal()
    }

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
                    depletedSection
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
        .onAppear(perform: model.refreshRunningAccounts)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            model.refreshRunningAccounts()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            model.refreshRunningAccounts()
        }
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
        let rows = provider.accounts.enumerated().filter { !isDepleted(provider, number: $0.offset + 1) }
        return VStack(alignment: .leading, spacing: 5) {
            if !rows.isEmpty {
                sectionTitle(provider.title)
                ForEach(rows, id: \.offset) { index, name in
                    account(name, provider: provider, number: index + 1)
                }
            }
        }
    }

    private var depletedSection: some View {
        let hasDepleted = Provider.all.contains { provider in
            provider.accounts.indices.contains { isDepleted(provider, number: $0 + 1) }
        }
        return VStack(alignment: .leading, spacing: 5) {
            if hasDepleted {
                sectionTitle("주간 소진")
                ForEach(Provider.all) { provider in
                    let rows = provider.accounts.enumerated().filter { isDepleted(provider, number: $0.offset + 1) }
                    ForEach(rows, id: \.offset) { index, name in
                        account(name, provider: provider, number: index + 1)
                    }
                }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(dim)
            .padding(.horizontal, 3)
            .accessibilityAddTraits(.isHeader)
    }

    private func displayWindows(_ reading: Reading?, provider: Provider) -> [Quota] {
        let windows = reading?.windows ?? []
        let visible = provider.id == "agy" ? antigravityWindows(windows) : windows
        return visible.sorted { $0.displayOrder < $1.displayOrder }
    }

    private func isDepleted(_ provider: Provider, number: Int) -> Bool {
        displayWindows(model.data["\(provider.id)\(number)"], provider: provider)
            .contains(where: \.isWeeklyDepleted)
    }

    private func account(_ name: String, provider: Provider, number: Int) -> some View {
        let key = "\(provider.id)\(number)"
        let reading = model.data[key]
        let windows = displayWindows(reading, provider: provider)
        let weeklyDepleted = windows.contains(where: \.isWeeklyDepleted)
        let isOpen = selected == key
        let identity = accountIdentity(key)
        let displayName = identity.name.isEmpty ? "계정 \(number)" : identity.name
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
                        Spacer(minLength: 0)
                        if !isOpen {
                            ForEach(Array(windows.prefix(2).enumerated()), id: \.offset) { _, window in
                                summary(window)
                            }
                        }
                    }
                    .frame(minHeight: 31)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isOpen ? "접기" : "자세히 보기")

                Button {
                    editIdentity(key, account: name)
                } label: {
                    Image(systemName: "pencil").frame(width: 20, height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(dim)
                .help("이름과 이메일 수정")
                .accessibilityLabel("\(displayName) 이름과 이메일 수정")

                VStack(spacing: 2) {
                    Button {
                        model.openAccount(key, provider: provider, number: number)
                    } label: {
                        Image(systemName: "arrow.up.right.square").frame(width: 14)
                    }
                    .disabled(model.openingAccounts.contains(key))
                    .help("열기")
                    .accessibilityLabel("\(displayName) 열기")

                    Button {
                        model.terminateAccount(key, name: name, provider: provider)
                    } label: {
                        Image(systemName: "power").frame(width: 14)
                    }
                    .disabled(!model.runningAccounts.contains(key) || model.openingAccounts.contains(key))
                    .help("종료")
                    .accessibilityLabel("\(displayName) 종료")
                }
                .font(.system(size: 10, weight: .medium))
                .buttonStyle(.bordered)
                .controlSize(.small)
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
                Divider().overlay(.white.opacity(0.1))
                Text(name)
                    .font(.system(size: 10)).foregroundStyle(dim)
                    .lineLimit(1)
                if !windows.isEmpty {
                    ForEach(Array(windows.enumerated()), id: \.offset) { _, window in
                        detail(window, source: reading?.source)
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
        .opacity(weeklyDepleted ? 0.75 : 1)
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

    private func summary(_ window: Quota) -> some View {
        quotaTimeline(window) { now, countdown in
            let expired = window.isExpired(at: now)
            let color = remainingColor(window.percent, expired: expired)
            VStack(alignment: .trailing, spacing: 2) {
                Text(window.value(at: now))
                    .font(.system(size: expired ? 10 : 15, weight: .semibold, design: .monospaced))
                    .foregroundStyle(color)
                    .lineLimit(1)
                Text(window.title.replacingOccurrences(of: " Models", with: "", options: .caseInsensitive))
                    .font(.system(size: 9)).foregroundStyle(dim)
                    .lineLimit(1)
                if let value = window.percent, !expired {
                    quotaBar(value, color: color, height: 3)
                }
                if let countdown {
                    countdownLabel(countdown)
                } else if window.isLow && window.resetDate == nil {
                    Text("초기화 시각 없음").font(.system(size: 9)).foregroundStyle(dim)
                        .lineLimit(1)
                }
            }
            .frame(width: 76, alignment: .trailing)
            .accessibilityElement(children: .combine)
        }
    }

    private func detail(_ window: Quota, source: String?) -> some View {
        quotaTimeline(window) { now, countdown in
            let expired = window.isExpired(at: now)
            let color = remainingColor(window.percent, expired: expired)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(window.title).font(.system(size: 11)).lineLimit(2)
                    Spacer()
                    Text(window.value(at: now))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(color)
                }
                if let value = window.percent, !expired {
                    quotaBar(value, color: color, height: 5)
                }
                if let date = window.resetDate {
                    HStack {
                        Text("초기화 \(date.formatted(.dateTime.month().day().weekday(.abbreviated).hour().minute()))")
                            .font(.system(size: 10)).foregroundStyle(dim)
                        if let countdown {
                            Spacer()
                            countdownLabel(countdown)
                        }
                    }
                } else if source == "Claude Desktop" {
                    Text("초기화 시각 기록 없음").font(.system(size: 10)).foregroundStyle(dim)
                }
            }
        }
    }

    @ViewBuilder
    private func quotaTimeline<Content: View>(
        _ window: Quota,
        @ViewBuilder content: @escaping (Date, String?) -> Content
    ) -> some View {
        let now = Date.now
        if let resetDate = window.resetDate, resetDate > now {
            let countdown = ResetCountdown(resetDate: resetDate, window: window)
            TimelineView(countdown) { context in
                content(context.date, countdown.text(at: context.date))
            }
        } else {
            content(now, nil)
        }
    }

    private func countdownLabel(_ countdown: String) -> some View {
        Text("\(countdown) 후")
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .foregroundStyle(.orange)
            .lineLimit(1)
            .help("초기화까지 \(countdown)")
            .accessibilityLabel("초기화까지 \(countdown)")
    }

    private func remainingColor(_ percent: Double?, expired: Bool) -> Color {
        guard let remaining = percent, !expired else { return dim }
        if remaining <= 20 { return Color(red: 1, green: 0.48, blue: 0.48) }
        if remaining <= 50 { return Color(red: 1, green: 0.76, blue: 0.38) }
        return Color(red: 0.49, green: 0.86, blue: 0.65)
    }

    private func quotaBar(_ value: Double, color: Color, height: CGFloat) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.11))
                Capsule().fill(color)
                    .frame(width: geometry.size.width * value / 100)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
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
