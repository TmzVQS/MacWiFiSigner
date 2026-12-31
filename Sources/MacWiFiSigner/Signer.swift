import Foundation
import UserNotifications

/// La vérification complète : appelée par l'agent launchd (`--check`) et par le bouton « Signer maintenant ».
enum Signer {

    struct Outcome {
        var signed: [String] = []
        var failed: [String] = []
        var waiting: [String] = []
        /// Applis dont la dernière version n'a pas pu être cherchée.
        var unchecked: [String] = []
        /// Pourquoi rien n'a pu être vérifié.
        var note: String?
        /// Réponse au bouton « Chercher les mises à jour » : jamais « à jour » sans l'avoir vérifié.
        var report: String {
            if let note { return note }
            var parts: [String] = []
            if !signed.isEmpty { parts.append("Installée : " + signed.joined(separator: ", ") + ".") }
            if !failed.isEmpty { parts.append("Échec : " + failed.joined(separator: ", ") + ".") }
            if !waiting.isEmpty { parts.append("En attente : " + waiting.joined(separator: ", ") + ".") }
            if !unchecked.isEmpty { parts.append("Pas pu vérifier : " + unchecked.joined(separator: ", ") + ".") }
            return parts.isEmpty ? "Aucune mise à jour à installer." : parts.joined(separator: " ")
        }
        var summary: String {
            if let note { return note }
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
    /// `patient` : passage automatique, qui respecte les délais après un échec et n'écrit pas deux fois la même attente.
    @discardableResult
    static func check(force: Set<UUID> = [], only: Set<String> = [], among: Set<UUID> = [], patient: Bool = false,
                      log: @escaping (String) -> Void = { _ in }) -> Outcome {
        let say: (String) -> Void = { line in Store.log(line); log(line) }
        var outcome = Outcome()
        guard let lock = Lock.acquire() else {
            outcome.note = "Une signature est déjà en cours : réessaie dans quelques minutes."
            if !patient { say(outcome.note!) }
            return outcome
        }
        defer { lock.release() }

        let config = Store.loadConfig()
        var state = Store.loadState()
        func update(_ change: (inout State) -> Void) { state = Store.mutateState(change) }
        let everyDays = config.settings.renewEveryDays
        let devices = Devices.list()
        if devices.isEmpty, !config.apps.isEmpty { outcome.note = "Aucun iPhone ou iPad trouvé." }
        let alreadyWaiting = Set(state.waiting ?? [])
        var waiting: Set<String> = []

        for app in config.apps where force.contains(app.id) || (among.isEmpty ? app.enabled : among.contains(app.id)) {
            let wanted = devices.filter {
                (app.devices.isEmpty || app.devices.contains($0.udid)) && (only.isEmpty || only.contains($0.udid))
            }
            // Dernière version publiée : installée tout de suite, sans attendre le renouvellement
            var head: String?
            if app.kind == .project, app.gitPull {
                head = Builder.remoteHead(projectPath: app.path)
                if head == nil { outcome.unchecked.append(app.name) }
            } else if app.kind == .ipa, app.source != nil, !wanted.isEmpty {
                do {
                    head = try GitHubIPA.refresh(app) { say("\(app.name) : \($0)") }.stamp
                } catch {
                    say("\(app.name) : \(error.localizedDescription) Le .ipa déjà là est gardé.")
                    outcome.unchecked.append(app.name)
                }
            } else if app.kind == .ipa, app.source != nil {
                outcome.unchecked.append("\(app.name) (appareil introuvable)")
            }
            // Appareil par appareil : l'iPad éteint aura la mise à jour plus tard, même si l'iPhone l'a déjà
            let outdated = Set(wanted.filter { d in
                head.map { state.needsUpdate(app: app.id, device: d.udid, head: $0, assumeCurrent: app.kind == .project) } ?? false
            }.map(\.udid))
            func reason(_ d: Device) -> DueReason? {
                Schedule.due(record: state.record(app: app.id, device: d.udid), now: Date(), everyDays: everyDays)
            }
            let due = wanted.filter { force.contains(app.id) || outdated.contains($0.udid) || reason($0) != nil }
            let ready = due.filter { d in
                d.paired && d.reachable && d.developerMode != "disabled" && (!config.settings.wifiOnly || d.overWiFi)
            }
            for r in state.records where r.appID == app.id && !ready.contains(where: { $0.udid == r.deviceUDID }) {
                warnIfExpiring(app, r, config, state, update)
            }
            for d in due where !ready.contains(d) {
                let key = "\(app.id)|\(d.udid)|\(d.status)"
                waiting.insert(key)
                outcome.waiting.append("\(app.name) (\(d.name))")
                guard !patient || !alreadyWaiting.contains(key) else { continue }
                let why = outdated.contains(d.udid) ? "nouvelle version à installer" : reason(d)?.label ?? "à signer"
                say("\(app.name) → \(d.name) : \(why), mais l'appareil est \(d.status).")
            }
            guard let first = ready.first else { continue }
            if patient, state.mustWait(app.id, version: outdated.isEmpty ? nil : head) { continue }

            // Prolonger demande le compte Apple : jamais Mac verrouillé, sinon Xcode le déconnecte.
            // Une mise à jour peut se faire avec le profil déjà là, s'il existe et reste valable.
            let locked = Xcode.screenLocked
            let known = ready.compactMap { state.record(app: app.id, device: $0.udid) }
            if locked, outdated.isEmpty || known.count < ready.count || known.contains(where: { $0.expiresAt < Date() }) || Builder.needsNewProfile(GitHubIPA.current(app)) {
                let key = "\(app.id)|verrouillé"
                waiting.insert(key)
                if !patient || !alreadyWaiting.contains(key) {
                    say("\(app.name) : à signer, mais le Mac est verrouillé. Ce sera fait après le déverrouillage.")
                }
                outcome.waiting.append("\(app.name) (Mac verrouillé)")
                for r in known { warnIfExpiring(app, r, config, state, update, locked: true) }
                continue
            }
            // L'écran reste allumé pendant la signature : en s'éteignant, il verrouillerait le Mac
            let awake = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .idleSystemSleepDisabled],
                                                              reason: "Signature de \(app.name)")
            defer { ProcessInfo.processInfo.endActivity(awake) }

            if !outdated.isEmpty { say("Nouvelle version de \(app.name) disponible.") }
            say("▸ \(app.name) : signature pour \(ready.map(\.name).joined(separator: ", "))…")
            var product: Builder.Product
            // Sans cela, Xcode reprend le profil en cours et la fin ne recule pas. Pas pour un profil de moins
            // de 12 h (simple mise à jour de l'appli) : il n'y a rien à gagner.
            let fresh = known.first.map { ($0.profileCreatedAt ?? .distantPast).timeIntervalSinceNow > -12 * 3600 } ?? true
            let old = fresh || locked ? ProfileCache() : ProfileCache.setAside(bundleID: known[0].bundleID)
            do {
                product = try Builder.build(GitHubIPA.current(app), for: first, log: { say("  \($0)") })
                old.discard()
            } catch {
                old.restore()
                // Une nouvelle version peut demander un profil de plus (un widget) : il faut le compte Apple, donc un Mac déverrouillé
                if locked || Xcode.screenLocked {
                    update { $0.wait(app.id, version: head, until: Date().addingTimeInterval(3600)) }
                    waiting.insert("\(app.id)|verrouillé")
                    say("\(app.name) : cette version a besoin du compte Apple, et le Mac est verrouillé. Nouvel essai après le déverrouillage.")
                    outcome.waiting.append("\(app.name) (Mac verrouillé)")
                    continue
                }
                update { $0.failed(app.id, version: head, build: true) }
                say("✗ \(app.name) : \(error.localizedDescription)")
                outcome.failed.append(app.name)
                if state.failures?[app.id.uuidString] == 1 || !patient {
                    notify("\(app.name) n'a pas pu être signée", error.localizedDescription, config)
                }
                continue
            }
            var failed = false, notExtended = false
            for d in ready {
                // Apple a rendu un profil qui ne va pas plus loin : réinstaller ne servirait à rien
                if !force.contains(app.id), !outdated.contains(d.udid), let r = state.record(app: app.id, device: d.udid),
                   product.profile.expiration <= r.expiresAt.addingTimeInterval(60) {
                    say("  Profil pas prolongé par Apple pour l'instant : nouvel essai dans 6 h.")
                    notExtended = true
                    continue
                }
                // Appareil ajouté après coup : il manque au profil, Xcode doit en refaire un pour lui
                if !product.profile.devices.isEmpty, !product.profile.devices.contains(d.udid), !locked {
                    say("  Profil refait pour \(d.name)…")
                    if let p = try? Builder.build(GitHubIPA.current(app), for: d, log: { say("  \($0)") }) { product = p }
                }
                say("  Installation sur \(d.name)…")
                let r = Devices.install(product.app, on: d)
                if r.ok {
                    let profile = product.profile
                    // GitHub injoignable cette fois : on garde la version connue
                    let version = head ?? state.record(app: app.id, device: d.udid)?.version
                    update {
                        $0.upsert(InstallRecord(appID: app.id, deviceUDID: d.udid, deviceName: d.name, installedAt: Date(),
                                                expiresAt: profile.expiration, bundleID: profile.bundleID,
                                                profileCreatedAt: profile.creation, version: version))
                        $0.warned?["\(app.id)|\(d.udid)"] = nil
                    }
                    say("✓ \(app.name) installée sur \(d.name), valable jusqu'au \(Format.date(product.profile.expiration)).")
                    outcome.signed.append("\(app.name) (\(d.name))")
                } else {
                    failed = true
                    say("✗ Installation de \(app.name) sur \(d.name) : \(Builder.explainInstall(r.output))")
                    outcome.failed.append("\(app.name) (\(d.name))")
                }
            }
            if failed {
                update { $0.failed(app.id, version: head, build: false) }
                if state.failures?[app.id.uuidString] == 1 || !patient {
                    notify("\(app.name) n'a pas pu être installée", "Nouvel essai automatique plus tard. Détails dans le journal de Mac Wi-Fi Signer.", config)
                }
            } else {
                update {
                    $0.succeeded(app.id)
                    if notExtended { $0.wait(app.id, version: head, until: Date().addingTimeInterval(6 * 3600)) }
                }
            }
        }

        // La liste a pu changer pendant une longue compilation : relue avant de ranger
        let apps = Store.loadConfig().apps
        let partial = !only.isEmpty || !among.isEmpty
        update {
            $0.lastRun = Date()
            $0.lastResult = outcome.summary
            $0.waiting = partial ? Array(alreadyWaiting.union(waiting)).sorted() : waiting.sorted()
            if !apps.isEmpty { $0.purge(keeping: apps) }
        }
        for folder in [Store.buildsURL, Store.folder.appendingPathComponent("ipa")] {
            for url in Store.orphans(in: folder, keeping: apps) { try? FileManager.default.removeItem(at: url) }
        }
        if !outcome.signed.isEmpty {
            notify("Applis signées de nouveau", outcome.signed.joined(separator: ", "), config)
        }
        return outcome
    }

    /// Prévient une fois par jour quand une appli va s'arrêter et que son appareil (ou le Mac) n'est pas prêt.
    private static func warnIfExpiring(_ app: SignedApp, _ r: InstallRecord, _ config: Config, _ state: State,
                                       _ update: ((inout State) -> Void) -> Void, locked: Bool = false) {
        let left = r.expiresAt.timeIntervalSinceNow, key = "\(app.id)|\(r.deviceUDID)"
        guard left > 0, left < Schedule.lastDay,
              state.warned?[key].map({ Date().timeIntervalSince($0) > 20 * 3600 }) ?? true else { return }
        update { $0.warned = ($0.warned ?? [:]).merging([key: Date()]) { _, n in n } }
        notify("\(app.name) expire bientôt sur \(r.deviceName)",
               locked ? "Déverrouille ce Mac quelques minutes pour la prolonger."
                      : "Déverrouille \(r.deviceName) et mets-le sur le même Wi-Fi que ce Mac pour la prolonger.", config)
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

    /// Attend son tour (écritures très courtes).
    static func wait(_ url: URL) -> Lock? {
        let fd = open(url.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return nil }
        flock(fd, LOCK_EX)
        return Lock(fd: fd)
    }

    static func acquire() -> Lock? {
        let fd = open(Store.lockURL.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { return nil }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 { close(fd); return nil }
        return Lock(fd: fd)
    }

    func release() { flock(fd, LOCK_UN); close(fd) }
}
