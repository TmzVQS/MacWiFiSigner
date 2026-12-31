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
    /// Résultat de la dernière recherche de mises à jour demandée à la main.
    var updateReport: String?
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
    private var preparing = false
    /// Demandes reçues pendant une signature : faites juste après.
    private var queue: [() -> Void] = []

    /// Tout est vert : l'assistant n'a plus besoin de regarder toutes les 4 secondes.
    var setupDone: Bool { xcode == .ready && accountReady && setupDeviceReady && setupInstalled && !installWhenReady }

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
        guard !refreshingSetup, !busy, !preparing else { return }
        refreshingSetup = true
        defer { refreshingSetup = false }
        let known = xcode
        let (x, t, c) = await Task.detached {
            (known == .ready ? .ready : Xcode.status(), Identities.teams(), Identities.accountConnected() ?? true)
        }.value
        // Seulement ce qui change : chaque affectation redessine la page
        if accountConnected != c { accountConnected = c }
        if xcode != x { xcode = x }
        if teams != t { teams = t }
        if setupTeam == nil || !t.contains(where: { $0.id == setupTeam }) { setupTeam = t.first?.id }
        guard x == .ready else { return }
        let list = await Task.detached { Devices.list() }.value
        if list != devices { devices = list }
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
            // Déjà dans la liste, comme fichier ou par GitHub : même ligne, sinon les deux s'installeraient l'une sur l'autre
            let config = config
            let known = await Task.detached { Self.known(info.bundleID, config) }.value
            var app = known ?? SignedApp(name: info.name, kind: .ipa, path: copy.path)
            app.path = copy.path
            if known == nil { app.name = info.name }
            if app.source != nil { setupNote = "\(app.name) suit déjà GitHub : c'est la dernière version publiée là-bas qui est installée." }
            app.enabled = true
            upsert(app)
            setupAppID = app.id
            installWhenReady = true
            await refreshSetup()
        }
    }

    func installSetupApp() {
        guard !busy, !preparing, var app = setupApp, let team = app.teamID ?? setupTeam, let device = setupDevice else { return }
        installWhenReady = false
        setupError = nil
        preparing = true
        Task {
            if app.kind == .ipa {
                app.teamID = team
                if app.bundleIDOverride == nil {
                    let path = GitHubIPA.current(app).path
                    app.bundleIDOverride = await Task.detached { Self.ownBundleID(path: path, team: team) }.value
                }
            }
            // Un projet sans liste d'appareils vise déjà tous les appareils
            if !app.devices.contains(device.udid), app.kind == .ipa || !app.devices.isEmpty { app.devices.append(device.udid) }
            upsert(app)
            preparing = false
            run(force: [app.id], only: [device.udid]) { outcome in
                if outcome.signed.isEmpty {
                    self.setupError = self.liveLog.last { $0.contains("✗") } ?? outcome.note
                        ?? "\(device.name) n'est plus joignable : déverrouille-le, puis réessaie."
                } else if !self.agentInstalled {
                    self.setAgent(true)
                }
            }
        }
    }

    /// Identifiant déjà à cette équipe (appli installée depuis Xcode) : gardé, sinon l'appareil aurait deux applis.
    nonisolated static func ownBundleID(path: String, team: String) -> String? {
        guard let info = Builder.ipaInfo(URL(fileURLWithPath: path)) else { return nil }
        return ProfileCache.owns(bundleID: info.bundleID, team: team) ? info.bundleID : Builder.personalBundleID(info.bundleID, team: team)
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

    /// L'appli .ipa de la liste qui a cet identifiant d'origine.
    nonisolated static func known(_ bundleID: String, _ config: Config) -> SignedApp? {
        config.apps.first {
            $0.kind == .ipa && Builder.ipaInfo(URL(fileURLWithPath: GitHubIPA.current($0).path))?.bundleID == bundleID
        }
    }

    /// Nom, équipe et identifiant remplis d'après le .ipa. Une appli déjà dans la liste garde sa ligne.
    nonisolated static func prepared(_ new: SignedApp, config: Config, state: State, team: String?) throws -> SignedApp {
        guard let info = Builder.ipaInfo(URL(fileURLWithPath: new.path)) else { throw GitHubIPA.Failure.unreadable }
        if let project = Builder.trackedProject(bundleID: info.bundleID, config: config, state: state) {
            throw AlreadyTracked(name: project.name, projectID: project.id)
        }
        if var known = known(info.bundleID, config) {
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
        save()
        updateState { $0.purge(keeping: self.config.apps); $0.records.removeAll { $0.appID == app.id } }
        // La copie du .ipa faite par l'assistant (jamais un fichier choisi ailleurs sur le Mac)
        if app.path.hasPrefix(Store.folder.appendingPathComponent("ipa").path + "/"), !config.apps.contains(where: { $0.path == app.path }) {
            try? FileManager.default.removeItem(atPath: app.path)
        }
        try? FileManager.default.removeItem(at: Store.buildsURL.appendingPathComponent(app.id.uuidString))
        GitHubIPA.delete(app.id)
    }

    /// Retire l'appli des iPhone ou des iPad ; elle quitte la liste quand il ne lui reste aucun appareil.
    func remove(_ app: SignedApp, from family: DeviceFamily) {
        guard let rest = AppGroups.removing(family, from: app, families: families) else { return remove(app) }
        upsert(rest)
        updateState { $0.records.removeAll { $0.appID == app.id && !rest.devices.contains($0.deviceUDID) } }
    }

    private func updateState(_ change: (inout State) -> Void) {
        state = Store.mutateState(change)
        storeDates.state = Self.modified(Store.stateURL)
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
        guard !busy else {
            queue.append { self.run(force: force, only: only, among: among, then: then) }
            return
        }
        busy = true
        liveLog = []
        updateReport = nil
        Task.detached {
            let outcome = Signer.check(force: force, only: only, among: among) { line in
                Task { @MainActor in self.liveLog.append(line) }
            }
            await MainActor.run {
                self.liveLog.append(outcome.summary)
                if force.isEmpty { self.updateReport = "Vérifié à \(Date().formatted(date: .omitted, time: .shortened)). \(outcome.report)" }
                self.state = Store.loadState()
                self.busy = false
                self.storeDates.state = Self.modified(Store.stateURL)
                then?(outcome)
                if !self.busy, !self.queue.isEmpty { self.queue.removeFirst()() }
                self.refreshDevices()
                self.refreshAccount()
            }
        }
    }

    /// Toutes les applis, même encore valables, sauf celles en pause.
    func signAll() {
        let all = Set(config.apps.filter(\.enabled).map(\.id))
        if !all.isEmpty { run(force: all) }
    }

    var nextExpiryText: String {
        // Une appli en pause ou retirée n'est plus à surveiller
        let followed = Set(config.apps.filter(\.enabled).map(\.id))
        guard let next = state.records.filter({ followed.contains($0.appID) }).min(by: { $0.expiresAt < $1.expiresAt }) else {
            return config.apps.isEmpty ? "Aucune appli ajoutée" : "Aucune appli encore installée"
        }
        let remaining = next.expiresAt.timeIntervalSinceNow
        let app = config.apps.first { $0.id == next.appID }?.name ?? "?"
        return remaining > 0 ? "Prochaine fin : \(app), dans \(Format.duration(remaining))" : "\(app) : signature expirée"
    }

    // MARK: - Agent

    func setAgent(_ on: Bool) {
        agentInstalled = on
        agentError = nil
        Task {
            // launchctl peut prendre du temps : jamais sur le fil de l'interface
            agentError = await Task.detached { () -> String? in
                if on { return Agent.install() }
                Agent.uninstall()
                return nil
            }.value
            agentInstalled = Agent.isInstalled
        }
    }

    /// Applis dont le dernier essai a échoué, avec l'heure du prochain.
    var failing: String? {
        let names = config.apps.filter { (state.failures?[$0.id.uuidString] ?? 0) > 0 }
        guard !names.isEmpty else { return nil }
        let next = names.compactMap { state.retryAfter?[$0.id.uuidString] }.filter { $0 > Date() }.min()
        return names.map(\.name).joined(separator: ", ") + (next.map { " : nouvel essai \(Format.date($0))" } ?? " : nouvel essai au prochain passage")
    }

    func logText() -> String {
        (try? String(contentsOf: Store.logURL, encoding: .utf8)) ?? ""
    }
}
