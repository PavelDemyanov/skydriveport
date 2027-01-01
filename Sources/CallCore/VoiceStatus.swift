import Foundation

/// A protected process is not proof of a working voice path. Only the Mac
/// grants a new, short-lived capability for the current ready interval.
public struct VoiceStatus: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case checking, hidden, unreadable, access, waitingInput, wrongInput
        case switching, paused, typing, ready
        public var needsRecovery: Bool {
            switch self {
            case .checking, .hidden, .unreadable, .access, .waitingInput, .wrongInput: true
            default: false
            }
        }
    }
    public let state: State
    public let stopIn: Int?
    public let permit: UUID?
    public let reveal: UUID?
    public let speaking: UUID?
    public init(_ state: State, stopIn: Int? = nil, permit: UUID? = nil,
                reveal: UUID? = nil, speaking: UUID? = nil) {
        self.state = state
        self.stopIn = stopIn
        self.permit = permit
        self.reveal = reveal
        self.speaking = speaking
    }
}

public struct SpeechRequest: Codable, Equatable, Sendable {
    public let permit: UUID
    public let id: UUID
    /// Monotonic within a call. Releasing a press need not wait for a
    /// network round-trip before a different press can be accepted.
    public let number: UInt64
    public init(permit: UUID, number: UInt64 = 1, id: UUID = UUID()) {
        self.permit = permit
        self.number = number
        self.id = id
    }
}
