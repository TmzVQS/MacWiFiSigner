import Foundation

/// Profil de provisionnement (embedded.mobileprovision) : sa date de fin décide quand re-signer.
struct Profile {
    let name: String
    let teamID: String
    let creation: Date?
    let expiration: Date
    let appIdentifier: String
    let entitlements: [String: Any]
    let devices: [String]

    /// Identifiant de bundle couvert (« TEAMID.com.exemple.app » → « com.exemple.app »).
    var bundleID: String {
        guard let dot = appIdentifier.firstIndex(of: ".") else { return appIdentifier }
        return String(appIdentifier[appIdentifier.index(after: dot)...])
    }

    /// Le même, avec les dates de [other] s'il finit plus tôt : une appli et son widget expirent ensemble, au premier des deux.
    func limited(by other: Profile) -> Profile {
        guard other.expiration < expiration else { return self }
        return Profile(name: name, teamID: teamID, creation: other.creation, expiration: other.expiration,
                       appIdentifier: appIdentifier, entitlements: entitlements, devices: devices)
    }

    /// Lit le profil embarqué d'une appli construite.
    static func of(app: URL) -> Profile? {
        read(app.appendingPathComponent("embedded.mobileprovision"))
    }

    static func read(_ url: URL) -> Profile? {
        let r = Shell.run("/usr/bin/security", ["cms", "-D", "-i", url.path], timeout: 30)
        guard r.ok else { return nil }
        return parse(Data(r.output.utf8))
    }

    /// Lecture du plist décodé (testée à part).
    static func parse(_ plist: Data) -> Profile? {
        // `security cms -D` peut écrire un avertissement avant le plist : on part de « <?xml ».
        var data = plist
        if let s = String(data: plist, encoding: .utf8), let r = s.range(of: "<?xml") {
            data = Data(s[r.lowerBound...].utf8)
        }
        guard let p = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let expiration = p["ExpirationDate"] as? Date else { return nil }
        let ent = p["Entitlements"] as? [String: Any] ?? [:]
        return Profile(
            name: p["Name"] as? String ?? "",
            teamID: (p["TeamIdentifier"] as? [String])?.first ?? "",
            creation: p["CreationDate"] as? Date,
            expiration: expiration,
            appIdentifier: ent["application-identifier"] as? String ?? "",
            entitlements: ent,
            devices: p["ProvisionedDevices"] as? [String] ?? []
        )
    }
}

/// Xcode garde ses profils et les réutilise tant qu'ils sont valides : recompiler ne prolonge donc rien.
/// Pour repartir sur 7 jours, le profil de l'appli est mis de côté ; Xcode en demande alors un neuf à Apple.
struct ProfileCache {
    private var moved: [(from: URL, to: URL)] = []

    static var folders: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Library/Developer/Xcode/UserData/Provisioning Profiles", "Library/MobileDevice/Provisioning Profiles"]
            .map { home.appendingPathComponent($0, isDirectory: true) }
    }

    /// Seulement les profils créés par Xcode, pour cet identifiant et ses extensions (« com.a.appli.widget »).
    static func setAside(bundleID: String, folders: [URL] = folders, shelf: URL = Store.folder.appendingPathComponent("profils")) -> ProfileCache {
        var cache = ProfileCache()
        let fm = FileManager.default
        try? fm.createDirectory(at: shelf, withIntermediateDirectories: true)
        for folder in folders {
            for f in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where f.pathExtension == "mobileprovision" {
                guard let p = Profile.read(f), p.bundleID == bundleID || p.bundleID.hasPrefix(bundleID + "."), p.name.hasPrefix("iOS Team Provisioning Profile") else { continue }
                let to = shelf.appendingPathComponent(f.lastPathComponent)
                try? fm.removeItem(at: to)
                if (try? fm.moveItem(at: f, to: to)) != nil { cache.moved.append((f, to)) }
            }
        }
        return cache
    }

    var isEmpty: Bool { moved.isEmpty }

    /// Cet identifiant appartient-il déjà à cette équipe ? (Xcode a un profil à ce nom exact.)
    static func owns(bundleID: String, team: String, folders: [URL] = folders) -> Bool {
        folders.contains { folder in
            ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).contains {
                guard $0.pathExtension == "mobileprovision", let p = Profile.read($0) else { return false }
                return p.bundleID == bundleID && p.teamID == team
            }
        }
    }

    /// La signature a échoué (pas d'Internet…) : l'ancien profil, encore valide, est remis en place.
    func restore() {
        for m in moved where !FileManager.default.fileExists(atPath: m.from.path) {
            try? FileManager.default.moveItem(at: m.to, to: m.from)
        }
    }

    func discard() { for m in moved { try? FileManager.default.removeItem(at: m.to) } }
}

/// Équipe de développement trouvée dans les certificats « Apple Development » du trousseau.
struct Team: Hashable, Identifiable {
    let id: String      // identifiant d'équipe (10 caractères)
    let person: String  // « Prénom Nom »
    var label: String { "\(person) (\(id))" }
}

enum Identities {

    /// Certificats de signature valides : (empreinte SHA-1, nom).
    static func codesigning() -> [(sha: String, name: String)] {
        let r = Shell.run("/usr/bin/security", ["find-identity", "-v", "-p", "codesigning"], timeout: 30)
        return parseFindIdentity(r.output)
    }

    static func parseFindIdentity(_ text: String) -> [(sha: String, name: String)] {
        text.split(separator: "\n").compactMap { line in
            // «   1) 0123ABCD… "Apple Development: Jean Dupont (A1B2C3D4E5)" »
            let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
            guard parts.count >= 2 else { return nil }
            let head = parts[0].split(separator: " ")
            guard let sha = head.last, sha.count == 40 else { return nil }
            return (String(sha), String(parts[1]))
        }
    }

    /// Équipes des comptes connectés dans Xcode, puis celles des certificats déjà présents.
    static func teams() -> [Team] {
        var all = xcodeTeams()
        for t in certificateTeams() where !all.contains(where: { $0.id == t.id }) { all.append(t) }
        return all
    }

    /// Les comptes de Xcode › Réglages › Comptes : connus dès la connexion, avant tout certificat.
    static func xcodeTeams() -> [Team] {
        let r = Shell.run("/usr/bin/defaults", ["export", "com.apple.dt.Xcode", "-"], timeout: 15)
        return r.ok ? parseXcodeTeams(Data(r.output.utf8)) : []
    }

    /// Un compte est-il connecté dans Xcode ? Xcode garde les équipes d'un compte déconnecté, mais vide cette liste.
    /// nil : Xcode ne le dit pas (clé absente).
    static func accountConnected() -> Bool? {
        let r = Shell.run("/usr/bin/defaults", ["export", "com.apple.dt.Xcode", "-"], timeout: 15)
        return r.ok ? parseAccounts(Data(r.output.utf8)) : nil
    }

    static func parseAccounts(_ plist: Data) -> Bool? {
        guard let root = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              let lists = root["DVTDeveloperAccountManagerAppleIDLists"] as? [String: Any] else { return nil }
        return lists.values.contains { !(($0 as? [Any]) ?? []).isEmpty }
    }

    static func parseXcodeTeams(_ plist: Data) -> [Team] {
        guard let root = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              let accounts = root["IDEProvisioningTeamByIdentifier"] as? [String: Any] else { return [] }
        var teams: [Team] = []
        for key in accounts.keys.sorted() {
            for t in accounts[key] as? [[String: Any]] ?? [] {
                guard let id = t["teamID"] as? String, !id.isEmpty, !teams.contains(where: { $0.id == id }) else { continue }
                teams.append(Team(id: id, person: t["teamName"] as? String ?? id))
            }
        }
        return teams
    }

    static func certificateTeams() -> [Team] {
        let r = Shell.run("/usr/bin/security", ["find-certificate", "-a", "-c", "Apple Development", "-p"], timeout: 30)
        guard r.ok else { return [] }
        var teams: [Team] = []
        for pem in r.output.components(separatedBy: "-----END CERTIFICATE-----") where pem.contains("BEGIN CERTIFICATE") {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mws-\(UUID().uuidString).pem")
            try? (pem + "-----END CERTIFICATE-----\n").write(to: tmp, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: tmp) }
            let s = Shell.run("/usr/bin/openssl", ["x509", "-noout", "-subject", "-nameopt", "RFC2253", "-in", tmp.path], timeout: 15)
            if let t = parseSubject(s.output), !teams.contains(t) { teams.append(t) }
        }
        return teams
    }

    /// « subject=UID=…,CN=Apple Development: Jean Dupont (XYZ),OU=A1B2C3D4E5,O=Jean Dupont,C=FR »
    static func parseSubject(_ subject: String) -> Team? {
        var fields: [String: String] = [:]
        let body = subject.replacingOccurrences(of: "subject=", with: "")
        for part in body.split(separator: ",") {
            let kv = part.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { fields[kv[0].trimmingCharacters(in: .whitespaces)] = kv[1].trimmingCharacters(in: .whitespaces) }
        }
        guard let ou = fields["OU"], ou.count == 10 else { return nil }
        return Team(id: ou, person: fields["O"] ?? fields["CN"] ?? ou)
    }
}
