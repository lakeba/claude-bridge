import Foundation
import CryptoKit
import Security

/// The keys behind pairing and transfers. All of it is Apple CryptoKit: X25519 to agree on a key,
/// HKDF-SHA256 to derive it, AES-256-GCM to lock data, HMAC-SHA256 for the invite proof.
public enum RelayCrypto {
    /// This Mac's long-lived identity key, kept in the Keychain.
    public static func identityKey() -> Curve25519.KeyAgreement.PrivateKey {
        if let raw = RelayKeychain.read("identity-key"), let data = Data(base64Encoded: raw),
           let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data) { return key }
        let key = Curve25519.KeyAgreement.PrivateKey()
        RelayKeychain.write("identity-key", key.rawRepresentation.base64EncodedString())
        return key
    }

    public static func publicKeyString(_ key: Curve25519.KeyAgreement.PrivateKey) -> String {
        key.publicKey.rawRepresentation.base64EncodedString()
    }

    static func publicKey(_ s: String) throws -> Curve25519.KeyAgreement.PublicKey {
        guard let d = Data(base64Encoded: s) else { throw RelayError.badKey }
        return try Curve25519.KeyAgreement.PublicKey(rawRepresentation: d)
    }

    /// A random secret for an invite link (never sent to the relay).
    public static func newSecret() -> Data { Data((0..<32).map { _ in UInt8.random(in: 0...255) }) }

    /// Proves to the inviter that the claimer holds the link's secret.
    public static func proof(secret: Data, claimerKey: String) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data(claimerKey.utf8), using: SymmetricKey(data: secret))).base64EncodedString()
    }

    public static func checkProof(_ proof: String, secret: Data, claimerKey: String) -> Bool {
        guard let p = Data(base64Encoded: proof) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(p, authenticating: Data(claimerKey.utf8), using: SymmetricKey(data: secret))
    }

    /// The pair key both Macs derive: from their X25519 agreement, salted with the link's secret
    /// (so the relay, which never sees it, can't sit in the middle) and bound to both public keys.
    public static func pairKey(mine: Curve25519.KeyAgreement.PrivateKey, theirs: String, secret: Data) throws -> SymmetricKey {
        let shared = try mine.sharedSecretFromKeyAgreement(with: publicKey(theirs))
        let keys = [publicKeyString(mine), theirs].sorted().joined(separator: "|")
        return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: secret, sharedInfo: Data("claude-bridge pair v1|\(keys)".utf8), outputByteCount: 32)
    }

    /// The six digits the inviter shows and the claimer types: the same only if both derived the same key.
    public static func pairingCode(_ key: SymmetricKey) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("pairing code".utf8), using: key)
        let n = Data(mac).prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return String(format: "%06u", n % 1_000_000)
    }

    public static func seal(_ data: Data, key: SymmetricKey, context: String) throws -> Data {
        guard let box = try AES.GCM.seal(data, using: key, authenticating: Data(context.utf8)).combined else { throw RelayError.crypto }
        return box
    }

    public static func open(_ data: Data, key: SymmetricKey, context: String) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: Data(context.utf8))
    }

    public static func keyString(_ k: SymmetricKey) -> String { k.withUnsafeBytes { Data($0).base64EncodedString() } }
    public static func key(_ s: String) -> SymmetricKey? { Data(base64Encoded: s).map { SymmetricKey(data: $0) } }
}

public enum RelayError: Error, CustomStringConvertible {
    case notConfigured, badKey, crypto, http(Int, String), badResponse, expired, notFound, wrongCode, refused(String)
    public var description: String {
        switch self {
        case .notConfigured: return "The relay isn't set up in this build of Claude Bridge."
        case .badKey: return "A key from the other Mac couldn't be read."
        case .crypto: return "Encryption failed."
        case .http(let c, let m): return "The relay answered \(c): \(m)"
        case .badResponse: return "The relay sent something unexpected."
        case .expired: return "This invite has expired or was already used."
        case .notFound: return "Not found on the relay."
        case .wrongCode: return "That's not the code on the other Mac."
        case .refused(let why): return why
        }
    }
}

/// Keychain items of the relay (identity key, session, pair keys), separate from sign-in.
public enum RelayKeychain {
    static let service = "Claude Bridge relay"

    /// Whether this process can use the login keychain. An app started outside the user's
    /// session can't; then the relay must stop, not start over as a new device.
    public static func isAvailable() -> Bool {
        // Without a default keychain, writing would make macOS show a "Keychain Not Found"
        // dialog offering to reset the keychain; check quietly first.
        guard hasDefaultKeychain() else { return false }
        let probe = "probe-\(UUID().uuidString)"
        guard write(probe, "1") else { return false }
        defer { delete(probe) }
        return read(probe) == "1"
    }

    /// Whether this user has a default keychain (some Macs lose the setting; see the message in
    /// RelayService for the fix).
    public static func hasDefaultKeychain() -> Bool {
        var keychain: SecKeychain?
        return SecKeychainCopyDomainDefault(.user, &keychain) == errSecSuccess && keychain != nil
    }

    @discardableResult
    public static func write(_ account: String, _ value: String) -> Bool {
        delete(account)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecValueData as String: Data(value.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }

    public static func read(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    public static func delete(_ account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}
