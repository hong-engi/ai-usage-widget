import AppKit
import SwiftUI

struct Quota: Decodable {
    private static let depletedPercent = 2.0

    let title: String
    let percent: Double?
    let reset: Double?
    let amount: Double?
    let limit: Double?

    var resetDate: Date? { reset.map(Date.init(timeIntervalSince1970:)) }
    var isExpired: Bool { isExpired(at: .now) }
    var isLow: Bool { percent.map { $0 < 15 } ?? false }
    var isWeekly: Bool { title == "주간" || title.hasSuffix(" · 주간") }
    var isFiveHour: Bool { title == "5시간" || title.hasSuffix(" · 5시간") }
    var remaining: Double? { percent ?? amount }
    var usedValue: String? {
        if let percent {
            return (1 - percent / 100).formatted(.percent.precision(.fractionLength(0...2)))
        }
        if let amount, let limit, amount <= limit {
            return (limit - amount).formatted(.number.precision(.fractionLength(0...1)))
        }
        return nil
    }
    var displayOrder: Int {
        if isWeekly { return 0 }
        if isFiveHour { return 1 }
        return 2
    }
    var isDepleted: Bool { isDepleted(at: .now) }

    func remainingTimeFraction(at date: Date) -> Double? {
        guard let resetDate, isWeekly || isFiveHour else { return nil }
        let duration: TimeInterval = isWeekly ? 7 * 86_400 : 5 * 3_600
        let remaining = resetDate.timeIntervalSince(date)
        guard remaining > 0, remaining <= duration else { return nil }
        return remaining / duration
    }

    func isExpired(at date: Date) -> Bool {
        resetDate.map { $0 <= date } ?? false
    }

    func isDepleted(at date: Date) -> Bool {
        !isExpired(at: date) && (percent.map { $0 < Self.depletedPercent } ?? (amount == 0))
    }

    func value(at date: Date, rounding: FloatingPointRoundingRule = .down) -> String {
        if isExpired(at: date) { return "갱신 대기" }
        if let percent {
            if percent > 0 && percent < 1 { return "<1%" }
            let rounded = percent.rounded(rounding)
            if percent < Self.depletedPercent && rounded >= Self.depletedPercent {
                return "<\(Int(Self.depletedPercent))%"
            }
            return "\(Int(rounded))%"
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
            visibilityInterval = window.isLow ? .infinity : (window.isWeekly ? 3 : 1) * 86_400
        }
    }

    func text(at date: Date, onlyWhenVisible: Bool = true) -> String? {
        let remaining = resetDate.timeIntervalSince(date)
        guard remaining > 0, !onlyWhenVisible || remaining <= visibilityInterval else { return nil }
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
    let login: String?
    let desktopIdentity: AccountIdentity?

    var observedDate: Date? { observed.map(Date.init(timeIntervalSince1970:)) }
    var isStale: Bool { isStale(at: .now) }

    func isStale(at date: Date) -> Bool {
        observedDate.map { date.timeIntervalSince($0) > 1800 } ?? false
    }

    var statusText: String {
        switch status {
        case "claude_cache": return "Claude에서 설정 → 사용량을 열어 주세요."
        case "claude_code_login": return "Claude Code 로그인이 필요합니다."
        case "claude_code_install": return "Claude Code를 찾을 수 없습니다."
        case "claude_code_offline": return "Claude Code에서 사용량을 읽지 못했습니다."
        case "setup_account_mismatch": return "설정한 이메일과 로그인한 계정이 다릅니다."
        case "setup_identity_unknown": return "로그인한 계정의 이메일을 확인할 수 없습니다."
        case "agy_login": return "Antigravity CLI 로그인 확인 필요"
        case "agy_identity": return "CLI 로그인 이메일을 확인할 수 없음"
        case "agy_account_mismatch": return "데스크톱과 CLI 로그인 계정이 다름"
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
    var applicationURL: URL {
        id == "duet" ? DuetProfiles.applicationURL : URL(fileURLWithPath: "/Applications/\(title).app")
    }
    var percentRounding: FloatingPointRoundingRule { id == "agy" ? .toNearestOrAwayFromZero : .down }

    func isLabeledUltra(_ customName: String?) -> Bool {
        guard id == "claude", let customName else { return false }
        return customName.range(of: #"(?:^|[^\p{L}\p{N}])(?:ULTRA|울트라)(?:$|[^\p{L}\p{N}])"#,
                                options: [.regularExpression, .caseInsensitive]) != nil
    }

    static let claude = Provider(id: "claude", title: "Claude", accounts: ["Claude", "Claude 2", "Claude 3"])
    static let duet = Provider(id: "duet", title: "Claude Duet", accounts: DuetProfiles.numbers.map { "Claude Duet \($0)" })
    static let all: [Provider] = [
        Provider(id: "codex", title: "ChatGPT", accounts: ["ChatGPT", "ChatGPT 2"]),
        Provider(id: "agy", title: "Antigravity", accounts: (1...4).map { "Antigravity \($0)" }),
        claude,
    ]

    var numbers: [Int] { AccountProfiles.numbers(for: id, legacyCount: accounts.count) }

    func accountName(_ number: Int) -> String {
        accounts.indices.contains(number - 1) ? accounts[number - 1] : "\(title) \(number)"
    }

    func launcherURL(for number: Int) -> URL {
        let name = id == "agy" ? "anti\(number)" : accountName(number)
        return URL(fileURLWithPath: "/Applications/\(name).app")
    }

    var canOpen: Bool {
        FileManager.default.fileExists(atPath: applicationURL.path)
    }

    @MainActor
    func launch(_ number: Int) async throws {
        let launcher = launcherURL(for: number)
        if id == "codex" && number == 2 && FileManager.default.fileExists(atPath: launcher.path)
            && !FileManager.default.isExecutableFile(atPath: launcher.appendingPathComponent("Contents/MacOS/Codex2").path) {
            throw CocoaError(.fileReadCorruptFile)
        }
        if number > 1, number <= accounts.count, FileManager.default.fileExists(atPath: launcher.path) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            _ = try await AccountProcesses.openApplication(at: launcher, configuration: configuration)
            return
        }

        try await AccountProfiles.launch(id, number: number, applicationURL: applicationURL)
    }

    func displayWindows(_ reading: Reading?, at now: Date = .now) -> [Quota] {
        let windows = reading?.windows ?? []
        let visible = id == "agy" ? antigravityWindows(windows, at: now) : windows
        return visible.sorted { $0.displayOrder < $1.displayOrder }
    }

    func compactQuotas(_ reading: Reading?, at now: Date) -> (fiveHour: Quota, weekly: Quota)? {
        guard reading?.status == "ok" else { return nil }
        let windows = displayWindows(reading, at: now).filter { ($0.isWeekly || $0.isFiveHour) && !$0.isExpired(at: now) }
        guard let fiveHour = windows.first(where: { $0.isFiveHour && $0.percent != nil }),
              let weekly = windows.first(where: { $0.isWeekly && $0.percent != nil }),
              !windows.contains(where: { $0.isDepleted(at: now) }) else { return nil }
        return (fiveHour, weekly)
    }

    private func antigravityWindows(_ windows: [Quota], at now: Date) -> [Quota] {
        ["5시간", "주간"].compactMap { period in
            let matches = windows.filter { $0.title.hasSuffix(" · \(period)") }
            let current = matches.filter { !$0.isExpired(at: now) }
            let candidates = current.isEmpty ? matches : current
            guard let tightest = candidates.min(by: { ($0.percent ?? 101) < ($1.percent ?? 101) }) else {
                return nil
            }
            return Quota(title: period, percent: tightest.percent, reset: tightest.reset,
                         amount: tightest.amount, limit: tightest.limit)
        }
    }
}

extension AccountProcesses {
    static func runningAccounts(for providers: [Provider] = Provider.all + [.duet]) -> [String: NSRunningApplication] {
        var result: [String: NSRunningApplication] = [:]
        for provider in providers {
            for (number, app) in runningAccounts(for: provider.id, in: provider.applicationURL) {
                result["\(provider.id)\(number)"] = app
            }
        }
        return result
    }
}

@MainActor
final class UsageModel: ObservableObject {
    private enum CollectionError: Error {
        case failed
        case timedOut
    }

    @Published private(set) var data: [String: Reading] = [:]
    @Published private(set) var removedProfiles = AccountProfiles.removed
    @Published private(set) var managedProfiles = AccountProfiles.managed
    @Published private(set) var accountConnections = AccountProfiles.connections
    private(set) var observedReadings: [String: Reading] = [:]
    @Published private(set) var refreshing = false
    @Published private(set) var error: String?
    @Published private(set) var isPinned = UserDefaults.standard.bool(forKey: "alwaysOnTop")
    @Published private(set) var isCollapsed = false
    let quotaNotifications = QuotaNotifications()
    private var accountEditor: NSWindow?
    private var refreshPending = false
    @Published private(set) var runningAccounts: Set<String> = []
    @Published private(set) var openingAccounts: Set<String> = []

    func refreshRunningAccounts() {
        let running = Set(AccountProcesses.runningAccounts().keys)
        if runningAccounts != running { runningAccounts = running }
    }

    func toggleCollapsed() {
        if !isCollapsed { refreshRunningAccounts() }
        isCollapsed.toggle()
    }

    func togglePin() {
        isPinned.toggle()
        UserDefaults.standard.set(isPinned, forKey: "alwaysOnTop")
    }

    func openAccount(_ key: String, provider: Provider, number: Int) async {
        guard openingAccounts.insert(key).inserted else { return }
        defer {
            openingAccounts.remove(key)
            refreshRunningAccounts()
        }
        if provider.id == "duet" {
            do {
                try await DuetProfiles.open(number)
            } catch {
                showAccountError("\(provider.accountName(number))을 열 수 없습니다.", detail: error.localizedDescription)
            }
            return
        }
        if let running = AccountProcesses.runningAccounts(for: [provider])[key] {
            if await AccountProfiles.focus(running, for: provider.id, number: number,
                                           applicationURL: provider.applicationURL) { return }
            guard running.isTerminated else {
                showAccountError("\(provider.accountName(number)) 창을 앞으로 가져올 수 없습니다.")
                return
            }
        }

        let errorTitle = "\(provider.accountName(number))을 열 수 없습니다."
        guard provider.canOpen else {
            showAccountError(errorTitle, detail: "응용 프로그램 폴더에 \(provider.title) 앱을 설치해 주세요.")
            return
        }

        do {
            try await provider.launch(number)
        } catch {
            showAccountError(errorTitle, detail: error.localizedDescription)
            return
        }
        // A launcher can exit before its profile appears in NSWorkspace.
        for _ in 0..<30 {
            if AccountProcesses.runningAccounts(for: [provider])[key] != nil { return }
            try? await Task.sleep(for: .milliseconds(500))
        }
        if AccountProcesses.runningAccounts(for: [provider])[key] == nil {
            showAccountError("실행 중인 \(provider.accountName(number)) 프로필을 확인할 수 없습니다.")
        }
    }

    func terminateAccount(_ key: String, name: String, provider: Provider) {
        if let app = AccountProcesses.runningAccounts(for: [provider])[key],
           !app.terminate(), !app.isTerminated {
            showAccountError("\(name)을 종료할 수 없습니다.")
        }
        refreshRunningAccounts()
    }

    func showAccountSetup(provider: Provider? = nil, number: Int? = nil) {
        showEditor(title: "계정 연결", size: NSSize(width: 500, height: 440)) { close in
            AccountSetupView(model: self, initialProvider: provider, initialNumber: number, close: close)
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
                    guard let window = notification.object as? NSWindow, window === self.accountEditor else { return }
                    self.accountEditor = nil
                }
        }
    }

    func prepareProfile(_ profile: ProfileApp) throws {
        guard let executable = Bundle.main.url(forResource: "ProfileLauncher", withExtension: nil) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let token = managedProfiles[profile.key] ?? UUID().uuidString
        try profile.create(token: token, executable: executable)
        managedProfiles[profile.key] = token
        AccountProfiles.managed = managedProfiles
        removedProfiles.remove(profile.key)
        AccountProfiles.removed = removedProfiles
    }

    func deleteProfile(_ profile: ProfileApp) throws {
        let key = profile.key
        if let token = managedProfiles[key] {
            try profile.remove(token: token)
        }
        removedProfiles.insert(key)
        AccountProfiles.removed = removedProfiles
        accountConnections.removeValue(forKey: key)
        AccountProfiles.save(accountConnections)
        managedProfiles.removeValue(forKey: key)
        AccountProfiles.managed = managedProfiles
        data.removeValue(forKey: key)
        observedReadings.removeValue(forKey: key)
        refresh()
    }

    func connectAccount(_ key: String, email: String) {
        removedProfiles.remove(key)
        AccountProfiles.removed = removedProfiles
        var updated = accountConnections
        updated[key] = email
        AccountProfiles.save(updated)
        accountConnections = updated
        applyReadings(observedReadings)
        refresh()
    }

    private func applyReadings(_ readings: [String: Reading]) {
        observedReadings = readings
        var verified = readings
        for (key, expected) in accountConnections {
            guard let reading = readings[key] else { continue }
            let emails = [reading.identity?.email, reading.desktopIdentity?.email].compactMap { $0 }
            let mismatch = emails.contains { $0.caseInsensitiveCompare(expected) != .orderedSame }
            if mismatch || (reading.status == "ok" && reading.identity == nil) {
                verified[key] = Reading(status: mismatch ? "setup_account_mismatch" : "setup_identity_unknown",
                                    windows: nil, observed: nil, source: nil, identity: nil, login: nil,
                                    desktopIdentity: nil)
            }
        }
        data = verified.filter { !removedProfiles.contains($0.key) }
    }

    private func showAccountError(_ title: String, detail: String? = nil) {
        let alert = NSAlert()
        alert.messageText = title
        if let detail { alert.informativeText = detail }
        NSApp.activate()
        alert.runModal()
    }

    func showAccountEditor(account: String, identity: AccountIdentity, emailEditable: Bool,
                           save: @escaping (AccountIdentity) -> Void) {
        showEditor(title: "\(account) 계정 정보", size: NSSize(width: 385, height: 150)) { close in
            AccountEditorView(identity: identity, emailEditable: emailEditable, cancel: close) { identity in
                save(identity)
                close()
            }
        }
    }

    func showDuetCreditEditor(account: String, cents: Int?, save: @escaping (Int) -> Void) {
        let spent = cents.map { DuetCredit.limit - $0 }
        showEditor(title: "\(account) 사용한 크레딧", size: NSSize(width: 310, height: 128)) { close in
            DuetCreditEditorView(usedAmount: spent.map(DuetCredit.input) ?? "", cancel: close) { usedCents in
                save(DuetCredit.limit - usedCents)
                close()
            }
        }
    }

    private func showEditor<Content: View>(title: String, size: NSSize, content: (@escaping () -> Void) -> Content) {
        if let accountEditor, accountEditor.isVisible {
            NSApp.activate()
            accountEditor.makeKeyAndOrderFront(nil)
            return
        }

        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: content { [weak window] in window?.close() })
        window.setContentSize(size)
        window.center()
        accountEditor = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func refresh() {
        guard !refreshing else {
            refreshPending = true
            return
        }
        guard let script = Bundle.main.url(forResource: "usage", withExtension: "py"),
              let python = AccountProfiles.python else {
            error = "Python 3 또는 사용량 모듈을 찾을 수 없습니다."
            return
        }

        let configured = accountConnections.keys.sorted()
        refreshing = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: python)
            process.arguments = ["-I", "-B", script.path] + configured
            process.currentDirectoryURL = FileManager.default.temporaryDirectory
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            let result = Result {
                try process.run()
                let bytes = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                if process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGALRM {
                    throw CollectionError.timedOut
                }
                guard process.terminationReason == .exit, process.terminationStatus == 0 else {
                    throw CollectionError.failed
                }
                return try JSONDecoder().decode([String: Reading].self, from: bytes)
            }
            Task { @MainActor in
                guard let self else { return }
                self.refreshing = false
                switch result {
                case .success(let data):
                    self.applyReadings(data)
                    self.error = nil
                    self.quotaNotifications.check(self.data)
                case .failure(let error):
                    self.error = (error as? CollectionError) == .timedOut
                        ? "조회 응답 시간 초과" : "이번 조회가 실패했습니다."
                }
                if self.refreshPending {
                    self.refreshPending = false
                    self.refresh()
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
    let emailEditable: Bool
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
                        .disabled(!emailEditable)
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

private struct DuetCreditEditorView: View {
    @State var usedAmount: String
    let cancel: () -> Void
    let save: (Int) -> Void
    @FocusState private var amountFocused: Bool

    var body: some View {
        let usedCents = DuetCredit.parse(usedAmount)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Text("$")
                TextField("사용한 달러", text: $usedAmount, prompt: Text("0–500"))
                    .focused($amountFocused)
                    .onSubmit {
                        if let usedCents { save(usedCents) }
                    }
                Text("/ \(DuetCredit.dollars(DuetCredit.limit))")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("사용 $0 저장") { save(0) }
                Spacer()
                Button("취소", action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("저장") {
                    if let usedCents { save(usedCents) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(usedCents == nil)
            }
        }
        .padding(20)
        .frame(width: 310, height: 128)
        .onAppear { amountFocused = true }
    }
}

struct DesktopWidget: View {
    private struct CompactAccount: Identifiable {
        let provider: Provider
        let number: Int
        let fiveHour: Quota
        let weekly: Quota
        var id: String { "\(provider.id)\(number)" }
        var name: String { provider.accountName(number) }
    }

    private static let panelPadding: CGFloat = 7
    private static let ultraDuetNumber = 3
    private static let duetOrder = [ultraDuetNumber] + DuetProfiles.numbers.filter { $0 != ultraDuetNumber }
    @ObservedObject var model: UsageModel
    let togglePin: () -> Void
    let fitContentSize: (CGSize) -> Void
    @State private var selected: String?
    @State private var showDepletedAccounts = false
    @AppStorage("manuallyDepletedAccounts") private var storedDepletedAccounts = ""
    @AppStorage("accountIdentities") private var storedIdentities = Data()
    @AppStorage("depletedDuetProfiles") private var legacyDuetDepletion = 0
    @AppStorage("duetDepletionDates") private var legacyDuetDepletionDates = Data()
    @AppStorage("duetCredits") private var storedDuetCredits = Data()

    private var manuallyDepletedAccounts: Set<String> {
        Set(storedDepletedAccounts.split(separator: ",").map(String.init))
    }

    private var identities: [String: AccountIdentity] {
        (try? JSONDecoder().decode([String: AccountIdentity].self, from: storedIdentities)) ?? [:]
    }

    private var duetCredits: [Int: DuetCredit] {
        (try? PropertyListDecoder().decode([Int: DuetCredit].self, from: storedDuetCredits)) ?? [:]
    }

    private let ink = Color(red: 0.09, green: 0.11, blue: 0.15)
    private let dim = Color(red: 0.69, green: 0.73, blue: 0.79)
    private let ultraAccent = Color(red: 0.94, green: 0.75, blue: 0.52)

    var body: some View {
        VStack(spacing: 0) {
            if model.isCollapsed {
                compactBar
            } else {
                header
                    .fixedSize(horizontal: false, vertical: true)
                    .background(contentSizeMeasurement())
                expandedAccounts
            }
        }
        .onPreferenceChange(WidgetContentSize.self) { size in
            guard size.height > 0 else { return }
            let padded = CGSize(width: size.width > 0 ? size.width + 2 * Self.panelPadding : 0,
                                height: size.height + 2 * Self.panelPadding)
            DispatchQueue.main.async { fitContentSize(padded) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(ink, in: RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .strokeBorder(.white.opacity(0.15), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .padding(Self.panelPadding)
        .preferredColorScheme(.dark)
        .onAppear {
            migrateDuetCredits()
            model.refreshRunningAccounts()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            model.refreshRunningAccounts()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            model.refreshRunningAccounts()
        }
    }

    private var expandedAccounts: some View {
        let credits = duetCredits
        let now = Date.now
        let resets = Set(credits.values.map(\.resetsAt)).filter { $0 > now }.sorted()
        return TimelineView(.explicit([now] + resets)) { context in
            let active = activeDuetProfiles(at: context.date, credits: credits)
            let depleted = configuredDuetProfiles(credits).filter { !active.contains($0) }
            let balances = credits.compactMapValues { $0.remaining(at: context.date) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if Provider.all.allSatisfy({ visibleAccounts($0).isEmpty }) && active.isEmpty && depleted.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("아직 연결된 계정이 없습니다.").foregroundStyle(dim)
                            Button("계정 추가") { model.showAccountSetup() }
                                .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(Provider.all) { provider in
                        section(for: provider)
                    }
                    if !active.isEmpty {
                        duetSection(active, depleted: false, balances: balances)
                    }
                    depletedSection(duetProfiles: depleted, duetBalances: balances)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
                .background(contentSizeMeasurement())
            }
            .scrollIndicators(.visible)
        }
    }

    private func contentSizeMeasurement(includeWidth: Bool = false) -> some View {
        GeometryReader { geometry in
            let size = CGSize(width: includeWidth ? geometry.size.width : 0, height: geometry.size.height)
            Color.clear.preference(key: WidgetContentSize.self, value: size)
        }
    }

    private var header: some View {
        HStack {
            Text("AI 사용량").font(.system(size: 26, weight: .semibold))
            Spacer()
            headerControls
        }
        .padding(.horizontal, 18)
        .padding(.top, 17)
        .padding(.bottom, 13)
    }

    private var headerControls: some View {
        let size: CGFloat = model.isCollapsed ? 20 : 34
        let refreshHelp = model.error ?? "지금 새로고침"
        let refreshIcon = model.error == nil ? "arrow.clockwise" : "exclamationmark.circle"
        return HStack(spacing: model.isCollapsed ? 2 : 8) {
            Button { model.showAccountSetup() } label: {
                Image(systemName: "person.badge.plus")
                    .frame(width: size, height: size)
                    .contentShape(Rectangle())
            }
            .help("계정 추가")
            .accessibilityLabel("계정 추가")
            let collapseHelp = model.isCollapsed ? "위젯 펼치기" : "위젯 접기"
            Button(action: model.toggleCollapsed) {
                Image(systemName: model.isCollapsed ? "chevron.down" : "chevron.up")
                    .frame(width: size, height: size)
                    .contentShape(Rectangle())
            }
            .help(collapseHelp)
            .accessibilityLabel(collapseHelp)
            let pinHelp = model.isPinned ? "항상 위에 표시 끄기" : "항상 위에 표시 켜기"
            Button(action: togglePin) {
                Image(systemName: model.isPinned ? "pin.fill" : "pin")
                    .frame(width: size, height: size)
                    .contentShape(Rectangle())
            }
            .help(pinHelp)
            .accessibilityLabel(pinHelp)
            Button(action: model.refresh) {
                Image(systemName: model.refreshing ? "hourglass" : refreshIcon)
                    .foregroundStyle(model.error == nil || model.refreshing ? .white : .orange)
                    .frame(width: size, height: size)
                    .contentShape(Rectangle())
            }
            .disabled(model.refreshing)
            .help(refreshHelp)
            .accessibilityLabel("지금 새로고침")
        }
        .font(.system(size: model.isCollapsed ? 11 : 15, weight: .medium))
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var compactBar: some View {
        let now = Date.now
        let credits = duetCredits
        let resets = model.data.values.flatMap { $0.windows ?? [] }
            .filter { $0.isWeekly || $0.isFiveHour }
            .compactMap(\.resetDate)
        let nextChanges = Set(resets + credits.values.map(\.resetsAt)).filter { $0 > now }.sorted()
        return TimelineView(.explicit([now] + nextChanges)) { context in
            let accounts = compactAccounts(at: context.date)
            let duets = activeDuetProfiles(at: context.date, credits: credits)
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    if !duets.isEmpty {
                        HStack(spacing: 3) {
                            ForEach(duets, id: \.self) { number in
                                compactDuetAccount(number, cents: credits[number]?.remaining(at: context.date))
                            }
                        }
                    }
                    if !accounts.isEmpty {
                        HStack(spacing: 3) {
                            ForEach(accounts) { account in
                                compactAccount(account)
                            }
                        }
                    }
                    headerControls
                }
                .fixedSize()
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(contentSizeMeasurement(includeWidth: true))
            }
            .scrollIndicators(.automatic)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func compactDuetAccount(_ number: Int, cents: Int?) -> some View {
        let identity = duetIdentity(number)
        let label = "Claude Duet \(identity.name)"
        let quota = duetQuota(cents, reset: DuetProfiles.nextReset(for: number, after: .now))
        let value = quota.value(at: .now)
        let ultra = number == Self.ultraDuetNumber
        let iconPath = "/Applications/Claude Duet.app"
        return VStack(spacing: 1) {
            Button {
                editDuetCredit(number, label: label, cents: cents)
            } label: {
                quotaTimeline(quota) { now, countdown in
                    quotaRing(quota.percent, timeRemaining: quota.remainingTimeFraction(at: now), accent: ultra ? ultraAccent : nil,
                              help: quotaHelp(quota, at: now, countdown: countdown),
                              iconHelp: identity.email.isEmpty ? label : identity.email) {
                        if FileManager.default.fileExists(atPath: iconPath) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: iconPath))
                                .resizable()
                                .scaledToFit()
                                .frame(width: 18, height: 18)
                        } else {
                            Image(systemName: "bubble.left.and.bubble.right")
                                .font(.system(size: 14, weight: .medium))
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(label) 사용한 크레딧 입력")
            .accessibilityValue(value)

            compactWeeklyQuota(quota, label: label)
            accountButtons(Provider.duet.accountName(number), provider: .duet, number: number,
                           displayName: label, compact: true)
        }
        .accessibilityElement(children: .contain)
    }

    private func compactAccounts(at now: Date) -> [CompactAccount] {
        Provider.all.flatMap { provider in
            provider.numbers.compactMap { number in
                let key = "\(provider.id)\(number)"
                guard !manuallyDepletedAccounts.contains(key),
                      let quotas = provider.compactQuotas(model.data[key], at: now),
                      model.runningAccounts.contains(key) || model.openingAccounts.contains(key)
                        || provider.canOpen
                else { return nil }
                return CompactAccount(provider: provider, number: number, fiveHour: quotas.fiveHour, weekly: quotas.weekly)
            }
        }
    }

    private func compactAccount(_ account: CompactAccount) -> some View {
        let provider = account.provider
        let identity = accountIdentity(account.id, provider: provider)
        let label = identity.name.isEmpty ? account.name : "\(account.name) · \(identity.name)"
        let ultra = provider.isLabeledUltra(identities[account.id]?.name)
        let window = account.fiveHour
        let appPath = provider.applicationURL.path
        let iconPath = FileManager.default.fileExists(atPath: appPath) ? appPath : provider.launcherURL(for: account.number).path
        let icon = NSWorkspace.shared.icon(forFile: iconPath)
        return VStack(spacing: 1) {
            quotaTimeline(window) { now, countdown in
                let help = quotaHelp(window, at: now, countdown: countdown)
                quotaRing(window.percent, timeRemaining: window.remainingTimeFraction(at: now), accent: ultra ? ultraAccent : nil,
                          help: help, iconHelp: identity.email.isEmpty ? label : identity.email) {
                    Image(nsImage: icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 18, height: 18)
                        .accessibilityHidden(true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(label) 5시간")
                .accessibilityValue(window.value(at: now, rounding: provider.percentRounding))
                .accessibilityHint(help)
            }
            compactWeeklyQuota(account.weekly, label: label)
            accountButtons(account.name, provider: provider, number: account.number, displayName: label, compact: true)
        }
        .accessibilityElement(children: .contain)
    }

    private func compactWeeklyQuota(_ weekly: Quota, label: String) -> some View {
        let barWidth: CGFloat = 38
        let barHeight: CGFloat = 4
        return quotaTimeline(weekly) { now, countdown in
            let expired = weekly.isExpired(at: now)
            let percent = expired ? nil : weekly.percent
            let value = percent.map { ($0 / 100).formatted(.percent.precision(.fractionLength(0...2))) }
                ?? (expired ? "갱신 대기" : "정보 없음")
            let tint = remainingColor(percent, expired: expired)
            Group {
                if let percent {
                    let fraction = min(max(percent / 100, 0), 1)
                    ZStack(alignment: .leading) {
                        Capsule().fill(tint.opacity(0.28))
                        if fraction > 0 {
                            Capsule().fill(tint).frame(width: barWidth * fraction)
                        }
                    }
                } else {
                    Capsule().strokeBorder(dim.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                }
            }
            .frame(width: barWidth, height: barHeight)
            .overlay {
                if percent != nil, let timeRemaining = weekly.remainingTimeFraction(at: now) {
                    timeMarker(height: barHeight + 4)
                        .position(x: barWidth * timeRemaining, y: barHeight / 2)
                }
            }
            .frame(width: 60, height: 10)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(label) 주간 남은 한도")
            .accessibilityValue(value)
            .help(quotaHelp(weekly, at: now, countdown: countdown))
        }
    }

    private func quotaRing<Icon: View>(_ percent: Double?, timeRemaining: Double?, accent: Color? = nil,
                                      help: String, iconHelp: String,
                                      @ViewBuilder icon: () -> Icon) -> some View {
        let tint = remainingColor(percent, expired: false)
        let sweep = 250.0
        let start = -90 - sweep / 2
        func arc(_ fraction: Double, color: Color, width: CGFloat) -> some View {
            Circle().trim(from: 0, to: sweep / 360 * fraction)
                .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(start))
        }
        return ZStack {
            if let accent {
                arc(1, color: accent.opacity(0.75), width: 1.5).padding(-1.25)
            }
            arc(1, color: tint.opacity(0.26), width: 3).padding(1.5)
            if let percent, percent > 0 {
                arc(min(percent / 100, 1), color: tint, width: 3).padding(1.5)
            }
            if let timeRemaining, percent != nil {
                timeMarker(height: 7)
                    .offset(y: -13.5)
                    .rotationEffect(.degrees(sweep * (timeRemaining - 0.5)))
            }
        }
        .frame(width: 30, height: 30)
        .contentShape(Circle())
        .help(help)
        .overlay {
            icon()
                .contentShape(Rectangle())
                .help(iconHelp)
        }
    }

    @ViewBuilder
    private func section(for provider: Provider) -> some View {
        let rows = visibleAccounts(provider).filter { !isDepleted(provider, number: $0) }
        if !rows.isEmpty {
            accountSection(provider, rows: rows)
        }
    }

    private func accountSection(_ provider: Provider, rows: [Int]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            sectionTitle(provider.title)
            ForEach(rows, id: \.self) { number in
                account(provider.accountName(number), provider: provider, number: number)
            }
        }
    }

    private func visibleAccounts(_ provider: Provider) -> [Int] {
        provider.numbers.filter { number in
            let key = "\(provider.id)\(number)"
            let reading = model.data[key]
            guard !model.removedProfiles.contains(key) else { return false }
            return model.managedProfiles[key] != nil || model.accountConnections[key] != nil || identities[key] != nil || model.runningAccounts.contains(key)
                || manuallyDepletedAccounts.contains(key) || reading?.identity != nil || !(reading?.windows ?? []).isEmpty
                || (number > 1 && FileManager.default.fileExists(atPath: provider.launcherURL(for: number).path))
        }
    }

    private func migrateDuetCredits() {
        let dates = (try? PropertyListDecoder().decode([Int: Date].self, from: legacyDuetDepletionDates)) ?? [:]
        guard legacyDuetDepletion != 0 || !dates.isEmpty else { return }
        var credits = duetCredits
        let now = Date.now
        for number in DuetProfiles.numbers where credits[number] == nil {
            let marked = legacyDuetDepletion & (1 << (number - 1)) != 0
            if let reset = dates[number] ?? (marked ? DuetProfiles.nextReset(for: number, after: now) : nil) {
                credits[number] = DuetCredit(cents: nil, resetsAt: reset, markedDepleted: true)
            }
        }
        if let data = try? PropertyListEncoder().encode(credits) {
            storedDuetCredits = data
            legacyDuetDepletion = 0
            legacyDuetDepletionDates = Data()
        }
    }

    private func activeDuetProfiles(at date: Date, credits: [Int: DuetCredit]) -> [Int] {
        configuredDuetProfiles(credits).filter { credits[$0]?.isDepleted(at: date) != true }
    }

    private func configuredDuetProfiles(_ credits: [Int: DuetCredit]) -> [Int] {
        Self.duetOrder.filter { number in
            let key = "duet\(number)"
            return !model.removedProfiles.contains(key) &&
                (Provider.duet.canOpen || credits[number] != nil || model.accountConnections[key] != nil)
        }
    }

    private func duetIdentity(_ number: Int) -> AccountIdentity {
        if let email = model.accountConnections["duet\(number)"] {
            return AccountIdentity(name: "계정 \(number)", email: email)
        }
        let identity = accountIdentity("claude\(number)", provider: .claude)
        return AccountIdentity(name: identity.name.isEmpty ? "계정 \(number)" : identity.name, email: identity.email)
    }

    private func duetQuota(_ cents: Int?, reset: Date? = nil) -> Quota {
        Quota(title: "주간", percent: cents.map { Double($0) * 100 / Double(DuetCredit.limit) },
              reset: reset?.timeIntervalSince1970, amount: nil, limit: nil)
    }

    private func editDuetCredit(_ number: Int, label: String, cents: Int?) {
        model.showDuetCreditEditor(account: label, cents: cents) { amount in
            saveDuetCredit(number, cents: amount, markedDepleted: false)
        }
    }

    private func saveDuetCredit(_ number: Int, cents: Int?, markedDepleted: Bool) {
        guard let reset = DuetProfiles.nextReset(for: number, after: .now) else { return }
        var credits = duetCredits
        credits[number] = cents != nil || markedDepleted
            ? DuetCredit(cents: cents, resetsAt: reset, markedDepleted: markedDepleted)
            : nil
        if let data = try? PropertyListEncoder().encode(credits) {
            withAnimation(.easeInOut(duration: 0.15)) {
                storedDuetCredits = data
                if cents == 0 || markedDepleted { showDepletedAccounts = true }
            }
        }
    }

    private func duetSection(_ numbers: [Int], depleted: Bool, balances: [Int: Int]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            sectionTitle(Provider.duet.title)
            ForEach(numbers, id: \.self) { number in
                let identity = duetIdentity(number)
                let ultra = number == Self.ultraDuetNumber
                let label = "Claude Duet \(identity.name)"
                let cents = balances[number]
                let quota = duetQuota(cents, reset: DuetProfiles.nextReset(for: number, after: .now))
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(identity.name)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(ultra ? ultraAccent : .white)
                        if !identity.email.isEmpty {
                            Text(identity.email).font(.system(size: 10)).foregroundStyle(dim)
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    Button {
                        editDuetCredit(number, label: label, cents: cents)
                    } label: {
                        if cents == nil {
                            Label("금액 입력", systemImage: "pencil")
                                .font(.system(size: 11, weight: .medium))
                                .padding(5)
                                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                                .help("사용한 크레딧 입력")
                        } else {
                            HStack(spacing: 3) {
                                summary(quota, provider: .duet)
                                Image(systemName: "pencil")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(dim)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(label) 사용한 크레딧 입력")
                    .accessibilityValue(quota.value(at: .now))
                    accountButtons(Provider.duet.accountName(number), provider: .duet, number: number,
                                   displayName: label, compact: true, depleted: depleted)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(ultra ? ultraAccent.opacity(depleted ? 0.05 : 0.12) : .white.opacity(depleted ? 0.022 : 0.055),
                            in: RoundedRectangle(cornerRadius: 8))
                .contextMenu {
                    Button("프로필 관리") { model.showAccountSetup(provider: .duet, number: number) }
                }
            }
        }
    }

    @ViewBuilder
    private func depletedSection(duetProfiles: [Int], duetBalances: [Int: Int]) -> some View {
        let sections = Provider.all.compactMap { provider in
            let rows = visibleAccounts(provider).filter { isDepleted(provider, number: $0) }
            return rows.isEmpty ? nil : (provider: provider, rows: rows)
        }
        if !sections.isEmpty || !duetProfiles.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showDepletedAccounts.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showDepletedAccounts ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(dim)
                        sectionTitle("소진됨")
                    }
                    .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(showDepletedAccounts ? "펼쳐짐" : "접힘")

                if showDepletedAccounts {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(sections, id: \.provider.id) { section in
                            accountSection(section.provider, rows: section.rows)
                        }
                        if !duetProfiles.isEmpty {
                            duetSection(duetProfiles, depleted: true, balances: duetBalances)
                        }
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

    private func isDepleted(_ provider: Provider, number: Int) -> Bool {
        let key = "\(provider.id)\(number)"
        return manuallyDepletedAccounts.contains(key)
            || provider.displayWindows(model.data[key]).contains(where: \.isDepleted)
    }

    private func setManualDepletion(_ depleted: Bool, for key: String) {
        var accounts = manuallyDepletedAccounts
        if depleted {
            accounts.insert(key)
        } else {
            accounts.remove(key)
        }
        withAnimation(.easeInOut(duration: 0.15)) {
            storedDepletedAccounts = accounts.sorted().joined(separator: ",")
            if depleted { showDepletedAccounts = true }
        }
    }

    private func account(_ name: String, provider: Provider, number: Int) -> some View {
        let key = "\(provider.id)\(number)"
        let reading = model.data[key]
        let windows = provider.displayWindows(reading)
        let depletedWindows = windows.filter(\.isDepleted)
        let fiveHourDepleted = depletedWindows.contains(where: \.isFiveHour)
        let contentOpacity = fiveHourDepleted ? 0.5 : (depletedWindows.isEmpty ? 1 : 0.75)
        let isOpen = selected == key
        let identity = accountIdentity(key, provider: provider)
        let displayName = identity.name.isEmpty ? "계정 \(number)" : identity.name
        func toggleDetails() {
            withAnimation(.easeInOut(duration: 0.15)) {
                selected = isOpen ? nil : key
            }
        }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Button(action: toggleDetails) {
                            HStack(spacing: 7) {
                                Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 8, weight: .semibold)).foregroundStyle(dim)
                                Text(displayName).font(.system(size: 13, weight: .medium))
                                    .lineLimit(1)
                            }
                            .frame(minHeight: 24)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(isOpen ? "접기" : "자세히 보기")

                        Button {
                            editIdentity(key, account: name, provider: provider)
                        } label: {
                            Image(systemName: "pencil")
                                .frame(width: 20, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(dim)
                        .help("이름과 이메일 수정")
                        .accessibilityLabel("\(displayName) 이름과 이메일 수정")
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        if !identity.email.isEmpty {
                            Text(identity.email).foregroundStyle(dim).help(identity.email)
                        } else {
                            Button("이메일 입력") { editIdentity(key, account: name, provider: provider) }
                                .buttonStyle(.link)
                        }
                        if windows.isEmpty {
                            let status = reading?.statusText ?? (model.refreshing ? "조회 중" : "조회 대기")
                            Text(status).foregroundStyle(dim).help(status)
                        } else if reading?.isStale == true {
                            Text("이전 기록").foregroundStyle(.orange)
                                .help("사용량 기록이 30분 넘게 갱신되지 않았습니다.")
                        } else if !depletedWindows.isEmpty {
                            let periods = depletedWindows.map(\.title).joined(separator: ", ")
                            Text("\(periods) 소진").foregroundStyle(.orange)
                        }
                        if windows.isEmpty || reading?.login != nil {
                            Button("프로필 관리") { model.showAccountSetup(provider: provider, number: number) }
                                .buttonStyle(.link)
                                .accessibilityLabel("\(displayName) 프로필 관리")
                        }
                    }
                    .font(.system(size: 10))
                    .lineLimit(1)
                }
                .layoutPriority(windows.isEmpty ? 1 : 0)

                HStack(alignment: .top, spacing: 7) {
                    Spacer(minLength: 0)
                    if !isOpen {
                        ForEach(Array(windows.prefix(2).enumerated()), id: \.offset) { _, window in
                            summary(window, provider: provider)
                        }
                    }
                }
                .frame(minHeight: 31)
                .accessibilityHidden(isOpen || windows.isEmpty)

                accountButtons(name, provider: provider, number: number, displayName: displayName)
            }
            if isOpen && !windows.isEmpty {
                Divider().overlay(.white.opacity(0.1))
                ForEach(Array(windows.enumerated()), id: \.offset) { _, window in
                    detail(window, source: reading?.source, provider: provider)
                }
            }
        }
        .opacity(contentOpacity)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.white.opacity(fiveHourDepleted ? 0.022 : 0.055), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture(perform: toggleDetails)
        .contextMenu {
            Button("프로필 관리") { model.showAccountSetup(provider: provider, number: number) }
        }
    }

    private func accountButtons(_ name: String, provider: Provider, number: Int,
                                displayName: String, compact: Bool = false, depleted: Bool = false) -> some View {
        let key = "\(provider.id)\(number)"
        let opening = model.openingAccounts.contains(key)
        let layout = compact ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 2))
        let openLabel = "\(displayName) 열기"
        let closeLabel = "\(displayName) 종료"
        return layout {
            Button {
                Task { await model.openAccount(key, provider: provider, number: number) }
            } label: {
                accountButtonIcon("arrow.up.right.square", compact: compact)
            }
            .disabled(opening)
            .help(compact ? openLabel : "열기")
            .accessibilityLabel(openLabel)

            Button {
                model.terminateAccount(key, name: name, provider: provider)
            } label: {
                accountButtonIcon("power", compact: compact)
            }
            .disabled(!model.runningAccounts.contains(key) || opening)
            .help(compact ? closeLabel : "종료")
            .accessibilityLabel(closeLabel)

            let isDuet = provider.id == Provider.duet.id
            let manuallyDepleted = manuallyDepletedAccounts.contains(key)
            let restore = isDuet ? depleted : manuallyDepleted
            if isDuet || restore || !isDepleted(provider, number: number) {
                let action = restore ? "소진 해제" : "소진됨으로 이동"
                Button {
                    guard isDuet else {
                        setManualDepletion(!restore, for: key)
                        return
                    }
                    let cents = duetCredits[number]?.remaining(at: .now)
                    if depleted, cents == 0 {
                        editDuetCredit(number, label: displayName, cents: cents)
                    } else {
                        saveDuetCredit(number, cents: cents, markedDepleted: !depleted)
                    }
                } label: {
                    accountButtonIcon(restore ? "arrow.up.circle" : "arrow.down.circle", compact: compact)
                }
                .help(action)
                .accessibilityLabel("\(displayName) \(action)")
            }
        }
        .font(.system(size: 10, weight: .medium))
        .buttonStyle(.plain)
    }

    private func accountButtonIcon(_ symbol: String, compact: Bool) -> some View {
        Image(systemName: symbol)
            .frame(width: compact ? 20 : 26, height: 18)
            .contentShape(Rectangle())
    }

    private func accountIdentity(_ key: String, provider: Provider) -> AccountIdentity {
        let automatic = model.data[key]?.identity
        let edited = identities[key]
        let email = model.accountConnections[key]
            ?? edited.flatMap { $0.email.isEmpty ? nil : $0.email } ?? automatic?.email ?? ""
        return AccountIdentity(
            name: edited.flatMap { $0.name.isEmpty ? nil : $0.name } ?? automatic?.name ?? "",
            email: provider.id == "agy" ? automatic?.email ?? email : email
        )
    }

    private func editIdentity(_ key: String, account: String, provider: Provider) {
        let storage = $storedIdentities
        let emailEditable = model.accountConnections[key] == nil && (provider.id != "agy" || model.data[key]?.identity == nil)
        model.showAccountEditor(account: account, identity: accountIdentity(key, provider: provider),
                                emailEditable: emailEditable) { edited in
            var updated = (try? JSONDecoder().decode([String: AccountIdentity].self, from: storage.wrappedValue)) ?? [:]
            updated[key] = AccountIdentity(name: edited.name, email: emailEditable ? edited.email : updated[key]?.email ?? "")
            if let encoded = try? JSONEncoder().encode(updated) {
                storage.wrappedValue = encoded
            }
        }
    }

    private func summary(_ window: Quota, provider: Provider) -> some View {
        quotaTimeline(window) { now, countdown in
            let expired = window.isExpired(at: now)
            let color = remainingColor(window.percent, expired: expired)
            let title = window.title.replacingOccurrences(of: " Models", with: "", options: .caseInsensitive)
            let value = window.value(at: now, rounding: provider.percentRounding)
            VStack(alignment: .trailing, spacing: 2) {
                Text(value)
                    .font(.system(size: expired ? 10 : 15, weight: .semibold, design: .monospaced))
                    .foregroundStyle(color)
                    .lineLimit(1)
                Text(title).font(.system(size: 9)).foregroundStyle(dim).lineLimit(1)
                if let value = window.percent, !expired {
                    quotaBar(value, timeRemaining: window.remainingTimeFraction(at: now), color: color, height: 3)
                }
                if let visibleCountdown = countdown?.text(at: now) {
                    countdownLabel(visibleCountdown)
                } else if window.isLow && window.resetDate == nil {
                    Text("초기화 시각 없음").font(.system(size: 9)).foregroundStyle(dim)
                        .lineLimit(1)
                }
            }
            .frame(width: 76, alignment: .trailing)
            .frame(minHeight: 31, alignment: .topTrailing)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .help(quotaHelp(window, at: now, countdown: countdown))
        }
        .accessibilityElement(children: .contain)
    }

    private func quotaHelp(_ window: Quota, at now: Date, countdown: ResetCountdown?) -> String {
        if window.isExpired(at: now) { return window.value(at: now) }
        let usage = window.usedValue.map { "사용량 \($0)" } ?? "사용량 정보 없음"
        guard let time = countdown?.text(at: now, onlyWhenVisible: false) else { return usage }
        return "\(usage) · 남은 시간 \(time)"
    }

    private func detail(_ window: Quota, source: String?, provider: Provider) -> some View {
        quotaTimeline(window) { now, countdown in
            let expired = window.isExpired(at: now)
            let color = remainingColor(window.percent, expired: expired)
            let value = window.value(at: now, rounding: provider.percentRounding)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(window.title).font(.system(size: 11)).lineLimit(2)
                    Spacer()
                    Text(value)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(color)
                }
                if let value = window.percent, !expired {
                    quotaBar(value, timeRemaining: window.remainingTimeFraction(at: now), color: color, height: 5)
                }
                if let date = window.resetDate {
                    HStack {
                        Text("초기화 \(date.formatted(.dateTime.month().day().weekday(.abbreviated).hour().minute()))")
                            .font(.system(size: 10)).foregroundStyle(dim)
                        if let visibleCountdown = countdown?.text(at: now) {
                            Spacer()
                            countdownLabel(visibleCountdown)
                        }
                    }
                } else if window.isLow || source == "Claude Desktop" {
                    Text("초기화 시각 없음").font(.system(size: 10)).foregroundStyle(dim)
                }
            }
            .contentShape(Rectangle())
            .help(quotaHelp(window, at: now, countdown: countdown))
        }
    }

    @ViewBuilder
    private func quotaTimeline<Content: View>(
        _ window: Quota?,
        @ViewBuilder content: @escaping (Date, ResetCountdown?) -> Content
    ) -> some View {
        let now = Date.now
        if let window, let resetDate = window.resetDate, resetDate > now {
            let countdown = ResetCountdown(resetDate: resetDate, window: window)
            TimelineView(countdown) { context in
                content(context.date, countdown)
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
            .accessibilityLabel("초기화까지 \(countdown)")
    }

    private func remainingColor(_ percent: Double?, expired: Bool) -> Color {
        guard let remaining = percent, !expired else { return dim }
        if remaining <= 20 { return Color(red: 1, green: 0.48, blue: 0.48) }
        if remaining <= 50 { return Color(red: 1, green: 0.76, blue: 0.38) }
        return Color(red: 0.49, green: 0.86, blue: 0.65)
    }

    private func timeMarker(height: CGFloat) -> some View {
        Capsule()
            .fill(.white)
            .frame(width: 2, height: height)
            .background(ink, in: Capsule().inset(by: -0.75))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func quotaBar(_ value: Double, timeRemaining: Double?, color: Color, height: CGFloat) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.11))
                Capsule().fill(color)
                    .frame(width: geometry.size.width * value / 100)
            }
            .overlay {
                if let timeRemaining {
                    timeMarker(height: height + 4)
                        .position(x: geometry.size.width * timeRemaining, y: height / 2)
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

}

private struct WidgetContentSize: PreferenceKey {
    static let defaultValue = CGSize.zero

    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        value.width = max(value.width, next.width)
        value.height += next.height
    }
}

@MainActor
final class WidgetApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let refreshInterval: TimeInterval = 300
    private static let frameAutosaveName = "AIUsageWidgetWindow"
    private static let minimumExpandedWidth: CGFloat = 340
    private let model = UsageModel()
    private var panel: NSPanel!
    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()
    private var outsideClickMonitor: Any?
    private var localClickMonitor: Any?
    private var timer: Timer?
    private var pinItem: NSMenuItem!
    private var showItem: NSMenuItem!
    private var quotaAlertItem: NSMenuItem!
    private var requestingNotificationPermission = false
    private var expandedWidth: CGFloat?

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.quotaNotifications.start()
        let content = NSHostingView(rootView: DesktopWidget(
            model: model,
            togglePin: { [weak self] in self?.togglePin() },
            fitContentSize: { [weak self] size in self?.fitContentSize(size) }
        ))
        content.sizingOptions = []
        let size = NSSize(width: 446, height: 702)
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
        panel = NSPanel(contentRect: NSRect(x: screen.maxX - size.width - 14,
                                           y: max(screen.minY, screen.maxY - size.height - 15),
                                           width: size.width, height: size.height),
                        styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        panel.title = "AI 사용량 위젯"
        panel.contentView = content
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        // The panel never activates the app, and AppKit suppresses tooltips in inactive apps by default.
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.contentMinSize = NSSize(width: Self.minimumExpandedWidth, height: 1)
        panel.level = .floating
        panel.setFrameAutosaveName(Self.frameAutosaveName)

        let menu = statusMenu
        menu.delegate = self
        showItem = menu.addItem(withTitle: "위젯 숨기기", action: #selector(toggleWindow), keyEquivalent: "")
        pinItem = menu.addItem(withTitle: "항상 위에 표시", action: #selector(togglePin), keyEquivalent: "")
        menu.addItem(withTitle: "계정 추가…", action: #selector(addAccount), keyEquivalent: "n")
        quotaAlertItem = menu.addItem(withTitle: "사용량 알림 (10% 미만 및 5시간 재충전)", action: #selector(toggleQuotaAlerts), keyEquivalent: "")
        menu.addItem(withTitle: "사용량 새로고침", action: #selector(refresh), keyEquivalent: "r")
        menu.addItem(.separator())
        menu.addItem(withTitle: "종료", action: #selector(quit), keyEquivalent: "q")
        for item in menu.items where !item.isSeparatorItem { item.target = self }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "chart.bar.fill", accessibilityDescription: "AI 사용량")
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "AI 사용량 · 우클릭으로 메뉴 열기"
        }
        let timer = Timer(fire: .now.addingTimeInterval(Self.refreshInterval),
                          interval: Self.refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.model.refresh() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake(_:)),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
        model.refresh()
    }

    func menuWillOpen(_ menu: NSMenu) {
        showItem.title = panel.isVisible ? "위젯 숨기기" : "위젯 보이기"
        pinItem.state = model.isPinned ? .on : .off
        quotaAlertItem.state = model.quotaNotifications.isEnabled ? .on : .off
    }

    @objc private func statusClicked(_ button: NSStatusBarButton) {
        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            statusMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
        } else {
            toggleWindow()
        }
    }

    @objc private func toggleWindow() {
        if panel.isVisible {
            hidePanel()
            return
        }
        if let button = statusItem.button, let window = button.window, let screen = window.screen {
            let icon = window.convertToScreen(button.convert(button.bounds, to: nil))
            let bounds = screen.visibleFrame
            let top = min(bounds.maxY, icon.minY) - 4
            let width = min(panel.frame.width, bounds.width)
            let height = min(panel.frame.height, top - bounds.minY)
            let left = min(max(bounds.minX, icon.midX - width / 2), bounds.maxX - width)
            panel.setFrame(NSRect(x: left, y: top - height, width: width, height: height), display: false)
        }
        model.refreshRunningAccounts()
        panel.orderFrontRegardless()
        updateClickMonitors()
    }

    private func dismissForOutsideClick() {
        // macOS may deliver a status item click through a separate menu bar window.
        if let window = statusItem.button?.window, window.frame.contains(NSEvent.mouseLocation) { return }
        hidePanel()
    }

    private func hidePanel() {
        panel.orderOut(nil)
        updateClickMonitors()
    }

    private func updateClickMonitors() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        outsideClickMonitor = nil
        localClickMonitor = nil
        guard panel.isVisible, !model.isPinned else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            self?.dismissForOutsideClick()
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            if let self, let window = event.window, window !== self.panel, window !== self.statusItem.button?.window {
                self.dismissForOutsideClick()
            }
            return event
        }
    }

    @objc private func togglePin() {
        model.togglePin()
        updateClickMonitors()
    }

    private func fitContentSize(_ contentSize: CGSize) {
        let compact = contentSize.width > 0
        guard compact == model.isCollapsed else { return }
        let frame = panel.frame
        let restoringWidth = !compact && expandedWidth != nil
        if compact && expandedWidth == nil {
            expandedWidth = frame.width
            panel.saveFrame(usingName: Self.frameAutosaveName)
            panel.setFrameAutosaveName("")
            panel.contentMinSize.width = 1
        } else if restoringWidth {
            panel.contentMinSize.width = Self.minimumExpandedWidth
            panel.setFrameAutosaveName(Self.frameAutosaveName)
        }

        let adjustsWidth = compact || restoringWidth
        var width = compact ? ceil(contentSize.width) : expandedWidth ?? frame.width
        var height = ceil(contentSize.height)
        var left = adjustsWidth ? frame.maxX - width : frame.minX
        var top = frame.maxY
        if let screen = (panel.screen ?? NSScreen.main)?.visibleFrame {
            height = min(height, screen.height)
            top = min(max(top, screen.minY + height), screen.maxY)
            if adjustsWidth {
                width = min(width, screen.width)
                left = min(max(frame.maxX - width, screen.minX), screen.maxX - width)
            }
        }
        let resized = NSRect(x: left, y: top - height, width: width, height: height)
        if panel.frame != resized { panel.setFrame(resized, display: true) }
        if restoringWidth { expandedWidth = nil }
    }

    @objc private func toggleQuotaAlerts() {
        guard !requestingNotificationPermission else { return }
        if model.quotaNotifications.isEnabled {
            model.quotaNotifications.disable()
            return
        }
        requestingNotificationPermission = true
        Task {
            defer { requestingNotificationPermission = false }
            if await model.quotaNotifications.enable() {
                model.quotaNotifications.check(model.data)
            } else {
                let alert = NSAlert()
                alert.messageText = "사용량 알림을 켤 수 없습니다."
                alert.informativeText = "시스템 설정 → 알림 → AI 사용량 위젯에서 알림을 허용한 뒤 다시 켜 주세요."
                NSApp.activate()
                alert.runModal()
            }
        }
    }

    @objc private func didWake(_ notification: Notification) {
        timer?.fireDate = .now.addingTimeInterval(Self.refreshInterval)
        model.refreshRunningAccounts()
        model.refresh()
    }

    @objc private func refresh() { model.refresh() }
    @objc private func addAccount() { model.showAccountSetup() }
    @objc private func quit() { NSApp.terminate(nil) }
}

@main
struct WidgetMain {
    @MainActor
    static func main() {
        // Milliseconds. The system default of about two seconds is slow for a glance at the gauges.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 300])
        let application = NSApplication.shared
        let controller = WidgetApp()
        application.delegate = controller
        withExtendedLifetime(controller) {
            application.run()
        }
    }
}
