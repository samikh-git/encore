// Adapted from Mobile Dive (Apache-2.0), FlightModel.swift. Changed: Encore's own Keychain entry.
import Foundation
import Security

/// The pairing that lets Encore control this phone. It stays in this phone's
/// Keychain, never syncs, and can only be read while the phone is unlocked.
enum PairStore {
    static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "encore.phone.pairing",
        kSecAttrAccount as String: "local",
        kSecAttrSynchronizable as String: false
    ]
    static var present: Bool { SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess }

    static func save(_ bytes: Data) throws {
        guard !bytes.isEmpty, bytes.count < 65_536 else { throw FlightFault.pairSaved }
        let data: [String: Any] = [
            kSecValueData as String: bytes,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var code = SecItemUpdate(query as CFDictionary, data as CFDictionary)
        if code == errSecItemNotFound { code = SecItemAdd(query.merging(data) { _, new in new } as CFDictionary, nil) }
        guard code == errSecSuccess else { throw FlightFault.pairSaved }
    }
    static func read() throws -> Data {
        var ask = query
        ask[kSecReturnData as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(ask as CFDictionary, &found) == errSecSuccess,
              let bytes = found as? Data, !bytes.isEmpty else { throw FlightFault.pairSaved }
        return bytes
    }
}
