import Foundation
import UserNotifications

/// La vérification complète : appelée par l'agent launchd (`--check`) et par le bouton « Signer maintenant ».
enum Signer {

    struct Outcome {
        var signed: [String] = []
        var failed: [String] = []
        var waiting: [String] = []
        var summary: String {
            var parts: [String] = []
            if !signed.isEmpty { parts.append("signée(s) : " + signed.joined(separator: ", ")) }
            if !failed.isEmpty { parts.append("échec : " + failed.joined(separator: ", ")) }
            if !waiting.isEmpty { parts.append("en attente de l'appareil : " + waiting.joined(separator: ", ")) }
            return parts.isEmpty ? "Rien à faire : tout est signé." : parts.joined(separator: " · ")
        }
    }

    /// `force` : applis à signer même si leur profil est encore valide (bouton « Signer maintenant »).
    /// `among` : ne regarder que ces applis (vide = toutes).
    /// `only` : seulement sur ces appareils (vide = tous ceux de l'appli).
    @discardableResult
    static func check(force: Set<UUID> = [], only: Set<String> = [], among: Set<UUID> = [], log: @escaping (String) -> Void = { _ in }) -> Outcome {
        let say: (String) -> Void = { line in Store.log(line); log(line) }
        guard let lock = Lock.acquire() else {
            say("Une signature est déjà en cours.")
            return Outcome()
        }
        defer { lock.release() }

        let config = Store.loadConfig()
        var state = Store.loadState()
        var outcome = Outcome()
        let everyDays = config.settings.renewEveryDays
        let devices = Devices.list()

        for app in config.apps where force.contains(app.id) || (among.isEmpty ? app.enabled : among.contains(app.id)) {
            let wanted = devices.filter {
                (app.devices.isEmpty || app.devices.contains($0.udid)) && (only.isEmpty || only.contains($0.udid))
            }
            // Nouvelle version du code sur GitHub : installée tout de suite, sans attendre le renouvellement
            var update = false
            var head: String?
            if app.gitPull && app.kind == .project, let h = Builder.remoteHead(projectPath: app.path) {
                head = h
                if let built = state.builtCommits?[app.id.uuidString] {
                    update = built != h
                } else {
                    // Première fois : la version installée est considérée à jour
                    state.builtCommits = (state.builtCommits ?? [:]).merging([app.id.uuidString: h]) { _, n in n }
                    Store.saveState(state)
                }
            }
            // Un .ipa suivi sur GitHub : le dernier publié est téléchargé, puis installé comme une nouvelle version
            if app.kind == .ipa, app.source != nil, !wanted.isEmpty {
                do {
                    let card = try GitHubIPA.refresh(app) { say("\(app.name) : \($0)") }
                    head = card.stamp
                    update = state.builtCommits?[app.id.uuidString] != card.stamp
                } catch {
                    say("\(app.name) : \(error.localizedDescription) Le .ipa déjà là est gardé.")
                }
            }
            if update { say("Nouvelle version de \(app.name) disponible.") }
            let due = wanted.filter { d in
                force.contains(app.id) || update ||
                    Schedule.due(record: state.record(app: app.id, device: d.udid), now: Date(), everyDays: everyDays) != nil
            }
            guard !due.isEmpty else { continue }
            if !force.contains(app.id), !update, let wait = state.retryAfter?[app.id.uuidString], wait > Date() { continue }
            let ready = due.filter { d in
                d.paired && d.reachable && d.developerMode != "disabled" && (!config.settings.wifiOnly || d.overWiFi)
            }
            for d in due where !ready.contains(d) {
                let reason = Schedule.due(record: state.record(app: app.id, device: d.udid), now: Date(), everyDays: everyDays)
                say("\(app.name) → \(d.name) : \(reason?.label ?? "à signer"), mais l'appareil est \(d.status).")
                outcome.waiting.append("\(app.name) (\(d.name))")
            }
            guard let first = ready.first else { continue }

            // Prolonger demande le compte Apple : jamais Mac verrouillé, sinon Xcode le déconnecte
            let locked = Xcode.screenLocked
            if locked, !update {
                say("\(app.name) : à signer, mais le Mac est verrouillé. Ce sera fait après le déverrouillage.")
                outcome.waiting.append("\(app.name) (Mac verrouillé)")
                let left = ready.compactMap { state.record(app: app.id, device: $0.udid)?.expiresAt.timeIntervalSinceNow }.min()
                if let left, left < Schedule.lastDay, state.retryAfter?[app.id.uuidString] == nil {
                    notify("\(app.name) expire bientôt", "Déverrouille ce Mac quelques minutes pour la prolonger.", config)
                }
                continue
            }
            // L'écran reste allumé pendant la signature : en s'éteignant, il verrouillerait le Mac
            let awake = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled],
                                                              reason: "Signature de \(app.name)")
            defer { ProcessInfo.processInfo.endActivity(awake) }

            say("▸ \(app.name) : signature pour \(ready.map(\.name).joined(separator: ", "))…")
            let product: Builder.Product
            let known = ready.compactMap { state.record(app: app.id, device: $0.udid) }
            // Sans cela, Xcode reprend le profil en cours et la fin ne recule pas. Pas pour un profil de moins
            // de 12 h (simple mise à jour de l'appli) : il n'y a rien à gagner.
            let fresh = known.first.map { ($0.profileCreatedAt ?? .distantPast).timeIntervalSinceNow > -12 * 3600 } ?? true
            let old = fresh || locked ? ProfileCache() : ProfileCache.setAside(bundleID: known[0].bundleID)
            do {
                product = try Builder.build(GitHubIPA.current(app), for: first, log: { say("  \($0)") })
                old.discard()
            } catch {
                old.restore()
                state.retryAfter = (state.retryAfter ?? [:]).merging([app.id.uuidString: Date().addingTimeInterval(3 * 3600)]) { _, n in n }
                Store.saveState(state)
                say("✗ \(app.name) : \(error.localizedDescription)")
                outcome.failed.append(app.name)
                notify("\(app.name) n'a pas pu être signée", error.localizedDescription, config)
                continue
            }
            state.retryAfter?[app.id.uuidString] = nil
            for d in ready {
                // Apple a rendu un profil qui ne va pas plus loin : réinstaller ne servirait à rien
                if !force.contains(app.id), !update, let r = state.record(app: app.id, device: d.udid),
                   product.profile.expiration <= r.expiresAt.addingTimeInterval(60) {
                    say("  Profil pas prolongé par Apple pour l'instant : nouvel essai dans 6 h.")
                    state.retryAfter = (state.retryAfter ?? [:]).merging([app.id.uuidString: Date().addingTimeInterval(6 * 3600)]) { _, n in n }
                    Store.saveState(state)
                    continue
                }
                say("  Installation sur \(d.name)…")
                let r = Devices.install(product.app, on: d)
                if r.ok {
                    state.upsert(InstallRecord(appID: app.id, deviceUDID: d.udid, deviceName: d.name, installedAt: Date(),
                                               expiresAt: product.profile.expiration, bundleID: product.profile.bundleID,
                                               profileCreatedAt: product.profile.creation))
                    if let head { state.builtCommits = (state.builtCommits ?? [:]).merging([app.id.uuidString: head]) { _, n in n } }
                    Store.saveState(state)
                    say("✓ \(app.name) installée sur \(d.name), valable jusqu'au \(Format.date(product.profile.expiration)).")
                    outcome.signed.append("\(app.name) (\(d.name))")
                } else {
                    say("✗ Installation de \(app.name) sur \(d.name) : \(Builder.explain(r.tail(6)))")
                    outcome.failed.append("\(app.name) (\(d.name))")
                    state.retryAfter = (state.retryAfter ?? [:]).merging([app.id.uuidString: Date().addingTimeInterval(3 * 3600)]) { _, n in n }
                    Store.saveState(state)
                    notify("\(app.name) n'a pas pu être installée", "Sur \(d.name). Détails dans le journal de Mac Wi-Fi Signer.", config)
                }
            }
        }

        state.lastRun = Date()
        state.lastResult = outcome.summary
        Store.saveState(state)
        if !outcome.signed.isEmpty {
            notify("Applis signées de nouveau", outcome.signed.joined(separator: ", "), config)
        }
        return outcome
    }

    static func notify(_ title: String, _ body: String, _ config: Config) {
        guard config.settings.notifications, Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        let done = DispatchSemaphore(value: 0)
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { done.signal(); return }
            let c = UNMutableNotificationContent()
            c.title = title
            c.body = String(body.prefix(240))
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil)) { _ in done.signal() }
        }
        _ = done.wait(timeout: .now() + 10)
    }
}

/// Verrou de fichier : l'agent et l'appli ne signent jamais en même temps.
final class Lock {
    private let fd: Int32
    private init(fd: Int32) { self.fd = fd }

    static func acquire() -> Lock? {
        let fd = open(Store.lockURL.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return nil }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 { close(fd); return nil }
        return Lock(fd: fd)
    }

    func release() { flock(fd, LOCK_UN); close(fd) }
}
