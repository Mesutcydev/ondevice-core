import XCTest
@testable import IOSLocalLLM

final class EntitlementCapabilitiesTests: XCTestCase {

    // MARK: - EntitlementsProbe generic evaluators

    func test_boolEntitlementEvaluatorRespectsSignatureAndProfile() {
        let key = EntitlementsProbe.backgroundGPUKey
        XCTAssertFalse(EntitlementsProbe.isBoolEntitled(
            key, in: [:], hasEmbeddedProfile: false, profile: [:]
        ))
        XCTAssertTrue(EntitlementsProbe.isBoolEntitled(
            key, in: [key: true], hasEmbeddedProfile: false, profile: [:]
        ))
        XCTAssertFalse(EntitlementsProbe.isBoolEntitled(
            key, in: [key: true], hasEmbeddedProfile: true, profile: [:]
        ))
        XCTAssertTrue(EntitlementsProbe.isBoolEntitled(
            key, in: [key: true], hasEmbeddedProfile: true, profile: [key: true]
        ))
    }

    func test_arrayEntitlementEvaluatorSupportsExactAndWildcardProfileGrants() {
        let wifiKey = EntitlementsProbe.wifiAwareKey
        let sig: [String: Any] = [wifiKey: ["Publish", "Subscribe"]]

        XCTAssertTrue(EntitlementsProbe.isArrayEntitled(
            wifiKey, containing: "Publish", in: sig, hasEmbeddedProfile: false, profile: [:]
        ))
        XCTAssertFalse(EntitlementsProbe.isArrayEntitled(
            wifiKey, containing: "Publish", in: sig, hasEmbeddedProfile: true,
            profile: [wifiKey: ["Subscribe"]]
        ))
        XCTAssertTrue(EntitlementsProbe.isArrayEntitled(
            wifiKey, containing: "Publish", in: sig, hasEmbeddedProfile: true,
            profile: [wifiKey: ["Publish"]]
        ))

        let domainsKey = EntitlementsProbe.associatedDomainsKey
        let domainSig: [String: Any] = [domainsKey: ["applinks:mesut.uk"]]
        XCTAssertTrue(EntitlementsProbe.isArrayEntitled(
            domainsKey, containing: "applinks:mesut.uk", in: domainSig,
            hasEmbeddedProfile: true, profile: [domainsKey: "*"]
        ))
        XCTAssertTrue(EntitlementsProbe.isArrayEntitled(
            domainsKey, containing: "applinks:mesut.uk", in: domainSig,
            hasEmbeddedProfile: true, profile: [domainsKey: ["*"]]
        ))
    }

    func test_stringEntitlementEvaluatorChecksExactOrWildcardProfileGrant() {
        let key = EntitlementsProbe.defaultDataProtectionKey
        let value = "NSFileProtectionCompleteUntilFirstUserAuthentication"
        let sig: [String: Any] = [key: value]

        XCTAssertEqual(
            EntitlementsProbe.stringEntitlement(key, in: sig, hasEmbeddedProfile: false, profile: [:]),
            value
        )
        XCTAssertNil(
            EntitlementsProbe.stringEntitlement(key, in: sig, hasEmbeddedProfile: true, profile: [:])
        )
        XCTAssertEqual(
            EntitlementsProbe.stringEntitlement(key, in: sig, hasEmbeddedProfile: true, profile: [key: value]),
            value
        )
        XCTAssertEqual(
            EntitlementsProbe.stringEntitlement(key, in: sig, hasEmbeddedProfile: true, profile: [key: "*"]),
            value
        )
    }

    func test_diagnosticLinesCoverAllCapabilities() {
        let lines = EntitlementsProbe.capabilitiesDiagnosticLines
        XCTAssertGreaterThanOrEqual(lines.count, 10)
        XCTAssertTrue(lines.contains { $0.hasPrefix("Background GPU:") })
        XCTAssertTrue(lines.contains { $0.hasPrefix("Background Inference (ANE):") })
        XCTAssertTrue(lines.contains { $0.hasPrefix("Enhanced Security (runtime):") })
    }

    // MARK: - BackgroundContinuedProcessingCoordinator policy

    func test_continuedProcessingAvailabilityRequiresBothEntitlementAndHardwareForGPU() {
        let entitledOnly = BackgroundContinuedProcessingCoordinator.Availability(
            gpuEntitled: true,
            gpuHardwareSupported: false,
            neuralEngineEntitled: true
        )
        XCTAssertFalse(entitledOnly.canContinue(.gpu))
        XCTAssertTrue(entitledOnly.canContinue(.neuralEngine))

        let hardwareOnly = BackgroundContinuedProcessingCoordinator.Availability(
            gpuEntitled: false,
            gpuHardwareSupported: true,
            neuralEngineEntitled: false
        )
        XCTAssertFalse(hardwareOnly.canContinue(.gpu))
        XCTAssertFalse(hardwareOnly.canContinue(.neuralEngine))

        let full = BackgroundContinuedProcessingCoordinator.Availability(
            gpuEntitled: true,
            gpuHardwareSupported: true,
            neuralEngineEntitled: true
        )
        XCTAssertTrue(full.canContinue(.gpu))
        XCTAssertTrue(full.canContinue(.neuralEngine))
    }

    // MARK: - CompletionNotificationService

    func test_completionNotificationContentRespectsPreferenceAndEntitlement() {
        let regular = CompletionNotificationService.makeContent(
            title: "Done",
            body: "Model ready",
            timeSensitivePreferred: false
        )
        XCTAssertEqual(regular.interruptionLevel, .active)

        let preferred = CompletionNotificationService.makeContent(
            title: "Done",
            body: "Model ready",
            timeSensitivePreferred: true
        )
        XCTAssertEqual(preferred.interruptionLevel, CompletionNotificationService.interruptionLevel)
    }

    // MARK: - SecurityScopedBookmarkStore

    func test_bookmarkStoreRoundTripsTemporaryDirectoryURL() throws {
        let suiteName = "com.token.TokenAI.tests.bookmarks.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SecurityScopedBookmarkStore(defaults: defaults, keyPrefix: "test.")
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BookmarkTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        if SecurityScopedBookmarkStore.supportsPersistentBookmarks {
            XCTAssertTrue(store.save(url: tempDir, forKey: "models"))
            let resolved = try XCTUnwrap(store.resolve(forKey: "models"))
            XCTAssertEqual(resolved.standardizedFileURL, tempDir.standardizedFileURL)
            store.remove(forKey: "models")
            XCTAssertNil(store.resolve(forKey: "models"))
        } else {
            XCTAssertFalse(store.save(url: tempDir, forKey: "models"))
        }
    }

    // MARK: - Capability probe non-crashing contracts

    func test_capabilityProbesNeverCrashWhenUnentitled() async {
        _ = SensitiveContentGuard.currentPolicy
        _ = WiFiAwareCapability.status
        _ = SuggestedActionsCapability.isUsable
        if !DeclaredAgeRangeService.isEntitled {
            let eligible = await DeclaredAgeRangeService.isEligibleForAgeFeatures()
            XCTAssertFalse(eligible)
            let required = await DeclaredAgeRangeService.requiresDeclaredAgeRange()
            XCTAssertFalse(required)
        }
    }

    @MainActor
    func test_universalLinkRoutingHandlesMesutUKPaths() {
        let bridge = AppBridge.shared
        bridge.handleIncomingURL(URL(string: "https://mesut.uk/apps/token/voice")!)
        XCTAssertTrue(bridge.pendingVoiceStart)
        bridge.pendingVoiceStart = false

        bridge.handleIncomingURL(URL(string: "https://mesut.uk/apps/token/downloads")!)
        XCTAssertTrue(bridge.requestedDownloads)
        bridge.requestedDownloads = false
    }
}
