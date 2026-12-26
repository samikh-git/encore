// Modified by the Encore project (2026-12-26): keys are in the macOS Keychain, and an old key file is moved there.
import Foundation
import MiniSkydiveKit
import Security

/// The API keys. In the login Keychain, where macOS keeps other programs away from them.
///
/// macOS recognises the app by its signature. A build without a certificate looks like a new app every time and would ask for
/// the Mac's password after each update, so only such a build keeps the keys in a file that just this user can read.
struct KeyStore {
    static let service = "ai.miniskydive.app.api-keys"
    let file: URL
    let usesKeychain: Bool
    var keychain: SecKeychain? = nil   // for tests; nil is the login Keychain

    func load(_ account: String) -> String? {
        let inFile = readFile()[account].flatMap { $0.isEmpty ? nil : $0 }
        guard usesKeychain else { return inFile }
        // A key in the file is from before the move, or from a time the Keychain refused. It is the newest one.
        if let inFile {
            if write(account, inFile), read(account) == inFile { removeFromFile(account) }
            return inFile
        }
        return read(account)
    }

    /// False if it could only be put in the file.
    @discardableResult
    func save(_ account: String, _ secret: String) -> Bool {
        let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty else { delete(account); return true }
        if usesKeychain, write(account, secret), read(account) == secret {
            removeFromFile(account)
            return true
        }
        var all = readFile()
        all[account] = secret
        writeFile(all)
        return !usesKeychain
    }

    func delete(_ account: String) {
        removeFromFile(account)
        if usesKeychain { SecItemDelete(query(account) as CFDictionary) }
    }

    // MARK: Keychain

    private func query(_ account: String, adding: Bool = false) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: Self.service, kSecAttrAccount as String: account]
        if let keychain {
            if adding { q[kSecUseKeychain as String] = keychain } else { q[kSecMatchSearchList as String] = [keychain] }
        }
        return q
    }

    private func read(_ account: String) -> String? {
        var q = query(account)
        q[kSecReturnData as String] = true
        var found: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &found)
        if status != errSecSuccess, status != errSecItemNotFound { NSLog("Encore: the Keychain didn't give the key (%d)", status) }
        return (found as? Data).flatMap { String(data: $0, encoding: .utf8) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    private func write(_ account: String, _ secret: String) -> Bool {
        let value = [kSecValueData as String: Data(secret.utf8)]
        var status = SecItemUpdate(query(account) as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(account, adding: true).merging(value) { $1 }
            q[kSecAttrLabel as String] = "Encore API key"
            status = SecItemAdd(q as CFDictionary, nil)
        }
        if status != errSecSuccess { NSLog("Encore: the Keychain didn't take the key (%d)", status) }
        return status == errSecSuccess
    }

    // MARK: File

    private func readFile() -> [String: String] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    private func removeFromFile(_ account: String) {
        var all = readFile()
        guard all.removeValue(forKey: account) != nil else { return }
        if all.isEmpty { try? FileManager.default.removeItem(at: file) } else { writeFile(all) }
    }

    private func writeFile(_ all: [String: String]) {
        let fm = FileManager.default, dir = file.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            try JSONEncoder().encode(all).write(to: file, options: [.atomic])
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            NSLog("Encore: could not keep the key: %@", error.localizedDescription)
        }
    }
}

enum KeychainStore {
    private static let lock = NSLock()
    private static let store = KeyStore(file: BrainLauncher.supportDirectoryURL.appendingPathComponent("credentials.json"),
                                        usesKeychain: hasLastingSignature)
    /// Read once, so the Keychain isn't asked again each time a window opens.
    private static var known: [String: String?] = [:]

    static var usesKeychain: Bool { store.usesKeychain }

    static func load(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let seen = known[account] { return seen }
        let key = store.load(account)
        known[account] = .some(key)
        return key
    }

    static func save(account: String, secret: String) {
        lock.lock()
        defer { lock.unlock() }
        store.save(account, secret)
        known[account] = nil
    }

    static func delete(account: String) {
        lock.lock()
        defer { lock.unlock() }
        store.delete(account)
        known[account] = nil
    }

    /// Encore itself, signed with a certificate, so the next version is still the same app to macOS.
    /// Not a test run: that program is signed too, and would take the user's keys with it.
    static let hasLastingSignature: Bool = {
        guard Bundle.main.bundleIdentifier == "ai.miniskydive.app" else { return false }
        var me: SecCode?, still: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &still) == errSecSuccess, let still,
              SecCodeCopySigningInformation(still, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let certificates = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate] else { return false }
        return !certificates.isEmpty
    }()
}
