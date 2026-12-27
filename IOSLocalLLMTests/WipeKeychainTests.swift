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

    func test_wipeAll_clearsLocalAPIKeyWithoutRewritingAndPurgesDefaultsAndArtifacts() throws {
        let defaults = UserDefaults.standard
        _ = LocalAPIKeyStore.rotate()
        XCTAssertTrue(KeychainStore.has(account: LocalAPIKeyStore.account))

        defaults.set(true, forKey: "localAPIEnabled")
        defaults.set("https://origin.example", forKey: "localAPICORSOrigins")
        defaults.set(true, forKey: "allowInsecureBridgePairing")
        defaults.set(2, forKey: "applePCCPrivacyConsentVersion")
        defaults.set("custom prompt", forKey: "lensCustomPrompt")
        defaults.set("{}", forKey: "jsonSchemaHint")
        defaults.set("conv-123", forKey: "chat.lastConversationID")
        defaults.set(Data([1]), forKey: "ioslocalllm.macros.v1")
        defaults.set(Data([1]), forKey: "ioslocalllm.qualityeval.history.v1")
        defaults.set(Data([1]), forKey: "lora.adapters.v1")
        defaults.set([true], forKey: "answer.cards.checklist.test-msg.0")

        let fm = FileManager.default
        let tmpBackup = fm.temporaryDirectory.appendingPathComponent("conversations-backup-test.json")
        try Data("[]".utf8).write(to: tmpBackup)

        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let pendingQueue = support
            .appendingPathComponent("LocalAI", isDirectory: true)
            .appendingPathComponent("PendingIndexQueue.json")
        try fm.createDirectory(at: pendingQueue.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: pendingQueue)

        _ = WipeAllDataService.wipeAll()

        // Local API bearer key must NOT be re-created during wipe.
        XCTAssertFalse(KeychainStore.has(account: LocalAPIKeyStore.account))
        XCTAssertTrue(LocalAPIManager.shared.apiKey.isEmpty)
        XCTAssertNil(defaults.object(forKey: "localAPIEnabled"))
        XCTAssertNil(defaults.object(forKey: "localAPICORSOrigins"))
        XCTAssertNil(defaults.object(forKey: "allowInsecureBridgePairing"))
        XCTAssertNil(defaults.object(forKey: "applePCCPrivacyConsentVersion"))
        XCTAssertNil(defaults.object(forKey: "lensCustomPrompt"))
        XCTAssertNil(defaults.object(forKey: "jsonSchemaHint"))
        XCTAssertNil(defaults.object(forKey: "chat.lastConversationID"))
        XCTAssertNil(defaults.object(forKey: "ioslocalllm.macros.v1"))
        XCTAssertNil(defaults.object(forKey: "ioslocalllm.qualityeval.history.v1"))
        XCTAssertNil(defaults.object(forKey: "lora.adapters.v1"))
        XCTAssertNil(defaults.object(forKey: "answer.cards.checklist.test-msg.0"))
        XCTAssertFalse(fm.fileExists(atPath: tmpBackup.path))
        XCTAssertFalse(fm.fileExists(atPath: pendingQueue.path))
        XCTAssertTrue(BridgeManager.shared.pairedClients.isEmpty)
        XCTAssertNil(BridgeIdentity.shared.identity)
        XCTAssertNil(CrashReporter.shared.lastCrash)
    }
}
