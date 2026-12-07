import Foundation

/// Une appli à garder signée sur l'iPhone.
struct SignedApp: Codable, Identifiable, Hashable {
    enum CodingKeys: String, CodingKey { case id, name, kind, path, scheme, configuration, teamID, bundleIDOverride, enabled, gitPull, devices }
    init(name: String, kind: Kind, path: String) { self.name = name; self.kind = kind; self.path = path }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(Kind.self, forKey: .kind); path = try c.decode(String.self, forKey: .path)
        scheme = try c.decodeIfPresent(String.self, forKey: .scheme)
        configuration = try c.decodeIfPresent(String.self, forKey: .configuration) ?? "Release"
        teamID = try c.decodeIfPresent(String.self, forKey: .teamID)
        bundleIDOverride = try c.decodeIfPresent(String.self, forKey: .bundleIDOverride)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        gitPull = try c.decodeIfPresent(Bool.self, forKey: .gitPull) ?? false
        devices = try c.decodeIfPresent([String].self, forKey: .devices) ?? []
    }

    enum Kind: String, Codable { case project, ipa }

    var id = UUID()
    var name: String
    var kind: Kind
    /// `.xcodeproj`, `.xcworkspace` ou `.ipa`.
    var path: String
    /// Schéma Xcode (projet seulement).
    var scheme: String?
    var configuration = "Release"
    /// Équipe de développement imposée (vide = celle du projet ; obligatoire pour un .ipa).
    var teamID: String?
    /// Identifiant de bundle imposé (.ipa : un compte gratuit ne peut pas reprendre celui d'un autre développeur).
    var bundleIDOverride: String?
    var enabled = true
    /// Récupérer le code à jour (git pull) avant de compiler : les nouvelles versions arrivent toutes seules.
    var gitPull = false
    /// Appareils visés (identifiants matériels) ; vide = tous les iPhone et iPad jumelés.
    var devices: [String] = []
}

/// Une installation faite par Mac Wi-Fi Signer.
struct InstallRecord: Codable, Hashable {
    var appID: UUID
    var deviceUDID: String
    var deviceName: String
    var installedAt: Date
    /// Fin de validité du profil de provisionnement embarqué (7 jours avec un compte gratuit).
    var expiresAt: Date
    var bundleID: String
}

struct Settings: Codable, Hashable {
    /// Re-signer quand il reste moins que cela (en heures). 24 h = au 6e jour d'un profil de 7 jours.
    var renewHoursBefore: Double = 24
    /// N'installer que par le réseau local (Wi-Fi), jamais par câble.
    var wifiOnly = false
    var notifications = true
}

struct Config: Codable {
    var apps: [SignedApp] = []
    var settings = Settings()
}

struct State: Codable {
    var records: [InstallRecord] = []
    var lastRun: Date?
    var lastResult: String?
    /// Version du code (commit) installée, par appli suivie avec « git pull ».
    var builtCommits: [String: String]?

    func record(app: UUID, device: String) -> InstallRecord? {
        records.first { $0.appID == app && $0.deviceUDID == device }
    }

    mutating func upsert(_ r: InstallRecord) {
        records.removeAll { $0.appID == r.appID && $0.deviceUDID == r.deviceUDID }
        records.append(r)
    }
}

/// Pourquoi une appli doit être signée de nouveau sur un appareil.
enum DueReason: Equatable {
    case neverInstalled
    case expiring(remaining: TimeInterval)
    case expired

    var label: String {
        switch self {
        case .neverInstalled: return "jamais installée par Mac Wi-Fi Signer"
        case .expired: return "signature expirée"
        case .expiring(let r): return "expire dans \(Format.duration(r))"
        }
    }
}

enum Schedule {
    /// nil : rien à faire pour le moment.
    static func due(record: InstallRecord?, now: Date, renewBefore: TimeInterval) -> DueReason? {
        guard let record else { return .neverInstalled }
        let remaining = record.expiresAt.timeIntervalSince(now)
        if remaining <= 0 { return .expired }
        if remaining <= renewBefore { return .expiring(remaining: remaining) }
        return nil
    }
}

enum Format {
    static func duration(_ t: TimeInterval) -> String {
        let total = max(0, Int(t / 60))
        let d = total / 1440, h = (total % 1440) / 60, m = total % 60
        if d > 0 { return h > 0 ? "\(d) j \(h) h" : "\(d) j" }
        if h > 0 { return m > 0 ? "\(h) h \(m) min" : "\(h) h" }
        return "\(m) min"
    }

    static func date(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = "EEE d MMM 'à' HH:mm"
        return f.string(from: d)
    }
}

/// Fichiers de l'appli : ~/Library/Application Support/Mac Wi-Fi Signer/.
enum Store {
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("Mac Wi-Fi Signer", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    static var configURL: URL { folder.appendingPathComponent("config.json") }
    static var stateURL: URL { folder.appendingPathComponent("state.json") }
    static var logURL: URL { folder.appendingPathComponent("journal.txt") }
    static var buildsURL: URL { folder.appendingPathComponent("builds", isDirectory: true) }
    static var lockURL: URL { folder.appendingPathComponent("signature.lock") }

    static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        return try? d.decode(T.self, from: data)
    }

    static func save<T: Encodable>(_ value: T, to url: URL) {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? e.encode(value) { try? data.write(to: url, options: .atomic) }
    }

    static func loadConfig() -> Config { load(Config.self, from: configURL) ?? Config() }
    static func saveConfig(_ c: Config) { save(c, to: configURL) }
    static func loadState() -> State { load(State.self, from: stateURL) ?? State() }
    static func saveState(_ s: State) { save(s, to: stateURL) }

    /// Ajoute une ligne datée au journal (gardé sous 2 000 lignes).
    static func log(_ line: String) {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let entry = "\(f.string(from: Date()))  \(line)\n"
        if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile(); h.write(Data(entry.utf8)); try? h.close()
        } else {
            try? Data(entry.utf8).write(to: logURL)
        }
        trimLog()
    }

    private static func trimLog() {
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > 2500 else { return }
        try? lines.suffix(2000).joined(separator: "\n").write(to: logURL, atomically: true, encoding: .utf8)
    }
}
