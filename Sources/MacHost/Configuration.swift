import AppKit
import CallCore
import Foundation
import Security
import Network
import ServiceManagement

enum NetworkAddresses {
    static func local() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let head = list else { return [] }
        defer { freeifaddrs(list) }
        var normal = [String](), overlay = [String]()
        var item: UnsafeMutablePointer<ifaddrs>? = head
        while let ptr = item {
            let a = ptr.pointee
            item = a.ifa_next
            guard let addr = a.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  Int32(a.ifa_flags) & IFF_UP != 0 else { continue }
            var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: buf)
            let iface = String(cString: a.ifa_name)
            guard SkyPort.privateIP(ip) else { continue }
            if iface.hasPrefix("en") { normal.append(ip) }
            else if SkyPort.vpn(ip) && iface.hasPrefix("utun") { overlay.append(ip) }
        }
        return normal + overlay
    }
}
enum SettingsStore {
    private static let keyName = "phone-key.v2"
    private static let relayName = "relay-access.v2"
    private static var preferences: UserDefaults { .standard }
    static var enabled: Bool {
        get { preferences.object(forKey: "serviceEnabled") as? Bool ?? true }
        set { preferences.set(newValue, forKey: "serviceEnabled") }
    }
    static var internet: Bool {
        get { preferences.object(forKey: "internet") as? Bool ?? true }
        set { preferences.set(newValue, forKey: "internet") }
    }
    static var minutes: Int {
        get { let n = preferences.integer(forKey: "minutes"); return [3,5,10,15,30,60].contains(n) ? n : 10 }
        set { preferences.set(newValue, forKey: "minutes") }
    }
    static var idle: Int {
        get { let n = preferences.integer(forKey: "idle"); return [1,2,5,10].contains(n) ? n : 2 }
        set { preferences.set(newValue, forKey: "idle") }
    }
    static func pairing() throws -> PairingKey? {
        guard preferences.bool(forKey: "paired"), let k = try Keychain.load(keyName) else { return nil }
        return try PairingKey(bytes: k)
    }
    static func save(_ pairing: PairingKey) throws {
        try Keychain.save(pairing.bytes, keyName)
        preferences.set(true, forKey: "paired")
    }
    static func revoke() throws {
        preferences.set(false, forKey: "paired")
        try Keychain.save(PairingKey.generate().bytes, keyName)
    }
    static func relay() throws -> RelayConfig? {
        guard let address = preferences.string(forKey: "endpoint"),
              let data = try Keychain.load(relayName), let token = String(data: data, encoding: .utf8) else { return nil }
        return try RelayConfig(address: address, token: token)
    }
    static func saveRelay(address: String, token: String) throws -> RelayConfig {
        let config = try RelayConfig(address: address, token: token.trimmingCharacters(in: .whitespacesAndNewlines))
        guard config.url.scheme == "wss", config.url.password == nil else { throw RelayConfigError.badAddress }
        try Keychain.save(Data(config.token.utf8), relayName)
        preferences.set(config.url.absoluteString, forKey: "endpoint")
        return config
    }
    // One-time installer import. No token in arguments, environment, QR codes or logs.
    static func importIfPresent() throws {
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SkyPort/relay.install")
        guard FileManager.default.fileExists(atPath: path.path) else { return }
        var details = stat()
        guard lstat(path.path, &details) == 0, details.st_uid == getuid(),
              details.st_mode & 0o077 == 0, details.st_mode & S_IFMT == S_IFREG,
              details.st_size <= 1024 else { throw RelayConfigError.badToken }
        let lines = try String(contentsOf: path, encoding: .utf8).split(separator: "\n")
        guard lines.count == 2 else { throw RelayConfigError.badAddress }
        _ = try saveRelay(address: String(lines[0]), token: String(lines[1]))
        try FileManager.default.removeItem(at: path)
    }
}
