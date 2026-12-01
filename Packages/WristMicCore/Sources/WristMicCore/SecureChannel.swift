import CryptoKit
import Foundation

/// End-to-end encryption between the Watch and the Mac, because the Bluetooth link itself is unencrypted.
///
/// Each device has a long-term Curve25519 key. Every connection runs a three-message handshake:
///
/// 1. Watch → Mac `commit`: a hash of the Watch's keys. Committing before seeing the Mac's keys stops an
///    attacker in the middle from trying keys until the 6-digit pairing codes happen to match.
/// 2. Mac → Watch `keys`: the Mac's temporary and long-term public keys.
/// 3. Watch → Mac `reveal`: the Watch's temporary and long-term public keys, checked against the commit.
///
/// Both sides then mix four key agreements (temporary and long-term, each way) into a session key, so a
/// session is secret even if a long-term key leaks later, and only the holder of a long-term key can join.
/// The first time two devices meet, both screens show `code`; confirming it matches pins the other's key.
/// Audio then travels as `audio` messages sealed with ChaChaPoly under a counter nonce, so tampered,
/// replayed or reordered frames fail to open.
public enum SecureMessage: UInt8 {
    case commit = 1, keys, reveal, audio
}

public typealias IdentityKey = Curve25519.KeyAgreement.PrivateKey

/// The Watch's side of the handshake.
public struct WatchHandshake {
    private let identity: IdentityKey
    private let ephemeral = IdentityKey()

    public init(identity: IdentityKey) {
        self.identity = identity
    }

    private var ownKeys: Data { ephemeral.publicKey.rawRepresentation + identity.publicKey.rawRepresentation }

    /// Message 1.
    public var commitMessage: [UInt8] { [SecureMessage.commit.rawValue] + Array(SHA256.hash(data: ownKeys)) }

    /// Message 3, sent after the Mac's keys arrive.
    public var revealMessage: [UInt8] { [SecureMessage.reveal.rawValue] + Array(ownKeys) }

    /// Reads message 2. Returns nil if it is malformed.
    public func finish(keysMessage: [UInt8]) -> HandshakeResult? {
        guard let (macEphemeral, macIdentity) = publicKeys(in: keysMessage, type: .keys) else { return nil }
        return HandshakeResult(
            agreements: [(ephemeral, macEphemeral), (ephemeral, macIdentity), (identity, macEphemeral), (identity, macIdentity)],
            transcript: commitMessage + keysMessage + revealMessage,
            peerKey: macIdentity.rawRepresentation
        )
    }
}

/// The Mac's side of the handshake.
public struct MacHandshake {
    private let identity: IdentityKey
    private let ephemeral = IdentityKey()
    private var commitMessage: [UInt8] = []
    private var sentKeysMessage: [UInt8] = []

    public init(identity: IdentityKey) {
        self.identity = identity
    }

    /// Reads message 1 and returns message 2, or nil if message 1 is malformed or a commit was already
    /// answered. Answering a second commit would let an attacker who has seen our keys re-commit until
    /// the pairing codes match.
    public mutating func keysMessage(answering commit: [UInt8]) -> [UInt8]? {
        guard sentKeysMessage.isEmpty, commit.count == 33, commit.first == SecureMessage.commit.rawValue else { return nil }
        commitMessage = commit
        sentKeysMessage = [SecureMessage.keys.rawValue] + Array(ephemeral.publicKey.rawRepresentation + identity.publicKey.rawRepresentation)
        return sentKeysMessage
    }

    /// Reads message 3. Returns nil if it is malformed or doesn't match the commit.
    public func finish(revealMessage: [UInt8]) -> HandshakeResult? {
        guard !sentKeysMessage.isEmpty,
              Array(SHA256.hash(data: Data(revealMessage.dropFirst()))) == Array(commitMessage.dropFirst()),
              let (watchEphemeral, watchIdentity) = publicKeys(in: revealMessage, type: .reveal)
        else { return nil }
        return HandshakeResult(
            agreements: [(ephemeral, watchEphemeral), (identity, watchEphemeral), (ephemeral, watchIdentity), (identity, watchIdentity)],
            transcript: commitMessage + sentKeysMessage + revealMessage,
            peerKey: watchIdentity.rawRepresentation
        )
    }
}

/// What a finished handshake gives each side.
public struct HandshakeResult {
    /// The other device's long-term public key: compare with the pinned one, or pin it once the code is confirmed.
    public let peerKey: Data
    /// Shown on both screens when pairing. Matching codes mean nobody sits in the middle.
    public let code: String
    public var session: SecureSession

    fileprivate init?(agreements: [(IdentityKey, Curve25519.KeyAgreement.PublicKey)], transcript: [UInt8], peerKey: Data) {
        var secret = Data()
        for (own, theirs) in agreements {
            guard let shared = try? own.sharedSecretFromKeyAgreement(with: theirs) else { return nil }
            secret += shared.withUnsafeBytes { Data($0) }
        }
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret),
            salt: Data(SHA256.hash(data: transcript)),
            info: Data("wristpr v1".utf8),
            outputByteCount: 36
        )
        let bytes = derived.withUnsafeBytes { Array($0) }
        let number = bytes[32...].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        self.peerKey = peerKey
        self.code = String(format: "%06u", number % 1_000_000)
        self.session = SecureSession(key: SymmetricKey(data: bytes[..<32]))
    }
}

/// Seals and opens audio messages in order. Each side keeps its own counter.
public struct SecureSession {
    private let key: SymmetricKey
    private var counter: UInt64 = 0

    init(key: SymmetricKey) {
        self.key = key
    }

    /// Wraps `plaintext` as an `audio` message.
    public mutating func seal(_ plaintext: [UInt8]) -> [UInt8] {
        // ChaChaPoly only throws for a malformed nonce or key, and both are built here.
        let box = try! ChaChaPoly.seal(plaintext, using: key, nonce: nextNonce())
        return [SecureMessage.audio.rawValue] + Array(box.ciphertext + box.tag)
    }

    /// Opens an `audio` message. Returns nil if it was tampered with, replayed or reordered.
    public mutating func open(_ message: [UInt8]) -> [UInt8]? {
        guard message.count >= 17, message.first == SecureMessage.audio.rawValue,
              let box = try? ChaChaPoly.SealedBox(nonce: nextNonce(), ciphertext: message[1..<(message.count - 16)], tag: message.suffix(16)),
              let plaintext = try? ChaChaPoly.open(box, using: key)
        else { return nil }
        return Array(plaintext)
    }

    private mutating func nextNonce() -> ChaChaPoly.Nonce {
        defer { counter += 1 }
        return try! ChaChaPoly.Nonce(data: Data(count: 4) + withUnsafeBytes(of: counter.bigEndian) { Data($0) })
    }
}

private func publicKeys(in message: [UInt8], type: SecureMessage) -> (Curve25519.KeyAgreement.PublicKey, Curve25519.KeyAgreement.PublicKey)? {
    guard message.count == 65, message.first == type.rawValue,
          let first = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: message[1..<33]),
          let second = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: message[33..<65])
    else { return nil }
    return (first, second)
}
