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
        let profile: Profile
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
        guard let profile = Profile.of(app: app) else { throw Failure.noProfile }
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

        log("Profil pour \(bundleID)…")
        let stub = try stubApp(bundleID: bundleID, team: team, device: device, work: work, log: log)
        guard let profile = Profile.of(app: stub) else { throw Failure.noProfile }
        let identity = try signingIdentity(of: stub)

        // Les extensions (widgets, partage…) demanderaient chacune leur propre identifiant :
        // un compte gratuit en a trop peu. On les retire, comme le propose AltStore.
        for extra in ["PlugIns", "Watch", "Extensions"] {
            try? FileManager.default.removeItem(at: app.appendingPathComponent(extra))
        }
        if bundleID != original {
            Shell.run("/usr/bin/plutil", ["-replace", "CFBundleIdentifier", "-string", bundleID, info.path])
        }
        try? FileManager.default.removeItem(at: app.appendingPathComponent("embedded.mobileprovision"))
        try FileManager.default.copyItem(at: stub.appendingPathComponent("embedded.mobileprovision"),
                                         to: app.appendingPathComponent("embedded.mobileprovision"))

        let entitlementsURL = work.appendingPathComponent("entitlements.plist")
        let ent = signingEntitlements(profile)
        let data = try PropertyListSerialization.data(fromPropertyList: ent, format: .xml, options: 0)
        try data.write(to: entitlementsURL)

        log("Signature…")
        // D'abord ce qui est imbriqué (bibliothèques, frameworks), puis l'appli elle-même.
        let frameworks = app.appendingPathComponent("Frameworks")
        if let items = try? FileManager.default.contentsOfDirectory(at: frameworks, includingPropertiesForKeys: nil) {
            for f in items where ["framework", "dylib"].contains(f.pathExtension) {
                let r = Shell.run("/usr/bin/codesign", ["--force", "--sign", identity, "--timestamp=none", f.path], timeout: 300)
                guard r.ok else { throw Failure.sign(r.tail(3)) }
            }
        }
        let r = Shell.run("/usr/bin/codesign", ["--force", "--sign", identity, "--timestamp=none",
                                                "--entitlements", entitlementsURL.path, app.path], timeout: 600)
        guard r.ok else { throw Failure.sign(r.tail(3)) }
        return Product(app: app, profile: profile)
    }

    /// Droits à mettre dans la signature : ceux du profil, sans les jokers.
    static func signingEntitlements(_ profile: Profile) -> [String: Any] {
        var ent: [String: Any] = [:]
        for (k, v) in profile.entitlements {
            if let s = v as? String, s.contains("*") { continue }
            if let a = v as? [String], a.contains(where: { $0.contains("*") }) {
                if k == "keychain-access-groups" { ent[k] = ["\(profile.teamID).\(profile.bundleID)"] }
                continue
            }
            ent[k] = v
        }
        ent["application-identifier"] = profile.appIdentifier
        ent["com.apple.developer.team-identifier"] = profile.teamID
        return ent
    }

    /// Construit (ou reconstruit) le projet coquille pour obtenir un profil à jour.
    static func stubApp(bundleID: String, team: String, device: Device?, work: URL, log: @escaping Log) throws -> URL {
        let dir = work.appendingPathComponent("coquille", isDirectory: true)
        try StubProject.write(to: dir, bundleID: bundleID, team: team)
        let derived = work.appendingPathComponent("coquille-build", isDirectory: true)
        let r = xcodebuild(["-project", dir.appendingPathComponent("Coquille.xcodeproj").path,
                                             "-scheme", "Coquille", "-configuration", "Release",
                                             "-destination", device.map { "id=\($0.udid)" } ?? "generic/platform=iOS",
                                             "-derivedDataPath", derived.path,
                                             "build"] + Xcode.accountOptions(),
                           timeout: 1800, log: log)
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

    static func write(to dir: URL, bundleID: String, team: String) throws {
        let fm = FileManager.default
        let proj = dir.appendingPathComponent("Coquille.xcodeproj", isDirectory: true)
        try fm.createDirectory(at: proj, withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("Coquille"), withIntermediateDirectories: true)
        try mainSwift.write(to: dir.appendingPathComponent("Coquille/main.swift"), atomically: true, encoding: .utf8)
        try pbxproj(bundleID: bundleID, team: team)
            .write(to: proj.appendingPathComponent("project.pbxproj"), atomically: true, encoding: .utf8)
    }

    static let mainSwift = """
    import UIKit
    _ = UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, nil)

    """

    static func pbxproj(bundleID: String, team: String) -> String {
        // Identifiants d'objets fixes : le projet est réécrit à chaque fois, à l'identique.
        let settings = { (config: String) in """
                    ASSETCATALOG_COMPILER_APPICON_NAME = "";
                    CODE_SIGN_STYLE = Automatic;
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
