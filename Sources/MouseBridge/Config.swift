import Foundation

enum AppRole: String {
    case client
    case server
}

struct BridgeConfig {
    var role: AppRole
    var host: String
    var port: UInt16
    var side: Side
    var token: String
    var enabled: Bool

    static let defaultPort: UInt16 = 52888

    private static var defaults: UserDefaults {
        // A bundled app's standard defaults domain is its bundle identifier
        // (local.mousebridge), the same domain written by `defaults write`.
        return .standard
    }

    static func load() -> BridgeConfig {
        let d = defaults
        let role = AppRole(rawValue: d.string(forKey: "role") ?? "client") ?? .client
        let host = d.string(forKey: "host") ?? "192.168.110.185"
        let portRaw = d.integer(forKey: "port")
        let port = (portRaw >= 1024 && portRaw <= 65535) ? UInt16(portRaw) : defaultPort
        let side = Side(rawValue: d.string(forKey: "side") ?? "right") ?? .right
        let token = d.string(forKey: "token") ?? ""
        let enabled = d.object(forKey: "enabled") == nil ? true : d.bool(forKey: "enabled")
        return BridgeConfig(role: role, host: host, port: port, side: side, token: token, enabled: enabled)
    }

    func save() {
        let d = BridgeConfig.defaults
        d.set(role.rawValue, forKey: "role")
        d.set(host, forKey: "host")
        d.set(Int(port), forKey: "port")
        d.set(side.rawValue, forKey: "side")
        d.set(token, forKey: "token")
        d.set(enabled, forKey: "enabled")
        d.synchronize()
    }
}
