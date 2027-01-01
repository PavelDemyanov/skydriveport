import CryptoKit
import Foundation

/// v2. Each side generates a new X25519 key per connection. The two public keys
/// occupy the old nonce slots. Bind both keys and the pairing secret to the
/// shared secret, then authenticate both roles before exposing a channel.
public enum HandshakeError: Error, Equatable {
    case malformed
    case unsupportedVersion(UInt8)
    case proofMismatch
    case wrongState
}

public enum ChannelError: Error, Equatable {
    case openFailed
    case counterExhausted
}

public enum ProtocolVersion {
    public static let current: UInt8 = 2
}

struct SessionKeys {
    let auth: SymmetricKey
    let clientToServer: SymmetricKey
    let serverToClient: SymmetricKey

    init(pairing: PairingKey, shared: SharedSecret, clientNonce: Data, serverNonce: Data) {
        let salt = clientNonce + serverNonce
        let secret = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: pairing.bytes,
            sharedInfo: Data("skyport/2/handshake".utf8) + salt, outputByteCount: 32)
        func derive(_ label: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, salt: salt,
                                   info: Data("skyport/2 \(label)".utf8),
                                   outputByteCount: 32)
        }
        auth = derive("auth")
        clientToServer = derive("c2s")
        serverToClient = derive("s2c")
    }

    func proof(_ role: String, clientNonce: Data, serverNonce: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(role.utf8) + clientNonce + serverNonce, using: auth))
    }
}

/// The phone's side of the handshake.
public struct ClientHandshake {
    private let pairing: PairingKey
    private let ephemeral = Curve25519.KeyAgreement.PrivateKey()
    private var clientNonce: Data { ephemeral.publicKey.rawRepresentation }
    private var done = false

    public init(pairing: PairingKey) {
        self.pairing = pairing
    }

    public func clientHello() -> Data {
        Data([ProtocolVersion.current]) + clientNonce
    }

    /// Verifies the server's proof; returns the ClientProof to send and the ready channel.
    public mutating func receive(serverHello: Data) throws -> (clientProof: Data, channel: SecureChannel) {
        guard !done else { throw HandshakeError.wrongState }
        guard serverHello.count == 64 else { throw HandshakeError.malformed }
        let serverNonce = Data(serverHello.prefix(32))
        let publicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: serverNonce)
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: publicKey)
        let theirProof = Data(serverHello.suffix(32))
        let keys = SessionKeys(pairing: pairing, shared: shared, clientNonce: clientNonce, serverNonce: serverNonce)
        let expected = keys.proof("server", clientNonce: clientNonce, serverNonce: serverNonce)
        guard constantTimeEqual(theirProof, expected) else { throw HandshakeError.proofMismatch }
        done = true
        let proof = keys.proof("client", clientNonce: clientNonce, serverNonce: serverNonce)
        return (proof, SecureChannel(sendKey: keys.clientToServer, receiveKey: keys.serverToClient))
    }
}

/// The Mac's side of the handshake.
public struct ServerHandshake {
    private let pairing: PairingKey
    private let ephemeral = Curve25519.KeyAgreement.PrivateKey()
    private var serverNonce: Data { ephemeral.publicKey.rawRepresentation }
    private var pending: (keys: SessionKeys, clientNonce: Data)?

    public init(pairing: PairingKey) {
        self.pairing = pairing
    }

    /// Returns the ServerHello to send.
    public mutating func receive(clientHello: Data) throws -> Data {
        guard pending == nil else { throw HandshakeError.wrongState }
        guard clientHello.count == 33 else { throw HandshakeError.malformed }
        let version = clientHello[clientHello.startIndex]
        guard version == ProtocolVersion.current else { throw HandshakeError.unsupportedVersion(version) }
        let clientNonce = Data(clientHello.dropFirst())
        let publicKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: clientNonce)
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: publicKey)
        let keys = SessionKeys(pairing: pairing, shared: shared, clientNonce: clientNonce, serverNonce: serverNonce)
        pending = (keys, clientNonce)
        return serverNonce + keys.proof("server", clientNonce: clientNonce, serverNonce: serverNonce)
    }

    /// Verifies the client's proof; only then is a channel returned.
    public mutating func receive(clientProof: Data) throws -> SecureChannel {
        guard let (keys, clientNonce) = pending else { throw HandshakeError.wrongState }
        pending = nil
        let expected = keys.proof("client", clientNonce: clientNonce, serverNonce: serverNonce)
        guard constantTimeEqual(clientProof, expected) else { throw HandshakeError.proofMismatch }
        return SecureChannel(sendKey: keys.serverToClient, receiveKey: keys.clientToServer)
    }
}

/// Seals outgoing frames and opens incoming ones, each direction with its own key and counter.
public struct SecureChannel {
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sendCounter: UInt64 = 0
    private var receiveCounter: UInt64 = 0

    init(sendKey: SymmetricKey, receiveKey: SymmetricKey) {
        self.sendKey = sendKey
        self.receiveKey = receiveKey
    }

    public mutating func seal(_ frame: Frame) throws -> Data {
        guard sendCounter < .max else { throw ChannelError.counterExhausted }
        let box = try ChaChaPoly.seal(frame.serialized(), using: sendKey, nonce: Self.nonce(sendCounter))
        sendCounter += 1
        return box.ciphertext + box.tag
    }

    public mutating func open(_ sealed: Data) throws -> Frame {
        guard sealed.count >= 16 else { throw ChannelError.openFailed }
        do {
            let box = try ChaChaPoly.SealedBox(nonce: Self.nonce(receiveCounter),
                                               ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
            let plain = try ChaChaPoly.open(box, using: receiveKey)
            receiveCounter += 1
            return try Frame.parse(plain)
        } catch let error as MessageError {
            throw error
        } catch {
            throw ChannelError.openFailed
        }
    }

    private static func nonce(_ counter: UInt64) -> ChaChaPoly.Nonce {
        var bytes = Data(count: 4)
        bytes.appendUInt64BE(counter)
        // Force-try is safe: the nonce is always 12 bytes.
        return try! ChaChaPoly.Nonce(data: bytes)
    }
}

func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for (x, y) in zip(a, b) { diff |= x ^ y }
    return diff == 0
}
