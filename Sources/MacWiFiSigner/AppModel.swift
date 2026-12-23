import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class AppModel {
    var config = Store.loadConfig()
    var state = Store.loadState()
    var devices: [Device] = []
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
        Task {
            guard let info = await Task.detached(operation: { Builder.ipaInfo(url) }).value else {
                setupError = "« \(url.lastPathComponent) » n'est pas un .ipa lisible."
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
        app.teamID = team
        if app.bundleIDOverride == nil, let info = Builder.ipaInfo(URL(fileURLWithPath: app.path)) {
            app.bundleIDOverride = Builder.personalBundleID(info.bundleID, team: team)
        }
        if !app.devices.contains(device.udid) { app.devices.append(device.udid) }
        upsert(app)
        run(force: [app.id]) { outcome in
            if outcome.signed.isEmpty {
                self.setupError = self.liveLog.last { $0.contains("✗") }
                    ?? "L'iPhone n'est plus joignable : déverrouille-le, puis réessaie."
            } else if !self.agentInstalled {
                self.setAgent(true)
            }
        }
    }

    // MARK: - Applis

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
    }

    func records(for app: SignedApp) -> [InstallRecord] {
        state.records.filter { $0.appID == app.id }.sorted { $0.deviceName < $1.deviceName }
    }

    // MARK: - Signature

    func run(force: Set<UUID>, then: (@MainActor (Signer.Outcome) -> Void)? = nil) {
        guard !busy else { return }
        busy = true
        liveLog = []
        Task.detached {
            let outcome = Signer.check(force: force) { line in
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
