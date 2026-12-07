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

    init() {
        refreshDevices()
        Task.detached { let t = Identities.teams(); await MainActor.run { self.teams = t } }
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

    // MARK: - Applis

    func save() { Store.saveConfig(config) }

    func upsert(_ app: SignedApp) {
        if let i = config.apps.firstIndex(where: { $0.id == app.id }) { config.apps[i] = app } else { config.apps.append(app) }
        save()
    }

    func remove(_ app: SignedApp) {
        config.apps.removeAll { $0.id == app.id }
        state.records.removeAll { $0.appID == app.id }
        save(); Store.saveState(state)
        try? FileManager.default.removeItem(at: Store.buildsURL.appendingPathComponent(app.id.uuidString))
    }

    func records(for app: SignedApp) -> [InstallRecord] {
        state.records.filter { $0.appID == app.id }.sorted { $0.deviceName < $1.deviceName }
    }

    // MARK: - Signature

    func run(force: Set<UUID>) {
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
                self.refreshDevices()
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
