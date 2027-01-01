import Foundation

/// What a decrypted frame carries.
public enum MessageKind: UInt8, Sendable, CaseIterable {
    case video = 0x10        // Mac → phone: H.264 access unit
    case audioDown = 0x11    // Mac → phone: system audio (Skydive's voice)
    case audioUp = 0x12      // phone → Mac: phone microphone
    case status = 0x21       // either way: short UTF-8 status text
    case ping = 0x22         // either way: liveness, sent every few seconds
    case enroll = 0x30, credential = 0x31, preview = 0x32, desktop = 0x33
    case viewed = 0x34, start = 0x35, active = 0x36, screen = 0x37, ended = 0x38
    case mute = 0x39, refused = 0x3A, voice = 0x3B, accepted = 0x3C, receipt = 0x3D, activity = 0x3E
    // A one-shot, user-confirmed request for the exact usage notice in .activity.
    case resumeVoice = 0x3F
    case screenClick = 0x40, clickResult = 0x41
    // Only sent when the host advertises a current, action-specific grant.
    case showPanel = 0x42, beginSpeech = 0x43
    // Build 9. Only used after an explicit Desktop.trackpad offer.
    case trackpad = 0x44, cursor = 0x45
    // Build 11. Negotiate with the capability in Desktop before sending.
    case desktopInput = 0x46, inputReceipt = 0x47
    // Build 12. Only valid on a confirmed manual enrollment channel.
    case codeSaved = 0x48, codeCommit = 0x49
    // Build 13. Optional, one-way position observations. Never input or video acknowledgements.
    case observeCursor = 0x4A, cursorPosition = 0x4B
    // Never encode a right button as an optional field on a legacy left click.
    case screenRightClick = 0x4C
    // Build 16. Requires Desktop.mouseDrag. Reuses sequenced cursor receipts.
    case mouseDrag = 0x4D
    // Build 17. Request and reply are metadata, never input or video acknowledgements.
    case keyboardFocus = 0x4E
    // New peers opt in per display. No detail message can acknowledge a frame.
    case detailWindow = 0x4F, detailVideo = 0x50
    // Bidirectional only after Desktop.previewRecovery, never a video receipt.
    case previewSignal = 0x51
    case focusVideo = 0x52  // Build 21. Authenticated preview, only after negotiation.
    case bye = 0x2F          // either way: hang up
}

/// Liveness: each side sends a ping this often and hangs up if it hears nothing for the timeout.
public enum Liveness {
    public static let pingInterval: TimeInterval = 0.75
    public static let timeout: TimeInterval = 6
    /// A phone silent this long has probably dropped, so a new call may replace it.
    public static let replaceAfter: TimeInterval = 4
}

/// Size limits that apply before and after authentication.
public enum HandshakeLimits {
    public static let maxHandshakeBlob = 64
    public static let handshakeTimeout: TimeInterval = 6
}

public struct Frame: Equatable, Sendable {
    public let kind: MessageKind
    public let payload: Data

    public init(kind: MessageKind, payload: Data = Data()) {
        self.kind = kind
        self.payload = payload
    }

    public func serialized() -> Data {
        var out = Data([kind.rawValue])
        out.append(payload)
        return out
    }

    public static func parse(_ bytes: Data) throws -> Frame {
        guard let first = bytes.first else { throw MessageError.empty }
        guard let kind = MessageKind(rawValue: first) else { throw MessageError.unknownKind(first) }
        return Frame(kind: kind, payload: Data(bytes.dropFirst()))
    }
}

public enum MessageError: Error, Equatable {
    case empty
    case unknownKind(UInt8)
    case truncated
}

/// One H.264 access unit in AVCC form (length-prefixed NAL units).
/// Keyframes carry the SPS and PPS so the phone can (re)build its decoder at any keyframe.
public struct VideoPacket: Equatable, Sendable {
    public var isKeyframe: Bool
    public var presentationMicros: UInt64
    public var parameterSets: [Data]
    public var avccData: Data
    public var detail: ScreenDetail? = nil
    public var focus: FocusFragment? = nil

    public init(isKeyframe: Bool, presentationMicros: UInt64, parameterSets: [Data], avccData: Data) {
        self.isKeyframe = isKeyframe
        self.presentationMicros = presentationMicros
        self.parameterSets = parameterSets
        self.avccData = avccData
    }

    // Layout: flags(1) · micros(8) · setCount(1) · [len(4) · set]* · avcc
    public var frame: Frame {
        var out = Data([isKeyframe ? 1 : 0])
        out.appendUInt64BE(presentationMicros)
        out.append(UInt8(parameterSets.count))
        for set in parameterSets {
            out.appendUInt32BE(UInt32(set.count))
            out.append(set)
        }
        out.append(avccData)
        if let focus { return focus.wrapping(out) }
        if let detail { return detail.wrapping(out) }
        return Frame(kind: .video, payload: out)
    }

    public init(frame: Frame) throws {
        let p: Data
        if frame.kind == .focusVideo {
            (focus,p) = try FocusFragment.unpack(frame.payload)
        } else if frame.kind == .detailVideo {
            (detail, p) = try ScreenDetail.unpack(frame.payload)
        } else {
            guard frame.kind == .video else { throw MessageError.truncated }
            p = frame.payload
        }
        guard p.count >= 10 else { throw MessageError.truncated }
        var i = p.startIndex
        isKeyframe = p[i] == 1
        i += 1
        presentationMicros = p.readUInt64BE(at: i)
        i += 8
        let setCount = Int(p[i])
        i += 1
        var sets: [Data] = []
        for _ in 0..<setCount {
            guard p.endIndex - i >= 4 else { throw MessageError.truncated }
            let length = Int(p.readUInt32BE(at: i))
            i += 4
            guard p.endIndex - i >= length else { throw MessageError.truncated }
            sets.append(Data(p[i..<i + length]))
            i += length
        }
        parameterSets = sets
        guard i < p.endIndex, sets.allSatisfy({ !$0.isEmpty }), sets.count <= 4 else { throw MessageError.truncated }
        avccData = Data(p[i...])
    }
}
