import XCTest
@testable import MacWiFiSigner

final class ShellTests: XCTestCase {
    /// Un outil qui laisse un processus derrière lui (démon) ne doit pas bloquer l'appli jusqu'à la fin de celui-ci.
    func testBackgroundChildDoesNotBlock() {
        let start = Date()
        let r = Shell.run("/bin/sh", ["-c", "echo ok; sleep 8 & exit 0"], timeout: 20)
        XCTAssertEqual(r.output, "ok\n")
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    /// Délai dépassé : même un outil qui ignore la demande d'arrêt est arrêté.
    func testTimeoutKillsStubbornTool() {
        let start = Date()
        let r = Shell.run("/bin/sh", ["-c", "trap '' TERM; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do sleep 1; done"], timeout: 1)
        XCTAssertEqual(r.status, -1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
    }

    /// Une lettre accentuée coupée entre deux lectures ne fait pas perdre la ligne.
    func testSplitAccentKeepsLine() {
        var lines: [String] = []
        let r = Shell.run("/bin/sh", ["-c", "printf 'M\\303'; sleep 0.3; printf '\\251lo\\nfin\\n'"], timeout: 10, onLine: { lines.append($0) })
        XCTAssertTrue(r.ok)
        XCTAssertEqual(lines, ["Mélo", "fin"])
    }

    func testLargeOutputIsComplete() {
        let r = Shell.run("/usr/bin/seq", ["1", "200000"], timeout: 20)
        XCTAssertEqual(r.output.split(separator: "\n").count, 200_000)
    }
}

final class StateTests: XCTestCase {
    var folder: URL!
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("mws-etat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Store.testFolder = folder
    }
    override func tearDown() { Store.testFolder = nil; try? FileManager.default.removeItem(at: folder) }

    func record(_ app: UUID, _ device: String, version: String? = nil) -> InstallRecord {
        InstallRecord(appID: app, deviceUDID: device, deviceName: device, installedAt: Date(), expiresAt: Date().addingTimeInterval(6 * 86400),
                      bundleID: "x", version: version)
    }

    /// L'iPhone a la mise à jour, l'iPad était éteint : il doit encore la recevoir.
    func testUpdateIsTrackedPerDevice() {
        let id = UUID()
        var s = State()
        s.records = [record(id, "tel", version: "b"), record(id, "tab", version: "a")]
        XCTAssertFalse(s.needsUpdate(app: id, device: "tel", head: "b", assumeCurrent: true))
        XCTAssertTrue(s.needsUpdate(app: id, device: "tab", head: "b", assumeCurrent: true))
        // État d'avant la 1.2.1 : rien n'est réinstallé pour rien
        s.records = [record(id, "tel")]
        s.builtCommits = [id.uuidString: "b"]
        XCTAssertFalse(s.needsUpdate(app: id, device: "tel", head: "b", assumeCurrent: true))
        s.builtCommits = nil
        XCTAssertFalse(s.needsUpdate(app: id, device: "tel", head: "b", assumeCurrent: true))
        XCTAssertTrue(s.needsUpdate(app: id, device: "tel", head: "b", assumeCurrent: false))
    }

    func testFailuresBackOff() {
        let id = UUID(), now = Date()
        var s = State()
        s.failed(id, version: "a", build: true, now: now)
        XCTAssertTrue(s.mustWait(id, version: "a", now: now.addingTimeInterval(2 * 3600)))
        XCTAssertFalse(s.mustWait(id, version: "b", now: now), "une version corrigée est essayée tout de suite")
        XCTAssertFalse(s.mustWait(id, version: "a", now: now.addingTimeInterval(3 * 3600 + 1)))
        s.succeeded(id)
        XCTAssertFalse(s.mustWait(id, version: "a", now: now))
        s.failed(id, version: "a", build: false, now: now)
        XCTAssertFalse(s.mustWait(id, version: "a", now: now.addingTimeInterval(1800)))
        s.failed(id, version: "a", build: false, now: now); s.failed(id, version: "a", build: false, now: now)
        XCTAssertTrue(s.mustWait(id, version: "a", now: now.addingTimeInterval(2 * 3600)))
    }

    /// L'appli et l'agent écrivent en même temps : aucun changement perdu.
    func testConcurrentWritesAreKept() {
        DispatchQueue.concurrentPerform(iterations: 60) { i in
            Store.mutateState { $0.upsert(self.record(UUID(), "d\(i)")) }
        }
        XCTAssertEqual(Store.loadState().records.count, 60)
    }

    func testDamagedConfigIsSetAside() throws {
        try Data("{ abîmé".utf8).write(to: Store.configURL)
        XCTAssertTrue(Store.loadConfig().apps.isEmpty)
        XCTAssertEqual(try String(contentsOf: Store.configURL.appendingPathExtension("abime"), encoding: .utf8), "{ abîmé")
    }

    func testOrphans() throws {
        let kept = SignedApp(name: "a", kind: .project, path: "/x"), gone = UUID().uuidString, recent = UUID().uuidString
        for n in [kept.id.uuidString, gone, "\(gone).ipa.json", recent, "a-moi"] {
            let u = folder.appendingPathComponent(n)
            try Data().write(to: u)
            if n != recent { try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3 * 86400)], ofItemAtPath: u.path) }
        }
        XCTAssertEqual(Set(Store.orphans(in: folder, keeping: [kept]).map(\.lastPathComponent)), [gone, "\(gone).ipa.json"])
        XCTAssertEqual(Store.orphans(in: folder, keeping: []), [], "liste vide ou illisible : rien n'est supprimé")
    }

    func testInstallErrorIsReadable() {
        let out = "ERROR: Failed to install (com.apple.dt.CoreDeviceError error 3002)\n   Failed to connect to remote device\n   LineNumber = 710"
        let text = Builder.explainInstall(out)
        XCTAssertTrue(text.contains("la connexion a été coupée"))
        XCTAssertFalse(text.contains("LineNumber"))
    }

    /// Passage complet avec un projet introuvable : l'échec est noté, puis le passage automatique suivant attend.
    func testCheckRemembersFailure() throws {
        guard Devices.list().contains(where: { $0.reachable && $0.paired }), !Xcode.screenLocked else { throw XCTSkip("aucun appareil joignable") }
        var app = SignedApp(name: "Fantôme", kind: .project, path: "/absent/Fantome.xcodeproj")
        app.scheme = "Fantome"
        var config = Config(apps: [app])
        config.settings.notifications = false
        Store.saveConfig(config)
        XCTAssertEqual(Signer.check(patient: true).failed, ["Fantôme"])
        XCTAssertEqual(Store.loadState().failures?[app.id.uuidString], 1)
        XCTAssertEqual(Signer.check(patient: true).failed, [])
        XCTAssertEqual(Signer.check().failed, ["Fantôme"], "demandé à la main : essayé tout de suite")
        let lock = Lock.acquire()
        XCTAssertTrue(Signer.check().summary.contains("déjà en cours"))
        lock?.release()
    }

    /// Le bouton « Chercher les mises à jour » ne dit pas « rien à installer » quand une appli n'a pas pu être vérifiée.
    func testUpdateReport() {
        var o = Signer.Outcome()
        XCTAssertEqual(o.report, "Aucune mise à jour à installer.")
        o.unchecked = ["Moni-vie"]
        XCTAssertEqual(o.report, "Pas pu vérifier : Moni-vie.")
        o.signed = ["Bibli (iPhone)"]
        XCTAssertEqual(o.report, "Installée : Bibli (iPhone). Pas pu vérifier : Moni-vie.")
        o.note = "Aucun iPhone ou iPad trouvé."
        XCTAssertEqual(o.report, "Aucun iPhone ou iPad trouvé.")
    }
}
