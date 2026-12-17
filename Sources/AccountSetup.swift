import SwiftUI

struct AccountSetupView: View {
    @ObservedObject var model: UsageModel
    let initialProvider: Provider?
    let initialNumber: Int?
    let close: () -> Void
    @StateObject private var login = AccountLogin()
    @State private var service = "codex"
    @State private var selected: ProfileApp?
    @State private var operation: Task<Void, Never>?
    @State private var confirmLogin = false
    @State private var deleteTarget: ProfileApp?
    @State private var error = ""
    @State private var email = ""
    @State private var completed = false
    private let services = Provider.all + [.duet]
    private var provider: Provider { services.first { $0.id == service } ?? services[0] }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(selected?.name ?? "프로필 관리").font(.title.bold())
                Spacer()
                Button("닫기", action: close).keyboardShortcut(.cancelAction)
            }
            if let profile = selected {
                progress(profile)
            } else {
                Picker("서비스", selection: $service) {
                    ForEach(services) { Text($0.title).tag($0.id) }
                }
                .pickerStyle(.segmented).labelsHidden()
                .onChange(of: service) { _, _ in error = "" }
                Button(action: create) {
                    Label("새 프로필 만들기", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large).buttonStyle(.borderedProminent)
                if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(provider.numbers, id: \.self) { number in
                            let profile = ProfileApp(provider: provider, number: number)
                            if !model.removedProfiles.contains(profile.key) {
                                row(profile)
                            }
                        }
                    }.padding(2)
                }
            }
        }
        .padding(22)
        .onAppear {
            service = initialProvider?.id ?? "codex"
            if let initialProvider, let initialNumber {
                select(ProfileApp(provider: initialProvider, number: initialNumber))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
            if (event.object as? NSWindow)?.title == "계정 연결" { stop() }
        }
        .onDisappear { stop() }
        .alert("프로필을 삭제할까요?", isPresented: Binding(
            get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }
        ), presenting: deleteTarget) { profile in
            Button("취소", role: .cancel) {}
            Button("삭제", role: .destructive) {
                do {
                    try model.deleteProfile(profile)
                    selected = nil
                    error = ""
                } catch {
                    self.error = "삭제할 수 없습니다. \(error.localizedDescription)"
                }
            }
        } message: { profile in
            if model.managedProfiles[profile.key] != nil {
                Text("\(profile.name) 전용 앱을 휴지통으로 보내고 위젯에서 제거합니다. 대화와 로그인 데이터는 유지됩니다.")
            } else {
                Text("\(profile.name)을 위젯에서 제거합니다. 기존 앱과 대화는 유지됩니다.")
            }
        }
    }

    private func row(_ profile: ProfileApp) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(profile.name).font(.headline)
                Text(model.accountConnections[profile.key] ?? model.data[profile.key]?.identity?.email ?? "로그인 필요")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button("관리") { select(profile) }
            Button(role: .destructive) { deleteTarget = profile } label: {
                Image(systemName: "trash")
            }.help("프로필 삭제")
        }
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }

    private func progress(_ profile: ProfileApp) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let address = model.accountConnections[profile.key] ?? model.data[profile.key]?.identity?.email {
                Text(address).foregroundStyle(.secondary)
            }
            if completed {
                Label("프로필이 추가되었습니다.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if profile.provider.id == "duet" {
                Text("Duet 창에서 사용할 계정을 선택한 뒤 이메일을 입력하세요. Duet은 창끼리 로그인 목록을 공유합니다.")
                TextField("Duet 이메일", text: $email).textFieldStyle(.roundedBorder)
                Button("완료") {
                    let value = email.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard value.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil else {
                        error = "이메일 주소를 확인하세요."
                        return
                    }
                    save(profile, address: value)
                }.disabled(operation != nil)
            } else if operation != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(login.message)
                }
                if login.needsCode {
                    HStack {
                        SecureField("Google 인증 코드", text: $login.code)
                        Button("확인", action: login.submitCode).disabled(login.code.isEmpty)
                    }
                }
            } else {
                let existing = model.accountConnections[profile.key] ?? model.data[profile.key]?.identity?.email
                Button(existing == nil ? "로그인 계속하기" : "다시 로그인") {
                    if existing == nil { begin(profile, authenticate: true) }
                    else { confirmLogin = true }
                }
                .buttonStyle(.borderedProminent)
                .alert("이 프로필에 다시 로그인할까요?", isPresented: $confirmLogin) {
                    Button("취소", role: .cancel) {}
                    Button("다시 로그인") { begin(profile, authenticate: true) }
                } message: {
                    Text("기존 계정의 인증이 바뀔 수 있습니다. 다른 계정은 새 프로필로 추가하세요.")
                }
                Button("사용량 다시 확인") { begin(profile, authenticate: false) }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            if operation == nil {
                Button("앱 열기") {
                    Task { await model.openAccount(profile.key, provider: profile.provider, number: profile.number) }
                }
            }
            Spacer()
            Divider()
            HStack {
                Button("목록으로") { stop(); selected = nil; error = "" }
                Spacer()
                if operation == nil {
                    Button("프로필 삭제", role: .destructive) { deleteTarget = profile }
                } else {
                    Button("중단") { stop() }
                }
            }
        }
    }

    private func stop() {
        operation?.cancel()
        operation = nil
        login.cancel()
    }

    private func select(_ profile: ProfileApp) {
        selected = profile
        email = model.accountConnections[profile.key] ?? ""
        error = ""
        completed = false
    }

    private func create() {
        guard provider.canOpen else {
            error = "응용 프로그램 폴더에 \(provider.title) 앱을 먼저 설치하세요."
            return
        }
        var number = (provider.numbers.last ?? 0) + 1
        if service == "duet" {
            guard let available = DuetProfiles.numbers.first(where: {
                model.accountConnections["duet\($0)"] == nil && model.managedProfiles["duet\($0)"] == nil
            }) else {
                error = "Duet 창 3개가 모두 등록되어 있습니다. 기존 프로필을 관리하세요."
                return
            }
            number = available
        } else {
            while AccountProfiles.hasData(service, number: number)
                || model.removedProfiles.contains("\(service)\(number)")
                || FileManager.default.fileExists(atPath: ProfileApp(provider: provider, number: number).url.path)
                || FileManager.default.fileExists(atPath: provider.launcherURL(for: number).path) {
                number += 1
            }
        }
        let profile = ProfileApp(provider: provider, number: number)
        do {
            try model.prepareProfile(profile)
            select(profile)
            begin(profile, authenticate: true)
        } catch {
            self.error = "전용 앱을 만들 수 없습니다. \(error.localizedDescription)"
        }
    }

    private func begin(_ profile: ProfileApp, authenticate: Bool) {
        guard operation == nil else { return }
        error = ""
        operation = Task { @MainActor in
            defer { if !Task.isCancelled { operation = nil } }
            guard !Task.isCancelled else { return }
            let provider = profile.provider
            if provider.id == "duet" {
                await model.openAccount(profile.key, provider: provider, number: profile.number)
                return
            }
            if provider.id == "agy" || provider.id == "claude" {
                let name = provider.id == "agy" ? "agy" : "claude"
                if !FileManager.default.isExecutableFile(atPath: AccountProfiles.home.appendingPathComponent(".local/bin/\(name)").path) {
                    error = "사용량을 확인하려면 \(name) CLI를 설치한 뒤 로그인을 계속하세요."
                    await model.openAccount(profile.key, provider: provider, number: profile.number)
                    return
                }
            }
            if authenticate && NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") == nil {
                error = "전용 로그인 창에는 Google Chrome이 필요합니다. 앱에서 로그인한 뒤 사용량을 다시 확인하세요."
                await model.openAccount(profile.key, provider: provider, number: profile.number)
                return
            }
            await login.start(key: profile.key, login: authenticate)
            guard !Task.isCancelled else { return }
            if let result = login.reading, result.status != "ok", result.identity != nil {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                await login.start(key: profile.key, login: false)
            }
            guard !Task.isCancelled else { return }
            guard let reading = login.reading, reading.status == "ok",
                  let address = reading.identity?.email,
                  reading.windows?.contains(where: { !$0.isExpired && $0.remaining != nil }) == true,
                  provider.id != "claude" || reading.source == "Claude Code" else {
                error = login.message.isEmpty ? "로그인한 계정의 사용량을 확인하지 못했습니다. 다시 확인하세요." : login.message
                if authenticate && model.managedProfiles[profile.key] != nil {
                    await model.openAccount(profile.key, provider: provider, number: profile.number)
                }
                return
            }
            if let desktop = reading.desktopIdentity, desktop.email.caseInsensitiveCompare(address) != .orderedSame {
                error = "앱 계정과 로그인 계정이 다릅니다. \(desktop.email)로 로그인하세요."
                return
            }
            save(profile, address: address)
            if completed {
                await model.openAccount(profile.key, provider: provider, number: profile.number)
            }
        }
    }

    private func save(_ profile: ProfileApp, address: String) {
        if let bound = model.accountConnections[profile.key], bound.caseInsensitiveCompare(address) != .orderedSame {
            error = "이 프로필은 \(bound) 계정용입니다. 해당 이메일로 다시 로그인하세요."
            return
        }
        for n in profile.provider.numbers where n != profile.number {
            let other = "\(profile.provider.id)\(n)"
            let existing = model.accountConnections[other] ?? model.data[other]?.identity?.email
            if existing?.caseInsensitiveCompare(address) == .orderedSame {
                error = "\(profile.provider.accountName(n))에 등록된 계정입니다. 다른 계정으로 로그인하세요."
                return
            }
        }
        model.connectAccount(profile.key, email: address)
        error = ""
        completed = true
    }
}
