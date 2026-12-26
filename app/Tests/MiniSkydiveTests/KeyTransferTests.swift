// Part of the Encore project (2026-12-26): sending the AI key to the iPhone, with made-up keys over this Mac's own loopback.
import AppKit
import CoreImage
import Foundation
import Testing
@testable import MiniSkydiveApp
@testable import MiniSkydiveKit

@Suite struct KeyTransferTests {
    private let parcel = KeyTransfer.Parcel(key: "sk-made-up-0123456789", model: "maker/model-1", privately: true)

    /// Starts an offer and waits for its code.
    private func offer(for lifetime: Duration = .seconds(20)) async throws -> (KeyTransfer.Code, Task<KeyTransfer.Ending, Never>) {
        let (codes, found) = AsyncStream.makeStream(of: KeyTransfer.Code.self)
        let task = Task { [parcel] in await KeyTransfer.offer(parcel, for: lifetime, hosts: ["127.0.0.1"]) { found.yield($0) } }
        var each = codes.makeAsyncIterator()
        return (try #require(await each.next()), task)
    }
    private func problem(_ code: KeyTransfer.Code) async -> KeyTransfer.Problem? {
        do { _ = try await KeyTransfer.fetch(code) { _ in .saved }; return nil } catch { return error as? KeyTransfer.Problem }
    }

    @Test func aKeyArrivesOnceAndTheMacHearsAboutIt() async throws {
        let (code, mac) = try await offer()
        #expect(!code.text.contains("made-up"))
        let scanned = try #require(KeyTransfer.Code(code.text))
        #expect(scanned == code)
        var got: KeyTransfer.Parcel?
        #expect(try await KeyTransfer.fetch(scanned) { got = $0; return .saved } == .saved)
        #expect(got == parcel)
        #expect(await mac.value == .answered(.saved))
        #expect(await problem(code) == .gone)   // used
    }

    @Test func aRefusedKeyIsReported() async throws {
        let (code, mac) = try await offer()
        #expect(try await KeyTransfer.fetch(code) { _ in .refused } == .refused)
        #expect(await mac.value == .answered(.refused))
    }

    @Test func anotherSecretGetsNothingAndDoesNotUseUpTheCode() async throws {
        let (code, mac) = try await offer()
        #expect(await problem(.init(secret: Data(repeating: 7, count: 32), hosts: code.hosts, port: code.port)) == .gone)
        #expect(await problem(code) == nil)
        #expect(await mac.value == .answered(.saved))
    }

    @Test func aCodeExpiresAndCanBeWithdrawn() async throws {
        let (old, first) = try await offer(for: .milliseconds(200))
        #expect(await first.value == .expired)
        #expect(await problem(old) == .gone)
        let (code, second) = try await offer()
        second.cancel()
        #expect(await second.value == .cancelled)
        #expect(await problem(code) == .gone)
    }

    @Test func theCodeCanBeReadFromThePicture() throws {
        let code = KeyTransfer.Code(secret: Data(repeating: 200, count: 32), hosts: ["192.168.100.200", "192.168.100.201"], port: 65000)
        let picture = try #require(SendKeyRow.picture(code.text)?.tiffRepresentation.flatMap(CIImage.init(data:)))
        let found = CIDetector(ofType: CIDetectorTypeQRCode, context: nil)?.features(in: picture).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        #expect(found == [code.text])
    }

    @Test func otherCodesAndOddKeysAreTurnedAway() {
        let secret = Data(repeating: 1, count: 32).base64EncodedString()
        #expect(KeyTransfer.Code("encore-key:1:\(secret):80:192.168.1.2") != nil)
        for text in ["", "https://example.com", "encore-key:2:\(secret):80:192.168.1.2", "encore-key:1:AAAA:80:192.168.1.2",
                     "encore-key:1:\(secret):0:192.168.1.2", "encore-key:1:\(secret):80:example.com", "encore-key:1:\(secret):80:"] {
            #expect(KeyTransfer.Code(text) == nil, "\(text)")
        }
        for key in ["", "two words", "line\nbreak", String(repeating: "a", count: 600)] {
            #expect(!KeyTransfer.Parcel(key: key, model: "", privately: false).isSound)
        }
        #expect(parcel.isSound)
    }
}
