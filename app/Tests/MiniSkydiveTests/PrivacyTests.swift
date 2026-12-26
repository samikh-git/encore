// Part of the Encore project (2026-12-26): private apps, and where the API keys are.
import Foundation
import Security
import Testing
@testable import MiniSkydiveApp
@testable import MiniSkydiveKit

@Suite struct PrivacyTests {
    private func window(_ pid: Int, layer: Int = 0, alpha: Double = 1) -> [String: Any] {
        ["kCGWindowOwnerPID": pid, "kCGWindowLayer": layer, "kCGWindowAlpha": alpha]
    }

    @Test func aPictureIsOnlyUsedWhenPrivateAppsAreLeftOut() {
        func exposed(_ rows: [[String: Any]]?, covered: Set<pid_t> = []) -> Bool {
            PrivateApps.exposed(windows: rows, covered: covered) { $0 == 9 }
        }
        #expect(exposed([window(5), window(9)]))
        #expect(!exposed([window(5), window(9)], covered: [9]))
        #expect(!exposed([window(5)]))
        #expect(!exposed([window(9, layer: 25)]))  // its menu bar icon
        #expect(!exposed([window(9, alpha: 0)]))
        #expect(exposed(nil))                      // macOS didn't answer
        #expect(PrivateApps.contains("com.example.Vault.helper", in: ["com.example.vault"]))
        #expect(!PrivateApps.contains("com.example.vaults", in: ["com.example.vault"]))
    }

    @Test func aWebsiteCanBeTypedInManyWays() {
        for typed in ["bank.example", " https://www.Bank.example/login?a=b ", "BANK.example/", "www.bank.example:443"] {
            #expect(PrivateSites.clean(typed) == "bank.example")
        }
        #expect(PrivateSites.clean("bücher.example") == "xn--bcher-kva.example")
        #expect(PrivateSites.clean("localhost:8080") == "localhost")
        for typed in ["", "bank", "my bank.example", "https://"] { #expect(PrivateSites.clean(typed) == nil) }
    }

    @Test func aBrowserIsHiddenWhileItShowsAPrivateSite() {
        let list = ["bank.example"]
        #expect(.yes == PrivateSites.answer([.address("https://news.example"), .address("https://login.bank.example/a")], list: list))
        #expect(.no == PrivateSites.answer([.address("https://notbank.example"), .address("https://news.example/?u=bank.example"), .none], list: list))
        #expect(.unknown == PrivateSites.answer([.unknown], list: list))
        #expect(.yes == PrivateSites.answer([.unknown, .address("https://bank.example")], list: list))
        #expect(.yes == PrivateSites.answer([.address("https://[broken")], list: list))
        #expect(.no == PrivateSites.answer([.address("about:blank")], list: list))
    }

    @Test func onlyOpenRouterPassesRequestsOn() {
        #expect(ModelForm.isOpenRouter(ModelChoice(connection: "deepseek", address: "https://openrouter.ai/api/v1", model: "")))
        #expect(!ModelForm.isOpenRouter(ModelChoice(connection: "chatgpt", address: "https://openrouter.ai/api/v1", model: "")))
        #expect(!ModelForm.isOpenRouter(ModelChoice(connection: "deepseek", address: "http://127.0.0.1:8000/v1", model: "")))
    }

    private func temporary(_ body: (URL, SecKeychain) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var made: SecKeychain?
        #expect(SecKeychainCreate(dir.appendingPathComponent("test.keychain").path, 1, "x", false, nil, &made) == errSecSuccess)
        let keychain = try #require(made)
        defer { SecKeychainDelete(keychain) }
        try body(dir.appendingPathComponent("credentials.json"), keychain)
    }

    @Test func anOldKeyFileMovesToTheKeychain() throws {
        try temporary { file, keychain in
            try JSONEncoder().encode(["llm": "one", "asr": "two"]).write(to: file)
            let store = KeyStore(file: file, usesKeychain: true, keychain: keychain)
            #expect(store.load("llm") == "one")
            let left = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
            #expect(left == ["asr": "two"])
            #expect(store.load("asr") == "two")
            #expect(!FileManager.default.fileExists(atPath: file.path))
            #expect(store.load("llm") == "one" && store.load("asr") == "two")
            #expect(store.save("llm", " three "))
            #expect(store.load("llm") == "three")
            #expect(!FileManager.default.fileExists(atPath: file.path))
            store.delete("llm")
            #expect(store.load("llm") == nil && store.load("asr") == "two")
        }
    }

    @Test func aRefusingKeychainNeverLosesTheKey() throws {
        try temporary { file, keychain in
            try JSONEncoder().encode(["llm": "one"]).write(to: file)
            SecKeychainSetUserInteractionAllowed(false)
            defer { SecKeychainSetUserInteractionAllowed(true) }
            SecKeychainLock(keychain)
            let store = KeyStore(file: file, usesKeychain: true, keychain: keychain)
            #expect(store.load("llm") == "one")
            #expect(FileManager.default.fileExists(atPath: file.path))
        }
    }

    @Test func testsNeverTouchTheRealKeychain() {
        #expect(!KeychainStore.usesKeychain)
    }

    @Test func aBuildWithoutCertificateUsesThePrivateFile() throws {
        try temporary { file, keychain in
            let store = KeyStore(file: file, usesKeychain: false, keychain: keychain)
            store.save("llm", "one")
            #expect(store.load("llm") == "one")
            let rights = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            #expect(rights == 0o600)
        }
    }
}
