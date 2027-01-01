import CryptoKit
import Foundation
import Network

/// Bonjour advertises neither the user's device name nor a stable key fingerprint.
/// Each advertisement gets fresh randomness. A matching name is a routing hint
/// only. Both endpoints still have to complete the regular encrypted handshake.
public enum LocalPeer {
    public static let serviceType = "_skyport-v2._tcp"
    private static let domain = Data("skyport/bonjour/v2/".utf8)

    public static func advertisement(for key: PairingKey) -> String {
        let nonce = UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased()
        return name(nonce:String(nonce.prefix(20)),key:key)
    }
    private static func name(nonce:String,key:PairingKey) -> String {
        let digest = HMAC<SHA256>.authenticationCode(for:domain + Data(nonce.utf8),using:key.symmetricKey)
        return "sp-" + nonce + "-" + digest.prefix(16).map { String(format:"%02x",$0) }.joined()
    }
    public static func matches(_ name: String, key:PairingKey) -> Bool {
        guard name.utf8.count == 56, name.hasPrefix("sp-") else { return false }
        let nonce = name.utf8.dropFirst(3).prefix(20)
        guard nonce.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return false }
        return name == self.name(nonce:String(decoding:nonce,as:UTF8.self),key:key)
    }
    public static func shouldBrowse(paired: Bool,mode:RouteMode) -> Bool {
        paired && mode != .internet
    }
    public static func link(to endpoint:NWEndpoint, key:PairingKey) -> CallLink? {
        guard case let .service(name,type,domain,interface) = endpoint,
              type == serviceType || type == serviceType + ".",
              domain == "local." || domain == "local",
              matches(name,key:key) else { return nil }
        let parameters = CallLink.tcpParameters()
        parameters.prohibitedInterfaceTypes = [.cellular]
        if let interface {
            guard interface.type == .wifi || interface.type == .wiredEthernet || interface.type == .loopback else { return nil }
            parameters.requiredInterface = interface
        }
        return CallLink(kind:.direct,connection:NWConnection(to:endpoint,using:parameters))
    }
}
