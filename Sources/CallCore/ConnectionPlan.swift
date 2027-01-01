import Foundation

/// A receipt query can never open a desktop or start an agent.
public struct StartRequest: Codable, Sendable {
    public var ticket: UUID
    public var allowExisting: Bool
    public var checkedSpeech: Bool?
    public init(ticket: UUID, allowExisting: Bool, checkedSpeech: Bool? = nil) {
        self.checkedSpeech = checkedSpeech
        self.ticket = ticket
        self.allowExisting = allowExisting
    }
}

public enum RouteMode: String, CaseIterable, Identifiable, Sendable {
    case automatic, local, internet
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .automatic: return "Автоматически"
        case .local: return "Только Wi-Fi"
        case .internet: return "Через интернет"
        }
    }
}

public enum ConnectionRoute: Equatable, Sendable {
    case wifi(String), relay, overlay(String)
    public var title: String {
        switch self {
        case .wifi: return "Локальная сеть"
        case .relay: return "Интернет"
        case .overlay: return "Частная сеть"
        }
    }
    public static func plan(hosts: [String], withRelay: Bool, mode: RouteMode, pairing: Bool = false) -> [ConnectionRoute] {
        var seen = Set<String>()
        let safe = hosts.filter { SkyPort.privateIP($0) && seen.insert($0).inserted }.prefix(6)
        var plan = [ConnectionRoute]()
        if pairing || mode != .internet {
            plan += safe.filter { !SkyPort.vpn($0) }.map(ConnectionRoute.wifi)
        }
        if !pairing && mode != .local && withRelay { plan.append(.relay) }
        if pairing || mode == .automatic {
            plan += safe.filter(SkyPort.vpn).map(ConnectionRoute.overlay)
        }
        return plan
    }
}
