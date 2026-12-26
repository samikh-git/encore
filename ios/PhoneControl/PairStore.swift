// Adapted from Mobile Dive (Apache-2.0), FlightModel.swift. Changed: Encore's own Keychain entry.
import Foundation
import Security

/// One secret in this phone's Keychain. It never syncs, and can only be read while the phone is unlocked.
struct Vault: Sendable {
    let service: String
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "local", kSecAttrSynchronizable as String: false]
    }
    var present: Bool { SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess }

    func save(_ bytes: Data) -> Bool {
        let data: [String: Any] = [kSecValueData as String: bytes,
                                   kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var code = SecItemUpdate(query as CFDictionary, data as CFDictionary)
        if code == errSecItemNotFound { code = SecItemAdd(query.merging(data) { _, new in new } as CFDictionary, nil) }
        return code == errSecSuccess
    }
    func read() -> Data? {
        var ask = query
        ask[kSecReturnData as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(ask as CFDictionary, &found) == errSecSuccess, let bytes = found as? Data, !bytes.isEmpty else { return nil }
        return bytes
    }
    func remove() { SecItemDelete(query as CFDictionary) }
}

/// The pairing that lets Encore control this phone.
enum PairStore {
    private static let vault = Vault(service: "encore.phone.pairing")
    static var present: Bool { vault.present }
    static func save(_ bytes: Data) throws {
        guard !bytes.isEmpty, bytes.count < 65_536, vault.save(bytes) else { throw FlightFault.pairSaved }
    }
    static func read() throws -> Data {
        guard let bytes = vault.read() else { throw FlightFault.pairSaved }
        return bytes
    }
}
