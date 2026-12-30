import Foundation

/// Une appli à garder signée sur l'iPhone.
struct SignedApp: Codable, Identifiable, Hashable {
    enum CodingKeys: String, CodingKey { case id, name, kind, path, scheme, configuration, teamID, bundleIDOverride, enabled, gitPull, devices, source }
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
        source = try c.decodeIfPresent(String.self, forKey: .source)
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
    /// Dépôt GitHub où chercher le dernier .ipa (.ipa seulement).
    var source: String?
    /// Les nouvelles versions arrivent toutes seules.
    var followsUpdates: Bool { kind == .project ? gitPull : source != nil }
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
    /// Date de création du profil : c'est d'elle que partent les 7 jours.
    var profileCreatedAt: Date?
    /// Version installée sur cet appareil : commit du projet, ou empreinte du .ipa suivi sur GitHub.
    var version: String?
}

struct Settings: Codable, Hashable {
    /// Re-signer tous les N jours (1 à 6 : un compte gratuit signe pour 7 jours).
    var renewEveryDays = 3
    /// N'installer que par le réseau local (Wi-Fi), jamais par câble.
    var wifiOnly = false
    var notifications = true

    enum CodingKeys: String, CodingKey { case renewEveryDays, wifiOnly, notifications }
    private enum OldKeys: String, CodingKey { case renewHoursBefore }
    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        wifiOnly = try c.decodeIfPresent(Bool.self, forKey: .wifiOnly) ?? false
        notifications = try c.decodeIfPresent(Bool.self, forKey: .notifications) ?? true
        if let days = try c.decodeIfPresent(Int.self, forKey: .renewEveryDays) {
            renewEveryDays = min(6, max(1, days))
        } else if let hours = try d.container(keyedBy: OldKeys.self).decodeIfPresent(Double.self, forKey: .renewHoursBefore) {
            // Avant la 1.1 : « quand il reste moins de N heures » sur 7 jours
            renewEveryDays = min(6, max(1, 7 - Int((hours / 24).rounded(.up))))
        }
    }
}

struct Config: Codable {
    var apps: [SignedApp] = []
    var settings = Settings()
}

/// Range les applis par type d'appareil. `families` : type de chaque appareil connu, par UDID.
enum AppGroups {
    /// Appareils visés par une appli (liste vide = tous ceux qu'on connaît).
    static func targets(_ app: SignedApp, families: [String: DeviceFamily]) -> [String] {
        app.devices.isEmpty ? families.keys.sorted() : app.devices
    }

    static func apps(_ apps: [SignedApp], in family: DeviceFamily, families: [String: DeviceFamily]) -> [SignedApp] {
        apps.filter { app in
            let t = targets(app, families: families)
            // Aucun appareil connu : l'appli reste visible, côté iPhone
            return t.isEmpty ? family == .iPhone : t.contains { (families[$0] ?? .iPhone) == family }
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// L'appli sans les appareils de ce type ; nil s'il ne lui en reste aucun.
    static func removing(_ family: DeviceFamily, from app: SignedApp, families: [String: DeviceFamily]) -> SignedApp? {
        var rest = app
        rest.devices = targets(app, families: families).filter { (families[$0] ?? .iPhone) != family }
        return rest.devices.isEmpty ? nil : rest
    }
}

struct State: Codable {
    var records: [InstallRecord] = []
    var lastRun: Date?
    var lastResult: String?
    /// Avant la 1.2.1 : version installée par appli, et non par appareil. Seulement relu.
    var builtCommits: [String: String]?
    /// Après un échec, ou un profil qu'Apple n'a pas prolongé : pas de nouvel essai automatique avant cette date.
    var retryAfter: [String: Date]?
    /// Version qui a échoué : une plus récente est essayée sans attendre.
    var retryVersion: [String: String]?
    /// Échecs de suite, par appli.
    var failures: [String: Int]?
    /// Dernier avertissement « expire bientôt », par appli et appareil.
    var warned: [String: Date]?
    /// Ce qui attendait déjà au passage précédent (écrit une seule fois au journal).
    var waiting: [String]?

    /// Faut-il installer `head` sur cet appareil ? `assumeCurrent` : une version inconnue est considérée à jour.
    func needsUpdate(app: UUID, device: String, head: String, assumeCurrent: Bool) -> Bool {
        guard let r = record(app: app, device: device) else { return false } // jamais installée : déjà à faire
        guard let version = r.version ?? builtCommits?[app.uuidString] else { return !assumeCurrent }
        return version != head
    }

    mutating func failed(_ app: UUID, version: String?, build: Bool, now: Date = Date()) {
        let id = app.uuidString, n = (failures?[id] ?? 0) + 1
        failures = (failures ?? [:]).merging([id: n]) { _, new in new }
        // Appareil qui coupe la connexion : nouvel essai au passage suivant, puis de plus en plus espacé.
        // Code qui ne compile pas : inutile d'insister.
        wait(app, version: version, until: now.addingTimeInterval(build || n >= 3 ? 3 * 3600 : 25 * 60))
    }

    mutating func wait(_ app: UUID, version: String?, until: Date) {
        retryAfter = (retryAfter ?? [:]).merging([app.uuidString: until]) { _, new in new }
        if retryVersion == nil { retryVersion = [:] }
        retryVersion?[app.uuidString] = version
    }

    mutating func succeeded(_ app: UUID) {
        failures?[app.uuidString] = nil
        retryAfter?[app.uuidString] = nil
        retryVersion?[app.uuidString] = nil
    }

    func mustWait(_ app: UUID, version: String?, now: Date = Date()) -> Bool {
        guard let until = retryAfter?[app.uuidString], until > now else { return false }
        return version == nil || retryVersion?[app.uuidString] == version
    }

    /// Oublie ce qui concerne les applis retirées de la liste.
    mutating func purge(keeping apps: [SignedApp]) {
        let ids = Set(apps.map(\.id)), keys = Set(ids.map(\.uuidString))
        records.removeAll { !ids.contains($0.appID) }
        retryAfter = retryAfter?.filter { keys.contains($0.key) }
        retryVersion = retryVersion?.filter { keys.contains($0.key) }
        failures = failures?.filter { keys.contains($0.key) }
        builtCommits = builtCommits?.filter { keys.contains($0.key) }
        warned = warned?.filter { w in keys.contains { w.key.hasPrefix($0) } }
    }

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
    case planned(days: Int)

    var label: String {
        switch self {
        case .neverInstalled: return "jamais installée par Mac Wi-Fi Signer"
        case .expired: return "signature expirée"
        case .expiring(let r): return "expire dans \(Format.duration(r))"
        case .planned(let d): return d == 1 ? "signature de tous les jours" : "signature de tous les \(d) jours"
        }
    }
}

enum Schedule {
    /// nil : rien à faire pour le moment.
    /// Filet de sécurité : on n'attend jamais le dernier jour, quel que soit le réglage.
    static let lastDay: TimeInterval = 24 * 3600
    /// Tolérance (la vérification passe toutes les 30 min : sans elle, l'heure glisserait un peu chaque jour).
    static let slack: TimeInterval = 3600

    static func due(record: InstallRecord?, now: Date, everyDays: Int) -> DueReason? {
        guard let record else { return .neverInstalled }
        let remaining = record.expiresAt.timeIntervalSince(now)
        if remaining <= 0 { return .expired }
        if remaining <= lastDay { return .expiring(remaining: remaining) }
        // Une appli réinstallée avec un vieux profil compte depuis le profil, pas depuis l'installation
        // (installations d'avant la 1.1 : date du profil déduite de ses 7 jours)
        let signed = min(record.installedAt, record.profileCreatedAt ?? record.expiresAt.addingTimeInterval(-7 * 86400))
        if now.timeIntervalSince(signed) >= Double(everyDays) * 86400 - slack { return .planned(days: everyDays) }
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
    /// Dossier de remplacement, pour les tests.
    static var testFolder: URL?

    static var folder: URL {
        if let testFolder { return testFolder }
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

    static func loadConfig() -> Config {
        if let c = load(Config.self, from: configURL) { return c }
        // Fichier abîmé : gardé de côté, sinon le prochain réglage l'écraserait avec une liste vide
        if FileManager.default.fileExists(atPath: configURL.path) {
            let copy = configURL.appendingPathExtension("abime")
            try? FileManager.default.removeItem(at: copy)
            try? FileManager.default.copyItem(at: configURL, to: copy)
        }
        return Config()
    }
    static func saveConfig(_ c: Config) { save(c, to: configURL) }
    static func loadState() -> State { load(State.self, from: stateURL) ?? State() }

    /// Modifie l'état à partir de ce qui est sur le disque : l'appli et l'agent peuvent écrire en même temps,
    /// une copie gardée pendant une longue compilation effacerait les changements de l'autre.
    @discardableResult
    static func mutateState(_ change: (inout State) -> Void) -> State {
        let lock = Lock.wait(folder.appendingPathComponent("etat.lock"))
        defer { lock?.release() }
        var s = loadState()
        change(&s)
        save(s, to: stateURL)
        return s
    }

    /// Dossiers de compilation et .ipa d'applis qui ne sont plus dans la liste (vieux d'un jour au moins :
    /// une appli en cours d'ajout n'y est pas encore).
    static func orphans(in folder: URL, keeping apps: [SignedApp], now: Date = Date()) -> [URL] {
        guard !apps.isEmpty else { return [] }
        let ids = Set(apps.map(\.id.uuidString))
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { f in
            let name = String(f.lastPathComponent.prefix { $0 != "." })
            guard UUID(uuidString: name) != nil, !ids.contains(name),
                  let date = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return false }
            return now.timeIntervalSince(date) > 86400
        }
    }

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
        // Relire tout le journal à chaque ligne serait du gâchis : seulement quand il a grossi
        guard let size = try? logURL.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 300_000 else { return }
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        try? lines.suffix(2000).joined(separator: "\n").write(to: logURL, atomically: true, encoding: .utf8)
    }
}
