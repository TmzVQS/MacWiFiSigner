import Foundation

/// Un iPhone ou iPad connu de Xcode (jumelé au moins une fois par câble).
struct Device: Identifiable, Hashable {
    /// Identifiant de CoreDevice (utilisé par `devicectl`).
    let identifier: String
    /// Identifiant matériel (UDID, utilisé par `xcodebuild -destination id=`).
    let udid: String
    let name: String
    let model: String
    let osVersion: String
    /// "localNetwork", "wired", ou vide si l'appareil n'est pas joignable.
    let transport: String
    let tunnelState: String
    let paired: Bool
    let developerMode: String

    var id: String { udid }
    var family: DeviceFamily { DeviceFamily(model: model) }
    var reachable: Bool { !transport.isEmpty && tunnelState != "unavailable" }
    var overWiFi: Bool { transport == "localNetwork" }

    var status: String {
        if !paired { return "pas jumelé" }
        if !reachable { return "injoignable" }
        if developerMode == "disabled" { return "mode développeur désactivé" }
        return overWiFi ? "joignable en Wi-Fi" : "branché par câble"
    }
}

/// iPhone ou iPad : les deux parties de l'onglet « Applis ».
enum DeviceFamily: String, CaseIterable, Identifiable {
    case iPhone, iPad
    var id: String { rawValue }
    var symbol: String { self == .iPad ? "ipad" : "iphone" }

    init(model: String) { self = model.lowercased().contains("ipad") ? .iPad : .iPhone }
}

enum Devices {

    /// Les iPhone et iPad que Xcode connaît.
    static func list() -> [Device] {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("mws-devices-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: out) }
        let r = Shell.xcrun(["devicectl", "list", "devices", "--json-output", out.path, "--quiet"], timeout: 60)
        guard r.ok, let data = try? Data(contentsOf: out) else {
            Store.log("devicectl list devices a échoué : \(r.tail(3))")
            return []
        }
        return parse(data)
    }

    /// Lecture du JSON de `devicectl list devices --json-output` (testée à part).
    static func parse(_ data: Data) -> [Device] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let devices = result["devices"] as? [[String: Any]] else { return [] }
        return devices.compactMap { d in
            let hw = d["hardwareProperties"] as? [String: Any] ?? [:]
            let dp = d["deviceProperties"] as? [String: Any] ?? [:]
            let cp = d["connectionProperties"] as? [String: Any] ?? [:]
            let platform = (hw["platform"] as? String ?? "").lowercased()
            // Seulement les iPhone et iPad (pas les Apple Watch, Apple TV, Vision Pro…)
            guard platform == "ios" || platform == "ipados" else { return nil }
            // Les simulateurs de Xcode ne sont pas de vrais iPhone
            guard (hw["reality"] as? String) != "simulated", (cp["transportType"] as? String) != "sameMachine" else { return nil }
            guard let identifier = d["identifier"] as? String else { return nil }
            return Device(
                identifier: identifier,
                udid: hw["udid"] as? String ?? identifier,
                name: dp["name"] as? String ?? "Appareil",
                model: hw["marketingName"] as? String ?? hw["productType"] as? String ?? "",
                osVersion: dp["osVersionNumber"] as? String ?? "",
                transport: cp["transportType"] as? String ?? "",
                tunnelState: cp["tunnelState"] as? String ?? "",
                paired: (cp["pairingState"] as? String ?? "paired") == "paired",
                developerMode: dp["developerModeStatus"] as? String ?? ""
            )
        }
    }

    /// Jumelle l'iPhone branché (il affiche « Se fier à cet ordinateur »).
    @discardableResult
    static func pair(_ device: Device) -> Shell.Result {
        Shell.xcrun(["devicectl", "manage", "pair", "--device", device.identifier], timeout: 90)
    }

    /// Installe (ou remplace) une appli sur l'appareil.
    static func install(_ app: URL, on device: Device, onLine: ((String) -> Void)? = nil) -> Shell.Result {
        Shell.xcrun(["devicectl", "device", "install", "app", "--device", device.identifier, app.path],
                    timeout: 900, onLine: onLine)
    }
}
