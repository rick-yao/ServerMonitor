import Foundation
import ServerMonitorCore
import XCTest
@testable import ServerMonitor

final class IOSHostKeyVerifierTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sm-hostkey-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testTOFULifecycleUntrustedTrustMismatchAndRevoke() async throws {
        let storageURL = tempDir.appendingPathComponent("known_hosts.json")
        let verifier = IOSHostKeyVerifier(storageURL: storageURL)
        let serverID = UUID()

        let pubBlob = Data("fake-ed25519-key-blob-v1".utf8)
        let line1 = "ssh-ed25519 \(pubBlob.base64EncodedString())"
        let parsed1 = IOSHostKeyVerifier.parseOpenSSHPublicKeyString(line1)

        // 1. First contact -> untrusted
        let first = verifier.evaluatePresentedKey(
            host: "10.0.0.5",
            port: 22,
            serverId: serverID,
            keyType: parsed1.keyType,
            publicKeyLine: line1,
            fingerprintSHA256: parsed1.fingerprint
        )
        guard case .untrusted(let challenge) = first else {
            return XCTFail("Expected .untrusted on first connection, got \(first)")
        }

        // 2. Trust and verify persisted reload
        try await verifier.trustHostKey(challenge)
        let reloaded = IOSHostKeyVerifier(storageURL: storageURL)
        let second = reloaded.evaluatePresentedKey(
            host: "10.0.0.5",
            port: 22,
            serverId: serverID,
            keyType: parsed1.keyType,
            publicKeyLine: line1,
            fingerprintSHA256: parsed1.fingerprint
        )
        XCTAssertEqual(second, .trusted)
        XCTAssertEqual(reloaded.listTrustedHosts().count, 1)

        // 3. Different key for same host -> mismatch
        let pubBlob2 = Data("fake-ed25519-key-blob-v2-changed".utf8)
        let line2 = "ssh-ed25519 \(pubBlob2.base64EncodedString())"
        let parsed2 = IOSHostKeyVerifier.parseOpenSSHPublicKeyString(line2)
        let mismatch = reloaded.evaluatePresentedKey(
            host: "10.0.0.5",
            port: 22,
            serverId: serverID,
            keyType: parsed2.keyType,
            publicKeyLine: line2,
            fingerprintSHA256: parsed2.fingerprint
        )
        guard case .mismatch(let expected, let actual) = mismatch else {
            return XCTFail("Expected .mismatch, got \(mismatch)")
        }
        XCTAssertEqual(expected, parsed1.fingerprint)
        XCTAssertEqual(actual.fingerprintSHA256, parsed2.fingerprint)

        // 4. Revoke -> untrusted again
        try reloaded.revokeHost(host: "10.0.0.5", port: 22)
        XCTAssertTrue(reloaded.listTrustedHosts().isEmpty)
        let afterRevoke = reloaded.evaluatePresentedKey(
            host: "10.0.0.5",
            port: 22,
            serverId: serverID,
            keyType: parsed2.keyType,
            publicKeyLine: line2,
            fingerprintSHA256: parsed2.fingerprint
        )
        guard case .untrusted = afterRevoke else {
            return XCTFail("Expected .untrusted after revoke")
        }
    }

    func testAutoTrustOnFirstUsePersistsAndTrustsImmediately() throws {
        let storageURL = tempDir.appendingPathComponent("known_hosts_auto.json")
        let verifier = IOSHostKeyVerifier(storageURL: storageURL)
        let serverID = UUID()

        let pubBlob = Data("fake-ed25519-auto-trust-v1".utf8)
        let line1 = "ssh-ed25519 \(pubBlob.base64EncodedString())"
        let parsed1 = IOSHostKeyVerifier.parseOpenSSHPublicKeyString(line1)

        // Unknown host should be trusted immediately and persisted to known_hosts.json
        let first = verifier.evaluateOrAutoTrustPresentedKey(
            host: "10.0.0.99",
            port: 22,
            serverId: serverID,
            keyType: parsed1.keyType,
            publicKeyLine: line1,
            fingerprintSHA256: parsed1.fingerprint
        )
        XCTAssertEqual(first, .trusted)

        let reloaded = IOSHostKeyVerifier(storageURL: storageURL)
        XCTAssertEqual(reloaded.listTrustedHosts().count, 1)
        XCTAssertEqual(reloaded.listTrustedHosts().first?.host, "10.0.0.99")
    }
}
