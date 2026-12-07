import Foundation

/// Profil de provisionnement (embedded.mobileprovision) : sa date de fin décide quand re-signer.
struct Profile {
    let name: String
    let teamID: String
    let expiration: Date
    let appIdentifier: String
    let entitlements: [String: Any]
    let devices: [String]

    /// Identifiant de bundle couvert (« TEAMID.com.exemple.app » → « com.exemple.app »).
    var bundleID: String {
        guard let dot = appIdentifier.firstIndex(of: ".") else { return appIdentifier }
        return String(appIdentifier[appIdentifier.index(after: dot)...])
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
            expiration: expiration,
            appIdentifier: ent["application-identifier"] as? String ?? "",
            entitlements: ent,
            devices: p["ProvisionedDevices"] as? [String] ?? []
        )
    }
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

    /// Équipes des certificats « Apple Development » (une par compte Apple connecté dans Xcode).
    static func teams() -> [Team] {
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
