import XCTest
@testable import IOSLocalLLM

@MainActor
final class WipeKeychainTests: XCTestCase {

    override func setUpWithError() throws {
        try super.setUpWithError()
        // WipeAllDataService.wipeAll() operates on the live host container.
        // Require explicit opt-in so running the test suite on a real device
        // never wipes user models, conversations, or Keychain credentials.
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["ALLOW_DESTRUCTIVE_WIPE_TESTS"] == "1",
            "Set ALLOW_DESTRUCTIVE_WIPE_TESTS=1 on a dedicated test device to run live-container wipe tests."
        )
    }

    func test_wipeAll_clearsWebAPIKeys() {
        KeychainStore.set("test-brave", account: "brave.apiKey")
        KeychainStore.set("test-tavily", account: "tavily.apiKey")
        XCTAssertTrue(KeychainStore.has(account: "brave.apiKey"))
        XCTAssertTrue(KeychainStore.has(account: "tavily.apiKey"))

        let receipt = WipeAllDataService.wipeAll()

        XCTAssertFalse(KeychainStore.has(account: "brave.apiKey"))
        XCTAssertFalse(KeychainStore.has(account: "tavily.apiKey"))
        XCTAssertGreaterThanOrEqual(receipt.keychainItemsCleared, 2)
    }

    func test_wipeAll_clearsHFToken() {
        _ = HFTokenStore.shared.save("hf_test_token_12345678")
        XCTAssertTrue(HFTokenStore.shared.hasToken)

        let receipt = WipeAllDataService.wipeAll()

        XCTAssertFalse(HFTokenStore.shared.hasToken)
        XCTAssertGreaterThanOrEqual(receipt.keychainItemsCleared, 1)
    }

    func test_wipeAll_clearsLoadedMemoryFacts() {
        MemoryStore.shared.add("wipe test fact")
        XCTAssertFalse(MemoryStore.shared.contextBlock.isEmpty)

        _ = WipeAllDataService.wipeAll()

        XCTAssertTrue(MemoryStore.shared.facts.isEmpty)
        XCTAssertEqual(MemoryStore.shared.contextBlock, "")
        XCTAssertNil(UserDefaults.standard.data(forKey: MemoryStore.storageKey))
    }
}
