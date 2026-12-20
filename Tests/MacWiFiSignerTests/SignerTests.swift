import XCTest
@testable import MacWiFiSigner

final class ScheduleTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func record(expiresIn: TimeInterval) -> InstallRecord {
        InstallRecord(appID: UUID(), deviceUDID: "d", deviceName: "iPhone", installedAt: now,
                      expiresAt: now.addingTimeInterval(expiresIn), bundleID: "x")
    }

    func testNeverInstalledIsDue() {
        XCTAssertEqual(Schedule.due(record: nil, now: now, everyDays: 3), .neverInstalled)
    }

    func testFreshProfileIsNotDue() {
        XCTAssertNil(Schedule.due(record: record(expiresIn: 5 * 86400), now: now, everyDays: 3))
    }

    func testEveryNDays() {
        func aged(_ hours: Double, profile: Double? = nil) -> InstallRecord {
            var r = record(expiresIn: (168 - hours) * 3600)
            r.installedAt = now.addingTimeInterval(-hours * 3600)
            r.profileCreatedAt = profile.map { now.addingTimeInterval(-$0 * 3600) }
            return r
        }
        XCTAssertNil(Schedule.due(record: aged(10), now: now, everyDays: 1))
        XCTAssertEqual(Schedule.due(record: aged(24), now: now, everyDays: 1), .planned(days: 1))
        XCTAssertNil(Schedule.due(record: aged(48), now: now, everyDays: 3))
        XCTAssertEqual(Schedule.due(record: aged(72), now: now, everyDays: 3), .planned(days: 3))
        // Réinstallée à l'instant avec un profil de 3 jours : c'est l'âge du profil qui compte
        XCTAssertEqual(Schedule.due(record: aged(0, profile: 72), now: now, everyDays: 3), .planned(days: 3))
    }

    func testOldSettingsAreKept() throws {
        let old = #"{"apps":[],"settings":{"notifications":false,"renewHoursBefore":72,"wifiOnly":true}}"#
        let s = try JSONDecoder().decode(Config.self, from: Data(old.utf8)).settings
        XCTAssertEqual(s.renewEveryDays, 4)
        XCTAssertTrue(s.wifiOnly)
        XCTAssertFalse(s.notifications)
        let again = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(again, s)
    }

    func testSixthDayIsDue() {
        // Profil de 7 jours installé il y a 6 j 2 h : il reste 22 h
        XCTAssertEqual(Schedule.due(record: record(expiresIn: 22 * 3600), now: now, everyDays: 3),
                       .expiring(remaining: 22 * 3600))
    }

    func testExpired() {
        XCTAssertEqual(Schedule.due(record: record(expiresIn: -10), now: now, everyDays: 3), .expired)
    }

    func testDurationFormat() {
        XCTAssertEqual(Format.duration(6 * 86400 + 3 * 3600), "6 j 3 h")
        XCTAssertEqual(Format.duration(2 * 3600 + 5 * 60), "2 h 5 min")
        XCTAssertEqual(Format.duration(59), "0 min")
    }
}

final class ParsingTests: XCTestCase {

    func testDevicectlJSON() throws {
        let json = """
        {"info":{"outcome":"success"},"result":{"devices":[
          {"identifier":"AAAA-1111","deviceProperties":{"name":"iPhone de Gui","osVersionNumber":"26.1","developerModeStatus":"enabled"},
           "hardwareProperties":{"platform":"iOS","udid":"00008110-000A","marketingName":"iPhone 15"},
           "connectionProperties":{"transportType":"localNetwork","tunnelState":"disconnected","pairingState":"paired"}},
          {"identifier":"BBBB","deviceProperties":{"name":"Montre"},"hardwareProperties":{"platform":"watchOS","udid":"w"},
           "connectionProperties":{}},
          {"identifier":"SIM","deviceProperties":{"name":"iPhone 18 Pro"},"hardwareProperties":{"platform":"iOS","udid":"s","reality":"simulated"},
           "connectionProperties":{"transportType":"sameMachine","tunnelState":"connected","pairingState":"paired"}},
          {"identifier":"CCCC","deviceProperties":{"name":"Vieil iPad"},"hardwareProperties":{"platform":"iOS","udid":"c"},
           "connectionProperties":{"pairingState":"paired","tunnelState":"unavailable"}}
        ]}}
        """
        let devices = Devices.parse(Data(json.utf8))
        XCTAssertEqual(devices.map(\.name), ["iPhone de Gui", "Vieil iPad"])
        XCTAssertTrue(devices[0].reachable)
        XCTAssertTrue(devices[0].overWiFi)
        XCTAssertEqual(devices[0].udid, "00008110-000A")
        XCTAssertFalse(devices[1].reachable)
        XCTAssertEqual(devices[1].status, "injoignable")
    }

    func testProfilePlist() throws {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>Name</key><string>iOS Team Provisioning Profile: app.melodyx</string>
          <key>TeamIdentifier</key><array><string>A1B2C3D4E5</string></array>
          <key>ExpirationDate</key><date>2026-12-14T10:00:00Z</date>
          <key>ProvisionedDevices</key><array><string>00008110-000A</string></array>
          <key>Entitlements</key><dict>
            <key>application-identifier</key><string>A1B2C3D4E5.app.melodyx</string>
            <key>keychain-access-groups</key><array><string>A1B2C3D4E5.*</string></array>
            <key>get-task-allow</key><true/>
          </dict>
        </dict></plist>
        """
        let p = try XCTUnwrap(Profile.parse(Data(("avertissement\n" + plist).utf8)))
        XCTAssertEqual(p.teamID, "A1B2C3D4E5")
        XCTAssertEqual(p.bundleID, "app.melodyx")
        XCTAssertEqual(p.devices, ["00008110-000A"])
        XCTAssertEqual(p.expiration, ISO8601DateFormatter().date(from: "2026-12-14T10:00:00Z"))

        let ent = Builder.signingEntitlements(p)
        XCTAssertEqual(ent["application-identifier"] as? String, "A1B2C3D4E5.app.melodyx")
        XCTAssertEqual(ent["keychain-access-groups"] as? [String], ["A1B2C3D4E5.app.melodyx"])
        XCTAssertEqual(ent["get-task-allow"] as? Bool, true)
    }

    func testFindIdentity() {
        let text = """
          1) 0123456789ABCDEF0123456789ABCDEF01234567 "Apple Development: Jean Dupont (XYZ9876543)"
          2) FEDCBA9876543210FEDCBA9876543210FEDCBA98 "TmzVQS Local Signing"
             2 valid identities found
        """
        let ids = Identities.parseFindIdentity(text)
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(ids[0].name, "Apple Development: Jean Dupont (XYZ9876543)")
        XCTAssertEqual(ids[1].sha, "FEDCBA9876543210FEDCBA9876543210FEDCBA98")
    }

    func testCertificateSubject() {
        let t = Identities.parseSubject("subject=UID=XYZ9876543,CN=Apple Development: Jean Dupont (XYZ9876543),OU=A1B2C3D4E5,O=Jean Dupont,C=FR")
        XCTAssertEqual(t, Team(id: "A1B2C3D4E5", person: "Jean Dupont"))
    }

    func testAgentPlist() {
        let p = Agent.plist(executable: "/Applications/Mac Wi-Fi Signer.app/Contents/MacOS/MacWiFiSigner")
        XCTAssertEqual(p["ProgramArguments"] as? [String],
                       ["/Applications/Mac Wi-Fi Signer.app/Contents/MacOS/MacWiFiSigner", "--check"])
        XCTAssertEqual(p["StartInterval"] as? Int, 1800)
        XCTAssertEqual(p["RunAtLoad"] as? Bool, true)
    }

    func testStubProjectHasBundleAndTeam() {
        let text = StubProject.pbxproj(bundleID: "com.exemple.appli", team: "A1B2C3D4E5")
        XCTAssertTrue(text.contains("PRODUCT_BUNDLE_IDENTIFIER = \"com.exemple.appli\";"))
        XCTAssertTrue(text.contains("DEVELOPMENT_TEAM = A1B2C3D4E5;"))
    }

    func testStateUpsertReplaces() {
        var s = State()
        let id = UUID()
        let a = InstallRecord(appID: id, deviceUDID: "d", deviceName: "i", installedAt: Date(), expiresAt: Date(), bundleID: "b")
        s.upsert(a)
        var b = a; b.bundleID = "c"
        s.upsert(b)
        XCTAssertEqual(s.records.count, 1)
        XCTAssertEqual(s.record(app: id, device: "d")?.bundleID, "c")
    }
}

final class SetupTests: XCTestCase {
    func testXcodeTeams() throws {
        let plist: [String: Any] = ["IDEProvisioningTeamByIdentifier": ["X": [["teamID": "A1B2C3D4E5", "teamName": "Jean (Personal Team)", "isFreeProvisioningTeam": true]]]]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        XCTAssertEqual(Identities.parseXcodeTeams(data), [Team(id: "A1B2C3D4E5", person: "Jean (Personal Team)")])
        XCTAssertEqual(Identities.parseXcodeTeams(Data()), [])
    }

    func testLockedMacNeverTouchesAccount() {
        XCTAssertTrue(Xcode.isLocked(["CGSSessionScreenIsLocked": true]))
        XCTAssertTrue(Xcode.isLocked(nil))
        XCTAssertFalse(Xcode.isLocked(["kCGSSessionOnConsoleKey": true]))
        XCTAssertEqual(Xcode.accountOptions(locked: true), [])
        XCTAssertTrue(Xcode.accountOptions(locked: false).contains("-allowProvisioningUpdates"))
    }

    func testAccountSignedOut() throws {
        func accounts(_ list: [[String: String]]) throws -> Bool? {
            Identities.parseAccounts(try PropertyListSerialization.data(
                fromPropertyList: ["DVTDeveloperAccountManagerAppleIDLists": ["IDE.Identifiers.Prod": list]], format: .xml, options: 0))
        }
        XCTAssertEqual(try accounts([]), false)
        XCTAssertEqual(try accounts([["identifier": "x"]]), true)
        XCTAssertNil(Identities.parseAccounts(Data()))
    }

    func testPersonalBundleID() {
        let id = Builder.personalBundleID("io.github.x.app", team: "A1B2C3D4E5")
        XCTAssertEqual(id, "io.github.x.app.a1b2c3d4e5")
        XCTAssertEqual(Builder.personalBundleID(id, team: "A1B2C3D4E5"), id)
    }

    func testMissingPlatform() {
        XCTAssertTrue(Builder.missingPlatform("error: iOS 27.3 is not installed. Please download and install the platform"))
        XCTAssertFalse(Builder.missingPlatform("error: No Accounts"))
    }

    func testIPAInfo() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("mws-test-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Payload/Demo.app/Watch/Other.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        func write(_ id: String, _ url: URL) throws {
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleName": "Démo", "CFBundleShortVersionString": "2.1"], format: .binary, options: 0).write(to: url)
        }
        try write("com.x.watch", app.appendingPathComponent("Info.plist"))
        try write("com.x.demo", dir.appendingPathComponent("Payload/Demo.app/Info.plist"))
        let ipa = dir.appendingPathComponent("a.ipa")
        XCTAssertTrue(Shell.run("/usr/bin/zip", ["-qr", ipa.path, "Payload"], cwd: dir).ok)
        XCTAssertEqual(Builder.ipaInfo(ipa), .init(name: "Démo", bundleID: "com.x.demo", version: "2.1"))
        XCTAssertNil(Builder.ipaInfo(dir.appendingPathComponent("absent.ipa")))
    }
}
