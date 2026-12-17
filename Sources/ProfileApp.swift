import AppKit

struct ProfileApp {
    let provider: Provider
    let number: Int
    var key: String { "\(provider.id)\(number)" }
    var name: String { provider.accountName(number) }
    var directory = AccountProfiles.home.appendingPathComponent("Applications", isDirectory: true)
    var url: URL { directory.appendingPathComponent("\(name).app", isDirectory: true) }
    private var identifier: String { "local.desktop.ai-usage-widget.profile.\(key)" }

    func ownsApp(token: String) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]), values.isSymbolicLink == false,
              let data = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return false }
        return plist["CFBundleIdentifier"] as? String == identifier && plist["ProfileOwner"] as? String == token
    }

    func create(token: String, executable: URL) throws {
        let files = FileManager.default
        if ownsApp(token: token) { return }
        try AccountProfiles.createDirectory(directory)
        let staging = directory.appendingPathComponent(".\(UUID().uuidString).app")
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        let contents = staging.appendingPathComponent("Contents")
        let binary = contents.appendingPathComponent("MacOS/ProfileLauncher")
        try AccountProfiles.createDirectory(binary.deletingLastPathComponent())
        try files.copyItem(at: executable, to: binary)
        var info: [String: Any] = [
            "CFBundleIdentifier": identifier, "CFBundleExecutable": "ProfileLauncher",
            "CFBundleName": name, "CFBundleDisplayName": name, "CFBundlePackageType": "APPL",
            "CFBundleVersion": "1", "LSUIElement": true, "ProfileOwner": token,
            "ProfileService": provider.id, "ProfileNumber": number
        ]
        if let icon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") {
            let resources = contents.appendingPathComponent("Resources")
            try AccountProfiles.createDirectory(resources)
            try files.copyItem(at: icon, to: resources.appendingPathComponent("AppIcon.icns"))
            info["CFBundleIconFile"] = "AppIcon.icns"
        }
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        let signer = Process()
        signer.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        signer.arguments = ["--force", "--sign", "-", staging.path]
        try signer.run()
        signer.waitUntilExit()
        guard signer.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        try files.moveItem(at: staging, to: url)
    }

    func remove(token: String) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        guard ownsApp(token: token) else { throw CocoaError(.fileWriteFileExists) }
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
}
