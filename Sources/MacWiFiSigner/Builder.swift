import Foundation

/// Fabrique une appli signée prête à installer : par Xcode pour un projet, ou en re-signant un .ipa.
enum Builder {

    enum Failure: LocalizedError {
        case missing(String), build(String), noProduct, ipa(String), sign(String), noProfile

        var errorDescription: String? {
            switch self {
            case .missing(let p): return "Introuvable : \(p)"
            case .build(let log): return "La compilation a échoué.\n\(Builder.explain(log))"
            case .noProduct: return "La compilation n'a produit aucune appli iOS (.app)."
            case .ipa(let why): return "Le .ipa n'a pas pu être ouvert : \(why)"
            case .sign(let why): return "La signature a échoué : \(why)"
            case .noProfile: return "Xcode n'a pas fourni de profil de provisionnement. Ouvre Xcode › Réglages › Comptes et vérifie que ton identifiant Apple y est connecté."
            }
        }
    }

    /// Une appli construite, avec la date de fin de son profil.
    struct Product {
        let app: URL
        /// Celui de l'appli, avec la date de fin la plus proche s'il y a des extensions.
        var profile: Profile
        /// Identifiants des extensions signées avec elle.
        var extensions: [String] = []
    }

    typealias Log = (String) -> Void

    static func build(_ item: SignedApp, for device: Device?, log: @escaping Log) throws -> Product {
        switch item.kind {
        case .project: return try buildProject(item, device: device, log: log)
        case .ipa: return try resignIPA(item, device: device, log: log)
        }
    }

    /// Lance xcodebuild ; s'il manque la prise en charge d'iOS (Xcode tout neuf), la télécharge et recommence.
    static func xcodebuild(_ args: [String], timeout: TimeInterval, log: Log, onLine: ((String) -> Void)? = nil) -> Shell.Result {
        let r = Shell.run("/usr/bin/xcrun", ["xcodebuild"] + args, timeout: timeout, onLine: onLine)
        guard !r.ok, missingPlatform(r.output) else { return r }
        log("Xcode n'a pas encore la prise en charge d'iOS : téléchargement (plusieurs Go, une seule fois)…")
        let d = Shell.run("/usr/bin/xcrun", ["xcodebuild", "-downloadPlatform", "iOS"], timeout: 3 * 3600)
        guard d.ok else { return d }
        return Shell.run("/usr/bin/xcrun", ["xcodebuild"] + args, timeout: timeout, onLine: onLine)
    }

    static func missingPlatform(_ log: String) -> Bool {
        log.range(of: #"iOS [0-9.]+ is not installed"#, options: .regularExpression) != nil
    }

    // MARK: - Projet Xcode

    static func buildProject(_ item: SignedApp, device: Device?, log: @escaping Log) throws -> Product {
        let path = (item.path as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: path) else { throw Failure.missing(path) }
        guard let scheme = item.scheme, !scheme.isEmpty else { throw Failure.build("Aucun schéma choisi.") }
        if item.gitPull { pull(projectPath: path, log: log) }
        let derived = Store.buildsURL.appendingPathComponent(item.id.uuidString, isDirectory: true)
        let products = derived.appendingPathComponent("Build/Products/\(item.configuration)-iphoneos", isDirectory: true)
        try? FileManager.default.removeItem(at: products)

        var args = [path.hasSuffix(".xcworkspace") ? "-workspace" : "-project", path,
                    "-scheme", scheme,
                    "-configuration", item.configuration,
                    "-destination", device.map { "id=\($0.udid)" } ?? "generic/platform=iOS",
                    "-derivedDataPath", derived.path,
                    "build"] + Xcode.accountOptions()
        if let team = item.teamID, !team.isEmpty {
            args += ["DEVELOPMENT_TEAM=\(team)", "CODE_SIGN_STYLE=Automatic"]
        }
        log("xcodebuild \(scheme) (\(item.configuration))…")
        let r = xcodebuild(args, timeout: 3600, log: log, onLine: { line in
            if line.contains("error:") || line.hasPrefix("** ") { log(line) }
        })
        guard r.ok else { throw Failure.build(r.tail(15)) }
        guard let app = firstApp(in: products) else { throw Failure.noProduct }
        guard var profile = Profile.of(app: app) else { throw Failure.noProfile }
        for p in extensions(of: app).compactMap(Profile.of(app:)) { profile = profile.limited(by: p) }
        return Product(app: app, profile: profile)
    }

    /// Met le dépôt git du projet à jour (sans jamais écraser de modification locale).
    static func pull(projectPath: String, log: Log) {
        let dir = URL(fileURLWithPath: projectPath).deletingLastPathComponent().path
        let root = Shell.run("/usr/bin/git", ["-C", dir, "rev-parse", "--show-toplevel"], timeout: 30)
        guard root.ok else { log("Pas un dépôt git : compilation du code tel quel."); return }
        let top = root.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = Shell.run("/usr/bin/git", ["-C", top, "pull", "--ff-only", "--quiet"], timeout: 300)
        log(r.ok ? "Code à jour (git pull)." : "git pull impossible, compilation du code actuel : \(r.tail(2))")
    }

    /// Adresse GitHub suivie par le dossier du projet (« github.com/auteur/depot »), nil s'il n'en suit aucune.
    static func gitHubAddress(projectPath: String) -> String? {
        let dir = URL(fileURLWithPath: (projectPath as NSString).expandingTildeInPath).deletingLastPathComponent().path
        guard Shell.run("/usr/bin/git", ["-C", dir, "rev-parse", "@{u}"], timeout: 15).ok else { return nil }
        let r = Shell.run("/usr/bin/git", ["-C", dir, "remote", "get-url", "origin"], timeout: 15)
        return r.ok ? gitHubAddress(remote: r.output) : nil
    }

    static func gitHubAddress(remote: String) -> String? {
        let t = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        // Sans ce qui précède « github.com » : l'adresse peut contenir un mot de passe
        guard let r = t.range(of: "github.com") else { return nil }
        let path = t[r.upperBound...].drop { $0 == ":" || $0 == "/" }
        guard let s = GitHubIPA.parse(String(path)) else { return nil }
        return "github.com/\(s.repo)"
    }

    /// Dernière version publiée du code (commit de la branche suivie, après `git fetch`), nil si pas un dépôt git.
    static func remoteHead(projectPath: String) -> String? {
        let dir = URL(fileURLWithPath: (projectPath as NSString).expandingTildeInPath).deletingLastPathComponent().path
        let root = Shell.run("/usr/bin/git", ["-C", dir, "rev-parse", "--show-toplevel"], timeout: 30)
        guard root.ok else { return nil }
        let top = root.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Shell.run("/usr/bin/git", ["-C", top, "fetch", "--quiet"], timeout: 120).ok else { return nil }
        let r = Shell.run("/usr/bin/git", ["-C", top, "rev-parse", "@{u}"], timeout: 30)
        return r.ok ? r.output.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    /// Schémas d'un projet ou d'un espace de travail.
    static func schemes(of path: String) -> [String] {
        let p = (path as NSString).expandingTildeInPath
        let r = Shell.run("/usr/bin/xcrun", ["xcodebuild", "-list", "-json",
                                             p.hasSuffix(".xcworkspace") ? "-workspace" : "-project", p], timeout: 120)
        guard r.ok, let start = r.output.firstIndex(of: "{"),
              let root = try? JSONSerialization.jsonObject(with: Data(r.output[start...].utf8)) as? [String: Any]
        else { return [] }
        let body = (root["project"] ?? root["workspace"]) as? [String: Any]
        return body?["schemes"] as? [String] ?? []
    }

    // MARK: - .ipa

    struct IPAInfo: Equatable { var name: String; var bundleID: String; var version: String }

    /// Nom, identifiant et version d'un .ipa, sans l'ouvrir en entier.
    static func ipaInfo(_ ipa: URL) -> IPAInfo? {
        let list = Shell.run("/usr/bin/unzip", ["-Z1", ipa.path], timeout: 60)
        guard let entry = list.output.split(separator: "\n").map(String.init).first(where: {
            let p = $0.split(separator: "/")
            return p.count == 3 && p[0] == "Payload" && p[1].hasSuffix(".app") && p[2] == "Info.plist"
        }) else { return nil }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mws-ipa-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard Shell.run("/usr/bin/unzip", ["-q", "-j", ipa.path, entry, "-d", tmp.path], timeout: 60).ok else { return nil }
        let info = tmp.appendingPathComponent("Info.plist")
        guard let id = plistValue(info, "CFBundleIdentifier") else { return nil }
        return IPAInfo(name: plistValue(info, "CFBundleDisplayName") ?? plistValue(info, "CFBundleName") ?? ipa.deletingPathExtension().lastPathComponent,
                       bundleID: id, version: plistValue(info, "CFBundleShortVersionString") ?? "")
    }

    /// Le projet Xcode déjà suivi qui donne cette même appli : installer le .ipa à côté ferait un doublon.
    static func trackedProject(bundleID: String, config: Config, state: State) -> SignedApp? {
        config.apps.first { app in
            guard app.kind == .project else { return false }
            if state.records.contains(where: { $0.appID == app.id && $0.bundleID == bundleID }) { return true }
            let file = URL(fileURLWithPath: (app.path as NSString).expandingTildeInPath).appendingPathComponent("project.pbxproj")
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
            return text.contains("PRODUCT_BUNDLE_IDENTIFIER = \(bundleID);") || text.contains("PRODUCT_BUNDLE_IDENTIFIER = \"\(bundleID)\";")
        }
    }

    /// Identifiant propre à l'équipe : celui de l'auteur est déjà pris chez Apple.
    static func personalBundleID(_ original: String, team: String) -> String {
        let suffix = "." + team.lowercased()
        return original.hasSuffix(suffix) ? original : original + suffix
    }

    /// Re-signe un .ipa avec un profil obtenu par Xcode pour le même identifiant de bundle
    /// (un petit projet « coquille » est construit une fois pour que Xcode crée ou renouvelle le profil).
    static func resignIPA(_ item: SignedApp, device: Device?, log: @escaping Log) throws -> Product {
        let ipa = URL(fileURLWithPath: (item.path as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: ipa.path) else { throw Failure.missing(ipa.path) }
        guard let team = item.teamID, !team.isEmpty else {
            throw Failure.sign("choisis une équipe de développement pour ce .ipa.")
        }
        let work = Store.buildsURL.appendingPathComponent(item.id.uuidString, isDirectory: true)
        let unpacked = work.appendingPathComponent("ipa", isDirectory: true)
        // Coquilles des versions jusqu'à la 1.4 : une par appli, plus utilisées
        for old in ["coquille", "coquille-build"] { try? FileManager.default.removeItem(at: work.appendingPathComponent(old)) }
        try? FileManager.default.removeItem(at: unpacked)
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)

        log("Ouverture du .ipa…")
        let unzip = Shell.run("/usr/bin/ditto", ["-x", "-k", ipa.path, unpacked.path], timeout: 600)
        guard unzip.ok else { throw Failure.ipa(unzip.tail(3)) }
        guard let app = firstApp(in: unpacked.appendingPathComponent("Payload")) else { throw Failure.ipa("pas de dossier Payload/*.app") }

        let info = app.appendingPathComponent("Info.plist")
        let original = plistValue(info, "CFBundleIdentifier") ?? ""
        let bundleID = item.bundleIDOverride.flatMap { $0.isEmpty ? nil : $0 } ?? original
        guard !bundleID.isEmpty else { throw Failure.ipa("identifiant de bundle introuvable") }

        // Montre (compagnon) et extensions d'un autre genre : pas de profil possible par ce chemin.
        for extra in ["Watch", "Extensions"] { try? FileManager.default.removeItem(at: app.appendingPathComponent(extra)) }

        log("Profil pour \(bundleID)…")
        let wanted = wantedEntitlements(app)
        let stub = try stubApp(bundleID: bundleID, team: team, entitlements: wanted, device: device, work: work, log: log)
        guard let profile = Profile.of(app: stub) else { throw Failure.noProfile }
        let identity = try signingIdentity(of: stub)

        // Widgets, partage… : chacun a son identifiant et son profil. Si Apple en refuse un (10 identifiants par semaine
        // avec un compte gratuit), l'appli s'installe sans lui.
        var product = Product(app: app, profile: profile)
        for ext in extensions(of: app) {
            let name = ext.deletingPathExtension().lastPathComponent
            do {
                guard let own = plistValue(ext.appendingPathComponent("Info.plist"), "CFBundleIdentifier"),
                      let id = extensionBundleID(own, original: original, new: bundleID) else { throw Failure.ipa("identifiant de \(name) inattendu") }
                log("Profil pour \(id)…")
                let need = wantedEntitlements(ext)
                let extStub = try stubApp(bundleID: id, team: team, entitlements: need, device: device, work: work, log: log)
                guard let p = Profile.of(app: extStub) else { throw Failure.noProfile }
                // Le trousseau de l'appli en premier : l'extension y retrouve la connexion sans rien d'autre à configurer.
                var ent = signingEntitlements(p, wanted: need)
                ent["keychain-access-groups"] = ["\(p.teamID).\(bundleID)", "\(p.teamID).\(id)"]
                if id != own { setBundleID(id, in: ext) }
                try sign(ext, profileFrom: extStub, entitlements: ent, identity: signingIdentity(of: extStub), work: work)
                product.extensions.append(id)
                product.profile = product.profile.limited(by: p)
            } catch {
                if Xcode.screenLocked { throw error }
                try? FileManager.default.removeItem(at: ext)
                log("\(name) retirée, l'appli s'installe sans elle : \(firstLine(error.localizedDescription))")
            }
        }
        if bundleID != original { setBundleID(bundleID, in: app) }
        log("Signature…")
        try sign(app, profileFrom: stub, entitlements: signingEntitlements(profile, wanted: wanted), identity: identity, work: work)
        return product
    }

    /// Les extensions que l'appli contient (« PlugIns/*.appex »), et rien d'autre dans ce dossier.
    static func extensions(of app: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: app.appendingPathComponent("PlugIns"), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "appex" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Une extension du .ipa n'a pas encore de profil : il faudra le compte Apple, donc un Mac déverrouillé.
    static func needsNewProfile(_ item: SignedApp) -> Bool {
        guard item.kind == .ipa, let team = item.teamID else { return false }
        let ipa = URL(fileURLWithPath: (item.path as NSString).expandingTildeInPath)
        guard let original = ipaInfo(ipa)?.bundleID else { return false }
        let new = item.bundleIDOverride.flatMap { $0.isEmpty ? nil : $0 } ?? original
        return extensionIDs(in: ipa).compactMap { extensionBundleID($0, original: original, new: new) }.contains { !ProfileCache.owns(bundleID: $0, team: team) }
    }

    /// Identifiants des extensions d'un .ipa, sans l'ouvrir en entier.
    static func extensionIDs(in ipa: URL) -> [String] {
        let list = Shell.run("/usr/bin/unzip", ["-Z1", ipa.path], timeout: 60)
        return list.output.split(separator: "\n").map(String.init).filter {
            let p = $0.split(separator: "/")
            return p.count == 5 && p[0] == "Payload" && p[2] == "PlugIns" && p[3].hasSuffix(".appex") && p[4] == "Info.plist"
        }.compactMap { entry in
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mws-ext-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tmp) }
            guard Shell.run("/usr/bin/unzip", ["-q", "-j", ipa.path, entry, "-d", tmp.path], timeout: 60).ok else { return nil }
            return plistValue(tmp.appendingPathComponent("Info.plist"), "CFBundleIdentifier")
        }
    }

    /// iOS exige que l'identifiant d'une extension commence par celui de l'appli : « com.a.appli.widget » suit « com.a.appli ».
    static func extensionBundleID(_ id: String, original: String, new: String) -> String? {
        guard id.hasPrefix(original + "."), id.count > original.count + 1 else { return nil }
        return new + id.dropFirst(original.count)
    }

    private static func setBundleID(_ id: String, in bundle: URL) {
        Shell.run("/usr/bin/plutil", ["-replace", "CFBundleIdentifier", "-string", id, bundle.appendingPathComponent("Info.plist").path])
    }

    private static func firstLine(_ s: String) -> String {
        let l = s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return l.first { $0.contains("error:") } ?? l.first { $0.hasPrefix("➜") } ?? l.first ?? s
    }

    /// Signe une appli ou une extension avec son profil : d'abord ce qui est imbriqué (bibliothèques, frameworks), puis elle.
    private static func sign(_ bundle: URL, profileFrom stub: URL, entitlements: [String: Any], identity: String, work: URL) throws {
        let target = bundle.appendingPathComponent("embedded.mobileprovision")
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: stub.appendingPathComponent("embedded.mobileprovision"), to: target)
        let file = work.appendingPathComponent("entitlements.plist")
        try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0).write(to: file)
        let frameworks = bundle.appendingPathComponent("Frameworks")
        for f in (try? FileManager.default.contentsOfDirectory(at: frameworks, includingPropertiesForKeys: nil)) ?? []
        where ["framework", "dylib"].contains(f.pathExtension) {
            let r = Shell.run("/usr/bin/codesign", ["--force", "--sign", identity, "--timestamp=none", f.path], timeout: 300)
            guard r.ok else { throw Failure.sign(r.tail(3)) }
        }
        let r = Shell.run("/usr/bin/codesign", ["--force", "--sign", identity, "--timestamp=none", "--entitlements", file.path, bundle.path], timeout: 600)
        guard r.ok else { throw Failure.sign(r.tail(3)) }
    }

    /// Ce qu'une appli peut demander en plus avec un compte gratuit (Santé, Maison…). Le reste (notifications push, iCloud,
    /// groupes d'applis, qui portent le nom de l'auteur) ne peut pas suivre.
    static let allowed: Set<String> = [
        "com.apple.developer.healthkit", "com.apple.developer.healthkit.access", "com.apple.developer.healthkit.background-delivery",
        "com.apple.developer.homekit", "com.apple.developer.default-data-protection",
    ]

    /// Les droits inscrits dans le .ipa par son auteur, réduits à ceux qu'un compte gratuit accepte.
    static func wantedEntitlements(_ bundle: URL) -> [String: Any] {
        let r = Shell.run("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", bundle.path], timeout: 60)
        guard r.ok, let s = r.output.range(of: "<?xml"), let e = r.output.range(of: "</plist>"),
              let p = try? PropertyListSerialization.propertyList(from: Data(r.output[s.lowerBound..<e.upperBound].utf8), format: nil) as? [String: Any]
        else { return [:] }
        return p.filter { allowed.contains($0.key) }
    }

    /// Droits à mettre dans la signature : ceux du profil, sans les jokers.
    static func signingEntitlements(_ profile: Profile, wanted: [String: Any] = [:]) -> [String: Any] {
        var ent: [String: Any] = [:]
        for (k, v) in profile.entitlements {
            if let s = v as? String, s.contains("*") { continue }
            if let a = v as? [String], a.contains(where: { $0.contains("*") }) {
                if k == "keychain-access-groups" { ent[k] = ["\(profile.teamID).\(profile.bundleID)"] }
                continue
            }
            ent[k] = v
        }
        // La valeur voulue par l'appli, si Apple a accordé ce droit
        for (k, v) in wanted where profile.entitlements[k] != nil { ent[k] = v }
        ent["application-identifier"] = profile.appIdentifier
        ent["com.apple.developer.team-identifier"] = profile.teamID
        return ent
    }

    /// Construit (ou reconstruit) le projet coquille pour obtenir un profil à jour.
    static func stubApp(bundleID: String, team: String, entitlements: [String: Any] = [:], device: Device?, work: URL, log: @escaping Log) throws -> URL {
        // Un dossier par identifiant : la coquille de l'appli sert encore après celle du widget
        let dir = work.appendingPathComponent("coquilles/\(bundleID)", isDirectory: true)
        try StubProject.write(to: dir, bundleID: bundleID, team: team, entitlements: entitlements)
        let derived = dir.appendingPathComponent("build", isDirectory: true)
        try? FileManager.default.removeItem(at: derived.appendingPathComponent("Build/Products"))
        let r = xcodebuild(["-project", dir.appendingPathComponent("Coquille.xcodeproj").path,
                                             "-scheme", "Coquille", "-configuration", "Release",
                                             "-destination", device.map { "id=\($0.udid)" } ?? "generic/platform=iOS",
                                             "-derivedDataPath", derived.path,
                                             "build"] + Xcode.accountOptions(),
                           timeout: 1800, log: log)
        // Mac verrouillé : c'est le compte qui manque, pas les droits
        if !r.ok, !entitlements.isEmpty, !Xcode.screenLocked {
            log("Apple refuse les droits demandés par l'appli (\(entitlements.keys.sorted().joined(separator: ", "))) : essai sans eux…")
            return try stubApp(bundleID: bundleID, team: team, device: device, work: work, log: log)
        }
        guard r.ok else { throw Failure.build(r.tail(15)) }
        guard let app = firstApp(in: derived.appendingPathComponent("Build/Products/Release-iphoneos")) else { throw Failure.noProduct }
        return app
    }

    /// Empreinte du certificat qui a signé l'appli coquille.
    static func signingIdentity(of app: URL) throws -> String {
        let r = Shell.run("/usr/bin/codesign", ["-dvv", app.path], timeout: 30)
        let authority = r.output.split(separator: "\n").first { $0.hasPrefix("Authority=") }
            .map { String($0.dropFirst("Authority=".count)) }
        guard let authority else { throw Failure.sign("certificat de l'appli coquille introuvable") }
        let ids = Identities.codesigning().filter { $0.name == authority }
        guard ids.count >= 1 else { throw Failure.sign("certificat « \(authority) » absent du trousseau") }
        return ids[0].sha
    }

    // MARK: - Outils

    static func firstApp(in dir: URL) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.pathExtension == "app" }.sorted { $0.lastPathComponent < $1.lastPathComponent }.first
    }

    static func plistValue(_ url: URL, _ key: String) -> String? {
        guard let data = try? Data(contentsOf: url),
              let p = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return p[key] as? String
    }

    /// Une installation ratée, en une phrase puis la première vraie ligne d'erreur (devicectl en écrit des dizaines).
    static func explainInstall(_ output: String) -> String {
        let l = output.lowercased()
        let error = output.split(separator: "\n").first { $0.contains("ERROR") }.map { $0.trimmingCharacters(in: .whitespaces) }
        let detail = error ?? output.split(separator: "\n").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        if ["connection with the remote side", "failed to connect", "e8000112", "timed out", "network"].contains(where: l.contains) {
            return "la connexion a été coupée. Garde l'appareil déverrouillé, près du Wi-Fi. (\(detail))"
        }
        return explain(detail.isEmpty ? output : detail)
    }

    /// Traduit les erreurs les plus courantes de xcodebuild en français clair.
    static func explain(_ log: String) -> String {
        let l = log.lowercased()
        var hints: [String] = []
        if l.contains("no account") || l.contains("no accounts") || l.contains("sign in") {
            hints.append("➜ Connecte ton identifiant Apple dans Xcode › Réglages › Comptes.")
        }
        if l.contains("maximum number of apps") || l.contains("limit") && l.contains("app id") {
            hints.append("➜ Un compte gratuit est limité à 3 applis installées et 10 identifiants par semaine : supprime une appli de l'iPhone ou attends quelques jours.")
        }
        if l.contains("not available") && l.contains("bundle identifier") || l.contains("cannot be registered") {
            hints.append("➜ Cet identifiant de bundle est pris par un autre développeur : donne-lui un identifiant à toi (ex. com.tonnom.appli).")
        }
        if l.contains("requires a development team") {
            hints.append("➜ Choisis ton équipe dans « Modifier » (elle apparaît après une première signature : ouvre le projet une fois dans Xcode, onglet Signing & Capabilities, et choisis ton équipe « Personal Team »).")
        }
        if l.contains("developer mode") {
            hints.append("➜ Active le mode développeur sur l'iPhone (Réglages › Confidentialité et sécurité).")
        }
        if l.contains("unable to find a destination") || l.contains("is not connected") {
            hints.append("➜ L'iPhone n'est pas joignable : même Wi-Fi que le Mac, déverrouillé, et jumelé une fois par câble avec « Se connecter via le réseau » dans Xcode.")
        }
        return (hints + [log]).joined(separator: "\n")
    }
}

/// Petit projet iOS vide, avec signature automatique, pour faire créer un profil par Xcode.
enum StubProject {

    static func write(to dir: URL, bundleID: String, team: String, entitlements: [String: Any] = [:]) throws {
        let fm = FileManager.default
        let proj = dir.appendingPathComponent("Coquille.xcodeproj", isDirectory: true)
        try fm.createDirectory(at: proj, withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("Coquille"), withIntermediateDirectories: true)
        try mainSwift.write(to: dir.appendingPathComponent("Coquille/main.swift"), atomically: true, encoding: .utf8)
        let file = dir.appendingPathComponent("Coquille.entitlements")
        if entitlements.isEmpty { try? fm.removeItem(at: file) } else {
            try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0).write(to: file)
        }
        try pbxproj(bundleID: bundleID, team: team, entitlements: !entitlements.isEmpty)
            .write(to: proj.appendingPathComponent("project.pbxproj"), atomically: true, encoding: .utf8)
    }

    static let mainSwift = """
    import UIKit
    _ = UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, nil)

    """

    static func pbxproj(bundleID: String, team: String, entitlements: Bool = false) -> String {
        // Identifiants d'objets fixes : le projet est réécrit à chaque fois, à l'identique.
        let settings = { (config: String) in """
                    ASSETCATALOG_COMPILER_APPICON_NAME = "";
                    CODE_SIGN_STYLE = Automatic;\(entitlements ? "\n            CODE_SIGN_ENTITLEMENTS = Coquille.entitlements;" : "")
                    CURRENT_PROJECT_VERSION = 1;
                    DEVELOPMENT_TEAM = \(team);
                    GENERATE_INFOPLIST_FILE = YES;
                    INFOPLIST_KEY_UILaunchScreen_Generation = YES;
                    IPHONEOS_DEPLOYMENT_TARGET = 15.0;
                    MARKETING_VERSION = 1.0;
                    PRODUCT_BUNDLE_IDENTIFIER = "\(bundleID)";
                    PRODUCT_NAME = Coquille;
                    SDKROOT = iphoneos;
                    SWIFT_VERSION = 5.0;
                    TARGETED_DEVICE_FAMILY = "1,2";
                    \(config == "Debug" ? "SWIFT_OPTIMIZATION_LEVEL = \"-Onone\";" : "SWIFT_COMPILATION_MODE = wholemodule;")
        """ }
        return """
        // !$*UTF8*$!
        {
            archiveVersion = 1;
            classes = {};
            objectVersion = 56;
            objects = {
                A10000000000000000000001 = {isa = PBXBuildFile; fileRef = A10000000000000000000002; };
                A10000000000000000000002 = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = main.swift; sourceTree = "<group>"; };
                A10000000000000000000003 = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = Coquille.app; sourceTree = BUILT_PRODUCTS_DIR; };
                A10000000000000000000010 = {isa = PBXGroup; children = (A10000000000000000000011, A10000000000000000000012); sourceTree = "<group>"; };
                A10000000000000000000011 = {isa = PBXGroup; children = (A10000000000000000000002); path = Coquille; sourceTree = "<group>"; };
                A10000000000000000000012 = {isa = PBXGroup; children = (A10000000000000000000003); name = Products; sourceTree = "<group>"; };
                A10000000000000000000020 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (A10000000000000000000001); runOnlyForDeploymentPostprocessing = 0; };
                A10000000000000000000021 = {isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
                A10000000000000000000022 = {isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
                A10000000000000000000030 = {isa = PBXNativeTarget; buildConfigurationList = A10000000000000000000050; buildPhases = (A10000000000000000000020, A10000000000000000000021, A10000000000000000000022); buildRules = (); dependencies = (); name = Coquille; productName = Coquille; productReference = A10000000000000000000003; productType = "com.apple.product-type.application"; };
                A10000000000000000000040 = {isa = PBXProject; attributes = {BuildIndependentTargetsInParallel = 1; LastUpgradeCheck = 1500; TargetAttributes = {A10000000000000000000030 = {CreatedOnToolsVersion = 15.0; }; }; }; buildConfigurationList = A10000000000000000000060; compatibilityVersion = "Xcode 14.0"; developmentRegion = fr; hasScannedForEncodings = 0; knownRegions = (fr, Base); mainGroup = A10000000000000000000010; productRefGroup = A10000000000000000000012; projectDirPath = ""; projectRoot = ""; targets = (A10000000000000000000030); };
                A10000000000000000000051 = {isa = XCBuildConfiguration; buildSettings = {
        \(settings("Debug"))
                }; name = Debug; };
                A10000000000000000000052 = {isa = XCBuildConfiguration; buildSettings = {
        \(settings("Release"))
                }; name = Release; };
                A10000000000000000000050 = {isa = XCConfigurationList; buildConfigurations = (A10000000000000000000051, A10000000000000000000052); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };
                A10000000000000000000061 = {isa = XCBuildConfiguration; buildSettings = {SDKROOT = iphoneos; }; name = Debug; };
                A10000000000000000000062 = {isa = XCBuildConfiguration; buildSettings = {SDKROOT = iphoneos; }; name = Release; };
                A10000000000000000000060 = {isa = XCConfigurationList; buildConfigurations = (A10000000000000000000061, A10000000000000000000062); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; };
            };
            rootObject = A10000000000000000000040;
        }

        """
    }
}
