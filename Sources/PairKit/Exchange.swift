import CallCore
import CryptoKit
import Foundation
internal import CodeProvider

/// One BoringSSL SPAKE2 context per TCP connection. This is a prelude to the
/// existing v2 mutual confirmation, never an authorization by itself.
public final class CodeExchange {
    public enum Side { case phone, mac }
    private static let clientHeader = Data("SPC1".utf8)
    private static let serverHeader = Data("SPM1".utf8)
    private static let messageLength = Int(SPCodeMessageBytes)
    private var context: OpaquePointer?
    private let expected: Data
    private let service: PairAdvertisement
    public let hello: Data
    public static func isRequest(_ bytes: Data) -> Bool {
        bytes.count == clientHeader.count + messageLength && bytes.starts(with: clientHeader)
    }
    public init(_ side: Side, code: PairDigits, service: PairAdvertisement) throws {
        self.service = service
        expected = side == .phone ? Self.serverHeader : Self.clientHeader
        let prefix = "SkyPort/one-time-code/v1/" + service.name + "/"
        let mine = Array((prefix + (side == .phone ? "iPhone" : "Mac")).utf8)
        let other = Array((prefix + (side == .phone ? "Mac" : "iPhone")).utf8)
        let role: Int32 = side == .phone ? 1 : 0
        guard let box = sp_code_new(role, mine, mine.count, other, other.count) else {
            throw PairingError.badCode
        }
        var out = [UInt8](repeating: 0, count: Self.messageLength)
        var digits = Array(code.digits.utf8)
        defer { digits.withUnsafeMutableBytes { _ = $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        guard sp_code_start(box, &out, Self.messageLength, digits, digits.count) == 1 else {
            sp_code_free(box)
            throw PairingError.badCode
        }
        context = box
        hello = (side == .phone ? Self.clientHeader : Self.serverHeader) + Data(out)
    }
    deinit { if let context { sp_code_free(context) } }

    /// The caller must complete ClientHandshake / ServerHandshake with this
    /// ephemeral key before accepting any application message from the peer.
    public func finish(_ bytes: Data) throws -> PairingKey {
        guard let box = context else { throw HandshakeError.wrongState }
        context = nil
        defer { sp_code_free(box) }
        guard bytes.count == expected.count + Self.messageLength, bytes.starts(with: expected)
        else { throw HandshakeError.malformed }
        let peer = Array(bytes.dropFirst(expected.count))
        let capacity = Int(SPCodeResultBytes)
        var output = [UInt8](repeating: 0, count: capacity)
        defer { output.withUnsafeMutableBytes { _ = $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        guard sp_code_finish(box, &output, capacity, peer, peer.count) == 1 else { throw PairingError.badCode }
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: output),
            salt: Data(service.name.utf8), info: Data("SkyPort/one-time-code/v1/enroll-only".utf8),
            outputByteCount: 32)
        return try key.withUnsafeBytes { try PairingKey(bytes: Data($0)) }
    }
}
