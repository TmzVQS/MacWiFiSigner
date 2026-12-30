import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class AppModel {
    var config = Store.loadConfig()
    var state = Store.loadState()
    var devices: [Device] = [] { didSet { rememberFamilies() } }
    /// iPhone ou iPad, par UDID : gardé d'un lancement à l'autre, la liste des appareils met du temps à arriver.
    private(set) var families: [String: DeviceFamily] =
        (UserDefaults.standard.dictionary(forKey: "typesAppareils") as? [String: String] ?? [:]).compactMapValues(DeviceFamily.init(rawValue:))
    var teams: [Team] = []
    var busy = false
    var loadingDevices = false
    var liveLog: [String] = []
    var agentInstalled = Agent.isInstalled
    var agentError: String?
    /// Onglet affiché ; l'assistant tant qu'aucune appli n'est ajoutée.
    var tab = 0

    // Assistant
    var xcode: Xcode.Status?
    var setupTeam: String?
    /// Faux seulement quand Xcode dit clairement qu'aucun compte n'est connecté.
    var accountConnected = true
    var accountReady: Bool { accountConnected && !teams.isEmpty }
    var setupDeviceID: String?
    var setupAppID: UUID?
    var setupError: String?
    /// Le .ipa déposé est une appli déjà suivie par son projet Xcode.
    var setupNote: String?
    private var refreshingSetup = false
    private var pairingTried: Set<String> = []
    /// Une appli vient d'être choisie : elle s'installe dès que tout est prêt (une seule fois).
    private var installWhenReady = false

    init() {
        if config.apps.isEmpty { tab = 4 }
        watchStore()
        refreshDevices()
        refreshAccount()
    }

    // MARK: - Fichiers partagés avec l'agent

    /// L'agent (toutes les 30 min) écrit state.json, et config.json peut changer hors de l'appli : sans
    /// relecture, la fenêtre ouverte depuis des jours réécrirait sa vieille copie au premier réglage
    /// touché (appli ajoutée ailleurs perdue, signatures de l'agent oubliées). Les deux fichiers sont
    /// écrits d'un coup (renommage), ce qui touche le dossier : c'est lui qu'on surveille.
    private var storeWatch: DispatchSourceFileSystemObject?
    private var storeDates: (config: Date?, state: Date?) = (nil, nil)

    private func watchStore() {
        storeDates = (Self.modified(Store.configURL), Self.modified(Store.stateURL))
        let fd = open(Store.folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.reloadIfChanged() } }
        source.setCancelHandler { close(fd) }
        source.resume()
        storeWatch = source
    }

    /// Relit ce qui a changé sur le disque. Pendant une signature lancée d'ici, l'état est relu à la fin.
    func reloadIfChanged() {
        let dates = (config: Self.modified(Store.configURL), state: Self.modified(Store.stateURL))
        if dates.config != storeDates.config { config = Store.loadConfig() }
        if dates.state != storeDates.state, !busy { state = Store.loadState() }
        storeDates = (dates.config, busy ? storeDates.state : dates.state)
    }

    private static func modified(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    func refreshAccount() {
        Task.detached {
            let t = Identities.teams(), c = Identities.accountConnected() ?? true
            await MainActor.run { self.teams = t; self.accountConnected = c }
        }
    }

    // MARK: - Appareils

    func refreshDevices() {
        guard !loadingDevices else { return }
        loadingDevices = true
        Task.detached {
            let list = Devices.list()
            await MainActor.run { self.devices = list; self.loadingDevices = false }
        }
    }

    private func rememberFamilies() {
        guard !devices.isEmpty else { return }
        let all = families.merging(devices.map { ($0.udid, $0.family) }) { _, new in new }
        guard all != families else { return }
        families = all
        UserDefaults.standard.set(all.mapValues(\.rawValue), forKey: "typesAppareils")
    }

    // MARK: - Assistant

    var setupDevice: Device? {
        devices.first { $0.udid == setupDeviceID }
            ?? devices.first { $0.reachable && $0.paired } ?? devices.first { $0.reachable } ?? devices.first
    }
    var setupDeviceReady: Bool {
        guard let d = setupDevice else { return false }
        return d.paired && d.reachable && d.developerMode != "disabled"
    }
    var setupApp: SignedApp? {
        config.apps.first { $0.id == setupAppID } ?? config.apps.first { $0.kind == .ipa }
    }
    var setupInstalled: Bool {
        guard let a = setupApp else { return false }
        return !installWhenReady && records(for: a).contains { $0.expiresAt > Date() }
    }

    /// Un tour de vérification (toutes les 4 s quand l'assistant est affiché).
    func refreshSetup() async {
        guard !refreshingSetup, !busy else { return }
        refreshingSetup = true
        defer { refreshingSetup = false }
        let known = xcode
        let (x, t, c) = await Task.detached {
            (known == .ready ? .ready : Xcode.status(), Identities.teams(), Identities.accountConnected() ?? true)
        }.value
        accountConnected = c
        xcode = x
        teams = t
        if setupTeam == nil || !t.contains(where: { $0.id == setupTeam }) { setupTeam = t.first?.id }
        guard x == .ready else { return }
        devices = await Task.detached { Devices.list() }.value
        // iPhone branché mais pas jumelé : on le demande une fois, il affiche « Se fier à cet ordinateur »
        if let d = setupDevice, !d.paired, !pairingTried.contains(d.udid) {
            pairingTried.insert(d.udid)
            let r = await Task.detached { Devices.pair(d) }.value
            if !r.ok { pairingTried.remove(d.udid) }
        }
        if installWhenReady, setupDeviceReady, accountReady, setupTeam != nil { installSetupApp() }
    }

    /// Un .ipa reçu (glissé, double-cliqué ou choisi) : copié à l'abri, puis installé. Une nouvelle version
    /// d'une appli déjà suivie prend la place de l'ancienne.
    func importIPA(_ url: URL) {
        tab = 4
        setupError = nil
        setupNote = nil
        Task {
            guard let info = await Task.detached(operation: { Builder.ipaInfo(url) }).value else {
                setupError = "« \(url.lastPathComponent) » n'est pas un .ipa lisible."
                return
            }
            // Le même programme, déjà suivi par son projet Xcode : on lui ajoute l'appareil, sans deuxième copie
            if let project = Builder.trackedProject(bundleID: info.bundleID, config: config, state: state) {
                setupNote = "\(project.name) est déjà suivie depuis son projet Xcode : c'est elle qui est installée, pour ne pas avoir l'appli en double."
                setupAppID = project.id
                installWhenReady = true
                await refreshSetup()
                return
            }
            let folder = Store.folder.appendingPathComponent("ipa", isDirectory: true)
            let copy = folder.appendingPathComponent("\(info.bundleID).ipa")
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                if copy.standardizedFileURL != url.standardizedFileURL {
                    try? FileManager.default.removeItem(at: copy)
                    try FileManager.default.copyItem(at: url, to: copy)
                }
            } catch {
                setupError = "Copie impossible : \(error.localizedDescription)"
                return
            }
            var app = config.apps.first { $0.path == copy.path } ?? SignedApp(name: info.name, kind: .ipa, path: copy.path)
            app.name = info.name
            app.enabled = true
            upsert(app)
            setupAppID = app.id
            installWhenReady = true
            await refreshSetup()
        }
    }

    func installSetupApp() {
        guard !busy, var app = setupApp, let team = app.teamID ?? setupTeam, let device = setupDevice else { return }
        installWhenReady = false
        setupError = nil
        if app.kind == .ipa {
            app.teamID = team
            if app.bundleIDOverride == nil, let info = Builder.ipaInfo(URL(fileURLWithPath: app.path)) {
                // Identifiant déjà à nous (appli installée depuis Xcode) : on le garde, sinon l'appareil aurait deux applis
                app.bundleIDOverride = ProfileCache.owns(bundleID: info.bundleID, team: team)
                    ? info.bundleID : Builder.personalBundleID(info.bundleID, team: team)
            }
        }
        // Un projet sans liste d'appareils vise déjà tous les appareils
        if !app.devices.contains(device.udid), app.kind == .ipa || !app.devices.isEmpty { app.devices.append(device.udid) }
        upsert(app)
        run(force: [app.id], only: [device.udid]) { outcome in
            if outcome.signed.isEmpty {
                self.setupError = self.liveLog.last { $0.contains("✗") }
                    ?? "L'iPhone n'est plus joignable : déverrouille-le, puis réessaie."
            } else if !self.agentInstalled {
                self.setAgent(true)
            }
        }
    }

    // MARK: - Applis

    /// Prépare une appli suivie sur GitHub : son .ipa est téléchargé pour en lire le nom et l'identifiant.
    func appFromGitHub(_ link: String) async throws -> SignedApp {
        let config = config, state = state, team = teams.first?.id
        return try await Task.detached {
            var app = SignedApp(name: "", kind: .ipa, path: "")
            app.path = GitHubIPA.file(app.id).path
            app.source = link.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try GitHubIPA.refresh(app)
            do {
                let ready = try Self.prepared(app, config: config, state: state, team: team)
                if ready.id != app.id { GitHubIPA.delete(app.id) }
                return ready
            } catch {
                GitHubIPA.delete(app.id)
                throw error
            }
        }.value
    }

    /// La même chose pour un fichier .ipa choisi sur ce Mac.
    func appFromFile(_ url: URL) async throws -> SignedApp {
        let config = config, state = state, team = teams.first?.id
        return try await Task.detached {
            try Self.prepared(SignedApp(name: "", kind: .ipa, path: url.path), config: config, state: state, team: team)
        }.value
    }

    /// Nom, équipe et identifiant remplis d'après le .ipa. Une appli déjà dans la liste garde sa ligne.
    nonisolated static func prepared(_ new: SignedApp, config: Config, state: State, team: String?) throws -> SignedApp {
        guard let info = Builder.ipaInfo(URL(fileURLWithPath: new.path)) else { throw GitHubIPA.Failure.unreadable }
        if let project = Builder.trackedProject(bundleID: info.bundleID, config: config, state: state) {
            throw AlreadyTracked(name: project.name, projectID: project.id)
        }
        if var known = config.apps.first(where: {
            $0.kind == .ipa && Builder.ipaInfo(URL(fileURLWithPath: GitHubIPA.current($0).path))?.bundleID == info.bundleID
        }) {
            if new.source != nil { known.source = new.source } else { known.path = new.path }
            return known
        }
        var app = new
        app.name = info.name
        app.teamID = team
        if let team {
            app.bundleIDOverride = ProfileCache.owns(bundleID: info.bundleID, team: team)
                ? info.bundleID : Builder.personalBundleID(info.bundleID, team: team)
        }
        return app
    }

    /// Une appli qu'on vient d'ajouter s'installe tout de suite, puis se renouvelle toute seule.
    func addAndInstall(_ app: SignedApp) {
        let first = config.apps.isEmpty
        upsert(app)
        run(force: [app.id]) { outcome in
            if first, !outcome.signed.isEmpty, !self.agentInstalled { self.setAgent(true) }
        }
    }

    /// Assistant : l'appli vient d'un lien GitHub, elle s'installe dès que les étapes sont vertes.
    func setupFromGitHub(_ link: String) async {
        setupError = nil
        setupNote = nil
        do {
            var app = try await appFromGitHub(link)
            // L'équipe (et l'identifiant qui en dépend) est celle choisie à l'étape 2
            if !config.apps.contains(where: { $0.id == app.id }) { app.teamID = nil; app.bundleIDOverride = nil }
            app.enabled = true
            upsert(app)
            setupAppID = app.id
        } catch let known as AlreadyTracked {
            setupNote = "\(known.name) est déjà suivie depuis son projet Xcode : c'est elle qui est installée, pour ne pas avoir l'appli en double."
            setupAppID = known.projectID
        } catch {
            setupError = error.localizedDescription
            return
        }
        installWhenReady = true
        await refreshSetup()
    }

    struct AlreadyTracked: LocalizedError {
        let name: String
        var projectID: UUID?
        var errorDescription: String? {
            "\(name) est déjà suivie depuis son projet Xcode, qui se met à jour tout seul. Pour l'ajouter à un autre appareil : « Modifier » sur sa ligne."
        }
    }

    func save() {
        Store.saveConfig(config)
        storeDates.config = Self.modified(Store.configURL)
    }

    func upsert(_ app: SignedApp) {
        reloadIfChanged()
        if let i = config.apps.firstIndex(where: { $0.id == app.id }) { config.apps[i] = app } else { config.apps.append(app) }
        save()
    }

    func remove(_ app: SignedApp) {
        reloadIfChanged()
        config.apps.removeAll { $0.id == app.id }
        state.records.removeAll { $0.appID == app.id }
        save(); Store.saveState(state); storeDates.state = Self.modified(Store.stateURL)
        try? FileManager.default.removeItem(at: Store.buildsURL.appendingPathComponent(app.id.uuidString))
        GitHubIPA.delete(app.id)
    }

    /// Retire l'appli des iPhone ou des iPad ; elle quitte la liste quand il ne lui reste aucun appareil.
    func remove(_ app: SignedApp, from family: DeviceFamily) {
        guard let rest = AppGroups.removing(family, from: app, families: families) else { return remove(app) }
        upsert(rest)
        state.records.removeAll { $0.appID == app.id && !rest.devices.contains($0.deviceUDID) }
        Store.saveState(state); storeDates.state = Self.modified(Store.stateURL)
    }

    func apps(in family: DeviceFamily) -> [SignedApp] { AppGroups.apps(config.apps, in: family, families: families) }

    /// Appareils de ce type visés par l'appli.
    func targets(_ app: SignedApp, in family: DeviceFamily) -> Set<String> {
        Set(AppGroups.targets(app, families: families).filter { (families[$0] ?? .iPhone) == family })
    }

    func records(for app: SignedApp) -> [InstallRecord] {
        state.records.filter { $0.appID == app.id }.sorted { $0.deviceName < $1.deviceName }
    }

    // MARK: - Signature

    func run(force: Set<UUID>, only: Set<String> = [], among: Set<UUID> = [], then: (@MainActor (Signer.Outcome) -> Void)? = nil) {
        guard !busy else { return }
        busy = true
        liveLog = []
        Task.detached {
            let outcome = Signer.check(force: force, only: only, among: among) { line in
                Task { @MainActor in self.liveLog.append(line) }
            }
            await MainActor.run {
                self.liveLog.append(outcome.summary)
                self.state = Store.loadState()
                self.busy = false
                self.storeDates.state = Self.modified(Store.stateURL)
                then?(outcome)
                self.refreshDevices()
                self.refreshAccount()
            }
        }
    }

    var nextExpiryText: String {
        guard let next = state.records.min(by: { $0.expiresAt < $1.expiresAt }) else {
            return config.apps.isEmpty ? "Aucune appli ajoutée" : "Aucune appli encore installée"
        }
        let remaining = next.expiresAt.timeIntervalSinceNow
        let app = config.apps.first { $0.id == next.appID }?.name ?? "?"
        return remaining > 0 ? "Prochaine fin : \(app), dans \(Format.duration(remaining))" : "\(app) : signature expirée"
    }

    // MARK: - Agent

    func setAgent(_ on: Bool) {
        if on {
            agentError = Agent.install()
        } else {
            Agent.uninstall()
            agentError = nil
        }
        agentInstalled = Agent.isInstalled
    }

    func logText() -> String {
        (try? String(contentsOf: Store.logURL, encoding: .utf8)) ?? ""
    }
}
