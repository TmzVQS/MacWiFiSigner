import Foundation

/// Un .ipa suivi sur GitHub : le plus récent des releases d'un dépôt public.
/// Le fichier est rangé dans le dossier de l'appli, avec à côté une petite fiche (d'où il vient, quelle version).
enum GitHubIPA {

    struct Source: Equatable {
        var repo: String        // « auteur/dépôt »
        var asset: String?      // nom du .ipa voulu, quand le lien le donne
    }

    struct Asset: Equatable {
        var name: String, url: String, tag: String
        /// Change dès que le fichier change, même si la release garde son numéro.
        var stamp: String
    }

    /// Ce qui est écrit à côté du .ipa téléchargé.
    struct Card: Codable, Equatable { var stamp: String; var name: String; var tag: String; var version: String }

    enum Failure: LocalizedError {
        case link, unreachable(String), none(String), download(String), unreadable, otherApp(String)
        var errorDescription: String? {
            switch self {
            case .link: return "Ce lien n'est pas un dépôt GitHub (exemple : github.com/auteur/depot)."
            case .unreachable(let why): return "GitHub n'a pas répondu, ou le dépôt n'existe pas ou est privé. \(why)"
            case .none(let repo): return "Aucun .ipa dans les dernières releases de \(repo)."
            case .download(let why): return "Le téléchargement du .ipa a échoué. \(why)"
            case .unreadable: return "Le fichier téléchargé n'est pas un .ipa lisible."
            case .otherApp(let id): return "Le .ipa de GitHub est une autre appli (\(id)) : il n'est pas installé."
            }
        }
    }

    /// « auteur/dépôt », le lien du dépôt, d'une release, ou direct vers le .ipa.
    static func parse(_ text: String) -> Source? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "www.", "github.com/"] where t.lowercased().hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count))
        }
        t = String(t.prefix { $0 != "?" && $0 != "#" })
        let parts = t.split(separator: "/").map(String.init)
        guard parts.count == 2 || (parts.count > 2 && text.lowercased().contains("github.com/")) else { return nil }
        let repo = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
        let valid = { (s: String) in
            s.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil && s != "." && s != ".."
        }
        guard valid(parts[0]), valid(repo) else { return nil }
        let last = parts.count > 2 ? parts[parts.count - 1] : ""
        return Source(repo: "\(parts[0])/\(repo)",
                      asset: last.lowercased().hasSuffix(".ipa") ? last.removingPercentEncoding ?? last : nil)
    }

    /// Le .ipa le plus récent dans la réponse de l'API (releases de la plus récente à la plus ancienne).
    static func pick(_ json: Data, asset wanted: String?) -> Asset? {
        guard let releases = try? JSONSerialization.jsonObject(with: json) as? [[String: Any]] else { return nil }
        for r in releases where r["draft"] as? Bool != true && r["prerelease"] as? Bool != true {
            for a in r["assets"] as? [[String: Any]] ?? [] {
                guard let name = a["name"] as? String, name.lowercased().hasSuffix(".ipa"),
                      wanted == nil || name == wanted,
                      let url = a["browser_download_url"] as? String, url.hasPrefix("https://github.com/") else { continue }
                // L'empreinte du contenu : un même fichier recopié dans une nouvelle release ne se réinstalle pas
                let stamp = a["digest"] as? String ?? "\(a["id"] ?? "")-\(a["updated_at"] ?? "")"
                return Asset(name: name, url: url, tag: r["tag_name"] as? String ?? "", stamp: stamp)
            }
        }
        return nil
    }

    static func latest(_ link: String) throws -> Asset {
        guard let source = parse(link) else { throw Failure.link }
        let r = Shell.run("/usr/bin/curl", ["-fsSL", "--proto", "=https", "--max-time", "30", "-H", "Accept: application/vnd.github+json",
                                            "https://api.github.com/repos/\(source.repo)/releases?per_page=30"], timeout: 40)
        guard r.ok else { throw Failure.unreachable(r.tail(1)) }
        guard let a = pick(Data(r.output.utf8), asset: source.asset) else { throw Failure.none(source.repo) }
        return a
    }

    // MARK: - Fichiers

    static func file(_ id: UUID) -> URL {
        Store.folder.appendingPathComponent("ipa", isDirectory: true).appendingPathComponent("\(id.uuidString).ipa")
    }
    private static func cardFile(_ id: UUID) -> URL { file(id).appendingPathExtension("json") }

    static func card(_ id: UUID) -> Card? {
        guard FileManager.default.fileExists(atPath: file(id).path) else { return nil }
        return Store.load(Card.self, from: cardFile(id))
    }

    static func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: file(id))
        try? FileManager.default.removeItem(at: cardFile(id))
    }

    /// Le .ipa à signer : celui de GitHub s'il a été téléchargé, sinon le fichier choisi.
    static func current(_ app: SignedApp) -> SignedApp {
        guard app.kind == .ipa, app.source != nil, card(app.id) != nil else { return app }
        var a = app
        a.path = file(app.id).path
        return a
    }

    /// Télécharge le dernier .ipa si ce n'est pas déjà fait. L'ancien reste en place tant que le nouveau n'est pas vérifié.
    static func refresh(_ app: SignedApp, log: (String) -> Void = { _ in }) throws -> Card {
        guard let link = app.source else { throw Failure.link }
        let asset = try latest(link)
        if let have = card(app.id), have.stamp == asset.stamp { return have }
        log("Téléchargement de \(asset.name) (\(asset.tag))…")
        let fm = FileManager.default
        let target = file(app.id)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = target.appendingPathExtension("nouveau")
        defer { try? fm.removeItem(at: tmp) }
        let r = Shell.run("/usr/bin/curl", ["-fsSL", "--proto", "=https", "--retry", "2", "--connect-timeout", "20",
                                            "-o", tmp.path, asset.url], timeout: 1800)
        guard r.ok else { throw Failure.download(r.tail(1)) }
        guard let info = Builder.ipaInfo(tmp) else { throw Failure.unreadable }
        // Jamais une autre appli à la place de celle qui est installée
        if let old = Builder.ipaInfo(URL(fileURLWithPath: (current(app).path as NSString).expandingTildeInPath)),
           old.bundleID != info.bundleID { throw Failure.otherApp(info.bundleID) }
        let card = Card(stamp: asset.stamp, name: asset.name, tag: asset.tag, version: info.version)
        try? fm.removeItem(at: cardFile(app.id))
        if fm.fileExists(atPath: target.path) { _ = try fm.replaceItemAt(target, withItemAt: tmp) } else { try fm.moveItem(at: tmp, to: target) }
        Store.save(card, to: cardFile(app.id))
        return card
    }
}
