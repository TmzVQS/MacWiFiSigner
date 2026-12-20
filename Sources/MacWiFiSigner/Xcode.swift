import Foundation

/// Où est Xcode, et est-il prêt ?
enum Xcode {

    enum Status: Equatable { case missing, needsFirstLaunch, ready }

    static let appStoreURL = URL(string: "macappstore://apps.apple.com/app/id497799835")!

    /// Xcode.app, dans Applications (nom d'une bêta compris).
    static var app: URL? {
        let fm = FileManager.default
        let usual = URL(fileURLWithPath: "/Applications/Xcode.app")
        if fm.fileExists(atPath: usual.path) { return usual }
        let found = (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Applications"), includingPropertiesForKeys: nil)) ?? []
        return found.filter { $0.lastPathComponent.hasPrefix("Xcode") && $0.pathExtension == "app" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }.first
    }

    /// Dossier à imposer quand le Mac pointe sur les seuls outils en ligne de commande ; nil si tout est en ordre.
    static var developerDirOverride: String? {
        if ProcessInfo.processInfo.environment["DEVELOPER_DIR"] != nil { return nil }
        let link = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")) ?? ""
        if link.contains(".app/"), FileManager.default.fileExists(atPath: link) { return nil }
        return app?.appendingPathComponent("Contents/Developer").path
    }

    static func status() -> Status {
        guard app != nil || developerDirOverride != nil else { return .missing }
        let r = Shell.run("/usr/bin/xcrun", ["xcodebuild", "-checkFirstLaunchStatus"], timeout: 60)
        return r.ok ? .ready : .needsFirstLaunch
    }
}
