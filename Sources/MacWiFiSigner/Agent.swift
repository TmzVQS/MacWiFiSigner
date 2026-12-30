import Foundation

/// L'agent launchd qui lance `Mac Wi-Fi Signer --check` toutes les 30 minutes et à l'ouverture de session.
enum Agent {
    static let label = "io.github.tmzvqs.macwifisigner"

    private static let versionKey = "agent.version"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    /// Contenu du fichier de l'agent (testé à part).
    static func plist(executable: String, interval: Int = 1800) -> [String: Any] {
        [
            "Label": label,
            "ProgramArguments": [executable, "--check"],
            "StartInterval": interval,
            "RunAtLoad": true,
            // Une seule vérification à la fois, et jamais en priorité sur ce que fait l'utilisateur
            "ProcessType": "Background",
            "LowPriorityIO": true,
            "StandardOutPath": Store.folder.appendingPathComponent("agent.log").path,
            "StandardErrorPath": Store.folder.appendingPathComponent("agent.log").path,
        ]
    }

    /// Écrit l'agent (en pointant sur l'appli à son emplacement actuel) et le charge.
    @discardableResult
    static func install() -> String? {
        guard let exe = Bundle.main.executablePath else { return "Exécutable introuvable." }
        if Bundle.main.bundlePath.contains("/AppTranslocation/") {
            return "Glisse d'abord Mac Wi-Fi Signer dans le dossier Applications, puis relance-la."
        }
        do {
            try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plist(executable: exe), format: .xml, options: 0)
            try data.write(to: plistURL, options: .atomic)
        } catch {
            return "Impossible d'écrire l'agent : \(error.localizedDescription)"
        }
        let domain = "gui/\(getuid())"
        Shell.run("/bin/launchctl", ["bootout", "\(domain)/\(label)"], timeout: 30)
        let r = Shell.run("/bin/launchctl", ["bootstrap", domain, plistURL.path], timeout: 30)
        return r.ok ? nil : "launchctl : \(r.tail(3))"
    }

    static func uninstall() {
        Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"], timeout: 30)
        try? FileManager.default.removeItem(at: plistURL)
    }

    /// Si l'appli a été déplacée ou mise à jour, l'agent est repointé sur elle.
    static func refreshIfNeeded() {
        guard isInstalled, let exe = Bundle.main.executablePath,
              let data = try? Data(contentsOf: plistURL),
              let p = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let args = p["ProgramArguments"] as? [String] else { return }
        // macOS lie l'agent chargé à la version exacte qu'il connaît : après une mise à jour, il refuse son premier lancement.
        let version = SelfUpdate.currentVersion
        if args.first == exe, UserDefaults.standard.string(forKey: versionKey) == version { return }
        // Recharger l'agent l'arrête : pas au milieu d'une signature (20 min au plus)
        for _ in 0..<240 {
            if let lock = Lock.acquire() { lock.release(); break }
            Thread.sleep(forTimeInterval: 5)
        }
        if args.first != exe || UserDefaults.standard.string(forKey: versionKey) != version {
            if install() == nil { UserDefaults.standard.set(version, forKey: versionKey) }
        }
    }
}
