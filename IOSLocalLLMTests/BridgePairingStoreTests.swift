import XCTest
@testable import IOSLocalLLM

final class BridgePairingStoreTests: XCTestCase {

    override func tearDown() {
        BridgePairingStore.shared.deleteAll()
        super.tearDown()
    }

    func test_isValid_returnsFalseForUnknownToken() {
        XCTAssertFalse(BridgePairingStore.shared.isValid(token: "not-a-real-token"))
    }

    func test_saveAndValidate_roundTrip() throws {
        let token = UUID().uuidString + UUID().uuidString
        try BridgePairingStore.shared.save(token: token, clientName: "Test Mac")
        XCTAssertTrue(BridgePairingStore.shared.isValid(token: token))
        XCTAssertEqual(BridgePairingStore.shared.clients().count, 1)
    }

    func test_deleteAll_removesAllClients() throws {
        try BridgePairingStore.shared.save(token: "token-a", clientName: "Mac A")
        try BridgePairingStore.shared.save(token: "token-b", clientName: "Mac B")
        XCTAssertEqual(BridgePairingStore.shared.clients().count, 2)

        BridgePairingStore.shared.deleteAll()

        XCTAssertTrue(BridgePairingStore.shared.clients().isEmpty)
        XCTAssertFalse(BridgePairingStore.shared.isValid(token: "token-a"))
    }

    func test_accountKey_hashesRawBearerToken() {
        let rawToken = "secret-raw-token-12345"
        let account = BridgePairingStore.accountKey(forToken: rawToken)
        XCTAssertTrue(account.hasPrefix("sha256:"))
        XCTAssertFalse(account.contains(rawToken))
    }

    func test_isLocalBridgeHost_allowsStrictLocalTargetsAndRejectsInjection() {
        // Allowed local hosts
        for valid in [
            "192.168.1.42",
            "10.0.0.5",
            "172.16.0.1",
            "172.31.255.254",
            "127.0.0.1",
            "169.254.10.20",
            "100.64.0.1",
            "::1",
            "[::1]",
            "fd12:3456:789a::1",
            "[fe80::1]",
            "localhost",
            "My-MacBook.local",
            "studio.home.local",
        ] {
            XCTAssertTrue(BridgeManager.isLocalBridgeHost(valid), "Expected valid local host: \(valid)")
            XCTAssertNotNil(BridgeManager.localBridgeURL(scheme: "https", host: valid, port: 8443, path: "/v1/pair"))
        }

        // Rejected remote, malformed, or authority-injection hosts
        for invalid in [
            "",
            "evil.com",
            "attacker.example.com",
            "8.8.8.8",
            "1.1.1.1",
            "2001:4860:4860::8888",
            "192.168.1.5@evil.com",
            "evil.com#192.168.1.5",
            "192.168.1.5/evil",
            "192.168.1.5?x=1",
            "my-mac.local/path",
            "my-mac.local:8443",
            "a..b.local",
            ".local",
            "-bad.local",
            "bad-.local",
            " 192.168.1.5 ",
            "192.168.1.5\r\n",
        ] {
            XCTAssertFalse(BridgeManager.isLocalBridgeHost(invalid), "Expected rejected host: \(invalid)")
            XCTAssertNil(BridgeManager.localBridgeURL(scheme: "https", host: invalid, port: 8443, path: "/v1/pair"))
        }
    }
}
