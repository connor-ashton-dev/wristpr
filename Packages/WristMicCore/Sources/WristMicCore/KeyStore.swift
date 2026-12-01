import CryptoKit
import Foundation
import Security

/// Keeps this device's long-term key and the paired device's public key in the Keychain.
public enum KeyStore {
    private static let service = "dev.wristpr"

    /// This device's long-term key, created on first use.
    public static func identity() -> IdentityKey {
        if let data = load("identity"), let key = try? IdentityKey(rawRepresentation: data) { return key }
        let key = IdentityKey()
        save(key.rawRepresentation, as: "identity")
        return key
    }

    /// The paired device's long-term public key, or nil before pairing.
    public static var pairedKey: Data? {
        get { load("paired") }
        set { newValue.map { save($0, as: "paired") } ?? delete("paired") }
    }

    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }

    private static func load(_ account: String) -> Data? {
        var result: AnyObject?
        var request = query(account)
        request[kSecReturnData] = true
        return SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }

    private static func save(_ data: Data, as account: String) {
        delete(account)
        var item = query(account)
        item[kSecValueData] = data
        // The Watch streams with its screen off, so keys must stay readable while it's locked after first unlock.
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    private static func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
