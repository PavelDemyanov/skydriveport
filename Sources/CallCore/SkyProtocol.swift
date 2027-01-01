import Foundation
import Network

public enum SkyPort {
    public static let port: UInt16 = 47918
    public static let pictureTimeout: TimeInterval = 3
    public static let invitationLifetime: TimeInterval = 120
    public static let identity = "org.skydriveport"

    public static func privateIP(_ text: String) -> Bool {
        guard let address = IPv4Address(text) else { return false }
        let b = Array(address.rawValue)
        return b[0] == 10 || (b[0] == 192 && b[1] == 168) ||
            (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 100 && (64...127).contains(b[1]))
    }
    public static func vpn(_ text: String) -> Bool {
        guard let address = IPv4Address(text) else { return false }
        let b = Array(address.rawValue)
        return b[0] == 100 && (64...127).contains(b[1])
    }
}
public extension Frame {
    init<T: Encodable>(_ kind: MessageKind, _ value: T) throws {
        self.init(kind: kind, payload: try JSONEncoder().encode(value))
    }
    func read<T: Decodable>(_ type: T.Type) throws -> T {
        guard payload.count < 8192 else { throw MessageError.truncated }
        return try JSONDecoder().decode(type, from: payload)
    }
    init(text: String, kind: MessageKind = .status) {
        self.init(kind: kind, payload: Data(text.prefix(360).utf8))
    }
    var text: String { String(decoding: payload.prefix(2048), as: UTF8.self) }
    init(viewed id: UInt64) {
        var bytes = Data()
        bytes.appendUInt64BE(id)
        self.init(kind: .viewed, payload: bytes)
    }
    var viewedID: UInt64? {
        guard kind == .viewed, payload.count == 8 else { return nil }
        return payload.readUInt64BE(at: payload.startIndex)
    }
}

public struct Invitation: Codable, Sendable {
    public let name: String
    public let hosts: [String]
    public let secret: Data
    public let expires: Int
    public init(name: String, hosts: [String], key: PairingKey, now: Date = Date()) {
        self.name = String(name.prefix(42))
        self.hosts = Array(hosts.filter(SkyPort.privateIP).prefix(6))
        self.secret = key.bytes
        self.expires = Int(now.timeIntervalSince1970 + SkyPort.invitationLifetime)
    }
    public var qr: String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return "skyport:2:" + data.base64EncodedString()
    }
    public static func decode(_ encoded: String, now: Date = Date()) throws -> Invitation {
        let prefix = "skyport:2:"
        guard encoded.hasPrefix(prefix), encoded.utf8.count <= 1600,
              let data = Data(base64Encoded: String(encoded.dropFirst(prefix.count))) else { throw PairingError.badCode }
        let item = try JSONDecoder().decode(Invitation.self, from: data)
        guard item.name.count <= 42, item.secret.count == 32, (1...6).contains(item.hosts.count),
              item.hosts.allSatisfy(SkyPort.privateIP),
              Double(item.expires) > now.timeIntervalSince1970,
              Double(item.expires) <= now.timeIntervalSince1970 + 180 else { throw PairingError.badCode }
        return item
    }
}
public struct Credential: Codable, Sendable {
    public let secret: Data
    public var localHosts: [String]?
    public var relayURL: String?
    public var relayToken: String?
    public init(key: PairingKey, relay: RelayConfig?) {
        secret = key.bytes
        relayURL = relay?.url.absoluteString
        relayToken = relay?.token
    }
    public var relay: RelayConfig? {
        guard let relayURL, let relayToken, relayURL.hasPrefix("wss://") else { return nil }
        return try? RelayConfig(address: relayURL, token: relayToken)
    }
}
public struct Monitor: Codable, Identifiable, Hashable, Sendable {
    public let id: UInt32
    public let name: String
    public init(_ id: UInt32, _ name: String) { self.id = id; self.name = name }
}
public struct Desktop: Codable, Sendable {
    public var screens: [Monitor]
    public var selected: UInt32
    public var open: Bool
    public var limit: Int
    public var idle: Int?
    public var unavailable: String?
    public var opus: Bool?
    public var tapToClick: Bool?
    public var trackpad: Bool?
    public var keyboard: Bool?
    public var previewRecovery: Bool? // Build 20. Negotiated separately on each display.
    public var focusFrame: Bool?     // Build 21. Atomic colour viewport.
    public var textDetail: Bool?     // Build 18. Optional preview-only luma patches.
    public var protectedKeys: Bool?  // Field-scoped manual entry, negotiated separately (17).
    public var previewSeconds: Int?  // Read legacy peers. No preview deadline from build 13.
    public var cursorObservation: Bool?
    public var directActions: Bool?  // Absolute secondary clicks and positioned wheels (15).
    public var mouseDrag: Bool?      // Confirmed, time-limited left-button motion (16).
    public var checkedSpeech: Bool?
    public init(screens: [Monitor], selected: UInt32, open: Bool, limit: Int, idle: Int? = nil, unavailable: String?) {
        self.screens = screens; self.selected = selected; self.open = open
        self.limit = limit; self.idle = idle; self.unavailable = unavailable
    }
}
public enum VoiceInput: String, Codable, Sendable {
    case waiting, virtual, other, uncertain
}
/// Optional observations only. The phone must never infer a keyboard command from these.
public enum VoiceMode: String, Codable, Sendable {
    case voice, typing
}
/// Send the type of allowance and a validated percentage, never raw window text.
public struct UsageLimit: Codable, Equatable, Sendable {
    public enum Period: String, Codable, Sendable { case weekly, fiveHours, unspecified }
    public let period: Period
    public let percentLeft: Int?
    public init(_ period: Period, percentLeft: Int?) {
        self.period = period
        self.percentLeft = percentLeft.flatMap { (0...100).contains($0) ? $0 : nil }
    }
}

public struct UsagePrompt: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let limit: UsageLimit
    public init(_ limit: UsageLimit) {
        id = UUID()
        self.limit = limit
    }
}

/// Only fixed error codes travel over the wire. No UI text or window contents.
public enum VoiceIssue: String, Codable, Sendable {
    case unavailable, changed, expired, stillPaused, stillText, unchanged
}

public struct SessionUpdate: Codable, Equatable, Sendable {
    public let seconds: Int
    public let quiet: Int
    public let input: VoiceInput
    // Optional for compatibility with the first four builds. A system capture
    // service is shared and is not proof of who is consuming its samples.
    public var voiceMode: VoiceMode?
    public var systemMic: Bool?
    public var micSignal: Bool?
    public var usagePrompt: UsagePrompt?
    public var changingVoice: Bool?
    public var voiceIssue: VoiceIssue?
    public var readiness: VoiceStatus?
    /// A legacy peer must still have a positive voice reading and audio route.
    public var speechAvailable: Bool {
        guard voiceMode == .voice, usagePrompt == nil, changingVoice != true,
              input == .virtual || (input == .waiting && systemMic == true) else { return false }
        guard let readiness else { return true }
        return readiness.state == .ready && readiness.permit != nil
    }
    public init(seconds: Int, quiet: Int, input: VoiceInput) {
        self.seconds = seconds; self.quiet = quiet; self.input = input
    }
}
public struct StopReport: Codable, Sendable {
    public enum Verification: String, Codable, Sendable { case stopped, forced, unknown, preview, absent }
    public let verification: Verification
    public let reason: String
    public init(_ verification: Verification, _ reason: String) {
        self.verification = verification; self.reason = reason
    }
    public var title: String {
        switch verification {
        case .stopped: return "Skydive остановлен"
        case .forced: return "Skydive закрыт принудительно"
        case .unknown: return "Остановка не подтверждена"
        case .preview: return "Просмотр завершён"
        case .absent: return "Skydive сейчас не запущен"
        }
    }
}
