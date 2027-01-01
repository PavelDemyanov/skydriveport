import Foundation
import CallCore
import Network

/// An eight-digit, transient invitation. Keep leading zeroes, never parse it as an Int.
/// Neither Bonjour, persistent settings, the QR payload nor a wire frame contains this value.
public struct PairDigits: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let digits: String
    public var grouped: String { String(digits.prefix(4)) + " " + digits.suffix(4) }
    public var description: String { "<pairing code>" }
    public var debugDescription: String { description }
    public init() {
        var random = SystemRandomNumberGenerator()
        digits = (0..<8).map { _ in String(Int.random(in: 0...9, using: &random)) }.joined()
    }
    public init?(_ input: String) {
        guard let value = Self.normalized(input), value.count == 8 else { return nil }
        digits = value
    }
    /// Permit paste from a grouped string, including a non-breaking space.
    /// Reject the whole input on overflow or mixed text. Never take a prefix.
    public static func normalized(_ input: String) -> String? {
        guard input.utf8.count <= 96 else { return nil }
        var result = ""
        for scalar in input.unicodeScalars {
            if scalar.properties.isWhitespace ||
                "-‐‑–".unicodeScalars.contains(scalar) { continue }
            guard scalar.properties.generalCategory == .decimalNumber,
                  let digit = Character(scalar).wholeNumberValue, (0...9).contains(digit),
                  result.utf8.count < 8 else { return nil }
            result.append(String(digit))
        }
        return result
    }
}

/// A random routing name only. The four letters help distinguish simultaneous
/// invitations. They are drawn independently of all eight digits and both keys.
public struct PairAdvertisement: Hashable, Sendable, Identifiable {
    private static let alphabet = Array("abcdefghjkmnpqrstuvwxyz")
    public let name: String
    public var id: String { name }
    public var tag: String { name.dropFirst(7).prefix(4).uppercased() }
    public init() {
        let tag = String((0..<4).map { _ in Self.alphabet.randomElement()! })
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        name = "sp-pin-" + tag + "-" + String(nonce.prefix(20))
    }
    public init?(name: String) {
        guard name.utf8.count == 32, name.hasPrefix("sp-pin-"),
              name.dropFirst(7).prefix(4).allSatisfy({ Self.alphabet.contains($0) }),
              name.dropFirst(11).first == "-",
              name.utf8.suffix(20).allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        self.name = name
    }
    public init?(endpoint: NWEndpoint) {
        guard case let .service(name, type, domain, interface) = endpoint,
              type == LocalPeer.serviceType || type == LocalPeer.serviceType + ".",
              domain == "local." || domain == "local" else { return nil }
        if let interface {
            guard [.wifi, .wiredEthernet, .loopback].contains(interface.type) else { return nil }
        }
        self.init(name: name)
    }
    public func link(to endpoint: NWEndpoint) -> CallLink? {
        guard Self(endpoint: endpoint) == self,
              case let .service(_,_,_,interface) = endpoint else { return nil }
        let parameters = CallLink.tcpParameters()
        parameters.prohibitedInterfaceTypes = [.cellular]
        if let interface { parameters.requiredInterface = interface }
        return CallLink(kind: .direct, connection: NWConnection(to: endpoint, using: parameters))
    }
}

/// Sent only inside the regular encrypted v2 channel, after mutual confirmation.
/// The original QR secret is never transmitted through the manual enrollment path.
public struct CodeGrant: Codable, Sendable {
    public let id: UUID
    public let name: String
    public let credential: Credential
    public init(invitation: Invitation, credential: Credential) {
        self.id = UUID()
        self.name = invitation.name
        var item = credential
        item.localHosts = invitation.hosts
        self.credential = item
    }
    public var valid: Bool {
        guard name.count <= 42, name.utf8.count <= 512,
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let hosts = credential.localHosts, (1...6).contains(hosts.count),
              hosts.allSatisfy(SkyPort.privateIP), credential.secret.count == 32 else { return false }
        return true
    }
}

/// One presentation on the Mac. The two independent entry points share
/// a deadline and are consumed together on successful enrollment.
public struct PairWindow: Sendable {
    public let invitation: Invitation
    public let service = PairAdvertisement()
    public let digits: PairDigits
    public let key: PairingKey
    public init(name: String, hosts: [String], key: PairingKey = .generate(),
                digits: PairDigits = PairDigits(), now: Date = Date()) {
        self.key = key
        self.digits = digits
        invitation = Invitation(name: name, hosts: hosts, key: key, now: now)
    }
    public func remaining(at now: Date = Date()) -> TimeInterval {
        min(SkyPort.invitationLifetime, max(0, Double(invitation.expires) - now.timeIntervalSince1970))
    }
}

/// One budget for the entire invitation, not one per connection. Server queue only.
/// Spend before responding, including incomplete handshakes. QR remains usable.
public struct CodeBudget: Sendable {
    public static let limit = 5
    public private(set) var remaining = limit
    public init() {}
    public mutating func reserve() -> Bool {
        guard remaining > 0 else { return false }
        remaining -= 1
        return true
    }
}
